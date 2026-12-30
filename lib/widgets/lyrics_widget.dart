import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:provider/provider.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

import '../lyrics/lyric_display_models.dart';
import '../page/playlist/playlist_models.dart';
import '../page/setting/settings_provider.dart';
import '../page/playlist/playlist_content_notifier.dart';
import 'interlude_animation_widget.dart';
import 'karaoke_line_text.dart';
import 'lyric_blur.dart';

// 歌词 TextButton 的内边距
const EdgeInsets _kLyricButtonPadding = EdgeInsets.fromLTRB(12, 9, 12, 9);

const double _kIdleMainLineAlpha = 0.55; // 原文/主行
const double _kIdleSecondaryLineAlpha = 0.45; // 翻译、罗马音等次级行

const Duration _kHighlightFadeInDuration = Duration(milliseconds: 160);

// 退场动画触发在高亮已经交给下一行之后
const double _kExitDurationRatio = 0.22;
const Duration _kExitMinDuration = Duration(milliseconds: 260);
const Duration _kExitMaxDuration = Duration(milliseconds: 380);

const Curve _kHighlightFadeCurve = Curves.easeOutCubic;
const Curve _kExitCurve = Curves.easeInOutCubic;

// 歌词跟随播放滚动的动画参数。
// 间奏行折叠时，折叠本身承担了这次滚动的一部分位移（见 _scrollToCurrentLine 的说明），
// 因此两者必须共用同一组参数，否则合成运动会看起来像"跳两次"。
const Duration _kLyricFollowScrollDuration = Duration(milliseconds: 300);
const Curve _kLyricFollowScrollCurve = Curves.easeInOut;

class LyricsWidget extends StatefulWidget {
  final List<LyricLine> lyrics;
  final LyricCredits? credits;
  final int currentIndex;
  final Set<int>? activeIndices;
  final int maxLinesPerLyric; // 普通 LRC 最大行数
  final Set<LyricTextRole> enabledLyricRoles; // 结构化歌词勾选轨道
  final Set<String>? selectedTranslationLanguages; // TTML 选定翻译语言集合
  final Set<String>? selectedPhoneticLanguages; // TTML 选定注音语言集合
  final Function(int index)? onTapLine;

  const LyricsWidget({
    super.key,
    required this.lyrics,
    this.credits,
    required this.currentIndex,
    this.activeIndices,
    this.maxLinesPerLyric = 1,
    this.enabledLyricRoles = LyricTextRole.defaultEnabled,
    this.selectedTranslationLanguages,
    this.selectedPhoneticLanguages,
    this.onTapLine,
  });

  @override
  State<LyricsWidget> createState() => _LyricsWidgetState();
}

class _LyricsWidgetState extends State<LyricsWidget>
    with TickerProviderStateMixin {
  final ItemScrollController _itemScrollController = ItemScrollController();
  final ItemPositionsListener _itemPositionsListener =
      ItemPositionsListener.create();

  double? _lastEstimatedMaxWidth;
  double? _lastFontSize;
  TextAlign? _lastAlignment;
  int? _lastMaxLinesPerLyric;
  Set<LyricTextRole>? _lastEnabledLyricRoles;
  Set<String>? _lastSelectedTranslationLanguages;
  Set<String>? _lastSelectedPhoneticLanguages;
  double? _lastLyricVerticalSpacing;
  int? _lastLyricFontWeight;
  bool? _lastAddLyricPadding;

  bool _isUserScrolling = false; // 标记用户是否在手动滚动
  Timer? _scrollStopTimer; // 滚动停止检测定时器

  final List<GlobalKey> _elasticItemKeys = [];
  final List<double> _elasticItemHeights = [];
  final List<double> _elasticBaseYPositions = [];
  final List<AnimationController> _elasticControllers = [];
  bool _elasticHeightsMeasured = false;
  bool _elasticNeedsMeasure = false;
  bool _elasticPendingJump = true;
  TextScaler? _lastElasticTextScaler;

  // 非当前行的行内容缓存
  final Map<int, _ElasticRowCacheEntry> _elasticRowCache =
      <int, _ElasticRowCacheEntry>{};
  // 正在等待波浪延迟启动弹簧的行索引（未真正开始弹动前不应判定为 atRest）
  final Set<int> _elasticPendingIndices = <int>{};
  int _elasticAnimationGeneration = 0;
  bool _pendingElasticAnimate = false;
  int? _pendingElasticWavePreviousIndex;

  // 最近一次布局用的顶部填充高度
  double _elasticTopPadding = 0;
  bool _isElasticPointerDragging = false;
  bool _didElasticPointerMove = false;

  int _previousIndex = 0;
  bool _hasDuetLines = false;

  Set<int> _activeIndicesFor(LyricsWidget w) =>
      w.activeIndices ??
      (w.currentIndex >= 0 ? <int>{w.currentIndex} : const <int>{});

  Set<int> get _effectiveActiveIndices => _activeIndicesFor(widget);

  bool get _hasCreditsFooter =>
      widget.lyrics.isNotEmpty &&
      widget.credits != null &&
      widget.credits!.isNotEmpty;

  int get _elasticItemCount =>
      widget.lyrics.length + (_hasCreditsFooter ? 1 : 0);

  bool _isFooterElasticIndex(int index) =>
      _hasCreditsFooter && index == widget.lyrics.length;

  static bool _detectDuetLines(List<LyricLine> lyrics) {
    for (final line in lyrics) {
      if (line.isInterlude) continue;
      if (line.isDuet) return true;
      for (final bg in line.backgroundVocals) {
        if (bg.isDuet) return true;
      }
    }
    return false;
  }

  // 当前锚点行高亮的点亮程度
  late final AnimationController _highlightFade;

  // 新进入的非锚点重叠行淡入控制器表（如对唱副声部加入时柔和点亮）
  final Map<int, AnimationController> _enteringLines =
      <int, AnimationController>{};

  // 按行独立的退场动画表：支持重叠对唱行独立退场，并与涟漪波浪延迟同步触发
  final Map<int, _LineExitEntry> _exitingLines = <int, _LineExitEntry>{};

  bool _fadeInScheduled = false;

  int? _fadeInPendingIndex;

  @override
  void initState() {
    super.initState();

    _highlightFade = AnimationController(
      vsync: this,
      duration: _kHighlightFadeInDuration,
      value: 1.0, // 首次进入时直接点亮，不做淡入
    );

    _previousIndex = widget.currentIndex;
    _hasDuetLines = _detectDuetLines(widget.lyrics);

    final settings = context.read<SettingsProvider>();
    if (settings.enableLyricElasticScroll) {
      _resetElasticState();
    }

    // 首次构建后滚动到当前行
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToCurrentLine(instant: true);

      if (settings.enableLyricElasticScroll && _elasticHeightsMeasured) {
        _jumpElasticToCurrent();
      }
    });
  }

  @override
  void dispose() {
    _scrollStopTimer?.cancel();
    _clearEnteringLines();
    _clearExitingLines();
    _highlightFade.dispose();
    _disposeElasticControllers();
    super.dispose();
  }

  // 上一行的退场时长：按它的跨度自适应
  Duration _exitDuration(int index) {
    if (index < 0 || index >= widget.lyrics.length) {
      return _kExitMinDuration;
    }
    final line = widget.lyrics[index];
    final Duration? explicitEnd = line.effectiveEndTime;
    final Duration span;
    if (explicitEnd != null && explicitEnd > line.timestamp) {
      span = explicitEnd - line.timestamp;
    } else if (index + 1 < widget.lyrics.length) {
      span = widget.lyrics[index + 1].timestamp - line.timestamp;
    } else {
      return _kExitMinDuration;
    }
    final double ms = span.inMicroseconds / 1000.0 * _kExitDurationRatio;
    return Duration(
      milliseconds: ms
          .clamp(
            _kExitMinDuration.inMilliseconds.toDouble(),
            _kExitMaxDuration.inMilliseconds.toDouble(),
          )
          .round(),
    );
  }

  void _clearEnteringLines() {
    for (final controller in _enteringLines.values) {
      controller.dispose();
    }
    _enteringLines.clear();
  }

  void _cancelEnteringLine(int index) {
    final controller = _enteringLines.remove(index);
    controller?.dispose();
  }

  void _startEnterFade(int index) {
    _cancelEnteringLine(index);
    if (index < 0 || index >= widget.lyrics.length) return;
    if (widget.lyrics[index].isInterlude) return;

    final controller = AnimationController(
      vsync: this,
      duration: _kHighlightFadeInDuration,
      value: 0.0,
    );
    controller.addStatusListener((status) {
      if (status != AnimationStatus.completed) return;
      if (_enteringLines[index] != controller) return;
      _enteringLines.remove(index);
      controller.dispose();
      if (mounted) {
        setState(() {});
      }
    });
    _enteringLines[index] = controller;
    controller.animateTo(
      1.0,
      duration: _kHighlightFadeInDuration,
      curve: _kHighlightFadeCurve,
    );
  }

  void _clearExitingLines() {
    for (final entry in _exitingLines.values) {
      entry.controller.dispose();
    }
    _exitingLines.clear();
  }

  void _cancelExitingLine(int index) {
    final entry = _exitingLines.remove(index);
    if (entry == null) return;
    entry.controller.dispose();
  }

  void _enqueueExitFade(int index, {required double startValue}) {
    _cancelExitingLine(index);
    if (index < 0 || index >= widget.lyrics.length) return;
    if (widget.lyrics[index].isInterlude) return;
    final clampedStart = startValue.clamp(0.0, 1.0);
    if (clampedStart <= 0.0) return;

    final duration = _exitDuration(index);
    final controller = AnimationController(
      vsync: this,
      duration: duration,
      value: clampedStart,
    );
    final entry = _LineExitEntry(controller: controller, duration: duration);
    controller.addStatusListener((status) {
      if (status != AnimationStatus.dismissed) return;
      if (_exitingLines[index] != entry) return;
      _exitingLines.remove(index);
      controller.dispose();
      if (mounted) {
        _elasticNeedsMeasure = true;
        setState(() {});
      }
    });

    _exitingLines[index] = entry;
    controller.animateBack(0.0, duration: duration, curve: _kExitCurve);
  }

  void _scheduleHighlightFadeIn() {
    // 从换行到控制器清零之间有一帧空窗，这期间 build 先按 0 画
    _fadeInPendingIndex = widget.currentIndex;
    if (_fadeInScheduled) return;
    _fadeInScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fadeInScheduled = false;
      if (!mounted) return;
      _fadeInPendingIndex = null;
      _highlightFade.value = 0.0;
      _highlightFade.animateTo(
        1.0,
        duration: _kHighlightFadeInDuration,
        curve: _kHighlightFadeCurve,
      );
    });
  }

  double get _currentLineHighlightFactor {
    if (_fadeInPendingIndex == widget.currentIndex) return 0.0;
    return _highlightFade.value;
  }

  // 直接点亮（换歌等场景），不做淡入
  void _scheduleHighlightFadeToLit() {
    _fadeInPendingIndex = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _highlightFade.value = 1.0;
    });
  }

  // 直接监听滚轮判断用户是否手动滚动
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      if (!_isUserScrolling) {
        setState(() {
          _isUserScrolling = true;
        });
      }

      _scrollStopTimer?.cancel();
      _scrollStopTimer = Timer(const Duration(milliseconds: 1000), () {
        if (mounted) {
          setState(() {
            _isUserScrolling = false;
          });
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant LyricsWidget oldWidget) {
    super.didUpdateWidget(oldWidget);

    // 当歌词列表发生变化时（如切换歌曲），优先重置状态并跳到当前位置
    if (widget.lyrics != oldWidget.lyrics) {
      _hasDuetLines = _detectDuetLines(widget.lyrics);
      _clearEnteringLines();
      _clearExitingLines();
      _resetElasticState();
      _previousIndex = widget.currentIndex;
      // 使用微延迟确保在新歌词加载后执行滚动
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.currentIndex <= 0 && _itemScrollController.isAttached) {
          _itemScrollController.jumpTo(index: 0, alignment: 0.0);
        } else {
          _scrollToCurrentLine(instant: true);
        }
        if (_elasticHeightsMeasured) {
          _jumpElasticToCurrent();
        }
      });
      // 直接点亮，不播放淡入
      _scheduleHighlightFadeToLit();
      return;
    }

    if (widget.credits != oldWidget.credits) {
      if (_elasticControllers.length != _elasticItemCount) {
        _resetElasticState();
      } else {
        _elasticRowCache.remove(widget.lyrics.length);
        _elasticNeedsMeasure = true;
      }
    }

    final Set<int> oldActive = _activeIndicesFor(oldWidget);
    final Set<int> newActive = _activeIndicesFor(widget);
    final Set<int> exitedIndices = oldActive.difference(newActive);
    final Set<int> enteredIndices = newActive.difference(oldActive);

    // 若某行重新进入活跃状态（例如快速回拖），取消它未完成的退场动画
    for (final idx in enteredIndices) {
      _cancelExitingLine(idx);
    }
    // 正在退出的行先拿到其当前真实亮度，并清理未完成的淡入动画
    final exitingStartValues = <int, double>{};
    for (final idx in exitedIndices) {
      final enteringCtrl = _enteringLines[idx];
      if (enteringCtrl != null) {
        exitingStartValues[idx] = enteringCtrl.value;
        _cancelEnteringLine(idx);
      } else if (idx == oldWidget.currentIndex) {
        exitingStartValues[idx] = _highlightFade.value;
      } else {
        exitingStartValues[idx] = 1.0;
      }
    }

    final bool currentChanged = widget.currentIndex != oldWidget.currentIndex;
    final bool activeChanged = !setEquals(oldActive, newActive);

    if (currentChanged) {
      final int previousIndex = oldWidget.currentIndex;
      final bool isJump = (widget.currentIndex - previousIndex).abs() > 7;

      // AnimatedSize 收起间奏行的高度 h 时，它后面的内容整体上移 h，
      // 于是下一行正好接过间奏行原来的位置：滚动目标 = 间奏行当前所在位置
      // 剩下的位移由折叠补齐（同样的时长与曲线，合成一次平滑移动）
      final bool interludeHandoff =
          widget.currentIndex == previousIndex + 1 &&
          previousIndex >= 0 &&
          previousIndex < widget.lyrics.length &&
          widget.lyrics[previousIndex].isInterlude;

      _applyElasticInterludeHeights();
      // 统一在 _measureElasticItems 中先量准新高度（含背景人声展开/收起）再触发一次波浪动画，
      // 避免两次 _animateElasticToCurrent 互相打断造成进场卡顿
      _elasticNeedsMeasure = true;
      _pendingElasticAnimate = true;
      _pendingElasticWavePreviousIndex = previousIndex;
      _scrollToCurrentLine(
        targetIndex: interludeHandoff ? previousIndex : null,
      );

      if (!_isUserScrolling && _hasElasticItems) {
        final int pendingTarget = _elasticTargetIndex;
        if (pendingTarget >= 0) {
          _elasticPendingIndices.add(pendingTarget);
        }
        for (final idx in exitedIndices) {
          if (idx >= 0 && idx < widget.lyrics.length) {
            _elasticPendingIndices.add(idx);
          }
        }
      }

      _previousIndex = oldWidget.currentIndex;

      // 所有退出的行（顺序上一行或同时结束的重叠行）立即以原版 easeInOutCubic 平滑退场
      if (!isJump) {
        for (final idx in exitedIndices) {
          _enqueueExitFade(idx, startValue: exitingStartValues[idx] ?? 1.0);
        }
      } else {
        _clearEnteringLines();
        _clearExitingLines();
      }

      // 只有锚点本身是“新进入”的行才播放淡入；若它之前已在重叠高亮中（如 L14 从非锚点升为锚点），
      // 保持全亮不重新暗闪
      if (enteredIndices.contains(widget.currentIndex)) {
        _cancelEnteringLine(widget.currentIndex);
        _scheduleHighlightFadeIn();
      } else if (newActive.contains(widget.currentIndex)) {
        _cancelEnteringLine(widget.currentIndex);
        _scheduleHighlightFadeToLit();
      }

      // 新进入的非锚点重叠行（例如对唱同步加入的下一句）播放柔和淡入
      if (!isJump) {
        for (final idx in enteredIndices) {
          if (idx != widget.currentIndex) {
            _startEnterFade(idx);
          }
        }
      }
    } else if (activeChanged) {
      // 只要有行展开或收起了背景人声，就需要立刻重测弹性高度并原地平滑补齐间距（不打断主波浪）
      final bool bgLineChanged =
          exitedIndices.any(
            (i) =>
                i >= 0 &&
                i < widget.lyrics.length &&
                widget.lyrics[i].backgroundVocals.isNotEmpty,
          ) ||
          enteredIndices.any(
            (i) =>
                i >= 0 &&
                i < widget.lyrics.length &&
                widget.lyrics[i].backgroundVocals.isNotEmpty,
          );

      // currentIndex 未变但重叠活跃行发生变化（例如对唱副声部加入或退出）
      for (final idx in exitedIndices) {
        _enqueueExitFade(idx, startValue: exitingStartValues[idx] ?? 1.0);
      }

      for (final idx in enteredIndices) {
        if (idx == widget.currentIndex) {
          _scheduleHighlightFadeIn();
        } else {
          _startEnterFade(idx);
        }
      }

      if (bgLineChanged) {
        _elasticNeedsMeasure = true;
      }
    }
  }

  // 滚动方法
  void _scrollToCurrentLine({bool instant = false, int? targetIndex}) {
    if (!mounted || !_itemScrollController.isAttached) return;

    final int index = targetIndex ?? widget.currentIndex;

    // 检查索引是否有效
    if (index < 0 || index >= widget.lyrics.length) {
      return;
    }

    // 获取设置
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    final addLyricPadding = settings.addLyricPadding;
    // 计算实际滚动到的索引（考虑填充项偏移）
    final int actualIndex = addLyricPadding ? index + 1 : index;

    if (instant) {
      _itemScrollController.jumpTo(index: actualIndex, alignment: 0.0);
    } else {
      _itemScrollController.scrollTo(
        index: actualIndex,
        duration: _kLyricFollowScrollDuration,
        curve: _kLyricFollowScrollCurve,
        alignment: 0.38, // 0.38 看起来更顺眼一点
      );
    }
  }

  // 处理逐字歌词：整行一个段落（KaraokeLineText），不再用 WidgetSpan
  Widget _buildMultiLineKaraokeRichText(
    List<List<LyricToken>> multiLineTokens,
    double fontSize,
    FontWeight fontWeight,
    double highlightFactor,
    ColorScheme colorScheme, {
    TextAlign? textAlign,
    bool forceSecondary = false,
    bool isBackgroundVocal = false,
    double blurSigma = 0.0,
    bool enableFloating = true,
  }) {
    // 获取当前播放位置和播放状态
    final playlistNotifier = Provider.of<PlaylistContentNotifier>(
      context,
      listen: false,
    );
    final currentPosition = playlistNotifier.currentPosition;
    final isPlaying = playlistNotifier.isPlaying;
    final TextAlign resolvedAlign =
        textAlign ?? _lastAlignment ?? TextAlign.center;

    final List<Widget> lines = [];

    for (int lineIndex = 0; lineIndex < multiLineTokens.length; lineIndex++) {
      final List<LyricToken> tokens = multiLineTokens[lineIndex];

      // forceSecondary：强制使用次级样式（如罗马音行）
      final bool isSecondaryLine = forceSecondary || lineIndex > 0;

      // 两层样式只差颜色
      final TextStyle baseStyle = _lyricTextStyle(
        highlightFactor: 0.0,
        isSecondaryLine: isSecondaryLine,
        isBackgroundVocal: isBackgroundVocal,
        fontSize: fontSize,
        fontWeight: fontWeight,
        colorScheme: colorScheme,
        blurSigma: blurSigma,
      );
      final TextStyle highlightStyle = _lyricTextStyle(
        highlightFactor: highlightFactor,
        isSecondaryLine: isSecondaryLine,
        isBackgroundVocal: isBackgroundVocal,
        fontSize: fontSize,
        fontWeight: fontWeight,
        colorScheme: colorScheme,
        blurSigma: blurSigma,
      );

      lines.add(
        KaraokeLineText(
          tokens: tokens,
          baseStyle: baseStyle,
          highlightStyle: highlightStyle,
          currentTime: currentPosition,
          isPlaying: isPlaying,
          textAlign: resolvedAlign,
          highlightFactor: highlightFactor,
          // 只有主唱主行参与上浮与辉光
          enableFloating:
              enableFloating && !isSecondaryLine && !isBackgroundVocal,
          glow: (isSecondaryLine || isBackgroundVocal)
              ? null
              : _lyricGlowStyle(colorScheme),
        ),
      );

      // 如果不是最后一行，添加一些间距
      if (lineIndex < multiLineTokens.length - 1) {
        lines.add(const SizedBox(height: 6));
      }
    }

    // 根据文本对齐方式设置Column的对齐方式
    CrossAxisAlignment columnAlignment = CrossAxisAlignment.start;
    if (resolvedAlign == TextAlign.center) {
      columnAlignment = CrossAxisAlignment.center;
    } else if (resolvedAlign == TextAlign.right) {
      columnAlignment = CrossAxisAlignment.end;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: columnAlignment, // 容器对齐
      children: lines,
    );
  }

  // 间奏行只有在播放到它时才占位
  bool _isCollapsedInterlude(int index) =>
      index >= 0 &&
      index < widget.lyrics.length &&
      index != widget.currentIndex &&
      widget.lyrics[index].isInterlude;

  List<int> _buildVisualRanks() {
    final List<int> ranks = List<int>.filled(widget.lyrics.length, 0);
    int rank = 0;
    for (int i = 0; i < widget.lyrics.length; i++) {
      ranks[i] = rank;
      if (!_isCollapsedInterlude(i)) rank++;
    }
    return ranks;
  }

  int _visualDistance(int index, List<int> visualRanks) {
    if (index < 0 || index >= visualRanks.length) return 0;
    final active = _effectiveActiveIndices;
    if (active.isNotEmpty) {
      int minRank = visualRanks.length;
      int maxRank = 0;
      for (final idx in active) {
        if (idx < 0 || idx >= visualRanks.length) continue;
        final r = visualRanks[idx];
        if (r < minRank) minRank = r;
        if (r > maxRank) maxRank = r;
      }
      if (minRank <= maxRank) {
        final r = visualRanks[index];
        if (r < minRank) return minRank - r;
        if (r > maxRank) return r - maxRank;
        return 0;
      }
    }
    final int currentIndex = widget.currentIndex;
    final int currentRank =
        currentIndex >= 0 && currentIndex < visualRanks.length
        ? visualRanks[currentIndex]
        : 0;
    return (visualRanks[index] - currentRank).abs();
  }

  int _visualDistanceForFooter(List<int> visualRanks) {
    if (visualRanks.isEmpty) return 0;
    final int lastIdx = widget.lyrics.length - 1;
    final int footerRank =
        visualRanks[lastIdx] + (_isCollapsedInterlude(lastIdx) ? 0 : 1);
    final active = _effectiveActiveIndices;
    if (active.isNotEmpty) {
      int maxRank = 0;
      bool found = false;
      for (final idx in active) {
        if (idx < 0 || idx >= visualRanks.length) continue;
        final r = visualRanks[idx];
        if (!found || r > maxRank) {
          maxRank = r;
          found = true;
        }
      }
      if (found) {
        return math.max(0, footerRank - maxRank);
      }
    }
    final int currentIndex = widget.currentIndex;
    final int currentRank =
        currentIndex >= 0 && currentIndex < visualRanks.length
        ? visualRanks[currentIndex]
        : 0;
    return math.max(0, footerRank - currentRank);
  }

  double _calculateFooterBlurSigma(
    int distance,
    bool shouldBlur,
    double blurStrength,
  ) {
    // 唱到最后一句（或手动滚动）时保持清晰，方便阅读创作者信息；更远处柔和参与梯度模糊
    if (!shouldBlur || distance <= 1) return 0.0;
    return _calculateSigma(distance - 1, shouldBlur, false, blurStrength);
  }

  // 间奏行展开时的高度
  double _interludeRowHeight(double fontSize, double lyricVerticalSpacing) =>
      fontSize * 1.5 + (lyricVerticalSpacing + 0.4 * (fontSize / 2)) * 2;

  // 把间奏行当前该有多高提前写进弹性布局
  void _applyElasticInterludeHeights() {
    if (_elasticItemHeights.length != _elasticItemCount) return;

    final double fontSize = _lastFontSize ?? 20.0;
    final double spacing = _lastLyricVerticalSpacing ?? 6.0;
    final double expandedHeight = _interludeRowHeight(fontSize, spacing);

    bool changed = false;
    for (int i = 0; i < widget.lyrics.length; i++) {
      if (!widget.lyrics[i].isInterlude) continue;
      final double height = i == widget.currentIndex ? expandedHeight : 0.0;
      if ((_elasticItemHeights[i] - height).abs() > 0.5) {
        _elasticItemHeights[i] = height;
        changed = true;
      }
    }

    if (changed) {
      _rebuildElasticBasePositions(topPadding: _elasticTopPadding);
    }
  }

  // 目标 sigma：只由"这行离当前行几行"决定；
  // 实际显示值由 AnimatedLyricBlur 补间过去（换行、跳转、结束手动滚动、改设置
  // 都会走过渡，而不是在一帧内换样式）。
  double _calculateSigma(
    int distance,
    bool shouldBlur,
    bool isCurrent,
    double blurStrength,
  ) {
    if (!shouldBlur || isCurrent || distance <= 0) return 0.0;

    const int maxDistance = 5;
    final double normalizedDistance = (distance / maxDistance).clamp(0.0, 1.0);
    return math.pow(normalizedDistance, 0.8).toDouble() * blurStrength;
  }

  // 长音节辉光：字比背景亮就往白里晕，比背景暗就往黑里晕
  LyricGlowStyle? _lyricGlowStyle(ColorScheme colorScheme) {
    final double gap =
        colorScheme.primary.computeLuminance() -
        colorScheme.surface.computeLuminance();
    if (gap > 0.15) {
      return LyricGlowStyle(
        color: Color.lerp(colorScheme.primary, Colors.white, 0.72)!,
        peakAlpha: 0.42,
        radiusEm: 0.15,
        haloEm: 0.30,
      );
    }
    if (gap < -0.15) {
      return LyricGlowStyle(
        color: Color.lerp(colorScheme.primary, Colors.black, 0.25)!,
        peakAlpha: 0.18,
        radiusEm: 0.09,
      );
    }
    return null;
  }

  TextStyle _lyricTextStyle({
    required double highlightFactor,
    required bool isSecondaryLine,
    bool isBackgroundVocal = false,
    required double fontSize,
    required FontWeight fontWeight,
    required ColorScheme colorScheme,
    double blurSigma = 0.0,
  }) {
    final double lineFontSize;
    final Color idleColor;
    final Color litColor;

    if (isBackgroundVocal) {
      lineFontSize = isSecondaryLine ? fontSize * 0.64 : fontSize * 0.74;
      idleColor = colorScheme.onSurfaceVariant.withValues(
        alpha: isSecondaryLine ? 0.34 : 0.42,
      );
      litColor = colorScheme.primary.withValues(
        alpha: isSecondaryLine ? 0.72 : 0.82,
      );
    } else {
      lineFontSize = isSecondaryLine ? fontSize * 0.88 : fontSize;
      idleColor = isSecondaryLine
          ? colorScheme.onSurfaceVariant.withValues(
              alpha: _kIdleSecondaryLineAlpha,
            )
          : colorScheme.onSurfaceVariant.withValues(alpha: _kIdleMainLineAlpha);
      litColor = isSecondaryLine
          ? colorScheme.primary.withValues(alpha: 0.88)
          : colorScheme.primary;
    }
    final Color lineColor = Color.lerp(idleColor, litColor, highlightFactor)!;

    return buildLyricTextStyle(
      lineColor: lineColor,
      fontSize: lineFontSize,
      fontWeight: fontWeight,
      blurSigma: blurSigma,
    );
  }

  Widget _buildStaticLyricText({
    required String text,
    required TextAlign lyricAlignment,
    required TextStyle style,
  }) {
    return Text(
      text,
      textAlign: lyricAlignment,
      style: style,
      // textHeightBehavior: const TextHeightBehavior(
      //   applyHeightToFirstAscent: false,
      //   applyHeightToLastDescent: false,
      // ),
    );
  }

  Widget _buildBackgroundVocalsSection({
    required int lyricIndex,
    required List<LyricLine> backgroundVocals,
    required bool isActive,
    required Animation<double>? exitAnimation,
    required bool isLeading,
    required bool isElasticMode,
    required TextAlign fallbackAlignment,
    required double fontSize,
    required FontWeight fontWeight,
    required ColorScheme colorScheme,
    required double blurSigma,
    required Duration blurDuration,
    required Curve blurCurve,
    required Duration blurDelay,
    required Widget Function(Widget Function(double factor) builder)
    withHighlight,
  }) {
    if (backgroundVocals.isEmpty) return const SizedBox.shrink();

    final bool isExitingOnly = !isActive && exitAnimation != null;
    if (!isActive && !isExitingOnly) {
      if (isElasticMode) return const SizedBox.shrink();
      return AnimatedSize(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeInOutCubic,
        alignment: isLeading ? Alignment.bottomCenter : Alignment.topCenter,
        child: const SizedBox.shrink(),
      );
    }

    final TextAlign primaryBgAlign = _hasDuetLines
        ? (backgroundVocals.first.isDuet ? TextAlign.right : TextAlign.left)
        : fallbackAlignment;
    final Alignment scaleAnchor = _getAlignmentFromTextAlign(primaryBgAlign);

    final children = <Widget>[];
    final int maxBgLines = widget.maxLinesPerLyric.clamp(1, 3);

    for (var bgIdx = 0; bgIdx < backgroundVocals.length; bgIdx++) {
      final bg = backgroundVocals[bgIdx];
      final TextAlign bgAlign = _hasDuetLines
          ? (bg.isDuet ? TextAlign.right : TextAlign.left)
          : fallbackAlignment;

      final Map<int, int> bgTokenMap = {};
      if (bg.isKaraoke && bg.karaokeTextIndices != null) {
        for (int k = 0; k < bg.karaokeTextIndices!.length; k++) {
          final int textIndex = bg.karaokeTextIndices![k];
          if (textIndex >= 0 && k < bg.tokens!.length) {
            bgTokenMap[textIndex] = k;
          }
        }
      }

      final bgRows = <Widget>[];
      final List<int> visibleBgIndices = bg.hasStructuredRoles
          ? resolveVisibleSubLineIndices(
              bg,
              enabledRoles: widget.enabledLyricRoles,
              selectedTranslationLanguages: widget.selectedTranslationLanguages,
              selectedPhoneticLanguages: widget.selectedPhoneticLanguages,
              fallbackMaxLines: maxBgLines,
            )
          : [for (int i = 0; i < math.min(bg.texts.length, maxBgLines); i++) i];

      for (int pos = 0; pos < visibleBgIndices.length; pos++) {
        final int i = visibleBgIndices[pos];
        final int? tokenGroupIdx = bgTokenMap[i];
        final bool isSecondary = bg.hasStructuredRoles
            ? pos > 0
            : (i > 0 || (tokenGroupIdx != null && tokenGroupIdx > 0));

        final Widget rowWidget;
        if (tokenGroupIdx != null) {
          final tokens = bg.tokens![tokenGroupIdx];
          rowWidget = AnimatedLyricBlur(
            targetSigma: blurSigma,
            duration: blurDuration,
            curve: blurCurve,
            delay: blurDelay,
            builder: (double sigma) => withHighlight(
              (double factor) => _buildMultiLineKaraokeRichText(
                [tokens],
                fontSize,
                fontWeight,
                factor,
                colorScheme,
                textAlign: bgAlign,
                forceSecondary: isSecondary,
                isBackgroundVocal: true,
                enableFloating: false,
                blurSigma: sigma,
              ),
            ),
          );
        } else {
          rowWidget = AnimatedLyricBlur(
            targetSigma: blurSigma,
            duration: blurDuration,
            curve: blurCurve,
            delay: blurDelay,
            builder: (double sigma) => withHighlight(
              (double factor) => _buildStaticLyricText(
                text: bg.texts[i],
                lyricAlignment: bgAlign,
                style: _lyricTextStyle(
                  highlightFactor: factor,
                  isSecondaryLine: isSecondary,
                  isBackgroundVocal: true,
                  fontSize: fontSize,
                  fontWeight: fontWeight,
                  colorScheme: colorScheme,
                  blurSigma: sigma,
                ),
              ),
            ),
          );
        }

        if (pos > 0) {
          bgRows.add(const SizedBox(height: 3));
        }
        bgRows.add(rowWidget);
      }

      if (bgRows.isNotEmpty) {
        if (children.isNotEmpty) {
          children.add(const SizedBox(height: 4));
        }
        children.addAll(bgRows);
      }
    }

    final Widget bgColumn = Padding(
      padding: EdgeInsets.only(
        top: isLeading ? 0 : 6,
        bottom: isLeading ? 6 : 0,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );

    if (isExitingOnly) {
      final Widget animatedExitChild = AnimatedBuilder(
        animation: exitAnimation,
        child: bgColumn,
        builder: (context, child) {
          // exitAnimation 本身已使用 Curves.easeOutCubic，不再二次套缓动避免透明度滞留
          final double v = exitAnimation.value.clamp(0.0, 1.0);
          final double dy = (isLeading ? 5.0 : -5.0) * (1.0 - v);
          final double scale = 0.94 + 0.06 * v;
          final Widget transformed = Opacity(
            opacity: v,
            child: Transform.translate(
              offset: Offset(0, dy),
              child: Transform.scale(
                scale: scale,
                alignment: scaleAnchor,
                child: child,
              ),
            ),
          );
          if (isElasticMode) {
            return transformed;
          }
          // 普通列表同步收起高度与透明度
          return ClipRect(
            child: Align(
              alignment: isLeading
                  ? Alignment.bottomCenter
                  : Alignment.topCenter,
              heightFactor: v,
              child: transformed,
            ),
          );
        },
      );

      if (isElasticMode) {
        // 弹性模式下退场瞬间释放布局高度（避免留白），同时在 OverflowBox 内随退场平滑淡出收拢
        return SizedBox(
          height: 0,
          child: OverflowBox(
            alignment: isLeading ? Alignment.bottomCenter : Alignment.topCenter,
            minHeight: 0,
            maxHeight: 240,
            child: animatedExitChild,
          ),
        );
      }
      return animatedExitChild;
    }

    // 活跃进场：柔和缩放 + 轻推位移 + 淡入
    final Widget enterAnimated = TweenAnimationBuilder<double>(
      key: ValueKey('bg_enter_${lyricIndex}_${isLeading ? 'pre' : 'post'}'),
      tween: Tween<double>(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) {
        final double dy = (isLeading ? 5.0 : -5.0) * (1.0 - t);
        final double scale = 0.95 + 0.05 * t;
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, dy),
            child: Transform.scale(
              scale: scale,
              alignment: scaleAnchor,
              child: child,
            ),
          ),
        );
      },
      child: bgColumn,
    );

    if (isElasticMode) {
      return enterAnimated;
    }

    return AnimatedSize(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      alignment: isLeading ? Alignment.bottomCenter : Alignment.topCenter,
      child: enterAnimated,
    );
  }

  Widget _buildLyricItem({
    required int lyricIndex,
    required int distance,
    required double maxWidth,
    required double fontSize,
    required FontWeight fontWeight,
    required double lyricVerticalSpacing,
    required TextAlign lyricAlignment,
    required bool shouldBlur,
    required ColorScheme colorScheme,
    required double blurStrength,
    bool enableFloating = true,
    bool isElasticMode = false,
    Duration blurDuration = kLyricBlurTransitionDuration,
    Curve blurCurve = kLyricBlurTransitionCurve,
    Duration blurDelay = Duration.zero,
  }) {
    final line = widget.lyrics[lyricIndex];
    final bool isCurrent = lyricIndex == widget.currentIndex;
    final bool isActive = _effectiveActiveIndices.contains(lyricIndex);
    final _LineExitEntry? exitEntry = isActive
        ? null
        : _exitingLines[lyricIndex];
    final bool isExiting = exitEntry != null;

    // 存在对唱歌词时自动采用左右分栏，否则遵从全局对齐设置
    final TextAlign effectiveAlignment = _hasDuetLines
        ? (line.isDuet ? TextAlign.right : TextAlign.left)
        : lyricAlignment;

    // 本行的目标模糊强度；活跃中的重叠行始终清晰
    final double blurSigma = _calculateSigma(
      distance,
      shouldBlur,
      isActive,
      blurStrength,
    );

    // 当前活跃锚点行跟着点亮动画；新加入的重叠行跟着独立淡入；其余活跃行保持全亮；退场行跟着退场控制器；其余行暗色
    final AnimationController? enteringCtrl = isActive
        ? _enteringLines[lyricIndex]
        : null;
    Widget withHighlight(Widget Function(double factor) builder) {
      if (isActive && isCurrent) {
        return AnimatedBuilder(
          animation: _highlightFade,
          builder: (BuildContext context, Widget? _) =>
              builder(_currentLineHighlightFactor),
        );
      }
      if (isActive && enteringCtrl != null) {
        return AnimatedBuilder(
          animation: enteringCtrl,
          builder: (BuildContext context, Widget? _) =>
              builder(enteringCtrl.value),
        );
      }
      if (isActive) {
        return builder(1.0);
      }
      if (exitEntry != null) {
        return AnimatedBuilder(
          animation: exitEntry.controller,
          builder: (BuildContext context, Widget? _) =>
              builder(exitEntry.controller.value),
        );
      }
      return builder(0.0);
    }

    final List<Widget> columnChildren = [];
    int renderedLines = 0;
    final int maxAllowed = widget.maxLinesPerLyric;

    // 拆分前置与后置背景人声
    final List<LyricLine> leadingBg = line.backgroundVocals.isEmpty
        ? const <LyricLine>[]
        : line.backgroundVocals
              .where((bg) => bg.timestamp < line.timestamp)
              .toList(growable: false);
    final List<LyricLine> trailingBg = line.backgroundVocals.isEmpty
        ? const <LyricLine>[]
        : line.backgroundVocals
              .where((bg) => bg.timestamp >= line.timestamp)
              .toList(growable: false);

    if (!line.isInterlude && leadingBg.isNotEmpty) {
      columnChildren.add(
        _buildBackgroundVocalsSection(
          lyricIndex: lyricIndex,
          backgroundVocals: leadingBg,
          isActive: isActive,
          exitAnimation: exitEntry?.controller,
          isLeading: true,
          isElasticMode: isElasticMode,
          fallbackAlignment: effectiveAlignment,
          fontSize: fontSize,
          fontWeight: fontWeight,
          colorScheme: colorScheme,
          blurSigma: blurSigma,
          blurDuration: blurDuration,
          blurCurve: blurCurve,
          blurDelay: blurDelay,
          withHighlight: withHighlight,
        ),
      );
    }

    if (line.isInterlude) {
      // 间奏逻辑延后到最后处理，因为它需要直接包裹整个 Padding
    } else if (line.hasStructuredRoles) {
      // 结构化歌词（AWLRC / KRC / QRC / YRC / TTML / 网络歌词）：按勾选角色与选定语言过滤
      final Map<int, int> textIndexToTokenGroup = {};
      if (line.isKaraoke && line.karaokeTextIndices != null) {
        for (int k = 0; k < line.karaokeTextIndices!.length; k++) {
          final int textIndex = line.karaokeTextIndices![k];
          if (textIndex >= 0 && k < line.tokens!.length) {
            textIndexToTokenGroup[textIndex] = k;
          }
        }
      }

      final List<int> visibleIndices = resolveVisibleSubLineIndices(
        line,
        enabledRoles: widget.enabledLyricRoles,
        selectedTranslationLanguages: widget.selectedTranslationLanguages,
        selectedPhoneticLanguages: widget.selectedPhoneticLanguages,
        fallbackMaxLines: maxAllowed,
      );

      for (int pos = 0; pos < visibleIndices.length; pos++) {
        final int i = visibleIndices[pos];
        final int? tokenGroupIndex = textIndexToTokenGroup[i];
        // 首条可见行采用主样式（隐藏原文仅看翻译/注音时依然保持清晰主字号与高亮）
        final bool isSecondaryLine = pos > 0;

        final Widget lineWidget;
        if (tokenGroupIndex != null && (isActive || isExiting)) {
          final List<LyricToken> tokens = line.tokens![tokenGroupIndex];
          lineWidget = AnimatedLyricBlur(
            targetSigma: blurSigma,
            duration: blurDuration,
            curve: blurCurve,
            delay: blurDelay,
            builder: (double sigma) => withHighlight(
              (double factor) => _buildMultiLineKaraokeRichText(
                [tokens],
                fontSize,
                fontWeight,
                factor,
                colorScheme,
                textAlign: effectiveAlignment,
                forceSecondary: isSecondaryLine,
                enableFloating: enableFloating,
                blurSigma: sigma,
              ),
            ),
          );
        } else {
          final String displayText = tokenGroupIndex != null
              ? KaraokeLineText.displayTextOf(line.tokens![tokenGroupIndex])
              : line.texts[i];
          lineWidget = AnimatedLyricBlur(
            targetSigma: blurSigma,
            duration: blurDuration,
            curve: blurCurve,
            delay: blurDelay,
            builder: (double sigma) => withHighlight(
              (double factor) => _buildStaticLyricText(
                text: displayText,
                lyricAlignment: effectiveAlignment,
                style: _lyricTextStyle(
                  highlightFactor: factor,
                  isSecondaryLine: isSecondaryLine,
                  fontSize: fontSize,
                  fontWeight: fontWeight,
                  colorScheme: colorScheme,
                  blurSigma: sigma,
                ),
              ),
            ),
          );
        }

        if (pos > 0) {
          columnChildren.add(const SizedBox(height: 6));
        }
        renderedLines++;
        columnChildren.add(lineWidget);
      }
    } else if (line.isKaraoke && line.karaokeTextIndices != null) {
      // 有精确索引映射时按 texts 顺序遍历，逐行判断类型
      // 解析器用 -1 标记"有 tokens 但没有对应 texts 行"的 token 组
      // 这里要跳过，避免它去认领别的歌词行
      final Map<int, int> textIndexToTokenGroup = {};
      for (int k = 0; k < line.karaokeTextIndices!.length; k++) {
        final int textIndex = line.karaokeTextIndices![k];
        if (textIndex >= 0 && k < line.tokens!.length) {
          textIndexToTokenGroup[textIndex] = k;
        }
      }

      bool firstChild = true;

      for (
        int i = 0;
        i < line.texts.length && renderedLines < maxAllowed;
        i++
      ) {
        final int? tokenGroupIndex = textIndexToTokenGroup[i];

        Widget lineWidget;

        if (tokenGroupIndex != null && (isActive || isExiting)) {
          // 当前活跃行 / 正在退场的上一行：渲染为逐字动画效果
          final bool isSecondaryKaraoke = tokenGroupIndex > 0;
          final List<LyricToken> tokens = line.tokens![tokenGroupIndex];
          lineWidget = AnimatedLyricBlur(
            targetSigma: blurSigma,
            duration: blurDuration,
            curve: blurCurve,
            delay: blurDelay,
            builder: (double sigma) => withHighlight(
              (double factor) => _buildMultiLineKaraokeRichText(
                [tokens],
                fontSize,
                fontWeight,
                factor,
                colorScheme,
                textAlign: effectiveAlignment,
                forceSecondary: isSecondaryKaraoke,
                enableFloating: enableFloating,
                blurSigma: sigma,
              ),
            ),
          );
        } else {
          // 非高亮行，或该行是翻译行：渲染为静态文本
          final bool isSecondaryLine =
              tokenGroupIndex == null || tokenGroupIndex > 0;
          final String displayText = tokenGroupIndex != null
              ? KaraokeLineText.displayTextOf(line.tokens![tokenGroupIndex])
              : line.texts[i];
          lineWidget = AnimatedLyricBlur(
            targetSigma: blurSigma,
            duration: blurDuration,
            curve: blurCurve,
            delay: blurDelay,
            builder: (double sigma) => withHighlight(
              (double factor) => _buildStaticLyricText(
                text: displayText,
                lyricAlignment: effectiveAlignment,
                style: _lyricTextStyle(
                  highlightFactor: factor,
                  isSecondaryLine: isSecondaryLine,
                  fontSize: fontSize,
                  fontWeight: fontWeight,
                  colorScheme: colorScheme,
                  blurSigma: sigma,
                ),
              ),
            ),
          );
        }

        if (!firstChild) {
          columnChildren.add(const SizedBox(height: 6));
        }
        firstChild = false;
        renderedLines++;

        columnChildren.add(lineWidget);
      }
    } else if ((isActive || isExiting) && line.isKaraoke) {
      // 没有 karaokeTextIndices 时，沿用原有的批量渲染逻辑
      final int karaokeCount = line.tokens!.length;
      final int linesToTake = (karaokeCount > maxAllowed)
          ? maxAllowed
          : karaokeCount;
      final List<List<LyricToken>> tokensToRender = line.tokens!
          .take(linesToTake)
          .toList();

      renderedLines += linesToTake;

      columnChildren.add(
        AnimatedLyricBlur(
          targetSigma: blurSigma,
          duration: blurDuration,
          curve: blurCurve,
          delay: blurDelay,
          builder: (double sigma) => withHighlight(
            (double factor) => _buildMultiLineKaraokeRichText(
              tokensToRender,
              enableFloating: enableFloating,
              fontSize,
              fontWeight,
              factor,
              colorScheme,
              textAlign: effectiveAlignment,
              blurSigma: sigma,
            ),
          ),
        ),
      );
    } else {
      final int karaokeCount = (line.tokens != null) ? line.tokens!.length : 0;
      final int mainLinesLimit = (karaokeCount > 0 ? karaokeCount : 1);
      final int linesToTake = (mainLinesLimit > maxAllowed)
          ? maxAllowed
          : mainLinesLimit;

      for (int i = 0; i < linesToTake && i < line.texts.length; i++) {
        renderedLines++;

        final bool isSecondaryLine = i > 0;

        final Widget staticText = AnimatedLyricBlur(
          targetSigma: blurSigma,
          duration: blurDuration,
          curve: blurCurve,
          delay: blurDelay,
          builder: (double sigma) => withHighlight(
            (double factor) => _buildStaticLyricText(
              text: line.texts[i],
              lyricAlignment: effectiveAlignment,
              style: _lyricTextStyle(
                highlightFactor: factor,
                isSecondaryLine: isSecondaryLine,
                fontSize: fontSize,
                fontWeight: fontWeight,
                colorScheme: colorScheme,
                blurSigma: sigma,
              ),
            ),
          ),
        );

        columnChildren.add(staticText);
        if (i < linesToTake - 1) {
          columnChildren.add(const SizedBox(height: 6));
        }
      }
    }

    // 追加翻译行仅适用于普通 LRC 旧格式兼容路径
    if (!line.isInterlude &&
        !line.hasStructuredRoles &&
        line.karaokeTextIndices == null) {
      final int karaokeCount = (line.tokens != null) ? line.tokens!.length : 0;
      final int translationStartIndex = (karaokeCount > 0 ? karaokeCount : 1);

      if (renderedLines < maxAllowed &&
          line.texts.length > translationStartIndex) {
        columnChildren.add(const SizedBox(height: 6));

        for (
          int i = translationStartIndex;
          i < line.texts.length && renderedLines < maxAllowed;
          i++
        ) {
          renderedLines++;

          final Widget translationWidget = AnimatedLyricBlur(
            targetSigma: blurSigma,
            duration: blurDuration,
            curve: blurCurve,
            delay: blurDelay,
            builder: (double sigma) => withHighlight(
              (double factor) => _buildStaticLyricText(
                text: line.texts[i],
                lyricAlignment: effectiveAlignment,
                style: _lyricTextStyle(
                  highlightFactor: factor,
                  isSecondaryLine: true,
                  fontSize: fontSize,
                  fontWeight: fontWeight,
                  colorScheme: colorScheme,
                  blurSigma: sigma,
                ),
              ),
            ),
          );

          columnChildren.add(translationWidget);

          if (i < line.texts.length - 1 && renderedLines < maxAllowed) {
            columnChildren.add(const SizedBox(height: 6));
          }
        }
      }
    }

    if (!line.isInterlude && trailingBg.isNotEmpty) {
      columnChildren.add(
        _buildBackgroundVocalsSection(
          lyricIndex: lyricIndex,
          backgroundVocals: trailingBg,
          isActive: isActive,
          exitAnimation: exitEntry?.controller,
          isLeading: false,
          isElasticMode: isElasticMode,
          fallbackAlignment: effectiveAlignment,
          fontSize: fontSize,
          fontWeight: fontWeight,
          colorScheme: colorScheme,
          blurSigma: blurSigma,
          blurDuration: blurDuration,
          blurCurve: blurCurve,
          blurDelay: blurDelay,
          withHighlight: withHighlight,
        ),
      );
    }

    final double duetInset = (_hasDuetLines && !line.isInterlude)
        ? (maxWidth * 0.14).clamp(16.0, 96.0)
        : 0.0;
    final double effectiveRowWidth = duetInset > 0
        ? math.max(120.0, maxWidth - duetInset)
        : maxWidth;

    Widget itemWidget = Padding(
      padding: EdgeInsets.symmetric(
        vertical: lyricVerticalSpacing + 0.4 * (fontSize / 2),
        horizontal: 4,
      ),
      child: Align(
        alignment: _getAlignmentFromTextAlign(effectiveAlignment),
        child: Padding(
          padding: EdgeInsets.only(
            left: (_hasDuetLines && line.isDuet) ? duetInset : 0,
            right: (_hasDuetLines && !line.isDuet) ? duetInset : 0,
          ),
          child: SizedBox(
            width: effectiveRowWidth,
            child: TextButton(
              onPressed: () {
                widget.onTapLine?.call(lyricIndex);
                final playlistNotifier = Provider.of<PlaylistContentNotifier>(
                  context,
                  listen: false,
                );
                if (!playlistNotifier.isPlaying) {
                  playlistNotifier.play();
                }
              },
              style: ButtonStyle(
                padding: WidgetStateProperty.all<EdgeInsets>(
                  _kLyricButtonPadding,
                ),
                shape: WidgetStateProperty.all<RoundedRectangleBorder>(
                  RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                backgroundColor: WidgetStateProperty.resolveWith<Color>((
                  Set<WidgetState> states,
                ) {
                  if (states.contains(WidgetState.hovered)) {
                    return Colors.grey.withValues(alpha: 0.2);
                  }
                  return Colors.transparent;
                }),
                overlayColor: WidgetStateProperty.resolveWith<Color>((
                  Set<WidgetState> states,
                ) {
                  if (states.contains(WidgetState.pressed)) {
                    return Colors.grey.withValues(alpha: 0.3);
                  }
                  return Colors.transparent;
                }),
                alignment: _getAlignmentFromTextAlign(effectiveAlignment),
              ),
              // 模糊写在各行文字样式里（见 _lyricTextStyle），整行不再包离屏滤镜
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: columnChildren,
              ),
            ),
          ),
        ),
      ),
    );

    if (line.isInterlude) {
      if (isCurrent) {
        final playlistNotifier = Provider.of<PlaylistContentNotifier>(
          context,
          listen: false,
        );
        itemWidget = Padding(
          padding: EdgeInsets.symmetric(
            vertical: lyricVerticalSpacing + 0.4 * (fontSize / 2),
            horizontal: 4,
          ),
          child: Align(
            alignment: _getAlignmentFromTextAlign(effectiveAlignment),
            child: SizedBox(
              width: maxWidth,
              child: Container(
                height: fontSize * 1.5,
                alignment: _getAlignmentFromTextAlign(effectiveAlignment),
                padding: EdgeInsets.only(
                  left: effectiveAlignment == TextAlign.left
                      ? fontSize * 0.5
                      : 0,
                  right: effectiveAlignment == TextAlign.right
                      ? fontSize * 0.5
                      : 0,
                ),
                child: InterludeAnimationWidget(
                  isCurrent: isCurrent,
                  baseColor: colorScheme.onSurfaceVariant.withValues(
                    alpha: _kIdleMainLineAlpha,
                  ),
                  highlightColor: colorScheme.primary.withValues(alpha: 0.88),
                  startTime: line.timestamp,
                  interludeDuration: line.interludeDuration ?? Duration.zero,
                  currentTime: playlistNotifier.currentPosition,
                  isPlaying: playlistNotifier.isPlaying,
                ),
              ),
            ),
          ),
        );

        return TweenAnimationBuilder<double>(
          // 弹性滚动与非弹性列表共用，key 不再带分支名
          key: ValueKey('interlude_$lyricIndex'),
          tween: Tween<double>(begin: 0.0, end: 1.0),
          // 前 300ms 等待跟随滚动推开，后 200ms 淡入并放大圆点
          duration: const Duration(milliseconds: 500),
          builder: (context, value, child) {
            final double dotValue = ((value - 0.6) / 0.4).clamp(0.0, 1.0);
            return Opacity(opacity: dotValue, child: child);
          },
          child: itemWidget,
        );
      }

      return const SizedBox.shrink();
    }

    return itemWidget;
  }

  Widget _buildCreditsFooter({
    required int distance,
    required double maxWidth,
    required double fontSize,
    required FontWeight fontWeight,
    required double lyricVerticalSpacing,
    required TextAlign lyricAlignment,
    required bool shouldBlur,
    required ColorScheme colorScheme,
    required double blurStrength,
    Duration blurDuration = kLyricBlurTransitionDuration,
    Curve blurCurve = kLyricBlurTransitionCurve,
    Duration blurDelay = Duration.zero,
  }) {
    final credits = widget.credits;
    if (credits == null || credits.isEmpty) {
      return const SizedBox.shrink();
    }

    final TextAlign effectiveAlignment = _hasDuetLines
        ? TextAlign.left
        : lyricAlignment;
    final double blurSigma = _calculateFooterBlurSigma(
      distance,
      shouldBlur,
      blurStrength,
    );
    final double creditFontSize = math.max(12.0, fontSize * 0.72);
    final Color creditColor = colorScheme.onSurfaceVariant.withValues(
      alpha: _kIdleMainLineAlpha,
    );
    final List<String> lines = <String>[
      if (credits.songwriters.isNotEmpty)
        '创作者：${credits.songwriters.join('、')}',
      if (credits.lyricAuthors.isNotEmpty)
        '歌词作者：${credits.lyricAuthors.join('、')}',
    ];

    return Padding(
      padding: EdgeInsets.only(
        top: lyricVerticalSpacing + 0.4 * (fontSize / 2) + 8,
        bottom: lyricVerticalSpacing + 0.4 * (fontSize / 2),
        left: 4,
        right: 4,
      ),
      child: Align(
        alignment: _getAlignmentFromTextAlign(effectiveAlignment),
        child: SizedBox(
          width: maxWidth,
          child: Padding(
            padding: _kLyricButtonPadding,
            child: AnimatedLyricBlur(
              targetSigma: blurSigma,
              duration: blurDuration,
              curve: blurCurve,
              delay: blurDelay,
              builder: (double sigma) {
                final style = buildLyricTextStyle(
                  lineColor: creditColor,
                  fontSize: creditFontSize,
                  fontWeight: fontWeight,
                  blurSigma: sigma,
                );
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (int i = 0; i < lines.length; i++) ...[
                      if (i > 0) const SizedBox(height: 6),
                      Text(
                        lines[i],
                        textAlign: effectiveAlignment,
                        style: style,
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildElasticLyrics({
    required double viewportHeight,
    required double maxWidth,
    required double fontSize,
    required FontWeight fontWeight,
    required double lyricVerticalSpacing,
    required TextAlign lyricAlignment,
    required bool addLyricPadding,
    required bool shouldBlur,
    required ColorScheme colorScheme,
    required double blurStrength,
    bool enableFloating = true,
    required List<int> visualRanks,
  }) {
    if (_elasticControllers.length != _elasticItemCount) {
      _resetElasticState();
    }

    final double paddingHeight = addLyricPadding ? viewportHeight * 0.37 : 0;
    _elasticTopPadding = paddingHeight;
    _rebuildElasticBasePositions(topPadding: paddingHeight);

    final TextScaler textScaler = MediaQuery.textScalerOf(context);
    if (textScaler != _lastElasticTextScaler) {
      _lastElasticTextScaler = textScaler;
      _elasticNeedsMeasure = true;
    }
    if (_elasticNeedsMeasure) {
      _elasticNeedsMeasure = false;
      _measureElasticItems(paddingHeight, viewportHeight);
    }

    // 视口外多留一点才跳过绘制
    final double cullMargin = 24.0 + (shouldBlur ? blurStrength * 3.0 : 0.0);

    final double contentHeight =
        paddingHeight +
        _elasticItemHeights.fold<double>(0, (sum, height) => sum + height) +
        paddingHeight;

    // 影响"整行渲染结果"的参数
    // 变化时需要重建行内容
    final int configHash = Object.hash(
      widget.lyrics,
      widget.credits,
      widget.maxLinesPerLyric,
      Object.hashAllUnordered(widget.enabledLyricRoles),
      widget.selectedTranslationLanguages == null
          ? 0
          : Object.hashAllUnordered(widget.selectedTranslationLanguages!),
      widget.selectedPhoneticLanguages == null
          ? 0
          : Object.hashAllUnordered(widget.selectedPhoneticLanguages!),
      _hasDuetLines,
      maxWidth,
      fontSize,
      fontWeight,
      lyricVerticalSpacing,
      lyricAlignment,
      shouldBlur,
      blurStrength,
      colorScheme,
    );

    // 弹性分支的模糊过渡参数：同步波浪延迟，并拉长时长贴合弹簧收敛节奏
    // 手动滚动（shouldBlur == false）时立刻取消模糊，不附加延迟
    final bool syncBlurWave =
        shouldBlur && _shouldTriggerElasticWave(_previousIndex);
    final int elasticAnchorFallback = _elasticTargetIndex;
    final double? blurVirtualLineHeight = syncBlurWave
        ? _virtualElasticLineHeight()
        : null;
    final int blurAnchorIndex = syncBlurWave
        ? _estimateElasticAnchorIndex(
            viewportHeight,
            virtualLineHeight: blurVirtualLineHeight,
          )
        : elasticAnchorFallback;
    final int blurVisibleTopIndex = syncBlurWave
        ? _findElasticVisibleTopIndex(
            viewportHeight: viewportHeight,
            virtualLineHeight: blurVirtualLineHeight,
          )
        : elasticAnchorFallback;
    final Duration elasticBlurDuration = shouldBlur
        ? kElasticLyricBlurTransitionDuration
        : kLyricBlurTransitionDuration;
    final Curve elasticBlurCurve = shouldBlur
        ? kElasticLyricBlurTransitionCurve
        : kLyricBlurTransitionCurve;

    return Listener(
      onPointerSignal: _onElasticPointerSignal,
      onPointerDown: _onElasticPointerDown,
      onPointerMove: _onElasticPointerMove,
      onPointerUp: _onElasticPointerUp,
      onPointerCancel: _onElasticPointerCancel,
      behavior: HitTestBehavior.translucent,
      child: ClipRect(
        child: SizedBox(
          width: double.infinity,
          height: viewportHeight,
          // 首次测量完成前仅布局不绘制，避免未测量估算位置导致的首帧错乱闪烁
          child: Opacity(
            opacity: _elasticHeightsMeasured ? 1.0 : 0.0,
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: contentHeight,
              maxHeight: contentHeight,
              child: SizedBox(
                height: contentHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: List.generate(_elasticItemCount, (index) {
                    final AnimationController controller =
                        _elasticControllers[index];
                    final bool isFooter = _isFooterElasticIndex(index);
                    final int distance = isFooter
                        ? _visualDistanceForFooter(visualRanks)
                        : _visualDistance(index, visualRanks);
                    final bool isActiveRow =
                        !isFooter && _effectiveActiveIndices.contains(index);
                    // 当前活跃行或正在退场的行不能进行缓存
                    final bool isExitingRow =
                        !isFooter &&
                        !isActiveRow &&
                        _exitingLines.containsKey(index);
                    final double rowSigma = isFooter
                        ? _calculateFooterBlurSigma(
                            distance,
                            shouldBlur,
                            blurStrength,
                          )
                        : _calculateSigma(
                            distance,
                            shouldBlur,
                            isActiveRow,
                            blurStrength,
                          );
                    final int rowHash = Object.hash(
                      index,
                      isFooter,
                      rowSigma,
                      configHash,
                    );
                    final _ElasticRowCacheEntry? cached =
                        (isActiveRow || isExitingRow)
                        ? null
                        : _elasticRowCache[index];
                    Widget row;
                    if (cached != null && cached.hash == rowHash) {
                      row = cached.widget;
                    } else {
                      // 非活跃行（含退场行）沿用原版波浪模糊节奏，让退场行在清晰状态下把颜色平滑淡出，再随波浪柔化模糊
                      final Duration blurDelay = (syncBlurWave && !isActiveRow)
                          ? Duration(
                              milliseconds:
                                  (_elasticDelayFromAnchor(
                                            index,
                                            blurAnchorIndex,
                                            visibleTopIndex:
                                                blurVisibleTopIndex,
                                            virtualLineHeight:
                                                blurVirtualLineHeight,
                                          ) *
                                          1000)
                                      .toInt(),
                            )
                          : Duration.zero;
                      row = isFooter
                          ? _buildCreditsFooter(
                              distance: distance,
                              maxWidth: maxWidth,
                              fontSize: fontSize,
                              fontWeight: fontWeight,
                              lyricVerticalSpacing: lyricVerticalSpacing,
                              lyricAlignment: lyricAlignment,
                              shouldBlur: shouldBlur,
                              colorScheme: colorScheme,
                              blurStrength: blurStrength,
                              blurDuration: elasticBlurDuration,
                              blurCurve: elasticBlurCurve,
                              blurDelay: blurDelay,
                            )
                          : _buildLyricItem(
                              lyricIndex: index,
                              distance: distance,
                              maxWidth: maxWidth,
                              fontSize: fontSize,
                              fontWeight: fontWeight,
                              lyricVerticalSpacing: lyricVerticalSpacing,
                              lyricAlignment: lyricAlignment,
                              shouldBlur: shouldBlur,
                              colorScheme: colorScheme,
                              blurStrength: blurStrength,
                              enableFloating: enableFloating,
                              isElasticMode: true,
                              blurDuration: elasticBlurDuration,
                              blurCurve: elasticBlurCurve,
                              blurDelay: blurDelay,
                            );
                      if (isActiveRow || isExitingRow) {
                        _elasticRowCache.remove(index);
                      } else {
                        _elasticRowCache[index] = _ElasticRowCacheEntry(
                          rowHash,
                          row,
                        );
                      }
                    }
                    return Positioned(
                      top: 0, // 固定top，交给Transform.translate处理
                      left: 0,
                      right: 0,
                      child: AnimatedBuilder(
                        animation: controller,
                        child: RepaintBoundary(
                          child: KeyedSubtree(
                            key: _elasticItemKeys[index],
                            child: row,
                          ),
                        ),
                        builder: (BuildContext context, Widget? child) {
                          // 仅在启用上浮动画时才在静止期切回默认过滤，避免上浮动画相关异常
                          final bool snapping =
                              enableFloating && (isActiveRow || isExitingRow);
                          final bool atRest =
                              snapping &&
                              !controller.isAnimating &&
                              !_elasticPendingIndices.contains(index) &&
                              !_isElasticPointerDragging &&
                              !_isUserScrolling;
                          final double paintOffset = atRest
                              ? controller.value.roundToDouble()
                              : controller.value;
                          // 视口外的行不参与绘制
                          final double rowHeight =
                              index < _elasticItemHeights.length
                              ? _elasticItemHeights[index]
                              : _estimatedElasticItemHeight;
                          final bool offscreen =
                              paintOffset + rowHeight < -cullMargin ||
                              paintOffset > viewportHeight + cullMargin;
                          return Transform.translate(
                            filterQuality: atRest
                                ? null
                                : FilterQuality.low, // 滚动时双线性过滤，解决文字抖动
                            offset: Offset(0, paintOffset),
                            child: Opacity(
                              opacity: offscreen ? 0.0 : 1.0,
                              child: child,
                            ),
                          );
                        },
                      ),
                    );
                  }),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;

    // 一次性读取设置，减少重复 Provider 读取与重建
    final lyricAlignment = context.select<SettingsProvider, TextAlign>(
      (s) => s.lyricAlignment,
    );
    final autoAdjustLyricLayout = context.select<SettingsProvider, bool>(
      (s) => s.autoAdjustLyricLayout,
    );
    double fontSize = context.select<SettingsProvider, double>(
      (s) => s.fontSize,
    );
    double lyricVerticalSpacing = context.select<SettingsProvider, double>(
      (s) => s.lyricVerticalSpacing,
    );
    final int lyricFontWeightValue = context.select<SettingsProvider, int>(
      (s) => s.lyricFontWeight,
    );
    final FontWeight lyricFontWeight = FontWeight(lyricFontWeightValue);
    final addLyricPadding = context.select<SettingsProvider, bool>(
      (s) => s.addLyricPadding,
    );

    if (autoAdjustLyricLayout) {
      final size = MediaQuery.of(context).size;
      final double width = size.width > 0 ? size.width : 1150.0;
      final double height = size.height > 0 ? size.height : 620.0;
      final double scale = (math.sqrt(
        (width * height) / (1150.0 * 620.0),
      )).clamp(0.5, 2.0);
      fontSize = 22.0 * scale;
      lyricVerticalSpacing = 6.0 * scale;
    }
    final enableLyricBlur = context.select<SettingsProvider, bool>(
      (s) => s.enableLyricBlur,
    );
    final enableLyricElasticScroll = context.select<SettingsProvider, bool>(
      (s) => s.enableLyricElasticScroll,
    );
    final enableLyricFloatingAnimation = context.select<SettingsProvider, bool>(
      (s) => s.enableLyricFloatingAnimation,
    );
    final lyricBlurStrength = context.select<SettingsProvider, double>(
      (s) => s.lyricBlurStrength,
    );

    final shouldBlur = enableLyricBlur && !_isUserScrolling;

    // 折叠中的间奏行不可见，模糊梯度需要按看得见的计算
    final List<int> visualRanks = _buildVisualRanks();

    return LayoutBuilder(
      builder: (context, constraints) {
        // 与下方 Container 宽度保持一致（减去 padding）
        final double maxWidth = constraints.maxWidth - 12;

        final bool settingsChanged =
            _lastEstimatedMaxWidth != maxWidth ||
            _lastFontSize != fontSize ||
            _lastAlignment != lyricAlignment ||
            _lastMaxLinesPerLyric != widget.maxLinesPerLyric ||
            !setEquals(_lastEnabledLyricRoles, widget.enabledLyricRoles) ||
            !setEquals(
              _lastSelectedTranslationLanguages,
              widget.selectedTranslationLanguages,
            ) ||
            !setEquals(
              _lastSelectedPhoneticLanguages,
              widget.selectedPhoneticLanguages,
            ) ||
            _lastLyricVerticalSpacing != lyricVerticalSpacing ||
            _lastLyricFontWeight != lyricFontWeightValue ||
            _lastAddLyricPadding != addLyricPadding;

        if (settingsChanged) {
          // 更新记录的值
          _lastEstimatedMaxWidth = maxWidth;
          _lastFontSize = fontSize;
          _lastAlignment = lyricAlignment;
          _lastMaxLinesPerLyric = widget.maxLinesPerLyric;
          _lastEnabledLyricRoles = Set<LyricTextRole>.from(
            widget.enabledLyricRoles,
          );
          _lastSelectedTranslationLanguages =
              widget.selectedTranslationLanguages == null
              ? null
              : Set<String>.from(widget.selectedTranslationLanguages!);
          _lastSelectedPhoneticLanguages =
              widget.selectedPhoneticLanguages == null
              ? null
              : Set<String>.from(widget.selectedPhoneticLanguages!);
          _lastLyricVerticalSpacing = lyricVerticalSpacing;
          _lastLyricFontWeight = lyricFontWeightValue;
          _lastAddLyricPadding = addLyricPadding;
          _elasticNeedsMeasure = true;

          // 使用 Future.delayed 将滚动任务推迟到下一事件循环
          // 增加延迟用于确保布局完全稳定
          Future.delayed(const Duration(milliseconds: 50), () {
            if (mounted) {
              _scrollToCurrentLine(instant: false);
              // 字号/行距/宽度变了，行高和顶部补位都要按新布局重算
              // 弹性动画不再逐帧 build，只改标记不会自己触发测量，所以这里显式重建一次
              // 量完直接跳到当前行，而不是从旧布局动画过去
              _elasticPendingJump = true;
              setState(() {
                _elasticNeedsMeasure = true;
              });
            }
          });
        }

        // 计算填充项数量，如果启用补位则添加1个填充项，否则不添加
        final int paddingItemCount = addLyricPadding ? 1 : 0;
        // 实际的歌词行数
        final int actualLyricsCount = widget.lyrics.length;
        // 尾部创作者信息项（TTML 等含创作者元数据时显示）
        final int footerItemCount = _hasCreditsFooter ? 1 : 0;
        // 总的项数（包括填充项与尾部创作者项）
        final int totalItemCount =
            actualLyricsCount + footerItemCount + 2 * paddingItemCount;

        if (enableLyricElasticScroll) {
          return _buildElasticLyrics(
            viewportHeight: constraints.maxHeight.isFinite
                ? constraints.maxHeight
                : MediaQuery.of(context).size.height,
            maxWidth: maxWidth,
            fontSize: fontSize,
            fontWeight: lyricFontWeight,
            lyricVerticalSpacing: lyricVerticalSpacing,
            lyricAlignment: lyricAlignment,
            addLyricPadding: addLyricPadding,
            shouldBlur: shouldBlur,
            colorScheme: colorScheme,
            blurStrength: lyricBlurStrength,
            enableFloating: enableLyricFloatingAnimation,
            visualRanks: visualRanks,
          );
        }

        return Listener(
          onPointerSignal: _onPointerSignal,
          child: ScrollConfiguration(
            behavior: const ScrollBehavior().copyWith(scrollbars: false),
            child: ScrollablePositionedList.builder(
              itemScrollController: _itemScrollController,
              itemPositionsListener: _itemPositionsListener,
              itemCount: totalItemCount,
              itemBuilder: (context, index) {
                // 处理顶部填充项
                if (index < paddingItemCount) {
                  return SizedBox(
                    height:
                        MediaQuery.of(context).size.height *
                        0.37, // 使用屏幕高度的37%作为空白区域
                  );
                }

                // 处理尾部创作者信息项
                if (_hasCreditsFooter &&
                    index == actualLyricsCount + paddingItemCount) {
                  return _buildCreditsFooter(
                    distance: _visualDistanceForFooter(visualRanks),
                    maxWidth: maxWidth,
                    fontSize: fontSize,
                    fontWeight: lyricFontWeight,
                    lyricVerticalSpacing: lyricVerticalSpacing,
                    lyricAlignment: lyricAlignment,
                    shouldBlur: shouldBlur,
                    colorScheme: colorScheme,
                    blurStrength: lyricBlurStrength,
                  );
                }

                // 处理底部填充项
                if (index >=
                    actualLyricsCount + footerItemCount + paddingItemCount) {
                  return SizedBox(
                    height:
                        MediaQuery.of(context).size.height *
                        0.37, // 使用屏幕高度的37%作为空白区域
                  );
                }

                // 处理实际歌词项
                final int lyricIndex = index - paddingItemCount;
                final line = widget.lyrics[lyricIndex];

                // 复用 _buildLyricItem，让非弹性列表与弹性滚动走同一套行渲染逻辑
                final Widget itemWidget = _buildLyricItem(
                  lyricIndex: lyricIndex,
                  distance: _visualDistance(lyricIndex, visualRanks),
                  maxWidth: maxWidth,
                  fontSize: fontSize,
                  fontWeight: lyricFontWeight,
                  lyricVerticalSpacing: lyricVerticalSpacing,
                  lyricAlignment: lyricAlignment,
                  shouldBlur: shouldBlur,
                  colorScheme: colorScheme,
                  blurStrength: lyricBlurStrength,
                  enableFloating: enableLyricFloatingAnimation,
                );

                if (line.isInterlude) {
                  // 间奏行折叠时由 AnimatedSize 承担高度变化，
                  // 与 _kLyricFollowScrollDuration 合成一次平滑滚动
                  // （见 didUpdateWidget 中 interludeHandoff 的说明）
                  return AnimatedSize(
                    duration: _kLyricFollowScrollDuration,
                    curve: _kLyricFollowScrollCurve,
                    child: itemWidget,
                  );
                }

                return itemWidget;
              },
            ),
          ),
        );
      },
    );
  }

  Alignment _getAlignmentFromTextAlign(TextAlign textAlign) {
    switch (textAlign) {
      case TextAlign.left:
        return Alignment.centerLeft;
      case TextAlign.right:
        return Alignment.centerRight;
      case TextAlign.center:
      default:
        return Alignment.center;
    }
  }

  // --- 辅助函数 ---

  void _onElasticPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      _shiftElasticItems(-event.scrollDelta.dy);
      _scheduleElasticScrollEnd();
    }
  }

  void _onElasticPointerDown(PointerDownEvent event) {
    _isElasticPointerDragging = true;
    _didElasticPointerMove = false;
  }

  void _onElasticPointerMove(PointerMoveEvent event) {
    if (!_isElasticPointerDragging || event.delta.dy == 0) return;
    _didElasticPointerMove = true;
    _shiftElasticItems(event.delta.dy);
  }

  void _onElasticPointerUp(PointerUpEvent event) {
    _isElasticPointerDragging = false;
    if (_didElasticPointerMove) {
      // 拖动时需要将动画调度到当前位置
      _scheduleElasticScrollEnd();
    }
    _didElasticPointerMove = false;
  }

  void _onElasticPointerCancel(PointerCancelEvent event) {
    _isElasticPointerDragging = false;
    if (_didElasticPointerMove) {
      _scheduleElasticScrollEnd(); // 处理取消事件，如触摸中断
    }
    _didElasticPointerMove = false;
  }

  void _startElasticUserScroll() {
    _scrollStopTimer?.cancel();
    if (!_isUserScrolling) {
      setState(() {
        _isUserScrolling = true;
      });
    }
  }

  // 根据拖动距离移动所有歌词项
  void _shiftElasticItems(double delta) {
    _startElasticUserScroll();
    // 更新动画代数，防止冲突
    _elasticAnimationGeneration++;
    _elasticPendingIndices.clear();
    // 直接写控制器值即可，每行的 AnimatedBuilder 会自己刷新位移
    for (int i = 0; i < _elasticControllers.length; i++) {
      final controller = _elasticControllers[i];
      controller.stop();
      controller.value += delta;
    }
  }

  // 安排滚动结束后自动回到当前播放位置
  void _scheduleElasticScrollEnd() {
    _scrollStopTimer?.cancel();
    _scrollStopTimer = Timer(const Duration(milliseconds: 1000), () {
      if (!mounted) return;
      _isElasticPointerDragging = false;
      setState(() {
        _isUserScrolling = false;
      });
      _animateElasticToCurrent();
    });
  }

  // 测量每个歌词项的实际高度
  void _measureElasticItems(double topPadding, double viewportHeight) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _elasticItemKeys.length != _elasticItemCount) return;

      bool changed = false;
      for (int i = 0; i < _elasticItemKeys.length; i++) {
        if (_isCollapsedInterlude(i)) continue;
        final context = _elasticItemKeys[i].currentContext;
        final renderObject = context?.findRenderObject();
        if (renderObject is RenderBox && renderObject.hasSize) {
          final double oldHeight = _elasticItemHeights[i];
          final double height = renderObject.size.height;
          if ((height - oldHeight).abs() > 0.5) {
            _elasticItemHeights[i] = height;
            changed = true;
            // 若前置背景人声折叠导致顶部高度变小，立即补偿当前行控制器的瞬时 Y，避免主唱文字瞬间上跳
            if (i < widget.lyrics.length) {
              final line = widget.lyrics[i];
              if (height < oldHeight &&
                  line.backgroundVocals.any(
                    (bg) => bg.timestamp < line.timestamp,
                  ) &&
                  i < _elasticControllers.length) {
                _elasticControllers[i].value += (oldHeight - height);
              }
            }
          }
        }
      }

      final bool shouldJump = _elasticPendingJump;
      final bool shouldAnimate = _pendingElasticAnimate;
      final int? wavePrev = _pendingElasticWavePreviousIndex;
      _elasticPendingJump = false;
      _pendingElasticAnimate = false;
      _pendingElasticWavePreviousIndex = null;

      final bool wasMeasured = _elasticHeightsMeasured;
      if (changed || !wasMeasured) {
        _elasticHeightsMeasured = true;
        _rebuildElasticBasePositions(topPadding: topPadding);
        setState(() {});

        // 切歌/改设置后直接跳到位；换行时走波浪动画；纯高度变化（如背景和声收起）原地平滑补齐，不打断进行中的主波浪
        if (shouldJump) {
          _jumpElasticToCurrent(viewportHeight: viewportHeight);
        } else if (shouldAnimate || !wasMeasured) {
          _animateElasticToCurrent(
            viewportHeight: viewportHeight,
            previousIndex: wavePrev,
          );
        } else {
          _adjustElasticLayoutInPlace(viewportHeight: viewportHeight);
        }
      } else if (shouldJump) {
        _jumpElasticToCurrent(viewportHeight: viewportHeight);
      } else if (shouldAnimate) {
        _animateElasticToCurrent(
          viewportHeight: viewportHeight,
          previousIndex: wavePrev,
        );
      }
    });
  }

  // 立即跳转到当前播放的歌词位置（无高亮行时锚定到第 0 行，避免控制器停留在未测量的初始估算值导致文字重叠）
  void _jumpElasticToCurrent({double? viewportHeight}) {
    if (!_hasElasticItems) return;

    final int targetIndex = _elasticTargetIndex;
    if (targetIndex < 0) return;

    _elasticAnimationGeneration++;
    _elasticPendingIndices.clear();
    final double center =
        (viewportHeight ?? _currentViewportHeight) * 0.38; // 高亮在0.38的位置
    final double offsetToCenter = center - _elasticBaseYPositions[targetIndex];
    for (int i = 0; i < _elasticControllers.length; i++) {
      final double targetY = (_elasticBaseYPositions[i] + offsetToCenter)
          .roundToDouble();
      _elasticControllers[i].stop();
      _elasticControllers[i].value = targetY;
    }
  }

  double _computeElasticTargetY(int index, double viewportHeight) {
    final int targetIndex = _elasticTargetIndex;
    if (targetIndex < 0 ||
        targetIndex >= _elasticBaseYPositions.length ||
        index < 0 ||
        index >= _elasticBaseYPositions.length) {
      return 0.0;
    }
    final double center = viewportHeight * 0.38;
    final double offsetToCenter = center - _elasticBaseYPositions[targetIndex];
    return (_elasticBaseYPositions[index] + offsetToCenter).roundToDouble();
  }

  bool _startElasticSpring(AnimationController controller, double targetY) {
    if ((controller.value - targetY).abs() < 0.1) {
      controller.value = targetY;
      controller.stop();
      return false;
    }

    final springDesc = SpringDescription.withDampingRatio(
      mass: 1.0,
      stiffness: 200.0,
      ratio: 0.91,
    );
    const tolerance = Tolerance(distance: 0.1, velocity: 0.5);

    final double currentVelocity =
        controller.isAnimating && controller.velocity.isFinite
        ? controller.velocity
        : 0.0;

    final simulation = SpringSimulation(
      springDesc,
      controller.value,
      targetY,
      currentVelocity,
      tolerance: tolerance,
    );

    controller.animateWith(simulation).whenCompleteOrCancel(() {
      if (mounted && (controller.value - targetY).abs() < 0.2) {
        controller.value = targetY;
      }
    });
    return true;
  }

  // 仅行高变化（如背景和声展开/收起）时原地平滑修正各行目标 Y：
  // 不递增 _elasticAnimationGeneration，不打断仍在等待的主涟漪波浪
  void _adjustElasticLayoutInPlace({double? viewportHeight}) {
    if (!_hasElasticItems || _isUserScrolling) return;
    final int targetIndex = _elasticTargetIndex;
    if (targetIndex < 0) return;

    final double vh = viewportHeight ?? _currentViewportHeight;
    for (int i = 0; i < _elasticItemCount; i++) {
      if (i >= _elasticControllers.length) break;
      // 仍在波浪延迟队列中的行，待其定时触发时会自动读取最新目标 Y
      if (_elasticPendingIndices.contains(i)) continue;
      final double targetY = _computeElasticTargetY(i, vh);
      _startElasticSpring(_elasticControllers[i], targetY);
    }
  }

  void _animateElasticToCurrent({double? viewportHeight, int? previousIndex}) {
    if (!_hasElasticItems || _isUserScrolling) return;

    final int targetIndex = _elasticTargetIndex;
    if (targetIndex < 0) return;

    final double vh = viewportHeight ?? _currentViewportHeight;

    // 小于500毫秒或大于7行，不同步延迟
    final bool shouldTriggerWave = _shouldTriggerElasticWave(
      previousIndex ?? _previousIndex,
    );

    final int generation = ++_elasticAnimationGeneration;
    _elasticPendingIndices.clear();
    final double virtualLineHeight = _virtualElasticLineHeight();
    final int anchorIndex = _estimateElasticAnchorIndex(
      vh,
      virtualLineHeight: virtualLineHeight,
    );
    final int visibleTopIndex = _findElasticVisibleTopIndex(
      viewportHeight: vh,
      virtualLineHeight: virtualLineHeight,
    );

    for (int i = 0; i < _elasticItemCount; i++) {
      if (i >= _elasticControllers.length) break;

      final double targetY = _computeElasticTargetY(i, vh);
      final double executionDelay = shouldTriggerWave
          ? _elasticDelayFromAnchor(
              i,
              anchorIndex,
              visibleTopIndex: visibleTopIndex,
              virtualLineHeight: virtualLineHeight,
            )
          : 0.0;

      final int delayMs = (executionDelay * 1000).toInt();

      if (executionDelay > 0.0) {
        final AnimationController controller = _elasticControllers[i];
        if ((controller.value - targetY).abs() >= 0.1 ||
            controller.isAnimating) {
          _elasticPendingIndices.add(i);
        }
        Future.delayed(Duration(milliseconds: delayMs), () {
          if (!mounted ||
              _isUserScrolling ||
              generation != _elasticAnimationGeneration) {
            return;
          }

          final bool wasPending = _elasticPendingIndices.remove(i);
          // 实时读取最新目标 Y，确保波浪期间若有背景和声收起可直接滑入最终无留白位置
          final double freshTargetY = _computeElasticTargetY(i, vh);
          final bool started = _startElasticSpring(
            _elasticControllers[i],
            freshTargetY,
          );
          // 若延迟结束后已在目标位置未启动弹簧，主动刷新一次以恢复 atRest
          if (wasPending && !started && mounted) {
            setState(() {});
          }
        });
      } else {
        _startElasticSpring(_elasticControllers[i], targetY);
      }
    }
  }

  bool _shouldTriggerElasticWave(int fromIndex) {
    final int targetIndex = _elasticTargetIndex;
    if (targetIndex < 0) return false;
    final int effectiveFrom = fromIndex < 0 ? 0 : fromIndex;
    final int lineDiff = (targetIndex - effectiveFrom).abs();
    int timeDiffMs = 1000;
    if (effectiveFrom >= 0 &&
        effectiveFrom < widget.lyrics.length &&
        targetIndex < widget.lyrics.length) {
      timeDiffMs =
          (widget.lyrics[targetIndex].timestamp -
                  widget.lyrics[effectiveFrom].timestamp)
              .abs()
              .inMilliseconds;
    }
    return timeDiffMs >= 500 && lineDiff <= 7;
  }

  bool _hasNonCollapsedLineBefore(int index) {
    for (int i = 0; i < index && i < widget.lyrics.length; i++) {
      if (!_isCollapsedInterlude(i)) return true;
    }
    return false;
  }

  // 估算顶部空白区中"虚拟歌词行"的平均行高，使前几行波浪节奏与后续行一致
  double _virtualElasticLineHeight() {
    double total = 0.0;
    int count = 0;
    final int limit = math.min(widget.lyrics.length, _elasticItemHeights.length);
    for (int i = 0; i < limit; i++) {
      if (_isCollapsedInterlude(i)) continue;
      final double height = _elasticItemHeights[i];
      if (height > 0) {
        total += height;
        count++;
      }
    }
    if (count == 0) return _estimatedElasticItemHeight;
    return total / count;
  }

  int _findElasticVisibleTopIndex({
    double? viewportHeight,
    double? virtualLineHeight,
  }) {
    if (_elasticControllers.isEmpty) return _elasticTargetIndex;

    const double visibleTopThreshold = -20.0;
    for (int i = 0; i < _elasticControllers.length; i++) {
      if (_isCollapsedInterlude(i)) continue;
      final double y = _elasticControllers[i].value;
      // 当 value >= -20 时，说明它刚刚好处于屏幕顶端边缘或刚进入屏幕
      if (y >= visibleTopThreshold) {
        // 前几行上方还没有歌词填满视口顶部时，按平均行高向上补齐虚拟行，
        // 避免波浪从第 0 行直接 0 延迟起步导致前几行动画与后续不一致
        if (!_hasNonCollapsedLineBefore(i) && y > visibleTopThreshold) {
          final double lineHeight =
              virtualLineHeight ?? _virtualElasticLineHeight();
          if (lineHeight > 0) {
            final double maxMissing = viewportHeight ?? _currentViewportHeight;
            final double missingHeight = (y - visibleTopThreshold).clamp(
              0.0,
              maxMissing,
            );
            final int virtualLines = (missingHeight / lineHeight).floor();
            if (virtualLines > 0) {
              return -virtualLines;
            }
          }
        }
        return i;
      }
    }
    return _elasticTargetIndex;
  }

  // 计算从锚点到指定索引的延迟时间
  double _elasticDelayFromAnchor(
    int index,
    int anchorIndex, {
    int? visibleTopIndex,
    double? virtualLineHeight,
  }) {
    final int topIndex =
        visibleTopIndex ??
        _findElasticVisibleTopIndex(virtualLineHeight: virtualLineHeight);

    if (index <= topIndex) return 0.0;
    if (index <= anchorIndex) return 0.0;

    double delay = 0.0;
    double step = 0.05;

    final double baseHeight = _estimatedElasticItemHeight;
    final double fallbackVirtualHeight =
        virtualLineHeight ?? _virtualElasticLineHeight();
    final int startLoopIndex = math.max(topIndex, anchorIndex);

    for (int i = startLoopIndex; i < index; i++) {
      if (i >= 0 && _isCollapsedInterlude(i)) continue;
      final double itemHeight = (i >= 0 && i < _elasticItemHeights.length)
          ? _elasticItemHeights[i]
          : fallbackVirtualHeight;
      // 比值下限钳制为 1.0：短行保持原始步长不缩小（与修改前行为一致）
      // 比标准行更高的行（如含翻译）才等比放大步长，保持视觉波浪一致
      final double heightRatio = math.max(1.0, itemHeight / baseHeight);
      delay += step * heightRatio;
      step /= 1.05;
    }

    return delay;
  }

  // 估算动画的锚点索引（可见位置往上一点）
  int _estimateElasticAnchorIndex(
    double viewportHeight, {
    double? virtualLineHeight,
  }) {
    if (!_hasElasticItems) return _elasticTargetIndex;

    final int targetIndex = _elasticTargetIndex;
    if (targetIndex < 0) return -1;

    final double currentTop = _elasticBaseYPositions[targetIndex];
    final double anchorY =
        currentTop - viewportHeight * 0.88; // 动画触发在不可见的位置，只需要使用它的涟漪就好

    // 前几行上面没有东西作为锚点
    if (anchorY < _elasticBaseYPositions[0]) {
      final double lineHeight =
          virtualLineHeight ?? _virtualElasticLineHeight();
      final double missingHeight = _elasticBaseYPositions[0] - anchorY;
      final int virtualOffset = (missingHeight / lineHeight).ceil();
      return -virtualOffset;
    }

    int anchorIndex = targetIndex;
    for (int i = targetIndex; i >= 0; i--) {
      if (_elasticBaseYPositions[i] <= anchorY) {
        anchorIndex = i;
        break;
      }
    }
    return anchorIndex;
  }

  bool get _hasElasticItems =>
      widget.lyrics.isNotEmpty &&
      _elasticControllers.length == _elasticItemCount;

  // 弹性滚动定位用的目标行：无高亮行（如首句前奏阶段 currentIndex == -1）时锚定到第 0 行
  int get _elasticTargetIndex {
    if (widget.lyrics.isEmpty) return -1;
    if (widget.currentIndex < 0) return 0;
    if (widget.currentIndex >= widget.lyrics.length) {
      return widget.lyrics.length - 1;
    }
    return widget.currentIndex;
  }

  double get _currentViewportHeight {
    final renderObject = context.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      return renderObject.size.height;
    }
    return MediaQuery.of(context).size.height;
  }

  void _disposeElasticControllers() {
    for (final controller in _elasticControllers) {
      controller.dispose();
    }
    _elasticControllers.clear();
  }

  void _resetElasticState() {
    _elasticAnimationGeneration++;
    _elasticPendingIndices.clear();
    _elasticRowCache.clear();
    _disposeElasticControllers();
    final int itemCount = _elasticItemCount;
    _elasticItemKeys
      ..clear()
      ..addAll(List.generate(itemCount, (_) => GlobalKey()));
    _elasticItemHeights
      ..clear()
      ..addAll(List.filled(itemCount, _estimatedElasticItemHeight));
    _elasticBaseYPositions
      ..clear()
      ..addAll(List.filled(itemCount, 0));
    _elasticControllers.addAll(
      List.generate(
        itemCount,
        (index) => AnimationController.unbounded(vsync: this),
      ),
    );
    _elasticHeightsMeasured = false;
    _elasticNeedsMeasure = true;
    _elasticPendingJump = true;
    _applyElasticInterludeHeights();
    _rebuildElasticBasePositions(topPadding: _elasticTopPadding);
    _syncElasticControllersToBase();
  }

  double get _estimatedElasticItemHeight {
    final double fontSize = _lastFontSize ?? 20;
    final double spacing = _lastLyricVerticalSpacing ?? 6;
    return (fontSize * 2.5) + (spacing * 2);
  }

  void _rebuildElasticBasePositions({double topPadding = 0}) {
    double y = topPadding;
    for (int i = 0; i < _elasticItemHeights.length; i++) {
      _elasticBaseYPositions[i] = y;
      y += _elasticItemHeights[i];
    }
  }

  void _syncElasticControllersToBase() {
    for (int i = 0; i < _elasticControllers.length; i++) {
      final double value = _elasticBaseYPositions[i];
      _elasticControllers[i].value = value;
    }
  }
}

class LyricsView extends StatelessWidget {
  final int maxLinesPerLyric;
  final Function(int index)? onTapLine;

  const LyricsView({super.key, this.maxLinesPerLyric = 1, this.onTapLine});

  @override
  Widget build(BuildContext context) {
    final playlistNotifier = Provider.of<PlaylistContentNotifier>(
      context,
      listen: true,
    );
    final enabledLyricRoles = context.select<SettingsProvider, Set<LyricTextRole>>(
      (s) => s.enabledLyricRoles,
    );

    // 使用StreamBuilder监听播放状态与活跃行集合变化，但不是用于直接驱动逐帧动画
    return StreamBuilder<bool>(
      stream: playlistNotifier.mediaPlayer.stream.playing,
      builder: (context, playingSnapshot) {
        return StreamBuilder<Set<int>>(
          stream: playlistNotifier.activeLyricIndicesStream,
          initialData: playlistNotifier.activeLyricLineIndices,
          builder: (context, activeSnapshot) {
            final currentLyricLineIndex =
                playlistNotifier.currentLyricLineIndex;
            final currentLyrics = playlistNotifier.currentLyrics;
            final currentLyricsCredits = playlistNotifier.currentLyricsCredits;
            final activeIndices =
                activeSnapshot.data ?? playlistNotifier.activeLyricLineIndices;

            final lyricsWidget = LyricsWidget(
              lyrics: currentLyrics,
              credits: currentLyricsCredits,
              currentIndex: currentLyricLineIndex,
              activeIndices: activeIndices,
              maxLinesPerLyric: maxLinesPerLyric,
              enabledLyricRoles: enabledLyricRoles,
              selectedTranslationLanguages:
                  playlistNotifier.effectiveTranslationLanguages,
              selectedPhoneticLanguages:
                  playlistNotifier.effectivePhoneticLanguages,
              onTapLine: onTapLine,
            );

            final settings = Provider.of<SettingsProvider>(
              context,
              listen: false,
            );
            final enableLyricBlur = settings.enableLyricBlur;
            final addLyricPadding = settings.addLyricPadding;

            if (enableLyricBlur) {
              return ShaderMask(
                shaderCallback: (Rect bounds) {
                  final themeColor = Theme.of(context).colorScheme.onSurface;

                  // 如果启用了歌词补位，或者当前行不在顶部/底部，则使用标准stops
                  if (addLyricPadding ||
                      (currentLyricLineIndex > 2 &&
                          currentLyricLineIndex < currentLyrics.length - 3) ||
                      currentLyrics.length <= 5) {
                    // 使用标准渐变
                    return LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        themeColor,
                        themeColor,
                        Colors.transparent,
                      ],
                      stops: const [0.0, 0.05, 0.95, 1.0],
                    ).createShader(bounds);
                  } else {
                    // 当前行在顶部附近
                    if (currentLyricLineIndex <= 2) {
                      return LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          themeColor,
                          themeColor,
                          themeColor,
                          Colors.transparent,
                        ],
                        stops: const [0.0, 0.02, 0.95, 1.0],
                      ).createShader(bounds);
                    }
                    // 当前行在底部附近
                    else {
                      return LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          themeColor,
                          themeColor,
                          themeColor,
                        ],
                        stops: const [0.0, 0.05, 0.98, 1.0],
                      ).createShader(bounds);
                    }
                  }
                },
                blendMode: BlendMode.dstIn,
                child: lyricsWidget,
              );
            } else {
              return lyricsWidget;
            }
          },
        );
      },
    );
  }
}

// ignore: unused_element
class _LyricsClipper extends CustomClipper<Rect> {
  final double startPercent;
  final double endPercent;

  _LyricsClipper({required this.startPercent, required this.endPercent});

  @override
  Rect getClip(Size size) {
    return Rect.fromLTRB(
      size.width * startPercent,
      0,
      size.width * endPercent,
      size.height,
    );
  }

  @override
  bool shouldReclip(_LyricsClipper oldClipper) {
    return oldClipper.startPercent != startPercent ||
        oldClipper.endPercent != endPercent;
  }
}

// 弹性滚动里这一行长什么样的缓存条目
class _ElasticRowCacheEntry {
  const _ElasticRowCacheEntry(this.hash, this.widget);

  final int hash;
  final Widget widget;
}

// 单行独立的退场动画状态
class _LineExitEntry {
  _LineExitEntry({required this.controller, required this.duration});

  final AnimationController controller;
  final Duration duration;
}

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';

import '../page/playlist/playlist_models.dart';

@immutable
class LyricGlowStyle {
  const LyricGlowStyle({
    required this.color,
    this.peakAlpha = 0.45,
    this.radiusEm = 0.15,
    this.haloEm = 0.0,
  });

  final Color color;

  final double peakAlpha;

  final double radiusEm;

  final double haloEm;

  bool get isVisible => peakAlpha > 0.0 && radiusEm > 0.0;

  @override
  bool operator ==(Object other) =>
      other is LyricGlowStyle &&
      other.color == color &&
      other.peakAlpha == peakAlpha &&
      other.radiusEm == radiusEm &&
      other.haloEm == haloEm;

  @override
  int get hashCode => Object.hash(color, peakAlpha, radiusEm, haloEm);
}

class KaraokeLineText extends StatefulWidget {
  const KaraokeLineText({
    super.key,
    required this.tokens,
    required this.baseStyle,
    required this.highlightStyle,
    required this.currentTime,
    required this.isPlaying,
    this.textAlign = TextAlign.center,
    this.highlightFactor = 1.0,
    this.enableFloating = true,
    this.glow,
  });

  final List<LyricToken> tokens;

  final TextStyle baseStyle;
  final TextStyle highlightStyle;

  final Duration currentTime;
  final bool isPlaying;
  final TextAlign textAlign;

  final double highlightFactor;

  // 是否启用逐字上浮动效
  // 关闭时渲染路径与旧实现应该一致
  final bool enableFloating;

  // 长音节辉光；null 表示不发光
  final LyricGlowStyle? glow;

  // 长音节强调阈值：仅对空格划分出的短独立词触发
  static const double _kEmphasisMinTokenMs = 1000.0;
  static const int _kEmphasisMaxWordChars = 7;

  // 剥离不应进入展示文本的停顿/BOM 零宽控制符（保留 \u200C/\u200D 以避免破坏 Emoji 与连字塑形）
  static String _stripPauseChars(String text) {
    if (!text.contains('\u200B') &&
        !text.contains('\uFEFF') &&
        !text.contains('\u2060')) {
      return text;
    }
    return text
        .replaceAll('\u200B', '')
        .replaceAll('\uFEFF', '')
        .replaceAll('\u2060', '');
  }

  // 将 token 列表拼接为干净的展示文本
  static String displayTextOf(List<LyricToken> tokens) =>
      tokens.map((LyricToken token) => _stripPauseChars(token.text)).join();

  // 判定单个 token 是否是满足长音节强调条件的独立词，并返回其可见核心字符区间
  @visibleForTesting
  static ({int visStart, int visEnd})? resolveEmphasisSpan({
    required String fullText,
    required int startChar,
    required int endChar,
    required double durationMs,
  }) {
    if (durationMs < _kEmphasisMinTokenMs ||
        startChar < 0 ||
        endChar > fullText.length ||
        endChar <= startChar) {
      return null;
    }

    int visStart = startChar;
    while (visStart < endChar &&
        _isBoundaryOrPause(fullText.codeUnitAt(visStart))) {
      visStart++;
    }
    int visEnd = endChar;
    while (visEnd > visStart &&
        _isBoundaryOrPause(fullText.codeUnitAt(visEnd - 1))) {
      visEnd--;
    }
    if (visStart >= visEnd) {
      return null;
    }

    // 词内部不能包含空白（避免多词合并的单个 token 误触发）
    for (int idx = visStart; idx < visEnd; idx++) {
      if (_isWordSeparator(fullText.codeUnitAt(idx))) {
        return null;
      }
    }

    // 跳过零宽控制符，检查左右是否为行首/行尾或空格
    int prev = visStart - 1;
    while (prev >= 0 && _isZeroWidthOrInvisible(fullText.codeUnitAt(prev))) {
      prev--;
    }
    final bool hasLeftBoundary =
        prev < 0 || _isWordSeparator(fullText.codeUnitAt(prev));
    if (!hasLeftBoundary) return null;

    int next = visEnd;
    while (next < fullText.length &&
        _isZeroWidthOrInvisible(fullText.codeUnitAt(next))) {
      next++;
    }
    final bool hasRightBoundary =
        next >= fullText.length || _isWordSeparator(fullText.codeUnitAt(next));
    if (!hasRightBoundary) return null;

    int visibleChars = 0;
    for (final int rune in fullText.substring(visStart, visEnd).runes) {
      if (!_isZeroWidthOrInvisible(rune)) {
        visibleChars++;
      }
    }
    if (visibleChars <= 0 || visibleChars > _kEmphasisMaxWordChars) {
      return null;
    }

    return (visStart: visStart, visEnd: visEnd);
  }

  /// 将原始音节 token 序列按空格分词边界聚合成运动/强调单元：
  /// - 英文、韩文等空格分词语种：跨过音节间的 `\u200B` 停顿合并为完整单词，
  ///   若单个 token 内含词间空格（如连读 `ma` + `ke it`）则按字数比例切开归属各自单词；
  /// - 中文汉字 / 日文假名：保持单 token 不跨字合并，保留逐字波浪上浮且避免误触发辉光。
  @visibleForTesting
  static List<KaraokeWordUnit> buildWordUnits(List<LyricToken> tokens) {
    if (tokens.isEmpty) return const <KaraokeWordUnit>[];

    final List<String> cleanedTexts = <String>[
      for (final LyricToken t in tokens) _stripPauseChars(t.text),
    ];
    final String fullText = cleanedTexts.join();
    final List<KaraokeWordUnit> units = <KaraokeWordUnit>[];

    int? openStartChar;
    int? openEndChar;
    double openStartMs = 0.0;
    double openEndMs = 0.0;

    void emitUnit(int startChar, int endChar, double startMs, double endMs) {
      if (endChar <= startChar) return;
      final ({int visStart, int visEnd})? emphasisSpan = resolveEmphasisSpan(
        fullText: fullText,
        startChar: startChar,
        endChar: endChar,
        durationMs: endMs - startMs,
      );
      units.add(
        KaraokeWordUnit(
          startChar: startChar,
          endChar: endChar,
          startMs: startMs,
          endMs: endMs,
          emphasisSpan: emphasisSpan,
        ),
      );
    }

    void flushOpen() {
      if (openStartChar != null && openEndChar != null) {
        emitUnit(openStartChar!, openEndChar!, openStartMs, openEndMs);
      }
      openStartChar = null;
      openEndChar = null;
      openStartMs = 0.0;
      openEndMs = 0.0;
    }

    int charCursor = 0;
    for (int i = 0; i < tokens.length; i++) {
      final LyricToken token = tokens[i];
      final int len = cleanedTexts[i].length;
      final int startChar = charCursor;
      final int endChar = charCursor + len;
      charCursor = endChar;
      if (len == 0) continue;

      final double startMs = token.start.inMicroseconds / 1000.0;
      double endMs = token.end.inMicroseconds / 1000.0;
      if (endMs <= startMs) {
        final double? nextStart = i + 1 < tokens.length
            ? tokens[i + 1].start.inMicroseconds / 1000.0
            : null;
        endMs = (nextStart != null && nextStart > startMs)
            ? nextStart
            : startMs;
      }

      // 计算 token 内部可见区间，用于跨词连读 token（如 "ke it "）按比例插值时间
      int tokVisStart = startChar;
      while (tokVisStart < endChar &&
          _isBoundaryOrPause(fullText.codeUnitAt(tokVisStart))) {
        tokVisStart++;
      }
      int tokVisEnd = endChar;
      while (tokVisEnd > tokVisStart &&
          _isBoundaryOrPause(fullText.codeUnitAt(tokVisEnd - 1))) {
        tokVisEnd--;
      }
      final int tokVisLen = tokVisEnd - tokVisStart;
      final double tokDuration = endMs - startMs;

      int p = startChar;
      while (p < endChar) {
        final int codeUnit = fullText.codeUnitAt(p);
        if (_isWordSeparator(codeUnit)) {
          flushOpen();
          p++;
          continue;
        }
        if (_isZeroWidthOrInvisible(codeUnit)) {
          // 音节间的零宽控制符不截断正在聚合的单词
          p++;
          continue;
        }

        int q = p + 1;
        while (q < endChar && !_isWordSeparator(fullText.codeUnitAt(q))) {
          q++;
        }
        // 裁掉片段尾部可能紧贴的零宽控制符（保留内部 \u200D 供 Emoji/连字使用）
        int sliceEnd = q;
        while (sliceEnd > p &&
            _isZeroWidthOrInvisible(fullText.codeUnitAt(sliceEnd - 1))) {
          sliceEnd--;
        }
        if (sliceEnd <= p) {
          p = q;
          continue;
        }

        final double sliceStartMs;
        final double sliceEndMs;
        if (tokVisLen > 0 && (p > tokVisStart || sliceEnd < tokVisEnd)) {
          sliceStartMs =
              startMs + tokDuration * ((p - tokVisStart) / tokVisLen);
          sliceEndMs =
              startMs + tokDuration * ((sliceEnd - tokVisStart) / tokVisLen);
        } else {
          sliceStartMs = startMs;
          sliceEndMs = endMs;
        }

        final String sliceText = fullText.substring(p, sliceEnd);
        if (_containsContinuousScript(sliceText)) {
          // 汉字/假名不跨 token 合并，保持逐字上浮
          flushOpen();
          emitUnit(p, sliceEnd, sliceStartMs, sliceEndMs);
        } else if (openStartChar == null) {
          openStartChar = p;
          openEndChar = sliceEnd;
          openStartMs = sliceStartMs;
          openEndMs = sliceEndMs;
        } else {
          openEndChar = sliceEnd;
          if (sliceStartMs < openStartMs) openStartMs = sliceStartMs;
          if (sliceEndMs > openEndMs) openEndMs = sliceEndMs;
        }

        p = q;
      }
    }

    flushOpen();
    return units;
  }

  static bool _isZeroWidthOrInvisible(int codeUnit) =>
      codeUnit == 0x200B || // ZWSP
      codeUnit == 0x200C || // ZWNJ
      codeUnit == 0x200D || // ZWJ
      codeUnit == 0x200E || // LRM
      codeUnit == 0x200F || // RLM
      (codeUnit >= 0x202A && codeUnit <= 0x202E) || // Bidi controls
      codeUnit == 0x2060 || // Word Joiner
      (codeUnit >= 0x2066 && codeUnit <= 0x2069) || // Bidi isolates
      codeUnit == 0xFEFF || // BOM / ZWNBSP
      codeUnit == 0x00AD || // Soft hyphen
      codeUnit == 0x034F; // Combining grapheme joiner

  static bool _isWordSeparator(int codeUnit) =>
      codeUnit == 0x20 || // 普通空格
      codeUnit == 0x09 || // Tab
      codeUnit == 0x0A || // LF
      codeUnit == 0x0D || // CR
      codeUnit == 0x00A0 || // NBSP
      codeUnit == 0x1680 || // Ogham space
      (codeUnit >= 0x2000 && codeUnit <= 0x200A) || // En/Em/Thin spaces
      codeUnit == 0x202F || // Narrow NBSP
      codeUnit == 0x205F || // Mathematical space
      codeUnit == 0x3000; // 全角空格

  static bool _isBoundaryOrPause(int codeUnit) =>
      _isWordSeparator(codeUnit) || _isZeroWidthOrInvisible(codeUnit);

  // 仅覆盖无空格连续书写的汉字与日文假名（不含韩文，韩文以空格分词可正常按词合并）
  static bool _containsContinuousScript(String text) {
    for (final int rune in text.runes) {
      if (_isContinuousScriptRune(rune)) return true;
    }
    return false;
  }

  static bool _isContinuousScriptRune(int rune) =>
      (rune >= 0x3040 && rune <= 0x30FF) || // 平假名 / 片假名
      (rune >= 0x31F0 && rune <= 0x31FF) || // 片假名扩展
      (rune >= 0x3400 && rune <= 0x4DBF) || // 汉字扩展 A
      (rune >= 0x4E00 && rune <= 0x9FFF) || // 汉字基本区
      (rune >= 0xF900 && rune <= 0xFAFF) || // 兼容汉字
      (rune >= 0xFF66 && rune <= 0xFF9F) || // 半角片假名
      (rune >= 0x20000 && rune <= 0x2FA1F); // 汉字扩展 B 及以后

  @override
  State<KaraokeLineText> createState() => _KaraokeLineTextState();
}

/// 按空格分词边界聚合后的单词/运动单元（供上浮与长音节强调共用）
@visibleForTesting
class KaraokeWordUnit {
  const KaraokeWordUnit({
    required this.startChar,
    required this.endChar,
    required this.startMs,
    required this.endMs,
    this.emphasisSpan,
  });

  final int startChar;
  final int endChar;
  final double startMs;
  final double endMs;
  final ({int visStart, int visEnd})? emphasisSpan;

  double get durationMs => endMs - startMs;
}

/// 单个可见字形在单行上的布局盒
class _RowBox {
  const _RowBox({required this.rowIndex, required this.rect});

  final int rowIndex;
  final Rect rect;
}

/// 乐句分段前提取出的原始可见推进片段
class _RawSweepPiece {
  const _RawSweepPiece({
    required this.startChar,
    required this.endChar,
    required this.rowIndex,
    required this.box,
    required this.startMs,
    required this.endMs,
    required this.wordUnitIndex,
  });

  final int startChar;
  final int endChar;
  final int rowIndex;
  final Rect box;
  final double startMs;
  final double endMs;
  final int wordUnitIndex;
}

/// 单个可见水平字形切片（位于单一行上、不含空白间隙的连续墨迹区）
class _SweepSegment {
  const _SweepSegment({
    required this.startChar,
    required this.endChar,
    required this.rowIndex,
    required this.box,
    required this.clipBox,
    required this.startMs,
    required this.endMs,
    required this.startU,
    required this.endU,
    required this.sweepSpanU,
    required this.wordUnitIndex,
  });

  final int startChar;
  final int endChar;
  final int rowIndex;
  final Rect box;
  // 非上浮模式使用的横向扩展裁剪盒（向相邻空格中点与行边缘延展，避免斜体字形悬挑被裁）
  final Rect clipBox;
  final double startMs;
  final double endMs;
  final double startU;
  final double endU;
  // 本段在 [startMs, endMs] 内推进的虚拟坐标增量：
  // 乐句首段包含前置 +fade（0% 柔入），末段包含后置 +fade（100% 柔出），中间段等于 box.width
  final double sweepSpanU;
  final int wordUnitIndex;

  double get durationMs => endMs - startMs;

  double localEdgeX(double sweepU) => box.left + (sweepU - startU);
}

/// 由连续演唱（相邻可见段间隙 <= 停顿阈值）构成的 1D 虚拟墨迹擦除轴
class _SweepPhrase {
  const _SweepPhrase({
    required this.segments,
    required this.totalU,
    required this.fade,
  });

  final List<_SweepSegment> segments;
  final double totalU;
  final double fade;

  /// 计算当前时刻在该乐句虚拟坐标轴上的推进位置：
  /// - 乐句开始前返回 -fade（0% 高亮，零跳变柔入）
  /// - 乐句结束时达到 totalU + fade（100% 高亮，零跳变柔出）
  /// - 各段单调累加，即便脏歌词时间戳轻度重叠也不会出现倒退或跳变
  double sweepUAt(double timeMs) {
    if (segments.isEmpty) return 0.0;
    double u = -fade;
    for (final _SweepSegment seg in segments) {
      final double duration = seg.durationMs;
      final double progress = duration <= 0.0
          ? (timeMs >= seg.startMs ? 1.0 : 0.0)
          : ((timeMs - seg.startMs) / duration).clamp(0.0, 1.0);
      u += seg.sweepSpanU * progress;
    }
    return u;
  }
}

/// 将渲染矩形（单词、长音节单字）映射到所属乐句的 1D 虚拟坐标区间
class _InkSlice {
  const _InkSlice({
    required this.rowIndex,
    required this.box,
    required this.phraseIndex,
    required this.startU,
    required this.endU,
  });

  final int rowIndex;
  final Rect box;
  final int phraseIndex;
  final double startU;
  final double endU;

  double localEdgeX(double sweepU) => box.left + (sweepU - startU);
}

class _WordGeometry {
  const _WordGeometry({
    required this.startCharIndex,
    required this.endCharIndex,
    required this.startMs,
    required this.endMs,
    required this.boxes,
    required this.slices,
    required this.charBoxes,
  });

  final int startCharIndex;
  final int endCharIndex;
  final double startMs;
  final double endMs;
  final List<Rect> boxes;
  final List<_InkSlice> slices;

  // 长音节按字拆出的几何；空表示该词不参与强调动画
  final List<_CharGeometry> charBoxes;

  double get durationMs => endMs - startMs;
}

// 单个字符在段落坐标系中的位置（可能跨行，因此是列表）
class _CharGeometry {
  _CharGeometry({
    required this.charIndex,
    required this.text,
    required this.boxes,
    required this.slices,
    required this.rowTop,
  });

  final int charIndex;
  final String text;
  final List<Rect> boxes;
  final List<_InkSlice> slices;

  final double rowTop;

  // 只画阴影的段落，布局期构建一次；每帧只改图层 alpha
  TextPainter? glowPainter;
  Offset glowOrigin = Offset.zero;
}

class _KaraokeLineTextState extends State<KaraokeLineText>
    with SingleTickerProviderStateMixin {
  // 对称软边羽化半径（相对字号）：单侧 0.22em
  // 渐变中心精确同步字界，稳健越过字距留白为下一字柔和预染色且首尾速率均衡
  static const double _kFadeRatio = 0.22;

  // 相邻可见段间隙超过该阈值时切分为新乐句，避免句中长停顿时下一字悬停半亮
  static const double _kPhrasePauseBreakMs = 250.0;
  // 同一拆音节单词内部（如 ma + ke）的停顿容忍阈值
  static const double _kIntraWordPauseBreakMs = 600.0;

  // 主行上浮幅度：相对字号的比例，以及像素上下限
  static const double _kFloatDistanceRatio = 0.07;
  static const double _kFloatDistanceMin = 1.7;
  static const double _kFloatDistanceMax = 3.3;
  // 上浮动画最小时长（与沉淀判定共用，避免提前切换导致微跳）
  static const double _kFloatRiseMinMs = 1000.0;

  // 长音节强调
  // 错峰：整个词分摊 du / 1.8 的起步偏移
  static const double _kEmphasisStaggerSpan = 1.8;

  // 峰值时的形变量（相对字号 / 相对时长）
  static const double _kEmphasisScaleAmount = 0.1;
  static const double _kEmphasisPushEm = 0.045;
  static const double _kEmphasisLiftEm = 0.025;

  static const Curve _kEmphasisRise = Cubic(0.2, 0.4, 0.58, 1.0);
  static const Curve _kEmphasisFall = Cubic(0.3, 0.0, 0.58, 1.0);

  static const double _kGlowRadiusToSigma = 0.866;

  // 低于该强度的字不进入光晕层，避免每帧空转
  static const double _kGlowMinAlpha = 0.01;

  static const double _kGlowFadeScale = 1.8;

  late final Ticker _ticker;
  final ValueNotifier<double> _timeMs = ValueNotifier<double>(0);

  Duration _lastAudioTime = Duration.zero;
  DateTime _lastAudioUpdate = DateTime.now();

  TextPainter? _measurer;
  String _layoutKey = '';
  List<_SweepPhrase> _phrases = const <_SweepPhrase>[];
  List<({int phraseIndex, _SweepSegment segment})> _allSegments =
      const <({int phraseIndex, _SweepSegment segment})>[];
  List<_WordGeometry> _geometries = const <_WordGeometry>[];

  // 字形下伸（g/y 等）的墨迹会略微超出行盒，按行盒裁剪会被切掉
  List<Rect> _rowClipRects = const <Rect>[];
  Size _paragraphSize = Size.zero;

  // 逐字光晕段落，随几何一起重建/释放
  final List<TextPainter> _glowPainters = <TextPainter>[];

  String get _fullText => KaraokeLineText.displayTextOf(widget.tokens);

  double get _fadeWidth => (widget.baseStyle.fontSize ?? 16.0) * _kFadeRatio;

  double get _emphasisFontSize => widget.baseStyle.fontSize ?? 24.0;

  LyricGlowStyle? get _glow {
    final LyricGlowStyle? style = widget.glow;
    if (style == null || !style.isVisible) return null;
    return style;
  }

  @override
  void initState() {
    super.initState();
    _lastAudioTime = widget.currentTime;
    _lastAudioUpdate = DateTime.now();
    _timeMs.value = widget.currentTime.inMicroseconds / 1000.0;
    _ticker = createTicker(_onTick)..start();
  }

  static int _styleLayoutHash(TextStyle style) => Object.hash(
    style.fontFamily,
    style.fontSize,
    style.fontWeight,
    style.fontStyle,
    style.letterSpacing,
    style.wordSpacing,
    style.height,
    style.textBaseline,
    style.leadingDistribution,
    style.fontVariations == null ? null : Object.hashAll(style.fontVariations!),
    style.fontFeatures == null ? null : Object.hashAll(style.fontFeatures!),
  );

  @override
  void didUpdateWidget(covariant KaraokeLineText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentTime != widget.currentTime) {
      _lastAudioTime = widget.currentTime;
      _lastAudioUpdate = DateTime.now();
    }
    if (widget.isPlaying && !oldWidget.isPlaying) {
      // 从暂停恢复播放：以当前音频时间重新起算
      _lastAudioUpdate = DateTime.now();
    }
    if (_styleLayoutHash(oldWidget.baseStyle) !=
            _styleLayoutHash(widget.baseStyle) ||
        oldWidget.textAlign != widget.textAlign ||
        !identical(oldWidget.tokens, widget.tokens)) {
      _layoutKey = ''; // 仅影响排版的样式/文本变化时才重算几何，模糊与颜色变化不触发布局
    }
  }

  void _onTick(Duration _) {
    final Duration uiTime = widget.isPlaying
        ? _lastAudioTime + DateTime.now().difference(_lastAudioUpdate)
        : _lastAudioTime;
    _timeMs.value = uiTime.inMicroseconds / 1000.0;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _timeMs.dispose();
    _measurer?.dispose();
    _disposeGlowPainters();
    super.dispose();
  }

  void _disposeGlowPainters() {
    for (final TextPainter painter in _glowPainters) {
      painter.dispose();
    }
    _glowPainters.clear();
  }

  // 用与两层 Text 完全相同的样式/宽度/缩放/语言测量几何
  void _ensureGeometry({
    required double maxWidth,
    required TextStyle style,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required Locale? locale,
    required TextHeightBehavior? textHeightBehavior,
    required TextWidthBasis textWidthBasis,
    required double fontSize,
  }) {
    final String fullText = _fullText;
    final String widthKey = maxWidth.isFinite
        ? maxWidth.toStringAsFixed(2)
        : 'inf';
    final String key =
        '${fullText.hashCode}|$widthKey|${_styleLayoutHash(style)}'
        '|${widget.textAlign.name}'
        '|${textScaler.hashCode}|${textDirection.name}'
        '|${locale?.toLanguageTag() ?? ''}'
        '|${textHeightBehavior.hashCode}|${textWidthBasis.name}'
        '|${_glow?.hashCode ?? 0}|$fontSize';
    if (key == _layoutKey && _measurer != null) {
      return;
    }
    _measurer?.dispose();
    _disposeGlowPainters();
    final TextPainter painter = TextPainter(
      text: TextSpan(text: fullText, style: style),
      textDirection: textDirection,
      textAlign: widget.textAlign,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      textWidthBasis: textWidthBasis,
    )..layout(minWidth: maxWidth.isFinite ? maxWidth : 0.0, maxWidth: maxWidth);
    _measurer = painter;
    _layoutKey = key;
    _paragraphSize = Size(painter.width, painter.height);

    final double width = maxWidth.isFinite ? maxWidth : _paragraphSize.width;
    final List<Rect> rows = _lineRects(painter, width);
    // 行矩形只覆盖行盒；裁剪带把底部扩到字体盒底，供所有颜色层共用
    final List<Rect> clipRows = _buildRowClipRects(painter, rows, width);
    _rowClipRects = clipRows;

    final List<LyricToken> tokens = widget.tokens;
    final double fade = _fadeWidth;

    // 1. 按空格分词聚合单词单元（供上浮、长音节强调与词内短停顿归并共用）
    final List<KaraokeWordUnit> wordUnits = KaraokeLineText.buildWordUnits(
      tokens,
    );

    // 2. 提取所有可见墨迹推进片段：跳过空格、空停顿占位与零宽/零盒字符，按像素宽度比例分配时间
    final List<_RawSweepPiece> rawPieces = <_RawSweepPiece>[];
    int charCursor = 0;
    int unitCursor = 0;
    int findWordUnitIndex(int charPos) {
      while (unitCursor < wordUnits.length &&
          wordUnits[unitCursor].endChar <= charPos) {
        unitCursor++;
      }
      if (unitCursor < wordUnits.length &&
          charPos >= wordUnits[unitCursor].startChar &&
          charPos < wordUnits[unitCursor].endChar) {
        return unitCursor;
      }
      return -1;
    }

    for (int i = 0; i < tokens.length; i++) {
      final LyricToken token = tokens[i];
      final String cleaned = KaraokeLineText._stripPauseChars(token.text);
      final int tokenStartChar = charCursor;
      final int tokenEndChar = charCursor + cleaned.length;
      charCursor = tokenEndChar;
      if (cleaned.isEmpty) continue;

      final double startMs = token.start.inMicroseconds / 1000.0;
      double endMs = token.end.inMicroseconds / 1000.0;
      if (endMs <= startMs) {
        final double? nextStart = i + 1 < tokens.length
            ? tokens[i + 1].start.inMicroseconds / 1000.0
            : null;
        endMs = (nextStart != null && nextStart > startMs)
            ? nextStart
            : startMs;
      }

      final List<({int start, int end, List<_RowBox> rowBoxes})> visibleRuns =
          <({int start, int end, List<_RowBox> rowBoxes})>[];
      double totalTokenWidth = 0.0;

      int p = tokenStartChar;
      while (p < tokenEndChar) {
        final int cu = fullText.codeUnitAt(p);
        if (KaraokeLineText._isWordSeparator(cu) ||
            KaraokeLineText._isZeroWidthOrInvisible(cu)) {
          p++;
          continue;
        }
        int q = p + 1;
        while (q < tokenEndChar &&
            !KaraokeLineText._isWordSeparator(fullText.codeUnitAt(q))) {
          q++;
        }
        int runEnd = q;
        while (runEnd > p &&
            KaraokeLineText._isZeroWidthOrInvisible(
              fullText.codeUnitAt(runEnd - 1),
            )) {
          runEnd--;
        }
        if (runEnd > p) {
          final List<_RowBox> rowBoxes = _visibleRowBoxesForRange(
            painter,
            p,
            runEnd,
            rows,
            clipRows,
          );
          if (rowBoxes.isNotEmpty) {
            for (final _RowBox rb in rowBoxes) {
              totalTokenWidth += rb.rect.width;
            }
            visibleRuns.add((start: p, end: runEnd, rowBoxes: rowBoxes));
          }
        }
        p = q;
      }

      if (visibleRuns.isEmpty || totalTokenWidth <= 0.0) continue;

      final double tokenDuration = endMs - startMs;
      double accWidth = 0.0;
      for (final ({int start, int end, List<_RowBox> rowBoxes}) run
          in visibleRuns) {
        final int unitIdx = findWordUnitIndex(run.start);
        for (final _RowBox rb in run.rowBoxes) {
          final double pieceStartMs =
              startMs + tokenDuration * (accWidth / totalTokenWidth);
          accWidth += rb.rect.width;
          final double pieceEndMs =
              startMs + tokenDuration * (accWidth / totalTokenWidth);
          rawPieces.add(
            _RawSweepPiece(
              startChar: run.start,
              endChar: run.end,
              rowIndex: rb.rowIndex,
              box: rb.rect,
              startMs: pieceStartMs,
              endMs: pieceEndMs,
              wordUnitIndex: unitIdx,
            ),
          );
        }
      }
    }

    // 预计算每个原始片段在非上浮模式下的横向扩展裁剪盒（相邻空格取中点、行首尾延展到行边）
    final List<Rect> nonFloatingClipBoxes = List<Rect>.generate(
      rawPieces.length,
      (int idx) => rawPieces[idx].box,
    );
    final Map<int, List<int>> pieceIndicesByRow = <int, List<int>>{};
    for (int idx = 0; idx < rawPieces.length; idx++) {
      pieceIndicesByRow
          .putIfAbsent(rawPieces[idx].rowIndex, () => <int>[])
          .add(idx);
    }
    for (final MapEntry<int, List<int>> entry in pieceIndicesByRow.entries) {
      final int rowIndex = entry.key;
      final List<int> indices = entry.value
        ..sort(
          (int a, int b) =>
              rawPieces[a].box.left.compareTo(rawPieces[b].box.left),
        );
      final Rect rowClip = rowIndex < clipRows.length
          ? clipRows[rowIndex]
          : Rect.fromLTWH(0, 0, width, _paragraphSize.height);
      for (int k = 0; k < indices.length; k++) {
        final int idx = indices[k];
        final Rect cur = rawPieces[idx].box;
        final double clipLeft = k == 0
            ? rowClip.left
            : (rawPieces[indices[k - 1]].box.right + cur.left) * 0.5;
        final double clipRight = k == indices.length - 1
            ? rowClip.right
            : (cur.right + rawPieces[indices[k + 1]].box.left) * 0.5;
        nonFloatingClipBoxes[idx] = Rect.fromLTRB(
          math.min(clipLeft, cur.left),
          cur.top,
          math.max(clipRight, cur.right),
          cur.bottom,
        );
      }
    }

    // 3. 按停顿阈值把连续可见片段聚合成 _SweepPhrase，建立 1D 虚拟墨迹坐标轴 u
    final List<_SweepPhrase> phrases = <_SweepPhrase>[];
    final List<({int phraseIndex, _SweepSegment segment})> allSegments =
        <({int phraseIndex, _SweepSegment segment})>[];
    final Map<int, List<({int phraseIndex, _SweepSegment segment})>>
    segmentsByUnit = <int, List<({int phraseIndex, _SweepSegment segment})>>{};

    if (rawPieces.isNotEmpty) {
      int phraseStart = 0;
      void commitPhrase(int startIdx, int endIdx) {
        final int phraseIndex = phrases.length;
        final int count = endIdx - startIdx;
        final List<_SweepSegment> segs = <_SweepSegment>[];
        double u = 0.0;
        for (int k = 0; k < count; k++) {
          final int rawIdx = startIdx + k;
          final _RawSweepPiece piece = rawPieces[rawIdx];
          final double segWidth = piece.box.width;
          final double startU = u;
          final double endU = u + segWidth;
          u = endU;

          double spanU = segWidth;
          if (k == 0) spanU += fade;
          if (k == count - 1) spanU += fade;

          final _SweepSegment seg = _SweepSegment(
            startChar: piece.startChar,
            endChar: piece.endChar,
            rowIndex: piece.rowIndex,
            box: piece.box,
            clipBox: nonFloatingClipBoxes[rawIdx],
            startMs: piece.startMs,
            endMs: piece.endMs,
            startU: startU,
            endU: endU,
            sweepSpanU: spanU,
            wordUnitIndex: piece.wordUnitIndex,
          );
          segs.add(seg);
          final ({int phraseIndex, _SweepSegment segment}) entry = (
            phraseIndex: phraseIndex,
            segment: seg,
          );
          allSegments.add(entry);
          if (piece.wordUnitIndex >= 0) {
            segmentsByUnit
                .putIfAbsent(
                  piece.wordUnitIndex,
                  () => <({int phraseIndex, _SweepSegment segment})>[],
                )
                .add(entry);
          }
        }
        phrases.add(_SweepPhrase(segments: segs, totalU: u, fade: fade));
      }

      for (int i = 1; i < rawPieces.length; i++) {
        final _RawSweepPiece prev = rawPieces[i - 1];
        final _RawSweepPiece cur = rawPieces[i];
        final double gapMs = cur.startMs - prev.endMs;
        final bool sameWordUnit =
            prev.wordUnitIndex >= 0 && prev.wordUnitIndex == cur.wordUnitIndex;
        final double breakThreshold = sameWordUnit
            ? _kIntraWordPauseBreakMs
            : _kPhrasePauseBreakMs;
        if (gapMs > breakThreshold) {
          commitPhrase(phraseStart, i);
          phraseStart = i;
        }
      }
      commitPhrase(phraseStart, rawPieces.length);
    }

    _phrases = phrases;
    _allSegments = allSegments;

    // 4. 为每个单词单元与长音节单字绑定 _InkSlice，供上浮与辉光按空间连续着色
    final List<_WordGeometry> geometries = <_WordGeometry>[];
    for (int unitIdx = 0; unitIdx < wordUnits.length; unitIdx++) {
      final KaraokeWordUnit unit = wordUnits[unitIdx];
      final List<({int phraseIndex, _SweepSegment segment})> unitSegs =
          segmentsByUnit[unitIdx] ??
          const <({int phraseIndex, _SweepSegment segment})>[];
      final List<_InkSlice> unitSlices = _buildUnitInkSlices(unitSegs);
      final List<Rect> fullRowBoxes = unitSlices.isNotEmpty
          ? <Rect>[for (final _InkSlice s in unitSlices) s.box]
          : _clipBoxesForRange(
              painter,
              unit.startChar,
              unit.endChar,
              rows,
              clipRows,
            );

      final ({int visStart, int visEnd})? emphasisSpan = unit.emphasisSpan;
      // 长音节：逐字拆几何，供强调动画单独缩放/位移
      final List<_CharGeometry> charBoxes = emphasisSpan != null
          ? _buildCharBoxes(
              painter,
              emphasisSpan.visStart,
              emphasisSpan.visEnd,
              fullText.substring(emphasisSpan.visStart, emphasisSpan.visEnd),
              rows,
              clipRows,
              unitSlices,
            )
          : const <_CharGeometry>[];

      if (charBoxes.isNotEmpty && _glow != null) {
        _attachGlowPainters(
          charBoxes: charBoxes,
          style: style,
          textScaler: textScaler,
          textDirection: textDirection,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
          textWidthBasis: textWidthBasis,
          fontSize: fontSize,
        );
      }

      geometries.add(
        _WordGeometry(
          startCharIndex: unit.startChar,
          endCharIndex: unit.endChar,
          startMs: unit.startMs,
          endMs: unit.endMs,
          boxes: fullRowBoxes,
          slices: unitSlices,
          charBoxes: charBoxes,
        ),
      );
    }
    _geometries = geometries;
  }

  // 把归属于同一单词单元的 _SweepSegment 按 (rowIndex, phraseIndex) 合并为连续 _InkSlice
  List<_InkSlice> _buildUnitInkSlices(
    List<({int phraseIndex, _SweepSegment segment})> unitSegs,
  ) {
    if (unitSegs.isEmpty) return const <_InkSlice>[];
    final List<_InkSlice> slices = <_InkSlice>[];
    int i = 0;
    while (i < unitSegs.length) {
      final int phraseIndex = unitSegs[i].phraseIndex;
      final _SweepSegment first = unitSegs[i].segment;
      final int rowIndex = first.rowIndex;
      double left = first.box.left;
      double right = first.box.right;
      double top = first.box.top;
      double bottom = first.box.bottom;
      final double startU = first.startU;
      double endU = first.endU;
      int j = i + 1;
      while (j < unitSegs.length &&
          unitSegs[j].phraseIndex == phraseIndex &&
          unitSegs[j].segment.rowIndex == rowIndex) {
        final _SweepSegment seg = unitSegs[j].segment;
        left = math.min(left, seg.box.left);
        right = math.max(right, seg.box.right);
        top = math.min(top, seg.box.top);
        bottom = math.max(bottom, seg.box.bottom);
        endU = seg.endU;
        j++;
      }
      slices.add(
        _InkSlice(
          rowIndex: rowIndex,
          box: Rect.fromLTRB(left, top, right, bottom),
          phraseIndex: phraseIndex,
          startU: startU,
          endU: endU,
        ),
      );
      i = j;
    }
    return slices;
  }

  // 将单字的布局盒映射到其所在单词单元的 _InkSlice（保持同词同行的 localEdgeX 严格一致）
  List<_InkSlice> _mapBoxesToUnitSlices(
    List<Rect> charBoxes,
    List<Rect> rows,
    List<_InkSlice> unitSlices,
  ) {
    if (charBoxes.isEmpty || unitSlices.isEmpty) return const <_InkSlice>[];
    final List<_InkSlice> result = <_InkSlice>[];
    for (final Rect box in charBoxes) {
      final int rowIndex = _rowIndexAt(box.center.dy, rows);
      _InkSlice? matched;
      double bestDistance = double.infinity;
      for (final _InkSlice candidate in unitSlices) {
        if (candidate.rowIndex != rowIndex) continue;
        final double center = box.center.dx;
        if (center >= candidate.box.left - 0.5 &&
            center <= candidate.box.right + 0.5) {
          matched = candidate;
          break;
        }
        final double dist = center < candidate.box.left
            ? candidate.box.left - center
            : center - candidate.box.right;
        if (dist < bestDistance) {
          bestDistance = dist;
          matched = candidate;
        }
      }
      matched ??= unitSlices.first;
      final double localStartU = matched.startU + (box.left - matched.box.left);
      result.add(
        _InkSlice(
          rowIndex: matched.rowIndex,
          box: box,
          phraseIndex: matched.phraseIndex,
          startU: localStartU,
          endU: localStartU + box.width,
        ),
      );
    }
    return result;
  }

  // 提取一段非空白文本在各行上的可见布局盒（过滤实际宽度 <= 0.01 的不可见盒，同行合并）
  List<_RowBox> _visibleRowBoxesForRange(
    TextPainter painter,
    int startChar,
    int endChar,
    List<Rect> rows,
    List<Rect> clipRows,
  ) {
    if (endChar <= startChar || rows.isEmpty) return const <_RowBox>[];
    final Map<int, ({double left, double right})> byRow =
        <int, ({double left, double right})>{};
    for (final ui.TextBox box in painter.getBoxesForSelection(
      TextSelection(baseOffset: startChar, extentOffset: endChar),
    )) {
      final Rect rect = box.toRect();
      if (rect.width <= 0.01) continue;
      final double midY = (rect.top + rect.bottom) / 2.0;
      final int rowIndex = _rowIndexAt(midY, rows);
      if (rowIndex < 0 || rowIndex >= clipRows.length) continue;
      final ({double left, double right})? existing = byRow[rowIndex];
      if (existing == null) {
        byRow[rowIndex] = (left: rect.left, right: rect.right);
      } else {
        byRow[rowIndex] = (
          left: math.min(existing.left, rect.left),
          right: math.max(existing.right, rect.right),
        );
      }
    }
    if (byRow.isEmpty) return const <_RowBox>[];
    final List<int> rowIndices = byRow.keys.toList()..sort();
    return <_RowBox>[
      for (final int rowIndex in rowIndices)
        _RowBox(
          rowIndex: rowIndex,
          rect: Rect.fromLTRB(
            byRow[rowIndex]!.left,
            clipRows[rowIndex].top,
            byRow[rowIndex]!.right,
            clipRows[rowIndex].bottom,
          ),
        ),
    ];
  }

  // 合并同一行内水平相接或重叠的矩形，消除相邻字之间的子像素裁剪缝并减少 Path 节点
  static List<Rect> _mergeRowRects(List<Rect> rects) {
    if (rects.length <= 1) return rects;
    final List<Rect> sorted = List<Rect>.of(rects)
      ..sort((Rect a, Rect b) {
        final int topCmp = a.top.compareTo(b.top);
        if (topCmp != 0) return topCmp;
        return a.left.compareTo(b.left);
      });
    final List<Rect> merged = <Rect>[sorted.first];
    for (int i = 1; i < sorted.length; i++) {
      final Rect cur = sorted[i];
      final Rect prev = merged.last;
      if ((cur.top - prev.top).abs() < 0.5 &&
          (cur.bottom - prev.bottom).abs() < 0.5 &&
          cur.left <= prev.right + 0.5) {
        merged[merged.length - 1] = Rect.fromLTRB(
          prev.left,
          math.min(prev.top, cur.top),
          math.max(prev.right, cur.right),
          math.max(prev.bottom, cur.bottom),
        );
      } else {
        merged.add(cur);
      }
    }
    return merged;
  }

  // 行矩形：computeLineMetrics 的 height 是行高，逐行累加得到行顶
  List<Rect> _lineRects(TextPainter painter, double width) {
    final List<Rect> rows = <Rect>[];
    double top = 0.0;
    for (final ui.LineMetrics line in painter.computeLineMetrics()) {
      rows.add(Rect.fromLTWH(0, top, width, line.height));
      top += line.height;
    }
    return rows;
  }

  // y 落在第几行（行矩形是连续堆叠的，取最后一个 bottom 大于 y 的行）
  int _rowIndexAt(double y, List<Rect> rows) {
    for (int i = 0; i < rows.length; i++) {
      if (y < rows[i].bottom - 0.5) {
        return i;
      }
    }
    return rows.length - 1;
  }

  List<Rect> _buildRowClipRects(
    TextPainter painter,
    List<Rect> rows,
    double width,
  ) {
    if (rows.isEmpty) return const <Rect>[];
    final List<double> bottoms = <double>[
      for (final Rect row in rows) row.bottom,
    ];
    for (final ui.TextBox box in painter.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: painter.plainText.length),
    )) {
      final Rect rect = box.toRect();
      final int rowIndex = _rowIndexAt((rect.top + rect.bottom) / 2.0, rows);
      if (rowIndex >= 0 &&
          rowIndex < bottoms.length &&
          rect.bottom > bottoms[rowIndex]) {
        bottoms[rowIndex] = rect.bottom;
      }
    }
    return <Rect>[
      for (int i = 0; i < rows.length; i++)
        Rect.fromLTRB(0, rows[i].top, width, bottoms[i]),
    ];
  }

  // 取一段字符的盒子，纵向换成对应的行裁剪带
  List<Rect> _clipBoxesForRange(
    TextPainter painter,
    int startChar,
    int endChar,
    List<Rect> rows,
    List<Rect> clipRows,
  ) {
    if (endChar <= startChar) return const <Rect>[];
    final List<Rect> boxes = <Rect>[];
    for (final ui.TextBox box in painter.getBoxesForSelection(
      TextSelection(baseOffset: startChar, extentOffset: endChar),
    )) {
      final Rect rect = box.toRect();
      final double midY = (rect.top + rect.bottom) / 2.0;
      final int rowIndex = _rowIndexAt(midY, rows);
      final Rect row = (rowIndex >= 0 && rowIndex < clipRows.length)
          ? clipRows[rowIndex]
          : Rect.fromLTWH(0, 0, _paragraphSize.width, _clipBounds.bottom);
      // 横向用该段文字自身的盒子，纵向用整行的裁剪带
      boxes.add(Rect.fromLTRB(rect.left, row.top, rect.right, row.bottom));
    }
    return boxes;
  }

  // 把一个单词可见核心拆成单字几何（跳过零宽控制符与零宽排版盒）
  List<_CharGeometry> _buildCharBoxes(
    TextPainter painter,
    int startChar,
    int endChar,
    String tokenText,
    List<Rect> rows,
    List<Rect> clipRows,
    List<_InkSlice> unitSlices,
  ) {
    final List<_CharGeometry> result = <_CharGeometry>[];
    int cursor = startChar;
    int index = 0;
    while (cursor < endChar) {
      if (KaraokeLineText._isZeroWidthOrInvisible(
        tokenText.codeUnitAt(cursor - startChar),
      )) {
        cursor += 1;
        continue;
      }
      int next = cursor + 1;
      List<Rect> boxes = _clipBoxesForRange(
        painter,
        cursor,
        next,
        rows,
        clipRows,
      ).where((Rect r) => r.width > 0.01).toList();
      while (boxes.isEmpty && next < endChar) {
        if (KaraokeLineText._isZeroWidthOrInvisible(
          tokenText.codeUnitAt(next - startChar),
        )) {
          break;
        }
        next += 1;
        boxes = _clipBoxesForRange(
          painter,
          cursor,
          next,
          rows,
          clipRows,
        ).where((Rect r) => r.width > 0.01).toList();
      }
      if (boxes.isNotEmpty) {
        final int localStart = cursor - startChar;
        final int localEnd = math.min(next - startChar, tokenText.length);
        final int rowIndex = _rowIndexAt(boxes.first.center.dy, rows);
        final List<_InkSlice> charSlices = _mapBoxesToUnitSlices(
          boxes,
          rows,
          unitSlices,
        );
        result.add(
          _CharGeometry(
            charIndex: index,
            text: localStart < localEnd
                ? tokenText.substring(localStart, localEnd)
                : '',
            boxes: boxes,
            slices: charSlices,
            rowTop: (rowIndex >= 0 && rowIndex < clipRows.length)
                ? clipRows[rowIndex].top
                : boxes.first.top,
          ),
        );
        index += 1;
      }
      cursor = next;
    }
    return result;
  }

  // 为每个字构建一份只画阴影的段落
  void _attachGlowPainters({
    required List<_CharGeometry> charBoxes,
    required TextStyle style,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required Locale? locale,
    required TextHeightBehavior? textHeightBehavior,
    required TextWidthBasis textWidthBasis,
    required double fontSize,
  }) {
    final LyricGlowStyle glow = _glow!;
    final List<Shadow> shadows = <Shadow>[
      Shadow(
        color: glow.color.withValues(alpha: glow.peakAlpha),
        blurRadius: glow.radiusEm * fontSize * _kGlowRadiusToSigma,
      ),
    ];
    if (glow.haloEm > 0.0) {
      shadows.add(
        Shadow(
          color: glow.color.withValues(alpha: glow.peakAlpha * 0.45),
          blurRadius: glow.haloEm * fontSize * _kGlowRadiusToSigma,
        ),
      );
    }

    final TextStyle glowStyle = TextStyle(
      inherit: style.inherit,
      color: const Color(0x00000000),
      fontSize: style.fontSize,
      fontWeight: style.fontWeight,
      fontStyle: style.fontStyle,
      letterSpacing: style.letterSpacing,
      wordSpacing: style.wordSpacing,
      textBaseline: style.textBaseline,
      height: style.height,
      leadingDistribution: style.leadingDistribution,
      locale: style.locale,
      shadows: shadows,
      fontFeatures: style.fontFeatures,
      fontVariations: style.fontVariations,
      fontFamily: style.fontFamily,
      fontFamilyFallback: style.fontFamilyFallback,
      overflow: style.overflow,
    );

    for (final _CharGeometry char in charBoxes) {
      if (char.text.isEmpty) continue;
      final TextPainter painter = TextPainter(
        text: TextSpan(text: char.text, style: glowStyle),
        textDirection: textDirection,
        textScaler: textScaler,
        locale: locale,
        textHeightBehavior: textHeightBehavior,
        textWidthBasis: textWidthBasis,
      )..layout();

      final List<ui.TextBox> ownBoxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: char.text.length),
      );
      // 光晕段落按单字排版
      double left = char.boxes.first.left;
      if (ownBoxes.isNotEmpty) {
        left -= ownBoxes.first.toRect().left;
      }
      char.glowPainter = painter;
      char.glowOrigin = Offset(left, char.rowTop);
      _glowPainters.add(painter);
    }
  }

  static double _emphasisWave(double x) {
    if (x <= 0.0 || x >= 1.0) return 0.0;
    return x < 0.5
        ? _kEmphasisRise.transform(x * 2.0)
        : 1.0 - _kEmphasisFall.transform(x * 2.0 - 1.0);
  }

  // 所有行裁剪带的整体范围；底部可能超过段落高度
  Rect get _clipBounds {
    double bottom = _paragraphSize.height;
    for (final Rect rect in _rowClipRects) {
      if (rect.bottom > bottom) {
        bottom = rect.bottom;
      }
    }
    return Rect.fromLTWH(0, 0, _paragraphSize.width, bottom);
  }

  // 计算单个运动单元当前时刻的上浮位移
  double _calculateTokenFloatY({
    required _WordGeometry geometry,
    required double timeMs,
    required double maxFloatDistance,
    required double highlightFactor,
  }) {
    if (maxFloatDistance <= 0.0 || highlightFactor <= 0.0) return 0.0;
    if (timeMs < geometry.startMs) return 0.0;

    final double durationMs = geometry.durationMs;
    final double riseDuration = math.max(_kFloatRiseMinMs, durationMs);

    final double elapsed = timeMs - geometry.startMs;
    final double progress = (elapsed / riseDuration).clamp(0.0, 1.0);

    // 柔
    const Curve floatCurve = Curves.easeOut;
    final double curveValue = floatCurve.transform(progress);

    // 基础向上浮动位移
    final double floatY = -maxFloatDistance * curveValue;

    return floatY * highlightFactor;
  }

  // 单通道透明度软边遮罩（供辉光层及含自定义 shadows 的样式兜底使用）
  LinearGradient _edgeAlphaGradient({
    required Rect bounds,
    required double edgeX,
    required double fade,
    required bool highlightSide,
  }) {
    final double w = bounds.width <= 0.0 ? 1.0 : bounds.width;
    final double safeFade = math.max(fade, 0.5);
    final double alignStart = ((edgeX - safeFade) / w) * 2.0 - 1.0;
    final double alignEnd = ((edgeX + safeFade) / w) * 2.0 - 1.0;
    return LinearGradient(
      begin: Alignment(alignStart, 0.0),
      end: Alignment(alignEnd, 0.0),
      colors: highlightSide
          ? const <Color>[Colors.white, Colors.transparent]
          : const <Color>[Colors.transparent, Colors.white],
    );
  }

  // 软边水平擦除绘制：
  // 优先用 Paint.shader 直接在主画布绘制渐变字形（无 ShaderMask 离屏 saveLayer、无白底伽马差异，
  // 字唱完切回纯 highlightLayer 时像素无缝衔接不闪烁）；含自定义 shadows 时回退双层遮罩
  Widget _buildWipedContent({
    required String text,
    required TextStyle effectiveStyle,
    required int styleLayoutHash,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required Locale? locale,
    required TextHeightBehavior? textHeightBehavior,
    required TextWidthBasis textWidthBasis,
    required double edgeX,
    required double fade,
    required Widget baseLayer,
    required Widget highlightLayer,
    required bool useDirectShader,
    required Color baseColor,
    required Color highlightColor,
  }) {
    if (useDirectShader) {
      return CustomPaint(
        painter: _WipedParagraphPainter(
          text: text,
          effectiveStyle: effectiveStyle,
          styleLayoutHash: styleLayoutHash,
          textAlign: widget.textAlign,
          textScaler: textScaler,
          textDirection: textDirection,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
          textWidthBasis: textWidthBasis,
          edgeX: edgeX,
          fade: fade,
          highlightColor: highlightColor,
          baseColor: baseColor,
        ),
        willChange: true,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (Rect bounds) => _edgeAlphaGradient(
            bounds: bounds,
            edgeX: edgeX,
            fade: fade,
            highlightSide: false,
          ).createShader(bounds),
          child: baseLayer,
        ),
        ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (Rect bounds) => _edgeAlphaGradient(
            bounds: bounds,
            edgeX: edgeX,
            fade: fade,
            highlightSide: true,
          ).createShader(bounds),
          child: highlightLayer,
        ),
      ],
    );
  }

  // 按空间重叠将切片渲染为纯底色 / 软边擦除 / 纯高亮（不依赖时间硬切）
  Widget _buildSlicesVisual({
    required String text,
    required TextStyle effectiveStyle,
    required int styleLayoutHash,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required Locale? locale,
    required TextHeightBehavior? textHeightBehavior,
    required TextWidthBasis textWidthBasis,
    required List<_InkSlice> slices,
    required List<Rect> fallbackRects,
    required List<double> phraseSweepUs,
    required double fade,
    required Widget baseLayer,
    required Widget highlightLayer,
    required bool useDirectShader,
    required Color baseColor,
    required Color highlightColor,
  }) {
    if (slices.isEmpty) {
      return ClipPath(
        clipper: _RectsClipper(fallbackRects),
        child: highlightLayer,
      );
    }

    // 绝大多数情况（单个词/字位于单行单乐句内）：直出最小树，无多余 Stack
    if (slices.length == 1) {
      final _InkSlice slice = slices.first;
      final double sweepU = phraseSweepUs[slice.phraseIndex];
      final Widget content;
      if (sweepU + fade <= slice.startU) {
        content = baseLayer;
      } else if (sweepU - fade >= slice.endU) {
        content = highlightLayer;
      } else {
        content = _buildWipedContent(
          text: text,
          effectiveStyle: effectiveStyle,
          styleLayoutHash: styleLayoutHash,
          textScaler: textScaler,
          textDirection: textDirection,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
          textWidthBasis: textWidthBasis,
          edgeX: slice.localEdgeX(sweepU),
          fade: fade,
          baseLayer: baseLayer,
          highlightLayer: highlightLayer,
          useDirectShader: useDirectShader,
          baseColor: baseColor,
          highlightColor: highlightColor,
        );
      }
      return ClipPath(
        clipper: _RectsClipper(<Rect>[slice.box]),
        child: content,
      );
    }

    // 跨行折行单词或极端长停顿分段单词：同词共享外层 Transform，内部按切片独立着色
    final List<Rect> unsungRects = <Rect>[];
    final List<Rect> sungRects = <Rect>[];
    final Map<int, ({double edgeX, List<Rect> rects})> wipingBuckets =
        <int, ({double edgeX, List<Rect> rects})>{};

    for (final _InkSlice slice in slices) {
      final double sweepU = phraseSweepUs[slice.phraseIndex];
      if (sweepU + fade <= slice.startU) {
        unsungRects.add(slice.box);
      } else if (sweepU - fade >= slice.endU) {
        sungRects.add(slice.box);
      } else {
        final double edgeX = slice.localEdgeX(sweepU);
        final int bucketKey = Object.hash(
          slice.rowIndex,
          (edgeX * 2.0).round(),
        );
        final ({double edgeX, List<Rect> rects})? bucket =
            wipingBuckets[bucketKey];
        if (bucket == null) {
          wipingBuckets[bucketKey] = (edgeX: edgeX, rects: <Rect>[slice.box]);
        } else {
          bucket.rects.add(slice.box);
        }
      }
    }

    if (wipingBuckets.isEmpty && unsungRects.isEmpty) {
      return ClipPath(
        clipper: _RectsClipper(_mergeRowRects(sungRects)),
        child: highlightLayer,
      );
    }
    if (wipingBuckets.isEmpty && sungRects.isEmpty) {
      return ClipPath(
        clipper: _RectsClipper(_mergeRowRects(unsungRects)),
        child: baseLayer,
      );
    }

    final List<Widget> children = <Widget>[];
    if (unsungRects.isNotEmpty) {
      children.add(
        ClipPath(
          clipper: _RectsClipper(_mergeRowRects(unsungRects)),
          child: baseLayer,
        ),
      );
    }
    if (sungRects.isNotEmpty) {
      children.add(
        ClipPath(
          clipper: _RectsClipper(_mergeRowRects(sungRects)),
          child: highlightLayer,
        ),
      );
    }
    for (final ({double edgeX, List<Rect> rects}) bucket
        in wipingBuckets.values) {
      children.add(
        ClipPath(
          clipper: _RectsClipper(_mergeRowRects(bucket.rects)),
          child: _buildWipedContent(
            text: text,
            effectiveStyle: effectiveStyle,
            styleLayoutHash: styleLayoutHash,
            textScaler: textScaler,
            textDirection: textDirection,
            locale: locale,
            textHeightBehavior: textHeightBehavior,
            textWidthBasis: textWidthBasis,
            edgeX: bucket.edgeX,
            fade: fade,
            baseLayer: baseLayer,
            highlightLayer: highlightLayer,
            useDirectShader: useDirectShader,
            baseColor: baseColor,
            highlightColor: highlightColor,
          ),
        ),
      );
    }
    return Stack(fit: StackFit.expand, children: children);
  }

  // 单个音节/单字的上浮层
  Widget _buildFloatingLayer({
    required String text,
    required TextStyle effectiveStyle,
    required int styleLayoutHash,
    required TextScaler textScaler,
    required TextDirection textDirection,
    required Locale? locale,
    required TextHeightBehavior? textHeightBehavior,
    required TextWidthBasis textWidthBasis,
    required List<_InkSlice> slices,
    required List<Rect> fallbackRects,
    required Offset offset,
    required double scale,
    required Offset scaleCenter,
    required List<double> phraseSweepUs,
    required double fade,
    required Widget baseLayer,
    required Widget highlightLayer,
    required bool useDirectShader,
    required Color baseColor,
    required Color highlightColor,
  }) {
    final Widget content = _buildSlicesVisual(
      text: text,
      effectiveStyle: effectiveStyle,
      styleLayoutHash: styleLayoutHash,
      textScaler: textScaler,
      textDirection: textDirection,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      textWidthBasis: textWidthBasis,
      slices: slices,
      fallbackRects: fallbackRects,
      phraseSweepUs: phraseSweepUs,
      fade: fade,
      baseLayer: baseLayer,
      highlightLayer: highlightLayer,
      useDirectShader: useDirectShader,
      baseColor: baseColor,
      highlightColor: highlightColor,
    );

    if (scale != 1.0) {
      // 围绕该字自身中心缩放，再整体平移：合成一次变换，避免叠加两层
      final Matrix4 matrix = Matrix4.identity()
        ..translateByDouble(scaleCenter.dx, scaleCenter.dy, 0.0, 1.0)
        ..scaleByDouble(scale, scale, 1.0, 1.0)
        ..translateByDouble(-scaleCenter.dx, -scaleCenter.dy, 0.0, 1.0)
        ..translateByDouble(offset.dx, offset.dy, 0.0, 1.0);
      return Transform(
        filterQuality: FilterQuality.low,
        transform: matrix,
        child: content,
      );
    }

    return Transform.translate(
      filterQuality: FilterQuality.low,
      offset: offset,
      child: content,
    );
  }

  // 光晕层：按所属局部推进边缘分别遮罩，避免跨行发光字被错误行的 edgeX 裁切
  Widget _buildGlowLayer({
    required List<_GlowFrame> unmaskedFrames,
    required List<({double edgeX, List<_GlowFrame> frames})> maskedBuckets,
    required double fade,
    required double width,
    required double height,
    required double bleed,
  }) {
    final bool canMask = width.isFinite && height.isFinite;
    final List<Widget> children = <Widget>[];

    if (unmaskedFrames.isNotEmpty) {
      children.add(
        CustomPaint(painter: _GlowPainter(unmaskedFrames), willChange: true),
      );
    }
    for (final ({double edgeX, List<_GlowFrame> frames}) bucket
        in maskedBuckets) {
      final Widget paint = CustomPaint(
        painter: _GlowPainter(bucket.frames),
        willChange: true,
      );
      if (!canMask) {
        children.add(paint);
        continue;
      }
      // 遮罩盒向上下各扩 bleed：光晕会溢出字形盒，超出遮罩范围的部分不会被裁
      children.add(
        Positioned(
          left: 0,
          top: -bleed,
          width: width,
          height: height + bleed * 2,
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (Rect bounds) => _edgeAlphaGradient(
              bounds: bounds,
              edgeX: bucket.edgeX,
              fade: fade * _kGlowFadeScale,
              highlightSide: true,
            ).createShader(bounds),
            child: Transform.translate(offset: Offset(0, bleed), child: paint),
          ),
        ),
      );
    }

    return Stack(
      key: const ValueKey<String>('karaoke-glow'),
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: children,
    );
  }

  @override
  Widget build(BuildContext context) {
    final String text = _fullText;
    if (text.isEmpty) {
      return const SizedBox.shrink();
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : double.infinity;

        // 主行逐字上浮幅度：约 0.095em
        final double fontSize = _emphasisFontSize;

        final DefaultTextStyle defaultTextStyle = DefaultTextStyle.of(context);
        TextStyle effectiveStyle = widget.baseStyle.inherit
            ? defaultTextStyle.style.merge(widget.baseStyle)
            : widget.baseStyle;
        TextStyle effectiveHighlightStyle = widget.highlightStyle.inherit
            ? defaultTextStyle.style.merge(widget.highlightStyle)
            : widget.highlightStyle;
        if (MediaQuery.boldTextOf(context)) {
          effectiveStyle = effectiveStyle.merge(
            const TextStyle(fontWeight: FontWeight.bold),
          );
          effectiveHighlightStyle = effectiveHighlightStyle.merge(
            const TextStyle(fontWeight: FontWeight.bold),
          );
        }
        final TextScaler textScaler = MediaQuery.textScalerOf(context);
        final TextDirection textDirection = Directionality.of(context);
        final Locale? locale = Localizations.maybeLocaleOf(context);
        final TextHeightBehavior? textHeightBehavior =
            defaultTextStyle.textHeightBehavior ??
            DefaultTextHeightBehavior.maybeOf(context);
        final TextWidthBasis textWidthBasis = defaultTextStyle.textWidthBasis;
        final int styleLayoutHash = _styleLayoutHash(effectiveStyle);

        _ensureGeometry(
          maxWidth: maxWidth,
          style: effectiveStyle,
          textScaler: textScaler,
          textDirection: textDirection,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
          textWidthBasis: textWidthBasis,
          fontSize: fontSize,
        );

        final Color baseColor =
            effectiveStyle.foreground?.color ??
            effectiveStyle.color ??
            Colors.white;
        final Color highlightColor =
            effectiveHighlightStyle.foreground?.color ??
            effectiveHighlightStyle.color ??
            baseColor;
        final bool useDirectShader =
            effectiveStyle.shadows == null &&
            effectiveHighlightStyle.shadows == null;

        // 两层 Text：排版信息完全相同，只有颜色不同
        final Widget baseLayer = Text(
          text,
          style: widget.baseStyle,
          textAlign: widget.textAlign,
        );
        final Widget highlightLayer = Text(
          text,
          style: widget.highlightStyle,
          textAlign: widget.textAlign,
        );
        final double width = maxWidth.isFinite
            ? maxWidth
            : _paragraphSize.width;
        final double fade = _fadeWidth;

        final double maxFloatDistance = widget.enableFloating
            ? (fontSize * _kFloatDistanceRatio).clamp(
                _kFloatDistanceMin,
                _kFloatDistanceMax,
              )
            : 0.0;

        return SizedBox(
          width: width,
          height: _paragraphSize.height,
          child: ValueListenableBuilder<double>(
            valueListenable: _timeMs,
            builder: (BuildContext context, double timeMs, Widget? child) {
              final List<double> phraseSweepUs = <double>[
                for (final _SweepPhrase phrase in _phrases)
                  phrase.sweepUAt(timeMs),
              ];
              // 高亮因子同时缩放颜色与上浮位移：交接后从 1 平滑回到 0
              final double highlightFactor = widget.highlightFactor.clamp(
                0.0,
                1.0,
              );
              final double settledFloatY = -maxFloatDistance * highlightFactor;
              final List<Widget> layers = <Widget>[];

              if (_allSegments.isEmpty) {
                // 全行为不可见空白时的兜底绘制
                layers.add(baseLayer);
              } else if (!widget.enableFloating || _geometries.isEmpty) {
                // 非上浮模式：复用同一套乐句虚拟墨迹推进引擎，按空间渐变合并相邻矩形绘制
                final List<Rect> unsungBoxes = <Rect>[];
                final List<Rect> sungBoxes = <Rect>[];
                final Map<int, ({double edgeX, List<Rect> rects})>
                wipingBuckets = <int, ({double edgeX, List<Rect> rects})>{};

                for (final ({int phraseIndex, _SweepSegment segment}) entry
                    in _allSegments) {
                  final _SweepSegment seg = entry.segment;
                  final double sweepU = phraseSweepUs[entry.phraseIndex];
                  if (sweepU + fade <= seg.startU) {
                    unsungBoxes.add(seg.clipBox);
                  } else if (sweepU - fade >= seg.endU) {
                    sungBoxes.add(seg.clipBox);
                  } else {
                    final double edgeX = seg.localEdgeX(sweepU);
                    final int bucketKey = Object.hash(
                      seg.rowIndex,
                      (edgeX * 2.0).round(),
                    );
                    final ({double edgeX, List<Rect> rects})? bucket =
                        wipingBuckets[bucketKey];
                    if (bucket == null) {
                      wipingBuckets[bucketKey] = (
                        edgeX: edgeX,
                        rects: <Rect>[seg.clipBox],
                      );
                    } else {
                      bucket.rects.add(seg.clipBox);
                    }
                  }
                }

                if (sungBoxes.isNotEmpty) {
                  layers.add(
                    ClipPath(
                      clipper: _RectsClipper(_mergeRowRects(sungBoxes)),
                      child: highlightLayer,
                    ),
                  );
                }
                if (unsungBoxes.isNotEmpty) {
                  layers.add(
                    ClipPath(
                      clipper: _RectsClipper(_mergeRowRects(unsungBoxes)),
                      child: baseLayer,
                    ),
                  );
                }
                for (final ({double edgeX, List<Rect> rects}) bucket
                    in wipingBuckets.values) {
                  layers.add(
                    ClipPath(
                      clipper: _RectsClipper(_mergeRowRects(bucket.rects)),
                      child: _buildWipedContent(
                        text: text,
                        effectiveStyle: effectiveStyle,
                        styleLayoutHash: styleLayoutHash,
                        textScaler: textScaler,
                        textDirection: textDirection,
                        locale: locale,
                        textHeightBehavior: textHeightBehavior,
                        textWidthBasis: textWidthBasis,
                        edgeX: bucket.edgeX,
                        fade: fade,
                        baseLayer: baseLayer,
                        highlightLayer: highlightLayer,
                        useDirectShader: useDirectShader,
                        baseColor: baseColor,
                        highlightColor: highlightColor,
                      ),
                    ),
                  );
                }
              } else {
                // 上浮动效路径：颜色完全由空间渐变驱动，未开始上浮的字进入羽化区即提前平滑染色
                final List<Rect> unsungBoxes = <Rect>[];
                final List<Rect> stationarySungBoxes = <Rect>[];
                final Map<int, ({double edgeX, List<Rect> rects})>
                wipingUnsungBuckets =
                    <int, ({double edgeX, List<Rect> rects})>{};
                final List<Rect> settledBoxes = <Rect>[];
                final List<Widget> floatingWidgets = <Widget>[];
                final List<_GlowFrame> unmaskedGlowFrames = <_GlowFrame>[];
                final Map<int, ({double edgeX, List<_GlowFrame> frames})>
                maskedGlowBuckets =
                    <int, ({double edgeX, List<_GlowFrame> frames})>{};
                final LyricGlowStyle? glow = _glow;
                final double glowFade = fade * _kGlowFadeScale;

                for (final _WordGeometry geom in _geometries) {
                  if (geom.boxes.isEmpty) continue;

                  final double startMs = geom.startMs;
                  final double endMs = geom.endMs;
                  final double durationMs = geom.durationMs;
                  final double riseDuration = math.max(
                    _kFloatRiseMinMs,
                    durationMs,
                  );
                  final double riseEndMs = startMs + riseDuration;

                  // 强调参数：只影响单字变换，与逐字擦除 / 上浮互不干扰
                  final int charCount = geom.charBoxes.length;
                  final double emphasisDuMs = math.max(
                    KaraokeLineText._kEmphasisMinTokenMs,
                    durationMs,
                  );
                  double emphasisAmount = emphasisDuMs / 2000.0;
                  emphasisAmount = emphasisAmount > 1.0
                      ? math.sqrt(emphasisAmount)
                      : emphasisAmount * emphasisAmount * emphasisAmount;
                  emphasisAmount = (emphasisAmount * 0.6).clamp(0.0, 1.2);
                  final double staggerMs = charCount > 0
                      ? emphasisDuMs / _kEmphasisStaggerSpan / charCount
                      : 0.0;
                  final double emphasisEndMs = charCount > 0
                      ? startMs +
                            emphasisDuMs +
                            staggerMs * (charCount - 1).toDouble()
                      : 0.0;
                  final double emphasisStartMs = startMs;

                  if (timeMs < startMs) {
                    // 尚未开始上浮：保持原位（y=0，不额外包 Transform），
                    // 但若前字羽化波已触达本字，则平滑提前染色
                    if (geom.slices.isEmpty) {
                      unsungBoxes.addAll(geom.boxes);
                    } else {
                      for (final _InkSlice slice in geom.slices) {
                        final double sweepU = phraseSweepUs[slice.phraseIndex];
                        if (sweepU + fade <= slice.startU) {
                          unsungBoxes.add(slice.box);
                        } else if (sweepU - fade >= slice.endU) {
                          stationarySungBoxes.add(slice.box);
                        } else {
                          final double edgeX = slice.localEdgeX(sweepU);
                          final int bucketKey = Object.hash(
                            slice.rowIndex,
                            (edgeX * 2.0).round(),
                          );
                          final ({double edgeX, List<Rect> rects})? bucket =
                              wipingUnsungBuckets[bucketKey];
                          if (bucket == null) {
                            wipingUnsungBuckets[bucketKey] = (
                              edgeX: edgeX,
                              rects: <Rect>[slice.box],
                            );
                          } else {
                            bucket.rects.add(slice.box);
                          }
                        }
                      }
                    }
                  } else {
                    bool allSlicesFullySung = true;
                    for (final _InkSlice slice in geom.slices) {
                      if (phraseSweepUs[slice.phraseIndex] - fade <
                          slice.endU) {
                        allSlicesFullySung = false;
                        break;
                      }
                    }

                    if (allSlicesFullySung &&
                        timeMs >= riseEndMs &&
                        timeMs >= endMs &&
                        timeMs >= emphasisEndMs) {
                      // 唱完、渐变尾端已完全离开、浮动到位且强调归零：沉淀到高亮层
                      settledBoxes.addAll(geom.boxes);
                    } else if (charCount > 0) {
                      // 长音节：逐字缩放 + 推挤 + 错峰以及原有的上浮
                      final double tokenFloatY = _calculateTokenFloatY(
                        geometry: geom,
                        timeMs: timeMs,
                        maxFloatDistance: maxFloatDistance,
                        highlightFactor: highlightFactor,
                      );

                      for (final _CharGeometry char in geom.charBoxes) {
                        final double charStartMs =
                            emphasisStartMs + staggerMs * char.charIndex;
                        final double wave = _emphasisWave(
                          (timeMs - charStartMs) / emphasisDuMs,
                        );
                        final double charScale =
                            1.0 + wave * _kEmphasisScaleAmount * emphasisAmount;
                        final double dxEm =
                            -wave *
                            _kEmphasisPushEm *
                            emphasisAmount *
                            ((charCount - 1) / 2.0 - char.charIndex);
                        final double dyEm =
                            -wave * _kEmphasisLiftEm * emphasisAmount;
                        final Offset charOffset = Offset(
                          dxEm * fontSize,
                          tokenFloatY + dyEm * fontSize,
                        );
                        final Offset scaleCenter = char.boxes.first.center;

                        floatingWidgets.add(
                          _buildFloatingLayer(
                            text: text,
                            effectiveStyle: effectiveStyle,
                            styleLayoutHash: styleLayoutHash,
                            textScaler: textScaler,
                            textDirection: textDirection,
                            locale: locale,
                            textHeightBehavior: textHeightBehavior,
                            textWidthBasis: textWidthBasis,
                            slices: char.slices,
                            fallbackRects: char.boxes,
                            offset: charOffset,
                            scale: charScale,
                            scaleCenter: scaleCenter,
                            phraseSweepUs: phraseSweepUs,
                            fade: fade,
                            baseLayer: baseLayer,
                            highlightLayer: highlightLayer,
                            useDirectShader: useDirectShader,
                            baseColor: baseColor,
                            highlightColor: highlightColor,
                          ),
                        );

                        final TextPainter? glowPainter = char.glowPainter;
                        if (glow != null && glowPainter != null) {
                          final double glowAlpha = wave * highlightFactor;
                          if (glowAlpha > _kGlowMinAlpha) {
                            final _GlowFrame frame = _GlowFrame(
                              painter: glowPainter,
                              origin: char.glowOrigin,
                              box: char.boxes.first,
                              offset: charOffset,
                              scale: charScale,
                              alpha: glowAlpha.clamp(0.0, 1.0),
                              spread:
                                  (glow.radiusEm + glow.haloEm) * fontSize +
                                  4.0,
                            );
                            if (char.slices.isEmpty) {
                              unmaskedGlowFrames.add(frame);
                            } else {
                              final _InkSlice glowSlice = char.slices.first;
                              final double sweepU =
                                  phraseSweepUs[glowSlice.phraseIndex];
                              if (sweepU + glowFade > glowSlice.startU) {
                                if (sweepU - glowFade >= glowSlice.endU) {
                                  unmaskedGlowFrames.add(frame);
                                } else {
                                  final double edgeX = glowSlice.localEdgeX(
                                    sweepU,
                                  );
                                  final int bucketKey = Object.hash(
                                    glowSlice.rowIndex,
                                    (edgeX * 2.0).round(),
                                  );
                                  final ({
                                    double edgeX,
                                    List<_GlowFrame> frames,
                                  })?
                                  bucket = maskedGlowBuckets[bucketKey];
                                  if (bucket == null) {
                                    maskedGlowBuckets[bucketKey] = (
                                      edgeX: edgeX,
                                      frames: <_GlowFrame>[frame],
                                    );
                                  } else {
                                    bucket.frames.add(frame);
                                  }
                                }
                              }
                            }
                          }
                        }
                      }
                    } else {
                      // 普通音节：整词一起浮动，颜色沿空间羽化平滑收尾不瞬闪
                      final double tokenFloatY = _calculateTokenFloatY(
                        geometry: geom,
                        timeMs: timeMs,
                        maxFloatDistance: maxFloatDistance,
                        highlightFactor: highlightFactor,
                      );

                      floatingWidgets.add(
                        _buildFloatingLayer(
                          text: text,
                          effectiveStyle: effectiveStyle,
                          styleLayoutHash: styleLayoutHash,
                          textScaler: textScaler,
                          textDirection: textDirection,
                          locale: locale,
                          textHeightBehavior: textHeightBehavior,
                          textWidthBasis: textWidthBasis,
                          slices: geom.slices,
                          fallbackRects: geom.boxes,
                          offset: Offset(0, tokenFloatY),
                          scale: 1.0,
                          scaleCenter: geom.boxes.first.center,
                          phraseSweepUs: phraseSweepUs,
                          fade: fade,
                          baseLayer: baseLayer,
                          highlightLayer: highlightLayer,
                          useDirectShader: useDirectShader,
                          baseColor: baseColor,
                          highlightColor: highlightColor,
                        ),
                      );
                    }
                  }
                }

                // 长音节辉光：单独一层，位于所有文字之下，不受逐字裁剪影响
                if (unmaskedGlowFrames.isNotEmpty ||
                    maskedGlowBuckets.isNotEmpty) {
                  layers.add(
                    _buildGlowLayer(
                      unmaskedFrames: unmaskedGlowFrames,
                      maskedBuckets: maskedGlowBuckets.values.toList(),
                      fade: fade,
                      width: width,
                      height: _paragraphSize.height,
                      bleed: glow == null
                          ? 0.0
                          : (glow.radiusEm + glow.haloEm) * fontSize + 8.0,
                    ),
                  );
                }

                // 未唱到的音节层
                if (unsungBoxes.isNotEmpty) {
                  layers.add(
                    ClipPath(
                      clipper: _RectsClipper(_mergeRowRects(unsungBoxes)),
                      child: baseLayer,
                    ),
                  );
                }

                // 尚未上浮但已进入羽化渐变区的提前染色音节层
                for (final ({double edgeX, List<Rect> rects}) bucket
                    in wipingUnsungBuckets.values) {
                  layers.add(
                    ClipPath(
                      clipper: _RectsClipper(_mergeRowRects(bucket.rects)),
                      child: _buildWipedContent(
                        text: text,
                        effectiveStyle: effectiveStyle,
                        styleLayoutHash: styleLayoutHash,
                        textScaler: textScaler,
                        textDirection: textDirection,
                        locale: locale,
                        textHeightBehavior: textHeightBehavior,
                        textWidthBasis: textWidthBasis,
                        edgeX: bucket.edgeX,
                        fade: fade,
                        baseLayer: baseLayer,
                        highlightLayer: highlightLayer,
                        useDirectShader: useDirectShader,
                        baseColor: baseColor,
                        highlightColor: highlightColor,
                      ),
                    ),
                  );
                }

                // 异常重叠时间戳下尚未到 startMs 但已被扫过的静止高亮兜底层
                if (stationarySungBoxes.isNotEmpty) {
                  layers.add(
                    ClipPath(
                      clipper: _RectsClipper(
                        _mergeRowRects(stationarySungBoxes),
                      ),
                      child: highlightLayer,
                    ),
                  );
                }

                // 已唱完并沉淀的音节层
                if (settledBoxes.isNotEmpty) {
                  layers.add(
                    Transform.translate(
                      filterQuality: FilterQuality.low,
                      offset: Offset(0, settledFloatY),
                      child: ClipPath(
                        clipper: _RectsClipper(_mergeRowRects(settledBoxes)),
                        child: highlightLayer,
                      ),
                    ),
                  );
                }

                // 正在上浮及当前演唱的音节
                layers.addAll(floatingWidgets);
              }

              final double layerHeight = math.max(
                _clipBounds.bottom,
                _paragraphSize.height,
              );
              return OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: layerHeight,
                maxHeight: layerHeight,
                child: Stack(
                  fit: StackFit.expand,
                  clipBehavior: Clip.none,
                  children: layers,
                ),
              );
            },
          ),
        );
      },
    );
  }
}

// 直接在主画布用 Paint.shader 绘制水平软边渐变文字（不经过 ShaderMask 离屏 saveLayer），
// 消除离屏层切换与纯白遮罩造成的字重/亮度微闪，同时原生兼容 MaskFilter.blur
class _WipedParagraphPainter extends CustomPainter {
  const _WipedParagraphPainter({
    required this.text,
    required this.effectiveStyle,
    required this.styleLayoutHash,
    required this.textAlign,
    required this.textScaler,
    required this.textDirection,
    required this.locale,
    required this.textHeightBehavior,
    required this.textWidthBasis,
    required this.edgeX,
    required this.fade,
    required this.highlightColor,
    required this.baseColor,
  });

  final String text;
  final TextStyle effectiveStyle;
  final int styleLayoutHash;
  final TextAlign textAlign;
  final TextScaler textScaler;
  final TextDirection textDirection;
  final Locale? locale;
  final TextHeightBehavior? textHeightBehavior;
  final TextWidthBasis textWidthBasis;
  final double edgeX;
  final double fade;
  final Color highlightColor;
  final Color baseColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double safeFade = math.max(fade, 0.5);
    final Paint? originalFg = effectiveStyle.foreground;
    final Paint paint = Paint()
      // 保持与 highlightLayer 相同的 RGB 亮度用于字体对比度伽马，同时 alpha=1 不衰减 shader
      ..color = highlightColor.withValues(alpha: 1.0)
      ..shader = ui.Gradient.linear(
        Offset(edgeX - safeFade, 0.0),
        Offset(edgeX + safeFade, 0.0),
        <Color>[highlightColor, baseColor],
      );
    if (originalFg != null) {
      paint
        ..maskFilter = originalFg.maskFilter
        ..style = originalFg.style
        ..strokeWidth = originalFg.strokeWidth
        ..isAntiAlias = originalFg.isAntiAlias;
    }

    final TextStyle shaderStyle = TextStyle(
      inherit: false,
      foreground: paint,
      fontSize: effectiveStyle.fontSize,
      fontWeight: effectiveStyle.fontWeight,
      fontStyle: effectiveStyle.fontStyle,
      letterSpacing: effectiveStyle.letterSpacing,
      wordSpacing: effectiveStyle.wordSpacing,
      textBaseline: effectiveStyle.textBaseline,
      height: effectiveStyle.height,
      leadingDistribution: effectiveStyle.leadingDistribution,
      locale: effectiveStyle.locale,
      fontFeatures: effectiveStyle.fontFeatures,
      fontVariations: effectiveStyle.fontVariations,
      fontFamily: effectiveStyle.fontFamily,
      fontFamilyFallback: effectiveStyle.fontFamilyFallback,
      overflow: effectiveStyle.overflow,
    );

    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: shaderStyle),
      textDirection: textDirection,
      textAlign: textAlign,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      textWidthBasis: textWidthBasis,
    )..layout(minWidth: size.width, maxWidth: size.width);
    painter.paint(canvas, Offset.zero);
    painter.dispose();
  }

  @override
  bool shouldRepaint(_WipedParagraphPainter oldDelegate) =>
      oldDelegate.edgeX != edgeX ||
      oldDelegate.fade != fade ||
      oldDelegate.highlightColor != highlightColor ||
      oldDelegate.baseColor != baseColor ||
      oldDelegate.text != text ||
      oldDelegate.styleLayoutHash != styleLayoutHash ||
      oldDelegate.textAlign != textAlign ||
      oldDelegate.textScaler != textScaler ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.locale != locale ||
      oldDelegate.textHeightBehavior != textHeightBehavior ||
      oldDelegate.textWidthBasis != textWidthBasis ||
      oldDelegate.effectiveStyle.foreground?.maskFilter !=
          effectiveStyle.foreground?.maskFilter;
}

// 一个正在发光的字：段落只构建一次，每帧只改图层 alpha
class _GlowFrame {
  const _GlowFrame({
    required this.painter,
    required this.origin,
    required this.box,
    required this.offset,
    required this.scale,
    required this.alpha,
    required this.spread,
  });

  final TextPainter painter;
  final Offset origin;
  final Rect box;
  final Offset offset;
  final double scale;
  final double alpha;
  final double spread;
}

class _GlowPainter extends CustomPainter {
  _GlowPainter(this.frames);

  final List<_GlowFrame> frames;

  @override
  void paint(Canvas canvas, Size size) {
    for (final _GlowFrame frame in frames) {
      final Offset center = frame.box.center;
      canvas.save();
      canvas.translate(frame.offset.dx, frame.offset.dy);
      canvas.translate(center.dx, center.dy);
      canvas.scale(frame.scale);
      canvas.translate(-center.dx, -center.dy);

      // 阴影颜色与 alpha 已烘焙进段落，这里整体调制以实现脉冲
      canvas.saveLayer(
        frame.box.inflate(frame.spread),
        Paint()..color = Color.fromRGBO(0, 0, 0, frame.alpha),
      );
      frame.painter.paint(canvas, frame.origin);
      canvas.restore();

      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_GlowPainter oldDelegate) => true;
}

// 把一组矩形并成一条裁剪路径
class _RectsClipper extends CustomClipper<Path> {
  _RectsClipper(this.rects);

  final List<Rect> rects;

  @override
  Path getClip(Size size) {
    final Path path = Path();
    for (final Rect rect in rects) {
      path.addRect(rect);
    }
    return path;
  }

  @override
  bool shouldReclip(_RectsClipper oldClipper) =>
      !listEquals(oldClipper.rects, rects);
}

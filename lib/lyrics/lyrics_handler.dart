import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../page/playlist/playlist_models.dart';
import '../page/setting/settings_provider.dart';
import '../src/rust/api/audio_info.dart';
import '../services/notification_service.dart';

import 'decryptor/krc_decryptor.dart';
import 'decryptor/lyric_encryption_detector.dart';
import 'decryptor/qrc_decryptor.dart';
import 'fetcher/netease_fetcher.dart';
import 'fetcher/kugou_fetcher.dart';
import 'fetcher/qqmusic_fetcher.dart';
// import 'fetcher/amll_fetcher.dart';
import 'lyric_info_filter.dart';
import 'lyric_source.dart';
import 'parser/krc_parser.dart';
import 'parser/lyric_converter.dart';
import 'parser/parsed_models.dart';
import 'parser/qrc_parser.dart';
import 'parser/ttml_parser.dart';
import 'parser/yrc_parser.dart';

class LyricsHandler {
  final SettingsProvider _settingsProvider;
  final NotificationService _notificationService;
  final VoidCallback _notifyListeners;
  final Song? Function() _getCurrentSong;

  final NeteaseFetcher _neteaseFetcher = NeteaseFetcher();
  final KugouFetcher _kugouFetcher = KugouFetcher();
  final QQMusicFetcher _qqmusicFetcher = QQMusicFetcher();
  // final AmllFetcher _amllFetcher = AmllFetcher();

  final KrcParser _krcParser = KrcParser();
  final QrcParser _qrcParser = QrcParser();
  final YrcParser _yrcParser = YrcParser();
  final TtmlParser _ttmlParser = TtmlParser();

  List<LyricLine> _rawLyrics = [];
  List<LyricLine> _currentLyrics = [];
  LyricCredits _rawLyricsCredits = const LyricCredits();
  LyricCredits _currentLyricsCredits = const LyricCredits();
  int _currentLyricLineIndex = -1;
  Set<int> _playingLyricLineIndices = const <int>{};
  Set<int> _activeLyricLineIndices = const <int>{};
  final StreamController<int> _lyricLineIndexController =
      StreamController<int>.broadcast();
  final StreamController<Set<int>> _activeLyricIndicesController =
      StreamController<Set<int>>.broadcast();

  int? _lockedLyricIndex;
  Timer? _lockedLyricTimer;
  Duration _lastKnownPosition = Duration.zero;
  late bool _lastHideLyricInfoLines;
  late List<String> _lastArtistSeparators;

  LyricsHandler({
    required SettingsProvider settingsProvider,
    required NotificationService notificationService,
    required VoidCallback notifyListeners,
    required Song? Function() getCurrentSong,
  }) : _settingsProvider = settingsProvider,
       _notificationService = notificationService,
       _notifyListeners = notifyListeners,
       _getCurrentSong = getCurrentSong {
    _lastHideLyricInfoLines = _settingsProvider.hideLyricInfoLines;
    _lastArtistSeparators = List<String>.from(
      _settingsProvider.artistSeparators,
    );
    _settingsProvider.addListener(_onSettingsChanged);
  }

  List<LyricLine> get currentLyrics => _currentLyrics;
  LyricCredits get currentLyricsCredits => _currentLyricsCredits;
  int get currentLyricLineIndex => _currentLyricLineIndex;
  Set<int> get activeLyricLineIndices => _activeLyricLineIndices;
  Stream<int> get lyricLineIndexStream => _lyricLineIndexController.stream;
  Stream<Set<int>> get activeLyricIndicesStream =>
      _activeLyricIndicesController.stream;

  void _onSettingsChanged() {
    final hideInfo = _settingsProvider.hideLyricInfoLines;
    final separators = _settingsProvider.artistSeparators;
    final hideChanged = hideInfo != _lastHideLyricInfoLines;
    final sepChanged = !listEquals(separators, _lastArtistSeparators);
    if (!hideChanged && !sepChanged) return;

    _lastHideLyricInfoLines = hideInfo;
    _lastArtistSeparators = List<String>.from(separators);

    if (_rawLyrics.isEmpty) return;
    if (!hideChanged && !hideInfo) return;

    _releaseLockedLyricLine();
    _currentLyrics = _processRawLyrics(_rawLyrics);
    _currentLyricsCredits = _resolveVisibleCredits();
    _currentLyricLineIndex = -1;
    _playingLyricLineIndices = const <int>{};
    _activeLyricLineIndices = const <int>{};
    _notifyListeners();
    updateLyricLine(_lastKnownPosition);
  }

  LyricCredits _resolveVisibleCredits() {
    if (_currentLyrics.isEmpty || _settingsProvider.hideLyricInfoLines) {
      return const LyricCredits();
    }
    return _rawLyricsCredits;
  }

  List<LyricLine> _processRawLyrics(List<LyricLine> rawLines) {
    if (rawLines.isEmpty) return <LyricLine>[];
    var lines = rawLines;
    if (_settingsProvider.hideLyricInfoLines) {
      final song = _getCurrentSong();
      final trackInfo = song != null
          ? LyricTrackMetadata.fromSong(
              song,
              artistSeparators: _settingsProvider.artistSeparators,
            )
          : null;
      lines = LyricInfoFilter.filter(lines, trackInfo: trackInfo);
    }
    return _processInterludes(lines);
  }

  void _applyLoadedRawLyrics(
    List<LyricLine> rawLines, {
    LyricCredits credits = const LyricCredits(),
  }) {
    if (rawLines.isEmpty) return;
    _rawLyrics = rawLines;
    _rawLyricsCredits = credits;
    _currentLyrics = _processRawLyrics(rawLines);
    _currentLyricsCredits = _resolveVisibleCredits();
    if (_currentLyrics.isNotEmpty) {
      _notifyListeners();
    }
  }

  void clearLyrics() {
    _releaseLockedLyricLine();
    _rawLyrics = [];
    _currentLyrics = [];
    _rawLyricsCredits = const LyricCredits();
    _currentLyricsCredits = const LyricCredits();
    _currentLyricLineIndex = -1;
    _playingLyricLineIndices = const <int>{};
    _activeLyricLineIndices = const <int>{};
    _lyricLineIndexController.add(-1);
    _activeLyricIndicesController.add(const <int>{});
    _notifyListeners();
  }

  void dispose() {
    _settingsProvider.removeListener(_onSettingsChanged);
    _releaseLockedLyricLine();
    _lyricLineIndexController.close();
    _activeLyricIndicesController.close();
  }

  // 点击歌词跳转立刻把当前行切到目标行并短暂锁定
  void lockCurrentLyricLine(int index) {
    if (index < 0 || index >= _currentLyrics.length) return;

    _lockedLyricIndex = index;
    _lockedLyricTimer?.cancel();
    _lockedLyricTimer = Timer(const Duration(milliseconds: 500), () {
      _lockedLyricTimer = null;
      if (_lockedLyricIndex != index) return;
      _lockedLyricIndex = null;
      // seek 没有生效用最后一次已知位置重新定位
      updateLyricLine(_lastKnownPosition);
    });

    final lockedSet = Set<int>.unmodifiable(<int>{index});
    _playingLyricLineIndices = lockedSet;
    if (_currentLyricLineIndex != index) {
      _currentLyricLineIndex = index;
      _lyricLineIndexController.add(index);
    }
    if (!setEquals(_activeLyricLineIndices, lockedSet)) {
      _activeLyricLineIndices = lockedSet;
      _activeLyricIndicesController.add(lockedSet);
    }
  }

  void _releaseLockedLyricLine() {
    _lockedLyricTimer?.cancel();
    _lockedLyricTimer = null;
    _lockedLyricIndex = null;
  }

  // 加载指定歌曲的歌词
  Future<void> loadLyricsForSong(String songFilePath) async {
    _releaseLockedLyricLine();
    _rawLyrics = [];
    _currentLyrics = []; // 清空之前的歌词
    _rawLyricsCredits = const LyricCredits();
    _currentLyricsCredits = const LyricCredits();
    _currentLyricLineIndex = -1; // 重置歌词行索引
    _playingLyricLineIndices = const <int>{};
    _activeLyricLineIndices = const <int>{};
    _lyricLineIndexController.add(-1);
    _activeLyricIndicesController.add(const <int>{});
    _notifyListeners();

    final order = _settingsProvider.lyricSourceOrder;
    final song = _getCurrentSong();

    // 按用户设置的优先级依次尝试各个歌词来源
    for (var i = 0; i < order.length; i++) {
      // 加载过程中切歌则放弃，避免把上一首的歌词贴到新歌上
      if (song != null && _getCurrentSong()?.filePath != song.filePath) return;

      final source = LyricSource.fromId(order[i]);
      if (source == null) continue;

      switch (source) {
        case LyricSource.embedded:
          await _loadEmbeddedLyrics(songFilePath);
          break;
        case LyricSource.externalLrc:
        case LyricSource.externalKrc:
        case LyricSource.externalQrc:
        case LyricSource.externalYrc:
        case LyricSource.externalTtml:
          await _loadExternalLyrics(songFilePath, source);
          break;
        case LyricSource.online:
          if (!_settingsProvider.enableOnlineLyrics || song == null) break;

          // 网络歌词排在最后时仍然后台加载，不阻塞本地歌词的展示
          if (i == order.length - 1) {
            unawaited(
              _loadOnlineLyricsPipeline(
                song,
                preferredSource: _preferredOnlineSource(),
              ),
            );
            return;
          }

          // 排在中间时必须等出结果，否则无法判断是否继续尝试后面的来源
          await _loadOnlineLyricsPipeline(
            song,
            preferredSource: _preferredOnlineSource(),
          );
          break;
      }

      if (_currentLyrics.isNotEmpty) return;
    }

    // 所有来源都没有歌词
    _currentLyrics = [];
    _rawLyricsCredits = const LyricCredits();
    _currentLyricsCredits = const LyricCredits();
    _notifyListeners();
  }

  // 当前选中的网络歌词主源
  String _preferredOnlineSource() {
    switch (_settingsProvider.primaryLyricSource) {
      case 'qq':
        return 'qq'; // QQ音乐
      case 'netease':
        return 'netease'; // 网易云音乐
      default:
        return 'kugou'; // 酷狗音乐
    }
  }

  // 加载外置歌词文件（.lrc / .krc / .qrc / .yrc）
  Future<void> _loadExternalLyrics(
    String songFilePath,
    LyricSource source,
  ) async {
    final extension = source.fileExtension;
    if (extension == null) return;

    final lyricFilePath = p.join(
      p.dirname(songFilePath),
      '${p.basenameWithoutExtension(songFilePath)}.$extension',
    );

    final lyricFile = File(lyricFilePath);
    if (!await lyricFile.exists()) return;

    try {
      final bytes = await lyricFile.readAsBytes();
      final parsed = _parseExternalLyric(bytes, source);
      if (parsed != null && parsed.lines.isNotEmpty) {
        _applyLoadedRawLyrics(parsed.lines, credits: parsed.credits);
      }
    } catch (e) {
      // 读取或解析失败时静默跳过，交给下一个来源
    }
  }

  // 解析外置歌词文件内容
  // 加密形态先做常数级的特征检测，命中才调用解密器，避免明文文件白跑一次解密
  ({List<LyricLine> lines, LyricCredits credits})? _parseExternalLyric(
    Uint8List bytes,
    LyricSource source,
  ) {
    final text = _decodeUtf8(bytes);

    switch (source) {
      case LyricSource.externalLrc:
        if (text == null) return null;
        return (
          lines: _parseLrcContent(text.split(RegExp(r'\r?\n'))),
          credits: const LyricCredits(),
        );

      case LyricSource.externalKrc:
        // 明文 KRC 直接解析；加密 KRC（Base64 文本或带 krc1 魔数的二进制）才解密
        if (text != null && !LyricEncryptionDetector.isEncryptedKrc(text)) {
          return _toLyricResult(_krcParser.parse(text));
        }
        final decryptedKrc = KrcDecryptor.decryptBytes(bytes);
        if (decryptedKrc == null) return null;
        return _toLyricResult(_krcParser.parse(decryptedKrc));

      case LyricSource.externalQrc:
        // 明文直接解析；加密 QRC 可能是十六进制文本，也可能是二进制密文
        final String? qrcContent;
        if (text == null) {
          qrcContent = QrcDecryptor.decryptBytes(bytes);
        } else {
          qrcContent = LyricEncryptionDetector.isEncryptedQrc(text)
              ? QrcDecryptor.decryptBytes(bytes)
              : text;
        }
        if (qrcContent == null) return null;
        return _toLyricResult(_qrcParser.parse(qrcContent));

      case LyricSource.externalYrc:
        if (text == null) return null;
        // 网易云 YRC 官方就是明文，这里只排除疑似加密/二进制的内容
        if (LyricEncryptionDetector.isEncryptedYrc(text)) return null;
        return _toLyricResult(_yrcParser.parse(text));

      case LyricSource.externalTtml:
        if (text == null) return null;
        return _toLyricResult(_ttmlParser.parse(text));

      default:
        return null;
    }
  }

  // 解析结果转成界面使用的原始歌词行与创作者信息（尚未过滤元信息与插入间奏）
  ({List<LyricLine> lines, LyricCredits credits}) _toLyricResult(
    ParsedLyrics parsed,
  ) {
    if (parsed.lines.isEmpty) {
      return (lines: <LyricLine>[], credits: const LyricCredits());
    }
    return (
      lines: LyricConverter.convert(parsed),
      credits: LyricConverter.extractCredits(parsed),
    );
  }

  // 严格 UTF-8 解码，失败返回 null（调用方据此判断是否为二进制文件）
  String? _decodeUtf8(Uint8List bytes) {
    try {
      var text = utf8.decode(bytes);
      if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) {
        text = text.substring(1); // 去掉 UTF-8 BOM
      }
      return text;
    } catch (e) {
      return null;
    }
  }

  // 加载内嵌歌词
  Future<void> _loadEmbeddedLyrics(String songFilePath) async {
    try {
      final normalizedPath = Uri.file(
        songFilePath,
      ).toFilePath(windows: Platform.isWindows);
      final file = File(normalizedPath);

      if (!await file.exists()) {
        _notificationService.error('歌曲文件不存在：${p.basename(songFilePath)}');
        _notifyListeners();
        return;
      }

      final metadata = await readAudioInfo(
        path: normalizedPath,
        options: const AudioInfoOptions(
          needCover: false,
          needLyrics: true,
          needAudioProps: false,
          needExtraTags: false,
          needTrackNumber: false,
        ),
      );

      if (metadata.lyrics != null && metadata.lyrics!.isNotEmpty) {
        final lines = metadata.lyrics!.split(RegExp(r'\r?\n'));
        _applyLoadedRawLyrics(_parseLrcContent(lines));
        return;
      }
    } catch (e) {
      // _notificationService.error('加载歌词失败：${p.basename(songFilePath)}');
      // 未能读取到歌词时不提示错误
    }
  }

  // 后台异步加载网易歌词
  String _cleanArtist(String rawArtist) {
    return (rawArtist == '未知歌手' || rawArtist == '未知歌手 (解析失败)')
        ? ''
        : rawArtist.trim();
  }

  // 后台异步加载在线歌词
  Future<void> _loadOnlineLyricsPipeline(
    Song song, {
    String? preferredSource,
  }) async {
    final currentSong = _getCurrentSong();
    if (currentSong == null || currentSong.filePath != song.filePath) {
      return; // 已经切歌，直接废弃
    }

    final title = song.title.trim();
    final artist = _cleanArtist(song.artist);
    final artists = LyricTrackMetadata.splitArtists(
      artist,
      _settingsProvider.artistSeparators,
    );
    final album = (song.album.trim().isEmpty || song.album.trim() == '未知专辑')
        ? null
        : song.album.trim();
    final durationMs = song.duration?.inMilliseconds;

    final primary = preferredSource ?? _settingsProvider.primaryLyricSource;
    final secondary = _settingsProvider.secondaryLyricSource;

    // 按主选源、备选源顺序尝试
    final sourcesToTry = <String>[primary];
    if (secondary.isNotEmpty && secondary != primary) {
      sourcesToTry.add(secondary);
    }
    // 如果三大平台有未包含在主/备选项中的，加入作为兜底备选
    for (final s in ['qq', 'netease', 'kugou']) {
      if (!sourcesToTry.contains(s)) {
        sourcesToTry.add(s);
      }
    }

    for (final src in sourcesToTry) {
      // 检查播放中是否已切换歌曲
      if (_getCurrentSong()?.filePath != song.filePath) return;

      ParsedLyrics? result;
      // int? foundSongId;
      // String? platformForAmll;

      try {
        if (src == 'qq') {
          final res = await _qqmusicFetcher.search(
            title,
            artist,
            artists: artists,
            album: album,
            durationMs: durationMs,
          );
          result = res.lyrics;
          // foundSongId = res.songId;
          // platformForAmll = 'qqmusic';
        } else if (src == 'netease') {
          final res = await _neteaseFetcher.search(
            title,
            artist,
            artists: artists,
            album: album,
            durationMs: durationMs,
          );
          result = res.lyrics;
          // foundSongId = res.songId;
          // platformForAmll = 'netease';
        } else if (src == 'kugou') {
          result = await _kugouFetcher.search(
            title,
            artist,
            artists: artists,
            album: album,
            durationMs: durationMs,
          );
        }

        // TODO: 在使用 AMLL 补充原文逐字歌词之前需要完善匹配翻译逻辑,通常与平台的翻译时间戳差距较大

        // 如果获取到歌曲 ID，尝试查询 AMLL 数据库是否有更高精度的校准逐字歌词
        // if (foundSongId != null && platformForAmll != null) {
        //   try {
        //     final amllLyrics = await _amllFetcher.fetchById(
        //       platformForAmll,
        //       foundSongId.toString(),
        //     );
        //     if (amllLyrics != null && amllLyrics.lines.isNotEmpty) {
        //       // 保留原平台获取的翻译（AMLL 库主要是纯逐字原文）
        //       result = ParsedLyrics(
        //         tags: amllLyrics.tags,
        //         lines: amllLyrics.lines,
        //         translationLines: result?.translationLines ?? amllLyrics.translationLines,
        //       );
        //     }
        //   } catch (_) {}
        // }

        if (result != null && result.lines.isNotEmpty) {
          if (_getCurrentSong()?.filePath == song.filePath) {
            final rawLines = LyricConverter.convert(result);
            if (rawLines.isNotEmpty) {
              _rawLyrics = rawLines;
              _rawLyricsCredits = LyricConverter.extractCredits(result);
              final processed = _processRawLyrics(rawLines);
              if (processed.isNotEmpty) {
                _currentLyrics = processed;
                _currentLyricsCredits = _resolveVisibleCredits();
                _notifyListeners();
                return;
              }
            }
          }
        }
      } catch (e) {
        // 当前源失败，继续尝试下一个备选源
      }
    }

    // 所有在线源均未获取到歌词
    if (_getCurrentSong()?.filePath == song.filePath) {
      _currentLyrics = [];
      _rawLyricsCredits = const LyricCredits();
      _currentLyricsCredits = const LyricCredits();
      _notifyListeners();
    }
  }

  // 解析歌词
  List<LyricLine> _parseLrcContent(List<String> lines) {
    // 检查是否有awlrc标签，如果有则优先使用awlrc解析的结果
    final awlrcResult = _checkAndParseAwlrcFirst(lines);
    if (awlrcResult != null) {
      return awlrcResult;
    }

    final Map<Duration, List<String>> groupedLyrics = {};
    final Map<Duration, List<List<LyricToken>>> karaokeTokenMap = {};
    final Map<Duration, List<int>> karaokeTextIndexMap = {};

    // 兼容不带毫秒的时间戳格式（到底是谁在用这种）
    final RegExp timeStampRegExp = RegExp(
      r'\[(\d{1,2}):(\d{2})[.:](\d{1,3})\](.*)',
    );

    for (final line in lines) {
      final matches = timeStampRegExp.allMatches(line);

      // 跳过无时间戳的行
      if (matches.isEmpty) {
        continue;
      }

      // 只处理每行的第一个时间戳作为该行的起始时间
      // 行内后续的时间戳会被 _parseKaraokeTokens 识别为逐字标记
      final match = matches.first;

      try {
        final int minutes = int.parse(match.group(1)!);
        final int seconds = int.parse(match.group(2)!);
        // 处理可选的毫秒部分
        final int milliseconds = match.group(3) != null
            ? int.parse(match.group(3)!.padRight(3, '0'))
            : 0;
        final Duration timestamp = Duration(
          minutes: minutes,
          seconds: seconds,
          milliseconds: milliseconds,
        );

        // 获取歌词内容
        final String rawText = match.group(4)!.trim();

        // 跳过双斜杠
        if (rawText == '//' || rawText.replaceAll(RegExp(r'\s+'), '') == '//') {
          continue;
        }

        // 检查是否为逐字歌词格式
        if (_isKaraokeLyric(rawText)) {
          final tokens = _parseKaraokeTokens(rawText, timestamp);
          final displayText = _extractDisplayText(rawText);

          if (displayText.isNotEmpty) {
            // 记录本行将插入 texts 的下标，再执行插入
            final int textIndex = groupedLyrics
                .putIfAbsent(timestamp, () => [])
                .length;
            groupedLyrics[timestamp]!.add(displayText);

            // 将当前行的tokens添加到列表中，而不是覆盖
            // 这样可以支持多行共享同一时间戳的逐字歌词
            if (tokens.isNotEmpty) {
              karaokeTokenMap.putIfAbsent(timestamp, () => []).add(tokens);
              // 同步记录该 token 组对应的 textIndex
              karaokeTextIndexMap
                  .putIfAbsent(timestamp, () => [])
                  .add(textIndex);
            }
          } else if (tokens.isNotEmpty) {
            // displayText 为空但 tokens 非空（极少数格式），仍需记录 tokens
            // 该 token 组没有对应的 text 行，用 -1 占位：karaokeTextIndices
            // 必须与 karaokeTokenMap 的下标一一对应，否则后面所有 token 组都会错位，去渲染别的行
            karaokeTokenMap.putIfAbsent(timestamp, () => []).add(tokens);
            karaokeTextIndexMap.putIfAbsent(timestamp, () => []).add(-1);
          }
        } else {
          // 清除普通歌词里的时间标记（ <> [] () ）
          // 这里是为了解析逐字歌词失败时不被时间标记所污染
          final String cleanedText = rawText.replaceAll(
            RegExp(
              r'(<\d{2}:\d{2}\.\d{2,3}>|\[\d{2}:\d{2}\.\d{2,3}\]|\(\d{2}:\d{2}\.\d{2,3}\))',
            ),
            '',
          );

          if (cleanedText.isEmpty) {
            groupedLyrics.putIfAbsent(timestamp, () => []);
            continue;
          }
          groupedLyrics.putIfAbsent(timestamp, () => []).add(cleanedText);
        }
      } catch (e) {
        _notificationService.error('无法解析当前歌词');
      }
    }

    final List<LyricLine> parsedLyrics =
        groupedLyrics.entries
            .map(
              (entry) => LyricLine(
                timestamp: entry.key,
                texts: entry.value,
                tokens: karaokeTokenMap[entry.key],
                karaokeTextIndices: karaokeTextIndexMap[entry.key],
              ),
            )
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    return parsedLyrics;
  }

  List<LyricLine>? _checkAndParseAwlrcFirst(List<String> lines) {
    for (final line in lines) {
      if (line.startsWith('[awlrc:')) {
        final RegExp awlrcRegExp = RegExp(r'\[awlrc:(.*?)\]');
        final match = awlrcRegExp.firstMatch(line);
        if (match != null) {
          final content = match.group(1)!;
          final parts = content.split(',');

          for (final part in parts) {
            if (part.startsWith('awlrc:')) {
              // 包含awlrc.awlrc字段才进入LX的歌词解析逻辑
              // 因为不包含的已经有普通的lrc 没必要再解析一次
              return _parseAwlrcContent(lines);
            }
          }
        }
      }
    }
    // 返回null表示继续使用普通解析逻辑
    return null;
  }

  // 解析包含awlrc标签的歌词内容
  List<LyricLine> _parseAwlrcContent(List<String> lines) {
    final Map<Duration, List<String>> groupedLyrics = {};
    final Map<Duration, List<List<LyricToken>>> karaokeTokenMap = {};
    // 记录每个卡拉OK tokens 条目对应的 texts 下标，与 karaokeTokenMap 对应
    final Map<Duration, List<int>> karaokeTextIndexMap = {};

    final List<String> processedLines = _preprocessLrcLines(lines);

    // 兼容不带毫秒的时间戳格式（到底是谁在用这种）
    final RegExp timeStampRegExp = RegExp(
      r'\[(\d{1,2}):(\d{2})[.:](\d{1,3})\](.*)',
    );

    for (final line in processedLines) {
      final matches = timeStampRegExp.allMatches(line);

      // 跳过无时间戳的行
      if (matches.isEmpty) {
        continue;
      }

      // 只处理每行的第一个时间戳作为该行的起始时间
      // 行内后续的时间戳会被 _parseKaraokeTokens 识别为逐字标记
      final match = matches.first;

      try {
        final int minutes = int.parse(match.group(1)!);
        final int seconds = int.parse(match.group(2)!);
        // 处理可选的毫秒部分
        final int milliseconds = match.group(3) != null
            ? int.parse(match.group(3)!.padRight(3, '0'))
            : 0;
        final Duration timestamp = Duration(
          minutes: minutes,
          seconds: seconds,
          milliseconds: milliseconds,
        );

        // 获取歌词内容
        final String rawText = match.group(4)!.trim();

        // 跳过双斜杠
        if (rawText == '//' || rawText.replaceAll(RegExp(r'\s+'), '') == '//') {
          continue;
        }

        // 检查是否为逐字歌词格式
        if (_isKaraokeLyric(rawText)) {
          final tokens = _parseKaraokeTokens(rawText, timestamp);
          final displayText = _extractDisplayText(rawText);

          if (displayText.isNotEmpty) {
            // 记录本行将插入 texts 的下标，再执行插入
            final int textIndex = groupedLyrics
                .putIfAbsent(timestamp, () => [])
                .length;
            groupedLyrics[timestamp]!.add(displayText);

            // 将当前行的tokens添加到列表中，而不是覆盖
            // 这样可以支持多行共享同一时间戳的逐字歌词
            if (tokens.isNotEmpty) {
              karaokeTokenMap.putIfAbsent(timestamp, () => []).add(tokens);
              // 同步记录该 token 组对应的 textIndex
              karaokeTextIndexMap
                  .putIfAbsent(timestamp, () => [])
                  .add(textIndex);
            }
          } else if (tokens.isNotEmpty) {
            // displayText 为空但 tokens 非空（极少数格式），仍需记录 tokens
            // 该 token 组没有对应的 text 行，用 -1 占位：karaokeTextIndices
            // 必须与 karaokeTokenMap 的下标一一对应，否则后面所有 token 组都会错位，去渲染别的行
            karaokeTokenMap.putIfAbsent(timestamp, () => []).add(tokens);
            karaokeTextIndexMap.putIfAbsent(timestamp, () => []).add(-1);
          }
        } else {
          // 清除普通歌词里的时间标记（ <> [] () ）
          // 这里是为了解析逐字歌词失败时不被时间标记所污染
          final String cleanedText = rawText.replaceAll(
            RegExp(
              r'(<\d{2}:\d{2}\.\d{2,3}>|\[\d{2}:\d{2}\.\d{2,3}\]|\(\d{2}:\d{2}\.\d{2,3}\))',
            ),
            '',
          );

          if (cleanedText.isEmpty) {
            groupedLyrics.putIfAbsent(timestamp, () => []);
            continue;
          }
          groupedLyrics.putIfAbsent(timestamp, () => []).add(cleanedText);
        }
      } catch (e) {
        _notificationService.error('无法解析当前歌词');
      }
    }

    final List<LyricLine> parsedLyrics =
        groupedLyrics.entries
            .map(
              (entry) => LyricLine(
                timestamp: entry.key,
                texts: entry.value,
                tokens: karaokeTokenMap[entry.key],
                karaokeTextIndices: karaokeTextIndexMap[entry.key],
              ),
            )
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    return parsedLyrics;
  }

  // 处理间奏
  List<LyricLine> _processInterludes(List<LyricLine> lines) {
    if (lines.isEmpty) return lines;

    final List<LyricLine> result = [];

    int firstRealIndex = -1;
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].isKaraoke ||
          lines[i].texts.isNotEmpty ||
          lines[i].backgroundVocals.isNotEmpty) {
        firstRealIndex = i;
        break;
      }
    }

    if (firstRealIndex == -1) {
      return lines;
    }

    // 检查第零秒到第一句真实歌词之间是否大于 8 秒，如果是则插入间奏
    final firstReal = lines[firstRealIndex];
    final firstRealStart = firstReal.effectiveStartTime;
    if (firstRealStart.inMilliseconds > 8000) {
      result.add(
        LyricLine(
          timestamp: Duration.zero,
          endTime: firstRealStart,
          texts: [],
          isInterlude: true,
          interludeDuration: firstRealStart,
          isDuet: firstReal.isDuet,
        ),
      );
    }

    // 维护前缀最晚结束时间，防止重叠对唱误插入间奏
    Duration maxEndSoFar = Duration.zero;

    // 遍历 lines，把真实歌词加入 result，并在真实歌词之间检测并插入间奏
    for (int i = firstRealIndex; i < lines.length; i++) {
      final currentLine = lines[i];
      final isCurrentReal =
          currentLine.isKaraoke ||
          currentLine.texts.isNotEmpty ||
          currentLine.backgroundVocals.isNotEmpty;

      if (isCurrentReal) {
        result.add(currentLine);

        // 寻找下一句真实歌词
        int nextRealIndex = -1;
        for (int j = i + 1; j < lines.length; j++) {
          if (lines[j].isKaraoke ||
              lines[j].texts.isNotEmpty ||
              lines[j].backgroundVocals.isNotEmpty) {
            nextRealIndex = j;
            break;
          }
        }

        // 确定当前真实歌词的结束/清除时间
        Duration currentEndTime;
        final explicitEnd = currentLine.effectiveEndTime;
        if (explicitEnd != null) {
          currentEndTime = explicitEnd;
        } else if (nextRealIndex != -1) {
          // 普通无 endTime 歌词：如果在当前真实行与下一真实行之间存在空歌词占位，则以第一个空歌词时间戳为结束时间
          Duration? firstEmptyTimestamp;
          for (int j = i + 1; j < nextRealIndex; j++) {
            if (!lines[j].isKaraoke &&
                lines[j].texts.isEmpty &&
                lines[j].backgroundVocals.isEmpty) {
              firstEmptyTimestamp = lines[j].timestamp;
              break;
            }
          }
          currentEndTime =
              firstEmptyTimestamp ?? lines[nextRealIndex].timestamp;
        } else {
          currentEndTime = currentLine.timestamp;
        }

        if (currentEndTime > maxEndSoFar) {
          maxEndSoFar = currentEndTime;
        }

        if (nextRealIndex != -1) {
          final nextReal = lines[nextRealIndex];
          final nextStart = nextReal.effectiveStartTime;

          // 计算真实无唱段空档时间
          final gap = nextStart - maxEndSoFar;
          if (gap.inMilliseconds > 8000) {
            result.add(
              LyricLine(
                timestamp: maxEndSoFar,
                endTime: nextStart,
                texts: [],
                isInterlude: true,
                interludeDuration: gap,
                isDuet: nextReal.isDuet,
              ),
            );
          }
        }
      }
    }

    return result;
  }

  // 预处理LRC行，处理awlrc标签
  List<String> _preprocessLrcLines(List<String> lines) {
    final List<String> result = [];
    final List<String> awlrcLines = [];

    for (final line in lines) {
      if (line.startsWith('[awlrc:')) {
        awlrcLines.addAll(_parseAwlrcTag(line));
      } else {
        // 普通行直接跳过（因为awlrc优先级最高，会替换其他歌词）
        continue;
      }
    }

    // 将awlrc解析后的内容添加到结果中
    result.addAll(awlrcLines);

    return result;
  }

  // 解析awlrc标签
  List<String> _parseAwlrcTag(String tagLine) {
    final List<String> result = [];

    // 匹配awlrc标签格式
    final RegExp awlrcRegExp = RegExp(r'\[awlrc:(.*?)\]');
    final match = awlrcRegExp.firstMatch(tagLine);

    if (match != null) {
      final content = match.group(1)!;
      final parts = content.split(',');

      final Map<String, String> partsMap = {};
      for (final part in parts) {
        final colonIndex = part.indexOf(':');
        if (colonIndex > 0) {
          final key = part.substring(0, colonIndex);
          final value = part.substring(colonIndex + 1);
          partsMap[key] = value;
        }
      }

      // 处理LX的逐字歌词(awlrc.awlrc)
      if (partsMap.containsKey('awlrc')) {
        final awlrcContent = partsMap['awlrc']!;
        try {
          final decodedContent = utf8.decode(base64Decode(awlrcContent));
          result.addAll(_convertLxLyricsToStandardFormat(decodedContent));
        } catch (e) {
          //
        }
      }

      // 处理翻译歌词(awlrc.tlrc)
      if (partsMap.containsKey('tlrc')) {
        final tlrcContent = partsMap['tlrc']!;
        try {
          final decodedContent = utf8.decode(base64Decode(tlrcContent));
          result.addAll(decodedContent.split('\n'));
        } catch (e) {
          //
        }
      }

      // 处理罗马音歌词(awlrc.rlrc)
      if (partsMap.containsKey('rlrc')) {
        final rlrcContent = partsMap['rlrc']!;
        try {
          final decodedContent = utf8.decode(base64Decode(rlrcContent));
          result.addAll(decodedContent.split('\n'));
        } catch (e) {
          //
        }
      }
    }

    // 不需要普通歌词(awlrc.lrc) 因为LX的逐字歌词(awlrc.awlrc)已经包含了
    // 对于没有LX的逐字歌词(awlrc.awlrc)的情况 仍然不需要普通歌词(awlrc.lrc)
    // 因为普通lrc已经包含了歌词

    return result;
  }

  // 将LX格式的歌词转换为标准格式
  List<String> _convertLxLyricsToStandardFormat(String lxLyrics) {
    final List<String> result = [];
    final lines = lxLyrics.split('\n');

    for (final line in lines) {
      // 格式：[分钟:秒.毫秒]<开始时间（基于该句）,持续时间>歌词文字
      // 例如：[00:10.124]<0,248>嫌<248,313>菜<561,288>煮<849,296>了
      final RegExp lxLyricsRegExp = RegExp(
        r'\[(\d{2}):(\d{2})\.(\d{1,3})\](.*)',
      );
      final match = lxLyricsRegExp.firstMatch(line);

      if (match != null) {
        final minutes = int.parse(match.group(1)!);
        final seconds = int.parse(match.group(2)!);
        // 处理不足3位的毫秒数，例如 40->400
        final millisecondsStr = match.group(3)!.padRight(3, '0');
        final milliseconds = int.parse(millisecondsStr);
        final content = match.group(4)!;

        final baseTimestamp = Duration(
          minutes: minutes,
          seconds: seconds,
          milliseconds: milliseconds,
        );

        // 解析歌词内容部分，格式为<开始时间,持续时间>文字
        final RegExp timeTagRegExp = RegExp(r'<(\d+),(\d+)>');
        final timeMatches = timeTagRegExp.allMatches(content).toList();

        if (timeMatches.isNotEmpty) {
          final StringBuffer convertedLine = StringBuffer(
            '[${_formatTime(baseTimestamp)}]',
          );
          // 记录上一个片段的绝对结束时间，初始值为该句起始点
          Duration lastAbsoluteEnd = baseTimestamp;

          for (int i = 0; i < timeMatches.length; i++) {
            final timeMatch = timeMatches[i];
            final relativeStart = int.parse(timeMatch.group(1)!);
            final durationMs = int.parse(timeMatch.group(2)!);

            final absoluteStart =
                baseTimestamp + Duration(milliseconds: relativeStart);
            final absoluteEnd =
                absoluteStart + Duration(milliseconds: durationMs);

            if (absoluteStart > lastAbsoluteEnd) {
              // 如果当前字开始时间晚于上个字结束时间，说明中间有空白
              // _parseKaraokeTokens 会正确处理该情况
              convertedLine.write('<${_formatTime(lastAbsoluteEnd)}>');
            }

            final textStart = timeMatch.end;
            final textEnd = (i + 1 < timeMatches.length)
                ? timeMatches[i + 1].start
                : content.length;
            final String text = content.substring(textStart, textEnd);

            convertedLine.write('<${_formatTime(absoluteStart)}>$text');

            lastAbsoluteEnd = absoluteEnd;

            if (i == timeMatches.length - 1) {
              convertedLine.write('<${_formatTime(absoluteEnd)}>');
            }
          }
          result.add(convertedLine.toString());
        } else {
          result.add(line);
        }
      } else {
        result.add(line);
      }
    }

    return result;
  }

  // 格式化时间为[mm:ss.mmm]格式
  String _formatTime(Duration duration) {
    final int totalSeconds = duration.inSeconds;
    final int minutes = totalSeconds ~/ 60;
    final int seconds = totalSeconds % 60;
    final int milliseconds = duration.inMilliseconds % 1000;

    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}.${milliseconds.toString().padLeft(3, '0')}';
  }

  // 检测是否为逐字歌词格式
  bool _isKaraokeLyric(String text) {
    if (RegExp(r'<\d+:\d+').hasMatch(text)) return true;
    return RegExp(r'\[\d{2}:\d{2}(\.\d+)?\]').hasMatch(text);
  }

  // 从逐字歌词中提取显示文本
  String _extractDisplayText(String rawText) {
    // 移除所有时间戳标记，保留纯文本内容
    return rawText
        .replaceAll(
          RegExp(
            r'<\d{2}:\d{2}\.\d{2,3}>|\[\d{2}:\d{2}\.\d{2,3}\]|\(\d{2}:\d{2}\.\d{2,3}\)',
          ),
          '',
        )
        .trim();
  }

  List<LyricToken> _parseKaraokeTokens(String rawText, Duration lineStart) {
    final List<LyricToken> tokens = [];

    final RegExp inline = RegExp(r'<(\d{2}):(\d{2})\.(\d{2,3})>');
    final RegExp bracket = RegExp(r'\[(\d{2}):(\d{2})\.(\d{2,3})\]');

    final matches = <Match>[
      ...inline.allMatches(rawText),
      ...bracket.allMatches(rawText),
    ]..sort((a, b) => a.start.compareTo(b.start));

    // 如果只有一个时间戳，持续0毫秒跳过动画
    if (matches.length == 1) {
      final displayText = _extractDisplayText(rawText);
      if (displayText.isNotEmpty) {
        tokens.add(
          LyricToken(
            text: displayText,
            start: lineStart,
            end: lineStart + const Duration(milliseconds: 0),
          ),
        );
      }
      return tokens;
    }

    Duration? pendingStart = lineStart;
    int lastIndex = 0;

    for (final match in matches) {
      final text = rawText.substring(lastIndex, match.start);
      final time = _parseTimestamp(match);

      if (text.isNotEmpty) {
        // 前置时间戳：text的start在pendingStart
        tokens.add(
          LyricToken(
            text: text,
            start: pendingStart!,
            end: time, // 暂定为end
          ),
        );
        pendingStart = time;
      } else {
        if (tokens.isNotEmpty && pendingStart != null && time > pendingStart) {
          tokens.add(
            LyricToken(
              // 假设以下歌词格式：
              // [01:05.493]believer [01:06.380][01:07.461]believer[01:08.285]
              // 有两个时间戳中间没有任何内容
              // 等价于[01:05.493]believer[01:06.380] [01:07.461]believer[01:08.285]
              // 本质上是为了让ui渲染完后第1个believer停顿一下再渲染下一个believer
              // 用空文本占位保留时间区间（不用 \u200B，避免在拆音节单词内部触发非法换行）
              text: '',
              start: pendingStart,
              end: time,
            ),
          );
        }
        pendingStart = time;
      }

      lastIndex = match.end;
    }

    // 处理最后一段文本
    if (lastIndex < rawText.length) {
      final text = rawText.substring(lastIndex);
      if (text.isNotEmpty) {
        tokens.add(
          LyricToken(
            text: text,
            start: pendingStart!,
            end: Duration.zero, // 暂空
          ),
        );
      }
    }

    // 统一补 end
    for (int i = 0; i < tokens.length; i++) {
      if (tokens[i].end == Duration.zero) {
        if (i + 1 < tokens.length) {
          tokens[i] = LyricToken(
            text: tokens[i].text,
            start: tokens[i].start,
            end: tokens[i + 1].start,
          );
        } else {
          tokens[i] = LyricToken(
            text: tokens[i].text,
            start: tokens[i].start,
            end: _fallbackEndForToken(tokens[i].start),
          );
        }
      }
    }

    return tokens;
  }

  // 统一解析 match 中的时间
  Duration _parseTimestamp(Match match) {
    final minutes = int.parse(match.group(1)!);
    final seconds = int.parse(match.group(2)!);
    final millisecondsStr = match.group(3)!;
    final milliseconds = int.parse(millisecondsStr.padRight(3, '0'));
    return Duration(
      minutes: minutes,
      seconds: seconds,
      milliseconds: milliseconds,
    );
  }

  // 为token提供一个合理的结束时间fallback
  Duration _fallbackEndForToken(Duration start) {
    return start +
        const Duration(milliseconds: 500); // 使用token开始时间+500ms作为默认持续时间
  }

  void updateLyricLine(Duration currentPosition) {
    final Duration previousPosition = _lastKnownPosition;
    _lastKnownPosition = currentPosition;

    if (_currentLyrics.isEmpty) {
      _playingLyricLineIndices = const <int>{};
      if (_currentLyricLineIndex != -1) {
        _currentLyricLineIndex = -1;
        _lyricLineIndexController.add(-1); // 广播空歌词状态
      }
      if (_activeLyricLineIndices.isNotEmpty) {
        _activeLyricLineIndices = const <int>{};
        _activeLyricIndicesController.add(const <int>{});
      }
      return;
    }

    // 计算当前时刻所有正处于播放区间内的行（区分“正在唱”与“视觉高亮保持”）
    final playingSet = <int>{};
    int lastStartedIndex = -1;

    for (int i = 0; i < _currentLyrics.length; i++) {
      final line = _currentLyrics[i];
      final start = line.effectiveStartTime;
      if (currentPosition < start) {
        // 列表按主行 timestamp 排序，留出前置背景人声余量后再提前终止
        if (line.timestamp > currentPosition + const Duration(seconds: 15)) {
          break;
        }
        continue;
      }

      if (lastStartedIndex == -1 || i > lastStartedIndex) {
        lastStartedIndex = i;
      }

      final Duration? explicitEnd = line.effectiveEndTime;
      if (explicitEnd != null) {
        if (currentPosition < explicitEnd) {
          playingSet.add(i);
        }
      } else {
        // 无显式结束时间的普通行（如标准 LRC）：持续到下一行开始前
        final bool beforeNext =
            i + 1 >= _currentLyrics.length ||
            currentPosition < _currentLyrics[i + 1].effectiveStartTime;
        if (beforeNext) {
          playingSet.add(i);
        }
      }
    }

    final bool isSeekOrInitial =
        currentPosition < previousPosition ||
        (currentPosition - previousPosition) > const Duration(seconds: 3) ||
        (_activeLyricLineIndices.isEmpty && _playingLyricLineIndices.isEmpty);

    // - 顺序播放时，已唱完的行不会单独提前熄灭，而是保持高亮，直到有新行进入（或进入间奏）才统一退场；
    // - 多行重叠对唱时，夹在最早与最晚活跃行之间的非间奏行保持连贯高亮（避免“亮-暗-亮”断层）；
    // - 滚动锚点取高亮集合中最早（最小下标）的行，确保长句未唱完时不提前滚走
    final Set<int> highlightedSet;
    int newIndex;

    if (!isSeekOrInitial) {
      final newlyStarted = playingSet.difference(_playingLyricLineIndices);
      if (newlyStarted.isEmpty) {
        // 没有任何新行开始：保持当前高亮集合与滚动锚点不变（正在唱的继续唱，刚结束的等待下一句一起交接）
        highlightedSet = Set<int>.from(_activeLyricLineIndices);
        newIndex = _currentLyricLineIndex;
      } else {
        final bool onlyInterlude =
            playingSet.isNotEmpty &&
            playingSet.every((i) => _currentLyrics[i].isInterlude);
        if (onlyInterlude) {
          highlightedSet = Set<int>.from(playingSet);
          newIndex = highlightedSet.reduce((a, b) => a < b ? a : b);
        } else {
          // 有新歌词行开始：只保留当前仍在唱的行与新开始的行，已结束的旧行统一在此刻退场
          highlightedSet = playingSet
              .where((i) => !_currentLyrics[i].isInterlude)
              .toSet();
          _fillSandwichedHighlightSpan(highlightedSet);
          newIndex = highlightedSet.isNotEmpty
              ? highlightedSet.reduce((a, b) => a < b ? a : b)
              : lastStartedIndex;
        }
      }
    } else {
      // 进度跳转或首次定位：无状态重建与顺序播放一致的高亮集合与锚点
      final realPlaying = playingSet
          .where((i) => !_currentLyrics[i].isInterlude)
          .toSet();
      if (realPlaying.isNotEmpty) {
        highlightedSet = realPlaying;
        _fillSandwichedHighlightSpan(highlightedSet);
        newIndex = highlightedSet.reduce((a, b) => a < b ? a : b);
      } else if (playingSet.isNotEmpty) {
        highlightedSet = Set<int>.from(playingSet);
        newIndex = highlightedSet.reduce((a, b) => a < b ? a : b);
      } else if (lastStartedIndex >= 0) {
        highlightedSet = <int>{lastStartedIndex};
        final anchorStart = _currentLyrics[lastStartedIndex].effectiveStartTime;
        for (int j = lastStartedIndex - 1; j >= 0; j--) {
          final line = _currentLyrics[j];
          if (line.isInterlude) break;
          final end = line.effectiveEndTime;
          if (end != null && end > anchorStart) {
            highlightedSet.add(j);
          }
        }
        _fillSandwichedHighlightSpan(highlightedSet);
        newIndex = highlightedSet.reduce((a, b) => a < b ? a : b);
      } else {
        highlightedSet = <int>{};
        newIndex = -1;
      }
    }

    final int? lockedIndex = _lockedLyricIndex;
    if (lockedIndex != null) {
      if (lockedIndex >= _currentLyrics.length) {
        _releaseLockedLyricLine();
      } else if (newIndex != lockedIndex &&
          !highlightedSet.contains(lockedIndex)) {
        return;
      } else {
        _releaseLockedLyricLine();
      }
    }

    _playingLyricLineIndices = Set<int>.unmodifiable(playingSet);
    final frozenHighlighted = Set<int>.unmodifiable(highlightedSet);
    if (newIndex != _currentLyricLineIndex) {
      _currentLyricLineIndex = newIndex;
      _lyricLineIndexController.add(newIndex); // 广播新主锚点索引
    }
    if (!setEquals(_activeLyricLineIndices, frozenHighlighted)) {
      _activeLyricLineIndices = frozenHighlighted;
      _activeLyricIndicesController.add(frozenHighlighted);
    }
  }

  // 当同一组重叠对唱跨越多行时（如长句 A 包裹短句 B 与 C），把夹在 [min, max] 之间的非间奏行纳入高亮集合，
  // 避免两句高亮之间夹着一句发灰发糊的已唱完短句
  void _fillSandwichedHighlightSpan(Set<int> indices) {
    if (indices.length < 2) return;
    final int lo = indices.reduce((a, b) => a < b ? a : b);
    final int hi = indices.reduce((a, b) => a > b ? a : b);
    for (int k = lo + 1; k < hi; k++) {
      if (!_currentLyrics[k].isInterlude) {
        indices.add(k);
      }
    }
  }
}

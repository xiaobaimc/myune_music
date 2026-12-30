// 参阅： https://github.com/WXRIW/Lyricify-Lyrics-Helper

import '../page/playlist/playlist_models.dart';
import 'lyric_display_models.dart';

// 用于辅助判定歌词元信息行的曲目元数据
class LyricTrackMetadata {
  final String? title;
  final String? artist;
  final List<String> artists;

  const LyricTrackMetadata({this.title, this.artist, this.artists = const []});

  factory LyricTrackMetadata.fromSong(
    Song song, {
    List<String> artistSeparators = const [';', '、', '；', '，', ','],
  }) {
    final cleanTitle = song.title.trim();
    final rawArtist = song.artist.trim();
    final isUnknownArtist =
        rawArtist.isEmpty || rawArtist == '未知歌手' || rawArtist == '未知歌手 (解析失败)';
    final cleanArtist = isUnknownArtist ? '' : rawArtist;

    final artists = splitArtists(cleanArtist, artistSeparators);

    return LyricTrackMetadata(
      title: cleanTitle.isEmpty ? null : cleanTitle,
      artist: cleanArtist.isEmpty ? null : cleanArtist,
      artists: artists,
    );
  }

  // 按自定义分隔符（以及 /）将歌手字符串拆分为多歌手列表
  static List<String> splitArtists(
    String artistString,
    List<String> separators,
  ) {
    final trimmed = artistString.trim();
    if (trimmed.isEmpty) return const [];

    final effectiveSeparators = <String>{
      for (final sep in separators)
        if (sep.trim().isNotEmpty) sep,
      '/',
    };

    if (effectiveSeparators.isEmpty) {
      return [trimmed];
    }

    final pattern = effectiveSeparators.map(RegExp.escape).join('|');
    final parts = trimmed
        .split(RegExp(pattern))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    return parts.isEmpty ? [trimmed] : parts;
  }
}

class LyricInfoFilter {
  LyricInfoFilter._();

  static const int _maxLabelLength = 32;
  static const int _maxInstrumentalNoticeLength = 40;

  static final RegExp _chineseRegExp = RegExp(r'[\u4e00-\u9fff]');
  static final RegExp _punctuationAndSpaceRegExp = RegExp(
    r'''[\s，,。\.!！\?？:：;；~～\-—_·、\(\)（）【】\[\]《》<>“”"'`]+''',
  );

  static List<LyricLine> filter(
    List<LyricLine> lines, {
    LyricTrackMetadata? trackInfo,
  }) {
    if (lines.isEmpty) return lines;

    final n = lines.length;
    final removedSubIndices = List<Set<int>>.generate(n, (_) => <int>{});

    // 头部元信息区扫描
    bool seenHeadingInfo = false;
    int consecutiveNonInfo = 0;
    for (int i = 0; i < n; i++) {
      final texts = lines[i].texts;
      if (texts.every((t) => t.trim().isEmpty)) continue;

      bool lineHadInfo = false;
      bool lineHasKeptNonEmpty = false;

      for (int j = 0; j < texts.length; j++) {
        final t = texts[j];
        if (t.trim().isEmpty) continue;

        final isFirstContent = i == 0 && j == 0;
        bool shouldRemove = false;

        if (isFirstContent &&
            trackInfo != null &&
            _looksLikeTitleAndArtistLine(t, trackInfo)) {
          shouldRemove = true;
        } else if (isInfoLine(t, trackInfo: trackInfo)) {
          shouldRemove = true;
        } else if (isFirstContent &&
            _looksLikeGenericTitleLine(t, trackInfo) &&
            (_hasInfoSubLineAfter(texts, j, trackInfo) ||
                _hasUpcomingInfo(lines, i, trackInfo))) {
          shouldRemove = true;
        } else if (seenHeadingInfo &&
            _looksLikeUnlistedMetadataLine(t, trackInfo) &&
            (_hasInfoSubLineAfter(texts, j, trackInfo) ||
                _hasUpcomingInfo(lines, i, trackInfo))) {
          shouldRemove = true;
        }

        if (shouldRemove) {
          removedSubIndices[i].add(j);
          lineHadInfo = true;
          seenHeadingInfo = true;
        } else {
          lineHasKeptNonEmpty = true;
        }
      }

      if (lineHasKeptNonEmpty) {
        consecutiveNonInfo++;
        final maxGap = seenHeadingInfo ? 3 : 2;
        if (consecutiveNonInfo >= maxGap) {
          break;
        }
      } else if (lineHadInfo) {
        consecutiveNonInfo = 0;
      }
    }

    // 尾部元信息区倒序扫描
    bool seenEndingInfo = false;
    consecutiveNonInfo = 0;
    for (int i = n - 1; i >= 0; i--) {
      final texts = lines[i].texts;
      if (texts.every((t) => t.trim().isEmpty)) continue;

      bool lineHadInfo = false;
      bool lineHasKeptNonEmpty = false;

      for (int j = texts.length - 1; j >= 0; j--) {
        if (removedSubIndices[i].contains(j)) continue;
        final t = texts[j];
        if (t.trim().isEmpty) continue;

        bool shouldRemove = false;
        if (isInfoLine(t, trackInfo: trackInfo)) {
          shouldRemove = true;
        } else if (seenEndingInfo &&
            _looksLikeUnlistedMetadataLine(t, trackInfo) &&
            (_hasInfoSubLineBefore(texts, j, trackInfo) ||
                _hasPreviousInfo(lines, i, trackInfo))) {
          shouldRemove = true;
        }

        if (shouldRemove) {
          removedSubIndices[i].add(j);
          lineHadInfo = true;
          seenEndingInfo = true;
        } else {
          lineHasKeptNonEmpty = true;
        }
      }

      if (lineHasKeptNonEmpty) {
        consecutiveNonInfo++;
        if (consecutiveNonInfo >= 2) {
          break;
        }
      } else if (lineHadInfo) {
        consecutiveNonInfo = 0;
      }
    }

    // 重建保留行，同时过滤中段及次级行中的强特征版权声明
    final remaining = <LyricLine>[];
    for (int i = 0; i < n; i++) {
      final line = lines[i];
      final toRemove = removedSubIndices[i];

      for (int j = 0; j < line.texts.length; j++) {
        if (toRemove.contains(j)) continue;
        if (isStrongCopyrightLine(line.texts[j])) {
          toRemove.add(j);
        }
      }

      final rebuilt = _rebuildLineWithoutIndices(line, toRemove);
      if (rebuilt != null) {
        remaining.add(rebuilt);
      }
    }

    // 清理因元信息被移除后遗留在首尾的纯空占位行
    while (remaining.isNotEmpty &&
        !remaining.first.isKaraoke &&
        _getPrimaryLineText(remaining.first).trim().isEmpty) {
      remaining.removeAt(0);
    }
    while (remaining.isNotEmpty &&
        !remaining.last.isKaraoke &&
        _getPrimaryLineText(remaining.last).trim().isEmpty) {
      remaining.removeLast();
    }

    if (remaining.isEmpty) {
      return const [];
    }

    // 过滤纯音乐提示：仅在剩余非空行极少（<= 2）或全部行均为纯音乐提示时触发，防止误杀正常歌曲
    final nonEmptyLines = remaining
        .where((l) => _getPrimaryLineText(l).trim().isNotEmpty)
        .toList();
    if (nonEmptyLines.isEmpty) {
      return const [];
    }

    final allInstrumental = nonEmptyLines.every(
      (l) => isInstrumentalNotice(_getPrimaryLineText(l)),
    );
    if (allInstrumental) {
      return const [];
    }

    if (nonEmptyLines.length <= 2) {
      final withoutInstrumental = remaining
          .where((l) => !isInstrumentalNotice(_getPrimaryLineText(l)))
          .toList();
      if (withoutInstrumental.length != remaining.length) {
        return withoutInstrumental;
      }
    }

    return remaining;
  }

  // 统计开头连续元信息行的数量
  static int getHeadingInfoLinesCount(
    List<LyricLine> lines, {
    LyricTrackMetadata? trackInfo,
  }) {
    if (lines.isEmpty) return 0;

    int i = 0;
    if (trackInfo != null) {
      final first = _getPrimaryLineText(lines[0]);

      if (_looksLikeTitleAndArtistLine(first, trackInfo)) {
        i++;
      } else if (lines.length >= 3 &&
          isInfoLine(_getPrimaryLineText(lines[1]), trackInfo: trackInfo)) {
        i += 2;
      }
    }

    for (; i < lines.length; i++) {
      final text = _getPrimaryLineText(lines[i]);

      if (text.trim().isEmpty) {
        if (_hasUpcomingInfo(lines, i, trackInfo)) {
          continue;
        }
        break;
      }

      if (isInfoLine(text, trackInfo: trackInfo)) {
        continue;
      }

      // 1行容错：夹在元信息块之间的单行未收录信息一并跳过
      if (i + 1 < lines.length &&
          isInfoLine(_getPrimaryLineText(lines[i + 1]), trackInfo: trackInfo)) {
        i++;
        continue;
      }

      break;
    }

    return i;
  }

  // 统计结尾连续元信息行的数量
  static int getEndingInfoLinesCount(
    List<LyricLine> lines, {
    LyricTrackMetadata? trackInfo,
  }) {
    if (lines.isEmpty) return 0;

    int count = 0;
    for (int i = lines.length - 1; i >= 0; i--) {
      final text = _getPrimaryLineText(lines[i]);

      if (text.trim().isEmpty) {
        if (_hasPreviousInfo(lines, i, trackInfo)) {
          count++;
          continue;
        }
        break;
      }

      if (isInfoLine(text, trackInfo: trackInfo)) {
        count++;
        continue;
      }

      break;
    }

    return count;
  }

  // 判断单行文本是否为元信息/演职员/版权声明行
  static bool isInfoLine(String? text, {LyricTrackMetadata? trackInfo}) {
    if (text == null || text.trim().isEmpty) return false;

    final str = text.replaceAll('：', ': ').trim();

    if (_looksLikeArtistSpeakerLabel(text, trackInfo)) {
      return false;
    }

    if (isStrongCopyrightLine(str)) {
      return true;
    }

    final colonIdx = str.indexOf(':');
    if (colonIdx <= 0) {
      return false;
    }

    final labelPart = str.substring(0, colonIdx).trim();
    if (labelPart.isEmpty || labelPart.length > _maxLabelLength) {
      return false;
    }

    final labelWithColon = '$labelPart:';
    if (_isStringCreditBy(labelWithColon)) {
      return true;
    }

    return _containsAnyKeyword(labelPart, _titleLineInfoDict);
  }

  // 判断是否为强特征版权声明（腾翻译著作权 / 通用未经授权声明）
  static bool isStrongCopyrightLine(String? text) {
    if (text == null || text.trim().isEmpty) return false;
    final str = text.replaceAll('：', ': ').trim();
    return _isStringTencentClaiming(str) || _isStringCopyrightClaiming(str);
  }

  // 为纯音乐提示消息打分，得分 >= 4 视为纯音乐占位提示
  static int scoreInstrumentalNotice(String? text) {
    if (text == null) return 0;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;

    final compact = trimmed.replaceAll(_punctuationAndSpaceRegExp, '');
    if (compact.isEmpty || compact.length > _maxInstrumentalNoticeLength) {
      return 0;
    }

    final lower = compact.toLowerCase();

    // 精确命中已知平台标准提示（参考 Lyricify InstrumentalHelper）
    if (_exactInstrumentalNotices.contains(lower)) {
      return 10;
    }

    int score = 0;

    // 1. 强特征核心词（各 +2）
    if (lower.contains('纯音乐') || lower.contains('純音樂')) {
      score += 2;
    }

    final hasNoLyricsPhrase =
        lower.contains('没有填词') ||
        lower.contains('沒有填詞') ||
        lower.contains('无填词') ||
        lower.contains('無填詞') ||
        lower.contains('无歌词') ||
        lower.contains('無歌詞') ||
        lower.contains('暂无歌词') ||
        lower.contains('暫無歌詞') ||
        lower.contains('没有歌词') ||
        lower.contains('沒有歌詞') ||
        lower.contains('无人声') ||
        lower.contains('無人聲');
    if (hasNoLyricsPhrase) {
      score += 2;
    }

    if (lower.contains('dj舞曲') ||
        lower.contains('伴奏曲') ||
        lower.contains('器乐曲') ||
        lower.contains('器樂曲') ||
        lower.contains('instrumental')) {
      score += 2;
    }

    // 2. 引导欣赏短语（+2）
    final hasEnjoyPhrase =
        lower.contains('请欣赏') ||
        lower.contains('請欣賞') ||
        lower.contains('请您欣赏') ||
        lower.contains('請您欣賞') ||
        lower.contains('敬请欣赏') ||
        lower.contains('敬請欣賞') ||
        lower.contains('尽情欣赏') ||
        lower.contains('盡情欣賞') ||
        lower.contains('慢慢欣赏') ||
        lower.contains('慢慢欣賞');
    if (hasEnjoyPhrase) {
      score += 2;
    } else if (lower.contains('欣赏') || lower.contains('欣賞')) {
      score += 1;
    }

    // 3. 提示句式辅助词（各 +1）
    if (lower.contains('此歌曲') ||
        lower.contains('该歌曲') ||
        lower.contains('該歌曲') ||
        lower.contains('本歌曲') ||
        lower.contains('这首歌') ||
        lower.contains('這首歌') ||
        lower.contains('此曲') ||
        lower.contains('本曲')) {
      score += 1;
    }

    if (lower.contains('为') || lower.contains('為')) {
      score += 1;
    }

    if (!hasNoLyricsPhrase && (lower.contains('填词') || lower.contains('填詞'))) {
      score += 1;
    }

    return score;
  }

  // 判断单行文本是否为纯音乐提示
  static bool isInstrumentalNotice(String? text) {
    return scoreInstrumentalNotice(text) >= 4;
  }

  // 按被剔除的子行下标重建 LyricLine，并同步维护 textRoles、textLanguages、tokens 与 karaokeTextIndices 的下标对应关系
  static LyricLine? _rebuildLineWithoutIndices(
    LyricLine line,
    Set<int> indicesToRemove,
  ) {
    if (indicesToRemove.isEmpty) return line;

    final newTexts = <String>[];
    final List<LyricTextRole>? newTextRoles = line.textRoles != null
        ? <LyricTextRole>[]
        : null;
    final List<String?>? newTextLanguages = line.textLanguages != null
        ? <String?>[]
        : null;
    final indexMap = <int, int>{};

    for (int i = 0; i < line.texts.length; i++) {
      if (indicesToRemove.contains(i)) continue;
      indexMap[i] = newTexts.length;
      newTexts.add(line.texts[i]);
      if (newTextRoles != null && i < line.textRoles!.length) {
        newTextRoles.add(line.textRoles![i]);
      }
      if (newTextLanguages != null && i < line.textLanguages!.length) {
        newTextLanguages.add(line.textLanguages![i]);
      }
    }

    List<List<LyricToken>>? newTokens;
    List<int>? newKaraokeIndices;

    if (line.tokens != null) {
      final oldTokens = line.tokens!;
      final oldIndices = line.karaokeTextIndices;
      final keptTokens = <List<LyricToken>>[];
      final keptIndices = <int>[];

      for (int k = 0; k < oldTokens.length; k++) {
        final mappedOldIdx = (oldIndices != null && k < oldIndices.length)
            ? oldIndices[k]
            : k;
        if (mappedOldIdx >= 0 && indicesToRemove.contains(mappedOldIdx)) {
          continue;
        }
        keptTokens.add(oldTokens[k]);
        if (oldIndices != null) {
          keptIndices.add(
            mappedOldIdx < 0 ? mappedOldIdx : (indexMap[mappedOldIdx] ?? -1),
          );
        }
      }

      if (keptTokens.isNotEmpty) {
        newTokens = keptTokens;
        if (oldIndices != null) {
          newKaraokeIndices = keptIndices;
        }
      }
    }

    if (newTexts.isEmpty && (newTokens == null || newTokens.isEmpty)) {
      return null;
    }

    return line.copyWith(
      texts: newTexts,
      textRoles: newTextRoles,
      clearTextRoles: newTextRoles == null,
      textLanguages: newTextLanguages,
      clearTextLanguages: newTextLanguages == null,
      tokens: newTokens,
      clearTokens: newTokens == null,
      karaokeTextIndices: newKaraokeIndices,
      clearKaraokeTextIndices: newKaraokeIndices == null,
    );
  }

  static bool _hasInfoSubLineAfter(
    List<String> texts,
    int index,
    LyricTrackMetadata? trackInfo,
  ) {
    for (int j = index + 1; j < texts.length; j++) {
      if (isInfoLine(texts[j], trackInfo: trackInfo)) return true;
    }
    return false;
  }

  static bool _hasInfoSubLineBefore(
    List<String> texts,
    int index,
    LyricTrackMetadata? trackInfo,
  ) {
    for (int j = index - 1; j >= 0; j--) {
      if (isInfoLine(texts[j], trackInfo: trackInfo)) return true;
    }
    return false;
  }

  static bool _hasAnyInfoSubLine(
    LyricLine line,
    LyricTrackMetadata? trackInfo,
  ) {
    return line.texts.any((t) => isInfoLine(t, trackInfo: trackInfo));
  }

  static String _getPrimaryLineText(LyricLine line) {
    if (line.texts.isEmpty) return '';
    return line.texts.first;
  }

  static bool _hasUpcomingInfo(
    List<LyricLine> lines,
    int index,
    LyricTrackMetadata? trackInfo,
  ) {
    int seen = 0;
    for (int i = index + 1; i < lines.length && seen < 2; i++) {
      if (lines[i].texts.every((t) => t.trim().isEmpty)) continue;
      seen++;
      if (_hasAnyInfoSubLine(lines[i], trackInfo)) return true;
    }
    return false;
  }

  static bool _hasPreviousInfo(
    List<LyricLine> lines,
    int index,
    LyricTrackMetadata? trackInfo,
  ) {
    int seen = 0;
    for (int i = index - 1; i >= 0 && seen < 2; i--) {
      if (lines[i].texts.every((t) => t.trim().isEmpty)) continue;
      seen++;
      if (_hasAnyInfoSubLine(lines[i], trackInfo)) return true;
    }
    return false;
  }

  static bool _looksLikeUnlistedMetadataLine(
    String raw,
    LyricTrackMetadata? trackInfo,
  ) {
    if (raw.trim().isEmpty) return false;
    if (_looksLikeArtistSpeakerLabel(raw, trackInfo)) return false;

    final normalized = raw.replaceAll('：', ': ').trim();
    final colonIdx = normalized.indexOf(':');
    if (colonIdx <= 0) return false;

    final labelPart = normalized.substring(0, colonIdx).trim();
    return labelPart.isNotEmpty && labelPart.length <= 16;
  }

  static bool _looksLikeGenericTitleLine(
    String raw,
    LyricTrackMetadata? trackInfo,
  ) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > 60) return false;
    if (trimmed.contains(' - ') || trimmed.contains('—')) return true;

    if (trackInfo != null) {
      final lower = trimmed.toLowerCase();
      final title = trackInfo.title?.trim().toLowerCase() ?? '';
      if (title.length >= 2 && lower.contains(title)) return true;

      for (final artist in trackInfo.artists) {
        final a = artist.trim().toLowerCase();
        if (a.length >= 2 && lower.contains(a)) return true;
      }
    }

    return false;
  }

  static bool _looksLikeArtistSpeakerLabel(
    String raw,
    LyricTrackMetadata? trackInfo,
  ) {
    if (trackInfo == null) return false;
    final t = raw.trim().replaceAll('：', ':');
    if (!t.endsWith(':')) return false;

    final tLower = t.toLowerCase();

    for (final artist in trackInfo.artists) {
      final trimmed = artist.trim();
      if (trimmed.isEmpty) continue;
      if ('${trimmed.toLowerCase()}:' == tLower) {
        return true;
      }
    }

    final single = trackInfo.artist?.trim();
    if (single != null && single.isNotEmpty) {
      if ('${single.toLowerCase()}:' == tLower) {
        return true;
      }
    }

    return false;
  }

  static bool _looksLikeTitleAndArtistLine(
    String line,
    LyricTrackMetadata trackInfo,
  ) {
    if (line.trim().isEmpty) return false;

    final rawTitle = trackInfo.title ?? '';
    final rawArtist = trackInfo.artist ?? '';

    final lineNorm = line.toLowerCase().replaceAll('’', "'");
    final titleNorm = rawTitle.toLowerCase().replaceAll('’', "'");
    final artistNorm = rawArtist
        .toLowerCase()
        .replaceAll('’', "'")
        .replaceAll(', ', '/');

    final titleHit = _containsTitle(lineNorm, titleNorm);
    final artistHit = _containsArtists(lineNorm, trackInfo, artistNorm);

    if (titleHit && artistHit) return true;

    if (rawTitle.contains(' - ')) {
      final parts = rawTitle.toLowerCase().replaceAll('’', "'").split(' - ');
      if (parts.isNotEmpty) {
        final t0 = parts[0].trim();
        if (t0.isNotEmpty &&
            lineNorm.contains(t0) &&
            artistNorm.isNotEmpty &&
            lineNorm.contains(artistNorm)) {
          return true;
        }
      }
    }

    if (rawTitle.isNotEmpty &&
        rawArtist.isNotEmpty &&
        _chineseRegExp.hasMatch(rawTitle)) {
      if (line.contains(rawTitle) && line.contains(rawArtist)) {
        return true;
      }
    }

    return false;
  }

  static bool _containsTitle(String lineLower, String titleLower) {
    if (titleLower.trim().isEmpty) return false;
    if (lineLower.contains(titleLower)) return true;

    // 歌词行带括号时比较 '(' 之前的部分
    final idx = lineLower.indexOf('(');
    if (idx > 0) {
      final before = lineLower.substring(0, idx);
      if (before.contains(titleLower)) return true;
    }

    // 歌名带括号时比较 '(' 之前的部分
    final tIdx = titleLower.indexOf('(');
    if (tIdx > 0) {
      final before = titleLower.substring(0, tIdx).trim();
      if (before.isNotEmpty && lineLower.contains(before)) return true;
    }

    // 歌名含 " - " 时比较 " - " 之前的部分
    final dash = titleLower.indexOf(' - ');
    if (dash > 0) {
      final before = titleLower.substring(0, dash).trim();
      if (before.isNotEmpty && lineLower.contains(before)) return true;
    }

    return false;
  }

  static bool _containsArtists(
    String lineLower,
    LyricTrackMetadata trackInfo,
    String singleArtistNorm,
  ) {
    if (singleArtistNorm.trim().isNotEmpty &&
        lineLower.contains(singleArtistNorm)) {
      return true;
    }

    if (trackInfo.artists.isNotEmpty) {
      int hit = 0;
      for (final a in trackInfo.artists) {
        final trimmed = a.trim();
        if (trimmed.isEmpty) continue;
        final norm = trimmed
            .toLowerCase()
            .replaceAll('’', "'")
            .replaceAll(', ', '/');
        if (norm.isNotEmpty && lineLower.contains(norm)) {
          hit++;
        }
      }

      if (hit > 1 || (hit == 1 && trackInfo.artists.length == 1)) {
        return true;
      }
    }

    return false;
  }

  static bool _isStringTencentClaiming(String str) {
    return (str.contains('腾讯') || str.contains('騰訊') || str.contains('TME')) &&
        str.contains('享有') &&
        (str.contains('翻译') || str.contains('翻譯')) &&
        (str.contains('权') || str.contains('權'));
  }

  static bool _isStringCreditBy(String labelWithColon) {
    final lower = labelWithColon.toLowerCase();
    for (final part in const ['st:', 'or:', 'lyrics:', ' by:']) {
      if (lower.contains(part)) return true;
    }

    if (lower.contains('er:') &&
        !lower.contains('tedder:') &&
        !lower.contains('bieber:')) {
      return true;
    }

    return false;
  }

  static bool _isStringCopyrightClaiming(String str) {
    int score = 0;
    if (str.contains('未经') || str.contains('未經')) score++;
    if (str.contains('许可') || str.contains('許可')) score++;
    if (str.contains('授权') || str.contains('授權')) score++;
    if (str.contains('不得')) score++;
    if (str.contains('请勿') || str.contains('請勿')) score++;
    if (str.contains('使用')) score++;
    if (str.contains('版权') || str.contains('版權')) score++;
    return score >= 4;
  }

  static bool _containsAnyKeyword(String str, List<String> dict) {
    final lower = str.toLowerCase();
    for (final k in dict) {
      if (lower.contains(k)) return true;
    }
    return false;
  }

  static const Set<String> _exactInstrumentalNotices = {
    '纯音乐请欣赏',
    '純音樂請欣賞',
    '纯音乐请您欣赏',
    '純音樂請您欣賞',
    '纯音乐敬请欣赏',
    '此歌曲为没有填词的纯音乐请您欣赏',
    '此歌曲為沒有填詞的純音樂請您欣賞',
    '此歌曲为没有填词的纯音乐请欣赏',
    '此歌曲为dj舞曲请您欣赏',
    '此歌曲为没有填词的dj舞曲请您欣赏',
    '纯音乐无歌词',
    '该歌曲为纯音乐',
    'instrumental',
  };

  // 全小写存储，避免每次匹配重复转换大小写
  // 来源：Lyricify-Lyrics-Helper InfoLines.TitleLineInfoDict（去重并补少量常见繁体词项）
  static const List<String> _titleLineInfoDict = [
    '音',
    '声',
    '聲',
    '词',
    '詞',
    '曲',
    '鼓',
    '笛',
    '编曲',
    '編曲',
    '吉他',
    '吉它',
    '贝斯',
    '貝斯',
    '缩混',
    '胡琴',
    '扬琴',
    '提琴',
    '录音',
    '錄音',
    '弦乐',
    '弦樂',
    '键盘',
    '鍵盤',
    '钢琴',
    '鋼琴',
    '童声',
    '助理',
    '古筝',
    '琵琶',
    '笛子',
    '二胡',
    '唢呐',
    '出品',
    '和声',
    '和音',
    '编写',
    '編寫',
    '混音',
    '封面',
    '营销',
    '发行',
    '發行',
    '制作',
    '製作',
    '监制',
    '監製',
    '策划',
    '企划',
    '推广',
    '母带',
    '母帶',
    '文案',
    '编辑',
    '统筹',
    '总监',
    '鸣谢',
    '感谢',
    '设计',
    '视觉',
    '小号',
    '长号',
    '管乐',
    '管弦',
    '工程',
    '簧管',
    '巴松',
    '原唱',
    '配唱',
    '伴唱',
    '轨道',
    '演唱',
    '尺八',
    '乐队',
    '调校',
    '伴奏',
    '主唱',
    '曲绘',
    '呼麦',
    '校对',
    '商务',
    '合作',
    '合唱',
    '指挥',
    '经纪',
    '戏腔',
    '团队',
    '协作',
    '顾问',
    '翻译',
    '翻譯',
    '摄影',
    '协力',
    '艺人',
    '行销',
    '媒介',
    '运营',
    '宣传',
    '管理',
    '单位',
    '支持',
    '平台',
    '录混',
    '宣发',
    '念白',
    '厂牌',
    '分轨',
    '贴混',
    '古琴',
    '调教',
    '题字',
    '海报',
    '图绘',
    '影像',
    '导演',
    '造型',
    '妆发',
    '执行',
    '拍摄',
    '服装',
    '制片',
    '灯光',
    '道具',
    '剪辑',
    '调色',
    '合成',
    '承制',
    '公司',
    '单簧管',
    '萨克斯',
    '打击乐',
    '合成器',
    '马头琴',
    '热瓦普',
    '葫芦丝',
    '冬不拉',
    '工作室',
    '科布兹',
    '专辑介绍',
    '巴拉莱卡',
    'oa',
    'op',
    'ot',
    'pv',
    'sp',
    'a&r',
    'pgm',
    'isrc',
    'bass',
    'drum',
    'pads',
    'brass',
    'cello',
    'choir',
    'horns',
    'mixed',
    'mixer',
    'piano',
    'synth',
    'viola',
    'vocal',
    'winds',
    'kobza',
    'assist',
    'violin',
    'mixing',
    'string',
    'guitar',
    'master',
    'chorus',
    'record',
    'violins',
    'arrange',
    'conduct',
    'editing',
    'hormony',
    'harmony',
    'ocarina',
    'produce',
    'strings',
    'whistle',
    'stylist',
    'engineer',
    'keyboard',
    'director',
    'harmonica',
    'mastering',
    'recording',
    'balalaika',
    'percussion',
    'programing',
    'production',
    'programming',
    'additional programming',
    'irish whistle',
  ];
}

// 参阅：https://github.com/WXRIW/Lyricify-Lyrics-Helper

import 'dart:math' as math;

import '../lyric_info_filter.dart';

// 本地曲目的搜索匹配目标
class LyricSearchTarget {
  final String title;
  final List<String> artists;
  final String? album;
  final int? durationMs;

  const LyricSearchTarget({
    required this.title,
    this.artists = const [],
    this.album,
    this.durationMs,
  });

  factory LyricSearchTarget.create({
    required String title,
    String artist = '',
    List<String>? artists,
    String? album,
    int? durationMs,
    List<String> artistSeparators = const [';', '、', '；', '，', ','],
  }) {
    final cleanTitle = title.trim();
    final resolvedArtists =
        artists ??
        LyricTrackMetadata.splitArtists(
          (artist == '未知歌手' || artist == '未知歌手 (解析失败)') ? '' : artist,
          artistSeparators,
        );
    final trimmedAlbum = album?.trim();
    final cleanAlbum =
        (trimmedAlbum == null || trimmedAlbum.isEmpty || trimmedAlbum == '未知专辑')
        ? null
        : trimmedAlbum;
    final cleanDuration = (durationMs != null && durationMs > 0)
        ? durationMs
        : null;

    return LyricSearchTarget(
      title: cleanTitle,
      artists: resolvedArtists,
      album: cleanAlbum,
      durationMs: cleanDuration,
    );
  }
}

// 在线平台返回的候选曲目信息
class LyricSearchCandidate {
  final String title;
  final List<String> artists;
  final String? album;
  final int? durationMs;

  const LyricSearchCandidate({
    required this.title,
    this.artists = const [],
    this.album,
    this.durationMs,
  });
}

enum LyricMatchLevel {
  perfect,
  veryHigh,
  high,
  prettyHigh,
  medium,
  low,
  veryLow,
  noMatch,
}

enum _FieldMatchLevel { perfect, veryHigh, high, medium, low, noMatch }

class LyricMatchResult {
  final double score;
  final LyricMatchLevel level;

  const LyricMatchResult({required this.score, required this.level});
}

class LyricSearchMatcher {
  LyricSearchMatcher._();

  // 与 Lyricify CompareHelper 一致的归一化满分基数：(1 + 1 + 0.4 + 0.2 + 1) * 7 = 25.2
  static const double _fullScore = 25.2;

  // 最低可接受匹配分（过滤完全无关的结果，避免阻断后续歌词源）
  static const double minAcceptableScore = 6.0;

  static final RegExp _multiSpaceRegExp = RegExp(r'\s{2,}');

  // 计算候选曲目与本地曲目的综合匹配得分
  static LyricMatchResult evaluate(
    LyricSearchTarget target,
    LyricSearchCandidate candidate,
  ) {
    final titleMatch = _compareName(target.title, candidate.title);
    final artistMatch = _compareArtist(target.artists, candidate.artists);
    final albumMatch = _compareName(target.album, candidate.album);
    final durationMatch = _compareDuration(
      target.durationMs,
      candidate.durationMs,
    );

    double rawScore = 0;
    double availableScore = 0;

    if (titleMatch != null) {
      rawScore += _fieldScore(titleMatch);
      availableScore += 7.0;
    }
    if (artistMatch != null) {
      rawScore += _fieldScore(artistMatch);
      availableScore += 7.0;
    } else if (target.artists.isNotEmpty) {
      // 目标有歌手但候选缺失歌手信息时仍保留该维度权重
      availableScore += 7.0;
    }
    if (albumMatch != null) {
      rawScore += _fieldScore(albumMatch) * 0.4;
      availableScore += 0.4 * 7.0;
    }
    if (durationMatch != null) {
      rawScore += _fieldScore(durationMatch);
      availableScore += 7.0;
    }

    if (availableScore <= 0) {
      return const LyricMatchResult(score: 0, level: LyricMatchLevel.noMatch);
    }

    double totalScore = rawScore * (_fullScore / availableScore);

    // 对称式版本标签差异微调：仅当候选带版本标签而本地标题不带该标签时轻度降权
    totalScore += _versionTagDifferentialAdjustment(
      target.title,
      candidate.title,
    );

    final level = _toMatchLevel(totalScore);
    return LyricMatchResult(score: totalScore, level: level);
  }

  // 对原始候选列表打分、按分数降序排序，并过滤掉低于最低阈值的无关结果
  static List<({T item, LyricMatchResult match})> rankCandidates<T>({
    required LyricSearchTarget target,
    required Iterable<T> items,
    required LyricSearchCandidate Function(T item) extract,
    double minScore = minAcceptableScore,
  }) {
    final scored = <({T item, LyricMatchResult match})>[];
    for (final item in items) {
      final candidate = extract(item);
      final match = evaluate(target, candidate);
      if (match.score >= minScore) {
        scored.add((item: item, match: match));
      }
    }

    scored.sort((a, b) => b.match.score.compareTo(a.match.score));
    return scored;
  }

  // ---- 名称（曲目名 / 专辑名）匹配（参考 NameMatch.cs） ----

  static _FieldMatchLevel? _compareName(String? name1, String? name2) {
    if (name1 == null ||
        name1.trim().isEmpty ||
        name2 == null ||
        name2.trim().isEmpty) {
      return null;
    }

    var n1 = _normalizeName(name1);
    var n2 = _normalizeName(name2);

    if (n1 == n2) return _FieldMatchLevel.perfect;

    n1 = n1.replaceAll('acoustic version', 'acoustic');
    n2 = n2.replaceAll('acoustic version', 'acoustic');

    if ('${n1.replaceAll(' - ', ' (').trim()})'.replaceAll(' ', '') ==
        '${n2.replaceAll(' - ', ' (').trim()})'.replaceAll(' ', '')) {
      return _FieldMatchLevel.veryHigh;
    }

    if (_specialCompare(n1, n2, 'deluxe')) return _FieldMatchLevel.veryHigh;
    if (_specialCompare(n1, n2, 'explicit')) return _FieldMatchLevel.veryHigh;
    if (_specialCompare(n1, n2, 'special edition')) {
      return _FieldMatchLevel.veryHigh;
    }
    if (_specialCompare(n1, n2, 'bonus track')) {
      return _FieldMatchLevel.veryHigh;
    }
    if (_specialCompare(n1, n2, 'feat')) return _FieldMatchLevel.veryHigh;
    if (_specialCompare(n1, n2, 'with')) return _FieldMatchLevel.veryHigh;

    if (_duoSpecialCompare(n1, n2, 'feat', 'explicit')) {
      return _FieldMatchLevel.high;
    }
    if (_duoSpecialCompare(n1, n2, 'with', 'explicit')) {
      return _FieldMatchLevel.high;
    }
    if (_singleSpecialCompare(n1, n2, 'feat')) return _FieldMatchLevel.high;
    if (_singleSpecialCompare(n1, n2, 'with')) return _FieldMatchLevel.high;

    if (_bracketsCompare(n1, n2)) return _FieldMatchLevel.medium;

    // 等长字符逐位比对（处理少量异体字/符号差异）
    if (n1.length == n2.length && n1.isNotEmpty) {
      int count = 0;
      for (int i = 0; i < n1.length; i++) {
        if (n1[i] == n2[i]) count++;
      }
      final ratio = count / n1.length;
      if ((ratio >= 0.8 && n1.length >= 4) ||
          (ratio >= 0.5 && n1.length >= 2 && n1.length <= 3)) {
        return _FieldMatchLevel.high;
      }
    }

    final similarity = _computeTextSimilarity(n1, n2);
    if (similarity > 90) return _FieldMatchLevel.veryHigh;
    if (similarity > 80) return _FieldMatchLevel.high;
    if (similarity > 68) return _FieldMatchLevel.medium;
    if (similarity > 55) return _FieldMatchLevel.low;

    return _FieldMatchLevel.noMatch;
  }

  static String _normalizeName(String name) {
    return name
        .toLowerCase()
        .trim()
        .replaceAll('’', "'")
        .replaceAll('，', ',')
        .replaceAll('（', '(')
        .replaceAll('）', ')')
        .replaceAll('[', '(')
        .replaceAll(']', ')')
        .replaceAll(_multiSpaceRegExp, ' ')
        .replaceAll(' (', '(')
        .replaceAll('( ', '(')
        .replaceAll(' )', ')');
  }

  static bool _specialCompare(String str1, String str2, String special) {
    final token = '($special';
    final idx1 = str1.indexOf(token);
    final idx2 = str2.indexOf(token);
    if (idx1 >= 0 && idx2 < 0 && str1.substring(0, idx1).trim() == str2) {
      return true;
    }
    if (idx2 >= 0 && idx1 < 0 && str2.substring(0, idx2).trim() == str1) {
      return true;
    }
    return false;
  }

  static bool _singleSpecialCompare(String str1, String str2, String special) {
    final token = '($special';
    final idx1 = str1.indexOf(token);
    final idx2 = str2.indexOf(token);
    return idx1 >= 0 &&
        idx2 >= 0 &&
        str1.substring(0, idx1).trim() == str2.substring(0, idx2).trim();
  }

  static bool _duoSpecialCompare(
    String str1,
    String str2,
    String special1,
    String special2,
  ) {
    final t1 = '($special1';
    final t2 = '($special2';
    final idx1a = str1.indexOf(t1);
    final idx2b = str2.indexOf(t2);
    if (idx1a >= 0 &&
        idx2b >= 0 &&
        str1.substring(0, idx1a).trim() == str2.substring(0, idx2b).trim()) {
      return true;
    }
    final idx1b = str1.indexOf(t2);
    final idx2a = str2.indexOf(t1);
    if (idx1b >= 0 &&
        idx2a >= 0 &&
        str1.substring(0, idx1b).trim() == str2.substring(0, idx2a).trim()) {
      return true;
    }
    return false;
  }

  static bool _bracketsCompare(String str1, String str2) {
    final idx1 = str1.indexOf('(');
    final idx2 = str2.indexOf('(');
    if (idx1 >= 0 && idx2 < 0 && str1.substring(0, idx1).trim() == str2) {
      return true;
    }
    if (idx2 >= 0 && idx1 < 0 && str2.substring(0, idx2).trim() == str1) {
      return true;
    }
    return false;
  }

  // LCS 文本相似度（0~100，参考 Lyricify StringHelper.ComputeTextSame）
  static double _computeTextSimilarity(String textX, String textY) {
    final lenX = textX.length;
    final lenY = textY.length;
    if (lenX == 0 || lenY == 0) return 0;

    var prev = List<int>.filled(lenY + 1, 0);
    var curr = List<int>.filled(lenY + 1, 0);

    for (int x = 0; x < lenX; x++) {
      final cx = textX.codeUnitAt(x);
      for (int y = 0; y < lenY; y++) {
        if (cx == textY.codeUnitAt(y)) {
          curr[y + 1] = prev[y] + 1;
        } else {
          curr[y + 1] = math.max(prev[y + 1], curr[y]);
        }
      }
      final tmp = prev;
      prev = curr;
      curr = tmp;
    }

    return (prev[lenY] / math.max(lenX, lenY)) * 100.0;
  }

  // ---- 歌手匹配（参考 ArtistMatch.cs） ----

  static _FieldMatchLevel? _compareArtist(
    List<String> artist1,
    List<String> artist2,
  ) {
    final list1 = artist1
        .map((a) => a.trim().toLowerCase())
        .where((a) => a.isNotEmpty)
        .toList();
    final list2 = artist2
        .map((a) => a.trim().toLowerCase())
        .where((a) => a.isNotEmpty)
        .toList();

    if (list1.isEmpty || list2.isEmpty) return null;

    int count = 0;
    for (final art in list2) {
      if (list1.contains(art)) count++;
    }

    if (count == list1.length && list1.length == list2.length) {
      return _FieldMatchLevel.perfect;
    }

    if ((count + 1 >= list1.length && list1.length >= 2) ||
        (list1.length > 6 && count / list1.length > 0.8)) {
      return _FieldMatchLevel.veryHigh;
    }

    if (count == 1 && list1.length == 1 && list2.length == 2) {
      return _FieldMatchLevel.high;
    }

    if (list1.length > 5 &&
        (list2[0].contains('various') || list2[0].contains('群星'))) {
      return _FieldMatchLevel.veryHigh;
    }

    if (list1.length > 7 && list2.length > 7 && count / list1.length > 0.66) {
      return _FieldMatchLevel.high;
    }

    // 单歌手带括号/别名（如 "周杰伦 (Jay Chou)" vs "周杰伦"）
    if (list1.length == 1 && list2.length == 1) {
      final a = list1[0];
      final b = list2[0];
      if (a.length >= 2 && b.length >= 2 && (a.contains(b) || b.contains(a))) {
        return _FieldMatchLevel.high;
      }
    }

    if (list1.length == 1 &&
        list2.length > 1 &&
        list1[0].startsWith(list2[0])) {
      return _FieldMatchLevel.high;
    }

    if (list1.length == 1 &&
        list2.length > 1 &&
        list2[0].length > 3 &&
        list1[0].contains(list2[0])) {
      return _FieldMatchLevel.high;
    }

    if (list1.length == 1 &&
        list2.length > 1 &&
        list2[0].length > 1 &&
        list1[0].contains(list2[0])) {
      return _FieldMatchLevel.medium;
    }

    if (count == 1 && list1.length == 1 && list2.length >= 3) {
      return _FieldMatchLevel.medium;
    }

    if (count >= 2) {
      return _FieldMatchLevel.low;
    }

    return _FieldMatchLevel.noMatch;
  }

  // ---- 时长匹配（参考 DurationMatch.cs） ----

  static _FieldMatchLevel? _compareDuration(int? duration1, int? duration2) {
    if (duration1 == null ||
        duration2 == null ||
        duration1 <= 0 ||
        duration2 <= 0) {
      return null;
    }

    final diff = (duration1 - duration2).abs();
    if (diff == 0) return _FieldMatchLevel.perfect;
    if (diff < 300) return _FieldMatchLevel.veryHigh;
    if (diff < 700) return _FieldMatchLevel.high;
    if (diff < 1500) return _FieldMatchLevel.medium;
    if (diff < 3500) return _FieldMatchLevel.low;
    return _FieldMatchLevel.noMatch;
  }

  // ---- 对称式版本标签差异微调 ----
  // 只有候选带某类衍生标签、而用户本地曲目标题不带时才轻度扣分；
  // 如果用户的歌曲本身就是翻唱/Live/Sped Up，则不扣分。
  static double _versionTagDifferentialAdjustment(
    String targetTitle,
    String candidateTitle,
  ) {
    final targetLower = targetTitle.toLowerCase();
    final candLower = candidateTitle.toLowerCase();

    double adjustment = 0;

    bool candidateOnlyHas(List<String> tags) {
      final candHit = tags.any(candLower.contains);
      if (!candHit) return false;
      return !tags.any(targetLower.contains);
    }

    if (candidateOnlyHas(const ['片段', '铃声', '高潮版'])) {
      adjustment -= 4.0;
    }
    if (candidateOnlyHas(const [
      'sped up',
      'slowed',
      'remix',
      'dj版',
      'dj舞曲',
      '变速',
    ])) {
      adjustment -= 2.0;
    }
    if (candidateOnlyHas(const ['翻唱', '原唱', 'cover'])) {
      adjustment -= 1.5;
    }
    if (candidateOnlyHas(const ['伴奏', 'instrumental', '纯音乐', '钢琴版', '吉他版'])) {
      adjustment -= 1.5;
    }
    if (candidateOnlyHas(const ['live', '现场'])) {
      adjustment -= 1.0;
    }

    return adjustment;
  }

  static double _fieldScore(_FieldMatchLevel level) {
    switch (level) {
      case _FieldMatchLevel.perfect:
        return 7.0;
      case _FieldMatchLevel.veryHigh:
        return 6.0;
      case _FieldMatchLevel.high:
        return 5.0;
      case _FieldMatchLevel.medium:
        return 4.0;
      case _FieldMatchLevel.low:
        return 2.0;
      case _FieldMatchLevel.noMatch:
        return 0.0;
    }
  }

  static LyricMatchLevel _toMatchLevel(double totalScore) {
    if (totalScore > 21) return LyricMatchLevel.perfect;
    if (totalScore > 19) return LyricMatchLevel.veryHigh;
    if (totalScore > 17) return LyricMatchLevel.high;
    if (totalScore > 15) return LyricMatchLevel.prettyHigh;
    if (totalScore > 11) return LyricMatchLevel.medium;
    if (totalScore > 8) return LyricMatchLevel.low;
    if (totalScore > 3) return LyricMatchLevel.veryLow;
    return LyricMatchLevel.noMatch;
  }
}

class ParsedWord {
  final int startMs;
  final int endMs;

  final String text;

  const ParsedWord({
    required this.startMs,
    required this.endMs,
    required this.text,
  });

  @override
  String toString() => 'ParsedWord($startMs-$endMs, "$text")';
}

// 绑定到单行歌词的附加内容（翻译或音译/罗马音）
class ParsedSubLine {
  final String? language;
  final String text;
  final List<ParsedWord> words;
  final bool isWordTimed;

  const ParsedSubLine({
    this.language,
    required this.text,
    this.words = const [],
    this.isWordTimed = false,
  });

  bool get hasWordTimestamps => isWordTimed && words.isNotEmpty;

  @override
  String toString() =>
      'ParsedSubLine(lang=$language, wordTimed=$isWordTimed, "$text")';
}

class ParsedLine {
  final int startMs;
  final int endMs;

  final List<ParsedWord> words;

  // 为 null 时沿用 words.length > 1 的兼容判定
  final bool? wordTimed;

  // 演唱者标识
  final String? agentId;

  // 用于左右分栏排版
  final bool isDuet;

  // 段落名称（例如 Verse / Chorus）
  final String? songPart;

  // 直接归属到该行的翻译列表（可含多语言）
  final List<ParsedSubLine> translations;

  // 直接归属到该行的音译/罗马音列表（可含多语言与逐字时间）
  final List<ParsedSubLine> romanizations;

  // 归属到该行的背景人声子行（例如 TTML 的 ttm:role="x-bg"）
  final List<ParsedLine> backgroundVocals;

  const ParsedLine({
    required this.startMs,
    required this.endMs,
    required this.words,
    this.wordTimed,
    this.agentId,
    this.isDuet = false,
    this.songPart,
    this.translations = const [],
    this.romanizations = const [],
    this.backgroundVocals = const [],
  });

  // 该行是否有逐字时间戳
  bool get hasWordTimestamps =>
      wordTimed != null ? (wordTimed! && words.isNotEmpty) : words.length > 1;

  String get text => words.map((w) => w.text).join();

  @override
  String toString() => 'ParsedLine($startMs-$endMs, ${words.length} words)';
}

// 解析结果（包含原文、翻译、罗马音）
class ParsedLyrics {
  final Map<String, String> tags;

  final List<ParsedLine> lines;
  final List<ParsedLine> translationLines;
  final List<ParsedLine> romajiLines;

  // 歌曲创作者（例如 TTML <iTunesMetadata><songwriters><songwriter>）
  final List<String> songwriters;

  // 歌词作者 / 贡献者（例如 AMLL <amll:meta key="ttmlAuthorGithubLogin" / "ttmlAuthorGithub">）
  final List<String> lyricAuthors;

  const ParsedLyrics({
    this.tags = const {},
    required this.lines,
    this.translationLines = const [],
    this.romajiLines = const [],
    this.songwriters = const [],
    this.lyricAuthors = const [],
  });

  // 是否包含逐字时间戳
  bool get hasWordTimestamps => lines.any((l) => l.hasWordTimestamps);
}

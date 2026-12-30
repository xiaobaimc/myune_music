import 'dart:convert';

import 'parsed_models.dart';

class AwlrcParser {
  static final RegExp _awlrcTagRegExp = RegExp(r'\[awlrc:(.*?)\]');
  static final RegExp _lrcStampPrefixRegExp = RegExp(
    r'\[(\d{1,2}):(\d{2})[.:](\d{1,3})\]',
  );
  static final RegExp _lxWordRegExp = RegExp(r'<(\d+),(\d+)(?:,\d+)?>');
  static final RegExp _inlineTimeTagRegExp = RegExp(
    r'<\d{1,2}:\d{2}[.:]\d{1,3}>|\[\d{1,2}:\d{2}[.:]\d{1,3}\]|\(\d{1,2}:\d{2}[.:]\d{1,3}\)',
  );

  // 尝试解析 LRC 文本行中的 `[awlrc:...]` 标签
  ParsedLyrics? parse(List<String> lines) {
    final partsMap = <String, String>{};

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (!line.startsWith('[awlrc:')) continue;

      final match = _awlrcTagRegExp.firstMatch(line);
      if (match == null) continue;

      final content = match.group(1)!;
      for (final part in content.split(',')) {
        final colonIndex = part.indexOf(':');
        if (colonIndex <= 0) continue;
        final key = part.substring(0, colonIndex).trim();
        final value = part.substring(colonIndex + 1).trim();
        if (key.isNotEmpty && value.isNotEmpty) {
          partsMap[key] = value;
        }
      }
    }

    if (!partsMap.containsKey('awlrc') && !partsMap.containsKey('lrc')) {
      return null;
    }

    List<ParsedLine> origLines = const [];
    final rawAwlrc = _decodeBase64Field(partsMap['awlrc']);
    if (rawAwlrc != null) {
      origLines = _parseTimedLines(rawAwlrc, allowLxWords: true);
    }

    if (origLines.isEmpty) {
      final rawLrc = _decodeBase64Field(partsMap['lrc']);
      if (rawLrc != null) {
        origLines = _parseTimedLines(rawLrc, allowLxWords: false);
      }
    }

    if (origLines.isEmpty) {
      return null;
    }

    final rawTlrc = _decodeBase64Field(partsMap['tlrc']);
    final translationLines = rawTlrc != null
        ? _parseTimedLines(rawTlrc, allowLxWords: false)
        : const <ParsedLine>[];

    final rawRlrc = _decodeBase64Field(partsMap['rlrc']);
    final romajiLines = rawRlrc != null
        ? _parseTimedLines(rawRlrc, allowLxWords: true)
        : const <ParsedLine>[];

    return ParsedLyrics(
      lines: origLines,
      translationLines: translationLines,
      romajiLines: romajiLines,
    );
  }

  String? _decodeBase64Field(String? encoded) {
    if (encoded == null || encoded.isEmpty) return null;
    try {
      var decoded = utf8.decode(base64Decode(encoded));
      if (decoded.isNotEmpty && decoded.codeUnitAt(0) == 0xFEFF) {
        decoded = decoded.substring(1);
      }
      return decoded;
    } catch (_) {
      return null;
    }
  }

  List<ParsedLine> _parseTimedLines(
    String content, {
    required bool allowLxWords,
  }) {
    final result = <ParsedLine>[];

    for (final raw in content.split(RegExp(r'\r?\n'))) {
      final line = raw.trim();
      if (line.isEmpty) continue;

      final stamps = <int>[];
      int pos = 0;
      while (pos < line.length) {
        final match = _lrcStampPrefixRegExp.matchAsPrefix(line, pos);
        if (match == null) break;
        final minutes = int.parse(match.group(1)!);
        final seconds = int.parse(match.group(2)!);
        final ms = int.parse(match.group(3)!.padRight(3, '0').substring(0, 3));
        stamps.add(minutes * 60000 + seconds * 1000 + ms);
        pos = match.end;
      }

      if (stamps.isEmpty) continue;

      final body = line.substring(pos);
      if (_isDoubleSlashPlaceholder(body)) continue;

      final lxMatches = allowLxWords
          ? _lxWordRegExp.allMatches(body).toList()
          : const <RegExpMatch>[];

      for (final baseMs in stamps) {
        if (lxMatches.isNotEmpty) {
          final words = <ParsedWord>[];
          int maxEndMs = baseMs;

          for (int i = 0; i < lxMatches.length; i++) {
            final m = lxMatches[i];
            final relStart = int.parse(m.group(1)!);
            final durationMs = int.parse(m.group(2)!);
            final wordStart = baseMs + relStart;
            final wordEnd = wordStart + durationMs;
            final textStart = m.end;
            final textEnd = (i + 1 < lxMatches.length)
                ? lxMatches[i + 1].start
                : body.length;
            final wordText = body.substring(textStart, textEnd);
            if (wordEnd > maxEndMs) {
              maxEndMs = wordEnd;
            }
            words.add(
              ParsedWord(startMs: wordStart, endMs: wordEnd, text: wordText),
            );
          }

          final plain = words.map((w) => w.text).join().trim();
          if (plain.isEmpty || _isDoubleSlashPlaceholder(plain)) continue;

          result.add(
            ParsedLine(
              startMs: baseMs,
              endMs: maxEndMs,
              words: words,
              wordTimed: true,
            ),
          );
        } else {
          final cleaned = body.replaceAll(_inlineTimeTagRegExp, '').trim();
          if (cleaned.isEmpty || _isDoubleSlashPlaceholder(cleaned)) continue;

          result.add(
            ParsedLine(
              startMs: baseMs,
              endMs: baseMs,
              words: [
                ParsedWord(startMs: baseMs, endMs: baseMs, text: cleaned),
              ],
              wordTimed: false,
            ),
          );
        }
      }
    }

    // 按起始时间稳定排序
    final indexed = List.generate(
      result.length,
      (i) => (index: i, line: result[i]),
    );
    indexed.sort((a, b) {
      final cmp = a.line.startMs.compareTo(b.line.startMs);
      return cmp != 0 ? cmp : a.index.compareTo(b.index);
    });
    return [for (final item in indexed) item.line];
  }

  static bool _isDoubleSlashPlaceholder(String raw) {
    final trimmed = raw.trim();
    return trimmed == '//' || trimmed.replaceAll(RegExp(r'\s+'), '') == '//';
  }
}

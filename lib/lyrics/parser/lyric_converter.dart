import '../../page/playlist/playlist_models.dart';
import '../lyric_display_models.dart';
import 'parsed_models.dart';

class LyricConverter {
  // 罗马音与原文行按时间戳匹配时允许的最大偏差
  static const int _romajiToleranceMs = 100;

  // 提取歌词创作者与歌词作者元信息（主要用于 TTML 尾部展示）
  static LyricCredits extractCredits(ParsedLyrics parsed) {
    final songwriters = <String>[];
    for (final raw in parsed.songwriters) {
      final name = raw.trim();
      if (name.isNotEmpty && !songwriters.contains(name)) {
        songwriters.add(name);
      }
    }

    final lyricAuthors = <String>[];
    for (final raw in parsed.lyricAuthors) {
      final name = raw.trim();
      if (name.isNotEmpty && !lyricAuthors.contains(name)) {
        lyricAuthors.add(name);
      }
    }

    if (songwriters.isEmpty && lyricAuthors.isEmpty) {
      return const LyricCredits();
    }
    return LyricCredits(
      songwriters: List<String>.unmodifiable(songwriters),
      lyricAuthors: List<String>.unmodifiable(lyricAuthors),
    );
  }

  static List<LyricLine> convert(
    ParsedLyrics parsed, {
    List<String>? preferredLanguages,
    bool includeAllLanguages = false,
  }) {
    final lines = <LyricLine>[];
    final effectivePreferredLanguages =
        preferredLanguages ?? kDefaultPreferredTranslationLanguages;
    final primarySongLanguage = parsed.tags['lang']?.trim();

    // 预处理有效的翻译行列表（过滤 '//' 及空文本）
    final validTranslations = <ParsedLine>[];
    for (final tl in parsed.translationLines) {
      if (_isValidSubText(tl.text)) {
        validTranslations.add(tl);
      }
    }

    final usedTranslationIndices = <int>{};

    // 预处理有效的罗马音行（逐字、行级都可能出现，统一过滤 '//' 及空文本）
    final validRomaji = <ParsedLine>[];
    for (final rl in parsed.romajiLines) {
      if (_isValidSubText(rl.text)) {
        validRomaji.add(rl);
      }
    }

    final usedRomajiIndices = <int>{};

    for (var i = 0; i < parsed.lines.length; i++) {
      final parsedLine = parsed.lines[i];
      final texts = <String>[];
      final textRoles = <LyricTextRole>[];
      final textLanguages = <String?>[];
      final tokensList = <List<LyricToken>>[];
      final karaokeTextIndices = <int>[];

      // 1. 原文文本
      final origText = parsedLine.text.trim();
      if (origText.isNotEmpty) {
        if (parsedLine.hasWordTimestamps) {
          final tokens = _buildTokensWithPauses(parsedLine.words);
          if (tokens.isNotEmpty) {
            karaokeTextIndices.add(texts.length);
            texts.add(origText);
            textRoles.add(LyricTextRole.original);
            textLanguages.add(primarySongLanguage);
            tokensList.add(tokens);
          } else {
            texts.add(origText);
            textRoles.add(LyricTextRole.original);
            textLanguages.add(primarySongLanguage);
          }
        } else {
          texts.add(origText);
          textRoles.add(LyricTextRole.original);
          textLanguages.add(primarySongLanguage);
        }
      }

      // 2. 翻译文本：优先使用直接绑定到该行的翻译（如 TTML），否则按时间戳匹配
      final inlineTranslations = _selectTranslationSubLines(
        parsedLine.translations,
        effectivePreferredLanguages,
        includeAll: includeAllLanguages,
      );
      if (inlineTranslations.isNotEmpty) {
        for (final trans in inlineTranslations) {
          final transText = trans.text.trim();
          if (transText.isEmpty) continue;
          // 翻译行不加入 tokensList，也不加入 karaokeTextIndices
          texts.add(transText);
          textRoles.add(LyricTextRole.translation);
          textLanguages.add(trans.language?.trim());
        }
      } else {
        String? matchedTransText;
        // 2.1 如果 translationLines 与 lines 行数相同且同索引时间戳误差 <= 20ms（同源结构对齐，如酷狗 KRC）
        if (parsed.translationLines.length == parsed.lines.length &&
            i < parsed.translationLines.length) {
          final candidate = parsed.translationLines[i];
          if ((candidate.startMs - parsedLine.startMs).abs() <= 20 &&
              _isValidSubText(candidate.text)) {
            matchedTransText = candidate.text.trim();
          }
        }

        // 2.2 否则在有效翻译列表中寻找时间戳误差 <= 20ms 的最近行（网易云、QQ音乐、AWLRC 等独立 LRC）
        if (matchedTransText == null && validTranslations.isNotEmpty) {
          var bestIdx = -1;
          var minDiff = 21;

          for (var j = 0; j < validTranslations.length; j++) {
            if (usedTranslationIndices.contains(j)) continue;
            final diff = (validTranslations[j].startMs - parsedLine.startMs)
                .abs();
            if (diff < minDiff) {
              minDiff = diff;
              bestIdx = j;
            }
          }

          if (bestIdx >= 0) {
            usedTranslationIndices.add(bestIdx);
            matchedTransText = validTranslations[bestIdx].text.trim();
          }
        }

        if (matchedTransText != null && matchedTransText.isNotEmpty) {
          texts.add(matchedTransText);
          textRoles.add(LyricTextRole.translation);
          textLanguages.add(null);
        }
      }

      // 3. 注音 / 罗马音（排在翻译之后）：优先使用直接绑定到该行的音译（如 TTML）
      final inlinePhonetics = _selectPhoneticSubLines(
        parsedLine.romanizations,
        primarySongLanguage: primarySongLanguage,
        includeAll: includeAllLanguages,
      );
      if (inlinePhonetics.isNotEmpty) {
        for (final romaji in inlinePhonetics) {
          _appendPhoneticSubLine(
            romaji,
            texts: texts,
            textRoles: textRoles,
            textLanguages: textLanguages,
            tokensList: tokensList,
            karaokeTextIndices: karaokeTextIndices,
          );
        }
      } else if (validRomaji.isNotEmpty) {
        // 与原文行的对应关系按时间戳就近匹配（不用下标，避免行数不一致时错行）
        var bestRomajiIdx = -1;
        var minRomajiDiff = _romajiToleranceMs + 1;

        for (var j = 0; j < validRomaji.length; j++) {
          if (usedRomajiIndices.contains(j)) continue;
          final diff = (validRomaji[j].startMs - parsedLine.startMs).abs();
          if (diff < minRomajiDiff) {
            minRomajiDiff = diff;
            bestRomajiIdx = j;
          }
        }

        if (bestRomajiIdx >= 0) {
          usedRomajiIndices.add(bestRomajiIdx);
          final romajiLine = validRomaji[bestRomajiIdx];
          final romajiText = romajiLine.text.trim();

          if (romajiLine.hasWordTimestamps) {
            final romaTokens = _buildTokensWithPauses(romajiLine.words);
            if (romaTokens.isNotEmpty && romajiText.isNotEmpty) {
              karaokeTextIndices.add(texts.length);
              texts.add(romajiText);
              textRoles.add(LyricTextRole.phonetic);
              textLanguages.add(null);
              tokensList.add(romaTokens);
            } else if (romajiText.isNotEmpty) {
              texts.add(romajiText);
              textRoles.add(LyricTextRole.phonetic);
              textLanguages.add(null);
            }
          } else if (romajiText.isNotEmpty) {
            texts.add(romajiText);
            textRoles.add(LyricTextRole.phonetic);
            textLanguages.add(null);
          }
        }
      }

      // 4. 转换挂载的背景人声子行
      final backgroundVocals = <LyricLine>[];
      for (final bg in parsedLine.backgroundVocals) {
        final bgLine = _convertBackgroundLine(
          bg,
          effectivePreferredLanguages,
          primarySongLanguage: primarySongLanguage,
          includeAllLanguages: includeAllLanguages,
        );
        if (bgLine != null) {
          backgroundVocals.add(bgLine);
        }
      }

      if (texts.isEmpty && tokensList.isEmpty && backgroundVocals.isEmpty) {
        continue;
      }

      lines.add(
        LyricLine(
          timestamp: Duration(milliseconds: parsedLine.startMs),
          endTime: parsedLine.endMs > parsedLine.startMs
              ? Duration(milliseconds: parsedLine.endMs)
              : null,
          texts: texts,
          textRoles: textRoles,
          textLanguages: textLanguages,
          tokens: tokensList.isNotEmpty ? tokensList : null,
          karaokeTextIndices: karaokeTextIndices.isNotEmpty
              ? karaokeTextIndices
              : null,
          isDuet: parsedLine.isDuet,
          backgroundVocals: backgroundVocals,
        ),
      );
    }

    return lines;
  }

  static void _appendPhoneticSubLine(
    ParsedSubLine romaji, {
    required List<String> texts,
    required List<LyricTextRole> textRoles,
    required List<String?> textLanguages,
    required List<List<LyricToken>> tokensList,
    required List<int> karaokeTextIndices,
  }) {
    final romajiText = romaji.text.trim();
    if (romajiText.isEmpty) return;

    final lang = romaji.language?.trim();
    if (romaji.hasWordTimestamps) {
      final romaTokens = _buildTokensWithPauses(romaji.words);
      if (romaTokens.isNotEmpty) {
        karaokeTextIndices.add(texts.length);
        texts.add(romajiText);
        textRoles.add(LyricTextRole.phonetic);
        textLanguages.add(lang);
        tokensList.add(romaTokens);
        return;
      }
    }

    texts.add(romajiText);
    textRoles.add(LyricTextRole.phonetic);
    textLanguages.add(lang);
  }

  static LyricLine? _convertBackgroundLine(
    ParsedLine bg,
    List<String> preferredLanguages, {
    String? primarySongLanguage,
    required bool includeAllLanguages,
  }) {
    final texts = <String>[];
    final textRoles = <LyricTextRole>[];
    final textLanguages = <String?>[];
    final tokensList = <List<LyricToken>>[];
    final karaokeTextIndices = <int>[];

    final bgText = bg.text.trim();
    if (bgText.isNotEmpty) {
      if (bg.hasWordTimestamps) {
        final tokens = _buildTokensWithPauses(bg.words);
        if (tokens.isNotEmpty) {
          karaokeTextIndices.add(texts.length);
          texts.add(bgText);
          textRoles.add(LyricTextRole.original);
          textLanguages.add(primarySongLanguage);
          tokensList.add(tokens);
        } else {
          texts.add(bgText);
          textRoles.add(LyricTextRole.original);
          textLanguages.add(primarySongLanguage);
        }
      } else {
        texts.add(bgText);
        textRoles.add(LyricTextRole.original);
        textLanguages.add(primarySongLanguage);
      }
    }

    final translations = _selectTranslationSubLines(
      bg.translations,
      preferredLanguages,
      includeAll: includeAllLanguages,
    );
    for (final trans in translations) {
      final transText = trans.text.trim();
      if (transText.isEmpty) continue;
      texts.add(transText);
      textRoles.add(LyricTextRole.translation);
      textLanguages.add(trans.language?.trim());
    }

    final phonetics = _selectPhoneticSubLines(
      bg.romanizations,
      primarySongLanguage: primarySongLanguage,
      includeAll: includeAllLanguages,
    );
    for (final romaji in phonetics) {
      _appendPhoneticSubLine(
        romaji,
        texts: texts,
        textRoles: textRoles,
        textLanguages: textLanguages,
        tokensList: tokensList,
        karaokeTextIndices: karaokeTextIndices,
      );
    }

    if (texts.isEmpty && tokensList.isEmpty) return null;

    return LyricLine(
      timestamp: Duration(milliseconds: bg.startMs),
      endTime: bg.endMs > bg.startMs ? Duration(milliseconds: bg.endMs) : null,
      texts: texts,
      textRoles: textRoles,
      textLanguages: textLanguages,
      tokens: tokensList.isNotEmpty ? tokensList : null,
      karaokeTextIndices: karaokeTextIndices.isNotEmpty
          ? karaokeTextIndices
          : null,
      isDuet: bg.isDuet,
    );
  }

  static bool _isValidSubText(String raw) {
    final t = raw.trim();
    return t.isNotEmpty &&
        t != '//' &&
        t.replaceAll(RegExp(r'\s+'), '') != '//';
  }

  // 按语言偏好挑选或排序翻译子行；优选条目排在最前
  static List<ParsedSubLine> _selectTranslationSubLines(
    List<ParsedSubLine> candidates,
    List<String> preferredLanguages, {
    required bool includeAll,
  }) {
    final valid = candidates.where((c) => _isValidSubText(c.text)).toList();
    if (valid.isEmpty) return const [];
    if (valid.length == 1) return valid;

    int bestIdx = 0;
    int bestScore = -1;
    if (preferredLanguages.isNotEmpty) {
      for (var i = 0; i < valid.length; i++) {
        final lang = valid[i].language?.trim();
        if (lang == null || lang.isEmpty) continue;
        final score = scoreTranslationLanguageMatch(lang, preferredLanguages);
        if (score > bestScore) {
          bestScore = score;
          bestIdx = i;
        }
      }
    }

    if (!includeAll) {
      return [valid[bestIdx]];
    }

    final ordered = <ParsedSubLine>[valid[bestIdx]];
    for (var i = 0; i < valid.length; i++) {
      if (i != bestIdx) {
        ordered.add(valid[i]);
      }
    }
    return ordered;
  }

  // 按歌曲主语种挑选或排序注音/罗马音子行；优选条目排在最前
  static List<ParsedSubLine> _selectPhoneticSubLines(
    List<ParsedSubLine> candidates, {
    String? primarySongLanguage,
    required bool includeAll,
  }) {
    final valid = candidates.where((c) => _isValidSubText(c.text)).toList();
    if (valid.isEmpty) return const [];
    if (valid.length == 1) return valid;

    int bestIdx = 0;
    int bestScore = -1;
    for (var i = 0; i < valid.length; i++) {
      final lang = valid[i].language?.trim();
      if (lang == null || lang.isEmpty) continue;
      final score = scorePhoneticLanguageMatch(
        lang,
        primarySongLanguage: primarySongLanguage,
      );
      if (score > bestScore) {
        bestScore = score;
        bestIdx = i;
      }
    }

    if (!includeAll) {
      return [valid[bestIdx]];
    }

    final ordered = <ParsedSubLine>[valid[bestIdx]];
    for (var i = 0; i < valid.length; i++) {
      if (i != bestIdx) {
        ordered.add(valid[i]);
      }
    }
    return ordered;
  }

  static List<LyricToken> _buildTokensWithPauses(List<ParsedWord> words) {
    final tokens = <LyricToken>[];

    for (var i = 0; i < words.length; i++) {
      final word = words[i];

      // 跳过空文本的 word（但保留后续停顿检测）
      if (word.text.isNotEmpty) {
        tokens.add(
          LyricToken(
            text: word.text,
            start: Duration(milliseconds: word.startMs),
            end: Duration(milliseconds: word.endMs),
          ),
        );
      }

      // 检查与下一个 word 之间是否有时间间隙
      if (i + 1 < words.length) {
        final nextWord = words[i + 1];
        if (word.endMs < nextWord.startMs) {
          tokens.add(
            LyricToken(
              // 空文本停顿占位（不使用 \u200B，避免 Unicode 断行规范在拆音节词内部折行）
              text: '',
              start: Duration(milliseconds: word.endMs),
              end: Duration(milliseconds: nextWord.startMs),
            ),
          );
        }
      }
    }

    return tokens;
  }
}

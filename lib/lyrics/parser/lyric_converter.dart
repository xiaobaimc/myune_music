import 'dart:ui' show PlatformDispatcher;

import '../../page/playlist/playlist_models.dart';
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
  }) {
    final lines = <LyricLine>[];
    final effectivePreferredLanguages =
        preferredLanguages ?? _defaultPreferredLanguages();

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
      final tokensList = <List<LyricToken>>[];
      final karaokeTextIndices = <int>[];

      // 原文纯文本
      final origText = parsedLine.text.trim();
      if (origText.isNotEmpty) {
        if (parsedLine.hasWordTimestamps) {
          // 有逐字时间戳：加入 tokens，记录在 texts 中的下标
          final tokens = _buildTokensWithPauses(parsedLine.words);
          if (tokens.isNotEmpty) {
            karaokeTextIndices.add(texts.length); // 记录原文将在 texts 中的位置
            texts.add(origText);
            tokensList.add(tokens);
          } else {
            texts.add(origText);
          }
        } else {
          texts.add(origText);
        }
      }

      // 翻译文本：优先使用直接绑定到该行的翻译（如 TTML），否则按时间戳匹配
      String? matchedTransText;
      final inlineTranslation = _selectPreferredSubLine(
        parsedLine.translations,
        effectivePreferredLanguages,
      );
      if (inlineTranslation != null) {
        matchedTransText = inlineTranslation.text.trim();
      } else {
        // 1. 如果 translationLines 与 lines 行数相同且同索引时间戳误差 <= 20ms（同源结构对齐，如酷狗 KRC）
        if (parsed.translationLines.length == parsed.lines.length &&
            i < parsed.translationLines.length) {
          final candidate = parsed.translationLines[i];
          if ((candidate.startMs - parsedLine.startMs).abs() <= 20 &&
              _isValidSubText(candidate.text)) {
            matchedTransText = candidate.text.trim();
          }
        }

        // 2. 否则在有效翻译列表中寻找时间戳误差 <= 20ms 的最近行（网易云、QQ音乐等独立 LRC）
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
      }

      if (matchedTransText != null && matchedTransText.isNotEmpty) {
        // 翻译行不加入 tokensList，也不加入 karaokeTextIndices
        texts.add(matchedTransText);
      }

      // 3. 罗马音（排在翻译之后）：优先使用直接绑定到该行的音译（如 TTML）
      final inlineRomaji = _selectPreferredSubLine(
        parsedLine.romanizations,
        effectivePreferredLanguages,
      );
      if (inlineRomaji != null) {
        final romajiText = inlineRomaji.text.trim();
        if (inlineRomaji.hasWordTimestamps) {
          final romaTokens = _buildTokensWithPauses(inlineRomaji.words);
          if (romaTokens.isNotEmpty && romajiText.isNotEmpty) {
            karaokeTextIndices.add(texts.length);
            texts.add(romajiText);
            tokensList.add(romaTokens);
          } else if (romajiText.isNotEmpty) {
            texts.add(romajiText);
          }
        } else if (romajiText.isNotEmpty) {
          texts.add(romajiText);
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
              karaokeTextIndices.add(texts.length); // 记录罗马音将在 texts 中的位置
              texts.add(romajiText);
              tokensList.add(romaTokens);
            }
          } else if (romajiText.isNotEmpty) {
            // 行级罗马音：普通文本行
            texts.add(romajiText);
          }
        }
      }

      // 转换挂载的背景人声子行
      final backgroundVocals = <LyricLine>[];
      for (final bg in parsedLine.backgroundVocals) {
        final bgLine = _convertBackgroundLine(bg, effectivePreferredLanguages);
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

  static LyricLine? _convertBackgroundLine(
    ParsedLine bg,
    List<String> preferredLanguages,
  ) {
    final texts = <String>[];
    final tokensList = <List<LyricToken>>[];
    final karaokeTextIndices = <int>[];

    final bgText = bg.text.trim();
    if (bgText.isNotEmpty) {
      if (bg.hasWordTimestamps) {
        final tokens = _buildTokensWithPauses(bg.words);
        if (tokens.isNotEmpty) {
          karaokeTextIndices.add(texts.length);
          texts.add(bgText);
          tokensList.add(tokens);
        } else {
          texts.add(bgText);
        }
      } else {
        texts.add(bgText);
      }
    }

    final trans = _selectPreferredSubLine(bg.translations, preferredLanguages);
    if (trans != null && trans.text.trim().isNotEmpty) {
      texts.add(trans.text.trim());
    }

    final romaji = _selectPreferredSubLine(
      bg.romanizations,
      preferredLanguages,
    );
    if (romaji != null && romaji.text.trim().isNotEmpty) {
      final romajiText = romaji.text.trim();
      if (romaji.hasWordTimestamps) {
        final romaTokens = _buildTokensWithPauses(romaji.words);
        if (romaTokens.isNotEmpty) {
          karaokeTextIndices.add(texts.length);
          texts.add(romajiText);
          tokensList.add(romaTokens);
        } else {
          texts.add(romajiText);
        }
      } else {
        texts.add(romajiText);
      }
    }

    if (texts.isEmpty && tokensList.isEmpty) return null;

    return LyricLine(
      timestamp: Duration(milliseconds: bg.startMs),
      endTime: bg.endMs > bg.startMs ? Duration(milliseconds: bg.endMs) : null,
      texts: texts,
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

  static List<String> _defaultPreferredLanguages() {
    try {
      final locale = PlatformDispatcher.instance.locale;
      final tags = <String>[];
      final full = locale.toLanguageTag();
      if (full.isNotEmpty) tags.add(full);
      final lang = locale.languageCode;
      final script = locale.scriptCode;
      final country = locale.countryCode;
      if (lang.isNotEmpty) {
        if (script != null && script.isNotEmpty) {
          tags.add('$lang-$script');
        }
        if (country != null && country.isNotEmpty) {
          tags.add('$lang-$country');
        }
        if (lang.toLowerCase() == 'zh') {
          final isTraditional =
              script?.toLowerCase() == 'hant' ||
              country?.toUpperCase() == 'TW' ||
              country?.toUpperCase() == 'HK' ||
              country?.toUpperCase() == 'MO';
          tags.add(isTraditional ? 'zh-Hant' : 'zh-Hans');
        }
        tags.add(lang);
      }
      return tags;
    } catch (_) {
      return const ['zh-Hans', 'zh-CN', 'zh'];
    }
  }

  /// 按 BCP-47 语言标签偏好择优选取一条有效的翻译或音译；未命中时退回第一条有效项。
  static ParsedSubLine? _selectPreferredSubLine(
    List<ParsedSubLine> candidates,
    List<String> preferredLanguages,
  ) {
    final valid = candidates.where((c) => _isValidSubText(c.text)).toList();
    if (valid.isEmpty) return null;
    if (valid.length == 1 || preferredLanguages.isEmpty) return valid.first;

    int bestScore = -1;
    ParsedSubLine best = valid.first;

    for (final candidate in valid) {
      final lang = candidate.language?.trim();
      if (lang == null || lang.isEmpty) continue;
      final score = _scoreLanguageMatch(lang, preferredLanguages);
      if (score > bestScore) {
        bestScore = score;
        best = candidate;
      }
    }
    return best;
  }

  static int _scoreLanguageMatch(
    String candidateTag,
    List<String> preferredTags,
  ) {
    final candNorm = _normalizeLangTag(candidateTag);
    final candParts = candNorm.split('-');
    final candLang = candParts.first;

    int bestScore = 0;
    for (var i = 0; i < preferredTags.length; i++) {
      final prefNorm = _normalizeLangTag(preferredTags[i]);
      if (prefNorm.isEmpty) continue;
      final priorityBonus = (preferredTags.length - i) * 2;

      if (candNorm == prefNorm) {
        final score = 1000 + priorityBonus;
        if (score > bestScore) bestScore = score;
        continue;
      }

      // 前缀匹配（如 zh-hans-cn 匹配 zh-hans，zh-cn 匹配 zh）
      if (candNorm.startsWith('$prefNorm-') ||
          prefNorm.startsWith('$candNorm-')) {
        final score = 500 + priorityBonus;
        if (score > bestScore) bestScore = score;
        continue;
      }

      // 主语言一致（如 zh-tw 与 zh-cn），简繁倾向次之
      final prefParts = prefNorm.split('-');
      if (candLang == prefParts.first) {
        final score = 200 + priorityBonus;
        if (score > bestScore) bestScore = score;
      }
    }

    return bestScore;
  }

  static String _normalizeLangTag(String tag) {
    return tag.trim().toLowerCase().replaceAll('_', '-');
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

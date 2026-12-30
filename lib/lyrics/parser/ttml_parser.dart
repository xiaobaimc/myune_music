import 'package:xml/xml.dart';

import 'parsed_models.dart';

class TtmlParser {
  static const List<String> _itunesNamespaces = [
    'http://music.apple.com/lyric-ttml-internal',
    'http://itunes.apple.com/lyric-ttml-extensions',
  ];
  static const List<String> _ttmNamespaces = [
    'http://www.w3.org/ns/ttml#metadata',
  ];
  static const List<String> _ttsNamespaces = [
    'http://www.w3.org/ns/ttml#styling',
  ];
  static const List<String> _xmlNamespaces = [
    'http://www.w3.org/XML/1998/namespace',
  ];

  // 微小时间交叠阈值：小于等于该值的交叠视为打轴误差并截断，大于视为真实重叠对唱
  static const int _minorOverlapThresholdMs = 120;

  static final RegExp _offsetTimePattern = RegExp(
    r'^(\d+(?:[.,]\d+)?)(ms|h|m|s)$',
    caseSensitive: false,
  );
  static final RegExp _clockTimePattern = RegExp(
    r'^(?:(?:(\d+):)?(\d+):)?(\d+(?:[.,]\d+)?)$',
  );
  static final RegExp _whitespaceRunPattern = RegExp(r'\s+');
  static final RegExp _leadingOpenParenPattern = RegExp(r'^[\s(（]+');
  static final RegExp _trailingCloseParenPattern = RegExp(r'[\s)）]+$');

  ParsedLyrics parse(String content) {
    final normalizedInput = _stripBom(content).trim();
    if (normalizedInput.isEmpty || !normalizedInput.startsWith('<')) {
      return const ParsedLyrics(lines: []);
    }

    final XmlDocument document;
    try {
      document = XmlDocument.parse(normalizedInput);
    } on XmlException {
      return const ParsedLyrics(lines: []);
    }

    final root = document.rootElement;
    if (root.name.local.toLowerCase() != 'tt') {
      return const ParsedLyrics(lines: []);
    }

    final tags = <String, String>{};
    final rootLang = _getAttr(root, 'lang', namespaces: _xmlNamespaces);
    if (rootLang != null && rootLang.trim().isNotEmpty) {
      tags['lang'] = rootLang.trim();
    }

    final timingAttr = _getAttr(
      root,
      'timing',
      namespaces: _itunesNamespaces,
    )?.trim().toLowerCase();
    final bool forceLineTiming = timingAttr == 'line';
    final bool preferWordTiming = timingAttr == 'word';

    final agents = <String, _AgentInfo>{};
    final sidecars = <String, _LineSidecar>{};
    final songwriters = <String>[];
    final lyricAuthors = <String>[];

    final head = _firstChildByLocalName(root, 'head');
    if (head != null) {
      _parseHead(
        head,
        tags: tags,
        agents: agents,
        sidecars: sidecars,
        songwriters: songwriters,
        lyricAuthors: lyricAuthors,
      );
    }

    final frozenSongwriters = List<String>.unmodifiable(songwriters);
    final frozenLyricAuthors = List<String>.unmodifiable(lyricAuthors);

    final body = _firstChildByLocalName(root, 'body');
    if (body == null) {
      return ParsedLyrics(
        tags: tags,
        lines: const [],
        songwriters: frozenSongwriters,
        lyricAuthors: frozenLyricAuthors,
      );
    }

    final rawEntries = <_RawLineEntry>[];
    _collectBodyParagraphs(
      body,
      currentSongPart: null,
      forceLineTiming: forceLineTiming,
      preferWordTiming: preferWordTiming,
      sidecars: sidecars,
      out: rawEntries,
    );

    if (rawEntries.isEmpty) {
      return ParsedLyrics(
        tags: tags,
        lines: const [],
        songwriters: frozenSongwriters,
        lyricAuthors: frozenLyricAuthors,
      );
    }

    // 分配对唱左右声部标记
    final resolvedLines = _assignDuetFlags(rawEntries, agents);

    // 按起始时间稳定排序
    final indexed = List.generate(
      resolvedLines.length,
      (i) => (index: i, line: resolvedLines[i]),
    );
    indexed.sort((a, b) {
      final cmp = a.line.startMs.compareTo(b.line.startMs);
      return cmp != 0 ? cmp : a.index.compareTo(b.index);
    });
    final sortedLines = [for (final item in indexed) item.line];

    // 清理相邻行的微小边界误差交叠，保留真实对唱重叠
    final cleanedLines = _trimMinorOverlaps(sortedLines);

    return ParsedLyrics(
      tags: tags,
      lines: cleanedLines,
      songwriters: frozenSongwriters,
      lyricAuthors: frozenLyricAuthors,
    );
  }

  static int? parseTimeMs(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // 偏移时间格式：12.345s / 500ms / 1.5m / 0.1h
    final offsetMatch = _offsetTimePattern.firstMatch(trimmed);
    if (offsetMatch != null) {
      final value = double.tryParse(offsetMatch.group(1)!.replaceAll(',', '.'));
      if (value == null || !value.isFinite) return null;
      final unit = offsetMatch.group(2)!.toLowerCase();
      final double ms = switch (unit) {
        'ms' => value,
        's' => value * 1000.0,
        'm' => value * 60.0 * 1000.0,
        'h' => value * 3600.0 * 1000.0,
        _ => 0.0,
      };
      return ms < 0 ? 0 : ms.round();
    }

    // 时钟时间格式：HH:MM:SS.fff / MM:SS.fff / SS.fff
    final clockMatch = _clockTimePattern.firstMatch(trimmed);
    if (clockMatch != null) {
      final g1 = clockMatch.group(1);
      final g2 = clockMatch.group(2);
      final g3 = clockMatch.group(3)!;

      final seconds = double.tryParse(g3.replaceAll(',', '.'));
      if (seconds == null || !seconds.isFinite) return null;

      int hours = 0;
      int minutes = 0;
      if (g1 != null && g2 != null) {
        hours = int.tryParse(g1) ?? 0;
        minutes = int.tryParse(g2) ?? 0;
      } else if (g2 != null) {
        minutes = int.tryParse(g2) ?? 0;
      }

      final totalMs =
          ((hours * 3600 + minutes * 60) * 1000.0 + seconds * 1000.0).round();
      return totalMs < 0 ? 0 : totalMs;
    }

    return null;
  }

  void _parseHead(
    XmlElement head, {
    required Map<String, String> tags,
    required Map<String, _AgentInfo> agents,
    required Map<String, _LineSidecar> sidecars,
    required List<String> songwriters,
    required List<String> lyricAuthors,
  }) {
    final multiValues = <String, List<String>>{};
    final authorLogins = <String>[];
    final authorIds = <String>[];

    for (final element in head.descendants.whereType<XmlElement>()) {
      final local = element.name.local;

      if (local == 'title') {
        final title = element.innerText.trim();
        if (title.isNotEmpty) {
          tags['title'] = title;
        }
      } else if (local == 'agent') {
        final id = _getAttr(element, 'id', namespaces: _xmlNamespaces)?.trim();
        if (id != null && id.isNotEmpty) {
          final type = _getAttr(element, 'type')?.trim().toLowerCase();
          final nameEl = _firstChildByLocalName(element, 'name');
          final name = nameEl?.innerText.trim();
          agents[id] = _AgentInfo(id: id, type: type, name: name);
        }
      } else if (local == 'meta') {
        final key = _getAttr(element, 'key')?.trim();
        final value = _getAttr(element, 'value')?.trim();
        if (key != null &&
            key.isNotEmpty &&
            value != null &&
            value.isNotEmpty) {
          final list = multiValues.putIfAbsent(key, () => <String>[]);
          if (!list.contains(value)) {
            list.add(value);
          }
          final lowerKey = key.toLowerCase();
          if (lowerKey == 'ttmlauthorgithublogin') {
            if (!authorLogins.contains(value)) {
              authorLogins.add(value);
            }
          } else if (lowerKey == 'ttmlauthorgithub') {
            if (!authorIds.contains(value)) {
              authorIds.add(value);
            }
          }
        }
      } else if (local == 'iTunesMetadata') {
        _parseItunesMetadata(element, sidecars, songwriters);
      }
    }

    for (final entry in multiValues.entries) {
      tags[entry.key] = entry.value.join(' / ');
    }
    if (songwriters.isNotEmpty) {
      tags['songwriters'] = songwriters.join(' / ');
    }
    // 优先展示 GitHub 用户名；缺失用户名时退回 GitHub 数字 ID
    if (authorLogins.isNotEmpty) {
      lyricAuthors.addAll(authorLogins);
    } else if (authorIds.isNotEmpty) {
      for (final id in authorIds) {
        lyricAuthors.add('GitHub #$id');
      }
    }
  }

  void _parseItunesMetadata(
    XmlElement metaRoot,
    Map<String, _LineSidecar> sidecars,
    List<String> songwriters,
  ) {
    for (final child in metaRoot.childElements) {
      final section = child.name.local;
      if (section == 'songwriters') {
        for (final writerEl in child.childElements) {
          if (writerEl.name.local != 'songwriter') continue;
          final name = _normalizeInlineWhitespace(writerEl.innerText).trim();
          if (name.isNotEmpty && !songwriters.contains(name)) {
            songwriters.add(name);
          }
        }
      } else if (section == 'translations') {
        for (final transEl in child.childElements) {
          if (transEl.name.local != 'translation') continue;
          final lang = _getAttr(
            transEl,
            'lang',
            namespaces: _xmlNamespaces,
          )?.trim();
          _parseSidecarTexts(
            transEl,
            language: lang,
            isTranslation: true,
            sidecars: sidecars,
          );
        }
      } else if (section == 'transliterations') {
        for (final translitEl in child.childElements) {
          if (translitEl.name.local != 'transliteration') continue;
          final lang = _getAttr(
            translitEl,
            'lang',
            namespaces: _xmlNamespaces,
          )?.trim();
          _parseSidecarTexts(
            translitEl,
            language: lang,
            isTranslation: false,
            sidecars: sidecars,
          );
        }
      }
    }
  }

  void _parseSidecarTexts(
    XmlElement container, {
    required String? language,
    required bool isTranslation,
    required Map<String, _LineSidecar> sidecars,
  }) {
    for (final textEl in container.childElements) {
      if (textEl.name.local != 'text') continue;
      final lineKey = _getAttr(textEl, 'for')?.trim();
      if (lineKey == null || lineKey.isEmpty) continue;

      final block = _parseContentBlock(
        textEl,
        allowBg: true,
        allowSubRoles: false,
        allowTimedWords: true,
      );

      final entry = sidecars.putIfAbsent(lineKey, _LineSidecar.new);

      final mainText = block.plainText.trim();
      if (mainText.isNotEmpty) {
        final hasTimedWords = block.words.isNotEmpty;
        final subLine = ParsedSubLine(
          language: language,
          text: mainText,
          words: hasTimedWords ? block.words : const [],
          isWordTimed: hasTimedWords,
        );
        if (isTranslation) {
          _addUniqueSubLine(entry.translations, subLine);
        } else {
          _addUniqueSubLine(entry.romanizations, subLine);
        }
      }

      // 侧车 <text> 内嵌套的 <span ttm:role="x-bg"> 归属到主行的背景人声
      for (final bg in block.backgroundBlocks) {
        final bgText = bg.plainText.trim();
        if (bgText.isEmpty) continue;
        final hasTimedWords = bg.words.isNotEmpty;
        final bgSub = ParsedSubLine(
          language: language,
          text: bgText,
          words: hasTimedWords ? bg.words : const [],
          isWordTimed: hasTimedWords,
        );
        if (isTranslation) {
          _addUniqueSubLine(entry.bgTranslations, bgSub);
        } else {
          _addUniqueSubLine(entry.bgRomanizations, bgSub);
        }
      }
    }
  }

  void _collectBodyParagraphs(
    XmlElement container, {
    required String? currentSongPart,
    required bool forceLineTiming,
    required bool preferWordTiming,
    required Map<String, _LineSidecar> sidecars,
    required List<_RawLineEntry> out,
  }) {
    for (final child in container.childElements) {
      final local = child.name.local;
      if (local == 'div') {
        final divPart =
            _getAttr(child, 'song-part', namespaces: _itunesNamespaces) ??
            _getAttr(child, 'songPart', namespaces: _itunesNamespaces);
        _collectBodyParagraphs(
          child,
          currentSongPart: divPart?.trim().isNotEmpty == true
              ? divPart!.trim()
              : currentSongPart,
          forceLineTiming: forceLineTiming,
          preferWordTiming: preferWordTiming,
          sidecars: sidecars,
          out: out,
        );
      } else if (local == 'p') {
        final entry = _parseParagraph(
          child,
          songPart: currentSongPart,
          forceLineTiming: forceLineTiming,
          preferWordTiming: preferWordTiming,
          sidecars: sidecars,
        );
        if (entry != null) {
          out.add(entry);
        }
      }
    }
  }

  _RawLineEntry? _parseParagraph(
    XmlElement pEl, {
    required String? songPart,
    required bool forceLineTiming,
    required bool preferWordTiming,
    required Map<String, _LineSidecar> sidecars,
  }) {
    final range = _parseTimeRange(pEl);
    final lineKey = _getAttr(pEl, 'key', namespaces: _itunesNamespaces)?.trim();
    final agentId = _getAttr(pEl, 'agent', namespaces: _ttmNamespaces)?.trim();

    final block = _parseContentBlock(
      pEl,
      allowBg: true,
      allowSubRoles: true,
      allowTimedWords: !forceLineTiming,
    );

    // 合并行内与侧车翻译/音译
    final translations = <ParsedSubLine>[...block.translations];
    final romanizations = <ParsedSubLine>[...block.romanizations];
    final extraBgTranslations = <ParsedSubLine>[...block.bgTranslations];
    final extraBgRomanizations = <ParsedSubLine>[...block.bgRomanizations];

    final sidecar = (lineKey != null && lineKey.isNotEmpty)
        ? sidecars[lineKey]
        : null;
    if (sidecar != null) {
      for (final t in sidecar.translations) {
        _addUniqueSubLine(translations, t);
      }
      for (final r in sidecar.romanizations) {
        _addUniqueSubLine(romanizations, r);
      }
      for (final t in sidecar.bgTranslations) {
        _addUniqueSubLine(extraBgTranslations, t);
      }
      for (final r in sidecar.bgRomanizations) {
        _addUniqueSubLine(extraBgRomanizations, r);
      }
    }

    // 组装背景人声子行
    final bgEntries = <_RawBackgroundEntry>[];
    for (var i = 0; i < block.backgroundBlocks.length; i++) {
      final bgBlock = block.backgroundBlocks[i];
      final bgTranslations = <ParsedSubLine>[...bgBlock.translations];
      final bgRomanizations = <ParsedSubLine>[...bgBlock.romanizations];

      // 若行内/侧车将背景翻译写在主行层级，则挂到第一段背景人声上
      if (i == 0) {
        for (final t in extraBgTranslations) {
          _addUniqueSubLine(bgTranslations, t);
        }
        for (final r in extraBgRomanizations) {
          _addUniqueSubLine(bgRomanizations, r);
        }
      }

      final bgEntry = _buildRawBackgroundEntry(
        bgBlock,
        fallbackStartMs: range.startMs,
        fallbackEndMs: range.endMs,
        forceLineTiming: forceLineTiming,
        preferWordTiming: preferWordTiming,
        translations: bgTranslations,
        romanizations: bgRomanizations,
      );
      if (bgEntry != null) {
        bgEntries.add(bgEntry);
      }
    }

    // 计算主行起止时间（优先取 <p> 与所有主词块的包围区间）
    final mainBounds = _computeLineBounds(
      declaredStart: range.startMs,
      declaredEnd: range.endMs,
      words: block.words,
      bgEntries: bgEntries,
    );

    final cleanText = block.plainText.trim();
    if (cleanText.isEmpty && block.words.isEmpty && bgEntries.isEmpty) {
      return null;
    }

    final bool hasTimedWords =
        !forceLineTiming &&
        block.words.isNotEmpty &&
        (preferWordTiming ||
            block.words.length > 1 ||
            block.hasExplicitTimedSpan);

    final List<ParsedWord> finalWords;
    if (hasTimedWords) {
      finalWords = block.words;
    } else if (cleanText.isNotEmpty) {
      finalWords = [
        ParsedWord(
          startMs: mainBounds.startMs,
          endMs: mainBounds.endMs,
          text: cleanText,
        ),
      ];
    } else {
      finalWords = const [];
    }

    return _RawLineEntry(
      startMs: mainBounds.startMs,
      endMs: mainBounds.endMs,
      words: finalWords,
      wordTimed: hasTimedWords,
      agentId: agentId,
      songPart: songPart,
      translations: translations,
      romanizations: romanizations,
      backgroundEntries: bgEntries,
    );
  }

  _RawBackgroundEntry? _buildRawBackgroundEntry(
    _ParsedBlock bgBlock, {
    required int? fallbackStartMs,
    required int? fallbackEndMs,
    required bool forceLineTiming,
    required bool preferWordTiming,
    required List<ParsedSubLine> translations,
    required List<ParsedSubLine> romanizations,
  }) {
    final bounds = _computeLineBounds(
      declaredStart: bgBlock.declaredStartMs ?? fallbackStartMs,
      declaredEnd: bgBlock.declaredEndMs ?? fallbackEndMs,
      words: bgBlock.words,
      bgEntries: const [],
    );

    final cleanText = bgBlock.plainText.trim();
    if (cleanText.isEmpty && bgBlock.words.isEmpty) return null;

    final bool hasTimedWords =
        !forceLineTiming &&
        bgBlock.words.isNotEmpty &&
        (preferWordTiming ||
            bgBlock.words.length > 1 ||
            bgBlock.hasExplicitTimedSpan);

    final List<ParsedWord> finalWords;
    if (hasTimedWords) {
      finalWords = bgBlock.words;
    } else if (cleanText.isNotEmpty) {
      finalWords = [
        ParsedWord(
          startMs: bounds.startMs,
          endMs: bounds.endMs,
          text: cleanText,
        ),
      ];
    } else {
      finalWords = const [];
    }

    return _RawBackgroundEntry(
      startMs: bounds.startMs,
      endMs: bounds.endMs,
      words: finalWords,
      wordTimed: hasTimedWords,
      agentId: bgBlock.agentId,
      translations: translations,
      romanizations: romanizations,
    );
  }

  // 递归解析元素内的文本、逐字 span、Ruby 容器、背景人声及行内辅助角色
  _ParsedBlock _parseContentBlock(
    XmlElement element, {
    required bool allowBg,
    required bool allowSubRoles,
    required bool allowTimedWords,
  }) {
    final range = _parseTimeRange(element);
    final agentId = _getAttr(
      element,
      'agent',
      namespaces: _ttmNamespaces,
    )?.trim();

    final words = <ParsedWord>[];
    final textBuffer = StringBuffer();
    final translations = <ParsedSubLine>[];
    final romanizations = <ParsedSubLine>[];
    final bgTranslations = <ParsedSubLine>[];
    final bgRomanizations = <ParsedSubLine>[];
    final backgroundBlocks = <_ParsedBlock>[];

    bool pendingSpaceForWord = false;
    bool hasExplicitTimedSpan = false;

    void appendPlain(String segment) {
      if (segment.isEmpty) return;
      if (segment == ' ') {
        if (textBuffer.isNotEmpty && !textBuffer.toString().endsWith(' ')) {
          textBuffer.write(' ');
        }
        return;
      }
      textBuffer.write(segment);
    }

    void attachSpaceToPreviousWord() {
      if (words.isEmpty) {
        pendingSpaceForWord = true;
        return;
      }
      final last = words.last;
      if (!last.text.endsWith(' ')) {
        words[words.length - 1] = ParsedWord(
          startMs: last.startMs,
          endMs: last.endMs,
          text: '${last.text} ',
        );
      }
    }

    void addWord(int startMs, int endMs, String rawText) {
      final normalized = _normalizeInlineWhitespace(rawText);
      if (normalized.trim().isEmpty) {
        if (normalized.isNotEmpty && !rawText.contains('\n')) {
          attachSpaceToPreviousWord();
          appendPlain(' ');
        }
        return;
      }

      final startsWithSpace = normalized.startsWith(' ');
      final endsWithSpace = normalized.endsWith(' ');
      final core = normalized.trim();

      if (startsWithSpace && words.isNotEmpty) {
        attachSpaceToPreviousWord();
      }

      final wordText = endsWithSpace ? '$core ' : core;
      if (pendingSpaceForWord && words.isNotEmpty) {
        attachSpaceToPreviousWord();
      }
      pendingSpaceForWord = false;

      words.add(
        ParsedWord(
          startMs: startMs,
          endMs: endMs >= startMs ? endMs : startMs,
          text: wordText,
        ),
      );
      hasExplicitTimedSpan = true;

      if (startsWithSpace) appendPlain(' ');
      appendPlain(core);
      if (endsWithSpace) appendPlain(' ');
    }

    void walkChildren(XmlElement parent) {
      for (final node in parent.children) {
        if (node is XmlText) {
          final raw = node.value;
          if (raw.isEmpty) continue;
          // 忽略 XML 缩进换行空白；保留行内单空格（如两个 <span> 之间的英文词间空格）
          if (raw.trim().isEmpty) {
            if (!raw.contains('\n') && !raw.contains('\r')) {
              attachSpaceToPreviousWord();
              appendPlain(' ');
            }
            continue;
          }

          final normalized = _normalizeInlineWhitespace(raw);
          if (normalized.startsWith(' ') && !raw.startsWith('\n')) {
            attachSpaceToPreviousWord();
            appendPlain(' ');
          }
          appendPlain(normalized.trim());
          if (normalized.endsWith(' ') && !raw.endsWith('\n')) {
            attachSpaceToPreviousWord();
            appendPlain(' ');
          }
          continue;
        }

        if (node is! XmlElement) continue;
        final local = node.name.local;

        if (local == 'br') {
          attachSpaceToPreviousWord();
          appendPlain(' ');
          continue;
        }

        if (local != 'span') continue;

        // Ruby 容器：提取 base 文本与起止时间，避免把注音重复拼入正文
        final rubyRole = _getAttr(
          node,
          'ruby',
          namespaces: _ttsNamespaces,
        )?.trim().toLowerCase();
        if (rubyRole == 'container') {
          final rubyParsed = _extractRubyContainer(node);
          if (rubyParsed != null) {
            if (allowTimedWords &&
                rubyParsed.startMs != null &&
                rubyParsed.endMs != null) {
              addWord(rubyParsed.startMs!, rubyParsed.endMs!, rubyParsed.text);
            } else {
              appendPlain(rubyParsed.text);
            }
          }
          continue;
        }

        // ttm:role 扩展角色分发
        final roleAttr = _getAttr(
          node,
          'role',
          namespaces: _ttmNamespaces,
        )?.trim();
        final roles = roleAttr == null || roleAttr.isEmpty
            ? const <String>[]
            : roleAttr.split(_whitespaceRunPattern);

        if (roles.contains('x-bg')) {
          if (!allowBg) continue;
          final rawBg = _parseContentBlock(
            node,
            allowBg: false,
            allowSubRoles: allowSubRoles,
            allowTimedWords: allowTimedWords,
          );
          final cleanedBg = _stripOuterParentheses(rawBg);
          if (cleanedBg.plainText.trim().isNotEmpty ||
              cleanedBg.words.isNotEmpty) {
            backgroundBlocks.add(cleanedBg);
          }
          continue;
        }

        if (roles.contains('x-translation') || roles.contains('x-roman')) {
          if (!allowSubRoles) continue;
          final isTranslation = roles.contains('x-translation');
          final lang = _getAttr(
            node,
            'lang',
            namespaces: _xmlNamespaces,
          )?.trim();
          final subBlock = _parseContentBlock(
            node,
            allowBg: true,
            allowSubRoles: false,
            allowTimedWords: !isTranslation && allowTimedWords,
          );
          final subText = subBlock.plainText.trim();
          if (subText.isNotEmpty) {
            final hasTimedWords = !isTranslation && subBlock.words.isNotEmpty;
            final subLine = ParsedSubLine(
              language: lang,
              text: subText,
              words: hasTimedWords ? subBlock.words : const [],
              isWordTimed: hasTimedWords,
            );
            if (isTranslation) {
              _addUniqueSubLine(translations, subLine);
            } else {
              _addUniqueSubLine(romanizations, subLine);
            }
          }
          // 行内翻译/音译里嵌套了 x-bg 时，归属到父行的背景人声
          for (final subBg in subBlock.backgroundBlocks) {
            final subBgText = subBg.plainText.trim();
            if (subBgText.isEmpty) continue;
            final hasBgTimedWords = !isTranslation && subBg.words.isNotEmpty;
            final bgSubLine = ParsedSubLine(
              language: lang,
              text: subBgText,
              words: hasBgTimedWords ? subBg.words : const [],
              isWordTimed: hasBgTimedWords,
            );
            if (isTranslation) {
              _addUniqueSubLine(bgTranslations, bgSubLine);
            } else {
              _addUniqueSubLine(bgRomanizations, bgSubLine);
            }
          }
          continue;
        }

        // 普通 <span>：若包含嵌套子元素（非纯叶子）则递归；否则按词块解析
        final hasChildSpan = node.childElements.any(
          (c) => c.name.local == 'span' || c.name.local == 'br',
        );
        final spanRange = _parseTimeRange(node);

        if (hasChildSpan &&
            (spanRange.startMs == null || spanRange.endMs == null)) {
          walkChildren(node);
          continue;
        }

        final rawSpanText = node.innerText;
        if (allowTimedWords &&
            spanRange.startMs != null &&
            spanRange.endMs != null) {
          addWord(spanRange.startMs!, spanRange.endMs!, rawSpanText);
        } else {
          final normalized = _normalizeInlineWhitespace(rawSpanText);
          if (normalized.trim().isEmpty) {
            if (normalized.isNotEmpty &&
                !rawSpanText.contains('\n') &&
                !rawSpanText.contains('\r')) {
              attachSpaceToPreviousWord();
              appendPlain(' ');
            }
          } else {
            if (normalized.startsWith(' ')) appendPlain(' ');
            appendPlain(normalized.trim());
            if (normalized.endsWith(' ')) appendPlain(' ');
          }
        }
      }
    }

    walkChildren(element);

    // 清理首词前导空格和末词尾部空格
    if (words.isNotEmpty) {
      final first = words.first;
      final trimmedStart = first.text.trimLeft();
      if (trimmedStart != first.text) {
        words[0] = ParsedWord(
          startMs: first.startMs,
          endMs: first.endMs,
          text: trimmedStart,
        );
      }
      final last = words.last;
      final trimmedEnd = last.text.trimRight();
      if (trimmedEnd != last.text) {
        words[words.length - 1] = ParsedWord(
          startMs: last.startMs,
          endMs: last.endMs,
          text: trimmedEnd,
        );
      }
      words.removeWhere((w) => w.text.isEmpty);
    }

    return _ParsedBlock(
      declaredStartMs: range.startMs,
      declaredEndMs: range.endMs,
      agentId: agentId,
      plainText: textBuffer.toString().trim(),
      words: words,
      hasExplicitTimedSpan: hasExplicitTimedSpan,
      translations: translations,
      romanizations: romanizations,
      bgTranslations: bgTranslations,
      bgRomanizations: bgRomanizations,
      backgroundBlocks: backgroundBlocks,
    );
  }

  // 提取 `<span tts:ruby="container">` 的基文本和合并时间范围
  ({String text, int? startMs, int? endMs})? _extractRubyContainer(
    XmlElement container,
  ) {
    final containerRange = _parseTimeRange(container);
    final baseBuffer = StringBuffer();
    int? minStart = containerRange.startMs;
    int? maxEnd = containerRange.endMs;

    for (final el in container.descendants.whereType<XmlElement>()) {
      if (el.name.local != 'span') continue;
      final rubyAttr = _getAttr(
        el,
        'ruby',
        namespaces: _ttsNamespaces,
      )?.trim().toLowerCase();
      if (rubyAttr == 'base') {
        baseBuffer.write(el.innerText);
        final baseRange = _parseTimeRange(el);
        if (baseRange.startMs != null) {
          minStart = minStart == null
              ? baseRange.startMs
              : (baseRange.startMs! < minStart ? baseRange.startMs : minStart);
        }
        if (baseRange.endMs != null) {
          maxEnd = maxEnd == null
              ? baseRange.endMs
              : (baseRange.endMs! > maxEnd ? baseRange.endMs : maxEnd);
        }
      } else if (rubyAttr == 'text') {
        final rtRange = _parseTimeRange(el);
        if (rtRange.startMs != null) {
          minStart = minStart == null
              ? rtRange.startMs
              : (rtRange.startMs! < minStart ? rtRange.startMs : minStart);
        }
        if (rtRange.endMs != null) {
          maxEnd = maxEnd == null
              ? rtRange.endMs
              : (rtRange.endMs! > maxEnd ? rtRange.endMs : maxEnd);
        }
      }
    }

    final baseText = baseBuffer.toString();
    if (baseText.trim().isEmpty) return null;
    return (text: baseText, startMs: minStart, endMs: maxEnd);
  }

  // 剥离背景人声外层成对或首尾括号（`(...)` / `（...）`），保持展示风格一致
  _ParsedBlock _stripOuterParentheses(_ParsedBlock block) {
    final strippedText = block.plainText
        .replaceFirst(_leadingOpenParenPattern, '')
        .replaceFirst(_trailingCloseParenPattern, '')
        .trim();

    final words = List<ParsedWord>.from(block.words);
    // 剥离开头词块的左括号
    while (words.isNotEmpty) {
      final first = words.first;
      final cleaned = first.text.replaceFirst(_leadingOpenParenPattern, '');
      if (cleaned == first.text) break;
      if (cleaned.trim().isEmpty) {
        words.removeAt(0);
      } else {
        words[0] = ParsedWord(
          startMs: first.startMs,
          endMs: first.endMs,
          text: cleaned,
        );
        break;
      }
    }
    // 剥离结尾词块的右括号
    while (words.isNotEmpty) {
      final last = words.last;
      final cleaned = last.text.replaceFirst(_trailingCloseParenPattern, '');
      if (cleaned == last.text) break;
      if (cleaned.trim().isEmpty) {
        words.removeLast();
      } else {
        words[words.length - 1] = ParsedWord(
          startMs: last.startMs,
          endMs: last.endMs,
          text: cleaned,
        );
        break;
      }
    }

    return _ParsedBlock(
      declaredStartMs: block.declaredStartMs,
      declaredEndMs: block.declaredEndMs,
      agentId: block.agentId,
      plainText: strippedText,
      words: words,
      hasExplicitTimedSpan: block.hasExplicitTimedSpan,
      translations: block.translations,
      romanizations: block.romanizations,
      bgTranslations: block.bgTranslations,
      bgRomanizations: block.bgRomanizations,
      backgroundBlocks: block.backgroundBlocks,
    );
  }

  ({int startMs, int endMs}) _computeLineBounds({
    required int? declaredStart,
    required int? declaredEnd,
    required List<ParsedWord> words,
    required List<_RawBackgroundEntry> bgEntries,
  }) {
    int? start = declaredStart;
    int? end = declaredEnd;

    for (final w in words) {
      if (start == null || w.startMs < start) start = w.startMs;
      if (end == null || w.endMs > end) end = w.endMs;
    }

    // 仅当主行自身缺失时间信息时，才借用背景人声的时间作为兜底
    if (start == null || end == null) {
      for (final bg in bgEntries) {
        if (start == null || bg.startMs < start) start = bg.startMs;
        if (end == null || bg.endMs > end) end = bg.endMs;
      }
    }

    final resolvedStart = start ?? 0;
    final resolvedEnd = (end != null && end >= resolvedStart)
        ? end
        : resolvedStart;
    return (startMs: resolvedStart, endMs: resolvedEnd);
  }

  // 根据 `<ttm:agent>` 定义与声部切换顺序计算每行的对唱左右归属
  List<ParsedLine> _assignDuetFlags(
    List<_RawLineEntry> entries,
    Map<String, _AgentInfo> agents,
  ) {
    String? lastSoloAgentId;
    bool lastSoloIsDuet = false;
    String? primarySoloAgentId;

    final result = <ParsedLine>[];

    for (final entry in entries) {
      final agentId = entry.agentId;
      final agent = agentId != null ? agents[agentId] : null;
      final bool isDuet;

      if (agent?.type == 'group') {
        // 合唱段落保持主侧，不打断独唱交替记录
        isDuet = false;
      } else if (agentId != null && agentId.isNotEmpty) {
        if (lastSoloAgentId == null) {
          isDuet = agent?.type == 'other';
          lastSoloAgentId = agentId;
          lastSoloIsDuet = isDuet;
          if (!isDuet) {
            primarySoloAgentId = agentId;
          }
        } else if (agentId == lastSoloAgentId) {
          isDuet = lastSoloIsDuet;
        } else {
          isDuet = !lastSoloIsDuet;
          lastSoloAgentId = agentId;
          lastSoloIsDuet = isDuet;
        }
      } else {
        isDuet = false;
      }

      final bgLines = <ParsedLine>[];
      for (final bg in entry.backgroundEntries) {
        final bool bgIsDuet;
        if (bg.agentId != null &&
            bg.agentId!.isNotEmpty &&
            bg.agentId != agentId) {
          final bgAgent = agents[bg.agentId!];
          if (bgAgent?.type == 'group') {
            bgIsDuet = false;
          } else if (bgAgent?.type == 'other') {
            bgIsDuet = true;
          } else if (primarySoloAgentId != null &&
              bg.agentId == primarySoloAgentId) {
            bgIsDuet = false;
          } else {
            bgIsDuet = !isDuet;
          }
        } else {
          bgIsDuet = isDuet;
        }

        bgLines.add(
          ParsedLine(
            startMs: bg.startMs,
            endMs: bg.endMs,
            words: bg.words,
            wordTimed: bg.wordTimed,
            agentId: bg.agentId ?? agentId,
            isDuet: bgIsDuet,
            translations: bg.translations,
            romanizations: bg.romanizations,
          ),
        );
      }

      result.add(
        ParsedLine(
          startMs: entry.startMs,
          endMs: entry.endMs,
          words: entry.words,
          wordTimed: entry.wordTimed,
          agentId: agentId,
          isDuet: isDuet,
          songPart: entry.songPart,
          translations: entry.translations,
          romanizations: entry.romanizations,
          backgroundVocals: bgLines,
        ),
      );
    }

    return result;
  }

  // 清理相邻行之间的微小打轴交叠
  List<ParsedLine> _trimMinorOverlaps(List<ParsedLine> lines) {
    if (lines.length < 2) return lines;
    final adjusted = List<ParsedLine>.from(lines);

    for (var i = 0; i < adjusted.length - 1; i++) {
      final current = adjusted[i];
      final next = adjusted[i + 1];

      int effectiveEndMs = current.endMs;
      for (final bg in current.backgroundVocals) {
        if (bg.endMs > effectiveEndMs) {
          effectiveEndMs = bg.endMs;
        }
      }

      int nextEffectiveStartMs = next.startMs;
      for (final bg in next.backgroundVocals) {
        if (bg.startMs < nextEffectiveStartMs) {
          nextEffectiveStartMs = bg.startMs;
        }
      }

      final overlap = effectiveEndMs - nextEffectiveStartMs;
      if (overlap > 0 &&
          overlap <= _minorOverlapThresholdMs &&
          nextEffectiveStartMs >= current.startMs) {
        final clampedEnd = current.endMs > nextEffectiveStartMs
            ? nextEffectiveStartMs
            : current.endMs;
        final clampedBgs = current.backgroundVocals.isEmpty
            ? current.backgroundVocals
            : current.backgroundVocals
                  .map((bg) => _clampLineEnd(bg, nextEffectiveStartMs))
                  .toList(growable: false);

        adjusted[i] = ParsedLine(
          startMs: current.startMs,
          endMs: clampedEnd,
          words: current.words,
          wordTimed: current.wordTimed,
          agentId: current.agentId,
          isDuet: current.isDuet,
          songPart: current.songPart,
          translations: current.translations,
          romanizations: current.romanizations,
          backgroundVocals: clampedBgs,
        );
      }
    }

    return adjusted;
  }

  static ParsedLine _clampLineEnd(ParsedLine line, int maxEndMs) {
    if (line.endMs <= maxEndMs) return line;
    final clampedStart = line.startMs <= maxEndMs ? line.startMs : maxEndMs;
    final clampedWords = line.words
        .map((w) {
          if (w.endMs <= maxEndMs) return w;
          final wStart = w.startMs <= maxEndMs ? w.startMs : maxEndMs;
          return ParsedWord(startMs: wStart, endMs: maxEndMs, text: w.text);
        })
        .toList(growable: false);
    return ParsedLine(
      startMs: clampedStart,
      endMs: maxEndMs,
      words: clampedWords,
      wordTimed: line.wordTimed,
      agentId: line.agentId,
      isDuet: line.isDuet,
      songPart: line.songPart,
      translations: line.translations,
      romanizations: line.romanizations,
      backgroundVocals: line.backgroundVocals,
    );
  }

  ({int? startMs, int? endMs}) _parseTimeRange(XmlElement element) {
    final startMs = parseTimeMs(_getAttr(element, 'begin'));
    int? endMs = parseTimeMs(_getAttr(element, 'end'));
    if (endMs == null && startMs != null) {
      final durMs = parseTimeMs(_getAttr(element, 'dur'));
      if (durMs != null) {
        endMs = startMs + durMs;
      }
    }
    if (startMs != null && endMs != null && endMs < startMs) {
      endMs = startMs;
    }
    return (startMs: startMs, endMs: endMs);
  }

  String? _getAttr(
    XmlElement element,
    String localName, {
    List<String> namespaces = const [],
  }) {
    for (final ns in namespaces) {
      final value = element.getAttribute(localName, namespaceUri: ns);
      if (value != null) return value;
    }
    final plain = element.getAttribute(localName);
    if (plain != null) return plain;

    for (final attr in element.attributes) {
      if (attr.name.local == localName) {
        return attr.value;
      }
    }
    return null;
  }

  XmlElement? _firstChildByLocalName(XmlElement parent, String localName) {
    for (final child in parent.childElements) {
      if (child.name.local == localName) return child;
    }
    return null;
  }

  static void _addUniqueSubLine(
    List<ParsedSubLine> target,
    ParsedSubLine candidate,
  ) {
    final normalizedText = candidate.text.trim();
    if (normalizedText.isEmpty) return;
    final normalizedLang = candidate.language?.trim().toLowerCase();
    final hasCandidateLang =
        normalizedLang != null && normalizedLang.isNotEmpty;

    for (var i = 0; i < target.length; i++) {
      final existing = target[i];
      if (existing.text.trim() != normalizedText) continue;

      final existingLang = existing.language?.trim().toLowerCase();
      final hasExistingLang = existingLang != null && existingLang.isNotEmpty;

      // 相同语言，或其中一条省略 xml:lang（规范允许行内省略，侧车带标签）视为同一条目合并
      if (existingLang == normalizedLang ||
          hasExistingLang != hasCandidateLang) {
        final mergedLang = hasExistingLang
            ? existing.language
            : candidate.language;
        final useCandidateTiming =
            candidate.hasWordTimestamps && !existing.hasWordTimestamps;
        target[i] = ParsedSubLine(
          language: mergedLang,
          text: useCandidateTiming ? candidate.text : existing.text,
          words: useCandidateTiming ? candidate.words : existing.words,
          isWordTimed: useCandidateTiming
              ? candidate.isWordTimed
              : existing.isWordTimed,
        );
        return;
      }
    }
    target.add(candidate);
  }

  static String _normalizeInlineWhitespace(String raw) {
    return raw.replaceAll(_whitespaceRunPattern, ' ');
  }

  static String _stripBom(String value) {
    if (value.isNotEmpty && value.codeUnitAt(0) == 0xFEFF) {
      return value.substring(1);
    }
    return value;
  }
}

class _AgentInfo {
  final String id;
  final String? type;
  final String? name;

  const _AgentInfo({required this.id, this.type, this.name});
}

class _LineSidecar {
  final List<ParsedSubLine> translations = [];
  final List<ParsedSubLine> romanizations = [];
  final List<ParsedSubLine> bgTranslations = [];
  final List<ParsedSubLine> bgRomanizations = [];
}

class _ParsedBlock {
  final int? declaredStartMs;
  final int? declaredEndMs;
  final String? agentId;
  final String plainText;
  final List<ParsedWord> words;
  final bool hasExplicitTimedSpan;
  final List<ParsedSubLine> translations;
  final List<ParsedSubLine> romanizations;
  final List<ParsedSubLine> bgTranslations;
  final List<ParsedSubLine> bgRomanizations;
  final List<_ParsedBlock> backgroundBlocks;

  const _ParsedBlock({
    this.declaredStartMs,
    this.declaredEndMs,
    this.agentId,
    required this.plainText,
    required this.words,
    required this.hasExplicitTimedSpan,
    required this.translations,
    required this.romanizations,
    required this.bgTranslations,
    required this.bgRomanizations,
    required this.backgroundBlocks,
  });
}

class _RawBackgroundEntry {
  final int startMs;
  final int endMs;
  final List<ParsedWord> words;
  final bool wordTimed;
  final String? agentId;
  final List<ParsedSubLine> translations;
  final List<ParsedSubLine> romanizations;

  const _RawBackgroundEntry({
    required this.startMs,
    required this.endMs,
    required this.words,
    required this.wordTimed,
    this.agentId,
    required this.translations,
    required this.romanizations,
  });
}

class _RawLineEntry {
  final int startMs;
  final int endMs;
  final List<ParsedWord> words;
  final bool wordTimed;
  final String? agentId;
  final String? songPart;
  final List<ParsedSubLine> translations;
  final List<ParsedSubLine> romanizations;
  final List<_RawBackgroundEntry> backgroundEntries;

  const _RawLineEntry({
    required this.startMs,
    required this.endMs,
    required this.words,
    required this.wordTimed,
    this.agentId,
    this.songPart,
    required this.translations,
    required this.romanizations,
    required this.backgroundEntries,
  });
}

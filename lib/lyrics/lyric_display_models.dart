import 'package:flutter/foundation.dart' show listEquals;

import '../page/playlist/playlist_models.dart';

// 结构化歌词子行的语义轨道角色（普通 LRC 无角色标记）
enum LyricTextRole {
  original('original', '原文'),
  translation('translation', '翻译'),
  phonetic('phonetic', '注音');

  const LyricTextRole(this.id, this.label);

  // 持久化用的稳定标识
  final String id;

  // UI 展示名称（罗马音、粤拼等统一称为注音）
  final String label;

  static const Set<LyricTextRole> defaultEnabled = <LyricTextRole>{
    original,
    translation,
  };

  static LyricTextRole? fromId(String id) {
    for (final role in LyricTextRole.values) {
      if (role.id == id) return role;
    }
    return null;
  }

  // 按固定枚举顺序导出持久化 ID 列表
  static List<String> toOrderedIds(Iterable<LyricTextRole> roles) {
    final set = roles.toSet();
    return [
      for (final role in LyricTextRole.values)
        if (set.contains(role)) role.id,
    ];
  }
}

// 当前加载歌词的格式能力分类
enum LyricFormatKind {
  // 尚未加载或当前歌曲无歌词
  none,

  // 普通 LRC（无法区分原文 / 翻译 / 注音）
  plainLrc,

  // 结构化歌词（AWLRC / KRC / QRC / YRC / TTML / 网络歌词）
  structured,
}

// TTML 翻译默认优选语言列表
// TODO: 后续接入国际化 (i18n) 后改为跟随应用当前语言偏好
const List<String> kDefaultPreferredTranslationLanguages = <String>[
  'zh-Hans',
  'zh-CN',
  'zh',
];

String normalizeLyricLanguageTag(String? tag) {
  if (tag == null) return '';
  final trimmed = tag.trim();
  if (trimmed.isEmpty) return '';
  return trimmed.toLowerCase().replaceAll('_', '-');
}

int scoreTranslationLanguageMatch(
  String candidateTag,
  List<String> preferredTags,
) {
  final candNorm = normalizeLyricLanguageTag(candidateTag);
  if (candNorm.isEmpty) return 0;
  final candParts = candNorm.split('-');
  final candLang = candParts.first;

  int bestScore = 0;
  for (var i = 0; i < preferredTags.length; i++) {
    final prefNorm = normalizeLyricLanguageTag(preferredTags[i]);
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

// 为注音和音译语言打分：优先匹配歌曲原文主语言对应的罗马音/音译脚本
int scorePhoneticLanguageMatch(
  String candidateTag, {
  String? primarySongLanguage,
}) {
  final candNorm = normalizeLyricLanguageTag(candidateTag);
  if (candNorm.isEmpty) return 0;

  final candParts = candNorm.split('-');
  final candLang = candParts.first;
  final hasLatn = candParts.contains('latn');

  final songNorm = normalizeLyricLanguageTag(primarySongLanguage);
  final songLang = songNorm.isEmpty ? '' : songNorm.split('-').first;

  int score = 0;
  if (songLang.isNotEmpty && candLang == songLang) {
    // 与歌曲原文主语种一致（如 ja -> ja-Latn / ja-Hira，yue -> yue-Latn）
    score += hasLatn ? 1000 : 700;
  } else if (hasLatn) {
    // 任意标准罗马音 / 拉丁转写脚本优先于无脚本标签
    score += 400;
  } else {
    score += 100;
  }

  return score;
}

// 将 BCP-47 语言标签格式化为适合中文界面的友好名称
String formatLyricLanguageBaseLabel(String rawTag, {required bool isPhonetic}) {
  final norm = normalizeLyricLanguageTag(rawTag);
  if (norm.isEmpty) return '默认';

  final parts = norm.split('-');
  final lang = parts.first;
  final hasLatn = parts.contains('latn');
  final hasHira = parts.contains('hira');
  final hasKana = parts.contains('kana');
  final hasPinyin = parts.contains('pinyin');
  final hasJyutping = parts.contains('jyutping');

  if (isPhonetic) {
    if (lang == 'ja') {
      if (hasLatn) return '日语罗马音';
      if (hasHira) return '平假名';
      if (hasKana) return '片假名';
      return '日语注音';
    }
    if (lang == 'ko') {
      if (hasLatn) return '韩语罗马音';
      return '韩语注音';
    }
    if (lang == 'yue') {
      if (hasJyutping || hasLatn) return '粤语注音';
      return '粤语注音';
    }
    if (lang == 'zh') {
      if (hasPinyin || hasLatn) return '汉语拼音';
      if (parts.contains('bopo')) return '注音符号';
    }
    if (hasLatn) {
      final langName = _primaryLanguageDisplayName(lang);
      if (langName != null) return '$langName罗马音';
    }
  }

  if (lang == 'zh') {
    final isTraditional =
        parts.contains('hant') ||
        parts.contains('tw') ||
        parts.contains('hk') ||
        parts.contains('mo');
    final isSimplified =
        parts.contains('hans') || parts.contains('cn') || parts.contains('sg');
    if (isTraditional) return '繁體中文';
    if (isSimplified) return '简体中文';
    return '中文';
  }

  final known = _primaryLanguageDisplayName(lang);
  if (known != null) return known;

  return rawTag.trim();
}

String? _primaryLanguageDisplayName(String lang) {
  return switch (lang) {
    'en' => 'English',
    'ja' => '日本語',
    'ko' => '한국어',
    'yue' => '粤语',
    'fr' => 'Français',
    'de' => 'Deutsch',
    'es' => 'Español',
    'pt' => 'Português',
    'ru' => 'Русский',
    'it' => 'Italiano',
    'th' => 'ไทย',
    'vi' => 'Tiếng Việt',
    'id' => 'Bahasa Indonesia',
    'ar' => 'العربية',
    _ => null,
  };
}

// 单个可选语言项（用于 TTML 多语翻译 / 多语注音的多选展示）
class LyricLanguageOption {
  final String key;

  final String rawTag;

  final String label;

  const LyricLanguageOption({
    required this.key,
    required this.rawTag,
    required this.label,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LyricLanguageOption &&
        other.key == key &&
        other.rawTag == rawTag &&
        other.label == label;
  }

  @override
  int get hashCode => Object.hash(key, rawTag, label);

  @override
  String toString() => 'LyricLanguageOption($key, "$label")';
}

// 当前歌词的轨道能力与 TTML 多语言摘要
class LyricTrackInfo {
  final LyricFormatKind formatKind;
  final bool hasOriginal;
  final bool hasTranslation;
  final bool hasPhonetic;
  final List<LyricLanguageOption> translationLanguages;
  final String? defaultTranslationLanguage;
  final List<LyricLanguageOption> phoneticLanguages;
  final String? defaultPhoneticLanguage;

  const LyricTrackInfo({
    required this.formatKind,
    this.hasOriginal = false,
    this.hasTranslation = false,
    this.hasPhonetic = false,
    this.translationLanguages = const [],
    this.defaultTranslationLanguage,
    this.phoneticLanguages = const [],
    this.defaultPhoneticLanguage,
  });

  const LyricTrackInfo.empty()
    : formatKind = LyricFormatKind.none,
      hasOriginal = false,
      hasTranslation = false,
      hasPhonetic = false,
      translationLanguages = const [],
      defaultTranslationLanguage = null,
      phoneticLanguages = const [],
      defaultPhoneticLanguage = null;

  bool get isPlainLrc => formatKind == LyricFormatKind.plainLrc;
  bool get isStructured => formatKind == LyricFormatKind.structured;
  bool get hasMultipleTranslationLanguages => translationLanguages.length >= 2;
  bool get hasMultiplePhoneticLanguages => phoneticLanguages.length >= 2;

  bool hasRole(LyricTextRole role) {
    return switch (role) {
      LyricTextRole.original => hasOriginal,
      LyricTextRole.translation => hasTranslation,
      LyricTextRole.phonetic => hasPhonetic,
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LyricTrackInfo &&
        other.formatKind == formatKind &&
        other.hasOriginal == hasOriginal &&
        other.hasTranslation == hasTranslation &&
        other.hasPhonetic == hasPhonetic &&
        other.defaultTranslationLanguage == defaultTranslationLanguage &&
        other.defaultPhoneticLanguage == defaultPhoneticLanguage &&
        listEquals(other.translationLanguages, translationLanguages) &&
        listEquals(other.phoneticLanguages, phoneticLanguages);
  }

  @override
  int get hashCode => Object.hash(
    formatKind,
    hasOriginal,
    hasTranslation,
    hasPhonetic,
    defaultTranslationLanguage,
    defaultPhoneticLanguage,
    Object.hashAll(translationLanguages),
    Object.hashAll(phoneticLanguages),
  );

  // 扫描已过滤的歌词行（含背景人声）汇总轨道与语言清单
  static LyricTrackInfo analyze(
    List<LyricLine> lyrics, {
    required LyricFormatKind formatKind,
    String? primarySongLanguage,
    List<String> preferredTranslationLanguages =
        kDefaultPreferredTranslationLanguages,
  }) {
    if (lyrics.isEmpty || formatKind == LyricFormatKind.none) {
      return const LyricTrackInfo.empty();
    }
    if (formatKind == LyricFormatKind.plainLrc) {
      final hasAny = lyrics.any((l) => !l.isInterlude && l.texts.isNotEmpty);
      return LyricTrackInfo(
        formatKind: LyricFormatKind.plainLrc,
        hasOriginal: hasAny,
      );
    }

    bool hasOriginal = false;
    bool hasTranslation = false;
    bool hasPhonetic = false;
    String? inferredSongLang = primarySongLanguage;

    // 保序记录每个归一化 key 对应的首个原始标签
    final transTagOrder = <String, String>{};
    final phoneticTagOrder = <String, String>{};
    bool hasUntaggedTransWithTagged = false;
    bool hasUntaggedPhoneticWithTagged = false;

    void inspectLine(LyricLine line) {
      if (line.isInterlude) return;
      if (!line.hasStructuredRoles) {
        if (line.texts.isNotEmpty) hasOriginal = true;
        return;
      }

      final roles = line.textRoles!;
      final langs = line.textLanguages;

      bool lineHasTaggedTrans = false;
      bool lineHasUntaggedTrans = false;
      bool lineHasTaggedPhonetic = false;
      bool lineHasUntaggedPhonetic = false;

      for (int i = 0; i < line.texts.length; i++) {
        final role = roles[i];
        final rawLang = (langs != null && i < langs.length) ? langs[i] : null;
        final key = normalizeLyricLanguageTag(rawLang);

        switch (role) {
          case LyricTextRole.original:
            hasOriginal = true;
            if ((inferredSongLang == null || inferredSongLang!.isEmpty) &&
                key.isNotEmpty) {
              inferredSongLang = rawLang!.trim();
            }
            break;
          case LyricTextRole.translation:
            hasTranslation = true;
            if (key.isNotEmpty) {
              lineHasTaggedTrans = true;
              transTagOrder.putIfAbsent(key, () => rawLang!.trim());
            } else {
              lineHasUntaggedTrans = true;
            }
            break;
          case LyricTextRole.phonetic:
            hasPhonetic = true;
            if (key.isNotEmpty) {
              lineHasTaggedPhonetic = true;
              phoneticTagOrder.putIfAbsent(key, () => rawLang!.trim());
            } else {
              lineHasUntaggedPhonetic = true;
            }
            break;
        }
      }

      if (lineHasTaggedTrans && lineHasUntaggedTrans) {
        hasUntaggedTransWithTagged = true;
      }
      if (lineHasTaggedPhonetic && lineHasUntaggedPhonetic) {
        hasUntaggedPhoneticWithTagged = true;
      }

      for (final bg in line.backgroundVocals) {
        inspectLine(bg);
      }
    }

    for (final line in lyrics) {
      inspectLine(line);
    }

    if (hasUntaggedTransWithTagged) {
      transTagOrder.putIfAbsent('', () => '');
    }
    if (hasUntaggedPhoneticWithTagged) {
      phoneticTagOrder.putIfAbsent('', () => '');
    }

    final transOptions = _buildLanguageOptions(
      transTagOrder,
      isPhonetic: false,
      scoreKey: (key) =>
          scoreTranslationLanguageMatch(key, preferredTranslationLanguages),
    );
    final phoneticOptions = _buildLanguageOptions(
      phoneticTagOrder,
      isPhonetic: true,
      scoreKey: (key) => scorePhoneticLanguageMatch(
        key,
        primarySongLanguage: inferredSongLang,
      ),
    );

    return LyricTrackInfo(
      formatKind: LyricFormatKind.structured,
      hasOriginal: hasOriginal,
      hasTranslation: hasTranslation,
      hasPhonetic: hasPhonetic,
      translationLanguages: List<LyricLanguageOption>.unmodifiable(
        transOptions,
      ),
      defaultTranslationLanguage: transOptions.isNotEmpty
          ? transOptions.first.key
          : null,
      phoneticLanguages: List<LyricLanguageOption>.unmodifiable(
        phoneticOptions,
      ),
      defaultPhoneticLanguage: phoneticOptions.isNotEmpty
          ? phoneticOptions.first.key
          : null,
    );
  }

  static List<LyricLanguageOption> _buildLanguageOptions(
    Map<String, String> tagOrder, {
    required bool isPhonetic,
    required int Function(String key) scoreKey,
  }) {
    if (tagOrder.isEmpty) return const [];

    // 将默认优选语言稳定提到首位，其余保持首次出现顺序
    final entries = tagOrder.entries.toList();
    if (entries.length > 1) {
      int bestIdx = 0;
      int bestScore = scoreKey(entries.first.key);
      for (int i = 1; i < entries.length; i++) {
        final s = scoreKey(entries[i].key);
        if (s > bestScore) {
          bestScore = s;
          bestIdx = i;
        }
      }
      if (bestIdx > 0) {
        final best = entries.removeAt(bestIdx);
        entries.insert(0, best);
      }
    }

    final baseLabels = <String, String>{};
    final labelCounts = <String, int>{};

    for (final entry in entries) {
      final base = formatLyricLanguageBaseLabel(
        entry.value,
        isPhonetic: isPhonetic,
      );
      baseLabels[entry.key] = base;
      labelCounts[base] = (labelCounts[base] ?? 0) + 1;
    }

    return [
      for (final entry in entries)
        LyricLanguageOption(
          key: entry.key,
          rawTag: entry.value,
          label:
              (labelCounts[baseLabels[entry.key]!] ?? 0) > 1 &&
                  entry.value.isNotEmpty
              ? '${baseLabels[entry.key]!} (${entry.value})'
              : baseLabels[entry.key]!,
        ),
    ];
  }
}

// 解析单行歌词在当前设置下应当渲染的子行下标列表，主行与背景人声共用
List<int> resolveVisibleSubLineIndices(
  LyricLine line, {
  required Set<LyricTextRole> enabledRoles,
  Set<String>? selectedTranslationLanguages,
  Set<String>? selectedPhoneticLanguages,
  required int fallbackMaxLines,
}) {
  if (line.texts.isEmpty) return const [];

  if (!line.hasStructuredRoles) {
    final limit = fallbackMaxLines <= 0
        ? 0
        : (line.texts.length < fallbackMaxLines
              ? line.texts.length
              : fallbackMaxLines);
    return [for (int i = 0; i < limit; i++) i];
  }

  final roles = line.textRoles!;
  final langs = line.textLanguages;

  final bool filterTransLang =
      selectedTranslationLanguages != null &&
      selectedTranslationLanguages.isNotEmpty;
  final bool filterPhoneticLang =
      selectedPhoneticLanguages != null && selectedPhoneticLanguages.isNotEmpty;

  bool lineHasTaggedTrans = false;
  bool lineHasTaggedPhonetic = false;
  if (filterTransLang || filterPhoneticLang) {
    for (int i = 0; i < line.texts.length; i++) {
      final rawLang = (langs != null && i < langs.length) ? langs[i] : null;
      if (normalizeLyricLanguageTag(rawLang).isEmpty) continue;
      if (roles[i] == LyricTextRole.translation) {
        lineHasTaggedTrans = true;
      } else if (roles[i] == LyricTextRole.phonetic) {
        lineHasTaggedPhonetic = true;
      }
    }
  }

  final visible = <int>[];
  for (int i = 0; i < line.texts.length; i++) {
    final role = roles[i];
    if (!enabledRoles.contains(role)) continue;

    final rawLang = (langs != null && i < langs.length) ? langs[i] : null;
    final langKey = normalizeLyricLanguageTag(rawLang);

    switch (role) {
      case LyricTextRole.original:
        visible.add(i);
        break;
      case LyricTextRole.translation:
        if (!filterTransLang) {
          visible.add(i);
        } else if (selectedTranslationLanguages.contains(langKey)) {
          visible.add(i);
        } else if (langKey.isEmpty && !lineHasTaggedTrans) {
          // 该行缺失 xml:lang 的通用翻译，在翻译开启时保留展示
          visible.add(i);
        }
        break;
      case LyricTextRole.phonetic:
        if (!filterPhoneticLang) {
          visible.add(i);
        } else if (selectedPhoneticLanguages.contains(langKey)) {
          visible.add(i);
        } else if (langKey.isEmpty && !lineHasTaggedPhonetic) {
          visible.add(i);
        }
        break;
    }
  }

  if (visible.isNotEmpty) return visible;

  // 缺失已勾选轨道时自动回退显示原文，避免空白
  final originalFallback = <int>[
    for (int i = 0; i < line.texts.length; i++)
      if (roles[i] == LyricTextRole.original) i,
  ];
  if (originalFallback.isNotEmpty) return originalFallback;

  // 极端情况（如原文被元信息过滤剔除）：回退显示首条剩余文本
  return const [0];
}

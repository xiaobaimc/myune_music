import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../lyrics/lyric_display_models.dart';
import '../page/playlist/playlist_content_notifier.dart';
import '../page/setting/settings_provider.dart';
import '../page/setting/tabs/info_icon.dart';

class _LyricDrawerTrackState {
  final LyricTrackInfo trackInfo;
  final bool isTranslationLanguageAuto;
  final bool isPhoneticLanguageAuto;
  final Set<String> selectedTranslationLanguages;
  final Set<String> selectedPhoneticLanguages;

  const _LyricDrawerTrackState({
    required this.trackInfo,
    required this.isTranslationLanguageAuto,
    required this.isPhoneticLanguageAuto,
    required this.selectedTranslationLanguages,
    required this.selectedPhoneticLanguages,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _LyricDrawerTrackState &&
        other.trackInfo == trackInfo &&
        other.isTranslationLanguageAuto == isTranslationLanguageAuto &&
        other.isPhoneticLanguageAuto == isPhoneticLanguageAuto &&
        setEquals(
          other.selectedTranslationLanguages,
          selectedTranslationLanguages,
        ) &&
        setEquals(other.selectedPhoneticLanguages, selectedPhoneticLanguages);
  }

  @override
  int get hashCode => Object.hash(
    trackInfo,
    isTranslationLanguageAuto,
    isPhoneticLanguageAuto,
    Object.hashAllUnordered(selectedTranslationLanguages),
    Object.hashAllUnordered(selectedPhoneticLanguages),
  );
}

/// 歌词轨道显示控制区块（普通 LRC 保留同时间戳行数，结构化歌词提供原文/翻译/注音及 TTML 多语言多选）
class LyricDisplayModeSection extends StatelessWidget {
  final LyricTrackInfo trackInfo;
  final bool isTranslationLanguageAuto;
  final bool isPhoneticLanguageAuto;
  final Set<String> selectedTranslationLanguages;
  final Set<String> selectedPhoneticLanguages;
  final ValueChanged<String> onToggleTranslationLanguage;
  final VoidCallback onResetTranslationLanguages;
  final ValueChanged<String> onTogglePhoneticLanguage;
  final VoidCallback onResetPhoneticLanguages;

  const LyricDisplayModeSection({
    super.key,
    required this.trackInfo,
    required this.isTranslationLanguageAuto,
    required this.isPhoneticLanguageAuto,
    required this.selectedTranslationLanguages,
    required this.selectedPhoneticLanguages,
    required this.onToggleTranslationLanguage,
    required this.onResetTranslationLanguages,
    required this.onTogglePhoneticLanguage,
    required this.onResetPhoneticLanguages,
  });

  Widget _buildLanguageSelector({
    required BuildContext context,
    required String title,
    required List<LyricLanguageOption> options,
    required Set<String> selectedKeys,
    required bool isAuto,
    required ValueChanged<String> onToggle,
    required VoidCallback onResetAuto,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (!isAuto)
              TextButton(
                onPressed: onResetAuto,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('自动'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final option in options)
              FilterChip(
                label: Text(option.label),
                selected: selectedKeys.contains(option.key),
                onSelected: (_) => onToggle(option.key),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();

    if (trackInfo.isPlainLrc) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('同时间戳歌词行数', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          SegmentedButton<int>(
            segments: List.generate(5, (index) {
              final value = index + 1;
              return ButtonSegment(value: value, label: Text('$value'));
            }),
            selected: {settings.maxLinesPerLyric},
            onSelectionChanged: (newSelection) {
              final value = newSelection.first;
              context.read<SettingsProvider>().setMaxLinesPerLyric(value);
            },
            showSelectedIcon: false,
          ),
        ],
      );
    }

    final enabledRoles = settings.enabledLyricRoles;
    final missingRoles = trackInfo.isStructured
        ? <LyricTextRole>[
            for (final role in LyricTextRole.values)
              if (enabledRoles.contains(role) && !trackInfo.hasRole(role)) role,
          ]
        : const <LyricTextRole>[];
    final hasAnyMatchedRole =
        !trackInfo.isStructured || enabledRoles.any(trackInfo.hasRole);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('歌词显示内容', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(width: 4),
            const InfoIcon('控制显示的歌词轨道，可自由组合\n至少需要保留一项；若当前歌词不含所选轨道，则显示原文'),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<LyricTextRole>(
            multiSelectionEnabled: true,
            emptySelectionAllowed: false,
            showSelectedIcon: true,
            style: ButtonStyle(
              padding: WidgetStateProperty.all(
                const EdgeInsets.symmetric(horizontal: 6),
              ),
            ),
            segments: const [
              ButtonSegment(
                value: LyricTextRole.original,
                label: Text('原文', maxLines: 1, softWrap: false),
              ),
              ButtonSegment(
                value: LyricTextRole.translation,
                label: Text('翻译', maxLines: 1, softWrap: false),
              ),
              ButtonSegment(
                value: LyricTextRole.phonetic,
                label: Text('注音', maxLines: 1, softWrap: false),
              ),
            ],
            selected: enabledRoles,
            onSelectionChanged: (Set<LyricTextRole> newSelection) {
              if (newSelection.isNotEmpty) {
                context.read<SettingsProvider>().setEnabledLyricRoles(
                  newSelection,
                );
              }
            },
          ),
        ),
        if (missingRoles.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            hasAnyMatchedRole
                ? '当前播放歌词不含：${missingRoles.map((r) => r.label).join('、')}'
                : '当前歌词不含所选轨道，已显示原文',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        if (trackInfo.hasMultipleTranslationLanguages &&
            enabledRoles.contains(LyricTextRole.translation))
          _buildLanguageSelector(
            context: context,
            title: '翻译语言',
            options: trackInfo.translationLanguages,
            selectedKeys: selectedTranslationLanguages,
            isAuto: isTranslationLanguageAuto,
            onToggle: onToggleTranslationLanguage,
            onResetAuto: onResetTranslationLanguages,
          ),
        if (trackInfo.hasMultiplePhoneticLanguages &&
            enabledRoles.contains(LyricTextRole.phonetic))
          _buildLanguageSelector(
            context: context,
            title: '注音语言',
            options: trackInfo.phoneticLanguages,
            selectedKeys: selectedPhoneticLanguages,
            isAuto: isPhoneticLanguageAuto,
            onToggle: onTogglePhoneticLanguage,
            onResetAuto: onResetPhoneticLanguages,
          ),
      ],
    );
  }
}

class LyricsSettingsDrawer extends StatelessWidget {
  // 测试或独立预览场景可直接传入轨道区块，默认从 PlaylistContentNotifier 读取
  final Widget? displayModeSectionOverride;

  const LyricsSettingsDrawer({super.key, this.displayModeSectionOverride});

  static String _fontWeightLabel(int weight) {
    const Map<int, String> names = {
      100: '极细',
      200: '特细',
      300: '细体',
      400: '常规',
      500: '中等',
      600: '半粗',
      700: '粗体',
      800: '特粗',
      900: '极粗',
    };
    final String name = names[weight] ?? '自定义';
    return '$name $weight';
  }

  Widget _buildDisplayModeSection(BuildContext context) {
    if (displayModeSectionOverride != null) {
      return displayModeSectionOverride!;
    }

    final trackState = context
        .select<PlaylistContentNotifier, _LyricDrawerTrackState>(
          (n) => _LyricDrawerTrackState(
            trackInfo: n.lyricTrackInfo,
            isTranslationLanguageAuto: n.isTranslationLanguageAuto,
            isPhoneticLanguageAuto: n.isPhoneticLanguageAuto,
            selectedTranslationLanguages: n.effectiveTranslationLanguages,
            selectedPhoneticLanguages: n.effectivePhoneticLanguages,
          ),
        );
    final notifier = context.read<PlaylistContentNotifier>();

    return LyricDisplayModeSection(
      trackInfo: trackState.trackInfo,
      isTranslationLanguageAuto: trackState.isTranslationLanguageAuto,
      isPhoneticLanguageAuto: trackState.isPhoneticLanguageAuto,
      selectedTranslationLanguages: trackState.selectedTranslationLanguages,
      selectedPhoneticLanguages: trackState.selectedPhoneticLanguages,
      onToggleTranslationLanguage: notifier.toggleTranslationLanguage,
      onResetTranslationLanguages: notifier.resetTranslationLanguagesToAuto,
      onTogglePhoneticLanguage: notifier.togglePhoneticLanguage,
      onResetPhoneticLanguages: notifier.resetPhoneticLanguagesToAuto,
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();

    return Drawer(
      child: SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '歌词显示设置',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        Navigator.of(context).pop();
                      },
                      tooltip: '关闭',
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 10),

                // 歌词对齐方式设置
                Text('歌词对齐方式', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<TextAlign>(
                    segments: const [
                      ButtonSegment(value: TextAlign.left, label: Text('居左')),
                      ButtonSegment(value: TextAlign.center, label: Text('居中')),
                      ButtonSegment(value: TextAlign.right, label: Text('居右')),
                    ],
                    selected: {settings.lyricAlignment},
                    onSelectionChanged: (Set<TextAlign> newSelection) {
                      if (newSelection.isNotEmpty) {
                        context.read<SettingsProvider>().setLyricAlignment(
                          newSelection.first,
                        );
                      }
                    },
                    showSelectedIcon: false,
                  ),
                ),
                const Divider(),

                // 歌词显示内容（结构化歌词） / 同时间戳歌词行数（普通 LRC）
                _buildDisplayModeSection(context),
                const Divider(),

                // 歌词字体大小设置
                Text('歌词字体大小', style: Theme.of(context).textTheme.titleMedium),
                Tooltip(
                  message: settings.autoAdjustLyricLayout
                      ? '已启用 "自动调节歌词字体与间距" '
                      : '',
                  child: IgnorePointer(
                    ignoring: settings.autoAdjustLyricLayout,
                    child: Opacity(
                      opacity: settings.autoAdjustLyricLayout ? 0.5 : 1.0,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Slider(
                            value: settings.fontSize,
                            min: 12.0,
                            max: 32.0,
                            divisions: 20,
                            label: settings.fontSize.toStringAsFixed(1),
                            onChanged: (value) {
                              context.read<SettingsProvider>().setFontSize(
                                value,
                              );
                            },
                          ),
                          Text(
                            '当前大小: ${settings.fontSize.toStringAsFixed(1)}',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const Divider(),

                // 歌词字重设置（高亮行与非高亮行统一使用）
                Row(
                  children: [
                    Text(
                      '歌词字重',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(width: 4),
                    const InfoIcon('使用自定义字体时，需要字体支持对应的字重'),
                  ],
                ),

                const SizedBox(height: 4),
                Slider(
                  value: settings.lyricFontWeight.toDouble(),
                  min: 100,
                  max: 900,
                  divisions: 16,
                  label: _fontWeightLabel(settings.lyricFontWeight),
                  onChanged: (value) {
                    context.read<SettingsProvider>().setLyricFontWeight(
                      value.round(),
                    );
                  },
                ),
                Text(
                  '当前字重: ${_fontWeightLabel(settings.lyricFontWeight)}',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const Divider(),

                // 歌词垂直间距设置
                Text('歌词垂直间距', style: Theme.of(context).textTheme.titleMedium),
                Tooltip(
                  message: settings.autoAdjustLyricLayout
                      ? '已启用 "自动调节歌词字体与间距" '
                      : '',
                  child: IgnorePointer(
                    ignoring: settings.autoAdjustLyricLayout,
                    child: Opacity(
                      opacity: settings.autoAdjustLyricLayout ? 0.5 : 1.0,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Slider(
                            value: settings.lyricVerticalSpacing,
                            min: 0.0,
                            max: 20.0,
                            divisions: 20,
                            label: settings.lyricVerticalSpacing
                                .toStringAsFixed(1),
                            onChanged: (value) {
                              context
                                  .read<SettingsProvider>()
                                  .setLyricVerticalSpacing(value);
                            },
                          ),
                          Text(
                            '当前间距: ${settings.lyricVerticalSpacing.toStringAsFixed(1)}',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const Divider(),

                // 歌词模糊强度设置
                Text('歌词模糊强度', style: Theme.of(context).textTheme.titleMedium),
                Tooltip(
                  message: settings.enableLyricBlur ? '' : '需启用 "歌词模糊效果" ',
                  child: IgnorePointer(
                    ignoring: !settings.enableLyricBlur,
                    child: Opacity(
                      opacity: settings.enableLyricBlur ? 1.0 : 0.5,
                      child: Slider(
                        value: settings.lyricBlurStrength,
                        min: 1.0,
                        max: 4.0,
                        divisions: 12,
                        label: settings.lyricBlurStrength.toStringAsFixed(1),
                        onChanged: (value) {
                          context.read<SettingsProvider>().setLyricBlurStrength(
                            value,
                          );
                        },
                      ),
                    ),
                  ),
                ),
                Text(
                  '当前强度: ${settings.lyricBlurStrength.toStringAsFixed(1)}',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const Divider(),

                // Text('歌词高亮位置', style: Theme.of(context).textTheme.titleMedium),
                // Slider(
                //   value: settings.lyricHighlightPosition,
                //   min: 0.0,
                //   max: 1.0,
                //   divisions: 10,
                //   label: settings.lyricHighlightPosition.toStringAsFixed(1),
                //   onChanged: (value) {
                //     context.read<SettingsProvider>().setLyricHighlightPosition(
                //       value,
                //     );
                //   },
                // ),
                // Text(
                //   '当前位置: ${settings.lyricHighlightPosition.toStringAsFixed(1)}',
                //   style: Theme.of(context).textTheme.bodyMedium,
                // ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

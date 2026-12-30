import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:silky_scroll/silky_scroll.dart';

import '../../../theme/scroll_config.dart';
import '../settings_provider.dart';
import '../../../widgets/font_selector_row.dart';
import '../lyric_source_order.dart';
import '../page_visibility_settings.dart';
import 'custom_background_settings.dart';
import 'info_icon.dart';

class PersonalizationTab extends StatefulWidget {
  const PersonalizationTab({super.key});

  @override
  State<PersonalizationTab> createState() => _PersonalizationTabState();
}

class _PersonalizationTabState extends State<PersonalizationTab> {
  late final ScrollController _scrollController = ScrollController();

  // 显示歌词来源优先级排序对话框
  void _showLyricSourceOrder(BuildContext context, SettingsProvider settings) {
    showDialog<List<String>>(
      context: context,
      builder: (BuildContext context) {
        return LyricSourceOrderDialog(order: settings.lyricSourceOrder);
      },
    ).then((newOrder) {
      if (newOrder != null) {
        settings.setLyricSourceOrder(newOrder);
      }
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsProvider>();

    return SilkyListView(
      key: const ValueKey('personalization'),
      controller: _scrollController,
      silkyScrollDuration: ScrollConfig.duration,
      scrollSpeed: ScrollConfig.speed,
      animationCurve: ScrollConfig.curve,
      children: [
        // 系统字体选择器
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: FontSelectorRow(),
        ),

        // 页面可见性设置
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: PageVisibilitySettings(),
        ),

        // 歌词来源优先级
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Text(
                          '歌词来源优先级',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(width: 4),
                        const InfoIcon('当一首歌同时存在多种歌词时，按选择的顺序依次尝试获取，获取到就停止'),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: () => _showLyricSourceOrder(context, settings),
                    icon: const Icon(Icons.swap_vert_circle_outlined, size: 20),
                    label: const Text('调整顺序'),
                  ),
                ],
              ),
            ],
          ),
        ),

        if (Platform.isWindows || Platform.isLinux)
          SwitchListTile(
            title: Row(
              children: [
                const Text('在任务栏显示播放进度'),
                if (Platform.isLinux) ...const [
                  SizedBox(width: 4),
                  InfoIcon('需要桌面环境支持（如 KDE Plasma、GNOME Dash to Dock）'),
                ],
              ],
            ),
            value: settings.showTaskbarProgress,
            onChanged: (value) {
              context.read<SettingsProvider>().setShowTaskbarProgress(value);
            },
          ),
        // 单实例运行
        if (Platform.isWindows || Platform.isLinux)
          SwitchListTile(
            title: const Row(
              children: [
                Text('单实例运行'),
                SizedBox(width: 4),
                InfoIcon('启用后再次启动应用时会高亮已有窗口，而不是打开新窗口'),
              ],
            ),
            value: settings.singleInstance,
            onChanged: (value) {
              context.read<SettingsProvider>().setSingleInstance(value);
            },
          ),
        // 允许最小化到托盘
        SwitchListTile(
          title: const Row(
            children: [
              Text('允许最小化到托盘'),
              SizedBox(width: 4),
              InfoIcon('启用后点击最小化按钮将最小化到系统托盘'),
            ],
          ),
          value: settings.minimizeToTray,
          onChanged: (value) {
            context.read<SettingsProvider>().setMinimizeToTray(value);
          },
        ),
        // 始终保持单行歌词显示
        SwitchListTile(
          title: Text(
            '始终单行显示顶部歌词',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          value: settings.forceSingleLineLyric,
          onChanged: (value) {
            context.read<SettingsProvider>().setForceSingleLineLyric(value);
          },
        ),

        // 过滤歌词元信息行
        SwitchListTile(
          title: const Row(
            children: [
              Text('过滤歌词元信息'),
              SizedBox(width: 4),
              InfoIcon('自动剔除歌词首尾的词曲制作信息、版权声明及纯音乐提示'),
            ],
          ),
          value: settings.hideLyricInfoLines,
          onChanged: (value) {
            context.read<SettingsProvider>().setHideLyricInfoLines(value);
          },
        ),

        // 始终显示专辑名称
        SwitchListTile(
          title: const Text('始终显示专辑名称'),
          value: settings.showAlbumName,
          onChanged: (value) {
            context.read<SettingsProvider>().setShowAlbumName(value);
          },
        ),
        // 隐藏歌单指示器
        SwitchListTile(
          title: const Row(
            children: [
              Text('隐藏歌单指示器'),
              SizedBox(width: 4),
              InfoIcon('隐藏歌单列表右侧的指示器及悬停快捷播放按钮'),
            ],
          ),
          value: settings.hidePlaylistIndicator,
          onChanged: (value) {
            context.read<SettingsProvider>().setHidePlaylistIndicator(value);
          },
        ),
        const Divider(height: 24),
        // 自定义背景图
        const CustomBackgroundSettings(),
      ],
    );
  }
}

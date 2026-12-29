import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:silky_scroll/silky_scroll.dart';
import '../../theme/scroll_config.dart';

import 'playlist_content_notifier.dart';
import 'playlist_models.dart';
import '../../widgets/sort_dialog.dart';
import '../setting/settings_provider.dart';
import '../../layout/navigation_notifier.dart';
import '../../services/notification_service.dart';
import '../../widgets/custom_background_layer.dart';
import '../../widgets/locate_playing_song_button.dart';
import '../../widgets/song_cover.dart';
import '../../utils/duration_formatter.dart';
import '../../utils/scroll_to_index.dart';

enum ManagementMode { manual, folder }

double songTileExtentOf(BuildContext context) =>
    72.0 + Theme.of(context).visualDensity.baseSizeAdjustment.dy;

class PlaylistContentWidget extends StatefulWidget {
  const PlaylistContentWidget({super.key});

  @override
  State<PlaylistContentWidget> createState() => _PlaylistContentWidgetState();
}

class _PlaylistContentWidgetState extends State<PlaylistContentWidget> {
  static const double _minContentWidth = 280.0;
  static const double _resizeHandleWidth = 8.0;

  double? _draggingSidebarWidth;
  bool _isDividerHovered = false;

  void _commitSidebarWidth(SettingsProvider settings, double maxSidebarWidth) {
    final width = _draggingSidebarWidth;
    if (width == null) return;
    final clamped = width.clamp(
      SettingsProvider.minPlaylistSidebarWidth,
      maxSidebarWidth,
    );
    setState(() => _draggingSidebarWidth = null);
    settings.setPlaylistSidebarWidth(clamped);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final settings = context.watch<SettingsProvider>();
    // 获取窗口宽高比
    final aspectRatio = MediaQuery.of(context).size.aspectRatio;
    final isPortrait = aspectRatio <= 1.0; // 竖屏判断

    return Container(
      color: CustomBackgroundSurfaces.transparentWhenEnabled(
        settings,
        colorScheme.surface,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxSidebarWidth = math.max(
            SettingsProvider.minPlaylistSidebarWidth,
            math.min(
              SettingsProvider.maxPlaylistSidebarWidth,
              constraints.maxWidth - _minContentWidth,
            ),
          );
          final sidebarWidth =
              (_draggingSidebarWidth ?? settings.playlistSidebarWidth).clamp(
                SettingsProvider.minPlaylistSidebarWidth,
                maxSidebarWidth,
              );
          final isResizing = _draggingSidebarWidth != null;

          return Stack(
            children: [
              Row(
                children: [
                  // 竖屏时隐藏歌单列表
                  if (!isPortrait) ...[
                    SizedBox(
                      key: const ValueKey('playlist_sidebar_container'),
                      width: sidebarWidth,
                      child: const PlaylistListWidget(),
                    ),
                    VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: colorScheme.outlineVariant,
                      indent: 0,
                      endIndent: 0,
                    ),
                  ],
                  const Expanded(child: HeadSongListWidget()),
                ],
              ),
              if (!isPortrait)
                Positioned(
                  left: sidebarWidth - _resizeHandleWidth / 2 + 0.5,
                  top: 0,
                  bottom: 0,
                  width: _resizeHandleWidth,
                  child: _buildResizableDividerHandle(
                    colorScheme: colorScheme,
                    settings: settings,
                    currentWidth: sidebarWidth,
                    maxSidebarWidth: maxSidebarWidth,
                    isActive: _isDividerHovered || isResizing,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildResizableDividerHandle({
    required ColorScheme colorScheme,
    required SettingsProvider settings,
    required double currentWidth,
    required double maxSidebarWidth,
    required bool isActive,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _isDividerHovered = true),
      onExit: (_) => setState(() => _isDividerHovered = false),
      child: GestureDetector(
        key: const ValueKey('playlist_sidebar_resize_handle'),
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) {
          setState(() => _draggingSidebarWidth = currentWidth);
        },
        onHorizontalDragUpdate: (details) {
          final next =
              ((_draggingSidebarWidth ?? currentWidth) + details.delta.dx)
                  .clamp(
                    SettingsProvider.minPlaylistSidebarWidth,
                    maxSidebarWidth,
                  );
          setState(() => _draggingSidebarWidth = next);
        },
        onHorizontalDragEnd: (_) =>
            _commitSidebarWidth(settings, maxSidebarWidth),
        onHorizontalDragCancel: () =>
            _commitSidebarWidth(settings, maxSidebarWidth),
        child: Center(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: isActive ? 2 : 0,
            color: isActive
                ? colorScheme.primary.withValues(alpha: 0.7)
                : Colors.transparent,
          ),
        ),
      ),
    );
  }
}

class PlaylistListWidget extends StatefulWidget {
  const PlaylistListWidget({super.key});

  @override
  State<PlaylistListWidget> createState() => _PlaylistListWidgetState();
}

class _PlaylistListWidgetState extends State<PlaylistListWidget> {
  late final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _showAddPlaylistDialog(
    BuildContext context,
    PlaylistContentNotifier notifier,
  ) {
    showDialog(
      context: context,
      builder: (context) => _AddPlaylistDialog(notifier: notifier),
    );
  }

  void _showContextMenu(
    Offset position,
    int? index,
    BuildContext context,
  ) async {
    final RenderBox overlay =
        Overlay.of(context, rootOverlay: true).context.findRenderObject()
            as RenderBox;
    final localPosition = overlay.globalToLocal(position);
    final playlistNotifier = Provider.of<PlaylistContentNotifier>(
      context,
      listen: false,
    );

    final iconColor = Theme.of(context).colorScheme.primary;

    final List<PopupMenuItem<String>> menuItems = [];
    if (index == null) {
      menuItems.add(
        const PopupMenuItem<String>(value: 'add', child: Text('添加歌单')),
      );
    } else {
      final hasSongs =
          playlistNotifier.playlists[index].songFilePaths.isNotEmpty;
      menuItems.add(
        PopupMenuItem<String>(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          value: 'play',
          enabled: hasSongs,
          child: Row(
            children: [
              Icon(
                Icons.play_arrow_rounded,
                color: hasSongs ? iconColor : Theme.of(context).disabledColor,
              ),
              const SizedBox(width: 5),
              const Text("播放歌单"),
            ],
          ),
        ),
      );
      menuItems.add(
        PopupMenuItem<String>(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          value: 'edit',
          child: Row(
            children: [
              Icon(Icons.change_circle_outlined, color: iconColor),
              const SizedBox(width: 5),
              const Text("编辑歌单"),
            ],
          ),
        ),
      );
      menuItems.add(
        PopupMenuItem<String>(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          value: 'delete',
          child: Row(
            children: [
              Icon(Icons.delete_outline, color: iconColor),
              const SizedBox(width: 5),
              const Text("删除歌单"),
            ],
          ),
        ),
      );
      // 如果是基于文件夹的播放列表，添加编辑文件夹选项
      if (playlistNotifier.playlists[index].isFolderBased) {
        menuItems.add(
          PopupMenuItem<String>(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            value: 'editFolders',
            child: Row(
              children: [
                Icon(Icons.folder_outlined, color: iconColor),
                const SizedBox(width: 5),
                const Text("编辑文件夹"),
              ],
            ),
          ),
        );
      }
    }

    final result = await showMenu(
      context: context,
      useRootNavigator: true,
      position: RelativeRect.fromLTRB(
        localPosition.dx,
        localPosition.dy,
        overlay.size.width - localPosition.dx,
        overlay.size.height - localPosition.dy,
      ),
      items: menuItems,
    );

    if (result == 'play' && index != null) {
      await playlistNotifier.playPlaylistAtIndex(index);
    } else if (result == 'add') {
      if (context.mounted) {
        _showAddPlaylistDialog(context, playlistNotifier);
      }
    } else if (result == 'delete' && index != null) {
      await playlistNotifier.deletePlaylist(index);
    } else if (result == 'edit' && index != null) {
      if (context.mounted) {
        _showEditPlaylistDialog(context, index, playlistNotifier);
      }
    } else if (result == 'editFolders' && index != null) {
      if (context.mounted) {
        _showEditFoldersDialog(context, index, playlistNotifier);
      }
    }
  }

  void _showEditPlaylistDialog(
    BuildContext context,
    int index,
    PlaylistContentNotifier notifier,
  ) {
    showDialog(
      context: context,
      builder: (context) =>
          _EditPlaylistDialog(index: index, notifier: notifier),
    );
  }

  @override
  Widget build(BuildContext context) {
    final notifier = context.read<PlaylistContentNotifier>();

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(8.0),
          child: ElevatedButton.icon(
            onPressed: () => _showAddPlaylistDialog(context, notifier),
            icon: const Icon(Icons.add_circle_outline),
            label: const Text('添加歌单'),
          ),
        ),
        Expanded(
          child: Selector<PlaylistContentNotifier, (String, int)>(
            selector: (_, n) => (
              n.playlists
                  .map((e) => '${e.id}:${e.name}:${e.songFilePaths.isNotEmpty}')
                  .join(','),
              n.selectedIndex,
            ),
            builder: (context, data, _) {
              final playlists = notifier.playlists;
              final selectedIndex = notifier.selectedIndex;

              return SilkyScroll(
                controller: _scrollController,
                silkyScrollDuration: ScrollConfig.duration,
                scrollSpeed: ScrollConfig.speed,
                animationCurve: ScrollConfig.curve,
                physics: const AlwaysScrollableScrollPhysics(),
                builder: (context, controller, physics, _) =>
                    ReorderableListView(
                      onReorderItem: (oldIndex, newIndex) {
                        notifier.reorderPlaylist(oldIndex, newIndex);
                      },
                      buildDefaultDragHandles: false,
                      scrollController: controller,
                      physics: physics,
                      children: [
                        for (int index = 0; index < playlists.length; index++)
                          ReorderableDragStartListener(
                            key: ValueKey(playlists[index].id),
                            index: index,
                            child: PlaylistTileWidget(
                              index: index,
                              name: playlists[index].name,
                              isDefault: playlists[index].isDefault,
                              isSelected: selectedIndex == index,
                              isFolderBased: playlists[index].isFolderBased,
                              hasSongs:
                                  playlists[index].songFilePaths.isNotEmpty,
                              onPlay: () => notifier.playPlaylistAtIndex(index),
                              onSecondaryTap: (position) {
                                _showContextMenu(position, index, context);
                              },
                            ),
                          ),
                      ],
                    ),
              );
            },
          ),
        ),
      ],
    );
  }

  void _showEditFoldersDialog(
    BuildContext context,
    int index,
    PlaylistContentNotifier notifier,
  ) {
    final playlist = notifier.playlists[index];
    // 创建一个副本以避免直接修改原始列表
    final List<String> selectedFolders = List<String>.from(
      playlist.folderPaths,
    );

    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: const Text('编辑文件夹'),
              content: SingleChildScrollView(
                child: _FolderManagementWidget(
                  selectedFolders: selectedFolders,
                  onFoldersChanged: () => setState(() {}),
                  listHeight: 150,
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                ElevatedButton(
                  onPressed: () {
                    // 更新播放列表的文件夹路径
                    notifier.updatePlaylistFolders(index, selectedFolders);
                    Navigator.of(context).pop();
                  },
                  child: const Text('保存'),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _FolderManagementWidget extends StatefulWidget {
  final List<String> selectedFolders;
  final VoidCallback onFoldersChanged;
  final double listHeight;

  const _FolderManagementWidget({
    required this.selectedFolders,
    required this.onFoldersChanged,
    this.listHeight = 100,
  });

  @override
  State<_FolderManagementWidget> createState() =>
      _FolderManagementWidgetState();
}

class _FolderManagementWidgetState extends State<_FolderManagementWidget> {
  final TextEditingController _pathController = TextEditingController();
  bool _showPathInput = false;

  @override
  void dispose() {
    _pathController.dispose();
    super.dispose();
  }

  void _addPath(String path) {
    if (path.isNotEmpty) {
      if (!widget.selectedFolders.contains(path)) {
        setState(() {
          widget.selectedFolders.add(path);
        });
        widget.onFoldersChanged();
      }
      _pathController.clear();
      setState(() {
        _showPathInput = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            ElevatedButton.icon(
              onPressed: () async {
                String? folder;
                try {
                  final directory = await FilePicker.pickDirectory(
                    dialogTitle: '请选择文件夹',
                    windowsOptions: const WindowsOptions(
                      lockParentWindow: true,
                    ),
                    linuxOptions: const LinuxOptions(lockParentWindow: true),
                  );
                  folder = directory == null
                      ? null
                      : p.normalize(directory.toFilePath());
                } catch (e) {
                  if (!context.mounted) return;
                  context.read<NotificationService>().error('打开文件夹选择窗口失败：$e');
                  return;
                }
                final selected = folder;
                if (selected != null && selected.isNotEmpty) {
                  if (!widget.selectedFolders.contains(selected)) {
                    setState(() {
                      widget.selectedFolders.add(selected);
                    });
                    widget.onFoldersChanged();
                  }
                }
              },
              icon: const Icon(Icons.folder_open),
              label: const Text('添加文件夹'),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              onPressed: () {
                setState(() {
                  _showPathInput = !_showPathInput;
                });
              },
              icon: Icon(_showPathInput ? Icons.expand_less : Icons.input),
              label: const Text('输入路径'),
            ),
          ],
        ),
        if (_showPathInput) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _pathController,
                  decoration: const InputDecoration(
                    labelText: '文件夹路径',
                    hintText: '请输入绝对路径',
                    border: OutlineInputBorder(),
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                  ),
                  onSubmitted: (value) => _addPath(value),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                onPressed: () => _addPath(_pathController.text),
                icon: const Icon(Icons.check),
              ),
            ],
          ),
        ],
        if (widget.selectedFolders.isNotEmpty) ...[
          const SizedBox(height: 8),
          SizedBox(
            height: widget.listHeight,
            child: Scrollbar(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: List.generate(
                    widget.selectedFolders.length,
                    (index) => ListTile(
                      title: Text(
                        widget.selectedFolders[index],
                        overflow: TextOverflow.ellipsis,
                      ),
                      dense: true,
                      trailing: IconButton(
                        icon: const Icon(Icons.delete, size: 18),
                        onPressed: () {
                          setState(() {
                            widget.selectedFolders.removeAt(index);
                          });
                          widget.onFoldersChanged();
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _AddPlaylistDialog extends StatefulWidget {
  final PlaylistContentNotifier notifier;

  const _AddPlaylistDialog({required this.notifier});

  @override
  State<_AddPlaylistDialog> createState() => _AddPlaylistDialogState();
}

class _AddPlaylistDialogState extends State<_AddPlaylistDialog> {
  final TextEditingController _controller = TextEditingController();
  final List<String> _selectedFolders = [];
  ManagementMode _selectedMode = ManagementMode.manual;
  bool _isCreating = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _handleCreate() async {
    if (_isCreating) return;

    if (_selectedMode == ManagementMode.folder && _selectedFolders.isEmpty) {
      context.read<NotificationService>().info('请选择至少一个文件夹');
      return;
    }

    setState(() => _isCreating = true);

    final bool success;
    if (_selectedMode == ManagementMode.folder) {
      success = await widget.notifier.addPlaylist(
        _controller.text,
        folderPaths: _selectedFolders,
      );
    } else {
      success = await widget.notifier.addPlaylist(_controller.text);
    }

    if (!mounted) return;

    if (success) {
      Navigator.of(context).pop();
    } else {
      setState(() => _isCreating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('添加新歌单'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Focus(
              onFocusChange: (hasFocus) {
                widget.notifier.setDisableHotKeys(hasFocus);
              },
              child: TextField(
                controller: _controller,
                decoration: const InputDecoration(hintText: '输入歌单名称'),
                autofocus: true,
                enabled: !_isCreating,
              ),
            ),
            const SizedBox(height: 16),
            const Text('选择管理模式：'),
            RadioGroup<ManagementMode>(
              groupValue: _selectedMode,
              onChanged: (value) {
                if (_isCreating || value == null) return;
                setState(() {
                  _selectedMode = value;
                });
              },
              child: const Column(
                children: [
                  RadioListTile<ManagementMode>(
                    contentPadding: EdgeInsets.zero,
                    title: Text('手动管理歌单歌曲'),
                    value: ManagementMode.manual,
                  ),
                  RadioListTile<ManagementMode>(
                    contentPadding: EdgeInsets.zero,
                    title: Text('使用文件夹管理歌单'),
                    value: ManagementMode.folder,
                  ),
                ],
              ),
            ),
            if (_selectedMode == ManagementMode.folder) ...[
              const SizedBox(height: 8),
              _FolderManagementWidget(
                selectedFolders: _selectedFolders,
                onFoldersChanged: () => setState(() {}),
              ),
            ],
            if (_isCreating) ...[
              const SizedBox(height: 16),
              const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 8),
                  Text('正在创建歌单...'),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isCreating ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        ElevatedButton(
          onPressed: _isCreating ? null : _handleCreate,
          child: const Text('添加'),
        ),
      ],
    );
  }
}

class _EditPlaylistDialog extends StatefulWidget {
  final int index;
  final PlaylistContentNotifier notifier;

  const _EditPlaylistDialog({required this.index, required this.notifier});

  @override
  State<_EditPlaylistDialog> createState() => _EditPlaylistDialogState();
}

class _EditPlaylistDialogState extends State<_EditPlaylistDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: widget.notifier.playlists[widget.index].name,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑歌单名称'),
      content: Focus(
        onFocusChange: (hasFocus) {
          widget.notifier.setDisableHotKeys(hasFocus);
        },
        child: TextField(
          controller: _controller,
          decoration: const InputDecoration(hintText: '输入新的歌单名称'),
          autofocus: true,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        ElevatedButton(
          onPressed: () {
            final newName = _controller.text.trim();
            if (widget.notifier.editPlaylistName(widget.index, newName)) {
              Navigator.of(context).pop();
            }
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class PlaylistTileWidget extends StatefulWidget {
  final int index;
  final String name;
  final bool isDefault;
  final bool isSelected;
  final bool hasSongs;
  final VoidCallback onPlay;
  final void Function(Offset position) onSecondaryTap;
  final bool isFolderBased;

  const PlaylistTileWidget({
    super.key,
    required this.index,
    required this.name,
    required this.isDefault,
    required this.isSelected,
    required this.hasSongs,
    required this.onPlay,
    required this.onSecondaryTap,
    this.isFolderBased = false,
  });

  @override
  State<PlaylistTileWidget> createState() => _PlaylistTileWidgetState();
}

class _PlaylistTileWidgetState extends State<PlaylistTileWidget> {
  bool _isHovered = false; // 在内部管理自己的悬停状态

  @override
  Widget build(BuildContext context) {
    final notifier = context.read<PlaylistContentNotifier>();
    final colorScheme = Theme.of(context).colorScheme;
    final hidePlaylistIndicator = context.select<SettingsProvider, bool>(
      (s) => s.hidePlaylistIndicator,
    );
    final showIndicator =
        !hidePlaylistIndicator &&
        (widget.isSelected || (_isHovered && widget.hasSongs));

    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      cursor: SystemMouseCursors.click,
      child: Material(
        color: widget.isSelected
            ? colorScheme.primary.withValues(alpha: 0.1)
            : _isHovered
            ? Colors.grey.withValues(alpha: 0.1)
            : Colors.transparent,
        child: Stack(
          alignment: Alignment.centerRight,
          children: [
            InkWell(
              onTap: () => notifier.setSelectedIndex(widget.index),
              onSecondaryTapDown: (details) {
                widget.onSecondaryTap(details.globalPosition);
              },
              child: ListTile(
                title: AnimatedPadding(
                  duration: const Duration(milliseconds: 150),
                  curve: Curves.easeOut,
                  // 选中常驻指示或悬停显示图标时，统一让出右侧最小空间；文件夹图标随之平滑左移不消失
                  padding: EdgeInsets.only(right: showIndicator ? 18.0 : 0.0),
                  child: Row(
                    children: [
                      Expanded(
                        child: AnimatedScale(
                          duration: const Duration(milliseconds: 200),
                          scale: widget.isSelected ? 1.05 : 1.0,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            widget.name,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: widget.isSelected
                                  ? colorScheme.primary
                                  : null,
                            ),
                          ),
                        ),
                      ),
                      if (widget.isFolderBased)
                        const Padding(
                          padding: EdgeInsets.only(left: 2.0),
                          child: Icon(
                            Icons.folder,
                            size: 16,
                            color: Colors.grey,
                          ),
                        ),
                    ],
                  ),
                ),
                selected: widget.isSelected,
              ),
            ),
            if (!hidePlaylistIndicator && (widget.isSelected || widget.hasSongs))
              Positioned(
                right: 6,
                child: _PlaylistInlinePlayIcon(
                  visible: showIndicator,
                  canPlay: widget.hasSongs,
                  isSelected: widget.isSelected,
                  tooltip: '播放歌单 ${widget.name}',
                  onPressed: widget.onPlay,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PlaylistInlinePlayIcon extends StatefulWidget {
  final bool visible;
  final bool canPlay;
  final bool isSelected;
  final String tooltip;
  final VoidCallback onPressed;

  const _PlaylistInlinePlayIcon({
    required this.visible,
    required this.canPlay,
    required this.isSelected,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  State<_PlaylistInlinePlayIcon> createState() =>
      _PlaylistInlinePlayIconState();
}

class _PlaylistInlinePlayIconState extends State<_PlaylistInlinePlayIcon> {
  bool _iconHovered = false;

  @override
  void didUpdateWidget(covariant _PlaylistInlinePlayIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((!widget.visible || !widget.canPlay) && _iconHovered) {
      _iconHovered = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final activeColor = colorScheme.primary;
    final idleColor = widget.isSelected
        ? activeColor.withValues(alpha: 0.78)
        : colorScheme.onSurfaceVariant.withValues(alpha: 0.78);
    final interactive = widget.visible && widget.canPlay;
    final isFlipped = interactive && _iconHovered;

    Widget iconBody = AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        color: isFlipped
            ? activeColor.withValues(alpha: 0.12)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
      ),
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: math.pi, end: isFlipped ? 0.0 : math.pi),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeInOutCubic,
        builder: (context, angle, _) {
          // 翻转进度 0（朝左指示）-> 1（朝右播放），同步过渡颜色
          final progress = (1.0 - angle / math.pi).clamp(0.0, 1.0);
          final iconColor = Color.lerp(idleColor, activeColor, progress);
          final transform = Matrix4.identity()
            ..setEntry(3, 2, 0.002)
            ..rotateY(angle);
          return Transform(
            alignment: Alignment.center,
            transform: transform,
            child: Icon(Icons.play_arrow_rounded, size: 18, color: iconColor),
          );
        },
      ),
    );

    if (interactive) {
      iconBody = Tooltip(
        message: widget.tooltip,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _iconHovered = true),
          onExit: (_) => setState(() => _iconHovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            child: iconBody,
          ),
        ),
      );
    }

    return ExcludeSemantics(
      excluding: !interactive,
      child: IgnorePointer(
        ignoring: !interactive,
        child: Focus(
          canRequestFocus: interactive,
          descendantsAreFocusable: interactive,
          child: AnimatedOpacity(
            opacity: widget.visible ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            child: iconBody,
          ),
        ),
      ),
    );
  }
}

class HeadSongListWidget extends StatefulWidget {
  const HeadSongListWidget({super.key});

  @override
  State<HeadSongListWidget> createState() => _HeadSongListWidgetState();
}

class _HeadSongListWidgetState extends State<HeadSongListWidget> {
  late final ScrollController _scrollController = ScrollController();
  bool _isTitleHovered = false;
  // 定位到当前播放歌曲后，用于让目标条目闪烁一下
  final LocatePulseNotifier _locatePulse = LocatePulseNotifier();

  @override
  void dispose() {
    _scrollController.dispose();
    _locatePulse.dispose();
    super.dispose();
  }

  // 当前歌单中正在播放歌曲的索引，不存在时返回 -1
  int _playingSongIndexInCurrentList(PlaylistContentNotifier notifier) {
    final song = notifier.currentSong;
    if (song == null) return -1;

    if (notifier.isSearching) {
      return notifier.filteredSongs.indexWhere(
        (listSong) => listSong.filePath == song.filePath,
      );
    }
    return notifier.currentPlaylistSongs.indexWhere(
      (listSong) => listSong.filePath == song.filePath,
    );
  }

  // 把正在播放的歌曲滚动到可视区域中部，并触发一次高亮闪烁
  Future<void> _locatePlayingSong() async {
    final notifier = context.read<PlaylistContentNotifier>();
    final index = _playingSongIndexInCurrentList(notifier);
    if (index < 0) return;

    final songs = notifier.isSearching
        ? notifier.filteredSongs
        : notifier.currentPlaylistSongs;

    await scrollToIndexInList(
      controller: _scrollController,
      index: index,
      itemCount: songs.length,
    );

    if (!mounted) return;
    final filePath = notifier.currentSong?.filePath;
    if (filePath != null) {
      _locatePulse.pulse(filePath);
    }
  }

  void _showSortDialog(BuildContext context) async {
    final notifier = context.read<PlaylistContentNotifier>();
    // 如果没有选中歌单或歌单为空，则不显示对话框
    if (notifier.selectedIndex < 0 || notifier.currentPlaylistSongs.isEmpty) {
      context.read<NotificationService>().error('歌单为空或未选中，无法排序');
      return;
    }

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => const SortDialog(),
    );

    if (result != null && context.mounted) {
      await notifier.sortCurrentPlaylist(
        criterion: result['criterion'] as SortCriterion,
        descending: result['descending'] as bool,
      );
    }
  }

  void _showManagePlaylistsDialog(
    BuildContext context,
    PlaylistContentNotifier notifier,
  ) {
    showDialog(
      context: context,
      builder: (context) {
        final colorScheme = Theme.of(context).colorScheme;
        return AlertDialog(
          title: const Text('管理歌单'),
          content: Container(
            width: 320,
            height: 450,
            decoration: BoxDecoration(
              border: Border.all(color: colorScheme.outlineVariant),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const PlaylistListWidget(),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // 只订阅真正需要的数据，避免任何一次 notifyListeners 都重建整个列表页并重算一遍正在播放歌曲的下标
    final notifier = context.read<PlaylistContentNotifier>();
    final isSearching = context.select<PlaylistContentNotifier, bool>(
      (n) => n.isSearching,
    );
    final aspectRatio = MediaQuery.of(context).size.aspectRatio;
    final isPortrait = aspectRatio <= 1.0;
    // 当前列表中正在播放歌曲的位置，-1 表示当前歌单没有正在播放的歌曲
    final playingSongIndex = context.select<PlaylistContentNotifier, int>(
      _playingSongIndexInCurrentList,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16.0, 8.0, 16.0, 0.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            child: isSearching
                // --- 搜索状态下显示的UI ---
                ? TextField(
                    key: const ValueKey('search_field_playlist'),
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: '在当前歌单中搜索歌曲名、歌手名...',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: notifier.stopSearch, // 点击关闭按钮，退出搜索
                      ),
                    ),
                    onChanged: (keyword) {
                      if (notifier.currentDetailViewContext !=
                          DetailViewContext.playlist) {
                        notifier.setViewContextForPlaylist();
                      }
                      notifier.search(keyword);
                    },
                  )
                // --- 正常状态下显示的UI ---
                //
                // 选择器里带上标题栏需要用到的全部状态，
                // 这样就不用再在外层 watch 整个 notifier 了
                : Selector<
                    PlaylistContentNotifier,
                    (String, bool, bool, bool, bool, int, int)
                  >(
                    key: const ValueKey('title_bar_playlist'),
                    selector: (_, notifier) {
                      final hasSelection =
                          notifier.selectedIndex >= 0 &&
                          notifier.selectedIndex < notifier.playlists.length;
                      final playlist = hasSelection
                          ? notifier.playlists[notifier.selectedIndex]
                          : null;
                      return (
                        playlist?.name ?? '无选中歌单',
                        hasSelection,
                        notifier.isMultiSelectMode,
                        playlist?.isFolderBased ?? false,
                        notifier.isWritingReplayGain,
                        notifier.selectedSongs.length,
                        notifier.currentPlaylistSongs.length,
                      );
                    },
                    builder: (context, data, _) {
                      final (
                        playlistName,
                        isPlaylistSelected,
                        isMultiSelectMode,
                        isFolderBased,
                        isWritingReplayGain,
                        selectedSongCount,
                        playlistSongCount,
                      ) = data;
                      return Row(
                        children: [
                          if (isMultiSelectMode) ...[
                            Text(
                              '已选择 $selectedSongCount 首歌曲',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            const SizedBox(width: 16),
                            // 全选/取消全选按钮
                            IconButton(
                              icon: Icon(
                                selectedSongCount == playlistSongCount
                                    ? Icons.deselect
                                    : Icons.select_all,
                              ),
                              tooltip: selectedSongCount == playlistSongCount
                                  ? '取消全选'
                                  : '全选',
                              onPressed: () {
                                if (selectedSongCount == playlistSongCount) {
                                  notifier.deselectAllSongs();
                                } else {
                                  notifier.selectAllSongs();
                                }
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.playlist_add),
                              tooltip: '添加到歌单',
                              onPressed: () =>
                                  _showAddToPlaylistDialog(context),
                            ),
                            IconButton(
                              icon: const Icon(Icons.queue_music),
                              tooltip: '添加到播放队列',
                              onPressed: () async {
                                final selectedSongs = notifier.selectedSongs;
                                if (selectedSongs.isNotEmpty) {
                                  await notifier.addSongsToPlayingQueue(
                                    selectedSongs,
                                  );
                                  notifier.exitMultiSelectMode();
                                }
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.graphic_eq),
                              tooltip: '扫描并写入 ReplayGain 标签',
                              onPressed: isWritingReplayGain
                                  ? null
                                  : () => _showReplayGainDialog(context),
                            ),
                            // 只有不是基于文件夹的歌单才显示删除按钮
                            if (!isFolderBased)
                              IconButton(
                                icon: const Icon(Icons.delete),
                                tooltip: '从列表中移除歌曲',
                                onPressed: () =>
                                    _showDeleteConfirmationDialog(context),
                              ),
                            const Spacer(),
                            IconButton(
                              icon: const Icon(Icons.close),
                              tooltip: '取消多选',
                              onPressed: notifier.exitMultiSelectMode,
                            ),
                          ] else ...[
                            if (isPortrait)
                              PopupMenuButton<int>(
                                tooltip: '切换歌单',
                                offset: const Offset(0, 40),
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  onEnter: (_) =>
                                      setState(() => _isTitleHovered = true),
                                  onExit: (_) =>
                                      setState(() => _isTitleHovered = false),
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: _isTitleHovered
                                          ? Theme.of(context)
                                                .colorScheme
                                                .primary
                                                .withValues(alpha: 0.08)
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 4,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          playlistName,
                                          style: Theme.of(
                                            context,
                                          ).textTheme.titleLarge,
                                        ),
                                        const SizedBox(width: 4),
                                        Icon(
                                          Icons.arrow_drop_down,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.primary,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                itemBuilder: (context) {
                                  final List<PopupMenuEntry<int>> items = [];
                                  items.addAll(
                                    notifier.playlists.asMap().entries.map((
                                      entry,
                                    ) {
                                      final idx = entry.key;
                                      final playlist = entry.value;
                                      final isSelected =
                                          notifier.selectedIndex == idx;
                                      return PopupMenuItem<int>(
                                        value: idx,
                                        child: Row(
                                          children: [
                                            Icon(
                                              playlist.isFolderBased
                                                  ? Icons.folder_outlined
                                                  : Icons.playlist_play,
                                              size: 18,
                                              color: isSelected
                                                  ? Theme.of(
                                                      context,
                                                    ).colorScheme.primary
                                                  : Colors.grey,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                playlist.name,
                                                style: TextStyle(
                                                  color: isSelected
                                                      ? Theme.of(
                                                          context,
                                                        ).colorScheme.primary
                                                      : null,
                                                  fontWeight: isSelected
                                                      ? FontWeight.bold
                                                      : null,
                                                  fontSize: 14,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    }),
                                  );
                                  items.add(const PopupMenuDivider());
                                  items.add(
                                    const PopupMenuItem<int>(
                                      value: -99,
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.settings,
                                            size: 18,
                                            color: Colors.grey,
                                          ),
                                          SizedBox(width: 8),
                                          Text(
                                            '管理歌单...',
                                            style: TextStyle(fontSize: 14),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                  return items;
                                },
                                onSelected: (value) {
                                  if (value == -99) {
                                    _showManagePlaylistsDialog(
                                      context,
                                      notifier,
                                    );
                                  } else {
                                    notifier.setSelectedIndex(value);
                                  }
                                },
                              )
                            else
                              Text(
                                playlistName,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                            const SizedBox(width: 16),
                            // 显示当前歌单歌曲总数
                            if (isPlaylistSelected && playlistSongCount > 0)
                              Text(
                                '共 $playlistSongCount 首',
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            const Spacer(),
                            if (isPlaylistSelected && !isFolderBased)
                              ElevatedButton.icon(
                                onPressed: () => context
                                    .read<PlaylistContentNotifier>()
                                    .pickAndAddSongs(),
                                icon: const Icon(Icons.add_circle_outline),
                                label: const Text('添加歌曲'),
                              ),
                            if (isPlaylistSelected)
                              IconButton(
                                icon: const Icon(Icons.sort),
                                tooltip: '排序歌曲',
                                onPressed: () => _showSortDialog(context),
                              ),
                            // 多选按钮
                            if (isPlaylistSelected)
                              IconButton(
                                icon: const Icon(Icons.check_circle_outline),
                                tooltip: '多选歌曲',
                                onPressed: notifier.enterMultiSelectMode,
                              ),
                            // 新增：搜索按钮
                            if (isPlaylistSelected)
                              IconButton(
                                icon: const Icon(Icons.search),
                                tooltip: '搜索歌曲',
                                onPressed: () {
                                  if (notifier.currentDetailViewContext !=
                                      DetailViewContext.playlist) {
                                    notifier.setViewContextForPlaylist();
                                  }
                                  notifier.startSearch(); // 点击触发搜索
                                },
                              ),
                            // 为基于文件夹的播放列表添加刷新按钮
                            if (isPlaylistSelected && isFolderBased)
                              IconButton(
                                icon: const Icon(Icons.refresh),
                                tooltip: '刷新文件夹内容',
                                onPressed: () =>
                                    notifier.refreshFolderPlaylist(),
                              ),
                          ],
                        ],
                      );
                    },
                  ),
          ),
          const SizedBox(height: 8),
          // 只在列表本身变化时才重建
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child:
                      Selector<
                        PlaylistContentNotifier,
                        (bool, List<Song>, bool, Set<String>, int, bool)
                      >(
                        selector: (_, notifier) {
                          // 根据是否在搜索，决定使用哪个列表
                          final listToShow = notifier.isSearching
                              ? notifier.filteredSongs
                              : notifier.currentPlaylistSongs;

                          return (
                            notifier.isLoadingSongs,
                            listToShow,
                            notifier.isMultiSelectMode,
                            notifier.selectedSongPaths,
                            notifier.selectedIndex,
                            notifier.playlists.isEmpty,
                          );
                        },
                        // shouldRebuild: (previous, next) => previous != next,
                        // Selector 默认的比较已经足够
                        builder: (context, data, _) {
                          final (
                            isLoading,
                            songs,
                            isMultiSelectMode,
                            selectedSongPaths,
                            selectedIndex,
                            isPlaylistsEmpty,
                          ) = data;

                          if (isLoading) {
                            return const Center(
                              child: CircularProgressIndicator(),
                            );
                          }
                          if (selectedIndex == -1) {
                            return Center(
                              child: Text(
                                isPlaylistsEmpty ? '暂无歌单，请先添加歌单' : '请选择一个歌单',
                              ),
                            );
                          }
                          if (songs.isEmpty) {
                            // 根据是否在搜索显示不同的提示
                            return Center(
                              child: Text(isSearching ? '未找到匹配的歌曲' : '此歌单暂无歌曲'),
                            );
                          }

                          // 列表本身
                          return SilkyScroll(
                            controller: _scrollController,
                            silkyScrollDuration: ScrollConfig.duration,
                            scrollSpeed: ScrollConfig.speed,
                            animationCurve: ScrollConfig.curve,
                            builder: (context, controller, physics, _) =>
                                CustomScrollView(
                                  controller: controller,
                                  physics: physics,
                                  slivers: [
                                    SliverReorderableList(
                                      // 固定行高 长列表布局开销大幅下降
                                      itemExtent: songTileExtentOf(context),
                                      proxyDecorator:
                                          (child, index, animation) => Material(
                                            elevation: 4,
                                            borderRadius: BorderRadius.circular(
                                              12,
                                            ),
                                            clipBehavior: Clip.antiAlias,
                                            child: child,
                                          ),
                                      itemCount: songs.length,
                                      itemBuilder: (context, index) {
                                        final song = songs[index];
                                        final currentPlaylist = notifier
                                            .playlists[notifier.selectedIndex];

                                        return SongTileWidget(
                                          key: ValueKey(song.filePath),
                                          song: song,
                                          index: index,
                                          contextPlaylist: currentPlaylist,
                                          locatePulse: _locatePulse,
                                          onTap: () {
                                            if (isMultiSelectMode) {
                                              notifier.toggleSongSelection(
                                                song,
                                              );
                                            } else {
                                              if (notifier.isSearching) {
                                                final playlistIndex = notifier
                                                    .currentPlaylistSongs
                                                    .indexWhere(
                                                      (playlistSong) =>
                                                          playlistSong
                                                              .filePath ==
                                                          song.filePath,
                                                    );
                                                if (playlistIndex != -1) {
                                                  notifier.playSongAtIndex(
                                                    playlistIndex,
                                                  );
                                                }
                                              } else {
                                                notifier.playSongAtIndex(index);
                                              }
                                            }
                                          },
                                          enableContextMenu:
                                              !isMultiSelectMode, // 多选模式下禁用右键菜单
                                        );
                                      },
                                      // 在搜索时禁用拖拽排序功能
                                      onReorderItem: (oldIndex, newIndex) {
                                        final isSearching = context
                                            .read<PlaylistContentNotifier>()
                                            .isSearching;
                                        final isMultiSelectMode = context
                                            .read<PlaylistContentNotifier>()
                                            .isMultiSelectMode;

                                        // 如果正在搜索或多选模式，则不做任何事，直接返回
                                        if (isSearching || isMultiSelectMode) {
                                          return;
                                        }

                                        // 如果不在搜索状态，UI显示的列表就是完整的 currentPlaylistSongs
                                        // 此时的 oldIndex 和 newIndex 是准确的，可以直接使用
                                        context
                                            .read<PlaylistContentNotifier>()
                                            .reorderSong(oldIndex, newIndex);
                                      },
                                    ),
                                  ],
                                ),
                          );
                        },
                      ),
                ),
                // 当前歌单里有正在播放的歌曲时，提供一键定位
                Positioned(
                  right: 0,
                  bottom: 8,
                  child: LocatePlayingSongButton(
                    visible: playingSongIndex >= 0,
                    onPressed: _locatePlayingSong,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showDeleteConfirmationDialog(BuildContext context) {
    final notifier = context.read<PlaylistContentNotifier>();
    if (notifier.selectedSongs.isEmpty) {
      context.read<NotificationService>().info('未选择任何歌曲');
      return;
    }

    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('移除歌曲'),
          content: Text('确定要从列表中移除选中的 ${notifier.selectedSongs.length} 首歌曲吗？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            ElevatedButton(
              onPressed: () {
                notifier.removeSelectedSongs();
                Navigator.of(context).pop();
              },
              child: const Text('移除'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showReplayGainDialog(BuildContext context) async {
    final notifier = context.read<PlaylistContentNotifier>();
    final selectedCount = notifier.selectedSongs.length;
    if (selectedCount == 0) {
      context.read<NotificationService>().info('未选择任何歌曲');
      return;
    }

    final targetLufs = await showDialog<double>(
      context: context,
      builder: (BuildContext context) {
        double selectedTarget = -16.0;

        return StatefulBuilder(
          builder: (context, setState) {
            return AlertDialog(
              title: const Text('扫描并写入 ReplayGain 标签'),
              content: StatefulBuilder(
                builder: (BuildContext context, StateSetter dialogSetState) {
                  return RadioGroup<double>(
                    groupValue: selectedTarget,
                    onChanged: (value) {
                      if (value != null) {
                        dialogSetState(() => selectedTarget = value);
                      }
                    },
                    child: const Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('选择期望的响度基准线：'),
                        SizedBox(height: 12),
                        RadioListTile<double>(
                          value: -14.0,
                          title: Text('-14.0 LUFS'),
                          subtitle: Text('现代流行/电音'),
                        ),
                        RadioListTile<double>(
                          value: -16.0,
                          title: Text('-16.0 LUFS'),
                          subtitle: Text('大多流媒体标准'),
                        ),
                        RadioListTile<double>(
                          value: -18.0,
                          title: Text('-18.0 LUFS'),
                          subtitle: Text('ReplayGain 规范'),
                        ),
                        SizedBox(height: 12),
                        Text('这将会物理修改选中的音频文件标签'),
                      ],
                    ),
                  );
                },
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(selectedTarget),
                  child: Text('开始扫描($selectedCount首)'),
                ),
              ],
            );
          },
        );
      },
    );

    if (targetLufs == null || !context.mounted) {
      return;
    }

    // 不在此处await，以让 UI 继续执行弹出进度框
    context.read<PlaylistContentNotifier>().writeReplayGainTagsForSelectedSongs(
      targetLufs: targetLufs,
    );

    if (!context.mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false, // 必须等待或完成后点击关闭
      builder: (BuildContext dialogContext) {
        return Consumer<PlaylistContentNotifier>(
          builder: (context, playlistNotifier, child) {
            final total = playlistNotifier.replayGainTotal;
            final current = playlistNotifier.replayGainCurrent;
            final isDone = !playlistNotifier.isWritingReplayGain;
            final progress = total > 0 ? current / total : 0.0;
            final title = isDone ? 'ReplayGain 扫描完成' : '正在扫描并写入 ReplayGain...';

            return AlertDialog(
              title: Text(title),
              content: SizedBox(
                width: 400,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!isDone) ...[
                      LinearProgressIndicator(
                        value: progress,
                        backgroundColor: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest
                            .withValues(alpha: 0.3),
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('进度: $current / $total'),
                          Text('${(progress * 100).toStringAsFixed(0)}%'),
                        ],
                      ),
                      if (playlistNotifier
                          .replayGainCurrentTitle
                          .isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          '正在处理: ${playlistNotifier.replayGainCurrentTitle}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ] else ...[
                      Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline,
                            color: Theme.of(context).colorScheme.primary,
                            size: 28,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '处理完成：成功 ${total - playlistNotifier.replayGainFailures.length} 首，失败/跳过 ${playlistNotifier.replayGainFailures.length} 首',
                          ),
                        ],
                      ),
                    ],
                    if (playlistNotifier.replayGainFailures.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      const Text('失败/跳过列表:'),
                      const SizedBox(height: 8),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 150),
                        width: double.maxFinite,
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: Theme.of(context).colorScheme.outlineVariant,
                          ),
                          borderRadius: BorderRadius.circular(8),
                          color: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest
                              .withValues(alpha: 0.1),
                        ),
                        child: ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: playlistNotifier.replayGainFailures.length,
                          itemBuilder: (context, index) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: 4.0,
                                horizontal: 8.0,
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.error_outline,
                                    size: 14,
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      playlistNotifier
                                          .replayGainFailures[index],
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.error,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                if (isDone)
                  ElevatedButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('关闭'),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  void _showAddToPlaylistDialog(BuildContext context) {
    final notifier = context.read<PlaylistContentNotifier>();
    if (notifier.selectedSongs.isEmpty) {
      context.read<NotificationService>().info('未选择任何歌曲');
      return;
    }

    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('添加到歌单'),
          content: Selector<PlaylistContentNotifier, List<Playlist>>(
            selector: (context, notifier) => notifier.playlists,
            builder: (context, playlists, _) {
              final scrollController = ScrollController();
              final currentPlaylistIndex = notifier.selectedIndex;
              final currentPlaylist = currentPlaylistIndex >= 0
                  ? playlists[currentPlaylistIndex]
                  : null;

              final targetPlaylists = playlists.where((playlist) {
                // 排除当前歌单和基于文件夹的歌单
                return playlist != currentPlaylist && !playlist.isFolderBased;
              }).toList();

              if (targetPlaylists.isEmpty) {
                return const Text('没有可添加的歌单');
              }

              return Container(
                width: 300,
                constraints: const BoxConstraints(maxHeight: 300),
                child: Scrollbar(
                  controller: scrollController,
                  child: ListView.builder(
                    shrinkWrap: true,
                    controller: scrollController,
                    itemCount: targetPlaylists.length,
                    itemBuilder: (context, index) {
                      final playlist = targetPlaylists[index];
                      return ListTile(
                        title: Text(playlist.name),
                        onTap: () async {
                          // 添加歌曲到选中的歌单
                          final selectedSongs = notifier.selectedSongs;
                          final playlistIndex = playlists.indexOf(playlist);

                          if (playlistIndex != -1) {
                            await notifier.addSongsToPlaylist(
                              playlistIndex,
                              selectedSongs.map((s) => s.filePath).toList(),
                            );

                            if (context.mounted) {
                              Navigator.of(context).pop();
                              notifier.exitMultiSelectMode();
                            }
                          }
                        },
                      );
                    },
                  ),
                ),
              );
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
  }
}

class SongTileWidget extends StatefulWidget {
  final Song song;
  final int index;
  final VoidCallback? onTap;
  final Playlist contextPlaylist;
  // 控制右键菜单是否显示
  final bool enableContextMenu;
  // 定位到当前播放歌曲时的高亮通知
  final LocatePulseNotifier? locatePulse;

  const SongTileWidget({
    super.key,
    required this.song,
    required this.index,
    this.onTap,
    required this.contextPlaylist,
    this.enableContextMenu = true,
    this.locatePulse,
  });

  @override
  State<SongTileWidget> createState() => _SongTileWidgetState();
}

class _SongTileWidgetState extends State<SongTileWidget>
    with SingleTickerProviderStateMixin {
  bool _isHovered = false;

  // 命中“定位到当前播放歌曲”时播放一次的高亮动画
  late final AnimationController _locateFlashController;

  @override
  void initState() {
    super.initState();
    _locateFlashController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      reverseDuration: const Duration(milliseconds: 640),
    );
    _syncLocatePulse(null, widget.locatePulse);
  }

  @override
  void didUpdateWidget(covariant SongTileWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.locatePulse != widget.locatePulse) {
      _syncLocatePulse(oldWidget.locatePulse, widget.locatePulse);
    }
  }

  @override
  void dispose() {
    widget.locatePulse?.removeListener(_handleLocatePulse);
    _locateFlashController.dispose();
    super.dispose();
  }

  // 挂载 / 卸载高亮监听
  void _syncLocatePulse(
    LocatePulseNotifier? oldNotifier,
    LocatePulseNotifier? newNotifier,
  ) {
    oldNotifier?.removeListener(_handleLocatePulse);
    newNotifier?.addListener(_handleLocatePulse);
  }

  void _handleLocatePulse() {
    if (widget.locatePulse?.songPath != widget.song.filePath) return;

    // 条目被回收或用户重新定位时动画会被打断，不用管就可以
    _locateFlashController
        .forward(from: 0)
        .orCancel
        .then((_) {
          if (mounted) {
            _locateFlashController.reverse();
          }
        })
        .catchError((Object _) {});
  }

  // issue #127
  Widget _buildCover() {
    return SongCoverBuilder(
      filePath: widget.song.filePath,
      builder: (context, cover) {
        if (cover == null || cover.isEmpty) {
          return const Icon(Icons.music_note, size: 40, color: Colors.grey);
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Image.memory(
            cacheWidth: 100,
            cover,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (context, error, stackTrace) {
              return const Icon(Icons.music_note, size: 40, color: Colors.grey);
            },
          ),
        );
      },
    );
  }

  void _showSongContextMenu(
    Offset position,
    PlaylistContentNotifier playlistNotifier,
  ) async {
    final notifier = context.read<PlaylistContentNotifier>();
    final overlay =
        Overlay.of(context, rootOverlay: true).context.findRenderObject()
            as RenderBox;
    final localPosition = overlay.globalToLocal(position);
    final rootNavigator = Navigator.of(context, rootNavigator: true);
    final colorScheme = Theme.of(context).colorScheme;
    final iconColor = colorScheme.primary.withValues(alpha: 0.8);

    final isFolderBasedPlaylist =
        notifier.playlists.isNotEmpty &&
            notifier.selectedIndex >= 0 &&
            notifier.selectedIndex < notifier.playlists.length
        ? notifier.playlists[notifier.selectedIndex].isFolderBased
        : false;

    final individualArtists = notifier.getIndividualArtists(widget.song.artist);

    final result = await showMenu<String>(
      context: context,
      useRootNavigator: true,
      elevation: 6,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      position: RelativeRect.fromLTRB(
        localPosition.dx,
        localPosition.dy,
        overlay.size.width - localPosition.dx,
        overlay.size.height - localPosition.dy,
      ),
      items: <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          enabled: false,
          padding: EdgeInsets.zero,
          height: 48,
          child: Container(
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(12),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                // IconButton(
                //   tooltip: '置于顶部',
                //   icon: Icon(Icons.arrow_circle_up_rounded, color: iconColor),
                //   onPressed: () => Navigator.pop(context, 'moveToTop'),
                // ),
                IconButton(
                  tooltip: '添加到播放队列',
                  icon: Icon(
                    Icons.playlist_add_circle_outlined,
                    color: iconColor,
                  ),
                  onPressed: () => rootNavigator.pop('addToQueue'),
                ),
                IconButton(
                  tooltip: '作为下一首播放',
                  icon: Icon(
                    Icons.play_circle_outline_outlined,
                    color: iconColor,
                  ),
                  onPressed: () => rootNavigator.pop('nextSong'),
                ),
                IconButton(
                  tooltip: '显示文件',
                  icon: Icon(Icons.folder_outlined, color: iconColor),
                  onPressed: () => rootNavigator.pop('showInExplorer'),
                ),
                // 添加到歌单按钮
                IconButton(
                  tooltip: '添加到歌单',
                  icon: Icon(Icons.playlist_add, color: iconColor),
                  onPressed: () => rootNavigator.pop('addToPlaylist'),
                ),
                if (!isFolderBasedPlaylist)
                  IconButton(
                    tooltip: '移除歌曲',
                    icon: Icon(
                      Icons.delete_outline_outlined,
                      color: colorScheme.error.withValues(alpha: 0.8),
                    ),
                    onPressed: () => rootNavigator.pop('deleteSong'),
                  ),
              ],
            ),
          ),
        ),

        PopupMenuItem<String>(
          value: 'goToSongDetails',
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Icon(Icons.info_outline, size: 20, color: iconColor),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '查看歌曲详情',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: colorScheme.onSurface),
                ),
              ),
            ],
          ),
        ),

        PopupMenuItem<String>(
          value: 'goToAlbum',
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Icon(Icons.album_outlined, size: 20, color: iconColor),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '转到专辑: ${widget.song.album}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: colorScheme.onSurface),
                ),
              ),
            ],
          ),
        ),

        if (individualArtists.length == 1)
          PopupMenuItem<String>(
            value: 'goToArtist_${individualArtists[0]}',
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(Icons.person_outline, size: 20, color: iconColor),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '转到歌手: ${individualArtists[0]}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          PopupMenuItem<String>(
            enabled: false,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 4.0),
                  child: Icon(Icons.person_outline, size: 20, color: iconColor),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: individualArtists
                        .map(
                          (artist) => InkWell(
                            borderRadius: BorderRadius.circular(16),
                            mouseCursor: SystemMouseCursors.click,
                            onTap: () =>
                                rootNavigator.pop('goToArtist_$artist'),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: colorScheme.primaryContainer.withValues(
                                  alpha: 0.4,
                                ),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: colorScheme.primary.withValues(
                                    alpha: 0.2,
                                  ),
                                ),
                              ),
                              child: Text(
                                artist,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colorScheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ],
            ),
          ),
      ],
    );

    if (!mounted || result == null) return;

    // if (result == 'moveToTop') {
    //   final isAllSongsContext =
    //       widget.contextPlaylist.id == notifier.allSongsVirtualPlaylist.id;
    //   // 根据页面判断调用哪个方法
    //   if (isAllSongsContext) {
    //     await notifier.moveSongToTopInAllSongs(widget.index);
    //   } else {
    //     await notifier.moveSongToTop(widget.index);
    //   }
    // } else
    if (result == 'addToQueue') {
      // 添加到播放队列
      await notifier.addToPlayingQueue(widget.song);
    } else if (result == 'nextSong') {
      // 作为下一首播放
      await notifier.addToPlayingQueueNext(widget.song);
    } else if (result == 'deleteSong') {
      // 判断当前 widget 是在哪个上下文中
      final isAllSongsContext =
          widget.contextPlaylist.id == notifier.allSongsVirtualPlaylist.id;

      if (isAllSongsContext) {
        // 如果在全部歌曲页面，就从所有歌单中删除
        await notifier.removeSongFromAllPlaylists(
          widget.song.filePath,
          songTitle: widget.song.title,
        );
      } else {
        // 如果在具体的歌单页面，只从当前歌单删除
        // 检查是否在搜索模式下
        if (notifier.isSearching) {
          // 在搜索模式下，需要根据歌曲路径找到它在原始列表中的索引
          final actualIndex = notifier.currentPlaylistSongs.indexWhere(
            (song) => song.filePath == widget.song.filePath,
          );
          if (actualIndex != -1) {
            await notifier.removeSongFromCurrentPlaylist(actualIndex);
          }
        } else {
          // 非搜索模式下，直接使用widget.index
          await notifier.removeSongFromCurrentPlaylist(widget.index);
        }
      }

      // messenger.showSnackBar(SnackBar(content: Text('已删除歌曲：$songTitle')));
    } else if (result == 'showInExplorer') {
      try {
        final directory = File(widget.song.filePath).parent.path;

        if (Platform.isWindows) {
          await Process.run('explorer', ['/select,', widget.song.filePath]);
        } else if (Platform.isMacOS) {
          // 对于MacOS的支持
          await Process.run('open', ['-R', widget.song.filePath]);
        } else if (Platform.isLinux) {
          await Process.run('xdg-open', [directory]);
        }
      } catch (e) {
        if (mounted) {
          context.read<NotificationService>().error('打开文件位置失败');
        }
      }
    } else if (result == 'goToSongDetails') {
      final settings = context.read<SettingsProvider>();
      if (settings.hiddenPages.contains('歌曲详情信息')) {
        context.read<NotificationService>().info('歌曲详情页已被隐藏，无法跳转');
        return;
      }
      notifier.setViewingSong(widget.song);
      if (context.mounted) {
        context.read<NavigationNotifier>().pushRoute('/song_details');
      }
    } else if (result == 'goToAlbum') {
      final settings = context.read<SettingsProvider>();
      if (settings.hiddenPages.contains('专辑')) {
        context.read<NotificationService>().info('专辑页已被隐藏，无法跳转');
        return;
      }
      notifier.setActiveAlbumView(widget.song.album);
      if (context.mounted) {
        context.read<NavigationNotifier>().pushRoute('/albums');
      }
    } else if (result.startsWith('goToArtist_')) {
      final settings = context.read<SettingsProvider>();
      if (settings.hiddenPages.contains('歌手')) {
        context.read<NotificationService>().info('歌手页已被隐藏，无法跳转');
        return;
      }
      final artist = result.substring('goToArtist_'.length);
      notifier.setActiveArtistView(artist);
      if (context.mounted) {
        context.read<NavigationNotifier>().pushRoute('/artists');
      }
      // 添加到歌单：弹出歌单选择对话框，用户选择目标歌单后调用 addSongsToPlaylistById
    } else if (result == 'addToPlaylist') {
      _showSelectPlaylistDialog(context, notifier, [widget.song.filePath]);
    }
  }

  /// 弹出歌单选择对话框，将指定歌曲路径添加到用户选择的歌单中。
  ///
  /// [songPaths] 是要添加的歌曲文件路径列表，支持单曲或多曲。
  /// 会排除当前所在歌单和基于文件夹的歌单
  void _showSelectPlaylistDialog(
    BuildContext context,
    PlaylistContentNotifier notifier,
    List<String> songPaths,
  ) {
    showDialog(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('添加到歌单'),
          content: Selector<PlaylistContentNotifier, List<Playlist>>(
            selector: (context, notifier) => notifier.playlists,
            builder: (context, playlists, _) {
              final scrollController = ScrollController();
              final currentPlaylistIndex = notifier.selectedIndex;
              final currentPlaylist = currentPlaylistIndex >= 0
                  ? playlists[currentPlaylistIndex]
                  : null;

              // 过滤出可选的目标歌单：排除当前歌单和文件夹歌单
              final targetPlaylists = playlists.where((playlist) {
                return playlist != currentPlaylist && !playlist.isFolderBased;
              }).toList();

              if (targetPlaylists.isEmpty) {
                return const Text('没有可添加的歌单');
              }

              return Container(
                width: 300,
                constraints: const BoxConstraints(maxHeight: 300),
                child: Scrollbar(
                  controller: scrollController,
                  child: ListView.builder(
                    shrinkWrap: true,
                    controller: scrollController,
                    itemCount: targetPlaylists.length,
                    itemBuilder: (context, index) {
                      final playlist = targetPlaylists[index];
                      return ListTile(
                        title: Text(playlist.name),
                        onTap: () async {
                          // 调用 API 添加歌曲到目标歌单，返回实际新增数量
                          final addedCount = await notifier
                              .addSongsToPlaylistById(playlist.id, songPaths);
                          if (dialogContext.mounted) {
                            Navigator.of(dialogContext).pop();
                            // 根据返回值给出不同提示
                            if (addedCount > 0) {
                              dialogContext.read<NotificationService>().info(
                                '已添加到歌单「${playlist.name}」',
                              );
                            } else {
                              dialogContext.read<NotificationService>().info(
                                '歌曲已存在于歌单「${playlist.name}」',
                              );
                            }
                          }
                        },
                      );
                    },
                  ),
                ),
              );
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final notifier = context.read<PlaylistContentNotifier>();
    final settings = context.watch<SettingsProvider>();

    // 监听多选模式和选中歌曲的变化
    final isMultiSelectMode = context.select<PlaylistContentNotifier, bool>(
      (n) => n.isMultiSelectMode,
    );
    final isSelected = context.select<PlaylistContentNotifier, bool>(
      (n) => n.selectedSongPaths.contains(widget.song.filePath),
    );

    final isPlaying = context.select<PlaylistContentNotifier, bool>((n) {
      // 条件1：播放器必须有正在播放的歌曲和上下文
      if (n.currentSong == null || n.playingPlaylist == null) {
        return false;
      }

      // 条件2：正在播放的歌曲，必须是当前这个 SongTileWidget 代表的歌曲 (通过路径判断)
      final bool isThisSong = n.currentSong!.filePath == widget.song.filePath;

      // 条件3：正在播放的歌曲的上下文，必须和当前 SongTileWidget 所在的上下文一致 (通过ID判断)
      final bool isThisContext =
          n.playingPlaylist!.id == widget.contextPlaylist.id;

      // 必须同时满足歌曲匹配和上下文匹配
      return isThisSong && isThisContext;
    });

    return Material(
      color: Colors.transparent,
      child: MouseRegion(
        onEnter: (_) => setState(() => _isHovered = true),
        onExit: (_) => setState(() => _isHovered = false),
        child: ReorderableDragStartListener(
          index: widget.index,
          child: InkWell(
            onTap: widget.onTap,
            onSecondaryTapDown: (details) {
              // 根据 enableContextMenu 参数决定是否显示右键菜单
              if (widget.enableContextMenu) {
                _showSongContextMenu(details.globalPosition, notifier);
              }
            },
            borderRadius: BorderRadius.circular(8),

            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              decoration: BoxDecoration(
                color: _isHovered
                    ? colorScheme.onSurface.withValues(alpha: 0.1)
                    : isPlaying
                    ? colorScheme.primary.withValues(alpha: 0.1)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              child: AnimatedBuilder(
                animation: _locateFlashController,
                builder: (context, child) {
                  // 定位到当前播放歌曲时闪烁一下，便于在长列表中辨认
                  final double flash = _locateFlashController.value;
                  return Container(
                    foregroundDecoration: flash > 0
                        ? BoxDecoration(
                            color: colorScheme.primary.withValues(
                              alpha: 0.28 * flash,
                            ),
                            borderRadius: BorderRadius.circular(8),
                          )
                        : null,
                    child: child,
                  );
                },
                child: ListTile(
                  leading: SizedBox(
                    width: 50,
                    height: 50,
                    child: _buildCover(),
                  ),
                  title: Text(
                    widget.song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    settings.showAlbumName
                        ? '${widget.song.artist} - ${widget.song.album}'
                        : widget.song.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isMultiSelectMode) ...[
                        Theme(
                          data: Theme.of(context).copyWith(
                            unselectedWidgetColor: Theme.of(
                              context,
                            ).primaryColor.withValues(alpha: 0.5),
                          ),
                          child: Checkbox(
                            value: isSelected,
                            onChanged: null, // 由onTap统一处理
                            activeColor: colorScheme.primary,
                            checkColor: Theme.of(context).colorScheme.onPrimary,
                          ),
                        ),
                      ] else ...[
                        if (widget.song.duration != null)
                          Text(
                            formatDuration(
                              widget.song.duration!,
                              padMinutesWhenUnderHour: false,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

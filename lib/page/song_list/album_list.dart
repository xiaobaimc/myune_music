import 'package:material_ui/material_ui.dart';
import '../../layout/navigation_notifier.dart';
import 'package:provider/provider.dart';
import 'package:silky_scroll/silky_scroll.dart';
import '../../theme/scroll_config.dart';
import '../playlist/playlist_content_notifier.dart';
import '../playlist/playlist_content_widget.dart';
import '../../widgets/song_cover.dart';
import '../../widgets/single_line_lyrics.dart';
import '../../widgets/hover_play_button.dart';
import '../../widgets/library_sort_dialog.dart';
import 'album_detail_view.dart';
import 'library_group_sort.dart';
import '../../services/pinyin_cache.dart';
import '../../services/notification_service.dart';
import '../playlist/playlist_models.dart';
import '../setting/settings_provider.dart';
import '../../widgets/custom_background_layer.dart';

class AlbumList extends StatefulWidget {
  const AlbumList({super.key});

  @override
  State<AlbumList> createState() => _AlbumListState();
}

class _AlbumListState extends State<AlbumList> {
  late final ScrollController _scrollController = ScrollController();
  double _savedScrollOffset = 0.0;
  bool _prevShowAlbumDetail = false;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  bool _isSearching = false;
  String _searchKeyword = '';

  List<String>? _cachedSortedAlbums;
  Map<String, int?> _cachedAlbumYears = const {};
  int _lastLibraryVersion = -1;
  LibraryGroupSortOption? _lastSortOption;
  List<Song>? _lastYearScanSongs;

  void _closeAlbumDetail() {
    final notifier = context.read<PlaylistContentNotifier>();
    final navNotifier = context.read<NavigationNotifier>();

    if (notifier.isSearching) {
      notifier.stopSearch();
    }
    notifier.clearActiveDetailView();

    if (navNotifier.canPop) {
      navNotifier.popRoute();
    }
  }

  void _resetScrollToTop() {
    _savedScrollOffset = 0.0;
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  void _requestYearScan(PlaylistContentNotifier notifier) {
    if (!notifier.allSongsLoaded || notifier.isScanningYearTags) {
      return;
    }
    final songs = notifier.allSongs;
    if (identical(songs, _lastYearScanSongs)) {
      return;
    }
    _lastYearScanSongs = songs;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<PlaylistContentNotifier>().ensureYearTagsLoaded();
    });
  }

  Future<void> _showSortDialog(BuildContext context) async {
    final notifier = context.read<PlaylistContentNotifier>();
    if (notifier.songsByAlbum.isEmpty) {
      context.read<NotificationService>().error('没有专辑可以排序');
      return;
    }

    final result = await showDialog<LibraryGroupSortOption>(
      context: context,
      builder: (context) => LibrarySortDialog(
        title: '排序专辑',
        nameLabel: '按专辑名',
        fields: albumGroupSortFields,
        initialOption: notifier.albumListSort,
      ),
    );

    if (result != null && mounted) {
      await notifier.setAlbumListSort(result);
      _resetScrollToTop();
    }
  }

  List<String> _getSortedAlbums(
    PlaylistContentNotifier notifier,
    Map<String, List<Song>> albums,
  ) {
    final version = notifier.libraryDataVersion;
    final sortOption = notifier.albumListSort;
    if (_cachedSortedAlbums == null ||
        _lastLibraryVersion != version ||
        _lastSortOption != sortOption) {
      _lastLibraryVersion = version;
      _lastSortOption = sortOption;
      _cachedAlbumYears = LibraryGroupSorter.computeAlbumYears(albums);
      _cachedSortedAlbums = LibraryGroupSorter.sortGroups(
        groups: albums,
        option: sortOption,
        modifiedMsLookup: notifier.getSongModifiedMs,
        precomputedAlbumYears: _cachedAlbumYears,
      );
    }
    return _cachedSortedAlbums!;
  }

  String _albumSubtitle(int? year, int songCount) {
    if (year != null) {
      return '$year · 共 $songCount 首';
    }
    return '共 $songCount 首歌曲';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notifier = context.read<PlaylistContentNotifier>();
    final showAlbumDetail =
        notifier.currentDetailViewContext == DetailViewContext.album;

    if (!showAlbumDetail && _prevShowAlbumDetail && _savedScrollOffset > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_savedScrollOffset);
          _savedScrollOffset = 0.0;
        }
      });
    }
    _prevShowAlbumDetail = showAlbumDetail;
  }

  @override
  Widget build(BuildContext context) {
    final notifier = context.watch<PlaylistContentNotifier>();
    final settings = context.watch<SettingsProvider>();
    final showAlbumDetail =
        notifier.currentDetailViewContext == DetailViewContext.album;

    _requestYearScan(notifier);

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 260),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) {
        final offsetAnimation = Tween<Offset>(
          begin: const Offset(0.03, 0),
          end: Offset.zero,
        ).animate(animation);
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(position: offsetAnimation, child: child),
        );
      },
      child: showAlbumDetail
          ? AlbumDetailView(
              key: const ValueKey('album_detail'),
              onBack: _closeAlbumDetail,
            )
          : Column(
              key: const ValueKey('album_grid'),
              children: [
                AppBar(
                  title: const SingleLineLyricView(
                    maxLinesPerLyric: 2,
                    textAlign: TextAlign.left,
                    alignment: Alignment.topLeft,
                  ),
                  backgroundColor:
                      CustomBackgroundSurfaces.transparentWhenEnabled(
                        settings,
                        Theme.of(context).colorScheme.surface,
                      ),
                  surfaceTintColor: Colors.transparent,
                ),
                const Divider(height: 1, thickness: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16.0,
                    vertical: 6.0,
                  ),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    child: _isSearching
                        // --- 搜索状态 ---
                        ? TextField(
                            key: const ValueKey('album_search_field'),
                            autofocus: true,
                            onChanged: (value) =>
                                setState(() => _searchKeyword = value),
                            decoration: InputDecoration(
                              hintText: '搜索专辑名称...',
                              prefixIcon: const Icon(Icons.search),
                              suffixIcon: IconButton(
                                icon: const Icon(Icons.close),
                                onPressed: () => setState(() {
                                  _isSearching = false;
                                  _searchKeyword = '';
                                }),
                              ),
                            ),
                          )
                        // --- 常规状态 ---
                        : Row(
                            key: const ValueKey('album_title_bar'),
                            children: [
                              const Text('专辑', style: TextStyle(fontSize: 22)),
                              const SizedBox(width: 16),
                              Text(
                                '共 ${notifier.songsByAlbum.keys.length} 张',
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                              const Spacer(),
                              IconButton(
                                icon: Icon(
                                  notifier.hideSingleSongAlbums
                                      ? Icons.filter_alt_off_outlined
                                      : Icons.filter_alt_outlined,
                                  color: notifier.hideSingleSongAlbums
                                      ? Theme.of(context).colorScheme.primary
                                      : null,
                                ),
                                tooltip: notifier.hideSingleSongAlbums
                                    ? '显示所有专辑'
                                    : '隐藏只有单首歌曲的专辑',
                                onPressed: () =>
                                    notifier.toggleHideSingleSongAlbums(),
                              ),
                              IconButton(
                                icon: Icon(
                                  notifier.isAlbumGridView
                                      ? Icons.view_list_outlined
                                      : Icons.grid_view_outlined,
                                ),
                                tooltip: notifier.isAlbumGridView
                                    ? '切换为列表视图'
                                    : '切换为网格视图',
                                onPressed: () {
                                  notifier.toggleAlbumViewMode();
                                  _resetScrollToTop();
                                },
                              ),
                              IconButton(
                                icon: Icon(
                                  Icons.sort,
                                  color: notifier.albumListSort.isDefault
                                      ? null
                                      : Theme.of(context).colorScheme.primary,
                                ),
                                tooltip:
                                    '排序专辑（当前：${notifier.albumListSort.summary(nameShortLabel: '专辑名')}）',
                                onPressed: () => _showSortDialog(context),
                              ),
                              IconButton(
                                icon: const Icon(Icons.search),
                                tooltip: '搜索专辑',
                                onPressed: () =>
                                    setState(() => _isSearching = true),
                              ),
                            ],
                          ),
                  ),
                ),
                if (notifier.isScanningYearTags)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            notifier.yearScanTotal > 0
                                ? '正在读取专辑年份标签 ${notifier.yearScanDone}/${notifier.yearScanTotal}'
                                : '正在读取专辑年份标签...',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        SizedBox(
                          width: 160,
                          child: LinearProgressIndicator(
                            value: notifier.yearScanTotal > 0
                                ? notifier.yearScanDone /
                                      notifier.yearScanTotal
                                : null,
                            minHeight: 4,
                          ),
                        ),
                      ],
                    ),
                  ),

                // 列表部分
                Expanded(
                  child: Material(
                    color: CustomBackgroundSurfaces.materialColor(settings),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: Builder(
                        builder: (context) {
                          final albums = notifier.songsByAlbum;
                          // 使用缓存的排序结果
                          var albumNames = _getSortedAlbums(
                            notifier,
                            albums,
                          ).toList();

                          // 应用搜索过滤逻辑（支持拼音搜索）
                          if (_searchKeyword.isNotEmpty) {
                            final lowerKeyword = _searchKeyword.toLowerCase();
                            final isLatin = RegExp(
                              r'^[a-z0-9]+$',
                            ).hasMatch(lowerKeyword);
                            albumNames = albumNames.where((name) {
                              // 直接字符串匹配
                              if (name.toLowerCase().contains(lowerKeyword)) {
                                return true;
                              }
                              // 拼音匹配（仅拉丁字符输入时）
                              if (isLatin) {
                                final pinyin = PinyinCache.instance
                                    .getFullPinyin(name);
                                if (pinyin.contains(lowerKeyword)) return true;
                                final initials = PinyinCache.instance
                                    .getInitials(name);
                                if (initials.contains(lowerKeyword)) {
                                  return true;
                                }
                              }
                              return false;
                            }).toList();
                          }

                          // 应用单曲专辑过滤逻辑
                          if (notifier.hideSingleSongAlbums) {
                            albumNames = albumNames.where((name) {
                              return albums[name]!.length > 1;
                            }).toList();
                          }

                          if (albumNames.isEmpty) {
                            return Center(
                              child: Text(
                                _isSearching ? '未找到匹配的专辑' : '没有找到任何专辑',
                              ),
                            );
                          }

                          return SilkyScroll(
                            controller: _scrollController,
                            silkyScrollDuration: ScrollConfig.duration,
                            scrollSpeed: ScrollConfig.speed,
                            animationCurve: ScrollConfig.curve,
                            builder: (context, controller, physics, _) =>
                                notifier.isAlbumGridView
                                ? GridView.builder(
                                    key: const ValueKey('album_grid_view'),
                                    controller: controller,
                                    physics: physics,
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      0,
                                      16,
                                      8,
                                    ),
                                    gridDelegate:
                                        const SliverGridDelegateWithMaxCrossAxisExtent(
                                          maxCrossAxisExtent: 200,
                                          childAspectRatio: 0.8,
                                          crossAxisSpacing: 16,
                                          mainAxisSpacing: 16,
                                        ),
                                    itemCount: albumNames.length,
                                    itemBuilder: (context, index) {
                                      final albumName = albumNames[index];
                                      final songs = albums[albumName]!;
                                      // 封面已经从 Song 解耦，用第一首歌的封面代表专辑
                                      final representativeSong = songs.first;
                                      final albumYear =
                                          _cachedAlbumYears[albumName];

                                      return HoverPlayRegion(
                                        builder: (context, hovered) => InkWell(
                                          onTap: () {
                                            if (_scrollController.hasClients) {
                                              _savedScrollOffset =
                                                  _scrollController.offset;
                                            }
                                            notifier.setActiveAlbumView(
                                              albumName,
                                            );
                                          },
                                          borderRadius: BorderRadius.circular(
                                            12.0,
                                          ),
                                          child: Card(
                                            clipBehavior: Clip.antiAlias,
                                            elevation:
                                                CustomBackgroundSurfaces.cardElevationOverBackground(
                                                  settings,
                                                ),
                                            color:
                                                CustomBackgroundSurfaces.panelColor(
                                                  settings,
                                                  Theme.of(context)
                                                      .colorScheme
                                                      .surfaceContainerLow,
                                                ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Expanded(
                                                  child: Stack(
                                                    fit: StackFit.expand,
                                                    children: [
                                                      _AlbumCoverTile(
                                                        filePath:
                                                            representativeSong
                                                                .filePath,
                                                      ),
                                                      Positioned(
                                                        right: 8,
                                                        bottom: 8,
                                                        child: HoverPlayButton(
                                                          visible: hovered,
                                                          tooltip:
                                                              '播放专辑 $albumName',
                                                          onPressed: () =>
                                                              notifier
                                                                  .playAlbumGroup(
                                                                    albumName,
                                                                  ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                Padding(
                                                  padding: const EdgeInsets.all(
                                                    8.0,
                                                  ),
                                                  child: Text(
                                                    albumName,
                                                    style: Theme.of(
                                                      context,
                                                    ).textTheme.titleMedium,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 8.0,
                                                      ),
                                                  child: Text(
                                                    _albumSubtitle(
                                                      albumYear,
                                                      songs.length,
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: Theme.of(
                                                      context,
                                                    ).textTheme.bodySmall,
                                                  ),
                                                ),
                                                const SizedBox(height: 8),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  )
                                : ListView.builder(
                                    key: const ValueKey('album_list_view'),
                                    controller: controller,
                                    physics: physics,
                                    itemExtent: songTileExtentOf(context),
                                    itemCount: albumNames.length,
                                    itemBuilder: (context, index) {
                                      final albumName = albumNames[index];
                                      final songs = albums[albumName]!;
                                      final representativeSong = songs.first;
                                      final albumYear =
                                          _cachedAlbumYears[albumName];

                                      return HoverPlayRegion(
                                        builder: (context, hovered) => ListTile(
                                          leading: _AlbumCoverThumb(
                                            filePath:
                                                representativeSong.filePath,
                                          ),
                                          title: Text(
                                            albumName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          subtitle: Text(
                                            _albumSubtitle(
                                              albumYear,
                                              songs.length,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          trailing: HoverPlayButton(
                                            visible: hovered,
                                            tooltip: '播放专辑 $albumName',
                                            onPressed: () => notifier
                                                .playAlbumGroup(albumName),
                                          ),
                                          onTap: () {
                                            if (_scrollController.hasClients) {
                                              _savedScrollOffset =
                                                  _scrollController.offset;
                                            }
                                            notifier.setActiveAlbumView(
                                              albumName,
                                            );
                                          },
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              12.0,
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _AlbumCoverTile extends StatelessWidget {
  final String filePath;

  const _AlbumCoverTile({required this.filePath});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: Theme.of(context).colorScheme.secondaryContainer,
      // 封面来自 SongCoverStore，按路径订阅，加载完成只重建这个封面块
      child: SongCoverBuilder(
        filePath: filePath,
        builder: (context, cover) {
          if (cover == null || cover.isEmpty) {
            return const Icon(Icons.album, size: 50);
          }
          return Image.memory(
            cacheWidth: 200,
            cover,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (context, error, stackTrace) {
              return const Icon(Icons.album, size: 50);
            },
          );
        },
      ),
    );
  }
}

class _AlbumCoverThumb extends StatelessWidget {
  final String filePath;

  const _AlbumCoverThumb({required this.filePath});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 44,
        height: 44,
        color: colorScheme.secondaryContainer,
        child: SongCoverBuilder(
          filePath: filePath,
          builder: (context, cover) {
            if (cover == null || cover.isEmpty) {
              return Icon(
                Icons.album,
                size: 24,
                color: colorScheme.onSecondaryContainer,
              );
            }
            return Image.memory(
              cacheWidth: 100,
              cover,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (context, error, stackTrace) {
                return Icon(
                  Icons.album,
                  size: 24,
                  color: colorScheme.onSecondaryContainer,
                );
              },
            );
          },
        ),
      ),
    );
  }
}

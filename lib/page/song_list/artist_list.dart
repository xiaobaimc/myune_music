import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import '../../layout/navigation_notifier.dart';
import '../../services/pinyin_cache.dart';
import '../../services/notification_service.dart';
import '../playlist/playlist_models.dart';
import 'package:provider/provider.dart';
import 'package:silky_scroll/silky_scroll.dart';
import '../../theme/scroll_config.dart';
import '../playlist/playlist_content_notifier.dart';
import '../playlist/playlist_content_widget.dart';
import '../../widgets/song_cover.dart';
import '../../widgets/single_line_lyrics.dart';
import '../../widgets/hover_play_button.dart';
import '../../widgets/library_sort_dialog.dart';
import 'artist_detail_view.dart';
import 'library_group_sort.dart';
import '../setting/settings_provider.dart';
import '../../widgets/custom_background_layer.dart';

class ArtistList extends StatefulWidget {
  const ArtistList({super.key});

  @override
  State<ArtistList> createState() => _ArtistListState();
}

class _ArtistListState extends State<ArtistList> {
  late final ScrollController _scrollController = ScrollController();
  double _savedScrollOffset = 0.0;
  bool _prevShowArtistDetail = false;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  bool _isSearching = false;
  String _searchKeyword = '';

  List<String>? _cachedSortedArtists;
  Map<String, int> _cachedAlbumCounts = const {};
  int _lastLibraryVersion = -1;
  LibraryGroupSortOption? _lastSortOption;
  List<String>? _lastArtistSeparators;

  void _closeArtistDetail() {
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

  Future<void> _showSortDialog(BuildContext context) async {
    final notifier = context.read<PlaylistContentNotifier>();
    if (notifier.songsByArtist.isEmpty) {
      context.read<NotificationService>().error('没有歌手可以排序');
      return;
    }

    final result = await showDialog<LibraryGroupSortOption>(
      context: context,
      builder: (context) => LibrarySortDialog(
        title: '排序歌手',
        nameLabel: '按歌手名',
        fields: artistGroupSortFields,
        initialOption: notifier.artistListSort,
      ),
    );

    if (result != null && mounted) {
      await notifier.setArtistListSort(result);
      _resetScrollToTop();
    }
  }

  List<String> _getSortedArtists(
    PlaylistContentNotifier notifier,
    SettingsProvider settings,
    Map<String, List<Song>> artists,
  ) {
    final version = notifier.libraryDataVersion;
    final sortOption = notifier.artistListSort;
    final separators = settings.artistSeparators;
    if (_cachedSortedArtists == null ||
        _lastLibraryVersion != version ||
        _lastSortOption != sortOption ||
        !listEquals(_lastArtistSeparators, separators)) {
      _lastLibraryVersion = version;
      _lastSortOption = sortOption;
      _lastArtistSeparators = List<String>.of(separators);
      _cachedAlbumCounts = LibraryGroupSorter.computeGroupAlbumCounts(artists);
      _cachedSortedArtists = LibraryGroupSorter.sortGroups(
        groups: artists,
        option: sortOption,
        modifiedMsLookup: notifier.getSongModifiedMs,
        precomputedAlbumCounts: _cachedAlbumCounts,
      );
    }
    return _cachedSortedArtists!;
  }

  String _artistSubtitle(
    LibraryGroupSortOption sortOption,
    int albumCount,
    int songCount,
  ) {
    if (sortOption.field == LibraryGroupSortField.albumCount) {
      return '共 $albumCount 张专辑 · $songCount 首';
    }
    return '共 $songCount 首歌曲';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notifier = context.read<PlaylistContentNotifier>();
    final showArtistDetail =
        notifier.currentDetailViewContext == DetailViewContext.artist;

    if (!showArtistDetail && _prevShowArtistDetail && _savedScrollOffset > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_savedScrollOffset);
          _savedScrollOffset = 0.0;
        }
      });
    }
    _prevShowArtistDetail = showArtistDetail;
  }

  @override
  Widget build(BuildContext context) {
    final notifier = context.watch<PlaylistContentNotifier>();
    final settings = context.watch<SettingsProvider>();
    final showArtistDetail =
        notifier.currentDetailViewContext == DetailViewContext.artist;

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
      child: showArtistDetail
          ? ArtistDetailView(
              key: const ValueKey('artist_detail'),
              onBack: _closeArtistDetail,
            )
          : Column(
              key: const ValueKey('artist_list'),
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
                            key: const ValueKey('artist_search_field'),
                            autofocus: true,
                            onChanged: (value) =>
                                setState(() => _searchKeyword = value),
                            decoration: InputDecoration(
                              hintText: '搜索歌手名称...',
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
                            key: const ValueKey('artist_title_bar'),
                            children: [
                              const Text('歌手', style: TextStyle(fontSize: 22)),
                              const SizedBox(width: 16),
                              Text(
                                '共 ${notifier.songsByArtist.keys.length} 位',
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                              const Spacer(),
                              IconButton(
                                icon: Icon(
                                  notifier.hideSingleSongArtists
                                      ? Icons.filter_alt_off_outlined
                                      : Icons.filter_alt_outlined,
                                  color: notifier.hideSingleSongArtists
                                      ? Theme.of(context).colorScheme.primary
                                      : null,
                                ),
                                tooltip: notifier.hideSingleSongArtists
                                    ? '显示所有歌手'
                                    : '隐藏只有单首歌曲的歌手',
                                onPressed: () =>
                                    notifier.toggleHideSingleSongArtists(),
                              ),
                              IconButton(
                                icon: Icon(
                                  notifier.isArtistGridView
                                      ? Icons.view_list_outlined
                                      : Icons.grid_view_outlined,
                                ),
                                tooltip: notifier.isArtistGridView
                                    ? '切换为列表视图'
                                    : '切换为网格视图',
                                onPressed: () {
                                  notifier.toggleArtistViewMode();
                                  _resetScrollToTop();
                                },
                              ),
                              IconButton(
                                icon: Icon(
                                  Icons.sort,
                                  color: notifier.artistListSort.isDefault
                                      ? null
                                      : Theme.of(context).colorScheme.primary,
                                ),
                                tooltip:
                                    '排序歌手（当前：${notifier.artistListSort.summary(nameShortLabel: '歌手名')}）',
                                onPressed: () => _showSortDialog(context),
                              ),
                              IconButton(
                                icon: const Icon(Icons.search),
                                tooltip: '搜索歌手',
                                onPressed: () =>
                                    setState(() => _isSearching = true),
                              ),
                            ],
                          ),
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
                          final artists = notifier.songsByArtist;
                          // 使用缓存的排序结果
                          var artistNames = _getSortedArtists(
                            notifier,
                            settings,
                            artists,
                          ).toList();

                          // 应用搜索过滤逻辑（支持拼音搜索）
                          if (_searchKeyword.isNotEmpty) {
                            final lowerKeyword = _searchKeyword.toLowerCase();
                            final isLatin = RegExp(
                              r'^[a-z0-9]+$',
                            ).hasMatch(lowerKeyword);
                            artistNames = artistNames.where((name) {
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

                          // 应用单曲歌手过滤逻辑
                          if (notifier.hideSingleSongArtists) {
                            artistNames = artistNames.where((name) {
                              return artists[name]!.length > 1;
                            }).toList();
                          }

                          if (artistNames.isEmpty) {
                            return Center(
                              child: Text(_isSearching ? '未找到匹配的歌手' : '未找到歌手'),
                            );
                          }

                          return SilkyScroll(
                            controller: _scrollController,
                            silkyScrollDuration: ScrollConfig.duration,
                            scrollSpeed: ScrollConfig.speed,
                            animationCurve: ScrollConfig.curve,
                            builder: (context, controller, physics, _) =>
                                notifier.isArtistGridView
                                ? GridView.builder(
                                    key: const ValueKey('artist_grid_view'),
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
                                    itemCount: artistNames.length,
                                    itemBuilder: (context, index) {
                                      final artistName = artistNames[index];
                                      final songs = artists[artistName]!;
                                      final representativeSong =
                                          notifier.getArtistCoverSong(
                                            artistName,
                                            songs,
                                          ) ??
                                          songs.first;
                                      final albumCount =
                                          _cachedAlbumCounts[artistName] ?? 0;

                                      return HoverPlayRegion(
                                        builder: (context, hovered) => InkWell(
                                          onTap: () {
                                            if (_scrollController.hasClients) {
                                              _savedScrollOffset =
                                                  _scrollController.offset;
                                            }
                                            notifier.setActiveArtistView(
                                              artistName,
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
                                                      _ArtistCoverTile(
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
                                                              '播放 $artistName 的歌曲',
                                                          onPressed: () =>
                                                              notifier
                                                                  .playArtistGroup(
                                                                    artistName,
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
                                                    artistName,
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
                                                    _artistSubtitle(
                                                      notifier.artistListSort,
                                                      albumCount,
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
                                    key: const ValueKey('artist_list_view'),
                                    controller: controller,
                                    physics: physics,
                                    itemExtent: songTileExtentOf(context),
                                    itemCount: artistNames.length,
                                    itemBuilder: (context, index) {
                                      final artistName = artistNames[index];
                                      final songs = artists[artistName]!;
                                      final representativeSong =
                                          notifier.getArtistCoverSong(
                                            artistName,
                                            songs,
                                          ) ??
                                          songs.first;
                                      final albumCount =
                                          _cachedAlbumCounts[artistName] ?? 0;

                                      return HoverPlayRegion(
                                        builder: (context, hovered) => ListTile(
                                          leading: _ArtistCoverAvatar(
                                            filePath:
                                                representativeSong.filePath,
                                          ),
                                          title: Text(
                                            artistName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          subtitle: Text(
                                            _artistSubtitle(
                                              notifier.artistListSort,
                                              albumCount,
                                              songs.length,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          trailing: HoverPlayButton(
                                            visible: hovered,
                                            tooltip: '播放 $artistName 的歌曲',
                                            onPressed: () => notifier
                                                .playArtistGroup(artistName),
                                          ),
                                          onTap: () {
                                            if (_scrollController.hasClients) {
                                              _savedScrollOffset =
                                                  _scrollController.offset;
                                            }
                                            notifier.setActiveArtistView(
                                              artistName,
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

class _ArtistCoverTile extends StatelessWidget {
  final String filePath;

  const _ArtistCoverTile({required this.filePath});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: SongCoverBuilder(
        filePath: filePath,
        builder: (context, cover) {
          if (cover == null || cover.isEmpty) {
            return const Icon(Icons.person, size: 50);
          }
          return Image.memory(
            cacheWidth: 200,
            cover,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (context, error, stackTrace) {
              return const Icon(Icons.person, size: 50);
            },
          );
        },
      ),
    );
  }
}

class _ArtistCoverAvatar extends StatelessWidget {
  final String filePath;

  const _ArtistCoverAvatar({required this.filePath});

  @override
  Widget build(BuildContext context) {
    // 封面来自 SongCoverStore，按路径订阅，加载完成只重建这个头像
    return SongCoverBuilder(
      filePath: filePath,
      builder: (context, cover) {
        final hasCover = cover != null && cover.isNotEmpty;
        return CircleAvatar(
          backgroundImage: hasCover
              ? ResizeImage(MemoryImage(cover), width: 100, height: 100)
              : null,
          child: hasCover ? null : const Icon(Icons.person),
        );
      },
    );
  }
}

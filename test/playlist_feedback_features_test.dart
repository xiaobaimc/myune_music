import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:myune_music/page/playlist/playlist_content_notifier.dart';
import 'package:myune_music/page/playlist/playlist_content_widget.dart';
import 'package:myune_music/page/playlist/playlist_models.dart';
import 'package:myune_music/page/setting/settings_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlaylistContentNotifier extends ChangeNotifier
    implements PlaylistContentNotifier {
  _FakePlaylistContentNotifier({List<Playlist>? playlists, int? selectedIndex})
    : _playlists = playlists ?? [],
      _selectedIndex = selectedIndex ?? -1;

  List<Playlist> _playlists;
  int _selectedIndex;

  @override
  List<Playlist> get playlists => _playlists;

  @override
  int get selectedIndex => _selectedIndex;

  @override
  bool get isSearching => false;

  @override
  bool get isLoadingSongs => false;

  @override
  bool get isMultiSelectMode => false;

  @override
  bool get isWritingReplayGain => false;

  @override
  List<Song> get filteredSongs => const [];

  @override
  List<Song> get currentPlaylistSongs => const [];

  @override
  List<Song> get selectedSongs => const [];

  @override
  Set<String> get selectedSongPaths => const {};

  @override
  Song? get currentSong => null;

  @override
  Playlist? get playingPlaylist => null;

  @override
  void setSelectedIndex(int index) {
    _selectedIndex = index;
    notifyListeners();
  }

  @override
  Future<bool> deletePlaylist(int index) async {
    if (index < 0 || index >= _playlists.length) return false;
    _playlists = List<Playlist>.from(_playlists)..removeAt(index);
    if (_selectedIndex == index) {
      _selectedIndex = -1;
    } else if (_selectedIndex > index) {
      _selectedIndex--;
    }
    notifyListeners();
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('SettingsProvider 歌单反馈配置持久化', () {
    test('默认值符合预期，更新后写入并可重新读取', () async {
      final settings = SettingsProvider();
      await settings.initializationFuture;

      expect(settings.hidePlaylistIndicator, isFalse);
      expect(
        settings.playlistSidebarWidth,
        SettingsProvider.minPlaylistSidebarWidth,
      );
      expect(settings.lastSelectedPlaylistId, isNull);

      settings.setHidePlaylistIndicator(true);
      settings.setPlaylistSidebarWidth(260.0);
      settings.setLastSelectedPlaylistId('playlist-abc');
      await Future<void>.delayed(Duration.zero);

      final reloaded = SettingsProvider();
      await reloaded.initializationFuture;

      expect(reloaded.hidePlaylistIndicator, isTrue);
      expect(reloaded.playlistSidebarWidth, 260.0);
      expect(reloaded.lastSelectedPlaylistId, 'playlist-abc');
    });

    test('侧边栏宽度被限制在 [150, 420]，清空选中 ID 会移除记录', () async {
      final settings = SettingsProvider();
      await settings.initializationFuture;

      settings.setPlaylistSidebarWidth(100.0);
      expect(settings.playlistSidebarWidth, 150.0);

      settings.setPlaylistSidebarWidth(900.0);
      expect(settings.playlistSidebarWidth, 420.0);

      settings.setLastSelectedPlaylistId('p1');
      await Future<void>.delayed(Duration.zero);
      settings.setLastSelectedPlaylistId(null);
      await Future<void>.delayed(Duration.zero);

      final reloaded = SettingsProvider();
      await reloaded.initializationFuture;
      expect(reloaded.lastSelectedPlaylistId, isNull);
    });
  });

  group('PlaylistContentNotifier.resolveInitialSelectedIndex', () {
    test('空列表返回 -1，匹配 ID 返回对应索引，失效 ID 回退到 0', () {
      expect(
        PlaylistContentNotifier.resolveInitialSelectedIndex([], 'p1'),
        -1,
      );

      final playlists = [
        Playlist(id: 'p1', name: '收藏', isDefault: true),
        Playlist(id: 'p2', name: '常听'),
        Playlist(id: 'p3', name: '工作'),
      ];

      expect(
        PlaylistContentNotifier.resolveInitialSelectedIndex(playlists, null),
        0,
      );
      expect(
        PlaylistContentNotifier.resolveInitialSelectedIndex(playlists, 'p2'),
        1,
      );
      expect(
        PlaylistContentNotifier.resolveInitialSelectedIndex(playlists, 'p3'),
        2,
      );
      expect(
        PlaylistContentNotifier.resolveInitialSelectedIndex(
          playlists,
          'deleted-id',
        ),
        0,
      );
    });
  });

  group('PlaylistTileWidget 隐藏歌单指示器开关', () {
    Future<void> pumpTile(
      WidgetTester tester, {
      required SettingsProvider settings,
      required bool isSelected,
      required bool hasSongs,
    }) async {
      final notifier = _FakePlaylistContentNotifier();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<PlaylistContentNotifier>.value(
              value: notifier,
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 150,
                child: PlaylistTileWidget(
                  index: 0,
                  name: '一个比较长的自定义歌单名',
                  isDefault: false,
                  isSelected: isSelected,
                  hasSongs: hasSongs,
                  onPlay: () {},
                  onSecondaryTap: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('默认显示指示器，选中时右侧预留 18px 并显示播放图标', (tester) async {
      final settings = SettingsProvider();
      await settings.initializationFuture;

      await pumpTile(
        tester,
        settings: settings,
        isSelected: true,
        hasSongs: true,
      );

      final animatedPadding = tester.widget<AnimatedPadding>(
        find.byType(AnimatedPadding),
      );
      expect(animatedPadding.padding, const EdgeInsets.only(right: 18.0));
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    });

    testWidgets('开启隐藏歌单指示器后，选中和悬停均不预留空间且不显示图标', (tester) async {
      final settings = SettingsProvider();
      await settings.initializationFuture;
      settings.setHidePlaylistIndicator(true);

      await pumpTile(
        tester,
        settings: settings,
        isSelected: true,
        hasSongs: true,
      );

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(find.byType(PlaylistTileWidget)));
      await tester.pumpAndSettle();

      final animatedPadding = tester.widget<AnimatedPadding>(
        find.byType(AnimatedPadding),
      );
      expect(animatedPadding.padding, EdgeInsets.zero);
      expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    });
  });

  group('PlaylistContentWidget 侧边栏拖拽调宽与空歌单提示', () {
    testWidgets('支持向右拖拽加宽、限制最小宽度 150、松手后持久化', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = SettingsProvider();
      await settings.initializationFuture;
      final notifier = _FakePlaylistContentNotifier(
        playlists: [
          Playlist(
            id: 'default-id',
            name: '收藏',
            isDefault: true,
            songFilePaths: ['a.mp3'],
          ),
        ],
        selectedIndex: 0,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<PlaylistContentNotifier>.value(
              value: notifier,
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PlaylistContentWidget()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final handleFinder = find.byKey(
        const ValueKey('playlist_sidebar_resize_handle'),
      );
      final sidebarFinder = find.byKey(
        const ValueKey('playlist_sidebar_container'),
      );

      expect(tester.getSize(sidebarFinder).width, 150.0);

      await tester.drag(handleFinder, const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebarFinder).width, 230.0);
      expect(settings.playlistSidebarWidth, 230.0);

      await tester.drag(handleFinder, const Offset(-200, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebarFinder).width, 150.0);
      expect(settings.playlistSidebarWidth, 150.0);
    });

    testWidgets('隐藏指示器时默认歌单右键菜单仍保留播放歌单与删除歌单，删空后显示空态提示', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = SettingsProvider();
      await settings.initializationFuture;
      settings.setHidePlaylistIndicator(true);

      final notifier = _FakePlaylistContentNotifier(
        playlists: [
          Playlist(
            id: 'default-id',
            name: '收藏',
            isDefault: true,
            songFilePaths: ['a.mp3'],
          ),
        ],
        selectedIndex: 0,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<PlaylistContentNotifier>.value(
              value: notifier,
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: PlaylistContentWidget()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byType(PlaylistTileWidget),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();

      expect(find.text('播放歌单'), findsOneWidget);
      expect(find.text('删除歌单'), findsOneWidget);

      await tester.tap(find.text('删除歌单'));
      await tester.pumpAndSettle();

      expect(notifier.playlists, isEmpty);
      expect(find.text('暂无歌单，请先添加歌单'), findsOneWidget);
    });

    testWidgets('嵌套 Navigator 下歌单右键菜单位置与点击位置对齐', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final settings = SettingsProvider();
      await settings.initializationFuture;
      final notifier = _FakePlaylistContentNotifier(
        playlists: [
          Playlist(id: 'p1', name: 'http', songFilePaths: ['a.mp3']),
        ],
        selectedIndex: 0,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<PlaylistContentNotifier>.value(
              value: notifier,
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  const SizedBox(height: 40),
                  Expanded(
                    child: Row(
                      children: [
                        const SizedBox(width: 72),
                        Expanded(
                          child: Navigator(
                            onGenerateRoute: (_) => PageRouteBuilder(
                              pageBuilder: (_, _, _) =>
                                  const PlaylistContentWidget(),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tapPos = tester.getCenter(find.byType(PlaylistTileWidget));
      await tester.tapAt(tapPos, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();

      // 验证菜单左上角未叠加顶部 40px 与左侧 72px 的偏移
      final menuTopLeft = tester.getTopLeft(
        find.ancestor(
          of: find.text('播放歌单'),
          matching: find.byType(Material),
        ).first,
      );
      expect((menuTopLeft.dx - tapPos.dx).abs(), lessThan(2.0));
      expect((menuTopLeft.dy - tapPos.dy).abs(), lessThan(12.0));
    });
  });
}

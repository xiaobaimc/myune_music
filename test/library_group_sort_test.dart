import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:myune_music/page/playlist/playlist_models.dart';
import 'package:myune_music/page/song_list/library_group_sort.dart';
import 'package:myune_music/widgets/library_sort_dialog.dart';

Song _song({
  required String title,
  String artist = 'Artist',
  String album = 'Album',
  required String path,
  int? year,
  String? genre,
}) {
  return Song(
    title: title,
    artist: artist,
    album: album,
    filePath: path,
    year: year,
    genre: genre,
  );
}

void main() {
  group('SongMetadataCacheEntry 扩展标签缓存迁移', () {
    test('无版本与无 extraTagsLoaded 字段的旧缓存按 v0 处理', () {
      final entry = SongMetadataCacheEntry.fromJson({
        'title': 'T',
        'artist': 'A',
        'album': 'Al',
        'modifiedMs': 1000,
      });
      expect(entry.extraTagsVersion, 0);
      expect(entry.hasGenreTag, isFalse);
      expect(entry.hasYearTag, isFalse);
      expect(entry.extraTagsLoaded, isFalse);
      expect(entry.year, isNull);
    });

    test('仅含 extraTagsLoaded: true 的旧缓存按 v1 处理（流派已读，年份仍待补读）', () {
      final entry = SongMetadataCacheEntry.fromJson({
        'title': 'T',
        'artist': 'A',
        'album': 'Al',
        'modifiedMs': 1000,
        'genre': 'Rock',
        'extraTagsLoaded': true,
      });
      expect(entry.extraTagsVersion, 1);
      expect(entry.hasGenreTag, isTrue);
      expect(entry.hasYearTag, isFalse);
      expect(entry.extraTagsLoaded, isFalse);
      expect(entry.genre, 'Rock');
      expect(entry.year, isNull);
    });

    test('v2 缓存正确读写 year 与版本号并保留向下兼容字段', () {
      const entry = SongMetadataCacheEntry(
        title: 'T',
        artist: 'A',
        album: 'Al',
        modifiedMs: 2000,
        genre: 'Pop',
        year: 2024,
        extraTagsVersion: SongMetadataCacheEntry.currentExtraTagsVersion,
      );
      final json = entry.toJson();
      expect(json['year'], 2024);
      expect(json['extraTagsVersion'], 2);
      expect(json['extraTagsLoaded'], isTrue);

      final restored = SongMetadataCacheEntry.fromJson(json);
      expect(restored.year, 2024);
      expect(restored.genre, 'Pop');
      expect(restored.hasGenreTag, isTrue);
      expect(restored.hasYearTag, isTrue);
      expect(restored.extraTagsLoaded, isTrue);
    });
  });

  group('Song.copyWith', () {
    test('支持保留原字段及显式置空可空字段', () {
      final original = _song(
        title: 'One',
        path: 'a.flac',
        year: 2020,
        genre: 'Jazz',
      );
      final kept = original.copyWith(title: 'Two');
      expect(kept.title, 'Two');
      expect(kept.year, 2020);
      expect(kept.genre, 'Jazz');

      final cleared = original.copyWith(year: null, genre: null);
      expect(cleared.year, isNull);
      expect(cleared.genre, isNull);
    });
  });

  group('LibraryGroupSortOption 序列化与容错解析', () {
    test('合法配置正常序列化与反序列化', () {
      const option = LibraryGroupSortOption(
        field: LibraryGroupSortField.year,
        descending: true,
      );
      expect(option.storageValue, 'year:desc');
      expect(
        LibraryGroupSortOption.tryParse(
          option.storageValue,
          allowedFields: albumGroupSortFields,
        ),
        option,
      );
    });

    test('不允许的字段或非法格式安全回退默认名称升序', () {
      expect(
        LibraryGroupSortOption.tryParse(
          'year:desc',
          allowedFields: genreGroupSortFields,
        ),
        const LibraryGroupSortOption(),
      );
      expect(
        LibraryGroupSortOption.tryParse(
          'corrupted',
          allowedFields: albumGroupSortFields,
        ),
        const LibraryGroupSortOption(),
      );
      expect(
        LibraryGroupSortOption.tryParse(
          'name:invalid',
          allowedFields: albumGroupSortFields,
        ),
        const LibraryGroupSortOption(),
      );
    });
  });

  group('LibraryGroupSorter.resolveAlbumYear', () {
    test('按众数聚合，频次相同时取较新年份，忽略无效年份', () {
      final songs = [
        _song(title: '1', path: '1.mp3', year: 2021),
        _song(title: '2', path: '2.mp3', year: 2021),
        _song(title: '3', path: '3.mp3', year: 2023),
        _song(title: '4', path: '4.mp3', year: 0),
        _song(title: '5', path: '5.mp3', year: null),
      ];
      expect(LibraryGroupSorter.resolveAlbumYear('My Album', songs), 2021);

      final tiedSongs = [
        _song(title: '1', path: '1.mp3', year: 2019),
        _song(title: '2', path: '2.mp3', year: 2022),
      ];
      expect(LibraryGroupSorter.resolveAlbumYear('Tied', tiedSongs), 2022);
    });

    test('未知专辑固定返回 null', () {
      final songs = [_song(title: '1', path: '1.mp3', year: 2025)];
      expect(LibraryGroupSorter.resolveAlbumYear('未知专辑', songs), isNull);
    });
  });

  group('LibraryGroupSorter.sortGroups', () {
    test('专辑按发行年份升/降序时，无年份与未知专辑始终沉底且同年份按名称稳定排序', () {
      final albums = <String, List<Song>>{
        'Bravo': [_song(title: '1', album: 'Bravo', path: 'b.mp3', year: 2022)],
        'Alpha': [_song(title: '2', album: 'Alpha', path: 'a.mp3', year: 2022)],
        'Old': [_song(title: '3', album: 'Old', path: 'o.mp3', year: 1999)],
        'NoYearZ': [_song(title: '4', album: 'NoYearZ', path: 'z.mp3')],
        'NoYearA': [_song(title: '5', album: 'NoYearA', path: 'na.mp3')],
        '未知专辑': [
          _song(title: '6', album: '未知专辑', path: 'u.mp3', year: 2026),
        ],
      };

      final desc = LibraryGroupSorter.sortGroups(
        groups: albums,
        option: const LibraryGroupSortOption(
          field: LibraryGroupSortField.year,
          descending: true,
        ),
      );
      expect(desc, ['Alpha', 'Bravo', 'Old', 'NoYearA', 'NoYearZ', '未知专辑']);

      final asc = LibraryGroupSorter.sortGroups(
        groups: albums,
        option: const LibraryGroupSortOption(
          field: LibraryGroupSortField.year,
          descending: false,
        ),
      );
      expect(asc, ['Old', 'Alpha', 'Bravo', 'NoYearA', 'NoYearZ', '未知专辑']);
    });

    test('专辑按歌手名排序时，同歌手内按年份降序再按专辑名升序', () {
      final albums = <String, List<Song>>{
        'Early': [
          _song(
            title: '1',
            artist: 'Bob',
            album: 'Early',
            path: '1.mp3',
            year: 2010,
          ),
        ],
        'Late': [
          _song(
            title: '2',
            artist: 'Bob',
            album: 'Late',
            path: '2.mp3',
            year: 2020,
          ),
        ],
        'AliceAlbum': [
          _song(
            title: '3',
            artist: 'Alice',
            album: 'AliceAlbum',
            path: '3.mp3',
            year: 2015,
          ),
        ],
      };

      final sorted = LibraryGroupSorter.sortGroups(
        groups: albums,
        option: const LibraryGroupSortOption(
          field: LibraryGroupSortField.artist,
          descending: false,
        ),
      );
      expect(sorted, ['AliceAlbum', 'Late', 'Early']);
    });

    test('按歌曲数量、专辑数量与最近更新排序行为正确', () {
      final groups = <String, List<Song>>{
        'ArtistB': [
          _song(title: '1', artist: 'ArtistB', album: 'A1', path: 'p1'),
          _song(title: '2', artist: 'ArtistB', album: 'A2', path: 'p2'),
        ],
        'ArtistA': [
          _song(title: '3', artist: 'ArtistA', album: 'A1', path: 'p3'),
          _song(title: '4', artist: 'ArtistA', album: 'A1', path: 'p4'),
          _song(title: '5', artist: 'ArtistA', album: 'A1', path: 'p5'),
        ],
        'ArtistC': [
          _song(title: '6', artist: 'ArtistC', album: 'A3', path: 'p6'),
        ],
      };

      final bySongCount = LibraryGroupSorter.sortGroups(
        groups: groups,
        option: const LibraryGroupSortOption(
          field: LibraryGroupSortField.songCount,
          descending: true,
        ),
      );
      expect(bySongCount, ['ArtistA', 'ArtistB', 'ArtistC']);

      final byAlbumCount = LibraryGroupSorter.sortGroups(
        groups: groups,
        option: const LibraryGroupSortOption(
          field: LibraryGroupSortField.albumCount,
          descending: true,
        ),
      );
      expect(byAlbumCount, ['ArtistB', 'ArtistA', 'ArtistC']);

      final modifiedMap = {'p1': 100, 'p2': 500, 'p3': 300, 'p6': 0};
      final byRecent = LibraryGroupSorter.sortGroups(
        groups: groups,
        option: const LibraryGroupSortOption(
          field: LibraryGroupSortField.recentlyUpdated,
          descending: true,
        ),
        modifiedMsLookup: (path) => modifiedMap[path],
      );
      expect(byRecent, ['ArtistB', 'ArtistA', 'ArtistC']);

      final byRecentAsc = LibraryGroupSorter.sortGroups(
        groups: groups,
        option: const LibraryGroupSortOption(
          field: LibraryGroupSortField.recentlyUpdated,
          descending: false,
        ),
        modifiedMsLookup: (path) => modifiedMap[path],
      );
      // 缺失修改时间的 ArtistC 无论升降序均沉底
      expect(byRecentAsc, ['ArtistA', 'ArtistB', 'ArtistC']);
    });
  });

  group('LibrarySortDialog 交互', () {
    testWidgets('回显当前配置，切换维度联动默认倒序并正确返回结果', (tester) async {
      LibraryGroupSortOption? dialogResult;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  dialogResult = await showDialog<LibraryGroupSortOption>(
                    context: context,
                    builder: (_) => const LibrarySortDialog(
                      title: '排序专辑',
                      nameLabel: '按专辑名',
                      fields: albumGroupSortFields,
                      initialOption: LibraryGroupSortOption(
                        field: LibraryGroupSortField.name,
                        descending: false,
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('排序专辑'), findsOneWidget);
      expect(find.text('按发行年份'), findsOneWidget);
      expect(find.text('按最近更新'), findsOneWidget);

      // 点击“按发行年份”应自动勾选倒序排列
      await tester.tap(find.text('按发行年份'));
      await tester.pumpAndSettle();

      final checkbox = tester.widget<CheckboxListTile>(
        find.byType(CheckboxListTile),
      );
      expect(checkbox.value, isTrue);

      await tester.tap(find.text('应用排序'));
      await tester.pumpAndSettle();

      expect(
        dialogResult,
        const LibraryGroupSortOption(
          field: LibraryGroupSortField.year,
          descending: true,
        ),
      );
    });
  });
}

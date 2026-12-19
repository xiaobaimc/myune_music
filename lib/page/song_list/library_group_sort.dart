import '../../services/pinyin_cache.dart';
import '../playlist/playlist_models.dart';

enum LibraryGroupSortField {
  name,
  year,
  songCount,
  artist,
  albumCount,
  recentlyUpdated,
}

const List<LibraryGroupSortField> albumGroupSortFields = [
  LibraryGroupSortField.name,
  LibraryGroupSortField.year,
  LibraryGroupSortField.songCount,
  LibraryGroupSortField.artist,
  LibraryGroupSortField.recentlyUpdated,
];

const List<LibraryGroupSortField> artistGroupSortFields = [
  LibraryGroupSortField.name,
  LibraryGroupSortField.songCount,
  LibraryGroupSortField.albumCount,
  LibraryGroupSortField.recentlyUpdated,
];

const List<LibraryGroupSortField> genreGroupSortFields = [
  LibraryGroupSortField.name,
  LibraryGroupSortField.songCount,
  LibraryGroupSortField.recentlyUpdated,
];

extension LibraryGroupSortFieldX on LibraryGroupSortField {
  bool get defaultDescending {
    switch (this) {
      case LibraryGroupSortField.name:
      case LibraryGroupSortField.artist:
        return false;
      case LibraryGroupSortField.year:
      case LibraryGroupSortField.songCount:
      case LibraryGroupSortField.albumCount:
      case LibraryGroupSortField.recentlyUpdated:
        return true;
    }
  }

  String dialogLabel({required String nameLabel}) {
    switch (this) {
      case LibraryGroupSortField.name:
        return nameLabel;
      case LibraryGroupSortField.year:
        return '按发行年份';
      case LibraryGroupSortField.songCount:
        return '按歌曲数量';
      case LibraryGroupSortField.artist:
        return '按歌手名';
      case LibraryGroupSortField.albumCount:
        return '按专辑数量';
      case LibraryGroupSortField.recentlyUpdated:
        return '按最近更新';
    }
  }

  String shortLabel({required String nameShortLabel}) {
    switch (this) {
      case LibraryGroupSortField.name:
        return nameShortLabel;
      case LibraryGroupSortField.year:
        return '发行年份';
      case LibraryGroupSortField.songCount:
        return '歌曲数量';
      case LibraryGroupSortField.artist:
        return '歌手名';
      case LibraryGroupSortField.albumCount:
        return '专辑数量';
      case LibraryGroupSortField.recentlyUpdated:
        return '最近更新';
    }
  }
}

class LibraryGroupSortOption {
  final LibraryGroupSortField field;
  final bool descending;

  const LibraryGroupSortOption({
    this.field = LibraryGroupSortField.name,
    this.descending = false,
  });

  bool get isDefault => field == LibraryGroupSortField.name && !descending;

  String get storageValue => '${field.name}:${descending ? 'desc' : 'asc'}';

  String summary({required String nameShortLabel}) {
    final direction = descending ? '降序' : '升序';
    return '${field.shortLabel(nameShortLabel: nameShortLabel)} · $direction';
  }

  static LibraryGroupSortOption tryParse(
    String? raw, {
    required List<LibraryGroupSortField> allowedFields,
  }) {
    if (raw == null || raw.isEmpty) {
      return const LibraryGroupSortOption();
    }

    final parts = raw.split(':');
    if (parts.length != 2) {
      return const LibraryGroupSortOption();
    }

    LibraryGroupSortField? parsedField;
    for (final field in allowedFields) {
      if (field.name == parts[0]) {
        parsedField = field;
        break;
      }
    }
    if (parsedField == null) {
      return const LibraryGroupSortOption();
    }

    final dir = parts[1];
    if (dir != 'asc' && dir != 'desc') {
      return const LibraryGroupSortOption();
    }

    return LibraryGroupSortOption(
      field: parsedField,
      descending: dir == 'desc',
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LibraryGroupSortOption &&
        other.field == field &&
        other.descending == descending;
  }

  @override
  int get hashCode => Object.hash(field, descending);
}

class LibraryGroupSorter {
  static const String unknownAlbumName = '未知专辑';

  static int? normalizeYear(int? year) {
    if (year == null || year < 1000 || year > 9999) {
      return null;
    }
    return year;
  }

  // 取专辑内有效年份的众数；若频次相同则取较新年份；“未知专辑”固定返回 null
  static int? resolveAlbumYear(String albumName, List<Song> songs) {
    if (albumName == unknownAlbumName || songs.isEmpty) {
      return null;
    }

    final counts = <int, int>{};
    for (final song in songs) {
      final year = normalizeYear(song.year);
      if (year != null) {
        counts[year] = (counts[year] ?? 0) + 1;
      }
    }

    if (counts.isEmpty) {
      return null;
    }

    int? bestYear;
    int bestCount = -1;
    counts.forEach((year, count) {
      if (count > bestCount ||
          (count == bestCount && (bestYear == null || year > bestYear!))) {
        bestYear = year;
        bestCount = count;
      }
    });
    return bestYear;
  }

  static Map<String, int?> computeAlbumYears(Map<String, List<Song>> albums) {
    return {
      for (final entry in albums.entries)
        entry.key: resolveAlbumYear(entry.key, entry.value),
    };
  }

  // 取专辑内出现频次最高的歌手作为代表歌手
  static String resolveAlbumArtist(List<Song> songs) {
    if (songs.isEmpty) {
      return '未知歌手';
    }

    final counts = <String, int>{};
    for (final song in songs) {
      final artist = song.artist.trim();
      if (artist.isNotEmpty) {
        counts[artist] = (counts[artist] ?? 0) + 1;
      }
    }

    if (counts.isEmpty) {
      return '未知歌手';
    }

    String bestArtist = counts.keys.first;
    int bestCount = -1;
    counts.forEach((artist, count) {
      if (count > bestCount) {
        bestArtist = artist;
        bestCount = count;
      }
    });
    return bestArtist;
  }

  static int resolveGroupAlbumCount(List<Song> songs) {
    if (songs.isEmpty) {
      return 0;
    }
    return songs.map((song) => song.album).toSet().length;
  }

  static Map<String, int> computeGroupAlbumCounts(
    Map<String, List<Song>> groups,
  ) {
    return {
      for (final entry in groups.entries)
        entry.key: resolveGroupAlbumCount(entry.value),
    };
  }

  // 取分组内所有歌曲文件修改时间的最大值，缺失时返回 0
  static int resolveGroupLatestModifiedMs(
    List<Song> songs,
    int? Function(String filePath) modifiedMsLookup,
  ) {
    int latest = 0;
    for (final song in songs) {
      final modifiedMs = modifiedMsLookup(song.filePath) ?? 0;
      if (modifiedMs > latest) {
        latest = modifiedMs;
      }
    }
    return latest;
  }

  static List<String> sortGroups({
    required Map<String, List<Song>> groups,
    required LibraryGroupSortOption option,
    int? Function(String filePath)? modifiedMsLookup,
    Map<String, int?>? precomputedAlbumYears,
    Map<String, int>? precomputedAlbumCounts,
  }) {
    final names = groups.keys.toList();
    if (names.length <= 1) {
      return names;
    }

    final cache = PinyinCache.instance;
    final namePinyin = <String, String>{
      for (final name in names) name: cache.getFullPinyin(name),
    };

    int compareByName(String a, String b) {
      final pyCmp = namePinyin[a]!.compareTo(namePinyin[b]!);
      if (pyCmp != 0) return pyCmp;
      final lowerCmp = a.toLowerCase().compareTo(b.toLowerCase());
      if (lowerCmp != 0) return lowerCmp;
      return a.compareTo(b);
    }

    switch (option.field) {
      case LibraryGroupSortField.name:
        names.sort((a, b) {
          final cmp = compareByName(a, b);
          return option.descending ? -cmp : cmp;
        });
        return names;

      case LibraryGroupSortField.year:
        final years = precomputedAlbumYears ?? computeAlbumYears(groups);
        names.sort((a, b) {
          final yearA = years[a];
          final yearB = years[b];
          if (yearA == null && yearB == null) {
            return compareByName(a, b);
          }
          // 无年份专辑无论升降序均沉底
          if (yearA == null) return 1;
          if (yearB == null) return -1;
          final cmp = yearA.compareTo(yearB);
          if (cmp != 0) {
            return option.descending ? -cmp : cmp;
          }
          return compareByName(a, b);
        });
        return names;

      case LibraryGroupSortField.songCount:
        names.sort((a, b) {
          final cmp = groups[a]!.length.compareTo(groups[b]!.length);
          if (cmp != 0) {
            return option.descending ? -cmp : cmp;
          }
          return compareByName(a, b);
        });
        return names;

      case LibraryGroupSortField.artist:
        final years = precomputedAlbumYears ?? computeAlbumYears(groups);
        final artistNames = <String, String>{};
        final artistPinyin = <String, String>{};
        for (final name in names) {
          final artist = resolveAlbumArtist(groups[name]!);
          artistNames[name] = artist;
          artistPinyin[name] = cache.getFullPinyin(artist);
        }
        names.sort((a, b) {
          var cmp = artistPinyin[a]!.compareTo(artistPinyin[b]!);
          if (cmp == 0) {
            cmp = artistNames[a]!.toLowerCase().compareTo(
              artistNames[b]!.toLowerCase(),
            );
          }
          if (cmp != 0) {
            return option.descending ? -cmp : cmp;
          }
          // 同歌手内按年份降序（无年份沉底）→ 专辑名升序
          final yearA = years[a];
          final yearB = years[b];
          if (yearA != null || yearB != null) {
            if (yearA == null) return 1;
            if (yearB == null) return -1;
            final yearCmp = yearB.compareTo(yearA);
            if (yearCmp != 0) return yearCmp;
          }
          return compareByName(a, b);
        });
        return names;

      case LibraryGroupSortField.albumCount:
        final albumCounts =
            precomputedAlbumCounts ?? computeGroupAlbumCounts(groups);
        names.sort((a, b) {
          final cmp = albumCounts[a]!.compareTo(albumCounts[b]!);
          if (cmp != 0) {
            return option.descending ? -cmp : cmp;
          }
          return compareByName(a, b);
        });
        return names;

      case LibraryGroupSortField.recentlyUpdated:
        final lookup = modifiedMsLookup ?? (_) => 0;
        final latestMap = <String, int>{
          for (final name in names)
            name: resolveGroupLatestModifiedMs(groups[name]!, lookup),
        };
        names.sort((a, b) {
          final modA = latestMap[a]!;
          final modB = latestMap[b]!;
          if (modA <= 0 && modB <= 0) {
            return compareByName(a, b);
          }
          // 缺失修改时间的分组无论升降序均沉底
          if (modA <= 0) return 1;
          if (modB <= 0) return -1;
          final cmp = modA.compareTo(modB);
          if (cmp != 0) {
            return option.descending ? -cmp : cmp;
          }
          return compareByName(a, b);
        });
        return names;
    }
  }
}

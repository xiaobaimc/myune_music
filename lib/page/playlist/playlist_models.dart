import 'package:flutter/foundation.dart' show listEquals;
import 'package:uuid/uuid.dart';
import 'dart:typed_data';
import 'package:path/path.dart' as p;

import '../../lyrics/lyric_display_models.dart';

const Object _unset = Object();

class Song {
  final String title;
  final String artist;
  final String album;
  final String filePath;
  final String normalizedPath; // 缓存归一化路径，避免热路径上重复调用 p.normalize
  final Uint8List? albumArt;
  final Duration? duration;
  final int? trackNumber;
  final String? genre;
  final int? year;

  Song({
    required this.title,
    required this.artist,
    this.album = '未知专辑',
    required this.filePath,
    this.albumArt,
    this.duration,
    this.trackNumber,
    this.genre,
    this.year,
  }) : normalizedPath = p.normalize(filePath);

  Song copyWith({
    String? title,
    String? artist,
    String? album,
    String? filePath,
    Object? albumArt = _unset,
    Object? duration = _unset,
    Object? trackNumber = _unset,
    Object? genre = _unset,
    Object? year = _unset,
  }) {
    return Song(
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      filePath: filePath ?? this.filePath,
      albumArt: identical(albumArt, _unset)
          ? this.albumArt
          : albumArt as Uint8List?,
      duration: identical(duration, _unset)
          ? this.duration
          : duration as Duration?,
      trackNumber: identical(trackNumber, _unset)
          ? this.trackNumber
          : trackNumber as int?,
      genre: identical(genre, _unset) ? this.genre : genre as String?,
      year: identical(year, _unset) ? this.year : year as int?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'title': title,
      'artist': artist,
      'filePath': filePath,
      'genre': genre,
      'year': year,
    };
  }

  factory Song.fromJson(Map<String, dynamic> json) {
    final rawYear = json['year'];
    return Song(
      title: json['title'],
      artist: json['artist'],
      filePath: json['filePath'],
      genre: json['genre'] as String?,
      year: rawYear is int ? rawYear : (rawYear is num ? rawYear.toInt() : null),
    );
  }
}

// 歌单歌曲元数据缓存
class SongMetadataCacheEntry {
  // 0: 未读取扩展标签
  // 1: 仅读取过流派（兼容旧版 extraTagsLoaded: true）
  // 2: 已读取流派与年份
  static const int currentExtraTagsVersion = 2;

  final String title;
  final String artist;
  final String album;
  final int? durationMs;
  final int modifiedMs;
  final String? genre;
  final int? year;
  final int extraTagsVersion;

  bool get hasGenreTag => extraTagsVersion >= 1;
  bool get hasYearTag => extraTagsVersion >= 2;
  bool get extraTagsLoaded => extraTagsVersion >= currentExtraTagsVersion;

  const SongMetadataCacheEntry({
    required this.title,
    required this.artist,
    required this.album,
    required this.modifiedMs,
    this.durationMs,
    this.genre,
    this.year,
    this.extraTagsVersion = 0,
  });

  Map<String, dynamic> toJson() {
    return {
      'title': title,
      'artist': artist,
      'album': album,
      'durationMs': durationMs,
      'modifiedMs': modifiedMs,
      'genre': genre,
      'year': year,
      'extraTagsVersion': extraTagsVersion,
      // 保留旧字段，避免回退版本时无法识别已读流派
      'extraTagsLoaded': hasGenreTag,
    };
  }

  factory SongMetadataCacheEntry.fromJson(Map<String, dynamic> json) {
    final rawVersion = json['extraTagsVersion'];
    final int version = rawVersion is int
        ? rawVersion
        : (json['extraTagsLoaded'] == true ? 1 : 0);
    final rawYear = json['year'];
    final int? parsedYear = rawYear is int
        ? rawYear
        : (rawYear is num ? rawYear.toInt() : null);

    return SongMetadataCacheEntry(
      title: json['title'] ?? '',
      artist: json['artist'] ?? '',
      album: json['album'] ?? '',
      durationMs: json['durationMs'],
      modifiedMs: json['modifiedMs'] ?? 0,
      genre: json['genre'] as String?,
      year: parsedYear,
      extraTagsVersion: version,
    );
  }
}

class Playlist {
  final String id;
  String name;
  final bool isDefault;
  List<String> songFilePaths;
  List<Song>? songs; // 直接在歌单对象中存储已解析的歌曲

  // 保存当前歌单播放歌曲的索引
  int? currentPlayingIndex;

  // 标识是否为文件夹播放列表
  bool isFolderBased;
  // 存储相关文件夹路径
  List<String> folderPaths;

  Playlist({
    String? id,
    required this.name,
    this.isDefault = false,
    List<String>? songFilePaths,
    this.currentPlayingIndex,
    this.songs,
    this.isFolderBased = false,
    List<String>? folderPaths,
  }) : id = id ?? const Uuid().v4(),
       songFilePaths = songFilePaths ?? [],
       folderPaths = folderPaths ?? [];

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'isDefault': isDefault,
      'currentPlayingIndex': currentPlayingIndex,
      'isFolderBased': isFolderBased,
      'folderPaths': folderPaths,
    };
  }

  factory Playlist.fromJson(Map<String, dynamic> json) {
    return Playlist(
      id: json['id'],
      name: json['name'],
      isDefault: json['isDefault'] ?? false,
      currentPlayingIndex: json['currentPlayingIndex'],
      isFolderBased: json['isFolderBased'] ?? false,
      folderPaths: json['folderPaths'] != null
          ? List<String>.from(json['folderPaths'])
          : [],
    );
  }
}

class LyricLine {
  final Duration timestamp;
  final Duration? endTime;
  final List<String> texts;

  // 与 texts 一一对应的轨道角色；为 null 时表示普通 LRC（无法区分原文/翻译/注音）
  final List<LyricTextRole>? textRoles;

  // 与 texts 一一对应的 BCP-47 语言标签（主要用于 TTML 多语言翻译与注音）
  final List<String?>? textLanguages;

  final List<List<LyricToken>>? tokens;

  // 为 null 时表示无卡拉OK行
  final List<int>? karaokeTextIndices;

  final bool isInterlude;
  final Duration? interludeDuration;

  // 对唱副声部标识
  final bool isDuet;

  // 挂载在该主行上的背景人声子行
  final List<LyricLine> backgroundVocals;

  LyricLine({
    required this.timestamp,
    this.endTime,
    required this.texts,
    this.textRoles,
    this.textLanguages,
    this.tokens,
    this.karaokeTextIndices,
    this.isInterlude = false,
    this.interludeDuration,
    this.isDuet = false,
    this.backgroundVocals = const [],
  });

  bool get isKaraoke => tokens != null && tokens!.isNotEmpty;

  // 是否携带完整的结构化轨道角色信息
  bool get hasStructuredRoles =>
      textRoles != null && textRoles!.length == texts.length;

  // 包含前置背景人声在内的最早开始时间
  Duration get effectiveStartTime {
    Duration earliest = timestamp;
    for (final bg in backgroundVocals) {
      if (bg.timestamp < earliest) {
        earliest = bg.timestamp;
      }
    }
    return earliest;
  }

  // 包含逐字 token 与背景人声在内的最晚结束时间（无显式结束信息时返回 null）
  Duration? get effectiveEndTime {
    Duration? latest = endTime;
    if (isInterlude && interludeDuration != null) {
      final interludeEnd = timestamp + interludeDuration!;
      if (latest == null || interludeEnd > latest) {
        latest = interludeEnd;
      }
    }
    if (tokens != null) {
      for (final tokenList in tokens!) {
        for (final token in tokenList) {
          if (latest == null || token.end > latest) {
            latest = token.end;
          }
        }
      }
    }
    for (final bg in backgroundVocals) {
      final bgEnd = bg.effectiveEndTime ?? bg.timestamp;
      if (latest == null || bgEnd > latest) {
        latest = bgEnd;
      }
    }
    return latest;
  }

  LyricLine copyWith({
    Duration? timestamp,
    Duration? endTime,
    List<String>? texts,
    List<LyricTextRole>? textRoles,
    List<String?>? textLanguages,
    List<List<LyricToken>>? tokens,
    List<int>? karaokeTextIndices,
    bool? isInterlude,
    Duration? interludeDuration,
    bool? isDuet,
    List<LyricLine>? backgroundVocals,
    bool clearTextRoles = false,
    bool clearTextLanguages = false,
    bool clearTokens = false,
    bool clearKaraokeTextIndices = false,
  }) {
    return LyricLine(
      timestamp: timestamp ?? this.timestamp,
      endTime: endTime ?? this.endTime,
      texts: texts ?? this.texts,
      textRoles: clearTextRoles ? null : (textRoles ?? this.textRoles),
      textLanguages: clearTextLanguages
          ? null
          : (textLanguages ?? this.textLanguages),
      tokens: clearTokens ? null : (tokens ?? this.tokens),
      karaokeTextIndices: clearKaraokeTextIndices
          ? null
          : (karaokeTextIndices ?? this.karaokeTextIndices),
      isInterlude: isInterlude ?? this.isInterlude,
      interludeDuration: interludeDuration ?? this.interludeDuration,
      isDuet: isDuet ?? this.isDuet,
      backgroundVocals: backgroundVocals ?? this.backgroundVocals,
    );
  }
}

class LyricToken {
  final String text;
  final Duration start;
  final Duration end;

  LyricToken({required this.text, required this.start, required this.end});
}

// 歌词尾部的创作者与贡献者元信息（如 TTML 的 songwriters 与 AMLL 歌词作者）
class LyricCredits {
  final List<String> songwriters;
  final List<String> lyricAuthors;

  const LyricCredits({
    this.songwriters = const [],
    this.lyricAuthors = const [],
  });

  bool get isEmpty => songwriters.isEmpty && lyricAuthors.isEmpty;
  bool get isNotEmpty => !isEmpty;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LyricCredits &&
        listEquals(other.songwriters, songwriters) &&
        listEquals(other.lyricAuthors, lyricAuthors);
  }

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(songwriters), Object.hashAll(lyricAuthors));
}

class SongDetails {
  final String? title;
  final String? artist;
  final String? album;
  final Duration? duration;
  final Uint8List? albumArt;
  final int? bitrate;
  final int? sampleRate;
  final String filePath;
  final DateTime? created;
  final DateTime? modified;
  final int? year;
  final String? genre;
  final String? albumArtist;

  SongDetails({
    this.title,
    this.artist,
    this.album,
    this.duration,
    this.albumArt,
    this.bitrate,
    this.sampleRate,
    required this.filePath,
    this.created,
    this.modified,
    this.year,
    this.genre,
    this.albumArtist,
  });
}

class PlaybackState {
  final String? playlistId;
  final int songIndex;

  PlaybackState({this.playlistId, required this.songIndex});

  Map<String, dynamic> toJson() {
    return {'playlistId': playlistId, 'songIndex': songIndex};
  }

  factory PlaybackState.fromJson(Map<String, dynamic> json) {
    return PlaybackState(
      playlistId: json['playlistId'],
      songIndex: json['songIndex'],
    );
  }
}

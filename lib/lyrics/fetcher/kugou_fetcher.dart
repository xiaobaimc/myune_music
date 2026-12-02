// 参考 https://github.com/WisteriaZy/lyricGeter/tree/master/fetcher/kugou.py
// 签名算法参考 LDDC-Android KugouApi.kt

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../decryptor/krc_decryptor.dart';
import '../lyric_info_filter.dart';
import '../parser/krc_parser.dart';
import '../parser/parsed_models.dart';
import 'lyric_search_matcher.dart';

class KugouFetcher {
  // 签名密钥（来自 LDDC-Android）
  static const _signatureKey = 'LnT6xpN3khm36zse0QzvmgTZ3waWdRSA';
  static const _clientVer = '11070';

  final _krcParser = KrcParser();

  // 搜索歌曲并获取歌词
  Future<ParsedLyrics?> search(
    String title,
    String artist, {
    List<String>? artists,
    String? album,
    int? durationMs,
  }) async {
    try {
      final target = LyricSearchTarget.create(
        title: title,
        artist: artist,
        artists: artists,
        album: album,
        durationMs: durationMs,
      );

      final candidates = await _searchSongs(target, artist);
      if (candidates.isEmpty) return null;

      // 依次尝试前 3 个高分候选，避免首选曲目无歌词时直接放弃当前平台
      for (final songInfo in candidates.take(3)) {
        final hash = songInfo['hash'] as String? ?? '';
        if (hash.isEmpty) continue;
        final lyrics = await _getLyrics(hash);
        if (lyrics != null && lyrics.lines.isNotEmpty) {
          return lyrics;
        }
      }

      return null;
    } catch (_) {
      return null;
    }
  }

  static String _md5Hash(String text) {
    return md5.convert(utf8.encode(text)).toString();
  }

  // 生成 API 签名
  static String _generateSignature(Map<String, String> params) {
    final sorted = params.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final paramStr = sorted.map((e) => '${e.key}=${e.value}').join();
    return _md5Hash('$_signatureKey$paramStr$_signatureKey');
  }

  // 搜索歌曲，按多维度匹配得分降序返回候选列表
  Future<List<Map<String, dynamic>>> _searchSongs(
    LyricSearchTarget target,
    String rawArtist,
  ) async {
    final primaryKeyword = '$rawArtist ${target.title}'.trim();
    var songs = await _querySearchApi(primaryKeyword);
    var ranked = _rankKugouSongs(target, songs);

    // 主查询无有效匹配且带歌手名时，退回仅按歌名搜索一次
    if (ranked.isEmpty &&
        rawArtist.trim().isNotEmpty &&
        target.title.isNotEmpty) {
      songs = await _querySearchApi(target.title);
      ranked = _rankKugouSongs(target, songs);
    }

    return ranked.map((entry) {
      final selected = entry.item;
      return {
        'hash': selected['hash'] as String? ?? '',
        'title': selected['songname'] as String? ?? '',
        'artist': selected['singername'] as String? ?? '',
      };
    }).toList();
  }

  Future<List<Map<String, dynamic>>> _querySearchApi(String keyword) async {
    if (keyword.isEmpty) return const [];

    final mid = _md5Hash(DateTime.now().millisecondsSinceEpoch.toString());
    final clientTime = (DateTime.now().millisecondsSinceEpoch ~/ 1000)
        .toString();

    final params = <String, String>{
      'keyword': keyword,
      'page': '1',
      'pagesize': '10',
      'filter': '0',
      'userid': '0',
      'appid': '3116',
      'token': '',
      'clienttime': clientTime,
      'iscorrection': '1',
      'uuid': '-',
      'mid': mid,
      'dfid': '-',
      'clientver': _clientVer,
      'platform': 'AndroidFilter',
    };
    params['signature'] = _generateSignature(params);

    final headers = {
      'User-Agent': 'Android14-1070-$_clientVer-201-0-search-wifi',
      'KG-Rec': '1',
      'KG-RC': '1',
    };

    try {
      final uri = Uri.parse(
        'http://mobilecdn.kugou.com/api/v3/search/song',
      ).replace(queryParameters: params);

      final response = await http
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 10));

      if (response.statusCode != 200) return const [];

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (data['status'] != 1) return const [];

      final rawInfo =
          (data['data'] as Map<String, dynamic>?)?['info'] as List<dynamic>? ??
          [];

      // 展开同歌曲分组（group）中的不同版本，按 hash 去重
      final flattened = <Map<String, dynamic>>[];
      final seenHashes = <String>{};

      void addIfNew(Map<String, dynamic> item) {
        final hash = item['hash'] as String? ?? '';
        if (hash.isEmpty || !seenHashes.add(hash)) return;
        flattened.add(item);
      }

      for (final entry in rawInfo.whereType<Map<String, dynamic>>()) {
        addIfNew(entry);
        final group = entry['group'];
        if (group is List) {
          for (final sub in group.whereType<Map<String, dynamic>>()) {
            addIfNew(sub);
          }
        }
      }

      return flattened;
    } catch (_) {
      return const [];
    }
  }

  List<({Map<String, dynamic> item, LyricMatchResult match})> _rankKugouSongs(
    LyricSearchTarget target,
    List<Map<String, dynamic>> songs,
  ) {
    if (songs.isEmpty) return const [];

    return LyricSearchMatcher.rankCandidates(
      target: target,
      items: songs,
      extract: (song) {
        final songTitle = song['songname'] as String? ?? '';
        final singerName = song['singername'] as String? ?? '';
        final artistList = LyricTrackMetadata.splitArtists(
          singerName,
          const ['、', ',', '，', ';', '；'],
        );
        final albumName = song['album_name'] as String?;
        final durationSec = (song['duration'] as num?)?.toInt() ?? 0;

        return LyricSearchCandidate(
          title: songTitle,
          artists: artistList,
          album: albumName,
          durationMs: durationSec > 0 ? durationSec * 1000 : null,
        );
      },
    );
  }

  // 获取歌词
  Future<ParsedLyrics?> _getLyrics(String songHash) async {
    try {
      // 搜索歌词候选
      final candidate = await _searchLyricCandidate(songHash);
      if (candidate == null) return null;

      final lyricId = candidate['id'] as String;
      final accessKey = candidate['accesskey'] as String;

      // 下载加密歌词
      final encryptedContent = await _downloadLyric(lyricId, accessKey);
      if (encryptedContent == null) return null;

      // 解密
      final decrypted = KrcDecryptor.decrypt(encryptedContent);
      if (decrypted == null) return null;

      // 解析
      return _krcParser.parse(decrypted);
    } catch (_) {
      return null;
    }
  }

  // 搜索歌词候选
  Future<Map<String, String>?> _searchLyricCandidate(String songHash) async {
    final mid = _md5Hash(DateTime.now().millisecondsSinceEpoch.toString());
    final clientTime = (DateTime.now().millisecondsSinceEpoch ~/ 1000)
        .toString();

    final params = <String, String>{
      'clienttime': clientTime,
      'mid': mid,
      'clientver': _clientVer,
      'dfid': '-',
      'appid': '3116',
      'keyword': '%20',
      'bitrate': '0',
      'album_id': '0',
      'hash': songHash,
      'album_audio_id': '',
    };
    params['signature'] = _generateSignature(params);

    final headers = {
      'User-Agent': 'Android14-1070-$_clientVer-201-0-Lyric-wifi',
    };

    final uri = Uri.parse(
      'https://krcs.kugou.com/search',
    ).replace(queryParameters: params);

    final response = await http
        .get(uri, headers: headers)
        .timeout(const Duration(seconds: 10));

    if (response.statusCode != 200) return null;

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final candidates = data['candidates'] as List<dynamic>? ?? [];
    if (candidates.isEmpty) return null;

    final first = candidates[0] as Map<String, dynamic>;
    final id = first['id']?.toString();
    final accesskey = first['accesskey']?.toString();
    if (id == null || accesskey == null) return null;

    return {'id': id, 'accesskey': accesskey};
  }

  // 下载加密歌词内容（Base64 编码的 KRC）
  Future<String?> _downloadLyric(String lyricId, String accessKey) async {
    final params = {
      'id': lyricId,
      'accesskey': accessKey,
      'fmt': 'krc',
      'charset': 'utf8',
      'client': 'mobi',
      'ver': '1',
    };

    final headers = {
      'User-Agent': 'Android14-1070-$_clientVer-201-0-Lyric-wifi',
    };

    final uri = Uri.parse(
      'http://lyrics.kugou.com/download',
    ).replace(queryParameters: params);

    final response = await http
        .get(uri, headers: headers)
        .timeout(const Duration(seconds: 10));

    if (response.statusCode != 200) return null;

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    return data['content'] as String?;
  }
}

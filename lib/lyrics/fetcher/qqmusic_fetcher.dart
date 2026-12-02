// 参考 https://github.com/WisteriaZy/lyricGeter/tree/master/fetcher/qqmusic.py
// 参考: https://github.com/chenmozhijin/LDDC

import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import '../decryptor/qrc_decryptor.dart';
import '../parser/parsed_models.dart';
import '../parser/qrc_parser.dart';
import 'lyric_search_matcher.dart';

class QQMusicFetcher {
  static const _baseUrl = 'https://u.y.qq.com/cgi-bin/musicu.fcg';

  final _qrcParser = QrcParser();

  /// Session 通用参数
  late Map<String, dynamic> _comm;
  bool _inited = false;

  QQMusicFetcher() {
    final romSuffix = ['5', '4', '2'][Random().nextInt(3)];
    _comm = {
      'ct': 11,
      'cv': '1003006',
      'v': '1003006',
      'os_ver': '15',
      'phonetype': '24122RKC7C',
      'rom':
          'Redmi/miro/miro:15/AE3A.240806.005/OS2.0.10$romSuffix.0.VOMCNXM:user/release-keys',
      'tmeAppID': 'qqmusiclight',
      'nettype': 'NETWORK_WIFI',
      'udid': '0',
    };
  }

  /// 搜索歌曲并获取歌词 同时返回歌曲 ID（用于 AMLL 查询）。
  Future<({ParsedLyrics? lyrics, int? songId})> search(
    String title,
    String artist, {
    List<String>? artists,
    String? album,
    int? durationMs,
  }) async {
    try {
      await _ensureSession();

      final target = LyricSearchTarget.create(
        title: title,
        artist: artist,
        artists: artists,
        album: album,
        durationMs: durationMs,
      );

      // 搜索歌曲候选
      final candidates = await _searchSongs(target, artist);
      if (candidates.isEmpty) return (lyrics: null, songId: null);

      // 依次尝试前 3 个高分候选，避免首选曲目无歌词时直接放弃当前平台
      for (final songInfo in candidates.take(3)) {
        final songId = songInfo['id'] as int;
        final lyrics = await _getLyrics(songInfo);
        if (lyrics != null && lyrics.lines.isNotEmpty) {
          return (lyrics: lyrics, songId: songId);
        }
      }

      return (lyrics: null, songId: null);
    } catch (_) {
      return (lyrics: null, songId: null);
    }
  }

  // 初始化 Session
  Future<void> _ensureSession() async {
    if (_inited) return;

    final data = await _request('GetSession', 'music.getSession.session', {
      'caller': 0,
      'uid': '0',
      'vkey': 0,
    });

    final session = data['session'] as Map<String, dynamic>;
    _comm['uid'] = session['uid'];
    _comm['sid'] = session['sid'];
    _comm['userip'] = session['userip'];
    _inited = true;
  }

  // 统一 API 请求
  Future<Map<String, dynamic>> _request(
    String method,
    String module,
    Map<String, dynamic> param,
  ) async {
    if (!_inited && method != 'GetSession') {
      await _ensureSession();
    }

    final body = jsonEncode({
      'comm': _comm,
      'request': {'method': method, 'module': module, 'param': param},
    });

    final response = await http
        .post(
          Uri.parse(_baseUrl),
          headers: {
            'cookie': 'tmeLoginType=-1;',
            'content-type': 'application/json',
            'accept-encoding': 'gzip',
            'user-agent': 'okhttp/3.14.9',
          },
          body: body,
        )
        .timeout(const Duration(seconds: 10));

    if (response.statusCode != 200) {
      throw Exception('QQ Music API HTTP ${response.statusCode}');
    }

    final data =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;

    if (data['code'] != 0) {
      throw Exception('QQ Music API error code: ${data['code']}');
    }

    final requestData = data['request'] as Map<String, dynamic>;
    if (requestData['code'] != 0) {
      throw Exception('QQ Music request error: ${requestData['code']}');
    }

    return requestData['data'] as Map<String, dynamic>;
  }

  // 搜索歌曲，按多维度匹配得分降序返回候选列表
  Future<List<Map<String, dynamic>>> _searchSongs(
    LyricSearchTarget target,
    String rawArtist,
  ) async {
    final primaryQuery = '${target.title} $rawArtist'.trim();
    var songs = await _querySearchApi(primaryQuery);
    var ranked = _rankQQSongs(target, songs);

    // 主查询无有效匹配且带歌手名时，退回仅按歌名搜索一次
    if (ranked.isEmpty && rawArtist.trim().isNotEmpty && target.title.isNotEmpty) {
      songs = await _querySearchApi(target.title);
      ranked = _rankQQSongs(target, songs);
    }

    return ranked.map((entry) {
      final song = entry.item;
      final singers = song['singer'] as List<dynamic>? ?? [];
      final artistNames = singers
          .whereType<Map<String, dynamic>>()
          .map((s) => s['name'] as String? ?? '')
          .where((n) => n.isNotEmpty)
          .join(', ');
      final albumMap = song['album'] as Map<String, dynamic>?;

      return {
        'id': (song['id'] as num?)?.toInt() ?? 0,
        'mid': song['mid'] as String? ?? '',
        'title':
            (song['title'] as String?) ?? (song['name'] as String?) ?? '',
        'artist': artistNames,
        'album':
            (albumMap?['name'] as String?) ??
            (albumMap?['title'] as String?) ??
            '',
        'duration': (song['interval'] as num?)?.toInt() ?? 0,
      };
    }).toList();
  }

  Future<List<Map<String, dynamic>>> _querySearchApi(String query) async {
    if (query.isEmpty) return const [];

    final data = await _request(
      'DoSearchForQQMusicDesktop',
      'music.search.SearchCgiService',
      {'query': query, 'page_num': 1, 'num_per_page': 10, 'search_type': 0},
    );

    final songs =
        ((data['body'] as Map<String, dynamic>?)?['song']
                as Map<String, dynamic>?)?['list']
            as List<dynamic>? ??
        [];

    return songs.whereType<Map<String, dynamic>>().toList();
  }

  List<({Map<String, dynamic> item, LyricMatchResult match})> _rankQQSongs(
    LyricSearchTarget target,
    List<Map<String, dynamic>> songs,
  ) {
    if (songs.isEmpty) return const [];

    return LyricSearchMatcher.rankCandidates(
      target: target,
      items: songs,
      extract: (song) {
        final rawTitle =
            (song['title'] as String?) ?? (song['name'] as String?) ?? '';
        final subtitle = (song['subtitle'] as String?)?.trim() ?? '';
        final fullTitle = subtitle.isNotEmpty && !rawTitle.contains(subtitle)
            ? '$rawTitle ($subtitle)'
            : rawTitle;

        final singers = song['singer'] as List<dynamic>? ?? [];
        final artistNames = singers
            .whereType<Map<String, dynamic>>()
            .map((s) => s['name'] as String? ?? '')
            .where((n) => n.isNotEmpty)
            .toList();

        final albumMap = song['album'] as Map<String, dynamic>?;
        final albumName =
            (albumMap?['name'] as String?) ?? (albumMap?['title'] as String?);
        final intervalSec = (song['interval'] as num?)?.toInt() ?? 0;

        return LyricSearchCandidate(
          title: fullTitle,
          artists: artistNames,
          album: albumName,
          durationMs: intervalSec > 0 ? intervalSec * 1000 : null,
        );
      },
    );
  }

  // 获取歌词（加密 QRC 解密 解析，含翻译与罗马音）
  Future<ParsedLyrics?> _getLyrics(Map<String, dynamic> song) async {
    final songId = song['id'] as int;
    final songTitle = song['title'] as String? ?? '';
    final songArtist = song['artist'] as String? ?? '';
    final songAlbum = song['album'] as String? ?? '';
    final duration = song['duration'] as int? ?? 0;

    final param = {
      'albumName': base64Encode(utf8.encode(songAlbum)),
      'crypt': 1,
      'ct': 19,
      'cv': 2111,
      'interval': duration,
      'lrc_t': 0,
      'qrc': 1,
      'qrc_t': 0,
      'roma': 1,
      'roma_t': 0,
      'singerName': base64Encode(utf8.encode(songArtist)),
      'songID': songId,
      'songName': base64Encode(utf8.encode(songTitle)),
      'trans': 1,
      'trans_t': 0,
      'type': 0,
    };

    final data = await _request(
      'GetPlayLyricInfo',
      'music.musichallSong.PlayLyricInfo',
      param,
    );

    // 解密各类歌词字段
    final origLrc = data['lyric'] as String? ?? '';
    final transLrc = data['trans'] as String? ?? '';
    final romaLrc = data['roma'] as String? ?? '';

    // 判断加密类型
    final qrcT = data['qrc_t'] as int? ?? 0;
    final lrcT = data['lrc_t'] as int? ?? 0;
    final origT = qrcT != 0 ? qrcT : lrcT;
    final transT = data['trans_t'] as int? ?? 0;
    final romaT = data['roma_t'] as int? ?? 0;

    // 解密原文
    final origDecrypted = (origLrc.isNotEmpty && origT != 0)
        ? QrcDecryptor.decrypt(origLrc)
        : null;

    // 解密翻译
    final transDecrypted = (transLrc.isNotEmpty && transT != 0)
        ? QrcDecryptor.decrypt(transLrc)
        : null;

    // 解密罗马音
    final romaDecrypted = (romaLrc.isNotEmpty && romaT != 0)
        ? QrcDecryptor.decrypt(romaLrc)
        : null;

    if (origDecrypted == null) return null;

    // 解析翻译
    final translationLines = <ParsedLine>[];
    if (transDecrypted != null) {
      translationLines.addAll(_qrcParser.parse(transDecrypted).lines);
    }

    // 解析罗马音（逐字或行级都可能，交给 LyricConverter 按时间戳匹配）
    final romajiLines = <ParsedLine>[];
    if (romaDecrypted != null) {
      romajiLines.addAll(_qrcParser.parse(romaDecrypted).lines);
    }

    // 解析原文
    final origParsed = _qrcParser.parse(origDecrypted);
    if (origParsed.lines.isEmpty) return null;

    return ParsedLyrics(
      tags: origParsed.tags,
      lines: origParsed.lines,
      translationLines: translationLines,
      romajiLines: romajiLines,
    );
  }
}

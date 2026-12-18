import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:myune_music/lyrics/lyric_info_filter.dart';
import 'package:myune_music/lyrics/lyrics_handler.dart';
import 'package:myune_music/lyrics/parser/lyric_converter.dart';
import 'package:myune_music/lyrics/parser/ttml_parser.dart';
import 'package:myune_music/page/playlist/playlist_models.dart';
import 'package:myune_music/page/setting/settings_provider.dart';
import 'package:myune_music/services/notification_service.dart';
import 'package:myune_music/widgets/lyrics_widget.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final parser = TtmlParser();

  group('TtmlParser 时间表达式解析', () {
    test('支持时钟时间与偏移单位', () {
      expect(TtmlParser.parseTimeMs('01:02:03.456'), 3723456);
      expect(TtmlParser.parseTimeMs('02:05.5'), 125500);
      expect(TtmlParser.parseTimeMs('12.345'), 12345);
      expect(TtmlParser.parseTimeMs('12.345s'), 12345);
      expect(TtmlParser.parseTimeMs('750ms'), 750);
      expect(TtmlParser.parseTimeMs('1.5m'), 90000);
      expect(TtmlParser.parseTimeMs('0.5h'), 1800000);
      expect(TtmlParser.parseTimeMs('invalid'), isNull);
      expect(TtmlParser.parseTimeMs(''), isNull);
    });

    test('支持 dur 属性推算结束时间且不丢弃无 itunes:key 的通用 TTML 行', () {
      const xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml">
  <body>
    <div>
      <p begin="10s" dur="3.5s">通用 TTML 行</p>
      <p begin="00:15.000" end="00:18.250">第二行歌词</p>
    </div>
  </body>
</tt>
''';
      final parsed = parser.parse(xml);
      expect(parsed.lines.length, 2);
      expect(parsed.lines[0].startMs, 10000);
      expect(parsed.lines[0].endMs, 13500);
      expect(parsed.lines[0].text, '通用 TTML 行');
      expect(parsed.lines[0].hasWordTimestamps, isFalse);
      expect(parsed.lines[1].startMs, 15000);
      expect(parsed.lines[1].endMs, 18250);
    });
  });

  group('TtmlParser 空白处理与 Ruby 基文本提取', () {
    test('区分 XML 缩进换行与行内英文空格', () {
      const xml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:itunes="http://itunes.apple.com/lyric-ttml-extensions"
    itunes:timing="Word">
  <body>
    <div itunes:songPart="Verse">
      <p begin="00:01.000" end="00:03.000"><span begin="00:01.000" end="00:01.800">Hello</span> <span begin="00:01.900" end="00:03.000">world</span></p>
      <p begin="00:04.000" end="00:06.000">
        <span begin="00:04.000" end="00:05.000">こ</span>
        <span begin="00:05.000" end="00:06.000">れ</span>
      </p>
    </div>
  </body>
</tt>
''';
      final parsed = parser.parse(xml);
      expect(parsed.lines.length, 2);
      expect(parsed.lines[0].text, 'Hello world');
      expect(parsed.lines[0].words.map((w) => w.text).toList(), [
        'Hello ',
        'world',
      ]);
      expect(parsed.lines[0].songPart, 'Verse');
      // 格式化缩进不引入中文/日文间多余空格
      expect(parsed.lines[1].text, 'これ');
      expect(parsed.lines[1].words.map((w) => w.text).toList(), ['こ', 'れ']);
    });

    test('Ruby 容器提取基文本并聚合注音时间范围，不重复拼接假名', () {
      const xml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:tts="http://www.w3.org/ns/ttml#styling"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    itunes:timing="Word">
  <body>
    <div>
      <p begin="00:27.690" end="00:28.500">
        <span tts:ruby="container">
          <span tts:ruby="base">所</span>
          <span tts:ruby="textContainer">
            <span tts:ruby="text" begin="00:27.690" end="00:27.820">しょ</span>
          </span>
        </span>
        <span tts:ruby="container">
          <span tts:ruby="base">詮</span>
          <span tts:ruby="textContainer">
            <span tts:ruby="text" begin="00:27.820" end="00:27.880">せ</span>
            <span tts:ruby="text" begin="00:27.880" end="00:27.950">ん</span>
          </span>
        </span>
      </p>
    </div>
  </body>
</tt>
''';
      final parsed = parser.parse(xml);
      expect(parsed.lines.length, 1);
      final line = parsed.lines.first;
      expect(line.text, '所詮');
      expect(line.words.length, 2);
      expect(line.words[0].startMs, 27690);
      expect(line.words[0].endMs, 27820);
      expect(line.words[1].startMs, 27820);
      expect(line.words[1].endMs, 27950);
    });
  });

  group('TtmlParser 翻译、逐字音译、背景人声与对唱', () {
    test('合并 iTunesMetadata 侧车多语言翻译、逐字音译及背景人声', () {
      const xml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    xml:lang="ja"
    itunes:timing="Word">
  <head>
    <metadata>
      <ttm:title>Sample</ttm:title>
      <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
        <translations>
          <translation type="subtitle" xml:lang="en">
            <text for="L1">Sky breeze <span ttm:role="x-bg">(echo)</span></text>
          </translation>
          <translation type="subtitle" xml:lang="zh-Hans">
            <text for="L1">天空的微风 <span ttm:role="x-bg">（回声）</span></text>
          </translation>
        </translations>
        <transliterations>
          <transliteration xml:lang="ja-Latn">
            <text for="L1">
              <span begin="00:01.000" end="00:01.500">sora </span>
              <span begin="00:01.500" end="00:02.000">no</span>
            </text>
          </transliteration>
        </transliterations>
      </iTunesMetadata>
    </metadata>
  </head>
  <body>
    <div itunes:song-part="Chorus">
      <p begin="00:01.000" end="00:03.500" itunes:key="L1">
        <span begin="00:01.000" end="00:01.500">空</span>
        <span begin="00:01.500" end="00:02.000">の</span>
        <span ttm:role="x-bg" begin="00:02.200" end="00:03.400">
          <span begin="00:02.200" end="00:02.800">(こだ</span>
          <span begin="00:02.800" end="00:03.400">ま)</span>
        </span>
      </p>
    </div>
  </body>
</tt>
''';
      final parsed = parser.parse(xml);
      expect(parsed.tags['title'], 'Sample');
      expect(parsed.lines.length, 1);

      final line = parsed.lines.first;
      expect(line.translations.length, 2);
      expect(line.romanizations.length, 1);
      expect(line.romanizations.first.hasWordTimestamps, isTrue);
      expect(line.backgroundVocals.length, 1);
      expect(line.backgroundVocals.first.text, 'こだま');
      expect(line.backgroundVocals.first.translations.length, 2);

      // 按简体中文偏好转换：自动选择 zh-Hans 翻译，并保留逐字音译为第二组卡拉OK词块
      final zhLines = LyricConverter.convert(
        parsed,
        preferredLanguages: const ['zh-Hans', 'zh-CN', 'zh'],
      );
      expect(zhLines.length, 1);
      final converted = zhLines.first;
      expect(converted.texts, ['空の', '天空的微风', 'sora no']);
      expect(converted.tokens?.length, 2);
      expect(converted.karaokeTextIndices, [0, 2]);
      expect(converted.backgroundVocals.length, 1);
      expect(converted.backgroundVocals.first.texts, ['こだま', '回声']);
      expect(converted.backgroundVocals.first.isKaraoke, isTrue);

      // 切换英语偏好时自动选用英文翻译
      final enLines = LyricConverter.convert(
        parsed,
        preferredLanguages: const ['en-US', 'en'],
      );
      expect(enLines.first.texts[1], 'Sky breeze');
      expect(enLines.first.backgroundVocals.first.texts[1], 'echo');
    });

    test('ttm:agent 对唱交替与 group 合唱处理', () {
      const xml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    itunes:timing="Line"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal">
  <head>
    <metadata>
      <ttm:agent type="person" xml:id="v1"/>
      <ttm:agent type="person" xml:id="v2"/>
      <ttm:agent type="group" xml:id="v1000"/>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="00:01.000" end="00:03.000" ttm:agent="v1">A1</p>
      <p begin="00:03.000" end="00:05.000" ttm:agent="v1">A2</p>
      <p begin="00:05.000" end="00:07.000" ttm:agent="v2">B1</p>
      <p begin="00:07.000" end="00:09.000" ttm:agent="v1000">Chorus</p>
      <p begin="00:09.000" end="00:11.000" ttm:agent="v2">B2</p>
      <p begin="00:11.000" end="00:13.000" ttm:agent="v1">A3</p>
    </div>
  </body>
</tt>
''';
      final parsed = parser.parse(xml);
      expect(parsed.lines.map((l) => l.isDuet).toList(), [
        false, // v1 -> left
        false, // v1 -> stays left
        true, // v2 -> flips right
        false, // group -> left, does not mutate solo turn
        true, // v2 -> stays right
        false, // v1 -> flips back left
      ]);
    });

    test('LyricInfoFilter 重建行时保留 endTime、isDuet 与 backgroundVocals', () {
      const xml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    itunes:timing="Line">
  <head>
    <metadata>
      <ttm:agent type="other" xml:id="v2"/>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="00:05.000" end="00:08.000" ttm:agent="v2">
        作词：张三
        <span ttm:role="x-translation" xml:lang="zh">真正的歌词</span>
        <span ttm:role="x-bg" begin="00:06.000" end="00:07.500">(和声)</span>
      </p>
    </div>
  </body>
</tt>
''';
      final lines = LyricConverter.convert(parser.parse(xml));
      final filtered = LyricInfoFilter.filter(lines);
      expect(filtered.length, 1);
      expect(filtered.first.texts, ['真正的歌词']);
      expect(filtered.first.endTime, const Duration(milliseconds: 8000));
      expect(filtered.first.isDuet, isTrue);
      expect(filtered.first.backgroundVocals.length, 1);
      expect(filtered.first.backgroundVocals.first.texts, ['和声']);
    });
  });

  group('LyricsHandler 重叠对唱同步与间奏防误判', () {
    late Directory tempDir;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = await Directory.systemTemp.createTemp('ttml_sync_test');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('重叠对唱同时高亮多行且不会误插间奏，前置背景人声提前激活', () async {
      const duetTtml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    itunes:timing="Word">
  <head>
    <metadata>
      <ttm:agent type="person" xml:id="v1"/>
      <ttm:agent type="person" xml:id="v2"/>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="00:01.000" end="00:06.000" ttm:agent="v1">
        <span begin="00:01.000" end="00:06.000">Lead long line</span>
      </p>
      <p begin="00:03.000" end="00:05.000" ttm:agent="v2">
        <span begin="00:03.000" end="00:05.000">Overlap duet</span>
      </p>
      <p begin="00:16.000" end="00:19.000" ttm:agent="v2">
        <span ttm:role="x-bg" begin="00:15.200" end="00:15.900">(pre-echo)</span>
        <span begin="00:16.000" end="00:19.000">After interlude</span>
      </p>
    </div>
  </body>
</tt>
''';
      final songPath = p.join(tempDir.path, 'duet.mp3');
      await File(p.join(tempDir.path, 'duet.ttml')).writeAsString(duetTtml);

      final settings = SettingsProvider();
      await settings.initializationFuture;
      settings.setLyricSourceOrder(['ttml']);

      final handler = LyricsHandler(
        settingsProvider: settings,
        notificationService: NotificationService(),
        notifyListeners: () {},
        getCurrentSong: () => null,
      );
      addTearDown(handler.dispose);

      await handler.loadLyricsForSong(songPath);

      // L0(1s-6s), L1(3s-5s) 重叠无间奏；6s 到 15.2s 空档 9.2s (>8s) 插入 1 个间奏，然后 L2(16s, 前置BG 15.2s)
      expect(handler.currentLyrics.length, 4);
      expect(handler.currentLyrics[2].isInterlude, isTrue);
      expect(handler.currentLyrics[2].isDuet, isTrue); // 跟随下一位右声部对齐
      expect(
        handler.currentLyrics[2].timestamp,
        const Duration(milliseconds: 6000),
      );

      // 2s: 仅 L0 活跃
      handler.updateLyricLine(const Duration(milliseconds: 2000));
      expect(handler.currentLyricLineIndex, 0);
      expect(handler.activeLyricLineIndices, {0});

      // 4s: L0 与 L1 同时重叠活跃，锚点保持在最早的活跃行 L0
      handler.updateLyricLine(const Duration(milliseconds: 4000));
      expect(handler.currentLyricLineIndex, 0);
      expect(handler.activeLyricLineIndices, {0, 1});

      // 5.5s: L1 唱完而 L0 仍在继续，没有新行开始 -> L1 保持高亮不提前熄灭，锚点保持 L0
      handler.updateLyricLine(const Duration(milliseconds: 5500));
      expect(handler.currentLyricLineIndex, 0);
      expect(handler.activeLyricLineIndices, {0, 1});

      // 10s: 进入间奏 -> 旧高亮集合统一退场，切到间奏行
      handler.updateLyricLine(const Duration(milliseconds: 10000));
      expect(handler.currentLyricLineIndex, 2);
      expect(handler.activeLyricLineIndices, {2});

      // 回拖进度到 5.5s 时，无状态重建活跃集为正在唱的 L0
      handler.updateLyricLine(const Duration(milliseconds: 5500));
      expect(handler.currentLyricLineIndex, 0);
      expect(handler.activeLyricLineIndices, {0});

      // 15.5s: 主唱还没到 16s，但前置背景人声从 15.2s 开始，提前激活 L2 (索引 3)
      handler.updateLyricLine(const Duration(milliseconds: 15500));
      expect(handler.currentLyricLineIndex, 3);
      expect(handler.activeLyricLineIndices, {3});
    });

    test('背景和声微小尾音交叠（<= 120ms）自动截断，避免拖延下一句交接', () {
      const bgTailXml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    itunes:timing="Word">
  <body>
    <div>
      <p begin="00:52.500" end="00:54.164" itunes:key="L4">
        <span begin="00:52.500" end="00:54.164">沉默的对我哭诉</span>
        <span ttm:role="x-bg" begin="00:53.556" end="00:54.562">
          <span begin="00:53.556" end="00:53.791">(哭</span>
          <span begin="00:54.270" end="00:54.562">诉)</span>
        </span>
      </p>
      <p begin="00:54.502" end="00:57.640" itunes:key="L5">
        <span begin="00:54.502" end="00:57.640">贝克街旁的圆形广场</span>
      </p>
    </div>
  </body>
</tt>
''';
      final parsed = parser.parse(bgTailXml);
      expect(parsed.lines.length, 2);
      // 54562 - 54502 = 60ms <= 120ms，自动截断到 L5 起点 54502
      expect(parsed.lines[0].backgroundVocals.single.endMs, 54502);
      expect(parsed.lines[0].backgroundVocals.single.words.last.endMs, 54502);
    });

    test('嵌套长句对唱保持连贯高亮，等到下一句开始时统一退场并推进锚点', () async {
      const chorusTtml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    itunes:timing="Word">
  <head>
    <metadata>
      <ttm:agent type="person" xml:id="v1"/>
      <ttm:agent type="other" xml:id="v2"/>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="00:01.000" end="00:06.500" ttm:agent="v2" itunes:key="L1">
        <span begin="00:01.000" end="00:06.500">如果邪恶 是华丽残酷的乐章</span>
      </p>
      <p begin="00:02.000" end="00:04.000" ttm:agent="v1" itunes:key="L2">
        <span begin="00:02.000" end="00:04.000">脚步声 预料的软皮鞋跟</span>
      </p>
      <p begin="00:04.300" end="00:07.000" ttm:agent="v1" itunes:key="L3">
        <span begin="00:04.300" end="00:07.000">他推开门晚风晃了煤油灯 一阵</span>
      </p>
      <p begin="00:06.700" end="00:09.000" ttm:agent="v2" itunes:key="L4">
        <span begin="00:06.700" end="00:09.000">它的终场 我会 亲手写上</span>
      </p>
    </div>
  </body>
</tt>
''';
      final songPath = p.join(tempDir.path, 'chorus.mp3');
      await File(p.join(tempDir.path, 'chorus.ttml')).writeAsString(chorusTtml);

      final settings = SettingsProvider();
      await settings.initializationFuture;
      settings.setLyricSourceOrder(['ttml']);

      final handler = LyricsHandler(
        settingsProvider: settings,
        notificationService: NotificationService(),
        notifyListeners: () {},
        getCurrentSong: () => null,
      );
      addTearDown(handler.dispose);

      await handler.loadLyricsForSong(songPath);
      expect(handler.currentLyrics.length, 4);
      expect(handler.currentLyrics.map((l) => l.isDuet).toList(), [
        true,
        false,
        false,
        true,
      ]);

      // 1.5s: 仅 L0(v2) 活跃
      handler.updateLyricLine(const Duration(milliseconds: 1500));
      expect(handler.currentLyricLineIndex, 0);
      expect(handler.activeLyricLineIndices, {0});

      // 2.5s: L0 与 L1 重叠，锚点保持最早的 L0
      handler.updateLyricLine(const Duration(milliseconds: 2500));
      expect(handler.currentLyricLineIndex, 0);
      expect(handler.activeLyricLineIndices, {0, 1});

      // 4.1s: L1 刚结束、L2 尚未开始，L0 仍在唱 -> L1 保持高亮不提前熄灭，锚点保持 0
      handler.updateLyricLine(const Duration(milliseconds: 4100));
      expect(handler.currentLyricLineIndex, 0);
      expect(handler.activeLyricLineIndices, {0, 1});

      // 4.5s: L2 开始，与 L0 重叠 -> 夹在中间的 L1 保持连贯高亮（不出现亮-暗-亮断层），锚点保持 0
      handler.updateLyricLine(const Duration(milliseconds: 4500));
      expect(handler.currentLyricLineIndex, 0);
      expect(handler.activeLyricLineIndices, {0, 1, 2});

      // 6.6s: L0 结束、L2 仍在唱，L3 尚未开始 -> 不单独熄灭，等待下一句 L3
      handler.updateLyricLine(const Duration(milliseconds: 6600));
      expect(handler.currentLyricLineIndex, 0);
      expect(handler.activeLyricLineIndices, {0, 1, 2});

      // 6.8s: L3 开始（L2 仍在唱）-> L0 与 L1 统一退场，锚点平滑推进到 L2，高亮为 {2, 3}
      handler.updateLyricLine(const Duration(milliseconds: 6800));
      expect(handler.currentLyricLineIndex, 2);
      expect(handler.activeLyricLineIndices, {2, 3});
    });
  });

  group('TTML 创作者与歌词作者元信息解析与展示', () {
    test('解析 iTunesMetadata songwriters 与 AMLL 歌词作者用户名并去重', () {
      const xml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    xmlns:amll="http://www.example.com/ns/amll"
    itunes:timing="Line">
  <head>
    <metadata>
      <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
        <songwriters>
          <songwriter>Brendon Urie</songwriter>
          <songwriter>Joel Little</songwriter>
          <songwriter>Taylor Swift</songwriter>
          <songwriter>Brendon Urie</songwriter>
          <songwriter>   </songwriter>
        </songwriters>
      </iTunesMetadata>
      <amll:meta key="ttmlAuthorGithub" value="42886855"/>
      <amll:meta key="ttmlAuthorGithub" value="250306205"/>
      <amll:meta key="ttmlAuthorGithubLogin" value="ArSrNa"/>
      <amll:meta key="ttmlAuthorGithubLogin" value="kid141252010"/>
      <amll:meta key="ttmlAuthorGithubLogin" value="ArSrNa"/>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="00:01.000" end="00:03.000">Me-e-e</p>
    </div>
  </body>
</tt>
''';
      final parsed = parser.parse(xml);
      expect(parsed.songwriters, [
        'Brendon Urie',
        'Joel Little',
        'Taylor Swift',
      ]);
      expect(parsed.lyricAuthors, ['ArSrNa', 'kid141252010']);
      expect(
        parsed.tags['songwriters'],
        'Brendon Urie / Joel Little / Taylor Swift',
      );

      final credits = LyricConverter.extractCredits(parsed);
      expect(credits.isNotEmpty, isTrue);
      expect(credits.songwriters, [
        'Brendon Urie',
        'Joel Little',
        'Taylor Swift',
      ]);
      expect(credits.lyricAuthors, ['ArSrNa', 'kid141252010']);
    });

    test('仅存在 ttmlAuthorGithub 数字 ID 时回退为 GitHub #ID', () {
      const xml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:amll="http://www.example.com/ns/amll">
  <head>
    <metadata>
      <amll:meta key="ttmlAuthorGithub" value="123456"/>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="00:01.000" end="00:03.000">Sample</p>
    </div>
  </body>
</tt>
''';
      final parsed = parser.parse(xml);
      expect(parsed.songwriters, isEmpty);
      expect(parsed.lyricAuthors, ['GitHub #123456']);
    });

    test('LyricsHandler 正确加载、保留与清理 TTML 创作者信息', () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = await Directory.systemTemp.createTemp('ttml_credits');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      const ttmlWithCredits = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    xmlns:amll="http://www.example.com/ns/amll">
  <head>
    <metadata>
      <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
        <songwriters>
          <songwriter>Skot Suyama</songwriter>
          <songwriter>黄婷</songwriter>
        </songwriters>
      </iTunesMetadata>
      <amll:meta key="ttmlAuthorGithubLogin" value="ArSrNa"/>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="00:01.000" end="00:04.000">偶尔我会怀疑</p>
    </div>
  </body>
</tt>
''';
      final ttmlSong = p.join(tempDir.path, 'track1.mp3');
      await File(
        p.join(tempDir.path, 'track1.ttml'),
      ).writeAsString(ttmlWithCredits);

      final lrcSong = p.join(tempDir.path, 'track2.mp3');
      await File(
        p.join(tempDir.path, 'track2.lrc'),
      ).writeAsString('[00:01.00]普通 LRC 歌词\n');

      final settings = SettingsProvider();
      await settings.initializationFuture;
      settings.setLyricSourceOrder(['ttml', 'lrc']);

      final handler = LyricsHandler(
        settingsProvider: settings,
        notificationService: NotificationService(),
        notifyListeners: () {},
        getCurrentSong: () => null,
      );
      addTearDown(handler.dispose);

      await handler.loadLyricsForSong(ttmlSong);
      // 默认开启过滤歌词元信息行时，不展示尾部创作者与歌词作者信息
      expect(settings.hideLyricInfoLines, isTrue);
      expect(handler.currentLyricsCredits.isEmpty, isTrue);

      // 关闭过滤歌词元信息行后，立即恢复展示 TTML 尾部创作者信息
      settings.setHideLyricInfoLines(false);
      expect(handler.currentLyricsCredits.songwriters, ['Skot Suyama', '黄婷']);
      expect(handler.currentLyricsCredits.lyricAuthors, ['ArSrNa']);

      // 再次开启过滤后立即隐藏
      settings.setHideLyricInfoLines(true);
      expect(handler.currentLyricsCredits.isEmpty, isTrue);

      // 关闭过滤并切到不含创作者信息的普通 LRC 歌曲时清空
      settings.setHideLyricInfoLines(false);
      expect(handler.currentLyricsCredits.isNotEmpty, isTrue);
      await handler.loadLyricsForSong(lrcSong);
      expect(handler.currentLyricsCredits.isEmpty, isTrue);

      // 重新加载后再 clearLyrics 也清空
      await handler.loadLyricsForSong(ttmlSong);
      expect(handler.currentLyricsCredits.isNotEmpty, isTrue);
      handler.clearLyrics();
      expect(handler.currentLyricsCredits.isEmpty, isTrue);
    });

    testWidgets('LyricsWidget 在标准列表模式下尾部渲染创作者与歌词作者且不可点击跳转', (tester) async {
      SharedPreferences.setMockInitialValues({
        'enableLyricElasticScroll': false,
        'addLyricPadding': false,
        'enableLyricBlur': false,
      });
      final settings = SettingsProvider();
      await settings.initializationFuture;

      int? tappedIndex;
      final lyrics = [
        LyricLine(
          timestamp: const Duration(seconds: 1),
          endTime: const Duration(seconds: 4),
          texts: const ['Me-e-e', '我 我 我'],
        ),
      ];
      const credits = LyricCredits(
        songwriters: ['Brendon Urie', 'Joel Little', 'Taylor Swift'],
        lyricAuthors: ['ArSrNa'],
      );

      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600,
                height: 400,
                child: LyricsWidget(
                  lyrics: lyrics,
                  credits: credits,
                  currentIndex: 0,
                  activeIndices: const {0},
                  maxLinesPerLyric: 2,
                  onTapLine: (index) => tappedIndex = index,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      const songwriterLine = '创作者：Brendon Urie、Joel Little、Taylor Swift';
      const authorLine = '歌词作者：ArSrNa';
      expect(find.text(songwriterLine), findsOneWidget);
      expect(find.text(authorLine), findsOneWidget);

      await tester.tap(find.text(songwriterLine));
      await tester.pump();
      expect(tappedIndex, isNull);
    });

    testWidgets('LyricsWidget 在弹性滚动模式下尾部渲染创作者信息', (tester) async {
      SharedPreferences.setMockInitialValues({
        'enableLyricElasticScroll': true,
        'addLyricPadding': false,
        'enableLyricBlur': false,
      });
      final settings = SettingsProvider();
      await settings.initializationFuture;

      final lyrics = [
        LyricLine(
          timestamp: const Duration(seconds: 1),
          endTime: const Duration(seconds: 4),
          texts: const ['Me-e-e'],
        ),
      ];
      const credits = LyricCredits(
        songwriters: ['Brendon Urie', 'Joel Little', 'Taylor Swift'],
      );

      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 600,
                height: 400,
                child: LyricsWidget(
                  lyrics: lyrics,
                  credits: credits,
                  currentIndex: 0,
                  activeIndices: const {0},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('创作者：Brendon Urie、Joel Little、Taylor Swift'),
        findsOneWidget,
      );
      expect(find.textContaining('歌词作者：'), findsNothing);
    });
  });
}

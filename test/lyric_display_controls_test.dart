import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:myune_music/lyrics/lyric_display_models.dart';
import 'package:myune_music/lyrics/lyric_info_filter.dart';
import 'package:myune_music/lyrics/lyrics_handler.dart';
import 'package:myune_music/lyrics/parser/awlrc_parser.dart';
import 'package:myune_music/lyrics/parser/lyric_converter.dart';
import 'package:myune_music/lyrics/parser/ttml_parser.dart';
import 'package:myune_music/page/playlist/playlist_models.dart';
import 'package:myune_music/page/setting/settings_provider.dart';
import 'package:myune_music/services/notification_service.dart';
import 'package:myune_music/widgets/lyrics_settings_drawer.dart';
import 'package:myune_music/widgets/lyrics_widget.dart';
import 'package:myune_music/widgets/single_line_lyrics.dart';

String _b64(String text) => base64Encode(utf8.encode(text));

const String _multiLangTtml = '''
<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    xml:lang="ja"
    itunes:timing="Word">
  <head>
    <metadata>
      <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
        <translations>
          <translation type="subtitle" xml:lang="en">
            <text for="L1">Sky breeze <span ttm:role="x-bg">(echo)</span></text>
            <text for="L2">Pure original line</text>
          </translation>
          <translation type="subtitle" xml:lang="zh-Hans">
            <text for="L1">天空的微风 <span ttm:role="x-bg">（回声）</span></text>
          </translation>
        </translations>
        <transliterations>
          <transliteration xml:lang="zh-Hans">
            <text for="L1">空耳注音</text>
          </transliteration>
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
    <div>
      <p begin="00:01.000" end="00:03.500" itunes:key="L1">
        <span begin="00:01.000" end="00:01.500">空</span>
        <span begin="00:01.500" end="00:02.000">の</span>
        <span ttm:role="x-bg" begin="00:02.200" end="00:03.400">
          <span begin="00:02.200" end="00:02.800">(こだ</span>
          <span begin="00:02.800" end="00:03.400">ま)</span>
        </span>
      </p>
      <p begin="00:04.000" end="00:06.000" itunes:key="L2">
        <span begin="00:04.000" end="00:06.000">夢ならば</span>
      </p>
    </div>
  </body>
</tt>
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AwlrcParser 解析测试', () {
    final parser = AwlrcParser();

    test('解析含 awlrc 逐字 + tlrc 翻译 + rlrc 注音的标签并保留角色', () {
      final awlrc = _b64('[00:01.000]<0,500>空<500,500>の');
      final tlrc = _b64('[00:01.000]天空的');
      final rlrc = _b64('[00:01.000]<0,500>sora <500,500>no');
      final rawLines = [
        '[00:01.00]fallback',
        '[awlrc:awlrc:$awlrc,tlrc:$tlrc,rlrc:$rlrc]',
      ];

      final parsed = parser.parse(rawLines);
      expect(parsed, isNotNull);
      expect(parsed!.lines.length, 1);
      expect(parsed.lines.first.hasWordTimestamps, isTrue);
      expect(parsed.translationLines.length, 1);
      expect(parsed.romajiLines.length, 1);
      expect(parsed.romajiLines.first.hasWordTimestamps, isTrue);

      final converted = LyricConverter.convert(
        parsed,
        includeAllLanguages: true,
      );
      expect(converted.length, 1);
      final line = converted.first;
      expect(line.texts, ['空の', '天空的', 'sora no']);
      expect(line.textRoles, [
        LyricTextRole.original,
        LyricTextRole.translation,
        LyricTextRole.phonetic,
      ]);
      expect(line.karaokeTextIndices, [0, 2]);
      expect(line.tokens?.length, 2);
    });

    test('仅有 lrc（逐行）+ tlrc 时同样识别为结构化歌词', () {
      final lrc = _b64('[00:02.00]Hello');
      final tlrc = _b64('[00:02.00]你好');
      final parsed = parser.parse(['[awlrc:lrc:$lrc,tlrc:$tlrc]']);

      expect(parsed, isNotNull);
      final converted = LyricConverter.convert(
        parsed!,
        includeAllLanguages: true,
      );
      expect(converted.single.texts, ['Hello', '你好']);
      expect(converted.single.textRoles, [
        LyricTextRole.original,
        LyricTextRole.translation,
      ]);
      expect(converted.single.isKaraoke, isFalse);
    });

    test('无 awlrc 标签或标签损坏时返回 null', () {
      expect(parser.parse(['[00:01.00]普通 LRC']), isNull);
      expect(parser.parse(['[awlrc:awlrc:!!!not_base64!!!]']), isNull);
    });
  });

  group('TtmlParser & LyricConverter 多语言与角色保留', () {
    final ttmlParser = TtmlParser();

    test('includeAllLanguages=true 保留全部语言且默认简体中文翻译、主语种注音排在最前', () {
      final parsed = ttmlParser.parse(_multiLangTtml);
      final lines = LyricConverter.convert(parsed, includeAllLanguages: true);

      expect(lines.length, 2);
      final first = lines.first;
      expect(first.texts, ['空の', '天空的微风', 'Sky breeze', 'sora no', '空耳注音']);
      expect(first.textRoles, [
        LyricTextRole.original,
        LyricTextRole.translation,
        LyricTextRole.translation,
        LyricTextRole.phonetic,
        LyricTextRole.phonetic,
      ]);
      expect(first.textLanguages, ['ja', 'zh-Hans', 'en', 'ja-Latn', 'zh-Hans']);
      expect(first.karaokeTextIndices, [0, 3]);

      // 背景人声同步保留全部翻译语言且简体中文排第 1
      final bg = first.backgroundVocals.single;
      expect(bg.texts, ['こだま', '回声', 'echo']);
      expect(bg.textRoles, [
        LyricTextRole.original,
        LyricTextRole.translation,
        LyricTextRole.translation,
      ]);
    });

    test('行内 x-roman 保留逐字时间，且行内无 lang 与侧车有 lang 同文本自动去重', () {
      const xml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    xml:lang="ja"
    itunes:timing="Word">
  <head>
    <metadata>
      <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal">
        <translations>
          <translation type="subtitle" xml:lang="zh-Hans">
            <text for="L1">你好世界</text>
          </translation>
        </translations>
      </iTunesMetadata>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="00:01.000" end="00:03.000" itunes:key="L1">
        <span begin="00:01.000" end="00:03.000">こんにちは</span>
        <span ttm:role="x-translation">你好世界</span>
        <span ttm:role="x-roman" xml:lang="ja-Latn">
          <span begin="00:01.000" end="00:02.000">konni</span>
          <span begin="00:02.000" end="00:03.000">chiwa</span>
        </span>
      </p>
    </div>
  </body>
</tt>
''';
      final parsed = ttmlParser.parse(xml);
      final line = parsed.lines.single;
      expect(line.translations.length, 1);
      expect(line.translations.single.language, 'zh-Hans');
      expect(line.romanizations.single.hasWordTimestamps, isTrue);

      final converted = LyricConverter.convert(
        parsed,
        includeAllLanguages: true,
      ).single;
      expect(converted.texts, ['こんにちは', '你好世界', 'konnichiwa']);
      expect(converted.karaokeTextIndices, [0, 2]);
    });

    test('LyricInfoFilter 剔除元信息子行时同步维护 textRoles 与 textLanguages', () {
      final line = LyricLine(
        timestamp: const Duration(seconds: 1),
        texts: const ['作词：张三', '真正的歌词', 'zhēn zhèng'],
        textRoles: const [
          LyricTextRole.original,
          LyricTextRole.translation,
          LyricTextRole.phonetic,
        ],
        textLanguages: const ['zh-Hans', 'zh-Hans', 'zh-Latn'],
      );

      final filtered = LyricInfoFilter.filter([line]);
      expect(filtered.length, 1);
      expect(filtered.single.texts, ['真正的歌词', 'zhēn zhèng']);
      expect(filtered.single.textRoles, [
        LyricTextRole.translation,
        LyricTextRole.phonetic,
      ]);
      expect(filtered.single.textLanguages, ['zh-Hans', 'zh-Latn']);
    });
  });

  group('resolveVisibleSubLineIndices 与语言标签工具', () {
    final structuredLine = LyricLine(
      timestamp: const Duration(seconds: 1),
      texts: const ['空の', '天空的微风', 'Sky breeze', 'sora no', '空耳'],
      textRoles: const [
        LyricTextRole.original,
        LyricTextRole.translation,
        LyricTextRole.translation,
        LyricTextRole.phonetic,
        LyricTextRole.phonetic,
      ],
      textLanguages: const ['ja', 'zh-Hans', 'en', 'ja-Latn', 'zh-Hans'],
    );

    test('按角色与多语言集合精确过滤', () {
      // 原文 + 简体中文翻译
      expect(
        resolveVisibleSubLineIndices(
          structuredLine,
          enabledRoles: const {
            LyricTextRole.original,
            LyricTextRole.translation,
          },
          selectedTranslationLanguages: const {'zh-hans'},
          fallbackMaxLines: 2,
        ),
        [0, 1],
      );

      // 原文 + 简体中文 + 英文翻译同时显示
      expect(
        resolveVisibleSubLineIndices(
          structuredLine,
          enabledRoles: const {
            LyricTextRole.original,
            LyricTextRole.translation,
          },
          selectedTranslationLanguages: const {'zh-hans', 'en'},
          fallbackMaxLines: 2,
        ),
        [0, 1, 2],
      );

      // 原文 + 注音（跳过翻译）
      expect(
        resolveVisibleSubLineIndices(
          structuredLine,
          enabledRoles: const {LyricTextRole.original, LyricTextRole.phonetic},
          selectedPhoneticLanguages: const {'ja-latn'},
          fallbackMaxLines: 2,
        ),
        [0, 3],
      );

      // 仅看翻译（英文）
      expect(
        resolveVisibleSubLineIndices(
          structuredLine,
          enabledRoles: const {LyricTextRole.translation},
          selectedTranslationLanguages: const {'en'},
          fallbackMaxLines: 2,
        ),
        [2],
      );
    });

    test('缺少已勾选轨道时自动回退显示原文，普通 LRC 按行数截断', () {
      final originalOnly = LyricLine(
        timestamp: const Duration(seconds: 4),
        texts: const ['夢ならば'],
        textRoles: const [LyricTextRole.original],
        textLanguages: const ['ja'],
      );

      expect(
        resolveVisibleSubLineIndices(
          originalOnly,
          enabledRoles: const {LyricTextRole.phonetic},
          fallbackMaxLines: 1,
        ),
        [0],
      );

      final plainLrc = LyricLine(
        timestamp: const Duration(seconds: 1),
        texts: const ['Line 1', 'Line 2', 'Line 3'],
      );
      expect(
        resolveVisibleSubLineIndices(
          plainLrc,
          enabledRoles: const {LyricTextRole.phonetic},
          fallbackMaxLines: 2,
        ),
        [0, 1],
      );
    });

    test('相同友好名的不同 BCP-47 标签自动附带原始标签消歧', () {
      final info = LyricTrackInfo.analyze(
        [
          LyricLine(
            timestamp: const Duration(seconds: 1),
            texts: const ['Orig', '台灣繁體', '香港繁體'],
            textRoles: const [
              LyricTextRole.original,
              LyricTextRole.translation,
              LyricTextRole.translation,
            ],
            textLanguages: const ['ja', 'zh-TW', 'zh-HK'],
          ),
        ],
        formatKind: LyricFormatKind.structured,
      );

      expect(info.translationLanguages.map((e) => e.label).toList(), [
        '繁體中文 (zh-TW)',
        '繁體中文 (zh-HK)',
      ]);
    });
  });

  group('SettingsProvider 轨道勾选迁移与持久化', () {
    test('旧版 maxLinesPerLyric=1/2/3 自动迁移为对应初始轨道勾选', () async {
      SharedPreferences.setMockInitialValues({'maxLinesPerLyric': 1});
      final s1 = SettingsProvider();
      await s1.initializationFuture;
      expect(s1.enabledLyricRoles, {LyricTextRole.original});

      SharedPreferences.setMockInitialValues({'maxLinesPerLyric': 2});
      final s2 = SettingsProvider();
      await s2.initializationFuture;
      expect(s2.enabledLyricRoles, {
        LyricTextRole.original,
        LyricTextRole.translation,
      });

      SharedPreferences.setMockInitialValues({'maxLinesPerLyric': 3});
      final s3 = SettingsProvider();
      await s3.initializationFuture;
      expect(s3.enabledLyricRoles, {
        LyricTextRole.original,
        LyricTextRole.translation,
        LyricTextRole.phonetic,
      });
    });

    test('持久化 enabledLyricRoles 并拒绝空集合', () async {
      SharedPreferences.setMockInitialValues({});
      final s = SettingsProvider();
      await s.initializationFuture;

      s.setEnabledLyricRoles({LyricTextRole.original, LyricTextRole.phonetic});
      s.setEnabledLyricRoles({});
      expect(s.enabledLyricRoles, {
        LyricTextRole.original,
        LyricTextRole.phonetic,
      });

      await Future<void>.delayed(const Duration(milliseconds: 20));
      final reloaded = SettingsProvider();
      await reloaded.initializationFuture;
      expect(reloaded.enabledLyricRoles, {
        LyricTextRole.original,
        LyricTextRole.phonetic,
      });
    });
  });

  group('LyricsHandler 格式识别与 TTML 多语言会话态', () {
    late Directory tempDir;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = await Directory.systemTemp.createTemp('lyric_display_test');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Future<LyricsHandler> createHandler(List<String> order) async {
      final settings = SettingsProvider();
      await settings.initializationFuture;
      settings.setLyricSourceOrder(order);
      return LyricsHandler(
        settingsProvider: settings,
        notificationService: NotificationService(),
        notifyListeners: () {},
        getCurrentSong: () => null,
      );
    }

    test('区分普通 LRC、AWLRC 与多语言 TTML 并正确管理语言切换与切歌重置', () async {
      final plainSong = p.join(tempDir.path, 'plain.mp3');
      await File(
        p.join(tempDir.path, 'plain.lrc'),
      ).writeAsString('[00:01.00]第一行\n[00:01.00]第二行\n');

      final awlrcSong = p.join(tempDir.path, 'awlrc.mp3');
      await File(p.join(tempDir.path, 'awlrc.lrc')).writeAsString(
        '[awlrc:awlrc:${_b64('[00:01.000]<0,500>空<500,500>の')},tlrc:${_b64('[00:01.000]天空的')},rlrc:${_b64('[00:01.000]sora no')}]\n',
      );

      final ttmlSong = p.join(tempDir.path, 'multi.mp3');
      await File(
        p.join(tempDir.path, 'multi.ttml'),
      ).writeAsString(_multiLangTtml);

      final handler = await createHandler(['ttml', 'lrc']);
      addTearDown(handler.dispose);

      // 1. 普通 LRC
      await handler.loadLyricsForSong(plainSong);
      expect(handler.lyricTrackInfo.formatKind, LyricFormatKind.plainLrc);
      expect(handler.currentLyrics.first.hasStructuredRoles, isFalse);

      // 2. AWLRC
      await handler.loadLyricsForSong(awlrcSong);
      expect(handler.lyricTrackInfo.formatKind, LyricFormatKind.structured);
      expect(handler.lyricTrackInfo.hasOriginal, isTrue);
      expect(handler.lyricTrackInfo.hasTranslation, isTrue);
      expect(handler.lyricTrackInfo.hasPhonetic, isTrue);

      // 3. 多语言 TTML
      await handler.loadLyricsForSong(ttmlSong);
      expect(handler.lyricTrackInfo.formatKind, LyricFormatKind.structured);
      expect(handler.lyricTrackInfo.hasMultipleTranslationLanguages, isTrue);
      expect(handler.lyricTrackInfo.hasMultiplePhoneticLanguages, isTrue);
      // 默认翻译为简体中文，默认注音为歌曲主语种 ja-Latn
      expect(handler.lyricTrackInfo.defaultTranslationLanguage, 'zh-hans');
      expect(handler.lyricTrackInfo.defaultPhoneticLanguage, 'ja-latn');
      expect(handler.isTranslationLanguageAuto, isTrue);
      expect(handler.effectiveTranslationLanguages, {'zh-hans'});
      expect(handler.effectivePhoneticLanguages, {'ja-latn'});

      // 勾选英语 -> 简中+英语同显
      handler.toggleTranslationLanguage('en');
      expect(handler.isTranslationLanguageAuto, isFalse);
      expect(handler.effectiveTranslationLanguages, {'zh-hans', 'en'});

      // 取消简中 -> 仅英语；再点英语时禁止取消最后一项
      handler.toggleTranslationLanguage('zh-hans');
      expect(handler.effectiveTranslationLanguages, {'en'});
      handler.toggleTranslationLanguage('en');
      expect(handler.effectiveTranslationLanguages, {'en'});

      // 恢复自动
      handler.resetTranslationLanguagesToAuto();
      expect(handler.isTranslationLanguageAuto, isTrue);
      expect(handler.effectiveTranslationLanguages, {'zh-hans'});

      // 手动勾选后再切歌 -> 会话态自动重置回自动
      handler.toggleTranslationLanguage('en');
      expect(handler.isTranslationLanguageAuto, isFalse);
      await handler.loadLyricsForSong(plainSong);
      expect(handler.isTranslationLanguageAuto, isTrue);
      expect(handler.lyricTrackInfo.formatKind, LyricFormatKind.plainLrc);
    });
  });

  group('Widget 渲染与抽屉交互测试', () {
    testWidgets('LyricsWidget 按角色与多语言过滤（普通列表与弹性模式）且顶部栏不受影响', (
      tester,
    ) async {
      final parsed = TtmlParser().parse(_multiLangTtml);
      final lines = LyricConverter.convert(parsed, includeAllLanguages: true);

      // 顶部栏保持原有前 2 行逻辑（原文 + 简体中文默认翻译）
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleLineLyricWidget(
              lyrics: lines,
              currentIndex: 0,
              maxLinesPerLyric: 2,
            ),
          ),
        ),
      );
      expect(find.text('空の'), findsOneWidget);
      expect(find.text('天空的微风'), findsOneWidget);
      expect(find.text('Sky breeze'), findsNothing);
      expect(find.text('sora no'), findsNothing);

      // 播放页 LyricsWidget（普通列表 + 弹性模式两种均验证）
      for (final elastic in [false, true]) {
        SharedPreferences.setMockInitialValues({
          'enableLyricElasticScroll': elastic,
          'addLyricPadding': false,
          'enableLyricBlur': false,
        });
        final settings = SettingsProvider();
        await settings.initializationFuture;

        // 1. 仅显示「原文 + 注音(ja-Latn)」且不活跃行静态展示（避免测试里依赖 PlaylistContentNotifier 驱动卡拉OK）
        await tester.pumpWidget(
          ChangeNotifierProvider<SettingsProvider>.value(
            value: settings,
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600,
                  height: 400,
                  child: LyricsWidget(
                    lyrics: lines,
                    currentIndex: -1,
                    activeIndices: const <int>{},
                    maxLinesPerLyric: 1,
                    enabledLyricRoles: const {
                      LyricTextRole.original,
                      LyricTextRole.phonetic,
                    },
                    selectedPhoneticLanguages: const {'ja-latn'},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('空の'), findsOneWidget);
        expect(find.text('sora no'), findsOneWidget);
        expect(find.text('天空的微风'), findsNothing);
        expect(find.text('Sky breeze'), findsNothing);
        expect(find.text('空耳注音'), findsNothing);

        // 2. 仅显示「翻译（简中 + 英语同时显示）」，第 2 句无简中只有英语，验证多语同显
        await tester.pumpWidget(
          ChangeNotifierProvider<SettingsProvider>.value(
            value: settings,
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600,
                  height: 400,
                  child: LyricsWidget(
                    lyrics: lines,
                    currentIndex: -1,
                    activeIndices: const <int>{},
                    maxLinesPerLyric: 1,
                    enabledLyricRoles: const {LyricTextRole.translation},
                    selectedTranslationLanguages: const {'zh-hans', 'en'},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('空の'), findsNothing);
        expect(find.text('天空的微风'), findsOneWidget);
        expect(find.text('Sky breeze'), findsOneWidget);
        expect(find.text('Pure original line'), findsOneWidget);

        // 3. 仅显示「注音」，第 2 句无注音 -> 自动回退显示原文「夢ならば」避免空白
        await tester.pumpWidget(
          ChangeNotifierProvider<SettingsProvider>.value(
            value: settings,
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  width: 600,
                  height: 400,
                  child: LyricsWidget(
                    lyrics: lines,
                    currentIndex: -1,
                    activeIndices: const <int>{},
                    maxLinesPerLyric: 1,
                    enabledLyricRoles: const {LyricTextRole.phonetic},
                    selectedPhoneticLanguages: const {'ja-latn'},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('sora no'), findsOneWidget);
        expect(find.text('夢ならば'), findsOneWidget);
      }
    });

    testWidgets('LyricsSettingsDrawer 在普通 LRC 与多语言 TTML 间正确切换且 304px 抽屉无溢出', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsProvider();
      await settings.initializationFuture;

      // 1. 普通 LRC：显示「同时间戳歌词行数」与 1~5
      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 304,
                height: 700,
                child: LyricsSettingsDrawer(
                  displayModeSectionOverride: LyricDisplayModeSection(
                    trackInfo: const LyricTrackInfo(
                      formatKind: LyricFormatKind.plainLrc,
                      hasOriginal: true,
                    ),
                    isTranslationLanguageAuto: true,
                    isPhoneticLanguageAuto: true,
                    selectedTranslationLanguages: const {},
                    selectedPhoneticLanguages: const {},
                    onToggleTranslationLanguage: (_) {},
                    onResetTranslationLanguages: () {},
                    onTogglePhoneticLanguage: (_) {},
                    onResetPhoneticLanguages: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('同时间戳歌词行数'), findsOneWidget);
      expect(find.text('歌词显示内容'), findsNothing);

      // 2. 多语言 TTML：显示 原文/翻译/注音 多选 + 动态展开 翻译语言 与 注音语言 FilterChip
      final parsed = TtmlParser().parse(_multiLangTtml);
      final converted = LyricConverter.convert(
        parsed,
        includeAllLanguages: true,
      );
      final trackInfo = LyricTrackInfo.analyze(
        converted,
        formatKind: LyricFormatKind.structured,
        primarySongLanguage: parsed.tags['lang'],
      );

      final toggledTrans = <String>[];
      var resetTransCalled = false;

      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 304,
                height: 700,
                child: LyricsSettingsDrawer(
                  displayModeSectionOverride: LyricDisplayModeSection(
                    trackInfo: trackInfo,
                    isTranslationLanguageAuto: false,
                    isPhoneticLanguageAuto: true,
                    selectedTranslationLanguages: const {'zh-hans', 'en'},
                    selectedPhoneticLanguages: const {'ja-latn'},
                    onToggleTranslationLanguage: toggledTrans.add,
                    onResetTranslationLanguages: () => resetTransCalled = true,
                    onTogglePhoneticLanguage: (_) {},
                    onResetPhoneticLanguages: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('歌词显示内容'), findsOneWidget);
      expect(find.text('同时间戳歌词行数'), findsNothing);
      expect(find.text('原文'), findsOneWidget);
      expect(find.text('翻译'), findsOneWidget);
      expect(find.text('注音'), findsOneWidget);
      // 默认勾选 原文+翻译 -> 展开翻译语言，尚未勾选注音 -> 暂不展开注音语言
      expect(find.text('翻译语言'), findsOneWidget);
      expect(find.text('简体中文'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
      expect(find.text('自动'), findsOneWidget);
      expect(find.text('注音语言'), findsNothing);

      // 点击 English 与 自动
      await tester.tap(find.text('English'));
      await tester.pump();
      expect(toggledTrans, ['en']);

      await tester.tap(find.text('自动'));
      await tester.pump();
      expect(resetTransCalled, isTrue);

      // 点击「注音」后展开注音语言并持久化勾选
      await tester.tap(find.text('注音'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(settings.enabledLyricRoles, {
        LyricTextRole.original,
        LyricTextRole.translation,
        LyricTextRole.phonetic,
      });
      expect(find.text('注音语言'), findsOneWidget);
      expect(find.text('日语罗马音'), findsOneWidget);
    });
  });
}

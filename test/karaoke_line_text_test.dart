import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:myune_music/lyrics/parser/lyric_converter.dart';
import 'package:myune_music/lyrics/parser/ttml_parser.dart';
import 'package:myune_music/page/playlist/playlist_models.dart';
import 'package:myune_music/widgets/karaoke_line_text.dart';

/// 辅助函数：对一组 token 逐个调用 resolveEmphasisSpan，返回被强调的可见词文本列表
List<String> _resolveEmphasizedWords(List<({String text, double durationMs})> items) {
  final String fullText = items.map((e) => e.text).join();
  final List<String> result = <String>[];
  int cursor = 0;
  for (final item in items) {
    final int start = cursor;
    final int end = cursor + item.text.length;
    cursor = end;
    final span = KaraokeLineText.resolveEmphasisSpan(
      fullText: fullText,
      startChar: start,
      endChar: end,
      durationMs: item.durationMs,
    );
    if (span != null) {
      result.add(fullText.substring(span.visStart, span.visEnd));
    }
  }
  return result;
}

/// 辅助函数：提取聚合后的每个词单元的纯文本
List<String> _wordTexts(List<LyricToken> tokens, List<KaraokeWordUnit> units) {
  final String fullText = KaraokeLineText.displayTextOf(tokens);
  return <String>[
    for (final KaraokeWordUnit u in units)
      fullText.substring(u.startChar, u.endChar),
  ];
}

/// 辅助函数：提取聚合后触发强调的词文本
List<String> _emphasizedWordTexts(
  List<LyricToken> tokens,
  List<KaraokeWordUnit> units,
) {
  final String fullText = KaraokeLineText.displayTextOf(tokens);
  return <String>[
    for (final KaraokeWordUnit u in units)
      if (u.emphasisSpan != null)
        fullText.substring(u.emphasisSpan!.visStart, u.emphasisSpan!.visEnd),
  ];
}

LyricToken _tok(String text, int startMs, int endMs) => LyricToken(
  text: text,
  start: Duration(milliseconds: startMs),
  end: Duration(milliseconds: endMs),
);

Widget _buildTestApp(Widget child) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(width: 480, child: child),
      ),
    ),
  );
}

void main() {
  group('KaraokeLineText.resolveEmphasisSpan 空格分词边界判定', () {
    test('英文按词：长音节短词触发，短于 1000ms 或超过 7 字不触发，且剥离尾随空格', () {
      expect(
        _resolveEmphasizedWords(const [
          (text: "It's ", durationMs: 400),
          (text: 'your ', durationMs: 400),
          (text: 'golden ', durationMs: 1200),
          (text: 'hour', durationMs: 1600),
        ]),
        <String>['golden', 'hour'],
      );

      // 超过 7 个字符的英文长词不触发
      expect(
        _resolveEmphasizedWords(const [
          (text: 'something ', durationMs: 1500),
          (text: 'forever', durationMs: 1500),
        ]),
        <String>['forever'],
      );
    });

    test('韩文按词：空格划分出的独立词元正常触发且剥离尾随空格', () {
      expect(
        _resolveEmphasizedWords(const [
          (text: '어둠 ', durationMs: 400),
          (text: '속에 ', durationMs: 400),
          (text: '빛나는 ', durationMs: 1500),
          (text: '너', durationMs: 1200),
        ]),
        <String>['빛나는', '너'],
      );
    });

    test('中文连续无空格、空格断句、带标点均不触发强调', () {
      // 连续无空格中文，末字拉长 2s 也不触发
      expect(
        _resolveEmphasizedWords(const [
          (text: '不', durationMs: 300),
          (text: '知', durationMs: 300),
          (text: '道', durationMs: 300),
          (text: '你', durationMs: 300),
          (text: '心', durationMs: 300),
          (text: '里', durationMs: 300),
          (text: '还', durationMs: 300),
          (text: '能', durationMs: 300),
          (text: '否', durationMs: 300),
          (text: '为', durationMs: 300),
          (text: '我', durationMs: 300),
          (text: '改', durationMs: 300),
          (text: '变', durationMs: 2000),
        ]),
        isEmpty,
      );

      // 中文用半角/全角空格断句，空格前后单字仍与相邻汉字贴合，不误触发
      expect(
        _resolveEmphasizedWords(const [
          (text: '我', durationMs: 1200),
          (text: '好', durationMs: 1200),
          (text: '想', durationMs: 1200),
          (text: '你 ', durationMs: 1500),
          (text: '却', durationMs: 1500),
          (text: '不', durationMs: 1200),
          (text: '能', durationMs: 1200),
          (text: '说', durationMs: 2000),
        ]),
        isEmpty,
      );
      expect(
        _resolveEmphasizedWords(const [
          (text: '我', durationMs: 1200),
          (text: '想', durationMs: 1200),
          (text: '你\u3000', durationMs: 1500),
          (text: '啊', durationMs: 1500),
          (text: '呀', durationMs: 1500),
        ]),
        isEmpty,
      );

      // 中文行尾带标点不误判为非 CJK
      expect(
        _resolveEmphasizedWords(const [
          (text: '改', durationMs: 300),
          (text: '变。', durationMs: 1800),
        ]),
        isEmpty,
      );
    });

    test('日文连续无空格行不触发强调', () {
      expect(
        _resolveEmphasizedWords(const [
          (text: '変', durationMs: 300),
          (text: 'わ', durationMs: 300),
          (text: 'ら', durationMs: 300),
          (text: 'な', durationMs: 300),
          (text: 'い', durationMs: 300),
          (text: '想', durationMs: 300),
          (text: 'い', durationMs: 300),
          (text: 'を', durationMs: 300),
          (text: '抱', durationMs: 300),
          (text: 'き', durationMs: 300),
          (text: 'し', durationMs: 300),
          (text: 'め', durationMs: 300),
          (text: 'て', durationMs: 2000),
        ]),
        isEmpty,
      );
    });

    test('中英混排：仅两侧有空格的独立英文词触发，贴合汉字时不触发', () {
      expect(
        _resolveEmphasizedWords(const [
          (text: '我', durationMs: 300),
          (text: '的 ', durationMs: 1200),
          (text: 'love ', durationMs: 1500),
          (text: '永', durationMs: 1200),
          (text: '远', durationMs: 1500),
        ]),
        <String>['love'],
      );

      expect(
        _resolveEmphasizedWords(const [
          (text: '我', durationMs: 300),
          (text: '的', durationMs: 300),
          (text: 'love', durationMs: 1500),
          (text: '永', durationMs: 300),
          (text: '远', durationMs: 300),
        ]),
        isEmpty,
      );
    });

    test('零宽停顿符 \\u200B 不自身触发，也不破坏相邻空格边界', () {
      expect(
        _resolveEmphasizedWords(const [
          (text: 'golden ', durationMs: 400),
          (text: '\u200B', durationMs: 1500),
          (text: 'hour', durationMs: 1400),
        ]),
        <String>['hour'],
      );

      // 连续汉字之间插入停顿符时，不应把停顿符误当成空格
      expect(
        _resolveEmphasizedWords(const [
          (text: '改', durationMs: 1400),
          (text: '\u200B', durationMs: 1500),
          (text: '变', durationMs: 1400),
        ]),
        isEmpty,
      );
    });

    test('独立空格 token 与前导空格 token 均能正确识别边界', () {
      expect(
        _resolveEmphasizedWords(const [
          (text: 'golden', durationMs: 400),
          (text: ' ', durationMs: 1500),
          (text: 'hour', durationMs: 1500),
        ]),
        <String>['hour'],
      );

      expect(
        _resolveEmphasizedWords(const [
          (text: 'golden', durationMs: 400),
          (text: ' hour', durationMs: 1500),
        ]),
        <String>['hour'],
      );
    });

    test('拆音节词与含内部空格的多词 token 不触发', () {
      expect(
        _resolveEmphasizedWords(const [
          (text: 'for', durationMs: 1200),
          (text: 'ev', durationMs: 1500),
          (text: 'er ', durationMs: 1500),
        ]),
        isEmpty,
      );

      expect(
        _resolveEmphasizedWords(const [
          (text: '빛', durationMs: 1200),
          (text: '나', durationMs: 1200),
          (text: '는 ', durationMs: 1500),
        ]),
        isEmpty,
      );

      expect(
        _resolveEmphasizedWords(const [
          (text: 'I do', durationMs: 1500),
        ]),
        isEmpty,
      );
    });
  });

  group('KaraokeLineText.buildWordUnits 按空格分词聚合上浮与强调单元', () {
    test('ME! L1：拆分音节 ne/ver、a/no/ther 聚合为整词上浮单元', () {
      final List<LyricToken> tokens = <LyricToken>[
        _tok('I ', 115, 237),
        _tok('\u200B', 237, 277),
        _tok('promise ', 277, 594),
        _tok('that ', 594, 768),
        _tok("you'll ", 768, 931),
        _tok('\u200B', 931, 968),
        _tok('ne', 968, 1118),
        _tok('ver ', 1118, 1268),
        _tok('find ', 1268, 1482),
        _tok('a', 1482, 1604),
        _tok('no', 1604, 1766),
        _tok('ther ', 1766, 1946),
        _tok('like ', 1946, 2200),
        _tok('\u200B', 2200, 2290),
        _tok('me', 2290, 2813),
      ];

      final List<KaraokeWordUnit> units = KaraokeLineText.buildWordUnits(
        tokens,
      );
      expect(_wordTexts(tokens, units), <String>[
        'I',
        'promise',
        'that',
        "you'll",
        'never',
        'find',
        'another',
        'like',
        'me',
      ]);
      // never: 968..1268, another: 1482..1946
      expect(units[4].startMs, 968);
      expect(units[4].endMs, 1268);
      expect(units[6].startMs, 1482);
      expect(units[6].endMs, 1946);
      expect(_emphasizedWordTexts(tokens, units), isEmpty);
    });

    test('ME! L12 / L24 / L16：跨 \\u200B 聚合拆音节长词，短于 7 字触发整词强调，超长词仅整词上浮', () {
      // L12: Me- / e- / e (总长 1799ms, 6 字符 <= 7)
      final List<LyricToken> l12 = <LyricToken>[
        _tok('Me-', 33938, 34212),
        _tok('\u200B', 34212, 34247),
        _tok('e-', 34247, 34513),
        _tok('\u200B', 34513, 34573),
        _tok('e', 34573, 35737),
      ];
      final List<KaraokeWordUnit> l12Units = KaraokeLineText.buildWordUnits(
        l12,
      );
      expect(_wordTexts(l12, l12Units), <String>['Me-e-e']);
      expect(l12Units.single.startMs, 33938);
      expect(l12Units.single.endMs, 35737);
      expect(_emphasizedWordTexts(l12, l12Units), <String>['Me-e-e']);

      // L24: ba / by (单音节均 < 1000ms，但整词 1115ms, 4 字符 <= 7)
      final List<LyricToken> l24 = <LyricToken>[
        _tok('bore ', 64974, 65234),
        _tok('you, ', 65234, 65552),
        _tok('\u200B', 65552, 65590),
        _tok('ba', 65590, 66238),
        _tok('\u200B', 66238, 66266),
        _tok('by', 66266, 66705),
      ];
      final List<KaraokeWordUnit> l24Units = KaraokeLineText.buildWordUnits(
        l24,
      );
      expect(_wordTexts(l24, l24Units), <String>['bore', 'you,', 'baby']);
      expect(l24Units.last.durationMs, closeTo(1115, 0.01));
      expect(_emphasizedWordTexts(l24, l24Units), <String>['baby']);

      // L16: Eeh- / eeh- / eeh (11 字符 > 7，聚合上浮但不触发强调)
      final List<LyricToken> l16 = <LyricToken>[
        _tok('Eeh-', 44151, 44427),
        _tok('\u200B', 44427, 44500),
        _tok('eeh-', 44500, 44751),
        _tok('\u200B', 44751, 44787),
        _tok('eeh', 44787, 45961),
      ];
      final List<KaraokeWordUnit> l16Units = KaraokeLineText.buildWordUnits(
        l16,
      );
      expect(_wordTexts(l16, l16Units), <String>['Eeh-eeh-eeh']);
      expect(_emphasizedWordTexts(l16, l16Units), isEmpty);
    });

    test('ME! L22 / L27：连读跨词 token（ma + ke it / wal + k away）按内部空格拆回完整词', () {
      final List<LyricToken> l22 = <LyricToken>[
        _tok('to ', 59487, 59608),
        _tok('ma', 59608, 59799),
        _tok('\u200B', 59799, 59990),
        _tok('ke it ', 59990, 60313),
        _tok('a', 60313, 60549),
        _tok('\u200B', 60549, 60640),
        _tok('bout ', 60640, 60937),
        _tok('me', 60937, 61302),
      ];
      final List<KaraokeWordUnit> units = KaraokeLineText.buildWordUnits(l22);
      expect(_wordTexts(l22, units), <String>[
        'to',
        'make',
        'it',
        'about',
        'me',
      ]);
      // make 与 it 时间单调递增且 it 结束于 60313
      expect(units[1].startMs, 59608);
      expect(units[1].endMs, lessThan(units[2].startMs));
      expect(units[2].endMs, closeTo(60313, 0.01));

      final List<LyricToken> l27 = <LyricToken>[
        _tok('you ', 75754, 76133),
        _tok('wal', 76133, 76415),
        _tok('\u200B', 76415, 76459),
        _tok('k away', 76459, 77175),
      ];
      final List<KaraokeWordUnit> l27Units = KaraokeLineText.buildWordUnits(
        l27,
      );
      expect(_wordTexts(l27, l27Units), <String>['you', 'walk', 'away']);
      expect(l27Units[1].startMs, 76133);
      expect(l27Units[2].endMs, closeTo(77175, 0.01));
    });

    test('韩文按音节拆轴也能按空格聚合整词并触发长音节强调', () {
      final List<LyricToken> tokens = <LyricToken>[
        _tok('어', 0, 200),
        _tok('둠 ', 200, 400),
        _tok('속', 400, 600),
        _tok('에 ', 600, 800),
        _tok('빛', 800, 1200),
        _tok('나', 1200, 1600),
        _tok('는 ', 1600, 2200),
        _tok('너', 2200, 2600),
      ];
      final List<KaraokeWordUnit> units = KaraokeLineText.buildWordUnits(
        tokens,
      );
      expect(_wordTexts(tokens, units), <String>['어둠', '속에', '빛나는', '너']);
      expect(units[2].startMs, 800);
      expect(units[2].endMs, 2200);
      expect(_emphasizedWordTexts(tokens, units), <String>['빛나는']);
    });

    test('中文短句、空格断句、日文连续保持逐字上浮且不触发辉光强调', () {
      // 短句 3 字总长 2.2s：保持 3 个逐字上浮单元，不合并、不触发强调
      final List<LyricToken> zhShort = <LyricToken>[
        _tok('我', 0, 700),
        _tok('爱', 700, 1400),
        _tok('你', 1400, 2200),
      ];
      final List<KaraokeWordUnit> zhShortUnits = KaraokeLineText.buildWordUnits(
        zhShort,
      );
      expect(_wordTexts(zhShort, zhShortUnits), <String>['我', '爱', '你']);
      expect(_emphasizedWordTexts(zhShort, zhShortUnits), isEmpty);

      // 中文空格断句：仍逐字上浮且不误触发强调
      final List<LyricToken> zhSpaced = <LyricToken>[
        _tok('我', 0, 500),
        _tok('好', 500, 1000),
        _tok('想', 1000, 1500),
        _tok('你 ', 1500, 2200),
        _tok('却', 2200, 2700),
        _tok('不', 2700, 3200),
        _tok('能', 3200, 3700),
        _tok('说', 3700, 4500),
      ];
      final List<KaraokeWordUnit> zhSpacedUnits =
          KaraokeLineText.buildWordUnits(zhSpaced);
      expect(_wordTexts(zhSpaced, zhSpacedUnits), <String>[
        '我',
        '好',
        '想',
        '你',
        '却',
        '不',
        '能',
        '说',
      ]);
      expect(_emphasizedWordTexts(zhSpaced, zhSpacedUnits), isEmpty);

      // 日文连续：逐字上浮且不触发强调
      final List<LyricToken> ja = <LyricToken>[
        _tok('愛', 0, 500),
        _tok('し', 500, 1000),
        _tok('て', 1000, 1500),
        _tok('る', 1500, 2600),
      ];
      final List<KaraokeWordUnit> jaUnits = KaraokeLineText.buildWordUnits(ja);
      expect(_wordTexts(ja, jaUnits), <String>['愛', 'し', 'て', 'る']);
      expect(_emphasizedWordTexts(ja, jaUnits), isEmpty);
    });

    test('中英混排：汉字逐字上浮，拆分英文按词聚合；两侧有空格才触发强调', () {
      final List<LyricToken> spaced = <LyricToken>[
        _tok('我', 0, 300),
        _tok('的 ', 300, 600),
        _tok('ba', 600, 1200),
        _tok('by ', 1200, 1900),
        _tok('梦', 1900, 2500),
      ];
      final List<KaraokeWordUnit> spacedUnits = KaraokeLineText.buildWordUnits(
        spaced,
      );
      expect(_wordTexts(spaced, spacedUnits), <String>['我', '的', 'baby', '梦']);
      expect(_emphasizedWordTexts(spaced, spacedUnits), <String>['baby']);

      // 无空格紧贴汉字时，baby 仍聚合为一个整体上浮单元，但不触发缩放强调避免撞字
      final List<LyricToken> unspaced = <LyricToken>[
        _tok('我', 0, 300),
        _tok('的', 300, 600),
        _tok('ba', 600, 1200),
        _tok('by', 1200, 1900),
        _tok('梦', 1900, 2500),
      ];
      final List<KaraokeWordUnit> unspacedUnits =
          KaraokeLineText.buildWordUnits(unspaced);
      expect(_wordTexts(unspaced, unspacedUnits), <String>[
        '我',
        '的',
        'baby',
        '梦',
      ]);
      expect(_emphasizedWordTexts(unspaced, unspacedUnits), isEmpty);
    });
  });

  group('KaraokeLineText 组件渲染验证', () {
    const TextStyle baseStyle = TextStyle(fontSize: 28, color: Colors.white54);
    const TextStyle highlightStyle = TextStyle(
      fontSize: 28,
      color: Colors.white,
    );
    const LyricGlowStyle glow = LyricGlowStyle(color: Colors.white);

    testWidgets('英文长音节单词渲染辉光层', (WidgetTester tester) async {
      final List<LyricToken> tokens = <LyricToken>[
        LyricToken(
          text: "It's ",
          start: Duration.zero,
          end: const Duration(milliseconds: 300),
        ),
        LyricToken(
          text: 'your ',
          start: const Duration(milliseconds: 300),
          end: const Duration(milliseconds: 600),
        ),
        LyricToken(
          text: 'golden ',
          start: const Duration(milliseconds: 600),
          end: const Duration(milliseconds: 1000),
        ),
        LyricToken(
          text: 'hour',
          start: const Duration(milliseconds: 1000),
          end: const Duration(milliseconds: 2600),
        ),
      ];

      await tester.pumpWidget(
        _buildTestApp(
          KaraokeLineText(
            tokens: tokens,
            baseStyle: baseStyle,
            highlightStyle: highlightStyle,
            currentTime: const Duration(milliseconds: 1800),
            isPlaying: false,
            enableFloating: true,
            glow: glow,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey<String>('karaoke-glow')), findsOneWidget);
    });

    testWidgets('韩文长音节独立词渲染辉光层', (WidgetTester tester) async {
      final List<LyricToken> tokens = <LyricToken>[
        LyricToken(
          text: '어둠 ',
          start: Duration.zero,
          end: const Duration(milliseconds: 400),
        ),
        LyricToken(
          text: '속에 ',
          start: const Duration(milliseconds: 400),
          end: const Duration(milliseconds: 800),
        ),
        LyricToken(
          text: '빛나는 ',
          start: const Duration(milliseconds: 800),
          end: const Duration(milliseconds: 2400),
        ),
        LyricToken(
          text: '너',
          start: const Duration(milliseconds: 2400),
          end: const Duration(milliseconds: 2900),
        ),
      ];

      await tester.pumpWidget(
        _buildTestApp(
          KaraokeLineText(
            tokens: tokens,
            baseStyle: baseStyle,
            highlightStyle: highlightStyle,
            currentTime: const Duration(milliseconds: 1600),
            isPlaying: false,
            enableFloating: true,
            glow: glow,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey<String>('karaoke-glow')), findsOneWidget);
    });

    testWidgets('中文连续歌词行尾长音不渲染长音节辉光层', (WidgetTester tester) async {
      final List<LyricToken> tokens = <LyricToken>[
        LyricToken(
          text: '改',
          start: Duration.zero,
          end: const Duration(milliseconds: 400),
        ),
        LyricToken(
          text: '变',
          start: const Duration(milliseconds: 400),
          end: const Duration(milliseconds: 2400),
        ),
      ];

      await tester.pumpWidget(
        _buildTestApp(
          KaraokeLineText(
            tokens: tokens,
            baseStyle: baseStyle,
            highlightStyle: highlightStyle,
            currentTime: const Duration(milliseconds: 1400),
            isPlaying: false,
            enableFloating: true,
            glow: glow,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey<String>('karaoke-glow')), findsNothing);
    });

    testWidgets('日文连续歌词行尾长音不渲染长音节辉光层', (WidgetTester tester) async {
      final List<LyricToken> tokens = <LyricToken>[
        LyricToken(
          text: 'め',
          start: Duration.zero,
          end: const Duration(milliseconds: 400),
        ),
        LyricToken(
          text: 'て',
          start: const Duration(milliseconds: 400),
          end: const Duration(milliseconds: 2400),
        ),
      ];

      await tester.pumpWidget(
        _buildTestApp(
          KaraokeLineText(
            tokens: tokens,
            baseStyle: baseStyle,
            highlightStyle: highlightStyle,
            currentTime: const Duration(milliseconds: 1400),
            isPlaying: false,
            enableFloating: true,
            glow: glow,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey<String>('karaoke-glow')), findsNothing);
    });

    testWidgets('单字独立词长音节强调居中缩放无水平偏移', (WidgetTester tester) async {
      final List<LyricToken> tokens = <LyricToken>[
        LyricToken(
          text: 'I',
          start: Duration.zero,
          end: const Duration(milliseconds: 2000),
        ),
      ];

      await tester.pumpWidget(
        _buildTestApp(
          KaraokeLineText(
            tokens: tokens,
            baseStyle: baseStyle,
            highlightStyle: highlightStyle,
            currentTime: const Duration(milliseconds: 1000),
            isPlaying: false,
            textAlign: TextAlign.center,
            enableFloating: true,
            glow: glow,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey<String>('karaoke-glow')), findsOneWidget);

      // 定位带缩放变换的 Transform：
      // 变换矩阵为 T(center) * S(scale) * T(-center) * T(dx, dy)，
      // 当 dx == 0 时，水平方向不动点 tx / (1 - scale) 应精确落在居中字心 (240.0)
      final Iterable<Transform> scaledTransforms = tester
          .widgetList<Transform>(find.byType(Transform))
          .where((Transform t) => t.transform.storage[0] > 1.0);
      expect(scaledTransforms.length, 1);

      final Matrix4 matrix = scaledTransforms.single.transform;
      final double scale = matrix.storage[0];
      final double tx = matrix.storage[12];
      expect(scale, greaterThan(1.0));
      expect(tx / (1.0 - scale), closeTo(240.0, 0.5));
    });

    testWidgets('拆音节长词（ba/by）整词触发辉光并精确生成 4 个单字缩放层', (
      WidgetTester tester,
    ) async {
      final List<LyricToken> tokens = <LyricToken>[
        _tok('bore ', 0, 250),
        _tok('you, ', 250, 500),
        _tok('\u200B', 500, 540),
        _tok('ba', 540, 1180),
        _tok('\u200B', 1180, 1210),
        _tok('by', 1210, 1660),
      ];

      await tester.pumpWidget(
        _buildTestApp(
          KaraokeLineText(
            tokens: tokens,
            baseStyle: baseStyle,
            highlightStyle: highlightStyle,
            currentTime: const Duration(milliseconds: 1100),
            isPlaying: false,
            enableFloating: true,
            glow: glow,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey<String>('karaoke-glow')), findsOneWidget);
      // 跳过内部 \u200B 后，baby 的 4 个字母 b/a/b/y 均处于强调波形中（scale > 1）
      final int scaledCharCount = tester
          .widgetList<Transform>(find.byType(Transform))
          .where((Transform t) => t.transform.storage[0] > 1.0)
          .length;
      expect(scaledCharCount, 4);
    });

    testWidgets('拆音节普通词（a/no/ther）整词同步上浮不拆成多层', (
      WidgetTester tester,
    ) async {
      final List<LyricToken> tokens = <LyricToken>[
        _tok('a', 0, 150),
        _tok('no', 150, 300),
        _tok('ther', 300, 460),
      ];

      await tester.pumpWidget(
        _buildTestApp(
          KaraokeLineText(
            tokens: tokens,
            baseStyle: baseStyle,
            highlightStyle: highlightStyle,
            currentTime: const Duration(milliseconds: 200),
            isPlaying: false,
            enableFloating: true,
            glow: glow,
          ),
        ),
      );
      await tester.pump();

      // 普通词不触发辉光，且三个音节合并为 1 个上浮 Transform（而非 3 个阶梯上浮层）
      expect(find.byKey(const ValueKey<String>('karaoke-glow')), findsNothing);
      final int floatingTransformCount = tester
          .widgetList<Transform>(
            find.descendant(
              of: find.byType(KaraokeLineText),
              matching: find.byType(Transform),
            ),
          )
          .length;
      expect(floatingTransformCount, 1);
    });

    testWidgets('拆音节含间隙（ME! L11）不注入 \\u200B 且换行时 another 不会拆成 a / nother', (
      WidgetTester tester,
    ) async {
      const String ttml = '''
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    itunes:timing="Word">
  <body>
    <div>
      <p begin="31.810" end="33.819">
        <span begin="31.810" end="31.950">I</span> <span begin="31.950" end="32.278">promise</span> <span begin="32.278" end="32.385">that</span> <span begin="32.415" end="32.624">you&apos;ll</span> <span begin="32.624" end="32.757">ne</span><span begin="32.779" end="32.909">ver</span> <span begin="32.952" end="33.125">find</span> <span begin="33.124" end="33.244">a</span><span begin="33.290" end="33.399">no</span><span begin="33.435" end="33.590">ther</span> <span begin="33.591" end="33.819">like</span>
      </p>
    </div>
  </body>
</tt>
''';
      final parsed = TtmlParser().parse(ttml);
      final lines = LyricConverter.convert(parsed);
      final List<LyricToken> tokens = lines.single.tokens!.single;

      // 转换出的停顿 token 不包含 \u200B，仅以空串保留时间间隙
      expect(tokens.any((LyricToken t) => t.text.contains('\u200B')), isFalse);
      expect(tokens.any((LyricToken t) => t.text.isEmpty), isTrue);

      // 即使外部传入旧式 \u200B 停顿 token，展示文本也应剥离 \u200B，绝不在 another 中间折行
      final List<LyricToken> legacyTokens = <LyricToken>[
        _tok('I promise that you\'ll never find ', 0, 1000),
        _tok('a', 1000, 1120),
        _tok('\u200B', 1120, 1170),
        _tok('no', 1170, 1280),
        _tok('\u200B', 1280, 1320),
        _tok('ther ', 1320, 1480),
        _tok('like', 1480, 1700),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              // 故意收窄宽度，触发在 find / another 附近折行
              width: 360,
              child: KaraokeLineText(
                tokens: legacyTokens,
                baseStyle: baseStyle,
                highlightStyle: highlightStyle,
                currentTime: const Duration(milliseconds: 1140),
                isPlaying: false,
                textAlign: TextAlign.left,
                enableFloating: true,
                glow: glow,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final Text renderedText = tester.widget<Text>(
        find
            .descendant(
              of: find.byType(KaraokeLineText),
              matching: find.byType(Text),
            )
            .first,
      );
      final String textData = renderedText.data!;
      expect(textData.contains('\u200B'), isFalse);
      expect(textData, "I promise that you'll never find another like");

      // 用相同宽度排版检查：another 首字母 'a' 与末字母 'r' 必须位于同一行
      final TextPainter tp = TextPainter(
        text: TextSpan(text: textData, style: baseStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 360);
      final int anotherIdx = textData.indexOf('another');
      final Rect boxA = tp
          .getBoxesForSelection(
            TextSelection(baseOffset: anotherIdx, extentOffset: anotherIdx + 1),
          )
          .first
          .toRect();
      final Rect boxR = tp
          .getBoxesForSelection(
            TextSelection(
              baseOffset: anotherIdx + 6,
              extentOffset: anotherIdx + 7,
            ),
          )
          .first
          .toRect();
      expect(boxA.top, closeTo(boxR.top, 0.5));
      tp.dispose();
    });
  });
}

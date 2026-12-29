import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:myune_music/services/font_service.dart';

/// 构造一条与 `fc-list` 格式化输出一致的记录行。
String _fcLine({
  required String file,
  required String weight,
  String slant = '0',
  required String format,
  required List<(String name, String lang)> families,
}) {
  final encodedFamilies = families
      .map((entry) => '${entry.$1}\v${entry.$2}\f')
      .join();
  return '$file\t$weight\t$slant\t$format\t$encodedFamilies';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FontService.parseFcListOutput (Linux Fontconfig)', () {
    test('按字体族去重并优先选取 Regular + Roman 代表面（与输出顺序无关）', () {
      final output = [
        _fcLine(
          file: '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',
          weight: '200',
          slant: '0',
          format: 'TrueType',
          families: [('DejaVu Sans', 'en')],
        ),
        _fcLine(
          file: '/usr/share/fonts/truetype/dejavu/DejaVuSans-Oblique.ttf',
          weight: '80',
          slant: '110',
          format: 'TrueType',
          families: [('DejaVu Sans', 'en')],
        ),
        _fcLine(
          file: '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
          weight: '80',
          slant: '0',
          format: 'TrueType',
          families: [('DejaVu Sans', 'en')],
        ),
      ].join('\n');

      final parsed = FontService.parseFcListOutput(output);
      expect(parsed.keys, ['DejaVu Sans']);

      final meta = parsed['DejaVu Sans']!;
      expect(meta.fileName, 'DejaVu Sans');
      expect(meta.fontFamily, 'DejaVu Sans');
      expect(meta.displayName, 'DejaVu Sans');
      expect(meta.filePath, '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf');
      expect(meta.isSystemResolved, isTrue);
      expect(meta.isLoaded, isTrue);
    });

    test('支持 Noto CJK TTC 集合中的独立族、可变字体区间及中英文双语名称', () {
      final output = [
        _fcLine(
          file: '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
          weight: '80',
          format: 'CFF',
          families: [('Noto Sans CJK SC', 'en')],
        ),
        _fcLine(
          file: '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
          weight: '80',
          format: 'CFF',
          families: [('Noto Sans CJK JP', 'en')],
        ),
        _fcLine(
          file: '/usr/share/fonts/truetype/adwaita/AdwaitaSans-Regular.ttf',
          weight: '[40 200]',
          format: 'TrueType',
          families: [('Adwaita Sans', 'en')],
        ),
        _fcLine(
          file: '/usr/share/fonts/truetype/wqy/wqy-microhei.ttc',
          weight: '80',
          format: 'TrueType',
          families: [
            ('WenQuanYi Micro Hei', 'en'),
            ('文泉驿微米黑', 'zh-cn'),
            ('文泉驛微米黑', 'zh-tw'),
          ],
        ),
        _fcLine(
          file: '/home/user/.local/share/fonts/msyh.ttc',
          weight: '80',
          format: 'TrueType',
          families: [('微软雅黑', 'zh-cn'), ('Microsoft YaHei', 'en')],
        ),
        _fcLine(
          file: '/home/user/.local/share/fonts/msyh.ttc',
          weight: '80',
          format: 'TrueType',
          families: [
            ('Microsoft YaHei UI', 'en'),
            ('Microsoft YaHei UI', 'zh-cn'),
          ],
        ),
        _fcLine(
          file: '/home/user/.local/share/fonts/FZXBSJW.TTF',
          weight: '80',
          format: 'TrueType',
          families: [('方正小标宋简体', 'zh-cn')],
        ),
      ].join('\n');

      final parsed = FontService.parseFcListOutput(output);

      expect(parsed['Noto Sans CJK SC']?.displayName, 'Noto Sans CJK SC');
      expect(parsed['Noto Sans CJK JP']?.displayName, 'Noto Sans CJK JP');
      expect(parsed['Adwaita Sans']?.displayName, 'Adwaita Sans');

      final wqy = parsed['WenQuanYi Micro Hei']!;
      expect(wqy.fileName, 'WenQuanYi Micro Hei');
      expect(wqy.displayName, '文泉驿微米黑 / WenQuanYi Micro Hei');

      final msyh = parsed['Microsoft YaHei']!;
      expect(msyh.fileName, 'Microsoft YaHei');
      expect(msyh.displayName, '微软雅黑 / Microsoft YaHei');

      // 中英文同名时不拼接重复字符串
      expect(parsed['Microsoft YaHei UI']?.displayName, 'Microsoft YaHei UI');

      // 纯中文字体不拼接重复字符串
      final fz = parsed['方正小标宋简体']!;
      expect(fz.fileName, '方正小标宋简体');
      expect(fz.displayName, '方正小标宋简体');
    });

    test('Medium 先出现时仍由 Regular 覆盖并保留干净中文名称', () {
      final output = [
        _fcLine(
          file: '/home/user/.local/share/fonts/SourceHanSansCN-Medium.otf',
          weight: '100',
          format: 'CFF',
          families: [
            ('Source Han Sans CN', 'en'),
            ('Source Han Sans CN Medium', 'en'),
            ('思源黑体 CN Medium', 'zh-cn'),
          ],
        ),
        _fcLine(
          file: '/home/user/.local/share/fonts/SourceHanSansCN-Regular.otf',
          weight: '80',
          format: 'CFF',
          families: [('Source Han Sans CN', 'en'), ('思源黑体 CN', 'zh-cn')],
        ),
      ].join('\n');

      final parsed = FontService.parseFcListOutput(output);
      expect(parsed.length, 1);

      final meta = parsed['Source Han Sans CN']!;
      expect(meta.displayName, '思源黑体 CN / Source Han Sans CN');
      expect(
        meta.filePath,
        '/home/user/.local/share/fonts/SourceHanSansCN-Regular.otf',
      );
    });

    test('过滤 PCF/BDF/Type 1 非矢量字体并容忍缺省语言与含逗号族名', () {
      final output = [
        _fcLine(
          file: '/usr/share/fonts/X11/misc/6x13.pcf.gz',
          weight: '80',
          format: 'PCF',
          families: [('Fixed', 'en')],
        ),
        _fcLine(
          file: '/usr/share/fonts/type1/gsfonts/n019003l.pfb',
          weight: '80',
          format: 'Type 1',
          families: [('Nimbus Sans L', 'en')],
        ),
        _fcLine(
          file: '/usr/share/fonts/truetype/custom/Special.ttf',
          weight: '80',
          format: '',
          families: [('Acme, Sans-Pro', '')],
        ),
        'malformed-line-without-tabs',
      ].join('\n');

      final parsed = FontService.parseFcListOutput(output);
      expect(parsed.keys, ['Acme, Sans-Pro']);
      expect(parsed['Acme, Sans-Pro']!.displayName, 'Acme, Sans-Pro');
    });
  });

  group('Linux 字体目录与安全递归扫描', () {
    test('resolveLinuxFontDirectories 包含标准、XDG、Flatpak 与用户目录并去重', () {
      final dirs = FontService.resolveLinuxFontDirectories({
        'HOME': '/home/alice',
        'XDG_DATA_HOME': '/home/alice/.local/share',
        'XDG_DATA_DIRS':
            '/usr/share:/usr/local/share:/var/lib/flatpak/exports/share',
      });

      expect(dirs, [
        '/usr/share/fonts',
        '/usr/local/share/fonts',
        '/var/lib/flatpak/exports/share/fonts',
        '/run/host/fonts',
        '/run/host/user-fonts',
        '/home/alice/.local/share/fonts',
        '/home/alice/.fonts',
      ]);
    });

    test('scanFontFilesInDirectories 支持多级嵌套子目录、大小写后缀并忽略非字体文件', () async {
      final tempDir = await Directory.systemTemp.createTemp('font_scan_test_');
      try {
        final ttf = File(
          p.join(tempDir.path, 'truetype', 'dejavu', 'DejaVuSans.ttf'),
        );
        final ttc = File(
          p.join(tempDir.path, 'opentype', 'noto', 'NotoSansCJK-Regular.ttc'),
        );
        final otfUpper = File(
          p.join(tempDir.path, 'a', 'b', 'c', 'CustomFont.OTF'),
        );
        final otc = File(p.join(tempDir.path, 'collections', 'Sample.otc'));
        final ignoredPcf = File(p.join(tempDir.path, 'X11', '6x13.pcf.gz'));
        final ignoredTxt = File(p.join(tempDir.path, 'README.txt'));

        for (final file in [
          ttf,
          ttc,
          otfUpper,
          otc,
          ignoredPcf,
          ignoredTxt,
        ]) {
          await file.parent.create(recursive: true);
          await file.writeAsBytes(const [0, 1, 2, 3]);
        }

        final found = await FontService.scanFontFilesInDirectories([
          tempDir.path,
          p.join(tempDir.path, 'non_existent_dir'),
        ]);

        final foundNames = found.map(p.basename).toSet();
        expect(foundNames, {
          'DejaVuSans.ttf',
          'NotoSansCJK-Regular.ttc',
          'CustomFont.OTF',
          'Sample.otc',
        });

        // 验证 maxDepth 限制生效（depth 0 仅扫描根目录，不进入 truetype/ 等子目录）
        final shallow = await FontService.scanFontFilesInDirectories([
          tempDir.path,
        ], maxDepth: 0);
        expect(shallow, isEmpty);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('FontService 端到端扫描、回退、加载与缓存', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('Linux Fontconfig 模式下不调用 FontLoader 且正确写入缓存', () async {
      final loadedCalls = <String>[];
      final service = FontService.forTesting(
        isLinux: true,
        fcListRunner: () async => _fcLine(
          file: '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
          weight: '80',
          format: 'CFF',
          families: [('Noto Sans CJK SC', 'en')],
        ),
        fontLoaderCallback: (family, bytes) async {
          loadedCalls.add(family);
        },
      );

      final scanned = await service.scanFonts();
      expect(scanned.length, 1);
      expect(scanned.first.fileName, 'Noto Sans CJK SC');
      expect(scanned.first.isSystemResolved, isTrue);

      await service.loadFont(scanned.first);
      expect(loadedCalls, isEmpty);

      // 模拟重启后从缓存恢复 Linux Fontconfig 字体：不触发 FontLoader 且无需重新运行 fc-list
      var fcListCalls = 0;
      final restarted = FontService.forTesting(
        isLinux: true,
        fcListRunner: () async {
          fcListCalls++;
          return null;
        },
        fontLoaderCallback: (family, bytes) async {
          loadedCalls.add(family);
        },
      );

      final didDynamicLoad = await restarted.loadFontByKey('Noto Sans CJK SC');
      expect(didDynamicLoad, isFalse);
      expect(fcListCalls, 0);
      expect(loadedCalls, isEmpty);
    });

    test('Linux fc-list 不可用时自动回退到递归目录扫描并通过 FontLoader 加载', () async {
      final tempDir = await Directory.systemTemp.createTemp('font_fallback_');
      try {
        final nestedFont = File(
          p.join(tempDir.path, 'truetype', 'dejavu', 'DejaVuSans.ttf'),
        );
        await nestedFont.parent.create(recursive: true);
        // 写入占位字节（单测中通过注入 fontLoaderCallback 拦截 FontLoader）
        await nestedFont.writeAsBytes(Uint8List.fromList([1, 2, 3, 4]));

        final loadedFamilies = <String>[];
        final service = FontService.forTesting(
          isLinux: true,
          fcListRunner: () async => throw const ProcessException('fc-list', []),
          fontDirectories: [tempDir.path],
          fontLoaderCallback: (family, bytes) async {
            loadedFamilies.add(family);
          },
        );

        final scanned = await service.scanFonts();
        expect(scanned.length, 1);
        final meta = scanned.first;
        expect(meta.fileName, 'DejaVuSans');
        expect(meta.isSystemResolved, isFalse);
        expect(meta.isLoaded, isFalse);

        final firstLoad = await service.loadFontByKey('DejaVuSans');
        expect(firstLoad, isTrue);
        expect(meta.isLoaded, isTrue);
        expect(loadedFamilies, ['DejaVuSans']);

        // 重复加载同一字体不重复触发 FontLoader
        final secondLoad = await service.loadFontByKey('DejaVuSans');
        expect(secondLoad, isFalse);
        expect(loadedFamilies, ['DejaVuSans']);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('启动恢复支持 TTC 字体缓存且旧版本缓存（v4）会自动失效重扫', () async {
      final tempDir = await Directory.systemTemp.createTemp('font_cache_');
      try {
        final ttcFile = File(p.join(tempDir.path, 'nested', 'msyh.ttc'));
        await ttcFile.parent.create(recursive: true);
        await ttcFile.writeAsBytes(Uint8List.fromList([9, 8, 7, 6]));

        // 预置旧版 v4 缓存，验证会自动失效并走完整扫描
        SharedPreferences.setMockInitialValues({
          'font_meta_cache_version': 4,
          'font_meta_cache': jsonEncode([
            {
              'fileName': 'stale',
              'fontFamily': 'Stale',
              'displayName': 'Stale',
              'filePath': '/non/existent/stale.ttf',
            },
          ]),
        });

        final loadedFamilies = <String>[];
        final service = FontService.forTesting(
          isLinux: false,
          fontDirectories: [tempDir.path],
          fontLoaderCallback: (family, bytes) async {
            loadedFamilies.add(family);
          },
        );

        final loaded = await service.loadFontByKey('msyh');
        expect(loaded, isTrue);
        expect(loadedFamilies, ['msyh']);
        expect(service.fonts.containsKey('stale'), isFalse);
        expect(service.fonts.containsKey('msyh'), isTrue);

        // 重启后直接命中 v5 缓存恢复 .ttc 字体
        final restartedLoads = <String>[];
        final restarted = FontService.forTesting(
          isLinux: false,
          fontDirectories: const [],
          fontLoaderCallback: (family, bytes) async {
            restartedLoads.add(family);
          },
        );

        final restored = await restarted.loadFontByKey('msyh');
        expect(restored, isTrue);
        expect(restartedLoads, ['msyh']);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('FontMeta.fromJson 兼容缺少 isSystemResolved 字段的旧 JSON', () {
      final meta = FontMeta.fromJson({
        'fileName': 'arial',
        'fontFamily': 'Arial',
        'displayName': 'Arial / arial',
        'filePath': 'C:/Windows/fonts/arial.ttf',
      });

      expect(meta.isSystemResolved, isFalse);
      expect(meta.isLoaded, isFalse);
    });
  });
}

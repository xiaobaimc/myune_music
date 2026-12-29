import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// 用于测试注入的 fc-list 执行回调。
typedef FcListRunner = Future<String?> Function();

/// 用于测试注入的动态字体加载回调。
typedef FontLoaderCallback =
    Future<void> Function(String fontFamily, Uint8List bytes);

/// 字体元数据类，用于存储单个字体的基本信息
class FontMeta {
  /// 运行时字体标识（传递给 ThemeData / TextStyle.fontFamily 与持久化存储）
  /// - Windows / macOS / 目录扫描回退：字体文件名（TTC 多子字体带 `_idx` 后缀）
  /// - Linux Fontconfig：Fontconfig 规范字体族名（如 `Noto Sans CJK SC`）
  final String fileName;

  /// 字体家族名称
  final String fontFamily;

  /// 用于界面显示的友好名称
  final String displayName;

  /// 字体文件在系统中的完整路径
  final String filePath;

  /// 是否由系统字体管理器（如 Linux Fontconfig）原生解析，无需通过 FontLoader 加载
  final bool isSystemResolved;

  /// 标记字体是否已被加载到内存中
  bool isLoaded;

  /// 创建一个字体元数据实例
  FontMeta({
    required this.fileName,
    required this.fontFamily,
    required this.displayName,
    required this.filePath,
    this.isSystemResolved = false,
    bool? isLoaded,
  }) : isLoaded = isLoaded ?? isSystemResolved;

  /// 将字体元数据转换为 JSON 格式，用于缓存
  Map<String, dynamic> toJson() => {
    'fileName': fileName,
    'fontFamily': fontFamily,
    'displayName': displayName,
    'filePath': filePath,
    'isSystemResolved': isSystemResolved,
  };

  /// 将 JSON 对象转换回 FontMeta 实例，用于从缓存恢复
  factory FontMeta.fromJson(Map<String, dynamic> json) {
    final isSystemResolved = json['isSystemResolved'] as bool? ?? false;
    return FontMeta(
      fileName: json['fileName'] as String,
      fontFamily: json['fontFamily'] as String,
      displayName: json['displayName'] as String,
      filePath: json['filePath'] as String,
      isSystemResolved: isSystemResolved,
      isLoaded: isSystemResolved,
    );
  }
}

class _FcFamilyCandidate {
  String filePath;
  String localizedZh;
  double weightDist;
  double slantDist;

  _FcFamilyCandidate({
    required this.filePath,
    required this.localizedZh,
    required this.weightDist,
    required this.slantDist,
  });

  bool isBetterThan(_FcFamilyCandidate other) {
    if (weightDist != other.weightDist) return weightDist < other.weightDist;
    if (slantDist != other.slantDist) return slantDist < other.slantDist;
    if (localizedZh.isNotEmpty != other.localizedZh.isNotEmpty) {
      return localizedZh.isNotEmpty;
    }
    return filePath.compareTo(other.filePath) < 0;
  }
}

/// 字体服务类，负责系统字体的扫描、加载和管理
///
/// 采用单例模式设计，通过 [FontService()] 获取实例
/// 主要功能包括：
/// - Linux 优先通过 Fontconfig（`fc-list`）枚举系统字体族并交由引擎原生渲染
/// - Windows / macOS 及 Linux 无 `fc-list` 时安全递归扫描系统字体目录
/// - 统一通过 `FontLoader` 按需加载文件型字体（支持 `.ttf`/`.otf`/`.ttc`/`.otc`）
/// - 缓存字体元数据以加快下次启动与恢复已选字体
class FontService {
  /// 单例模式：私有构造函数
  static final FontService _instance = FontService._();

  /// 获取 FontService 单例实例
  factory FontService() => _instance;

  FontService._()
    : _isLinuxOverride = null,
      _fcListRunner = null,
      _fontDirectoriesOverride = null,
      _fontLoaderCallback = null,
      _validateFcListFileExists = true;

  /// 测试专用构造函数，用于隔离平台与外部进程依赖
  @visibleForTesting
  FontService.forTesting({
    bool? isLinux,
    FcListRunner? fcListRunner,
    List<String>? fontDirectories,
    FontLoaderCallback? fontLoaderCallback,
    bool validateFcListFileExists = false,
  }) : _isLinuxOverride = isLinux,
       _fcListRunner = fcListRunner,
       _fontDirectoriesOverride = fontDirectories,
       _fontLoaderCallback = fontLoaderCallback,
       _validateFcListFileExists = validateFcListFileExists;

  /// 缓存键名，用于存储字体元数据
  static const _cacheKey = 'font_meta_cache';

  /// 缓存版本键名，用于管理缓存版本
  static const _cacheVersionKey = 'font_meta_cache_version';

  /// 当前缓存版本号，用于缓存失效管理
  /// v5: 移除 system_fonts，支持递归扫描及 Linux fontconfig 字体族识别
  static const _cacheVersion = 5;

  /// 默认字体的运行时标识
  static const String _defaultFontKey = 'Misans';

  /// 每批处理的字体数量，用于分批解析字体避免阻塞
  static const int _batchSize = 8;

  /// 递归扫描最大目录深度
  static const int _defaultMaxScanDepth = 16;

  /// 单个字体文件允许加载的最大体积（100MB）
  static const int _maxFontFileSizeBytes = 100 * 1024 * 1024;

  /// Linux `fc-list` 命令超时时间
  static const Duration _fcListTimeout = Duration(seconds: 10);

  /// `fc-list` 输出格式：使用控制字符分隔，避免字体名包含空格、逗号或冒号时产生歧义
  static const String _fcListFormat =
      r'%{file}\t%{weight}\t%{slant}\t%{fontformat}\t%{[]family,familylang{%{family}\v%{familylang}\f}}\n';

  static const List<String> _fcListArgs = [
    '-f',
    _fcListFormat,
    ':scalable=true',
    'file',
    'weight',
    'slant',
    'fontformat',
    'family',
    'familylang',
  ];

  static const Set<String> _supportedFontExtensions = {
    '.ttf',
    '.otf',
    '.ttc',
    '.otc',
  };

  static const Set<String> _fontCollectionExtensions = {'.ttc', '.otc'};

  final bool? _isLinuxOverride;
  final FcListRunner? _fcListRunner;
  final List<String>? _fontDirectoriesOverride;
  final FontLoaderCallback? _fontLoaderCallback;
  final bool _validateFcListFileExists;

  /// 存储已扫描字体的映射表，键为运行时字体标识（fileName）
  final Map<String, FontMeta> _fonts = {};

  /// 已在本次进程中完成加载的字体标识集合
  final Set<String> _loadedFontKeys = {};

  /// 标记是否已完成字体扫描
  bool _scanned = false;

  /// 进行中的扫描任务，用于合并并发扫描调用
  Future<List<FontMeta>>? _scanFuture;

  /// 扫描代次，用于防止 rescan() 之后被旧的异步扫描结果覆盖
  int _scanGeneration = 0;

  bool get _isLinux => _isLinuxOverride ?? Platform.isLinux;

  /// 返回只读的所有已扫描字体映射表
  Map<String, FontMeta> get fonts => Map.unmodifiable(_fonts);

  /// 默认字体的元数据，包含 MiSans 字体的信息
  late final FontMeta defaultFontMeta = FontMeta(
    fileName: _defaultFontKey,
    fontFamily: _defaultFontKey,
    displayName: 'MiSans (默认字体)',
    filePath: '',
    isLoaded: true,
  );

  /// 判断路径是否为支持的字体文件后缀（大小写不敏感）
  @visibleForTesting
  static bool isSupportedFontFile(String filePath) {
    return _supportedFontExtensions.contains(
      p.extension(filePath).toLowerCase(),
    );
  }

  static bool _isFontCollectionFile(String filePath) {
    return _fontCollectionExtensions.contains(
      p.extension(filePath).toLowerCase(),
    );
  }

  /// 清除所有缓存的字体元数据
  Future<void> clearCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_cacheKey);
      await prefs.remove(_cacheVersionKey);
    } catch (_) {}
  }

  /// 重新扫描系统字体
  ///
  /// 清空现有字体数据并重置扫描状态，强制重新获取系统字体列表，同时清除缓存
  Future<void> rescan() async {
    _scanGeneration++;
    _scanFuture = null;
    _fonts.clear();
    _scanned = false;
    await clearCache();
  }

  /// 根据字体标识解析显示名称
  ///
  /// 先检查默认字体与已扫描的字体映射表，找不到则返回原始标识
  String resolveDisplayName(String systemFontName) {
    if (systemFontName == _defaultFontKey) {
      return defaultFontMeta.displayName;
    }
    final meta = _fonts[systemFontName];
    return meta?.displayName ?? systemFontName;
  }

  /// 扫描系统字体并返回字体元数据列表
  ///
  /// - Linux：优先使用 Fontconfig（`fc-list`）发现字体族；失败或为空时自动回退到递归目录扫描
  /// - Windows / macOS：递归扫描系统与用户字体目录，结合 SharedPreferences 缓存增量解析
  Future<List<FontMeta>> scanFonts() {
    if (_scanned) return Future.value(_fonts.values.toList());
    return _scanFuture ??= _performScan();
  }

  Future<List<FontMeta>> _performScan() async {
    final generation = _scanGeneration;
    try {
      if (_isLinux) {
        final fcFonts = await _scanLinuxFontconfigFonts();
        if (fcFonts != null && fcFonts.isNotEmpty) {
          if (generation != _scanGeneration) {
            return _fonts.values.toList();
          }
          _fonts
            ..clear()
            ..addAll(fcFonts);
          _scanned = true;
          await _saveCache();
          return _fonts.values.toList();
        }
      }

      final cached = await _loadCache();
      if (generation != _scanGeneration) {
        return _fonts.values.toList();
      }

      final currentFiles = await _collectFontFiles();
      if (generation != _scanGeneration) {
        return _fonts.values.toList();
      }

      if (cached != null) {
        final validCached = <String, FontMeta>{};
        final results = await Future.wait(
          cached.entries.map((entry) async {
            final meta = entry.value;
            // 若从 Linux fontconfig 模式回退到目录扫描，丢弃旧的 isSystemResolved 缓存项
            if (meta.isSystemResolved) return null;
            if (meta.filePath.isEmpty || await File(meta.filePath).exists()) {
              if (_loadedFontKeys.contains(meta.fileName)) {
                meta.isLoaded = true;
              }
              return entry;
            }
            return null;
          }),
        );
        if (generation != _scanGeneration) {
          return _fonts.values.toList();
        }
        validCached.addEntries(results.whereType<MapEntry<String, FontMeta>>());

        final cachedPaths = validCached.values.map((m) => m.filePath).toSet();
        final newFonts = <String, String>{};
        for (final entry in currentFiles.entries) {
          if (!validCached.containsKey(entry.key) &&
              !cachedPaths.contains(entry.value)) {
            newFonts[entry.key] = entry.value;
          }
        }

        if (newFonts.isEmpty && validCached.length == cached.length) {
          _fonts
            ..clear()
            ..addAll(validCached);
          _scanned = true;
          return _fonts.values.toList();
        }

        final scannedFonts = <String, FontMeta>{...validCached};
        await _processFontBatch(newFonts.entries.toList(), scannedFonts);
        if (generation != _scanGeneration) {
          return _fonts.values.toList();
        }

        _fonts
          ..clear()
          ..addAll(scannedFonts);
        _scanned = true;
        await _saveCache();
        return _fonts.values.toList();
      }

      final scannedFonts = <String, FontMeta>{};
      await _processFontBatch(currentFiles.entries.toList(), scannedFonts);
      if (generation != _scanGeneration) {
        return _fonts.values.toList();
      }

      _fonts
        ..clear()
        ..addAll(scannedFonts);
      _scanned = true;
      await _saveCache();
      return _fonts.values.toList();
    } finally {
      if (generation == _scanGeneration) {
        _scanFuture = null;
      }
    }
  }

  /// 按运行时字体标识按需加载字体（用于应用启动恢复上次保存的字体）
  ///
  /// 返回 `true` 表示实际通过 `FontLoader` 动态加载了新字体；
  /// 返回 `false` 表示无需动态加载（默认字体、已加载、系统 Fontconfig 原生解析或字体不存在）。
  Future<bool> loadFontByKey(String fontKey) async {
    if (fontKey.isEmpty ||
        fontKey == _defaultFontKey ||
        _loadedFontKeys.contains(fontKey)) {
      return false;
    }

    final inMemory = _fonts[fontKey];
    if (inMemory != null) {
      if (inMemory.isSystemResolved) {
        inMemory.isLoaded = true;
        _loadedFontKeys.add(fontKey);
        return false;
      }
      final wasLoaded = inMemory.isLoaded;
      await loadFont(inMemory);
      return !wasLoaded && inMemory.isLoaded;
    }

    // 优先尝试从缓存中命中单个字体，避免启动时全量扫描全部系统字体
    final cached = await _loadCache();
    final cachedMeta = cached?[fontKey];
    if (cachedMeta != null) {
      if (cachedMeta.isSystemResolved) {
        _loadedFontKeys.add(fontKey);
        return false;
      }
      if (cachedMeta.filePath.isNotEmpty &&
          await File(cachedMeta.filePath).exists()) {
        await loadFont(cachedMeta);
        return cachedMeta.isLoaded;
      }
    }

    // 缓存未命中或文件已移动时执行一次完整扫描再查找
    await scanFonts();
    final scannedMeta = _fonts[fontKey];
    if (scannedMeta == null) return false;
    if (scannedMeta.isSystemResolved) {
      scannedMeta.isLoaded = true;
      _loadedFontKeys.add(fontKey);
      return false;
    }
    final wasLoaded = scannedMeta.isLoaded;
    await loadFont(scannedMeta);
    return !wasLoaded && scannedMeta.isLoaded;
  }

  /// 加载指定的字体到 Flutter 应用程序
  ///
  /// - 系统原生解析的字体（如 Linux Fontconfig）：直接标记为已加载，不经过 `FontLoader`
  /// - 文件型字体（`.ttf`/`.otf`/`.ttc`/`.otc`）：读取字节流并通过 `FontLoader` 加载
  Future<void> loadFont(FontMeta meta) async {
    if (meta.fileName == _defaultFontKey || meta.isLoaded) return;

    if (meta.isSystemResolved) {
      meta.isLoaded = true;
      _loadedFontKeys.add(meta.fileName);
      return;
    }

    if (meta.filePath.isEmpty) {
      meta.isLoaded = false;
      return;
    }

    try {
      final file = File(meta.filePath);
      if (!await file.exists()) {
        meta.isLoaded = false;
        return;
      }

      final fileSize = await file.length();
      if (fileSize > _maxFontFileSizeBytes) {
        debugPrint(
          'Font file too large: ${meta.fileName} (${fileSize ~/ (1024 * 1024)}MB)',
        );
        meta.isLoaded = false;
        return;
      }

      final bytes = await file.readAsBytes();
      await _loadFontBytes(meta.fileName, bytes);
      meta.isLoaded = true;
      _loadedFontKeys.add(meta.fileName);
    } catch (e) {
      debugPrint('Failed to load font ${meta.fileName}: $e');
      meta.isLoaded = false;
    }
  }

  Future<void> _loadFontBytes(String fontFamily, Uint8List bytes) async {
    if (_fontLoaderCallback != null) {
      await _fontLoaderCallback(fontFamily, bytes);
      return;
    }
    final loader = FontLoader(fontFamily)
      ..addFont(
        Future.value(
          ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes),
        ),
      );
    await loader.load();
  }

  /// 通过 Linux Fontconfig（`fc-list`）枚举已安装的可缩放字体族
  Future<Map<String, FontMeta>?> _scanLinuxFontconfigFonts() async {
    final output = await _runFcList();
    if (output == null || output.isEmpty) return null;

    final parsed = parseFcListOutput(output);
    if (parsed.isEmpty) return null;

    if (!_validateFcListFileExists) {
      return parsed;
    }

    final verified = await Future.wait(
      parsed.entries.map((entry) async {
        final path = entry.value.filePath;
        if (path.isEmpty) return null;
        try {
          return await File(path).exists() ? entry : null;
        } catch (_) {
          return null;
        }
      }),
    );

    final existing = <String, FontMeta>{};
    existing.addEntries(verified.whereType<MapEntry<String, FontMeta>>());
    return existing.isEmpty ? null : existing;
  }

  Future<String?> _runFcList() async {
    if (_fcListRunner != null) {
      try {
        return await _fcListRunner();
      } catch (e) {
        debugPrint('fc-list runner failed: $e');
        return null;
      }
    }

    Process? process;
    try {
      process = await Process.start('fc-list', _fcListArgs);
      final stdoutFuture = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      // 同步排空 stderr，防止子进程因 stderr 缓冲区满而阻塞
      final stderrFuture = process.stderr.drain<void>();
      final exitCodeFuture = process.exitCode;

      final results = await Future.wait<dynamic>([
        stdoutFuture,
        stderrFuture,
        exitCodeFuture,
      ]).timeout(_fcListTimeout);

      final exitCode = results[2] as int;
      if (exitCode != 0) {
        debugPrint('fc-list exited with code $exitCode');
        return null;
      }
      return results[0] as String;
    } on TimeoutException {
      debugPrint('fc-list timed out after ${_fcListTimeout.inSeconds}s');
      process?.kill(ProcessSignal.sigkill);
      return null;
    } catch (e) {
      debugPrint('Failed to execute fc-list: $e');
      process?.kill();
      return null;
    }
  }

  /// 解析 `fc-list` 输出并按规范字体族去重生成 [FontMeta] 映射
  @visibleForTesting
  static Map<String, FontMeta> parseFcListOutput(String output) {
    final candidates = <String, _FcFamilyCandidate>{};

    for (final rawLine in output.split('\n')) {
      final line = rawLine.endsWith('\r')
          ? rawLine.substring(0, rawLine.length - 1)
          : rawLine;
      if (line.isEmpty) continue;

      final parts = line.split('\t');
      if (parts.length < 5) continue;

      final filePath = parts[0].trim();
      final weightRaw = parts[1].trim();
      final slantRaw = parts[2].trim();
      final fontFormat = parts[3].trim();
      final familiesRaw = parts.sublist(4).join('\t');

      if (filePath.isEmpty || familiesRaw.isEmpty) continue;
      if (!_isSupportedFcFormat(fontFormat, filePath)) continue;

      final entries = <({String name, String lang})>[];
      for (final chunk in familiesRaw.split('\f')) {
        if (chunk.isEmpty) continue;
        final sepIndex = chunk.indexOf('\v');
        final rawName = sepIndex >= 0 ? chunk.substring(0, sepIndex) : chunk;
        final rawLang = sepIndex >= 0 ? chunk.substring(sepIndex + 1) : '';
        final name = rawName.trim();
        if (name.isEmpty) continue;
        final lang = rawLang.trim().toLowerCase().replaceAll('_', '-');
        entries.add((name: name, lang: lang));
      }
      if (entries.isEmpty) continue;

      var canonicalFamily = '';
      var zhCnName = '';
      var zhFallbackName = '';

      for (final entry in entries) {
        if (canonicalFamily.isEmpty &&
            (entry.lang == 'en' || entry.lang.startsWith('en-'))) {
          canonicalFamily = entry.name;
        }
        if (zhCnName.isEmpty && _isSimplifiedChineseLang(entry.lang)) {
          zhCnName = entry.name;
        } else if (zhFallbackName.isEmpty && _isChineseLang(entry.lang)) {
          zhFallbackName = entry.name;
        }
      }
      if (canonicalFamily.isEmpty) {
        canonicalFamily = entries.first.name;
      }

      final localizedZh = zhCnName.isNotEmpty ? zhCnName : zhFallbackName;
      final incoming = _FcFamilyCandidate(
        filePath: filePath,
        localizedZh: localizedZh,
        weightDist: _distanceFromFcTarget(weightRaw, 80.0),
        slantDist: _distanceFromFcTarget(slantRaw, 0.0),
      );

      final existing = candidates[canonicalFamily];
      if (existing == null) {
        candidates[canonicalFamily] = incoming;
      } else if (incoming.isBetterThan(existing)) {
        if (incoming.localizedZh.isEmpty && existing.localizedZh.isNotEmpty) {
          incoming.localizedZh = existing.localizedZh;
        }
        candidates[canonicalFamily] = incoming;
      } else if (existing.localizedZh.isEmpty &&
          incoming.localizedZh.isNotEmpty) {
        existing.localizedZh = incoming.localizedZh;
      }
    }

    final result = <String, FontMeta>{};
    for (final entry in candidates.entries) {
      final family = entry.key;
      final candidate = entry.value;
      final displayName = _buildDisplayName(family, candidate.localizedZh);
      result[family] = FontMeta(
        fileName: family,
        fontFamily: family,
        displayName: displayName,
        filePath: candidate.filePath,
        isSystemResolved: true,
        isLoaded: true,
      );
    }
    return result;
  }

  static bool _isSupportedFcFormat(String fontFormat, String filePath) {
    if (fontFormat.isNotEmpty) {
      final lower = fontFormat.toLowerCase();
      return lower == 'truetype' || lower == 'cff' || lower == 'opentype';
    }
    return isSupportedFontFile(filePath);
  }

  static bool _isSimplifiedChineseLang(String lang) {
    return lang == 'zh-cn' ||
        lang == 'zh-hans' ||
        lang.startsWith('zh-hans-') ||
        lang == 'zh-sg';
  }

  static bool _isChineseLang(String lang) {
    return lang == 'zh' || lang.startsWith('zh-');
  }

  /// 计算 Fontconfig 数值/区间（如 `80`、`[40 200]`）到目标值的最小距离
  static double _distanceFromFcTarget(String raw, double target) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 10000.0;

    var best = 10000.0;
    for (final token in trimmed.split(',')) {
      final part = token.trim();
      if (part.isEmpty) continue;

      if (part.startsWith('[') && part.endsWith(']')) {
        final inner = part.substring(1, part.length - 1).trim();
        final bounds = inner.split(RegExp(r'\s+'));
        if (bounds.length >= 2) {
          final a = double.tryParse(bounds[0]);
          final b = double.tryParse(bounds[1]);
          if (a != null && b != null) {
            final low = min(a, b);
            final high = max(a, b);
            final dist = (low <= target && target <= high)
                ? 0.0
                : min((low - target).abs(), (high - target).abs());
            if (dist < best) best = dist;
          }
        }
      } else {
        final val = double.tryParse(part);
        if (val != null) {
          final dist = (val - target).abs();
          if (dist < best) best = dist;
        }
      }
    }
    return best;
  }

  /// 收集所有字体文件路径（递归扫描系统与用户字体目录）
  Future<Map<String, String>> _collectFontFiles() async {
    final fontPaths = await scanFontFilesInDirectories(_getFontDirectories());
    final files = <String, String>{};
    final collectionPaths = <String>[];

    for (final fontPath in fontPaths) {
      if (_isFontCollectionFile(fontPath)) {
        collectionPaths.add(fontPath);
      } else {
        final fileName = p.basenameWithoutExtension(fontPath);
        files[fileName] = fontPath;
      }
    }

    for (final collectionPath in collectionPaths) {
      final fileName = p.basenameWithoutExtension(collectionPath);
      files.putIfAbsent(fileName, () => collectionPath);
    }

    return files;
  }

  /// 安全递归扫描目录中的字体文件（`.ttf` / `.otf` / `.ttc` / `.otc`）
  ///
  /// - 使用 `resolveSymbolicLinks` 记录已访问的真实目录，避免符号链接环死循环
  /// - 单个子目录权限受限或坏符号链接将被静默跳过，不影响其他字体发现
  /// - 限制最大遍历深度，避免异常挂载结构导致过度扫描
  @visibleForTesting
  static Future<List<String>> scanFontFilesInDirectories(
    Iterable<String> directories, {
    int maxDepth = _defaultMaxScanDepth,
  }) async {
    final fontPaths = <String>[];
    final visitedDirs = <String>{};
    final queue = <({Directory dir, int depth})>[];

    Future<void> enqueueDirectory(Directory dir, int depth) async {
      try {
        if (!await dir.exists()) return;
        String canonical;
        try {
          canonical = await dir.resolveSymbolicLinks();
        } catch (_) {
          canonical = p.normalize(dir.absolute.path);
        }
        if (visitedDirs.add(canonical)) {
          queue.add((dir: Directory(canonical), depth: depth));
        }
      } catch (_) {}
    }

    for (final dirPath in directories) {
      if (dirPath.isEmpty) continue;
      await enqueueDirectory(Directory(dirPath), 0);
    }

    var cursor = 0;
    while (cursor < queue.length) {
      final current = queue[cursor++];
      try {
        await for (final entity in current.dir.list(followLinks: false)) {
          if (entity is File) {
            if (isSupportedFontFile(entity.path)) {
              fontPaths.add(entity.path);
            }
          } else if (entity is Directory) {
            if (current.depth < maxDepth) {
              await enqueueDirectory(entity, current.depth + 1);
            }
          } else if (entity is Link) {
            try {
              final targetType = await FileSystemEntity.type(
                entity.path,
                followLinks: true,
              );
              if (targetType == FileSystemEntityType.file) {
                if (isSupportedFontFile(entity.path)) {
                  fontPaths.add(entity.path);
                }
              } else if (targetType == FileSystemEntityType.directory &&
                  current.depth < maxDepth) {
                await enqueueDirectory(
                  Directory(entity.path),
                  current.depth + 1,
                );
              }
            } catch (_) {}
          }
        }
      } catch (_) {}
    }

    return fontPaths;
  }

  /// 分批处理字体文件并生成元数据
  ///
  /// 对于 TTC/OTC 集合文件，会为每个子字体创建单独的 FontMeta 记录
  Future<void> _processFontBatch(
    List<MapEntry<String, String>> entries,
    Map<String, FontMeta> target,
  ) async {
    for (int i = 0; i < entries.length; i += _batchSize) {
      final end = min(i + _batchSize, entries.length);
      final batch = entries.sublist(i, end);

      await Future.wait(
        batch.map((entry) async {
          final fileName = entry.key;
          final filePath = entry.value;

          if (target.containsKey(fileName)) return;

          if (_isFontCollectionFile(filePath)) {
            final familyNames = await _readAllFontFamilyNames(filePath);
            if (familyNames.isEmpty) {
              target[fileName] = FontMeta(
                fileName: fileName,
                fontFamily: fileName,
                displayName: fileName,
                filePath: filePath,
                isLoaded: _loadedFontKeys.contains(fileName),
              );
            } else {
              for (int idx = 0; idx < familyNames.length; idx++) {
                final familyName = familyNames[idx];
                final uniqueKey = familyNames.length > 1
                    ? '${fileName}_$idx'
                    : fileName;
                if (target.containsKey(uniqueKey)) continue;

                target[uniqueKey] = FontMeta(
                  fileName: uniqueKey,
                  fontFamily: familyName,
                  displayName: _buildDisplayName(uniqueKey, familyName),
                  filePath: filePath,
                  isLoaded: _loadedFontKeys.contains(uniqueKey),
                );
              }
            }
          } else {
            final familyName = await _readFontFamilyName(filePath);
            final displayName = _buildDisplayName(fileName, familyName);

            target[fileName] = FontMeta(
              fileName: fileName,
              fontFamily: familyName,
              displayName: displayName,
              filePath: filePath,
              isLoaded: _loadedFontKeys.contains(fileName),
            );
          }
        }),
      );
    }
  }

  /// 获取当前平台的系统字体目录列表
  List<String> _getFontDirectories() {
    if (_fontDirectoriesOverride != null) {
      return _fontDirectoriesOverride;
    }

    if (Platform.isWindows) {
      final windir = Platform.environment['windir'];
      final userProfile = Platform.environment['USERPROFILE'];
      return [
        if (windir != null && windir.isNotEmpty) '$windir/fonts/',
        if (userProfile != null && userProfile.isNotEmpty)
          '$userProfile/AppData/Local/Microsoft/Windows/Fonts/',
      ];
    }

    if (Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      return [
        '/Library/Fonts/',
        '/System/Library/Fonts/',
        if (home != null && home.isNotEmpty) '$home/Library/Fonts/',
      ];
    }

    if (_isLinux) {
      return resolveLinuxFontDirectories(Platform.environment);
    }

    return [];
  }

  /// 解析 Linux 平台常见的系统、用户、XDG 及 Flatpak 字体目录（去重保序）
  @visibleForTesting
  static List<String> resolveLinuxFontDirectories(
    Map<String, String> environment,
  ) {
    final dirs = <String>[];
    final seen = <String>{};

    void addDir(String rawPath) {
      final trimmed = rawPath.trim();
      if (trimmed.isEmpty) return;
      final normalized = p.posix.normalize(trimmed);
      if (seen.add(normalized)) {
        dirs.add(normalized);
      }
    }

    addDir('/usr/share/fonts');
    addDir('/usr/local/share/fonts');

    final xdgDataDirs = environment['XDG_DATA_DIRS'];
    if (xdgDataDirs != null && xdgDataDirs.isNotEmpty) {
      for (final base in xdgDataDirs.split(':')) {
        if (base.trim().isNotEmpty) {
          addDir(p.posix.join(base.trim(), 'fonts'));
        }
      }
    }

    addDir('/run/host/fonts');
    addDir('/run/host/user-fonts');

    final xdgDataHome = environment['XDG_DATA_HOME'];
    final home = environment['HOME'];
    if (xdgDataHome != null && xdgDataHome.trim().isNotEmpty) {
      addDir(p.posix.join(xdgDataHome.trim(), 'fonts'));
    } else if (home != null && home.trim().isNotEmpty) {
      addDir(p.posix.join(home.trim(), '.local', 'share', 'fonts'));
    }

    if (home != null && home.trim().isNotEmpty) {
      addDir(p.posix.join(home.trim(), '.fonts'));
    }

    return dirs;
  }

  /// 从 SharedPreferences 缓存中加载字体元数据
  Future<Map<String, FontMeta>?> _loadCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedVersion = prefs.getInt(_cacheVersionKey);
      if (cachedVersion != _cacheVersion) return null;

      final jsonStr = prefs.getString(_cacheKey);
      if (jsonStr == null || jsonStr.isEmpty) return null;

      final list = (jsonDecode(jsonStr) as List<dynamic>)
          .cast<Map<String, dynamic>>();
      final result = <String, FontMeta>{};
      for (final json in list) {
        final meta = FontMeta.fromJson(json);
        result[meta.fileName] = meta;
      }
      return result;
    } catch (_) {
      return null;
    }
  }

  /// 将当前字体元数据保存到 SharedPreferences 缓存
  Future<void> _saveCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _fonts.values.map((m) => m.toJson()).toList();
      await prefs.setInt(_cacheVersionKey, _cacheVersion);
      await prefs.setString(_cacheKey, jsonEncode(list));
    } catch (_) {}
  }

  /// 构建字体的显示名称
  ///
  /// 优先使用字体家族/本地化名称，如果与基础标识不同则组合显示；
  /// 无法获取家族名称时回退到基础标识
  static String _buildDisplayName(String baseName, String localizedOrFamily) {
    if (localizedOrFamily.isNotEmpty && localizedOrFamily != baseName) {
      return '$localizedOrFamily / $baseName';
    }
    return baseName;
  }

  /// 从字体文件中读取字体家族名称
  Future<String> _readFontFamilyName(String filePath) async {
    final names = await _readAllFontFamilyNames(filePath);
    return names.isNotEmpty ? names.first : '';
  }

  /// 从字体文件中读取所有字体家族名称
  Future<List<String>> _readAllFontFamilyNames(String filePath) async {
    RandomAccessFile? raf;
    try {
      raf = await File(filePath).open();

      final header = await _readBytes(raf, 0, 12);
      final headerData = ByteData.view(header.buffer);

      final sfVersion = headerData.getUint32(0, Endian.big);

      if (sfVersion == 0x74746366) {
        return await _parseAllTtcFontNames(raf, headerData);
      }

      final name = await _parseSingleFontName(raf, header, headerData);
      return name.isNotEmpty ? [name] : [];
    } catch (_) {
      return [];
    } finally {
      await raf?.close();
    }
  }

  /// 在 [recordsOffset] 处读取 [numTables] 个目录表记录
  Future<({int offset, int length})?> _findNameTable(
    RandomAccessFile raf,
    int recordsOffset,
    int numTables,
  ) async {
    if (numTables == 0 || numTables > 100) return null;
    final records = await _readBytes(raf, recordsOffset, numTables * 16);
    final data = ByteData.view(records.buffer);
    for (int i = 0; i < numTables; i++) {
      final base = i * 16;
      final tag = String.fromCharCodes(records.sublist(base, base + 4));
      if (tag == 'name') {
        return (
          offset: data.getUint32(base + 8, Endian.big),
          length: data.getUint32(base + 12, Endian.big),
        );
      }
    }
    return null;
  }

  /// 解析单个 TTF/OTF 字体的家族名称
  Future<String> _parseSingleFontName(
    RandomAccessFile raf,
    Uint8List header,
    ByteData headerData,
  ) async {
    final numTables = headerData.getUint16(4, Endian.big);
    final info = await _findNameTable(raf, 12, numTables);
    if (info == null) return '';
    final nameTable = await _readBytes(raf, info.offset, info.length);
    return _parseNameTable(nameTable);
  }

  /// 解析 TTC/OTC 集合中所有字体的家族名称
  Future<List<String>> _parseAllTtcFontNames(
    RandomAccessFile raf,
    ByteData headerData,
  ) async {
    final numFonts = headerData.getUint32(8, Endian.big);
    if (numFonts == 0 || numFonts > 100) return [];

    final offsetSize = numFonts * 4;
    final offsetBytes = await _readBytes(raf, 12, offsetSize);
    final offsetData = ByteData.view(offsetBytes.buffer);

    final names = <String>[];
    for (int fontIndex = 0; fontIndex < numFonts; fontIndex++) {
      final fontOffset = offsetData.getUint32(fontIndex * 4, Endian.big);
      final fontHeader = await _readBytes(raf, fontOffset, 12);
      final fontHeaderData = ByteData.view(fontHeader.buffer);
      final numTables = fontHeaderData.getUint16(4, Endian.big);

      final info = await _findNameTable(raf, fontOffset + 12, numTables);
      if (info == null) continue;

      final nameTable = await _readBytes(raf, info.offset, info.length);
      final name = _parseNameTable(nameTable);
      if (name.isNotEmpty && !names.contains(name)) {
        names.add(name);
      }
    }
    return names;
  }

  /// 从字体文件中读取指定位置的字节数据
  Future<Uint8List> _readBytes(
    RandomAccessFile raf,
    int position,
    int length, [
    int maxLength = 10 * 1024 * 1024,
  ]) async {
    if (length > maxLength) {
      throw Exception(
        'Requested length $length exceeds maximum allowed $maxLength',
      );
    }
    await raf.setPosition(position);
    final result = await raf.read(length);
    if (result.length < length) {
      throw Exception(
        'Unexpected end of file: expected $length bytes, got ${result.length}',
      );
    }
    return result;
  }

  /// 解析字体 name 表获取字体名称
  String _parseNameTable(Uint8List nameTable) {
    if (nameTable.length < 6) return '';
    final data = ByteData.view(
      nameTable.buffer,
      nameTable.offsetInBytes,
      nameTable.lengthInBytes,
    );

    final count = data.getUint16(2, Endian.big);
    final stringOffset = data.getUint16(4, Endian.big);

    var chineseFamily = '';
    var englishFamily = '';
    var subfamily = ''; // nameId=2

    for (int i = 0; i < count; i++) {
      final recordOffset = 6 + i * 12;
      if (recordOffset + 12 > nameTable.length) break;

      final platformId = data.getUint16(recordOffset, Endian.big);
      final languageId = data.getUint16(recordOffset + 4, Endian.big);
      final nameId = data.getUint16(recordOffset + 6, Endian.big);
      final length = data.getUint16(recordOffset + 8, Endian.big);
      final offset = data.getUint16(recordOffset + 10, Endian.big);

      final strStart = stringOffset + offset;
      final strEnd = strStart + length;
      if (strEnd > nameTable.length) continue;

      final strBytes = Uint8List.sublistView(nameTable, strStart, strEnd);
      final isWinChinese = platformId == 3 && languageId == 2052;
      final isWinEnglish = platformId == 3 && languageId == 1033;
      final isMac = platformId == 1;
      String decode() => isWinChinese || isWinEnglish
          ? _decodeUtf16BE(strBytes)
          : (isMac ? _decodeMacRoman(strBytes) : '');

      if (nameId == 1) {
        if (isWinChinese) chineseFamily = _decodeUtf16BE(strBytes);
        if (isWinEnglish && englishFamily.isEmpty) {
          englishFamily = _decodeUtf16BE(strBytes);
        }
        if (isMac && englishFamily.isEmpty) {
          englishFamily = _decodeMacRoman(strBytes);
        }
      } else if (nameId == 2) {
        if (subfamily.isEmpty) {
          final v = decode();
          if (v.isNotEmpty) subfamily = v;
        }
      }
    }

    final family = chineseFamily.isNotEmpty ? chineseFamily : englishFamily;
    final weight = subfamily;
    final w = weight.toLowerCase();
    // family 名已含字重（如"等线 Light"）时不重复附加，避免"等线 Light (Light)"
    if (weight.isEmpty ||
        w == 'regular' ||
        w == 'normal' ||
        w == '常规' ||
        family.toLowerCase().contains(w)) {
      return family;
    }
    return '$family ($weight)';
  }

  /// 将 UTF-16 大端编码的字节流解码为字符串
  String _decodeUtf16BE(Uint8List bytes) {
    if (bytes.length < 2) return '';
    final buffer = StringBuffer();
    for (int i = 0; i < bytes.length - 1; i += 2) {
      final codeUnit = (bytes[i] << 8) | bytes[i + 1];
      if (codeUnit == 0) break;
      buffer.writeCharCode(codeUnit);
    }
    return buffer.toString().trim();
  }

  /// 将 Mac Roman 编码的字节流解码为字符串
  String _decodeMacRoman(Uint8List bytes) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      if (byte == 0) break;
      buffer.writeCharCode(byte);
    }
    return buffer.toString().trim();
  }
}

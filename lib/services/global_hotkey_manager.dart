import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:uni_platform/uni_platform.dart';

import '../page/playlist/playlist_content_notifier.dart';
import '../page/setting/settings_provider.dart';
import '../window/single_instance.dart';

class _NativeHotkeyRequest {
  _NativeHotkeyRequest({
    required this.hotKey,
    required this.onActivated,
    required this.accelerator,
    required this.description,
  });

  final HotKey hotKey;
  final VoidCallback onActivated;
  final String accelerator;
  final String description;
  final Completer<void> completer = Completer<void>();
  int? id;

  String get identifier => hotKey.identifier;
  String get registrationKey => 'hotkey_manager:$accelerator';
}

class GlobalHotkeyManager {
  static final GlobalHotkeyManager _instance = GlobalHotkeyManager._internal();
  factory GlobalHotkeyManager() => _instance;
  GlobalHotkeyManager._internal();

  bool _isInitialized = false;
  bool _legacyHotkeysCleared = false;

  // Linux Wayland 的 GlobalShortcuts Portal 以整表覆写方式接收快捷键
  // 多个快捷键必须在同一个事件循环 tick 内提交，才能合并成一次授权
  static final bool _useNativeBatch = Platform.isLinux;

  final native.ShortcutManager _nativeManager = native.ShortcutManager.instance;
  native.ListenerId? _nativeListenerId;
  final Map<int, _NativeHotkeyRequest> _pending = {};
  final Map<int, _NativeHotkeyRequest> _active = {};
  final Map<int, native.ShortcutEvent> _earlyEvents = {};

  Future<void> init(
    PlaylistContentNotifier notifier,
    SettingsProvider settings,
  ) async {
    if (_isInitialized) {
      await unregisterAll();
    }
    _isInitialized = true;
    if (settings.enableGlobalHotkeys) {
      await registerAll(notifier, settings);
    }
  }

  Future<void> unregisterAll({bool releaseOwnership = false}) async {
    if (_useNativeBatch) {
      _unregisterNativeAll();
      if (releaseOwnership) {
        SingleInstance.releaseForHotkeys();
      }
      return;
    }
    try {
      await hotKeyManager.unregisterAll();
    } catch (e) {
      debugPrint('Error unregistering all hotkeys: $e');
    } finally {
      if (releaseOwnership) {
        SingleInstance.releaseForHotkeys();
      }
    }
  }

  Future<void> registerAll(
    PlaylistContentNotifier notifier,
    SettingsProvider settings,
  ) async {
    if (!settings.enableGlobalHotkeys) return;

    if (!_claimHotkeyOwnership()) {
      debugPrint(
        'Global hotkeys are already managed by another Myune Music instance.',
      );
      return;
    }

    // 重新注册前先释放旧会话，避免旧快捷键和本次请求重叠
    await unregisterAll();

    if (_useNativeBatch) {
      await _registerNativeBatch(notifier, settings);
      return;
    }

    if (settings.playPauseHotKey != null) {
      await _registerSafe(settings.playPauseHotKey!, () {
        notifier.isPlaying ? notifier.pause() : notifier.play();
      });
    }
    if (settings.nextTrackHotKey != null) {
      await _registerSafe(settings.nextTrackHotKey!, () {
        notifier.playNext();
      });
    }
    if (settings.prevTrackHotKey != null) {
      await _registerSafe(settings.prevTrackHotKey!, () {
        notifier.playPrevious();
      });
    }
    if (settings.volumeUpHotKey != null) {
      await _registerSafe(settings.volumeUpHotKey!, () {
        notifier.setVolume((notifier.volume + 3).clamp(0.0, 100.0));
      });
    }
    if (settings.volumeDownHotKey != null) {
      await _registerSafe(settings.volumeDownHotKey!, () {
        notifier.setVolume((notifier.volume - 3).clamp(0.0, 100.0));
      });
    }
  }

  Future<void> _registerSafe(HotKey hotKey, VoidCallback callback) async {
    try {
      await hotKeyManager.register(
        hotKey,
        keyDownHandler: (hk) {
          callback();
        },
      );
    } catch (e) {
      debugPrint('Failed to register hotkey: ${hotKey.toJson()}, error: $e');
    }
  }

  bool _claimHotkeyOwnership() => SingleInstance.claimForHotkeys();

  Future<void> _registerNativeBatch(
    PlaylistContentNotifier notifier,
    SettingsProvider settings,
  ) async {
    await _clearLegacyHotkeysOnce();
    _ensureNativeListener();
    _earlyEvents.clear();

    final requests = <_NativeHotkeyRequest>[];

    void add(HotKey? hotKey, VoidCallback callback) {
      if (hotKey == null) return;
      try {
        requests.add(
          _NativeHotkeyRequest(
            hotKey: hotKey,
            onActivated: callback,
            accelerator: _linuxAccelerator(hotKey),
            description: _description(hotKey),
          ),
        );
      } catch (e) {
        debugPrint('Failed to prepare hotkey: ${hotKey.toJson()}, error: $e');
      }
    }

    add(settings.playPauseHotKey, () {
      notifier.isPlaying ? notifier.pause() : notifier.play();
    });
    add(settings.nextTrackHotKey, () => notifier.playNext());
    add(settings.prevTrackHotKey, () => notifier.playPrevious());
    add(
      settings.volumeUpHotKey,
      () => notifier.setVolume((notifier.volume + 3).clamp(0.0, 100.0)),
    );
    add(
      settings.volumeDownHotKey,
      () => notifier.setVolume((notifier.volume - 3).clamp(0.0, 100.0)),
    );

    if (requests.isEmpty) return;

    // 先同步发出所有请求，最后再统一等待结果
    // GNOME 只需用户授权一次
    final futures = <Future<void>>[];
    for (final request in requests) {
      final id = _nativeManager.requestRegistration(
        native.ShortcutOptions(
          accelerator: request.accelerator,
          description: request.description,
          scope: native.ShortcutScope.global,
          enabled: true,
        ),
        request.registrationKey,
      );
      if (id == 0) {
        debugPrint(
          'Failed to request hotkey: ${request.hotKey.toJson()} '
          '(accelerator: ${request.accelerator})',
        );
        continue;
      }
      request.id = id;
      _pending[id] = request;
      final early = _earlyEvents.remove(id);
      if (early != null) {
        _completeRequest(id, early);
      }
      futures.add(
        request.completer.future.catchError((Object e) {
          debugPrint(
            'Failed to register hotkey: ${request.hotKey.toJson()}, error: $e',
          );
        }),
      );
    }

    await Future.wait(futures);
  }

  Future<void> _clearLegacyHotkeysOnce() async {
    if (_legacyHotkeysCleared) return;
    _legacyHotkeysCleared = true;
    try {
      // 清掉旧版本通过 hotkey_manager 留下的原生注册
      await hotKeyManager.unregisterAll();
    } catch (e) {
      debugPrint('Error clearing legacy hotkeys: $e');
    }
  }

  void _ensureNativeListener() {
    _nativeListenerId ??= _nativeManager.addListener(_onNativeEvent);
  }

  void _onNativeEvent(native.ShortcutEvent event) {
    final id = event.shortcutId;
    if (_pending.containsKey(id)) {
      _completeRequest(id, event);
      return;
    }

    final active = _active[id];
    if (active != null) {
      if (event is native.ShortcutActivatedEvent) {
        active.onActivated();
      } else if (event is native.ShortcutUnregisteredEvent) {
        _active.remove(id);
      }
      return;
    }

    // 完成事件可能早于 requestRegistration 返回
    if (event is native.ShortcutRegisteredEvent ||
        event is native.ShortcutRegistrationFailedEvent) {
      _earlyEvents[id] = event;
    }
  }

  void _completeRequest(int id, native.ShortcutEvent event) {
    final request = _pending.remove(id);
    if (request == null) return;
    if (event is native.ShortcutRegisteredEvent) {
      // 注册成功后不再需要持有 C 侧句柄
      _nativeManager.getWithId(id)?.dispose();
      _active[id] = request;
      if (!request.completer.isCompleted) {
        request.completer.complete();
      }
      return;
    }
    if (event is native.ShortcutRegistrationFailedEvent) {
      if (!request.completer.isCompleted) {
        request.completer.completeError(
          PlatformException(
            code: 'register_failed',
            message: event.errorMessage ?? 'Unable to register system hotkey.',
          ),
        );
      }
    }
  }

  void _unregisterNativeAll() {
    _earlyEvents.clear();
    final pending = _pending.values.toList();
    _pending.clear();
    for (final request in pending) {
      final id = request.id;
      if (id != null) {
        if (!_nativeManager.cancelRegistration(id)) {
          _nativeManager.unregisterWithId(id);
        }
      }
      if (!request.completer.isCompleted) {
        request.completer.completeError(
          PlatformException(
            code: 'registration_cancelled',
            message: 'Hotkey registration was cancelled.',
          ),
        );
      }
    }

    final activeIds = _active.keys.toList();
    _active.clear();
    for (final id in activeIds) {
      if (!_nativeManager.unregisterWithId(id)) {
        debugPrint('Failed to unregister hotkey id: $id');
      }
    }

    // 处理 Flutter 热重启后可能残留的、属于本应用的待处理请求
    _nativeManager.cancelPendingRegistrations('hotkey_manager:');
  }

  // Linux Portal 沿用 hotkey_manager 的 NativeKey 加速键格式
  String _linuxAccelerator(HotKey hotKey) {
    final modifiers = <String>{};
    for (final modifier in HotKeyModifier.values) {
      if (!(hotKey.modifiers?.contains(modifier) ?? false)) continue;
      if (modifier == HotKeyModifier.fn) continue;
      modifiers.add(switch (modifier) {
        HotKeyModifier.alt => 'Alt',
        HotKeyModifier.control => 'Ctrl',
        HotKeyModifier.meta => 'Meta',
        HotKeyModifier.shift => 'Shift',
        HotKeyModifier.capsLock => 'CapsLock',
        HotKeyModifier.fn => 'Fn',
      });
    }
    final code = hotKey.physicalKey.keyCode;
    if (code == null || code <= 0 || code > 0x7fffffff) {
      throw PlatformException(
        code: 'unsupported_hotkey',
        message: 'No native system keycode is available for this key.',
      );
    }
    return [...modifiers, 'NativeKey$code'].join('+');
  }

  String _description(HotKey hotKey) {
    final modifierLabels = [
      for (final modifier in hotKey.modifiers ?? <HotKeyModifier>[])
        modifier.physicalKeys.first.keyLabel,
    ];
    final keyLabel = hotKey.physicalKey.keyLabel;
    return 'Hotkey ${[...modifierLabels, keyLabel].join('+')}';
  }
}

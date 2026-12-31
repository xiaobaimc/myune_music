import 'dart:io';

import 'package:nativeapi/nativeapi.dart'
    show Application, ApplicationSecondInstanceEvent, ListenerId;
import 'package:shared_preferences/shared_preferences.dart';

const String kSingleInstancePrefsKey = 'singleInstance';

typedef SecondInstanceHandler =
    void Function(List<String> arguments, String? workingDirectory);

class SingleInstance {
  SingleInstance._();

  // 与 Linux APPLICATION_ID（com.example.myune_music）保持一致
  static const String _identifier = 'com.example.myune_music';

  static ListenerId? _listenerId;
  static SecondInstanceHandler? _onSecondInstance;
  static bool _lockHeldBySetting = false;
  static bool _lockHeldByHotkeys = false;
  static ({List<String> arguments, String? workingDirectory})?
  _pendingActivation;

  static bool get _isSupportedPlatform =>
      Platform.isWindows || Platform.isLinux;

  // 启动期按用户偏好强制单实例；未拿到锁时立即退出当前进程
  static Future<void> enforceIfEnabled(List<String> arguments) async {
    if (!_isSupportedPlatform) return;

    var enabled = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled = prefs.getBool(kSingleInstancePrefsKey) ?? false;
    } catch (_) {
      return;
    }
    if (!enabled) return;

    var acquired = true;
    try {
      acquired = Application.instance.requestSingleInstanceLock(
        _identifier,
        arguments,
      );
    } catch (_) {
      // 无法判断时按首个实例继续
      return;
    }

    if (!acquired) {
      exit(0);
    }
    _lockHeldBySetting = true;
    _ensureListenerAttached();
  }

  // 绑定第二实例唤起回调；传 `null` 时解绑并释放监听
  static void setSecondInstanceHandler(SecondInstanceHandler? handler) {
    _onSecondInstance = handler;
    if (!_isSupportedPlatform) return;

    if (handler == null) {
      _detachListener();
      return;
    }

    try {
      if (Application.instance.hasSingleInstanceLock()) {
        _ensureListenerAttached();
      }
    } catch (_) {
      // 忽略测试环境等不支持场景
    }

    final pending = _pendingActivation;
    if (pending != null) {
      _pendingActivation = null;
      handler(pending.arguments, pending.workingDirectory);
    }
  }

  static bool claim() {
    if (!_isSupportedPlatform) return false;
    try {
      final acquired = Application.instance.requestSingleInstanceLock(
        _identifier,
        const [],
      );
      _lockHeldBySetting = acquired;
      if (acquired && _onSecondInstance != null) {
        _ensureListenerAttached();
      }
      return acquired;
    } catch (_) {
      return false;
    }
  }

  static void release() {
    if (!_isSupportedPlatform) return;
    _pendingActivation = null;
    _detachListener();
    _lockHeldBySetting = false;
    _releaseLockIfUnused();
  }

  // 全局快捷键只能有一个进程持有
  static bool claimForHotkeys() {
    if (!_isSupportedPlatform) return true;
    if (_lockHeldByHotkeys) return true;
    try {
      final acquired = Application.instance.requestSingleInstanceLock(
        _identifier,
        const [],
      );
      if (acquired) {
        _lockHeldByHotkeys = true;
        if (_onSecondInstance != null) {
          _ensureListenerAttached();
        }
      }
      return acquired;
    } catch (_) {
      return false;
    }
  }

  static void releaseForHotkeys() {
    if (!_lockHeldByHotkeys) return;
    _lockHeldByHotkeys = false;
    _releaseLockIfUnused();
  }

  static void _releaseLockIfUnused() {
    if (_lockHeldBySetting || _lockHeldByHotkeys) return;
    try {
      Application.instance.releaseSingleInstanceLock();
    } catch (_) {
      //
    }
  }

  static void _ensureListenerAttached() {
    if (_listenerId != null) return;
    try {
      _listenerId = Application.instance.addListener((event) {
        if (event is! ApplicationSecondInstanceEvent) return;
        final handler = _onSecondInstance;
        if (handler != null) {
          handler(event.arguments, event.workingDirectory);
        } else {
          _pendingActivation = (
            arguments: event.arguments,
            workingDirectory: event.workingDirectory,
          );
        }
      });
    } catch (_) {
      _listenerId = null;
    }
  }

  static void _detachListener() {
    final id = _listenerId;
    if (id == null) return;
    _listenerId = null;
    try {
      Application.instance.removeListener(id);
    } catch (_) {
      //
    }
  }
}

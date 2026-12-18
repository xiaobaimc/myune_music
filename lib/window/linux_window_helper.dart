import 'dart:io';

import 'package:flutter/services.dart';

// Linux/Wayland 窗口原生状态（GTK 侧查询）
//
// 常规适配能力，需长期保留：window_manager / nativeapi 未暴露平铺态（GDK_WINDOW_STATE_TILED）
// 及原生 Wayland 后端检测，需要借此避免平铺窗口覆盖持久化的浮动尺寸，以及在 Wayland 下跳过窗口定位。
class LinuxWindowState {
  const LinuxWindowState({required this.isFitted, required this.isWayland});

  static const LinuxWindowState fallback = LinuxWindowState(
    isFitted: false,
    isWayland: false,
  );

  // 窗口是否处于由合成器接管尺寸的状态：最大化、全屏或平铺（niri等）
  final bool isFitted;

  // 当前是否运行在原生 Wayland 显示后端。
  final bool isWayland;
}

// 通过 Runner 原生 GTK 通道提供 Linux 窗口辅助能力：
// - getWindowState / isWindowFitted：查询窗口平铺态与 Wayland 后端（常规能力，需长期保留）
// - setViewMarginNudge：托盘恢复黑屏临时绕过（待 Flutter 稳定版包含 #197829 后移除）
class LinuxWindowHelper {
  LinuxWindowHelper._();

  static const MethodChannel _channel = MethodChannel(
    'myune_music/linux_window',
  );

  static Future<LinuxWindowState> getWindowState() async {
    if (!Platform.isLinux) return LinuxWindowState.fallback;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'getWindowState',
      );
      if (result == null) return LinuxWindowState.fallback;
      return LinuxWindowState(
        isFitted: result['isFitted'] == true,
        isWayland: result['isWayland'] == true,
      );
    } catch (_) {
      return LinuxWindowState.fallback;
    }
  }

  static Future<bool> isWindowFitted() async {
    if (!Platform.isLinux) return false;
    try {
      final result = await _channel.invokeMethod<bool>('isWindowFitted');
      return result == true;
    } catch (_) {
      return false;
    }
  }

  // TODO: 临时方案，等 Flutter 稳定版包含 PR #197829 后移除（3.50.3 尚未合入）
  // 对应 issue #197519 / #196863；原 PR #196862 已关闭并被
  // https://github.com/flutter/flutter/pull/197829 替代（目前仅进入 master/beta）。
  // 通过调整子控件 FlView 的 1px margin 触发 FlView 自身 size-allocate，
  // 不向合成器请求顶层窗口 resize，从而在平铺态（niri 等）和最大化态下也能生效。
  static Future<bool> setViewMarginNudge(bool enabled) async {
    if (!Platform.isLinux) return false;
    try {
      final result = await _channel.invokeMethod<bool>(
        'setViewMarginNudge',
        enabled,
      );
      return result == true;
    } catch (_) {
      return false;
    }
  }
}

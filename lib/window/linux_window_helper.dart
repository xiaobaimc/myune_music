import 'dart:io';

import 'package:flutter/services.dart';

// Linux/Wayland 窗口临时辅助状态
//
// TODO: 临时方案，等上游合并修复 PR
// （https://github.com/flutter/flutter/pull/196862 / #197519 / #196663）后移除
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

// 通过 Runner 原生 GTK 通道查询窗口平铺/Wayland 状态，以及在子控件 FlView 层面
// 触发 1px margin 刷新以重建 Wayland subsurface
//
// TODO: 临时方案，等上游合并修复 PR
// （https://github.com/flutter/flutter/pull/196862 / #197519 / #196663）后移除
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

  // 通过调整子控件 FlView 的 1px margin 触发 FlView 自身 size-allocate，
  // 不向合成器请求顶层窗口 resize，从而在平铺态（niri 等）和最大化态下也能生效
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

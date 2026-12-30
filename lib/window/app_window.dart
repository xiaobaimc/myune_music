import 'package:window_manager/window_manager.dart';

const String kAppWindowTitle = 'MyuneMusic';

class AppWindow {
  AppWindow._();

  static Window? _window;

  // 应用主窗口；极端情况下返回 null
  static Window? get instance => _window ??= WindowManager.instance.getCurrent();
}

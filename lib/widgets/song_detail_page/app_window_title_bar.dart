import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';
import 'package:provider/provider.dart';
import '../../page/setting/settings_provider.dart';
import '../../window/app_window.dart';

class AppWindowTitleBar extends StatelessWidget {
  final VoidCallback onSettingsPressed;

  const AppWindowTitleBar({super.key, required this.onSettingsPressed});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 31.0,
      decoration: const BoxDecoration(
        color: Colors.transparent, // 透明背景以显示模糊效果
      ),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                IconButton(
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  style: IconButton.styleFrom(
                    minimumSize: const Size(28, 28),
                    fixedSize: const Size(28, 28),
                    padding: EdgeInsets.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  iconSize: 20,
                  icon: Icon(
                    Icons.arrow_back,
                    color: Theme.of(context).textTheme.bodyLarge?.color,
                  ),
                  onPressed: () {
                    Navigator.of(context).pop();
                  },
                  tooltip: '返回',
                ),
                const SizedBox(width: 4),
                IconButton(
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  style: IconButton.styleFrom(
                    minimumSize: const Size(28, 28),
                    fixedSize: const Size(28, 28),
                    padding: EdgeInsets.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  iconSize: 20,
                  icon: const Icon(Icons.more_horiz),
                  onPressed: onSettingsPressed,
                  tooltip: '歌词设置',
                ),
                const SizedBox(width: 6),
                Image.asset(
                  'assets/images/icon/icon.png',
                  width: 21,
                  height: 21,
                  cacheWidth: 48,
                  cacheHeight: 48,
                  color: Theme.of(context).brightness == Brightness.dark
                      ? Colors.white
                      : Colors.black,
                  colorBlendMode: BlendMode.srcIn,
                ),
                const SizedBox(width: 8),
                const Text(
                  "MyuneMusic",
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          Expanded(
            child: DragToMoveArea(
              window: AppWindow.instance,
              // 这里的Container是为了保证这个区域可以拖动
              child: Container(),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _WindowButton(
                  icon: Icons.remove,
                  onPressed: () {
                    final settings = Provider.of<SettingsProvider>(
                      context,
                      listen: false,
                    );
                    if (settings.minimizeToTray) {
                      AppWindow.instance?.hide();
                    } else {
                      AppWindow.instance?.minimize();
                    }
                  },
                  hoverColor: const Color.fromRGBO(144, 202, 249, 1),
                ),
                const SizedBox(width: 2),
                _WindowButton(
                  icon: Icons.fullscreen_rounded,
                  onPressed: () {
                    final window = AppWindow.instance;
                    if (window == null) return;
                    window.isFullScreen = !window.isFullScreen;
                  },
                  hoverColor: const Color.fromRGBO(144, 202, 249, 1),
                ),
                const SizedBox(width: 2),
                _WindowButton(
                  icon: Icons.close,
                  onPressed: () => AppWindow.instance?.close(),
                  hoverColor: const Color.fromRGBO(239, 154, 154, 1),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WindowButton extends StatefulWidget {
  final IconData icon;
  final VoidCallback onPressed;
  final Color hoverColor;
  final Color hoverBackgroundColor;

  const _WindowButton({
    required this.icon,
    required this.onPressed,
    this.hoverColor = const Color(0xFF404040),
    // ignore: unused_element_parameter
    this.hoverBackgroundColor = Colors.transparent,
  });

  @override
  _WindowButtonState createState() => _WindowButtonState();
}

class _WindowButtonState extends State<_WindowButton> {
  bool _isHovering = false;

  @override
  Widget build(BuildContext context) {
    final Brightness brightness = Theme.of(context).brightness;
    final Color defaultIconColor = brightness == Brightness.dark
        ? Colors.white
        : Colors.black;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (event) {
        setState(() {
          _isHovering = true;
        });
      },
      onExit: (event) {
        setState(() {
          _isHovering = false;
        });
      },
      child: GestureDetector(
        onTap: widget.onPressed,
        child: Container(
          width: 46,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _isHovering
                ? (widget.hoverBackgroundColor)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10.0),
          ),
          child: Icon(
            widget.icon,
            color: _isHovering ? widget.hoverColor : defaultIconColor,
            size: 20,
          ),
        ),
        onTapDown: (_) {}, // 空的回调，用于确保GestureDetector在某些情况下能正确响应
      ),
    );
  }
}

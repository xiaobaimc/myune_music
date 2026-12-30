import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:nativeapi/nativeapi.dart'
    show
        Application,
        Image,
        ListenerId,
        TaskbarProgressState,
        TaskbarThumbnailButton,
        TaskbarThumbnailButtonClickedEvent,
        WindowTaskbar;
import 'package:nativeapi_flutter/nativeapi_flutter.dart' show ImageAsset;
import 'package:rxdart/rxdart.dart';

import '../page/playlist/playlist_content_notifier.dart';
import '../page/setting/settings_provider.dart';
import 'app_window.dart';

class TaskbarController {
  PlaylistContentNotifier? _playlistNotifier;
  SettingsProvider? _settingsProvider;

  WindowTaskbar? _taskbar;
  TaskbarThumbnailButton? _prevButton;
  TaskbarThumbnailButton? _playPauseButton;
  TaskbarThumbnailButton? _nextButton;
  Image? _prevIcon;
  Image? _playIcon;
  Image? _pauseIcon;
  Image? _nextIcon;
  ListenerId? _prevButtonListenerId;
  ListenerId? _playPauseButtonListenerId;
  ListenerId? _nextButtonListenerId;

  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<bool>? _playingSubscription;
  StreamSubscription<bool>? _completedSubscription;

  bool _initialized = false;
  bool _disposed = false;
  bool? _lastToolbarIsPlaying;
  bool _linuxProgressVisible = false;

  Future<void> initialize(
    PlaylistContentNotifier playlistNotifier,
    SettingsProvider settingsProvider,
  ) async {
    if (_initialized || _disposed) return;
    if (!Platform.isWindows && !Platform.isLinux) return;

    _playlistNotifier = playlistNotifier;
    _settingsProvider = settingsProvider;
    _initialized = true;

    if (Platform.isWindows) {
      _setupWindowsTaskbar();
    }

    try {
      await settingsProvider.initializationFuture;
    } catch (_) {}
    if (_disposed) return;

    _bindPlayerStreams();
    syncSettingsAndProgress();
  }

  void updateProviders(
    PlaylistContentNotifier playlistNotifier,
    SettingsProvider settingsProvider,
  ) {
    final playlistChanged = !identical(_playlistNotifier, playlistNotifier);
    _playlistNotifier = playlistNotifier;
    _settingsProvider = settingsProvider;

    if (!_initialized || _disposed) return;
    if (playlistChanged) {
      _cancelPlayerStreams();
      _bindPlayerStreams();
    }
    syncPlayingToolbar();
    syncSettingsAndProgress();
  }

  void _setupWindowsTaskbar() {
    try {
      final window = AppWindow.instance;
      if (window == null) return;
      window.title = kAppWindowTitle;

      if (!WindowTaskbar.isSupported()) return;
      final taskbar = window.taskbar;
      if (taskbar == null) return;
      _taskbar = taskbar;

      // C++ TaskbarState 按 HWND 进程级持久化；先清空可防止 Debug Hot Restart 重复累加按钮
      taskbar.clearThumbnailButtons();

      _prevIcon = ImageAsset.fromAsset('assets/images/icon/prev.png');
      _playIcon = ImageAsset.fromAsset('assets/images/icon/play.png');
      _pauseIcon = ImageAsset.fromAsset('assets/images/icon/pause.png');
      _nextIcon = ImageAsset.fromAsset('assets/images/icon/next.png');

      final isPlaying = _playlistNotifier?.isPlaying ?? false;
      _lastToolbarIsPlaying = isPlaying;

      final prevButton = TaskbarThumbnailButton.create(_prevIcon, '上一首');
      final playPauseButton = TaskbarThumbnailButton.create(
        isPlaying ? _pauseIcon : _playIcon,
        isPlaying ? '暂停' : '播放',
      );
      final nextButton = TaskbarThumbnailButton.create(_nextIcon, '下一首');

      if (prevButton != null) {
        _prevButton = prevButton;
        _prevButtonListenerId = prevButton.addListener((event) {
          if (event is TaskbarThumbnailButtonClickedEvent) {
            _playlistNotifier?.playPrevious();
          }
        });
        taskbar.addThumbnailButton(prevButton);
      }

      if (playPauseButton != null) {
        _playPauseButton = playPauseButton;
        _playPauseButtonListenerId = playPauseButton.addListener((event) {
          if (event is TaskbarThumbnailButtonClickedEvent) {
            final playlist = _playlistNotifier;
            if (playlist == null) return;
            if (playlist.isPlaying) {
              playlist.pause();
            } else {
              playlist.play();
            }
          }
        });
        taskbar.addThumbnailButton(playPauseButton);
      }

      if (nextButton != null) {
        _nextButton = nextButton;
        _nextButtonListenerId = nextButton.addListener((event) {
          if (event is TaskbarThumbnailButtonClickedEvent) {
            _playlistNotifier?.playNext();
          }
        });
        taskbar.addThumbnailButton(nextButton);
      }
    } catch (e) {
      _lastToolbarIsPlaying = null;
      debugPrint('初始化 Windows 任务栏失败: $e');
    }
  }

  void _bindPlayerStreams() {
    final playlist = _playlistNotifier;
    if (playlist == null) return;

    _positionSubscription = playlist.mediaPlayer.stream.position
        .throttleTime(const Duration(milliseconds: 500))
        .listen((position) {
          if (_disposed) return;
          final settings = _settingsProvider;
          final currentPlaylist = _playlistNotifier;
          if (settings == null ||
              currentPlaylist == null ||
              !settings.showTaskbarProgress) {
            return;
          }

          final fraction = computeProgressFraction(
            position,
            currentPlaylist.totalDuration,
          );
          if (fraction != null) {
            _applyProgressValue(fraction, isPlaying: currentPlaylist.isPlaying);
          }
        });

    _playingSubscription = playlist.mediaPlayer.stream.playing.listen((
      playing,
    ) {
      if (_disposed) return;
      final settings = _settingsProvider;
      final currentPlaylist = _playlistNotifier;
      if (settings == null ||
          currentPlaylist == null ||
          !settings.showTaskbarProgress) {
        _clearProgress();
        return;
      }

      final fraction = computeProgressFraction(
        currentPlaylist.currentPosition,
        currentPlaylist.totalDuration,
      );
      if (fraction == null) {
        _clearProgress();
        return;
      }

      if (Platform.isWindows) {
        try {
          _taskbar?.setProgressState(
            playing ? TaskbarProgressState.normal : TaskbarProgressState.paused,
          );
          _taskbar?.setProgressValue(fraction);
        } catch (_) {}
      } else if (Platform.isLinux) {
        // Linux com.canonical.Unity.LauncherEntry 不支持暂停态颜色，保持当前进度值显示
        _setLinuxProgress(fraction);
      }
    });

    _completedSubscription = playlist.mediaPlayer.stream.completed.listen((
      completed,
    ) {
      if (_disposed) return;
      final settings = _settingsProvider;
      if (settings == null || !settings.showTaskbarProgress) {
        _clearProgress();
        return;
      }

      if (!completed) return;
      if (Platform.isWindows) {
        try {
          _taskbar?.setProgressValue(0.0);
        } catch (_) {}
      } else if (Platform.isLinux) {
        _clearLinuxProgress();
      }
    });
  }

  void _cancelPlayerStreams() {
    _positionSubscription?.cancel();
    _positionSubscription = null;
    _playingSubscription?.cancel();
    _playingSubscription = null;
    _completedSubscription?.cancel();
    _completedSubscription = null;
  }

  // 仅在播放/暂停状态真正变化时原地更新中间缩略图按钮的图标与提示
  void syncPlayingToolbar() {
    if (!Platform.isWindows || !_initialized || _disposed) return;
    final button = _playPauseButton;
    final playlist = _playlistNotifier;
    if (button == null || playlist == null) return;

    final isPlaying = playlist.isPlaying;
    if (_lastToolbarIsPlaying == isPlaying) return;
    _lastToolbarIsPlaying = isPlaying;

    try {
      button.icon = isPlaying ? _pauseIcon : _playIcon;
      button.tooltip = isPlaying ? '暂停' : '播放';
    } catch (e) {
      _lastToolbarIsPlaying = null;
      debugPrint('更新任务栏缩略图按钮失败: $e');
    }
  }

  // 根据当前设置开关与播放状态同步任务栏进度显示
  void syncSettingsAndProgress() {
    if (!_initialized || _disposed) return;
    final settings = _settingsProvider;
    final playlist = _playlistNotifier;
    if (settings == null || playlist == null) return;

    if (!settings.showTaskbarProgress) {
      _clearProgress();
      return;
    }

    final fraction = computeProgressFraction(
      playlist.currentPosition,
      playlist.totalDuration,
    );
    if (fraction == null) {
      _clearProgress();
      return;
    }

    if (Platform.isWindows) {
      try {
        _taskbar?.setProgressState(
          playlist.isPlaying
              ? TaskbarProgressState.normal
              : TaskbarProgressState.paused,
        );
        _taskbar?.setProgressValue(fraction);
      } catch (_) {}
    } else if (Platform.isLinux) {
      _setLinuxProgress(fraction);
    }
  }

  void _applyProgressValue(double fraction, {required bool isPlaying}) {
    if (Platform.isWindows) {
      try {
        final taskbar = _taskbar;
        if (taskbar == null) return;
        if (taskbar.progressState == TaskbarProgressState.none) {
          taskbar.setProgressState(
            isPlaying
                ? TaskbarProgressState.normal
                : TaskbarProgressState.paused,
          );
        }
        taskbar.setProgressValue(fraction);
      } catch (_) {}
    } else if (Platform.isLinux) {
      _setLinuxProgress(fraction);
    }
  }

  void _clearProgress() {
    if (Platform.isWindows) {
      try {
        _taskbar?.setProgressState(TaskbarProgressState.none);
      } catch (_) {}
    } else if (Platform.isLinux) {
      _clearLinuxProgress();
    }
  }

  void _setLinuxProgress(double fraction) {
    try {
      Application.instance.setProgressBar(fraction);
      _linuxProgressVisible = true;
    } catch (_) {}
  }

  void _clearLinuxProgress() {
    if (!_linuxProgressVisible) return;
    _linuxProgressVisible = false;
    try {
      Application.instance.setProgressBar(-1.0);
    } catch (_) {}
  }

  @visibleForTesting
  static double? computeProgressFraction(Duration position, Duration total) {
    final totalMs = total.inMilliseconds;
    if (totalMs <= 0) return null;
    final raw = position.inMilliseconds / totalMs;
    if (!raw.isFinite) return null;
    return raw.clamp(0.0, 1.0);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelPlayerStreams();

    if (Platform.isWindows) {
      try {
        if (_prevButtonListenerId != null) {
          _prevButton?.removeListener(_prevButtonListenerId!);
        }
        if (_playPauseButtonListenerId != null) {
          _playPauseButton?.removeListener(_playPauseButtonListenerId!);
        }
        if (_nextButtonListenerId != null) {
          _nextButton?.removeListener(_nextButtonListenerId!);
        }
        _taskbar?.clearThumbnailButtons();
        _taskbar?.setProgressState(TaskbarProgressState.none);
      } catch (_) {}

      _prevButtonListenerId = null;
      _playPauseButtonListenerId = null;
      _nextButtonListenerId = null;

      _prevButton?.dispose();
      _prevButton = null;
      _playPauseButton?.dispose();
      _playPauseButton = null;
      _nextButton?.dispose();
      _nextButton = null;

      _prevIcon?.dispose();
      _prevIcon = null;
      _playIcon?.dispose();
      _playIcon = null;
      _pauseIcon?.dispose();
      _pauseIcon = null;
      _nextIcon?.dispose();
      _nextIcon = null;

      _taskbar?.dispose();
      _taskbar = null;
    } else if (Platform.isLinux) {
      _clearLinuxProgress();
    }
  }
}

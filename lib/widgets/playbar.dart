import 'package:material_ui/material_ui.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';
import '../page/playlist/playlist_content_notifier.dart';
import '../page/playlist/playlist_models.dart';
import 'volume_control_state.dart';
import '../page/song_detail_page.dart';
import 'balance_rate_control.dart';
import 'play_pause_button.dart';
import 'play_mode_button.dart';
import '../page/setting/settings_provider.dart';
import '../utils/duration_formatter.dart';
import '../utils/pixel_snap.dart';

class Playbar extends StatefulWidget {
  final bool disableTap;

  const Playbar({
    super.key,
    this.disableTap = false, // 默认不禁用点击
  });

  @override
  State<Playbar> createState() => _PlaybarState();
}

class _PlaybarState extends State<Playbar> {
  double _currentSliderValue = 0.0;
  bool _isDraggingSlider = false; // 判断用户是否正在拖动滑块
  int _dragSessionId = 0; // 用于追踪拖动会话，避免在连续拖动时提早结束拖动状态
  Player? _boundPlayer;
  Stream<Duration?>? _throttledPositionStream;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final player = context.read<PlaylistContentNotifier>().mediaPlayer;
    if (!identical(_boundPlayer, player)) {
      _boundPlayer = player;
      _throttledPositionStream = player.stream.position
          .throttleTime(const Duration(milliseconds: 200))
          .asBroadcastStream();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final hasCustomBackground = context.select<SettingsProvider, bool>(
      (s) => s.hasCustomBackgroundImage,
    );
    final playlistNotifier = context.read<PlaylistContentNotifier>();
    final Player player = playlistNotifier.mediaPlayer;
    final Stream<Duration?> positionStream =
        _throttledPositionStream ??
        player.stream.position.throttleTime(const Duration(milliseconds: 200));

    final Color onBarColor = colorScheme.onSurface;
    final Color accentColor = colorScheme.primary;

    // 获取屏幕宽度
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrowScreen = screenWidth < 700;

    final double playbarHeight = snapToDevicePixel(context, 70.0);

    return Container(
      height: playbarHeight,
      color: hasCustomBackground ? Colors.transparent : colorScheme.surface,
      padding: const EdgeInsets.symmetric(horizontal: 16.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          // 左侧区
          Expanded(
            flex: 3,
            child: Selector<PlaylistContentNotifier, Song?>(
              selector: (_, notifier) => notifier.currentSong,
              builder: (context, currentSong, _) {
                final showAlbumName = context.select<SettingsProvider, bool>(
                  (s) => s.showAlbumName,
                );

                return Row(
                  children: <Widget>[
                    // 专辑封面点击跳转歌曲详情页
                    FilledButton(
                      onPressed: (currentSong != null && !widget.disableTap)
                          ? () {
                              // 如果有歌曲在播放且点击未被禁用，则执行跳转
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (context) => const SongDetailPage(),
                                ),
                              );
                            }
                          : null,
                      style: ButtonStyle(
                        fixedSize: WidgetStateProperty.all(const Size(50, 50)),
                        backgroundColor: WidgetStateProperty.all(
                          colorScheme.surfaceContainerHighest,
                        ),
                        minimumSize: WidgetStateProperty.all(
                          const Size(50, 50),
                        ),
                        padding: WidgetStateProperty.all(
                          EdgeInsets.zero,
                        ), // 去除内边距
                        shape: WidgetStateProperty.all(
                          RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        elevation: WidgetStateProperty.all(4),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child:
                            (currentSong?.albumArt != null &&
                                currentSong!.albumArt!.isNotEmpty)
                            ? Image.memory(
                                currentSong.albumArt!,
                                fit: BoxFit.cover,
                                width: 50,
                                height: 50,
                                cacheWidth: 120,
                                gaplessPlayback: true,
                                errorBuilder: (context, error, stackTrace) {
                                  return Icon(
                                    Icons.music_note,
                                    color: onBarColor.withValues(alpha: 0.7),
                                    size: 30,
                                  );
                                },
                              )
                            : Icon(
                                Icons.music_note,
                                color: onBarColor.withValues(alpha: 0.7),
                                size: 30,
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    // 歌曲标题和艺术家
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Text(
                            currentSong?.title ?? '未知歌曲',
                            style: TextStyle(
                              color: onBarColor.withValues(alpha: 0.9),
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                          Text(
                            currentSong != null
                                ? showAlbumName
                                      ? '${currentSong.artist} - ${currentSong.album}'
                                      : currentSong.artist
                                : '未知歌手',
                            style: TextStyle(
                              color: onBarColor.withValues(alpha: 0.7),
                              fontSize: 13,
                            ),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),

          // 中间区
          Expanded(
            flex: 4,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                // 播放进度条
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 2.0,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 6.0,
                    ),
                    overlayShape: SliderComponentShape.noOverlay,
                    activeTrackColor: accentColor,
                    inactiveTrackColor: onBarColor.withValues(alpha: 0.7),
                    thumbColor: accentColor,
                    showValueIndicator: ShowValueIndicator.onDrag,
                  ),
                  child: StreamBuilder<Duration?>(
                    stream: positionStream,
                    initialData: player.state.position,
                    builder: (context, snapshot) {
                      final currentPosition = snapshot.data ?? Duration.zero;
                      final totalDuration = player.state.duration;
                      double sliderValue = 0.0;

                      if (_isDraggingSlider) {
                        sliderValue = _currentSliderValue;
                      } else {
                        sliderValue = totalDuration.inMilliseconds == 0
                            ? 0.0
                            : currentPosition.inMilliseconds /
                                  totalDuration.inMilliseconds;
                      }

                      return Slider(
                        value: sliderValue.clamp(0.0, 1.0),
                        min: 0.0,
                        max: 1.0,
                        label: _isDraggingSlider
                            ? formatDuration(
                                Duration(
                                  milliseconds:
                                      (totalDuration.inMilliseconds *
                                              sliderValue)
                                          .round(),
                                ),
                                forceHours: totalDuration.inHours > 0,
                              )
                            : null,
                        onChanged: (double newValue) {
                          // 用户拖动时，只更新内部状态
                          setState(() {
                            _isDraggingSlider = true;
                            _currentSliderValue = newValue;
                          });
                        },
                        onChangeStart: (double startValue) {
                          _dragSessionId++;
                          _isDraggingSlider = true; // 开始拖动
                        },
                        onChangeEnd: (double endValue) async {
                          final currentSessionId = _dragSessionId;

                          // 获取当前总时长，用于计算seek位置
                          final totalDuration = player.state.duration;

                          final seekPosition = Duration(
                            milliseconds:
                                (totalDuration.inMilliseconds * endValue)
                                    .round(),
                          );
                          player.seek(seekPosition); // 拖动结束后才实际 seek

                          // 等待一小段时间，让播放器状态流更新，避免进度条闪烁
                          await Future.delayed(
                            const Duration(milliseconds: 200),
                          );

                          // 拖动结束后，立即更新滑块到最终位置，即使定时器还未触发
                          if (mounted && _dragSessionId == currentSessionId) {
                            setState(() {
                              _isDraggingSlider = false; // 结束拖动
                              _currentSliderValue =
                                  totalDuration.inMilliseconds == 0
                                  ? 0.0
                                  : seekPosition.inMilliseconds /
                                        totalDuration.inMilliseconds;
                            });
                          }
                        },
                      );
                    },
                  ),
                ),
                // 播放控制按钮 (上一首、播放/暂停、下一首)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    // 上一首按钮
                    IconButton(
                      icon: Icon(
                        Icons.skip_previous,
                        color: onBarColor,
                        size: 28,
                      ),
                      onPressed: () => playlistNotifier.playPrevious(),
                    ),
                    // 播放/暂停按钮 (根据播放器状态动态更新)
                    StreamBuilder<bool>(
                      stream: player.stream.playing,
                      initialData: playlistNotifier.isPlaying,
                      builder: (context, snapshot) {
                        final isPlaying = snapshot.data ?? false;
                        return PlayPauseButton(
                          isPlaying: isPlaying,
                          color: accentColor,
                          onPressed: isPlaying
                              ? playlistNotifier.pause
                              : playlistNotifier.play,
                        );
                      },
                    ),
                    // 下一首按钮
                    IconButton(
                      icon: Icon(Icons.skip_next, color: onBarColor, size: 28),
                      onPressed: () => playlistNotifier.playNext(),
                    ),
                  ],
                ),
              ],
            ),
          ),
          // 右侧区
          Expanded(
            flex: 3,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                // 播放时间显示 (当前时间 / 总时长)
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: StreamBuilder<Duration?>(
                      stream: positionStream, // 复用节流后的位置流
                      initialData:
                          playlistNotifier.currentPosition, // 使用 Notifier 中的同步数据
                      builder: (context, positionSnapshot) {
                        final currentPosition =
                            positionSnapshot.data ?? Duration.zero;
                        return StreamBuilder<Duration?>(
                          stream: player.stream.duration, // 监听总时长
                          initialData:
                              playlistNotifier.totalDuration, // 使用 Notifier 中的同步数据
                          builder: (context, totalDurationSnapshot) {
                            final totalDuration =
                                totalDurationSnapshot.data ?? Duration.zero;
                            final showHours = totalDuration.inHours > 0;
                            return RepaintBoundary(
                              child: Text(
                                '${formatDuration(currentPosition, forceHours: showHours)} / ${formatDuration(totalDuration, forceHours: showHours)}',
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  color: onBarColor.withValues(alpha: 0.7),
                                  fontSize: 12,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // 随机播放/列表循环按钮 (根据 playMode 动态更新)
                if (!isNarrowScreen) ...[
                  // 播放模式
                  Selector<PlaylistContentNotifier, PlayMode>(
                    selector: (_, notifier) => notifier.playMode,
                    builder: (context, playMode, _) {
                      return PlayModeButton(
                        playMode: playMode,
                        color: onBarColor.withValues(alpha: 0.7),
                        activeColor: accentColor,
                        onPressed: playlistNotifier.togglePlayMode,
                      );
                    },
                  ),
                  // 音量控制
                  VolumeControl(player: player, iconColor: onBarColor),
                  // // 平衡速率控制
                  BalanceRateControl(player: player, iconColor: onBarColor),
                  // 播放列表
                  IconButton(
                    style: const ButtonStyle(
                      mouseCursor: WidgetStatePropertyAll(
                        SystemMouseCursors.click,
                      ),
                    ),
                    icon: Icon(
                      Icons.lyrics_outlined,
                      color: onBarColor.withValues(alpha: 0.7),
                    ),
                    iconSize: 23,
                    tooltip: '播放列表',
                    padding: const EdgeInsets.only(top: 1.5),
                    onPressed: () {
                      // 打开右侧抽屉
                      Scaffold.of(context).openEndDrawer();
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

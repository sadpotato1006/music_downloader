part of '../main.dart';

class MiniPlayer extends StatefulWidget {
  const MiniPlayer({
    super.key,
    required this.controller,
    required this.isDesktop,
  });

  final AppController controller;
  final bool isDesktop;

  @override
  State<MiniPlayer> createState() => _MiniPlayerState();
}

class _MiniPlayerState extends State<MiniPlayer> {
  String? _lyricSource;
  List<LyricLine> _lines = const [];
  int _highlightedIndex = -1;

  @override
  void initState() {
    super.initState();
    widget.controller.player.positionListenable.addListener(_onPositionChanged);
    _updateLyricState();
  }

  @override
  void didUpdateWidget(MiniPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.player.positionListenable.removeListener(
        _onPositionChanged,
      );
      widget.controller.player.positionListenable.addListener(
        _onPositionChanged,
      );
    }
    // The parent rebuilds on song, metadata and playback state changes.
    _updateLyricState();
  }

  void _updateLyricState() {
    final source = widget.controller.currentItem?.lyrics;
    if (source != _lyricSource) {
      _lyricSource = source;
      _lines = parseLyricLines(source);
    }
    _highlightedIndex = _currentLyricIndex(
      _lines,
      widget.controller.player.position,
    );
  }

  void _onPositionChanged() {
    final index = _currentLyricIndex(_lines, widget.controller.player.position);
    if (index != _highlightedIndex) {
      setState(() => _highlightedIndex = index);
    }
  }

  @override
  void dispose() {
    widget.controller.player.positionListenable.removeListener(
      _onPositionChanged,
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final isDesktop = widget.isDesktop;
    final item = controller.currentItem;
    if (isDesktop) {
      return RepaintBoundary(
        key: const ValueKey('mini-player-surface'),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: themeSurface(context),
            border: Border(top: BorderSide(color: themeLine(context))),
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
              child: SizedBox(
                height: MediaQuery.textScalerOf(context).scale(64),
                child: RepaintBoundary(
                  child: _DesktopMiniPlayerContent(
                    controller: controller,
                    item: item,
                    lyricLines: _lines,
                    currentLyricIndex: _highlightedIndex,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
        child: ThemeSurface(
          key: const ValueKey('mini-player-surface'),
          isolateContent: true,
          radius: 24,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: SizedBox(
            height: MediaQuery.textScalerOf(context).scale(58),
            child: _MobileMiniPlayerContent(
              controller: controller,
              item: item,
              lyricLines: _lines,
              currentLyricIndex: _highlightedIndex,
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopMiniPlayerContent extends StatelessWidget {
  const _DesktopMiniPlayerContent({
    required this.controller,
    required this.item,
    required this.lyricLines,
    required this.currentLyricIndex,
  });

  final AppController controller;
  final PlayerItem? item;
  final List<LyricLine> lyricLines;
  final int currentLyricIndex;

  @override
  Widget build(BuildContext context) {
    final lyricText = _currentLyricText(lyricLines, currentLyricIndex);
    final singleLoop = controller.isSingleLoopMode;
    return Row(
      children: [
        Expanded(
          flex: 3,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: item == null
                ? null
                : () => _showLyricsSheet(context, controller),
            child: Row(
              children: [
                _TrackArtwork(
                  coverUrl: item?.coverUrl,
                  coverFilePath: item?.coverFilePath,
                  icon: Icons.graphic_eq,
                  size: 48,
                  borderRadius: 10,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _TrackText(
                    title: item?.title ?? '未播放',
                    subtitle:
                        controller.playbackStatusText ??
                        lyricText ??
                        item?.artist ??
                        '青听',
                    tertiary: item?.album.trim().isEmpty ?? true
                        ? null
                        : item?.album.trim(),
                    titleSize: 14,
                    subtitleSize: 12,
                    tertiarySize: 11,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          flex: 4,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _IconAction(
                    tooltip: singleLoop ? '关闭单曲循环' : '开启单曲循环',
                    icon: singleLoop ? Icons.repeat_one : Icons.repeat,
                    size: 32,
                    iconSize: 18,
                    shrinkWrap: true,
                    selected: singleLoop,
                    onPressed: controller.toggleSingleLoopMode,
                  ),
                  const SizedBox(width: 4),
                  _IconAction(
                    tooltip: '上一首',
                    icon: Icons.skip_previous,
                    size: 32,
                    iconSize: 20,
                    shrinkWrap: true,
                    onPressed: controller.queue.isEmpty
                        ? null
                        : () => unawaited(controller.playPrevious()),
                  ),
                  _PlayButton(controller: controller, compact: true, size: 36),
                  _IconAction(
                    tooltip: '下一首',
                    icon: Icons.skip_next,
                    size: 32,
                    iconSize: 20,
                    shrinkWrap: true,
                    onPressed: controller.queue.isEmpty
                        ? null
                        : () => unawaited(controller.playNext()),
                  ),
                  const SizedBox(width: 4),
                  _IconAction(
                    tooltip: '随机播放',
                    icon: Icons.shuffle,
                    size: 32,
                    iconSize: 18,
                    shrinkWrap: true,
                    selected: controller.shuffleEnabled,
                    onPressed: controller.queue.length < 2
                        ? null
                        : controller.toggleShuffleMode,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              _DesktopMiniProgress(controller: controller),
            ],
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          flex: 3,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              _DesktopVolumeControl(controller: controller),
              const SizedBox(width: 8),
              _IconAction(
                tooltip: '播放队列',
                icon: Icons.queue_music,
                size: 34,
                iconSize: 20,
                shrinkWrap: true,
                selected: controller.queue.isNotEmpty,
                onPressed: () => _showQueueSheet(context, controller),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DesktopMiniProgress extends StatefulWidget {
  const _DesktopMiniProgress({required this.controller});

  final AppController controller;

  @override
  State<_DesktopMiniProgress> createState() => _DesktopMiniProgressState();
}

class _DesktopMiniProgressState extends State<_DesktopMiniProgress> {
  double? _previewMs;
  double? _pendingMs;
  int _seekGeneration = 0;
  Timer? _seekTimer;
  PlayerItem? _dragItem;

  @override
  void initState() {
    super.initState();
    widget.controller.player.positionListenable.addListener(_confirmSeek);
  }

  @override
  void didUpdateWidget(_DesktopMiniProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.player.positionListenable.removeListener(
        _confirmSeek,
      );
      widget.controller.player.positionListenable.addListener(_confirmSeek);
      _seekGeneration++;
      _seekTimer?.cancel();
      _previewMs = _pendingMs = null;
    }
  }

  @override
  void dispose() {
    _seekTimer?.cancel();
    widget.controller.player.positionListenable.removeListener(_confirmSeek);
    super.dispose();
  }

  void _clearPreview() {
    _seekTimer?.cancel();
    if (mounted) setState(() => _previewMs = _pendingMs = null);
  }

  void _confirmSeek() {
    if (_pendingMs != null &&
        (widget.controller.player.position.inMilliseconds - _pendingMs!).abs() <
            1000) {
      _clearPreview();
    }
  }

  Future<void> _finishSeek(double value) async {
    if (!mounted) return;
    final controller = widget.controller;
    final current = controller.currentItem;
    final generation = ++_seekGeneration;
    if (current == null ||
        current.id != _dragItem?.id ||
        current.uri != _dragItem?.uri) {
      setState(() => _previewMs = null);
      return;
    }
    _pendingMs = value;
    _seekTimer?.cancel();
    _seekTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && generation == _seekGeneration) _clearPreview();
    });
    try {
      await controller.seekTo(Duration(milliseconds: value.round()));
      if (mounted && generation == _seekGeneration) {
        _confirmSeek();
      }
    } catch (_) {
      if (mounted && generation == _seekGeneration) {
        _clearPreview();
        controller.showGlobalMessage('跳转失败，请重试');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ValueListenableBuilder<Duration>(
      valueListenable: controller.player.positionListenable,
      builder: (context, position, _) {
        final maximum = controller.maximumSeekPosition.inMilliseconds;
        final maxMs = (maximum <= 0 ? 1 : maximum).toDouble();
        final displayedMs = (_previewMs ?? position.inMilliseconds.toDouble())
            .clamp(0.0, maxMs);
        final canSeek = controller.currentItem != null && maximum > 0;
        return SizedBox(
          height: MediaQuery.textScalerOf(context).scale(20),
          child: Row(
            children: [
              Text(
                _formatDuration(Duration(milliseconds: displayedMs.round())),
                style: TextStyle(
                  fontSize: 10.5,
                  color: themeMuted(context),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 5,
                      disabledThumbRadius: 0,
                    ),
                    overlayShape: const RoundSliderOverlayShape(
                      overlayRadius: 10,
                    ),
                  ),
                  child: Slider(
                    key: const ValueKey('desktop-mini-progress'),
                    value: displayedMs,
                    min: 0,
                    max: maxMs,
                    onChangeStart: (_) {
                      _seekGeneration++;
                      _seekTimer?.cancel();
                      _pendingMs = null;
                      _dragItem = controller.currentItem;
                    },
                    onChangeEnd: _finishSeek,
                    onChanged: canSeek
                        ? (value) => setState(() => _previewMs = value)
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _formatDuration(controller.player.duration),
                style: TextStyle(
                  fontSize: 10.5,
                  color: themeMuted(context),
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DesktopVolumeControl extends StatelessWidget {
  const _DesktopVolumeControl({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return SelectedBuilder(
      listenable: controller.preferences,
      select: () => controller.settings?.volume ?? 100.0,
      builder: (context, _) {
        final volume = (controller.settings?.volume ?? 100.0).clamp(0.0, 100.0);
        final icon = volume <= 0
            ? Icons.volume_off_outlined
            : volume < 50
            ? Icons.volume_down_outlined
            : Icons.volume_up_outlined;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _IconAction(
              key: const ValueKey('desktop-volume-mute'),
              tooltip: volume <= 0 ? '取消静音 (Ctrl+M)' : '静音 (Ctrl+M)',
              icon: icon,
              size: 34,
              iconSize: 20,
              shrinkWrap: true,
              onPressed: () => unawaited(controller.toggleMute()),
            ),
            SizedBox(
              width: 84,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 5,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 10,
                  ),
                ),
                child: Slider(
                  key: const ValueKey('desktop-volume-slider'),
                  value: volume,
                  min: 0,
                  max: 100,
                  onChanged: (value) => unawaited(controller.setVolume(value)),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _MobileMiniPlayerContent extends StatelessWidget {
  const _MobileMiniPlayerContent({
    required this.controller,
    required this.item,
    required this.lyricLines,
    required this.currentLyricIndex,
  });

  final AppController controller;
  final PlayerItem? item;
  final List<LyricLine> lyricLines;
  final int currentLyricIndex;

  @override
  Widget build(BuildContext context) {
    final lyricText = _currentLyricText(lyricLines, currentLyricIndex);
    return Row(
      children: [
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: item == null
                ? null
                : () => _showLyricsSheet(context, controller),
            child: Row(
              children: [
                _TrackArtwork(
                  coverUrl: item?.coverUrl,
                  coverFilePath: item?.coverFilePath,
                  icon: Icons.graphic_eq,
                  size: 46,
                  borderRadius: 14,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _TrackText(
                    title: item?.title ?? '未播放',
                    subtitle:
                        controller.playbackStatusText ??
                        lyricText ??
                        item?.artist ??
                        '青听',
                    tertiary: item?.album.trim().isEmpty ?? true
                        ? null
                        : item?.album.trim(),
                  ),
                ),
              ],
            ),
          ),
        ),
        _PlaybackControls(controller: controller, compact: true),
      ],
    );
  }
}

class _PlaybackControls extends StatelessWidget {
  const _PlaybackControls({required this.controller, required this.compact});

  final AppController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final buttonSize = compact ? 34.0 : 36.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (!compact)
          _IconAction(
            tooltip: '上一首',
            icon: Icons.skip_previous,
            size: buttonSize,
            onPressed: controller.queue.isEmpty
                ? null
                : () => unawaited(controller.playPrevious()),
          ),
        _PlayButton(controller: controller, compact: compact),
        if (!compact)
          _IconAction(
            tooltip: '下一首',
            icon: Icons.skip_next,
            size: buttonSize,
            onPressed: controller.queue.isEmpty
                ? null
                : () => unawaited(controller.playNext()),
          ),
        _IconAction(
          tooltip: '播放队列',
          icon: Icons.queue_music,
          size: buttonSize,
          selected: controller.queue.isNotEmpty,
          onPressed: () => _showQueueSheet(context, controller),
        ),
      ],
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({
    required this.controller,
    this.compact = false,
    this.size,
  });

  final AppController controller;
  final bool compact;
  final double? size;

  @override
  Widget build(BuildContext context) {
    final enabled = controller.currentItem != null;
    final buttonSize = size ?? (compact ? 42.0 : 48.0);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 6),
      child: SizedBox.square(
        dimension: buttonSize,
        child: IconButton.filled(
          padding: EdgeInsets.zero,
          style: size != null
              ? IconButton.styleFrom(
                  minimumSize: Size(buttonSize, buttonSize),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                )
              : null,
          tooltip: controller.currentPlaybackHealth.error != null
              ? '重试播放'
              : controller.player.isPlaying
              ? '暂停'
              : '播放',
          onPressed: enabled ? controller.togglePlayPause : null,
          icon: Icon(
            controller.currentPlaybackHealth.error != null
                ? Icons.refresh
                : controller.player.isPlaying
                ? Icons.pause
                : Icons.play_arrow,
            size: buttonSize <= 38 ? 20 : (compact ? 22 : 24),
          ),
        ),
      ),
    );
  }
}


part of '../main.dart';

void _showLyricsSheet(BuildContext context, AppController controller) {
  if (MediaQuery.sizeOf(context).width >= 820) {
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭歌词页',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (context, _, _) => Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: _LyricsSheet(controller: controller),
      ),
      transitionBuilder: (context, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.04),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          ),
        );
      },
    );
    return;
  }
  showModalBottomSheet<void>(
    context: context,
    useSafeArea: false,
    isScrollControlled: true,
    backgroundColor: themeSurface(context),
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height),
    builder: (context) => _LyricsSheet(controller: controller),
  );
}

class _LyricsSheet extends StatefulWidget {
  const _LyricsSheet({required this.controller});

  final AppController controller;

  @override
  State<_LyricsSheet> createState() => _LyricsSheetState();
}

class _LyricsSheetState extends State<_LyricsSheet> {
  Object? _lastView;
  Object get _view => widget.controller.playbackViewState;

  static const _lyricsMinListPadding = 84.0;
  static const _estimatedLyricLineExtent = 58.0;

  final ScrollController scrollController = ScrollController();
  final Map<int, GlobalKey> _lyricLineKeys = {};
  List<LyricLine> _lines = const [];
  int _highlightedIndex = -1;
  bool _scrollScheduled = false;
  bool _followingLyrics = true;
  (String, String)? _lyricItemKey;
  int lastScrolledIndex = -1;
  String? lastScrolledItemId;
  double _lyricsVerticalPadding = _lyricsMinListPadding;

  @override
  void initState() {
    super.initState();
    _lastView = _view;
    widget.controller.addListener(_handleControllerChanged);
    widget.controller.player.positionListenable.addListener(
      _handlePlayerPositionChanged,
    );
    _updateLyricState();
    _scheduleScroll();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleControllerChanged);
    widget.controller.player.positionListenable.removeListener(
      _handlePlayerPositionChanged,
    );
    scrollController.dispose();
    super.dispose();
  }

  void _handleControllerChanged() {
    final view = _view;
    if (view == _lastView) return;
    _lastView = view;
    if (!mounted) {
      return;
    }
    setState(_updateLyricState);
    _scheduleScroll();
  }

  void _updateLyricState() {
    final item = widget.controller.currentItem;
    final key = item == null ? null : (item.id, item.uri);
    if (key != _lyricItemKey) {
      _lyricItemKey = key;
      _followingLyrics = true;
      lastScrolledIndex = -1;
    }
    final lines = parseLyricLines(widget.controller.currentItem?.lyrics);
    if (!identical(lines, _lines)) {
      _lines = lines;
      _lyricLineKeys.clear();
      lastScrolledIndex = -1;
    }
    _highlightedIndex = _currentLyricIndex(
      _lines,
      widget.controller.player.position,
    );
  }

  void _handlePlayerPositionChanged() {
    if (!mounted) {
      return;
    }
    final index = _currentLyricIndex(_lines, widget.controller.player.position);
    if (index == _highlightedIndex) return;
    setState(() => _highlightedIndex = index);
    _scheduleScroll();
  }

  void _scheduleScroll() {
    if (_scrollScheduled || !_followingLyrics) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !_followingLyrics || !scrollController.hasClients) {
        return;
      }
      final item = widget.controller.currentItem;
      if (item?.id != lastScrolledItemId) {
        lastScrolledItemId = item?.id;
        lastScrolledIndex = -1;
      }
      final currentIndex = _highlightedIndex;
      if (currentIndex < 0 || currentIndex == lastScrolledIndex) {
        return;
      }
      final itemKey = _lyricItemKey;
      final lineContext = _lyricLineKeys[currentIndex]?.currentContext;
      if (lineContext == null || !lineContext.mounted) {
        final estimatedTarget =
            _lyricsVerticalPadding +
            currentIndex * _estimatedLyricLineExtent -
            scrollController.position.viewportDimension / 2;
        scrollController.jumpTo(
          estimatedTarget
              .clamp(0.0, scrollController.position.maxScrollExtent)
              .toDouble(),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !_followingLyrics ||
              _lyricItemKey != itemKey ||
              _highlightedIndex != currentIndex) {
            return;
          }
          final builtContext = _lyricLineKeys[currentIndex]?.currentContext;
          lastScrolledIndex = currentIndex;
          if (builtContext == null || !builtContext.mounted) {
            return;
          }
          Scrollable.ensureVisible(
            builtContext,
            alignment: 0.5,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
          );
        });
        return;
      }
      lastScrolledIndex = currentIndex;
      Scrollable.ensureVisible(
        lineContext,
        alignment: 0.5,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
      );
    });
  }

  bool _handleLyricsScroll(ScrollNotification notification) {
    final manual =
        notification is ScrollStartNotification &&
            notification.dragDetails != null ||
        notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle;
    if (notification.depth == 0 && manual && _followingLyrics) {
      setState(() => _followingLyrics = false);
    }
    return false;
  }

  void _resumeLyricsFollowing() {
    setState(() {
      _followingLyrics = true;
      lastScrolledIndex = -1;
    });
    _scheduleScroll();
  }

  Widget _buildLyricsList(
    BuildContext context, {
    required bool isDesktop,
    required PlayerItem? item,
    required List<LyricLine> lines,
    required int currentIndex,
    required Duration duration,
  }) {
    if (lines.isEmpty) {
      return const EmptyState(icon: Icons.lyrics, text: '这首歌没有内嵌歌词');
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final verticalPadding = (constraints.maxHeight / 2 - 32)
            .clamp(_lyricsMinListPadding, 260.0)
            .toDouble();
        _lyricsVerticalPadding = verticalPadding;
        return NotificationListener<ScrollNotification>(
          onNotification: _handleLyricsScroll,
          child: ListView.builder(
            key: const ValueKey('lyrics-list'),
            controller: scrollController,
            padding: EdgeInsets.symmetric(
              vertical: verticalPadding,
              horizontal: isDesktop ? 8 : 0,
            ),
            itemCount: lines.length,
            itemBuilder: (context, index) {
              final active = index == currentIndex;
              return InkWell(
                key: _lyricLineKeys.putIfAbsent(index, GlobalKey.new),
                borderRadius: BorderRadius.circular(12),
                onTap: !isLyricTimestampSeekable(lines[index].time, duration)
                    ? null
                    : () => widget.controller.seekToLyricLine(
                        item!,
                        lines[index].time,
                      ),
                child: AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 160),
                  style: TextStyle(
                    color: active ? themeAccent(context) : themeMuted(context),
                    fontSize: isDesktop ? (active ? 22 : 17) : 16,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                    height: isDesktop ? 1.55 : 1.45,
                  ),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: isDesktop ? 10 : 8,
                      horizontal: isDesktop ? 14 : 8,
                    ),
                    child: Text(
                      lines[index].text,
                      textAlign: isDesktop ? TextAlign.left : TextAlign.center,
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildDesktopLayout(
    BuildContext context, {
    required PlayerItem? item,
    required List<LyricLine> lines,
    required int currentIndex,
    required Duration duration,
    required String? album,
  }) {
    final artist = item?.artist.trim().isEmpty ?? true
        ? '青听'
        : item!.artist.trim();
    final metaLine = album == null || album.isEmpty
        ? artist
        : '$artist  ·  $album';
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 6),
            child: Row(
              children: [
                IconButton(
                  tooltip: '返回',
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(Icons.keyboard_arrow_down),
                ),
                const SizedBox(width: 8),
                Text(
                  '正在播放',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: themeMuted(context),
                  ),
                ),
                const Spacer(),
                if (item != null)
                  IconButton(
                    tooltip: '歌曲信息',
                    onPressed: () => _showTrackInfoSheet(context, item),
                    icon: const Icon(Icons.info_outline),
                  ),
                IconButton(
                  tooltip: '播放队列',
                  onPressed: () => _showQueueSheet(context, widget.controller),
                  icon: const Icon(Icons.queue_music),
                ),
              ],
            ),
          ),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1120),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(40, 8, 40, 28),
                  child: LayoutBuilder(
                    builder: (context, bodyConstraints) {
                      final artworkSize = (bodyConstraints.maxHeight * 0.42)
                          .clamp(180.0, 288.0)
                          .toDouble();
                      return Row(
                        children: [
                          Expanded(
                            flex: 5,
                            child: Center(
                              child: SingleChildScrollView(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 360,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      DecoratedBox(
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            20,
                                          ),
                                          border: Border.all(
                                            color: themeLine(context),
                                          ),
                                        ),
                                        child: _TrackArtwork(
                                          coverUrl: item?.coverUrl,
                                          coverFilePath: item?.coverFilePath,
                                          icon: Icons.graphic_eq,
                                          size: artworkSize,
                                          borderRadius: 20,
                                        ),
                                      ),
                                      const SizedBox(height: 22),
                                      Text(
                                        item?.title ?? '未播放',
                                        textAlign: TextAlign.center,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 22,
                                          fontWeight: FontWeight.w700,
                                          color: themeInk(context),
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        metaLine,
                                        textAlign: TextAlign.center,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          color: themeMuted(context),
                                        ),
                                      ),
                                      if (widget.controller.playbackStatusText !=
                                          null) ...[
                                        const SizedBox(height: 12),
                                        _PlaybackStatusNotice(
                                          controller: widget.controller,
                                        ),
                                      ],
                                      const SizedBox(height: 20),
                                      _LyricsProgress(
                                        key: ValueKey((item?.id, item?.uri)),
                                        controller: widget.controller,
                                      ),
                                      const SizedBox(height: 8),
                                      _LyricsPlaybackControls(
                                        controller: widget.controller,
                                        isDesktop: true,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 48),
                          Expanded(
                            flex: 6,
                            child: Column(
                              children: [
                                Expanded(
                                  child: _buildLyricsList(
                                    context,
                                    isDesktop: true,
                                    item: item,
                                    lines: lines,
                                    currentIndex: currentIndex,
                                    duration: duration,
                                  ),
                                ),
                                if (!_followingLyrics &&
                                    lines.isNotEmpty &&
                                    lines.first.time != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 8),
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                        onPressed: _resumeLyricsFollowing,
                                        icon: const Icon(
                                          Icons.my_location,
                                          size: 18,
                                        ),
                                        label: const Text('回到当前歌词'),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.controller.currentItem;
    final lines = _lines;
    final currentIndex = _highlightedIndex;
    final duration = widget.controller.player.duration;
    final album = item?.album.trim();

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 820) {
          return _buildDesktopLayout(
            context,
            item: item,
            lines: lines,
            currentIndex: currentIndex,
            duration: duration,
            album: album,
          );
        }
        return SizedBox(
          height: MediaQuery.sizeOf(context).height,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
              child: Column(
                children: [
                  Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: themeLine(context),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      IconButton(
                        tooltip: '返回',
                        onPressed: () => Navigator.maybePop(context),
                        icon: const Icon(Icons.keyboard_arrow_down),
                      ),
                      const Expanded(
                        child: Text(
                          '歌词',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: 48),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      _TrackArtwork(
                        coverUrl: item?.coverUrl,
                        coverFilePath: item?.coverFilePath,
                        icon: Icons.graphic_eq,
                        size: 64,
                        borderRadius: 16,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _TrackText(
                          title: item?.title ?? '未播放',
                          subtitle: item?.artist.trim().isEmpty ?? true
                              ? '青听'
                              : item!.artist.trim(),
                          tertiary: album == null || album.isEmpty
                              ? null
                              : album,
                          titleWeight: FontWeight.w600,
                          titleSize: 18,
                          subtitleSize: 13,
                          tertiarySize: 12,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (widget.controller.playbackStatusText != null)
                    _PlaybackStatusNotice(controller: widget.controller),
                  Expanded(
                    child: _buildLyricsList(
                      context,
                      isDesktop: false,
                      item: item,
                      lines: lines,
                      currentIndex: currentIndex,
                      duration: duration,
                    ),
                  ),
                  if (!_followingLyrics &&
                      lines.isNotEmpty &&
                      lines.first.time != null)
                    TextButton.icon(
                      onPressed: _resumeLyricsFollowing,
                      icon: const Icon(Icons.my_location, size: 18),
                      label: const Text('回到当前歌词'),
                    ),
                  const SizedBox(height: 8),
                  _LyricsProgress(
                    key: ValueKey((item?.id, item?.uri)),
                    controller: widget.controller,
                  ),
                  const SizedBox(height: 8),
                  _LyricsPlaybackControls(controller: widget.controller),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PlaybackStatusNotice extends StatelessWidget {
  const _PlaybackStatusNotice({required this.controller});
  final AppController controller;
  @override
  Widget build(BuildContext context) {
    final error = controller.currentPlaybackHealth.error;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(
            error == null ? Icons.hourglass_top : Icons.error_outline,
            size: 18,
            color: themeAccent(context),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              error == null ? '正在缓冲…' : '播放中断：$error',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (error != null)
            TextButton(
              onPressed: controller.retryCurrentPlayback,
              child: const Text('重试播放'),
            ),
        ],
      ),
    );
  }
}

class _LyricsProgress extends StatefulWidget {
  const _LyricsProgress({super.key, required this.controller});

  final AppController controller;

  @override
  State<_LyricsProgress> createState() => _LyricsProgressState();
}

class _LyricsProgressState extends State<_LyricsProgress> {
  double? _previewMs;
  double? _pendingMs;
  Timer? _seekTimer;
  PlayerItem? _dragItem;
  int _seekGeneration = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.player.positionListenable.addListener(_confirmSeek);
  }

  @override
  void didUpdateWidget(_LyricsProgress oldWidget) {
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
    setState(() => _previewMs = _pendingMs = null);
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
    // Native players may acknowledge the seek before publishing its position.
    // Keep the preview until that position arrives, with a bounded fallback.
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
      builder: (context, position, child) {
        final maximum = controller.maximumSeekPosition.inMilliseconds;
        final maxMs = (maximum <= 0 ? 1 : maximum).toDouble();
        final displayedMs = (_previewMs ?? position.inMilliseconds.toDouble())
            .clamp(0.0, maxMs);
        return Row(
          children: [
            SizedBox(
              width: 42,
              child: Text(
                _formatDuration(Duration(milliseconds: displayedMs.round())),
                style: TextStyle(fontSize: 12, color: themeMuted(context)),
              ),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 6,
                    disabledThumbRadius: 6,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 14,
                  ),
                ),
                child: Slider(
                  key: const ValueKey('lyrics-progress'),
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
                  onChanged: controller.currentItem == null || maximum <= 0
                      ? null
                      : (value) => setState(() => _previewMs = value),
                ),
              ),
            ),
            SizedBox(
              width: 42,
              child: Text(
                _formatDuration(controller.player.duration),
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 12, color: themeMuted(context)),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _LyricsPlaybackControls extends StatelessWidget {
  const _LyricsPlaybackControls({
    required this.controller,
    this.isDesktop = false,
  });

  final AppController controller;
  final bool isDesktop;

  @override
  Widget build(BuildContext context) {
    final item = controller.currentItem;
    final singleLoop = controller.isSingleLoopMode;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _LyricsRoundButton(
          tooltip: singleLoop ? '关闭单曲循环' : '开启单曲循环',
          icon: singleLoop ? Icons.repeat_one : Icons.repeat,
          selected: singleLoop,
          onPressed: controller.toggleSingleLoopMode,
        ),
        _LyricsRoundButton(
          tooltip: '上一首',
          icon: Icons.skip_previous,
          onPressed: controller.queue.isEmpty ? null : controller.playPrevious,
        ),
        _LyricsMainPlayButton(controller: controller),
        _LyricsRoundButton(
          tooltip: '下一首',
          icon: Icons.skip_next,
          onPressed: controller.queue.isEmpty ? null : controller.playNext,
        ),
        if (isDesktop)
          _LyricsRoundButton(
            tooltip: '随机播放',
            icon: Icons.shuffle,
            selected: controller.shuffleEnabled,
            onPressed: controller.queue.length < 2
                ? null
                : controller.toggleShuffleMode,
          )
        else
          _LyricsRoundButton(
            tooltip: '歌曲信息',
            icon: Icons.more_horiz,
            onPressed: item == null
                ? null
                : () => _showTrackInfoSheet(context, item),
          ),
      ],
    );
  }
}

class _LyricsRoundButton extends StatelessWidget {
  const _LyricsRoundButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.selected = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 44,
      child: IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          backgroundColor: selected
              ? themeAccent(context).withValues(alpha: 0.18)
              : null,
          foregroundColor: selected ? themeAccent(context) : themeInk(context),
        ),
        icon: Icon(icon),
      ),
    );
  }
}

class _LyricsMainPlayButton extends StatelessWidget {
  const _LyricsMainPlayButton({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final enabled = controller.currentItem != null;
    return SizedBox.square(
      dimension: 52,
      child: IconButton.filled(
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
          size: 26,
        ),
      ),
    );
  }
}


void _showTrackInfoSheet(BuildContext context, PlayerItem item) {
  final album = item.album.trim();
  final path = item.localPath?.trim();
  final source = path == null || path.isEmpty ? item.uri : path;
  final rows = [
    _TrackInfoRow(label: '歌名', value: item.title),
    _TrackInfoRow(
      label: '歌手',
      value: item.artist.trim().isEmpty ? '未知歌手' : item.artist,
    ),
    _TrackInfoRow(label: '专辑', value: album.isEmpty ? '未知专辑' : album),
    _TrackInfoRow(label: '来源', value: source),
  ];
  if (MediaQuery.sizeOf(context).width >= 820) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('歌曲信息'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: rows,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    return;
  }
  showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    backgroundColor: themeSurface(context),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (context) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: themeLine(context),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              '歌曲信息',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 16),
            ...rows,
          ],
        ),
      );
    },
  );
}

class _TrackInfoRow extends StatelessWidget {
  const _TrackInfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 46,
            child: Text(
              label,
              style: TextStyle(color: themeMuted(context), fontSize: 13),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: TextStyle(fontSize: 14.5, color: themeInk(context)),
            ),
          ),
        ],
      ),
    );
  }
}


part of '../main.dart';

void _showQueueSheet(BuildContext context, AppController controller) {
  final isDesktop = MediaQuery.sizeOf(context).width >= 820;
  if (isDesktop) {
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭播放队列',
      barrierColor: Colors.black.withValues(alpha: 0.36),
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (dialogContext, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: themeSurface(dialogContext),
          elevation: 16,
          child: SizedBox(
            width: 390,
            height: double.infinity,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: themeLine(dialogContext)),
                ),
              ),
              child: SafeArea(
                child: _QueueSheet(
                  controller: controller,
                  desktopDrawer: true,
                ),
              ),
            ),
          ),
        ),
      ),
      transitionBuilder: (_, animation, _, child) => SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        ),
        child: child,
      ),
    );
    return;
  }
  showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    backgroundColor: themeSurface(context),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (context) => _QueueSheet(controller: controller),
  );
}


class _QueueSheet extends StatefulWidget {
  const _QueueSheet({required this.controller, this.desktopDrawer = false});

  final AppController controller;
  final bool desktopDrawer;

  @override
  State<_QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<_QueueSheet> {
  Object? _lastView;
  Object get _view => (
    widget.controller.queue,
    widget.controller.currentQueueIndex,
    widget.controller.shuffleEnabled,
  );

  double get _itemExtent => widget.desktopDrawer ? 68.0 : 80.0;

  final ScrollController queueScrollController = ScrollController();
  int? _lastCenteredQueueIndex;

  @override
  void initState() {
    super.initState();
    _lastView = _view;
    widget.controller.addListener(_handleChanged);
    _scheduleCurrentQueueScroll(force: true);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleChanged);
    queueScrollController.dispose();
    super.dispose();
  }

  void _handleChanged() {
    final view = _view;
    if (view == _lastView) return;
    _lastView = view;
    if (mounted) {
      setState(() {});
      _scheduleCurrentQueueScroll();
    }
  }

  void _scheduleCurrentQueueScroll({bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !queueScrollController.hasClients) {
        return;
      }
      final index = widget.controller.currentQueueIndex;
      final queueLength = widget.controller.queue.length;
      if (index < 0 || index >= queueLength) {
        return;
      }
      if (!force && _lastCenteredQueueIndex == index) {
        return;
      }
      _lastCenteredQueueIndex = index;

      final position = queueScrollController.position;
      final rawTarget =
          index * _itemExtent +
          _itemExtent / 2 -
          position.viewportDimension / 2;
      final target = rawTarget.clamp(0.0, position.maxScrollExtent).toDouble();
      if ((position.pixels - target).abs() < 2) {
        return;
      }
      queueScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final queue = controller.queue;
    final isDrawer = widget.desktopDrawer;
    final content = Padding(
      padding: isDrawer
          ? const EdgeInsets.fromLTRB(16, 16, 16, 16)
          : const EdgeInsets.fromLTRB(20, 12, 20, 18),
      child: Column(
        children: [
          if (!isDrawer) ...[
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: themeLine(context),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            const SizedBox(height: 16),
          ],
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Text(
                      '播放队列',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: isDrawer ? 17 : 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${queue.length} 首',
                      style: TextStyle(
                        fontSize: isDrawer ? 12.5 : 14,
                        color: themeMuted(context),
                      ),
                    ),
                  ],
                ),
              ),
              _IconAction(
                tooltip: '重新随机接下来的歌曲',
                icon: Icons.shuffle,
                size: isDrawer ? 34 : 38,
                selected:
                    controller.shuffleEnabled &&
                    controller.canReshuffleUpcomingQueue,
                onPressed: controller.canReshuffleUpcomingQueue
                    ? () => controller.reshuffleUpcomingQueue()
                    : null,
              ),
              const SizedBox(width: 2),
              TextButton.icon(
                onPressed: queue.isEmpty ? null : controller.clearQueue,
                icon: Icon(Icons.clear_all, size: isDrawer ? 18 : 20),
                label: const Text('清空'),
              ),
              if (isDrawer)
                _IconAction(
                  tooltip: '关闭',
                  icon: Icons.close,
                  size: 34,
                  onPressed: () => Navigator.of(context).pop(),
                ),
            ],
          ),
          if (isDrawer) ...[
            const SizedBox(height: 8),
            Divider(height: 1, color: themeLine(context)),
          ],
          const SizedBox(height: 10),
          Expanded(
            child: queue.isEmpty
                ? const EmptyState(icon: Icons.queue_music, text: '播放队列为空')
                : ReorderableListView.builder(
                    scrollController: queueScrollController,
                    itemExtent: _itemExtent,
                    itemCount: queue.length,
                    buildDefaultDragHandles: false,
                    onReorderItem: controller.moveQueueItemTo,
                    proxyDecorator: (child, index, animation) {
                      return Material(
                        color: Colors.transparent,
                        child: ScaleTransition(
                          scale: Tween<double>(begin: 1, end: 1.02).animate(
                            CurvedAnimation(
                              parent: animation,
                              curve: Curves.easeOutCubic,
                            ),
                          ),
                          child: child,
                        ),
                      );
                    },
                    itemBuilder: (context, index) {
                      final item = queue[index];
                      final selected = index == controller.currentQueueIndex;
                      final artist = item.artist.trim().isEmpty
                          ? '未知歌手'
                          : item.artist.trim();
                      final album = item.album.trim().isEmpty
                          ? '未知专辑'
                          : item.album.trim();
                      final radius = isDrawer ? 12.0 : 16.0;
                      return Padding(
                        key: ValueKey('${item.id}-${item.uri}'),
                        padding: EdgeInsets.only(bottom: isDrawer ? 6 : 8),
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(radius),
                            splashColor: themeAccent(
                              context,
                            ).withValues(alpha: 0.18),
                            highlightColor: themeAccent(
                              context,
                            ).withValues(alpha: 0.10),
                            onTap: selected
                                ? () {}
                                : () => controller.playQueueAt(index),
                            child: Ink(
                              decoration: BoxDecoration(
                                color: selected
                                    ? themeTint(context)
                                    : isDrawer
                                    ? Colors.transparent
                                    : themeSurface(context),
                                borderRadius: BorderRadius.circular(radius),
                                border: Border.all(
                                  color: selected
                                      ? themeAccent(context)
                                      : isDrawer
                                      ? Colors.transparent
                                      : themeLine(context),
                                ),
                              ),
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: isDrawer ? 10 : 12,
                                  vertical: isDrawer ? 6 : 8,
                                ),
                                child: Row(
                                  children: [
                                    _TrackArtwork(
                                      coverUrl: item.coverUrl,
                                      coverFilePath: item.coverFilePath,
                                      icon: selected
                                          ? Icons.graphic_eq
                                          : Icons.music_note,
                                      size: isDrawer ? 42 : 48,
                                      borderRadius: isDrawer ? 8 : 12,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: _TrackText(
                                        title: item.title,
                                        subtitle: '$artist  ·  $album',
                                        titleWeight: selected
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                        titleSize: isDrawer ? 14 : 15.5,
                                        subtitleSize: isDrawer ? 12 : 13.2,
                                      ),
                                    ),
                                    _IconAction(
                                      tooltip: '移除',
                                      icon: Icons.close,
                                      size: isDrawer ? 32 : 38,
                                      onPressed: () =>
                                          controller.removeQueueAt(index),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
    if (isDrawer) return content;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.72,
      child: content,
    );
  }
}


part of '../main.dart';

class _ResponsiveTrackList extends StatelessWidget {
  const _ResponsiveTrackList({
    required this.itemCount,
    required this.itemBuilder,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = _trackListColumnCount(constraints);
        if (columns <= 1) {
          return ListView.separated(
            padding: EdgeInsets.zero,
            itemCount: itemCount,
            separatorBuilder: (_, _) => const SizedBox(height: 6),
            itemBuilder: itemBuilder,
          );
        }

        return GridView.builder(
          padding: EdgeInsets.zero,
          itemCount: itemCount,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent:
                72 *
                (MediaQuery.textScalerOf(context).scale(16) / 16).clamp(
                  1,
                  double.infinity,
                ),
            mainAxisSpacing: 6,
            crossAxisSpacing: 6,
          ),
          itemBuilder: itemBuilder,
        );
      },
    );
  }
}

int _trackListColumnCount(BoxConstraints constraints) {
  if (constraints.maxWidth < 980) {
    return 1;
  }
  if (constraints.maxWidth >= 1640) {
    return 3;
  }
  return 2;
}

class TrackTile extends StatelessWidget {
  const TrackTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.trailing,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapDown,
    this.selected = false,
    this.current = false,
    this.playing = false,
    this.preparing = false,
    this.buffering = false,
    this.playbackError,
    this.onRetry,
    this.tertiary,
    this.coverUrl,
    this.coverFilePath,
    this.showArtwork = true,
    this.artworkSize = 40,
    this.titleWeight = FontWeight.w700,
    this.titleSize = 15,
    this.subtitleSize = 13,
    this.tertiarySize = 12,
  });

  final String title;
  final String subtitle;
  final String? tertiary;
  final List<Widget> trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureTapDownCallback? onSecondaryTapDown;
  final bool selected;
  final bool current;
  final bool playing;
  final bool preparing;
  final bool buffering;
  final String? playbackError;
  final VoidCallback? onRetry;
  final String? coverUrl;
  final String? coverFilePath;
  final bool showArtwork;
  final double artworkSize;
  final FontWeight titleWeight;
  final double titleSize;
  final double subtitleSize;
  final double tertiarySize;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTapDown: onSecondaryTapDown,
        borderRadius: BorderRadius.circular(16),
        splashColor: themeAccent(context).withValues(alpha: 0.18),
        highlightColor: themeAccent(context).withValues(alpha: 0.10),
        child: Ink(
          decoration: selected || current
              ? tileDecoration(context, song: true).copyWith(
                  color: themeTint(context),
                  border: Border.all(color: themeAccent(context), width: 0.8),
                )
              : tileDecoration(context, song: true),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                if (showArtwork) ...[
                  Stack(
                    alignment: Alignment.center,
                    children: [
                      _TrackArtwork(
                        coverUrl: coverUrl,
                        coverFilePath: coverFilePath,
                        icon: Icons.music_note,
                        size: artworkSize,
                        borderRadius: 12,
                      ),
                      if (preparing || buffering)
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: themeTint(context),
                            shape: BoxShape.circle,
                          ),
                          child: const Padding(
                            padding: EdgeInsets.all(5),
                            child: SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        ),
                      if (playbackError != null && onRetry != null)
                        IconButton.filledTonal(
                          tooltip: '重试播放',
                          onPressed: onRetry,
                          icon: const Icon(Icons.refresh),
                        ),
                    ],
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Tooltip(
                    message: playbackError ?? '',
                    child: _TrackText(
                      title: title,
                      subtitle: subtitle,
                      tertiary: buffering
                          ? '正在缓冲…'
                          : preparing
                          ? '正在准备播放'
                          : playbackError != null
                          ? '播放失败：$playbackError'
                          : current && !playing
                          ? '已暂停'
                          : tertiary,
                      tertiaryColor: playbackError != null
                          ? Theme.of(context).colorScheme.error
                          : preparing || buffering || current
                          ? themeAccent(context)
                          : null,
                      titleWeight: titleWeight,
                      titleSize: titleSize,
                      subtitleSize: subtitleSize,
                      tertiarySize: tertiarySize,
                      compact: true,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Wrap(spacing: 2, children: trailing),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackText extends StatelessWidget {
  const _TrackText({
    required this.title,
    required this.subtitle,
    this.tertiary,
    this.tertiaryColor,
    this.titleWeight = FontWeight.w700,
    this.titleSize = 15,
    this.subtitleSize = 13,
    this.tertiarySize = 12,
    this.compact = false,
  });

  final String title;
  final String subtitle;
  final String? tertiary;
  final Color? tertiaryColor;
  final FontWeight titleWeight;
  final double titleSize;
  final double subtitleSize;
  final double tertiarySize;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final lineHeight = compact && tertiary?.trim().isNotEmpty == true
        ? 1.2
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: titleWeight,
            fontSize: titleSize,
            height: lineHeight,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: themeMuted(context),
            fontSize: subtitleSize,
            height: lineHeight,
          ),
        ),
        if (tertiary != null && tertiary!.trim().isNotEmpty) ...[
          const SizedBox(height: 1),
          Text(
            tertiary!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color:
                  tertiaryColor ?? themeMuted(context).withValues(alpha: 0.82),
              fontSize: tertiarySize,
              height: lineHeight,
            ),
          ),
        ],
      ],
    );
  }
}


class _TrackArtwork extends StatelessWidget {
  const _TrackArtwork({
    required this.icon,
    this.coverUrl,
    this.coverFilePath,
    this.size = 44,
    this.borderRadius = 14,
  });

  final String? coverUrl;
  final String? coverFilePath;
  final IconData icon;
  final double size;
  final double borderRadius;

  @override
  Widget build(BuildContext context) {
    final filePath = coverFilePath?.trim();
    final url = coverUrl?.trim();
    final cacheSize = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    final fallback = _LeadingIconShell(
      size: size,
      borderRadius: borderRadius,
      child: Icon(icon, color: themeAccent(context), size: size * 0.52),
    );

    if (filePath != null && filePath.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: Image.file(
          File(filePath),
          width: size,
          height: size,
          cacheWidth: cacheSize,
          cacheHeight: cacheSize,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => fallback,
        ),
      );
    }

    if (url == null || url.isEmpty) {
      return fallback;
    }

    return _CachedNetworkCover(
      url: url,
      headers: _networkImageHeadersFor(url),
      size: size,
      cacheSize: cacheSize,
      borderRadius: borderRadius,
      fallback: fallback,
    );
  }
}

class _CachedNetworkCover extends StatefulWidget {
  const _CachedNetworkCover({
    required this.url,
    required this.headers,
    required this.size,
    required this.cacheSize,
    required this.borderRadius,
    required this.fallback,
  });

  final String url;
  final Map<String, String> headers;
  final double size;
  final int cacheSize;
  final double borderRadius;
  final Widget fallback;

  @override
  State<_CachedNetworkCover> createState() => _CachedNetworkCoverState();
}

class _CachedNetworkCoverState extends State<_CachedNetworkCover> {
  File? _cachedFile;
  bool _cacheAttempted = false;

  @override
  void initState() {
    super.initState();
    _loadCover();
  }

  @override
  void didUpdateWidget(covariant _CachedNetworkCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _loadCover();
    }
  }

  void _loadCover() {
    final hit = CoverCacheService.instance.peek(widget.url);
    if (hit != null) {
      _cachedFile = hit;
      _cacheAttempted = true;
      return;
    }
    _cachedFile = null;
    _cacheAttempted = false;
    final targetUrl = widget.url;
    unawaited(
      CoverCacheService.instance
          .getOrFetch(targetUrl, headers: widget.headers)
          .then((file) {
            if (!mounted || widget.url != targetUrl) return;
            setState(() {
              _cachedFile = file;
              _cacheAttempted = true;
            });
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final file = _cachedFile;
    if (file != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: Image.file(
          file,
          width: widget.size,
          height: widget.size,
          cacheWidth: widget.cacheSize,
          cacheHeight: widget.cacheSize,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => widget.fallback,
        ),
      );
    }
    if (!_cacheAttempted) {
      return widget.fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: Image.network(
        widget.url,
        headers: widget.headers,
        width: widget.size,
        height: widget.size,
        cacheWidth: widget.cacheSize,
        cacheHeight: widget.cacheSize,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => widget.fallback,
      ),
    );
  }
}

class _LeadingIconShell extends StatelessWidget {
  const _LeadingIconShell({
    required this.size,
    required this.borderRadius,
    required this.child,
  });

  final double size;
  final double borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: themeAccent(context).withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      alignment: Alignment.center,
      child: child,
    );
  }
}

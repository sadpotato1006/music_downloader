part of '../app_controller.dart';

const _seekEndGuard = Duration(milliseconds: 250);

extension AppControllerPlaybackActions on AppController {
  Future<void> playDownloadedCollection(
    Iterable<DownloadedTrack> tracks, {
    bool shuffle = false,
  }) async {
    final ordered = List<DownloadedTrack>.from(tracks);
    if (ordered.isEmpty) {
      globalMessage = '当前列表中没有歌曲';
      _notify();
      return;
    }
    if (_isDisposed) return;
    final generation = _beginPlaybackRequest();
    if (shuffle) {
      ordered.shuffle(_shuffleRandom);
    }
    for (var i = 0; i < ordered.length; i++) {
      final path = ordered[i].path;
      if (!await _beginMetadataReadWhenAvailable(path)) {
        if (!_canCommitPlaybackRequest(generation)) return;
        continue;
      }
      try {
        if (!_canCommitPlaybackRequest(generation)) return;
        final first = await _playerItemFromDownloadedTrack(
          ordered[i],
          metadataReadHeld: true,
          showMissingMessage: false,
        );
        if (!_canCommitPlaybackRequest(generation)) return;
        if (first == null) continue;
        queue = [
          first,
          for (final track in ordered.skip(i + 1)) _localQueueItem(track),
        ];
        currentQueueIndex = 0;
        shuffleEnabled = shuffle;
        await _playQueueAt(0, generation, metadataReadHeld: true);
        return;
      } finally {
        _endMetadataRead(path);
        if (_canCommitPlaybackRequest(generation) &&
            currentItem?.localPath == path) {
          unawaited(_captureCurrentTrackDuration());
        }
      }
    }
    globalMessage = '没有可播放的歌曲，请检查本地文件是否存在';
    _notify();
  }

  Future<void> playQueueAt(int index) async {
    if (_isDisposed || index < 0 || index >= queue.length) {
      return;
    }
    await _playQueueAt(index, _beginPlaybackRequest());
  }

  int _beginPlaybackRequest() {
    resolvingPlayId = null;
    preparingPlaybackKey = null;
    playbackFailure = null;
    return ++_playbackRequestGeneration;
  }

  String searchPlaybackKey(TrackSearchResult result) =>
      'search:${source.name}:${result.id}';

  String localPlaybackKey(DownloadedTrack track) =>
      'local:${_trackPathKey(track.path)}';

  bool isCurrentSearchResult(TrackSearchResult result) {
    final item = currentItem;
    if (item == null || item.id != result.id) return false;
    final path = item.localPath;
    if (path != null) {
      return _downloadedTrackByPath(path)?.sourceUrl == result.detailUrl;
    }
    final origin = _onlinePlaybackOrigins[(item.id, item.uri)];
    return origin == null || origin.source == result.source;
  }

  bool _canCommitPlaybackRequest(int generation) =>
      !_isDisposed && generation == _playbackRequestGeneration;

  Future<void> _playQueueAt(
    int index,
    int generation, {
    bool metadataReadHeld = false,
    int step = 1,
  }) async {
    final missing = <PlayerItem>{};
    while (_canCommitPlaybackRequest(generation) &&
        index >= 0 &&
        index < queue.length) {
      final requested = queue[index];
      final path = requested.localPath;
      if (path != null &&
          !metadataReadHeld &&
          !await _beginMetadataReadWhenAvailable(path)) {
        return;
      }
      var didOpen = false;
      try {
        final exists = await (path == null || metadataReadHeld
            ? Future.value(true)
            : File(path).exists());
        if (!_canCommitPlaybackRequest(generation)) return;
        var at = index < queue.length && identical(queue[index], requested)
            ? index
            : queue.indexWhere(
                (item) => item.id == requested.id && item.uri == requested.uri,
              );
        if (at < 0) return;
        if (!exists) {
          missing.add(queue[at]);
          index = (at + step) % queue.length;
          if (missing.contains(queue[index])) {
            globalMessage = '没有可播放的歌曲，请检查本地文件是否存在';
            _notify();
            return;
          }
          continue;
        }

        final item = queue[at];
        if (missing.isNotEmpty) {
          queue = queue.where((entry) => !missing.contains(entry)).toList();
          at = queue.indexOf(item);
        }
        currentQueueIndex = at;
        _notify();
        unawaited(_syncAndroidMediaControls(force: true));
        await _runPlaybackMutation(() async {
          if (!_isCurrentPlaybackRequest(generation, item)) return;
          await player.open(item);
          didOpen = _isCurrentPlaybackRequest(generation, item);
        });
        if (!didOpen || !_isCurrentPlaybackRequest(generation, item)) return;
        _notify();
        if (path != null) {
          final hydrated = await _hydrateQueueItemForPlayback(item);
          if (!_isCurrentPlaybackRequest(generation, item)) return;
          final latest = currentItem!;
          if (!identical(item, hydrated) && identical(latest, item)) {
            queue = List.of(queue)..[currentQueueIndex] = hydrated;
            _notify();
            unawaited(_syncAndroidMediaControls(force: true));
          }
          final track = _downloadedTrackByPath(path);
          if (track != null &&
              track.album.isEmpty &&
              hydrated.album.isNotEmpty &&
              track.syncedMetadata == null &&
              !track.metadataDirtyFields.contains('album')) {
            await _updateDownloadedTrackMetadata(
              track,
              track.copyWith(album: hydrated.album),
            );
          }
        }
        if (!_isCurrentPlaybackRequest(generation, item)) return;
        await _saveQueueStateAfterPlaybackStarts();
        if (_isCurrentPlaybackRequest(generation, item)) {
          await _recordRecentPlayback(currentItem!);
        }
        return;
      } finally {
        if (path != null && !metadataReadHeld) _endMetadataRead(path);
        if (didOpen) {
          if (path != null && !_metadataReadInProgress(_trackPathKey(path))) {
            unawaited(_captureCurrentTrackDuration());
          }
          _scheduleMetadataTagWrites();
        }
      }
    }
  }

  bool _isCurrentPlaybackRequest(int generation, PlayerItem item) =>
      !_isDisposed &&
      generation == _playbackRequestGeneration &&
      currentItem?.id == item.id &&
      currentItem?.uri == item.uri;

  Future<void> _runPlaybackMutation(Future<void> Function() action) {
    final previous = _playbackMutationQueue;
    final operation = () async {
      try {
        await previous;
      } catch (_) {
        // A failed open must not prevent a later stop or selection.
      }
      if (!_isDisposed) {
        try {
          await action();
        } finally {
          _scheduleDeferredAlbumWrites();
          _scheduleMetadataTagWrites();
        }
      }
    }();
    _playbackMutationQueue = operation;
    return operation;
  }

  Future<void> _stopPlayback() {
    _beginPlaybackRequest();
    _lastPrefetchedUpcomingKey = null;
    audioCache.cancelPrefetch();
    return _runPlaybackMutation(player.stop);
  }

  PlayerItem? _upcomingTrackForPrefetch() {
    if (queue.isEmpty || repeatMode == RepeatMode.one) return null;
    if (currentQueueIndex >= 0 && currentQueueIndex + 1 < queue.length) {
      return queue[currentQueueIndex + 1];
    }
    if (repeatMode == RepeatMode.all && queue.length > 1) {
      return queue.first;
    }
    return null;
  }

  void _maybePrefetchUpcomingTrack() {
    if (_isDisposed || _preparingToExit || !player.isPlaying) return;
    final duration = player.duration;
    if (duration <= Duration.zero) return;
    final remaining = duration - player.position;
    if (remaining > const Duration(seconds: 20) || remaining <= Duration.zero) {
      return;
    }
    final nextItem = _upcomingTrackForPrefetch();
    if (nextItem == null || nextItem.localPath != null) return;
    final cacheKey = nextItem.audioCacheKey;
    if (cacheKey == null || cacheKey.isEmpty || nextItem.uri.isEmpty) return;
    final signature = '$cacheKey\u0000${nextItem.uri}';
    if (_lastPrefetchedUpcomingKey == signature) return;
    _lastPrefetchedUpcomingKey = signature;
    unawaited(
      audioCache
          .prefetch(
            cacheKey,
            AudioCandidate(
              url: nextItem.uri,
              format: nextItem.audioCacheFormat ?? '',
              headers: nextItem.headers,
            ),
          )
          .catchError((Object _) {
            if (_lastPrefetchedUpcomingKey == signature) {
              _lastPrefetchedUpcomingKey = null;
            }
          }),
    );
  }

  Future<void> playNext() {
    final activeOperation = _playNextOperation;
    if (activeOperation != null) {
      return activeOperation;
    }

    late final Future<void> operation;
    operation = _playNextInternal().whenComplete(() {
      if (identical(_playNextOperation, operation)) {
        _playNextOperation = null;
      }
    });
    _playNextOperation = operation;
    return operation;
  }

  Future<void> _playNextInternal() async {
    if (queue.isEmpty) {
      return;
    }
    if (currentQueueIndex < queue.length - 1) {
      await playQueueAt(currentQueueIndex + 1);
    } else {
      await _startNextRandomRound();
    }
  }

  Future<void> _startNextRandomRound() async {
    final previousItem = currentItem;
    final randomized = List<PlayerItem>.from(queue)..shuffle(_shuffleRandom);
    if (previousItem != null && randomized.length > 1) {
      final previousIndex = randomized.indexWhere(
        (item) => item.id == previousItem.id && item.uri == previousItem.uri,
      );
      if (previousIndex == 0) {
        final swapIndex = 1 + _shuffleRandom.nextInt(randomized.length - 1);
        final replacement = randomized[swapIndex];
        randomized[swapIndex] = randomized[0];
        randomized[0] = replacement;
      }
    }
    queue = randomized;
    currentQueueIndex = 0;
    shuffleEnabled = true;
    await playQueueAt(0);
  }

  Future<void> playPrevious() async {
    if (queue.isEmpty) {
      return;
    }
    if (player.position > const Duration(seconds: 3)) {
      await player.seek(Duration.zero);
      return;
    }
    if (currentQueueIndex > 0) {
      await _playQueueAt(
        currentQueueIndex - 1,
        _beginPlaybackRequest(),
        step: -1,
      );
    } else if (repeatMode == RepeatMode.all) {
      await _playQueueAt(queue.length - 1, _beginPlaybackRequest(), step: -1);
    }
  }

  Future<void> togglePlayPause() async {
    final item = currentItem;
    if (item == null) {
      return;
    }
    if (currentPlaybackHealth.error != null) {
      await retryCurrentPlayback();
      return;
    }
    if (!player.isOpened(item)) {
      await _openCurrentItemForPlayback();
      return;
    }
    await player.playOrPause();
  }

  Future<void> retryCurrentPlayback() async {
    final item = currentItem;
    if (item == null) return;
    final origin = _onlinePlaybackOrigins[(item.id, item.uri)];
    if (origin != null && item.localPath == null) {
      await playSearchResult(origin);
    } else {
      await _openCurrentItemForPlayback();
    }
  }

  Future<void> _playCurrentItem() async {
    final item = currentItem;
    if (item == null) {
      return;
    }
    if (!player.isOpened(item)) {
      await _openCurrentItemForPlayback();
      return;
    }
    await player.play();
  }

  Future<bool> _openCurrentItemForPlayback() async {
    final index = currentQueueIndex;
    if (index < 0 || index >= queue.length) {
      return false;
    }
    try {
      await playQueueAt(index);
      return true;
    } catch (error) {
      globalMessage = '播放失败：${_friendlyUnexpectedError(error)}';
      _notify();
      return false;
    }
  }

  Duration get maximumSeekPosition {
    final duration = player.duration;
    if (duration <= Duration.zero) {
      return Duration.zero;
    }
    if (duration <= _seekEndGuard) {
      return Duration.zero;
    }
    return duration - _seekEndGuard;
  }

  Future<void> seekTo(Duration value) {
    final duration = player.duration;
    final lowerBounded = value < Duration.zero ? Duration.zero : value;
    if (duration <= Duration.zero) {
      return player.seek(lowerBounded);
    }
    final upperBound = maximumSeekPosition;
    return player.seek(lowerBounded > upperBound ? upperBound : lowerBounded);
  }

  Future<bool> seekToLyricLine(
    PlayerItem expectedItem,
    Duration? timestamp,
  ) async {
    final item = currentItem;
    final duration = player.duration;
    if (item == null ||
        item.id != expectedItem.id ||
        item.uri != expectedItem.uri ||
        !player.isOpened(item) ||
        timestamp == null ||
        duration <= Duration.zero ||
        timestamp < Duration.zero ||
        timestamp >= duration) {
      return false;
    }
    await player.seek(timestamp);
    return true;
  }

  bool get isMuted => (settings?.volume ?? 100) <= 0;

  Future<void> setVolume(double value) async {
    final normalized = value.clamp(0, 100).toDouble();
    if (normalized > 0) {
      _lastNonZeroVolume = normalized;
    }
    await player.setVolume(normalized);
    if (settings == null) {
      return;
    }
    preferences.update((value) => value.copyWith(volume: normalized));
    unawaited(_syncAndroidMediaControls(force: true));
    _notify();
  }

  Future<void> toggleMute() async {
    final current = settings?.volume ?? 100;
    if (current > 0) {
      _lastNonZeroVolume = current;
      await setVolume(0);
    } else {
      await setVolume(_lastNonZeroVolume > 0 ? _lastNonZeroVolume : 100);
    }
  }

  void cycleRepeatMode() {
    repeatMode = switch (repeatMode) {
      RepeatMode.none => RepeatMode.all,
      RepeatMode.all => RepeatMode.one,
      RepeatMode.one => RepeatMode.none,
    };
    unawaited(_syncAndroidMediaControls(force: true));
    _notify();
  }

  void toggleShuffleMode() {
    shuffleEnabled = !shuffleEnabled;
    unawaited(_syncAndroidMediaControls(force: true));
    unawaited(_saveQueueState());
    _notify();
  }

  bool get isSingleLoopMode => repeatMode == RepeatMode.one;

  void toggleSingleLoopMode() {
    if (isSingleLoopMode) {
      repeatMode = RepeatMode.none;
    } else {
      repeatMode = RepeatMode.one;
    }
    unawaited(_syncAndroidMediaControls(force: true));
    _notify();
  }

  bool get canReshuffleUpcomingQueue {
    return queue.length - _upcomingQueueStartIndex > 1;
  }

  Future<void> startRandomLibraryPlayback() async {
    if (downloadedTracks.isEmpty) {
      globalMessage = '本地列表为空，请先下载歌曲或扫描下载目录。';
      _notify();
      return;
    }

    await playDownloadedCollection(downloadedTracks, shuffle: true);
  }

  Future<void> reshuffleUpcomingQueue() async {
    final startIndex = _upcomingQueueStartIndex;
    final upcomingCount = queue.length - startIndex;
    if (upcomingCount < 2) {
      globalMessage = '后面没有足够的歌曲可以重新随机。';
      _notify();
      return;
    }

    final upcoming = queue.sublist(startIndex)..shuffle(_shuffleRandom);
    if (_sameQueueOrder(upcoming, queue.sublist(startIndex))) {
      upcoming.add(upcoming.removeAt(0));
    }

    queue = [...queue.take(startIndex), ...upcoming];
    shuffleEnabled = true;
    await _saveQueueState();
    globalMessage = '已重新随机接下来的 $upcomingCount 首歌。';
    _notify();
  }

  int get _upcomingQueueStartIndex {
    if (currentQueueIndex < 0 || currentQueueIndex >= queue.length) {
      return 0;
    }
    return currentQueueIndex + 1;
  }

  bool _sameQueueOrder(List<PlayerItem> left, List<PlayerItem> right) {
    if (left.length != right.length) {
      return false;
    }
    for (var index = 0; index < left.length; index += 1) {
      if (left[index].id != right[index].id ||
          left[index].uri != right[index].uri) {
        return false;
      }
    }
    return true;
  }

  Future<void> removeQueueAt(int index) async {
    if (index < 0 || index >= queue.length) {
      return;
    }
    final removingCurrent = index == currentQueueIndex;
    queue = [
      for (var i = 0; i < queue.length; i += 1)
        if (i != index) queue[i],
    ];
    if (queue.isEmpty) {
      currentQueueIndex = -1;
      await _stopPlayback();
    } else if (index < currentQueueIndex) {
      currentQueueIndex -= 1;
    } else if (removingCurrent) {
      currentQueueIndex = currentQueueIndex.clamp(0, queue.length - 1).toInt();
      await playQueueAt(currentQueueIndex);
      return;
    }
    await _saveQueueState();
    unawaited(_syncAndroidMediaControls(force: true));
    _notify();
  }

  void moveQueueItem(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= queue.length) {
      return;
    }
    if (newIndex > oldIndex) {
      newIndex -= 1;
    }
    if (newIndex < 0 || newIndex >= queue.length || oldIndex == newIndex) {
      return;
    }
    final moving = queue[oldIndex];
    final updatedQueue = List<PlayerItem>.from(queue)
      ..removeAt(oldIndex)
      ..insert(newIndex, moving);

    if (currentQueueIndex == oldIndex) {
      currentQueueIndex = newIndex;
    } else if (oldIndex < currentQueueIndex && newIndex >= currentQueueIndex) {
      currentQueueIndex -= 1;
    } else if (oldIndex > currentQueueIndex && newIndex <= currentQueueIndex) {
      currentQueueIndex += 1;
    }
    queue = updatedQueue;
    unawaited(_saveQueueState());
    unawaited(_syncAndroidMediaControls(force: true));
    _notify();
  }

  void moveQueueItemTo(int oldIndex, int newIndex) {
    if (oldIndex < 0 ||
        oldIndex >= queue.length ||
        newIndex < 0 ||
        newIndex >= queue.length ||
        oldIndex == newIndex) {
      return;
    }
    final moving = queue[oldIndex];
    final updatedQueue = List<PlayerItem>.from(queue)
      ..removeAt(oldIndex)
      ..insert(newIndex, moving);

    if (currentQueueIndex == oldIndex) {
      currentQueueIndex = newIndex;
    } else if (oldIndex < currentQueueIndex && newIndex >= currentQueueIndex) {
      currentQueueIndex -= 1;
    } else if (oldIndex > currentQueueIndex && newIndex <= currentQueueIndex) {
      currentQueueIndex += 1;
    }
    queue = updatedQueue;
    unawaited(_saveQueueState());
    unawaited(_syncAndroidMediaControls(force: true));
    _notify();
  }

  Future<void> clearQueue() async {
    _queueNextRequestGeneration++;
    preparingQueueNextId = null;
    queue = [];
    currentQueueIndex = -1;
    await _stopPlayback();
    await _saveQueueState();
    unawaited(_syncAndroidMediaControls(force: true));
    _notify();
  }

  void clearGlobalMessage() {
    globalMessage = null;
    _notify();
  }

  void showGlobalMessage(String message) {
    globalMessage = message;
    _notify();
  }

  Future<void> _enqueueAndPlay(
    PlayerItem item, {
    int? requestGeneration,
    bool metadataReadHeld = false,
  }) async {
    final generation = requestGeneration ?? _beginPlaybackRequest();
    if (!_canCommitPlaybackRequest(generation)) return;
    final existingIndex = queue.indexWhere((queued) => queued.id == item.id);
    if (existingIndex >= 0) {
      queue = List<PlayerItem>.from(queue)..[existingIndex] = item;
      await _playQueueAt(
        existingIndex,
        generation,
        metadataReadHeld: metadataReadHeld,
      );
      return;
    }

    queue = [...queue, item];
    await _playQueueAt(
      queue.length - 1,
      generation,
      metadataReadHeld: metadataReadHeld,
    );
  }

  Future<void> _enqueueNext(PlayerItem item) async {
    final updatedQueue = List<PlayerItem>.from(queue);
    var insertionIndex = currentQueueIndex >= 0
        ? currentQueueIndex + 1
        : updatedQueue.length;
    final existingIndex = updatedQueue.indexWhere(
      (queued) => queued.id == item.id,
    );

    if (existingIndex >= 0) {
      if (existingIndex == currentQueueIndex) {
        updatedQueue[existingIndex] = item;
        queue = updatedQueue;
        await _saveQueueState();
        _notify();
        return;
      }
      updatedQueue.removeAt(existingIndex);
      if (existingIndex < currentQueueIndex) {
        currentQueueIndex -= 1;
      }
      insertionIndex = currentQueueIndex >= 0
          ? currentQueueIndex + 1
          : updatedQueue.length;
    }

    final clampedIndex = insertionIndex.clamp(0, updatedQueue.length).toInt();
    updatedQueue.insert(clampedIndex, item);
    queue = updatedQueue;
    await _saveQueueState();
    _notify();
  }

  Future<bool> _enqueueNextOrPlayWhenIdle(
    PlayerItem item, {
    bool metadataReadHeld = false,
  }) async {
    if (!player.isPlaying) {
      await _enqueueAndPlay(item, metadataReadHeld: metadataReadHeld);
      return true;
    }

    await _enqueueNext(item);
    return false;
  }

  Future<PlayerItem> _hydrateQueueItemForPlayback(PlayerItem item) async {
    final localPath = item.localPath;
    if (localPath == null || localPath.trim().isEmpty) {
      return item;
    }
    final file = File(localPath);
    final libraryTrack = _downloadedTrackByPath(localPath);
    if (libraryTrack?.metadataLyrics != null) {
      return item.copyWith(
        title: libraryTrack!.title,
        artist: libraryTrack.artist,
        album: libraryTrack.album,
        lyrics: libraryTrack.metadataLyrics,
        coverFilePath: libraryTrack.coverFilePath,
        clearCoverFilePath: libraryTrack.coverFilePath == null,
        clearCoverUrl: libraryTrack.coverUrl == null,
      );
    }
    Id3Metadata metadata = const Id3Metadata();
    final needsAlbum =
        item.album.trim().isEmpty &&
        libraryTrack?.syncedMetadata == null &&
        !(libraryTrack?.metadataDirtyFields.contains('album') ?? false);
    if (p.extension(localPath).toLowerCase() == '.mp3' &&
        (needsAlbum || (item.lyrics?.isEmpty ?? true))) {
      try {
        metadata = await Id3LyricsEmbedder.extractMetadata(
          file,
          includeCover: false,
        );
      } catch (_) {
        // Malformed or unreadable tags do not interrupt playback.
      }
    }
    var lyrics = item.lyrics;
    if (lyrics == null || lyrics.trim().isEmpty) {
      lyrics = metadata.lyrics ?? await _readSidecarLyrics(file);
    }
    final embeddedAlbum = metadata.album?.trim();
    final album =
        needsAlbum && embeddedAlbum != null && embeddedAlbum.isNotEmpty
        ? embeddedAlbum
        : item.album;
    if (lyrics == item.lyrics && album == item.album) return item;
    return item.copyWith(lyrics: lyrics, album: album);
  }

  Future<PlayerItem> _resolveSearchResultPlayerItem(
    TrackSearchResult result,
    String action, {
    bool Function()? shouldRun,
  }) async {
    for (final track in downloadedTracks) {
      if (track.id != result.id || track.sourceUrl != result.detailUrl) {
        continue;
      }
      final local = await _playerItemFromDownloadedTrack(
        track,
        showMissingMessage: false,
        shouldRun: shouldRun,
      );
      if (shouldRun != null && !shouldRun()) {
        throw const ObsoleteSourceRequest();
      }
      if (local != null) return local;
    }
    final requestSource = _sourceForName(result.source);
    final (detail, candidates) = await _runSourceRequest(action, () async {
      final detail = await requestSource.loadDetail(result);
      if (shouldRun != null && !shouldRun()) {
        throw const ObsoleteSourceRequest();
      }
      final candidates = await requestSource.resolveCandidates(detail);
      return (detail, candidates);
    }, shouldRun: shouldRun);
    final candidate = _pickPreferredCandidate(candidates, allowNonMp3: true);
    if (candidate == null) {
      throw const MusicSourceException('这个歌曲页面没有找到可播放的公开音频链接。');
    }
    final item = PlayerItem(
      id: result.id,
      title: detail.title,
      artist: detail.artist,
      uri: candidate.url,
      audioCacheKey: AudioCacheService.trackKey(result, candidate),
      audioCacheFormat: candidate.format,
      headers: candidate.headers,
      coverUrl: detail.coverUrl ?? result.coverUrl,
      lyrics: detail.lyrics,
      album: detail.album,
    );
    if (!_isDisposed) {
      _onlinePlaybackOrigins[(item.id, item.uri)] = result;
      if (_onlinePlaybackOrigins.length > 64) {
        _onlinePlaybackOrigins.remove(_onlinePlaybackOrigins.keys.first);
      }
    }
    return item;
  }

  Future<void> _loadOnlineLyrics(
    PlayerItem item, {
    String? durationText,
    int? playbackGeneration,
  }) async {
    if (_isDisposed || (item.lyrics?.trim().isNotEmpty ?? false)) return;
    final path = item.localPath;
    if (path != null && _downloadedTrackByPath(path)?.metadataLyrics != null) {
      return;
    }
    try {
      final lyrics = await _lyricsForTrack(
        existingLyrics: item.lyrics,
        title: item.title,
        artist: item.artist,
        durationText: durationText,
      );
      if (_isDisposed || lyrics == null || lyrics.trim().isEmpty) return;
      if (playbackGeneration != null &&
          !_isCurrentPlaybackRequest(playbackGeneration, item)) {
        return;
      }
      // Identity also rejects a removed and re-added item with the same URL.
      final index = queue.indexWhere((queued) => identical(queued, item));
      if (index < 0) return;
      queue = List<PlayerItem>.from(queue)
        ..[index] = item.copyWith(lyrics: lyrics);
      _notify();
      unawaited(_syncAndroidMediaControls(force: true));
      await _saveQueueState();
    } catch (error, stackTrace) {
      AppLog.instance.warning(
        'lyrics',
        '后台补全在线歌词失败',
        detail: '$error\n$stackTrace',
      );
    }
  }

  Future<void> _saveQueueState() {
    final items = List<PlayerItem>.unmodifiable(queue);
    final index = currentQueueIndex;
    final shuffle = shuffleEnabled;
    return _playerQueueSaveQueue.enqueue(
      () => storage.savePlayerQueue(items, index, shuffleEnabled: shuffle),
    );
  }

  Future<void> _saveQueueStateAfterPlaybackStarts() async {
    try {
      await _saveQueueState();
    } catch (error, stackTrace) {
      AppLog.instance.error(
        'playback',
        '歌曲已播放，但播放队列保存失败',
        error: error,
        stackTrace: stackTrace,
      );
      globalMessage = '歌曲已开始播放，但播放队列保存失败。';
      _notify();
    }
  }

  void _handlePlaybackCompleted() {
    if (_playbackCompletionOperation != null) {
      return;
    }

    late final Future<void> operation;
    operation = _continueAfterPlaybackCompleted().whenComplete(() {
      if (identical(_playbackCompletionOperation, operation)) {
        _playbackCompletionOperation = null;
      }
    });
    _playbackCompletionOperation = operation;
    unawaited(operation);
  }

  Future<void> _continueAfterPlaybackCompleted() async {
    try {
      if (repeatMode == RepeatMode.one && currentItem != null) {
        await playQueueAt(currentQueueIndex);
      } else {
        await playNext();
      }
    } catch (error, stackTrace) {
      AppLog.instance.error(
        'playback',
        '自动接播下一首失败',
        error: error,
        stackTrace: stackTrace,
      );
      globalMessage = '自动播放下一首失败：${_friendlyUnexpectedError(error)}';
      _notify();
    }
  }
}

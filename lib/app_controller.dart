import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;

import 'android_media_controls_service.dart';
import 'album_metadata_service.dart';
import 'anyshare_auth.dart';
import 'anyshare_client.dart';
import 'artwork_service.dart';
import 'app_log.dart';
import 'async_utils.dart';
import 'audio_route_service.dart';
import 'audio_cache_service.dart';
import 'coalescing_write_queue.dart';
import 'cloud_sync_service.dart';
import 'file_deletion_service.dart';
import 'download_controller.dart';
import 'download_transfer_service.dart';
import 'music_search_controller.dart';
import 'settings_controller.dart';
import 'song_file_access.dart';
import 'startup_work_queue.dart';
import 'source_request_queue.dart';
import 'id3_lyrics_embedder.dart';
import 'library_search.dart';
import 'library_search_cache.dart';
import 'library_lyrics_file_index.dart';
import 'library_query_worker.dart';
import 'library_lyrics_search.dart';
import 'linux_desktop_service.dart';
import 'lyrics_service.dart';
import 'models.dart';
import 'music_source.dart';
import 'player_service.dart';
import 'pending_album_match.dart';
import 'playlist_transfer_service.dart';
import 'song_metadata.dart';
import 'storage_service.dart';
import 'app_update_controller.dart';

part 'controller/search_controller.dart';
part 'controller/view_state.dart';
part 'controller/library_query_controller.dart';
part 'controller/library_controller.dart';
part 'controller/library_batch_controller.dart';
part 'controller/playlist_transfer_controller.dart';
part 'controller/playback_controller.dart';
part 'controller/download_controller.dart';
part 'controller/settings_controller.dart';
part 'controller/cloud_sync_controller.dart';
part 'controller/song_metadata_controller.dart';

enum AppBootstrapStatus { loading, ready, error }

class AppController extends ChangeNotifier {
  AppController({
    required this.source,
    List<MusicSource>? sources,
    StorageService? storage,
    PlaybackService? player,
    Dio? downloadDio,
    AlbumMetadataService? albumMetadata,
    LyricsService? lyricsService,
    FileDeletionService? fileDeletionService,
    CloudSyncService? cloudSyncService,
    this.updates,
    this.waitForStartupFrame,
  }) : sources = List<MusicSource>.unmodifiable(sources ?? [source]),
       storage = storage ?? StorageService(),
       albumMetadata = albumMetadata ?? AlbumMetadataService(),
       lyricsService = lyricsService ?? LyricsService(),
       fileDeletionService =
           fileDeletionService ?? PlatformFileDeletionService(),
       _cloudSyncServiceOverride = cloudSyncService,
       _ownsDownloadDio = downloadDio == null,
       _downloadDio =
           downloadDio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 15),
               sendTimeout: const Duration(seconds: 15),
               receiveTimeout: const Duration(seconds: 30),
             ),
           ) {
    audioCache = AudioCacheService(
      directory: this.storage.audioCacheDirectory,
      dio: _downloadDio,
    );
    this.player = player ?? PlayerService(audioCache: audioCache);
    preferences.addListener(_handlePreferencesChanged);
    preferences.saveState.addListener(_handleSettingsSaveState);
    downloads.addListener(_notify);
    onlineSearch.addListener(_notify);
    this.player.onChanged = _handlePlayerChanged;
    this.player.positionListenable.addListener(_handlePlayerPositionChanged);
    this.player.onCompleted = _handlePlaybackCompleted;
    AndroidMediaControlsService.setHandler(_handleAndroidMediaControl);
    AndroidMediaControlsService.setPropertyHandler(_handleMediaProperty);
    AudioRouteService.setBluetoothRouteChangedHandler(
      handleBluetoothAudioRouteChanged,
    );
  }

  final Future<void> Function()? waitForStartupFrame;
  late final _startupWork = StartupWorkQueue(
    onError: (error, stack) {
      AppLog.instance.error(
        'bootstrap',
        '启动后台任务失败',
        error: error,
        stackTrace: stack,
      );
    },
  );
  Future<void> get startupMaintenanceDone => _startupWork.done;
  bool _startupMaintenanceReady = true;
  final List<MusicSource> sources;
  MusicSource source;
  final StorageService storage;
  final AppUpdateController? updates;
  late final PlaybackService player;
  late final AudioCacheService audioCache;
  final AlbumMetadataService albumMetadata;
  final LyricsService lyricsService;
  final FileDeletionService fileDeletionService;
  final CloudSyncService? _cloudSyncServiceOverride;
  final bool _ownsDownloadDio;
  final Dio _downloadDio;
  final Random _shuffleRandom = Random();
  final Set<String> _preparingDownloadKeys = {};
  bool _preparingToExit = false;
  final _songFiles = SongFileAccess();
  Future<void>? _metadataTagWriteOperation;

  late final preferences = SettingsController(save: storage.saveSettings);
  AppSettings? get settings => preferences.value;
  set settings(AppSettings? value) => preferences.restore(value);
  int _lastDownloadConcurrency = 1;
  double _lastNonZeroVolume = 100;
  String? _lastPrefetchedUpcomingKey;

  void _handlePreferencesChanged() {
    final concurrency = settings?.concurrentDownloads ?? 1;
    if (concurrency != _lastDownloadConcurrency) {
      _lastDownloadConcurrency = concurrency;
      _scheduleDownloads();
    }
    _notify();
  }

  Object? _lastSettingsSaveError;
  void _handleSettingsSaveState() {
    final state = preferences.saveState.value;
    final error = state.error;
    if (!state.pending && !state.saving && error == null && updates != null) {
      final enabled = settings?.checkUpdatesOnStartup ?? true;
      if (updates!.automaticCheckEnabled != enabled) {
        updates!.automaticCheckEnabled = enabled;
        if (!enabled) updates!.dismissNotice();
      }
    }
    if (error != null && !identical(error, _lastSettingsSaveError)) {
      globalMessage = '设置保存失败，修改已保留。请到设置中重试。';
      _notify();
    }
    _lastSettingsSaveError = error;
  }

  AppBootstrapStatus bootstrapStatus = AppBootstrapStatus.loading;
  String? bootstrapError;
  int selectedIndex = 0;
  Future<void>? _bootstrapOperation;
  String? _lastMediaControlsSignature;
  bool _isDisposed = false;
  final _downloadedTracksSaveQueue = CoalescingWriteQueue();
  final _myMusicSaveQueue = CoalescingWriteQueue();
  final _playerQueueSaveQueue = CoalescingWriteQueue();
  final _pendingAlbumMatchesSaveQueue = CoalescingWriteQueue();
  late final AnyShareAuth cloudAuth = AnyShareAuth();
  late final AnyShareClient cloudClient = AnyShareClient(auth: cloudAuth);
  late final CloudSyncService cloudSyncService =
      _cloudSyncServiceOverride ?? CloudSyncService(client: cloudClient);
  bool cloudConnected = false;
  bool isCloudSyncing = false;
  final ValueNotifier<CloudSyncProgress?> _cloudSyncProgressListenable =
      ValueNotifier(null);
  String? cloudSyncError;
  String? cloudSyncNotice;
  List<CloudSyncFailure> cloudSyncFailures = const [];
  bool? cloudDeletionPolicyEnabled;
  bool isCloudPolicyLoading = false;
  DateTime? lastCloudSyncAt;
  Future<CloudSyncResult?>? _cloudSyncOperation;
  Future<void>? _playNextOperation;
  int _playbackRequestGeneration = 0;
  int _queueNextRequestGeneration = 0;
  Future<void> _playbackMutationQueue = Future<void>.value();
  Future<void>? _playbackCompletionOperation;
  Future<void>? _durationCaptureOperation;
  bool _durationCaptureRetryRequested = false;
  Future<void>? _albumMatchCompletion;
  Future<void> _automaticAlbumMatchQueue = Future<void>.value();
  Future<void>? _activeAutomaticAlbumMatch;
  final Set<String> _queuedAutomaticAlbumPaths = {};
  bool _deferredAlbumWritesScheduled = false;
  final Map<String, Future<void>> _downloadImportOperations = {};

  final _sourceRequests = SourceRequestQueue();
  late final onlineSearch = MusicSearchController(
    request: (source, keyword, current) => _runSourceRequest(
      '搜索',
      () => source.search(keyword),
      shouldRun: current,
    ),
    describeError: _friendlyUnexpectedError,
  );
  String get searchQuery => onlineSearch.query;
  set searchQuery(String value) => onlineSearch.query = value;
  bool get isSearching => onlineSearch.isSearching;
  set isSearching(bool value) => onlineSearch.isSearching = value;
  String? get searchError => onlineSearch.error;
  set searchError(String? value) => onlineSearch.error = value;
  List<TrackSearchResult> get searchResults => onlineSearch.results;
  set searchResults(List<TrackSearchResult> value) =>
      onlineSearch.results = List.unmodifiable(value);

  String? resolvingPlayId;
  String? preparingPlaybackKey;
  final _onlinePlaybackOrigins = <(String, String), TrackSearchResult>{};
  ({String key, String message})? playbackFailure;
  String? preparingDownloadId;
  String? preparingQueueNextId;
  String? globalMessage;

  late final DownloadController downloads = DownloadController(
    storage: storage,
    transferService: DownloadTransferService(_downloadDio),
    audioCache: audioCache,
    runTask: _runDownload,
    concurrency: () => settings?.concurrentDownloads ?? 1,
    canStart: () => !_isDisposed && !_preparingToExit,
  );
  List<DownloadTask> get downloadTasks => downloads.tasks;
  set downloadTasks(List<DownloadTask> value) => downloads.tasks = value;
  late final _artwork = ArtworkService(_downloadDio);

  List<DownloadedTrack> downloadedTracks = [];
  MyMusicData myMusic = const MyMusicData();
  static const int maxRecentPlaybacks = 100;
  List<DownloadedTrack>? _downloadedTracksByPathSource;
  Map<String, DownloadedTrack> _downloadedTracksByPathCache = const {};
  List<String>? _favoriteTrackPathsSource;
  Set<String> _favoriteTrackPathKeys = const {};

  bool get lastDirectoryNeedsAllFilesAccess =>
      preferences.lastDirectoryNeedsAllFilesAccess;
  bool isScanningDownloadDirectory = false;
  Future<int>? _libraryScanOperation;
  bool isLibraryBatchRunning = false;
  int libraryBatchCompleted = 0;
  int libraryBatchTotal = 0;
  Future<LibraryBatchResult>? _libraryBatchOperation;
  bool isMatchingLocalAlbums = false;
  String? matchingAlbumTrackPath;
  String? matchingAlbumTrackTitle;
  int albumMatchProcessed = 0;
  int albumMatchTotal = 0;
  int albumMatchUpdated = 0;
  int albumMatchNotFound = 0;
  int albumMatchFailed = 0;
  bool _albumMatchCancelRequested = false;
  List<PendingAlbumMatch> pendingAlbumMatches = const [];
  String libraryQuery = '';
  LibrarySortMode librarySortMode = LibrarySortMode.downloadedAtDesc;
  final Map<String, LibrarySearchIndex> _librarySearchIndexCache = {};
  late final _pinyinCache = LibrarySearchCache(
    storage.librarySearchDirectory,
    'pinyin-v1.json',
  );
  late final _lyricsCache = LibrarySearchCache(
    storage.librarySearchDirectory,
    'lyrics-v1.json',
  );
  late final _lyricsFileIndex = LibraryLyricsFileIndex(_lyricsCache);
  static const backgroundLibraryThreshold = 512;
  final _libraryQueryWorker = LibraryQueryWorker();
  (List<DownloadedTrack>, String, LibrarySortMode)? _requestedLibraryView;
  (List<DownloadedTrack>, String, LibrarySortMode)? _completedLibraryView;
  (List<DownloadedTrack>, String, LibrarySortMode)? _failedLibraryView;
  Future<void>? _libraryQueryOperation;
  LibraryQueryResult? _libraryQueryResult;
  late final _libraryLyricsSearch = LibraryLyricsSearch(
    readLyrics: readDownloadedLyrics,
    readIndexedLyrics: (track) async {
      if (track.metadataLyrics != null) {
        return LibrarySearch.normalize(track.metadataLyrics!);
      }
      if (!await _beginMetadataReadWhenAvailable(track.path)) return '';
      try {
        return await _lyricsFileIndex.read(track);
      } finally {
        _endMetadataRead(track.path);
      }
    },
    trackKey: (track) => _trackPathKey(track.path),
    isCurrent: (track) => identical(_downloadedTrackByPath(track.path), track),
    matchesMetadata: (track, query) =>
        downloadedTracks.length >= backgroundLibraryThreshold
        ? _completedLibraryView?.$2 == query &&
              (_libraryQueryResult?.metadataPaths.contains(track.path) ?? false)
        : _librarySearchIndexFor(track).matchesNormalizedQuery(query),
    onSearchComplete: () {
      unawaited(_pinyinCache.flush());
      unawaited(_lyricsCache.flush());
    },
    onChanged: () {
      _visibleDownloadedTracksSource = null;
      _notify();
    },
    onError: (error, stackTrace) => AppLog.instance.warning(
      'library',
      '读取搜索歌词失败，继续搜索其他歌曲',
      detail: '$error\n$stackTrace',
    ),
  );
  List<DownloadedTrack>? _visibleDownloadedTracksSource;
  String _visibleDownloadedTracksQuery = '';
  LibrarySortMode? _visibleDownloadedTracksSortMode;
  List<DownloadedTrack> _visibleDownloadedTracksCache = const [];
  List<DownloadedTrack>? _sortedDownloadedTracksSource;
  LibrarySortMode? _sortedDownloadedTracksSortMode;
  List<DownloadedTrack> _sortedDownloadedTracksCache = const [];

  List<PlayerItem> queue = [];
  int currentQueueIndex = -1;
  RepeatMode repeatMode = RepeatMode.none;
  bool shuffleEnabled = true;

  ValueListenable<int> get downloadProgressListenable =>
      downloads.progressListenable;

  ValueListenable<CloudSyncProgress?> get cloudSyncProgressListenable =>
      _cloudSyncProgressListenable;

  CloudSyncProgress? get cloudSyncProgress =>
      _cloudSyncProgressListenable.value;

  set cloudSyncProgress(CloudSyncProgress? value) {
    if (!_isDisposed) _cloudSyncProgressListenable.value = value;
  }

  bool get isReady => bootstrapStatus == AppBootstrapStatus.ready;

  void _notify() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  PlayerItem? get currentItem {
    if (currentQueueIndex < 0 || currentQueueIndex >= queue.length) {
      return null;
    }
    return queue[currentQueueIndex];
  }

  bool get canSwitchSource => sources.length > 1;

  PlaybackHealth get currentPlaybackHealth =>
      player.health.belongsTo(currentItem)
      ? player.health
      : const PlaybackHealth();

  String? get playbackStatusText => currentPlaybackHealth.error != null
      ? '播放中断，点击重试'
      : currentPlaybackHealth.buffering
      ? '正在缓冲…'
      : null;

  List<DownloadedTrack> get visibleDownloadedTracks {
    if (downloadedTracks.length < backgroundLibraryThreshold) {
      _releaseLargeLibraryView();
    }
    final normalizedQuery = LibrarySearch.normalize(libraryQuery);
    if (identical(_visibleDownloadedTracksSource, downloadedTracks) &&
        _visibleDownloadedTracksQuery == normalizedQuery &&
        _visibleDownloadedTracksSortMode == librarySortMode) {
      return _visibleDownloadedTracksCache;
    }

    if (downloadedTracks.length >= backgroundLibraryThreshold) {
      final request = (downloadedTracks, normalizedQuery, librarySortMode);
      if (_completedLibraryView != request) {
        _requestLibraryView(request);
        // Sorting the same result set may keep the old order while work runs;
        // a different query or library must never show stale matches.
        if (identical(_completedLibraryView?.$1, downloadedTracks) &&
            _completedLibraryView?.$2 == normalizedQuery) {
          return _visibleDownloadedTracksCache;
        }
        return const [];
      }
      final result = _libraryQueryResult!;
      final filtered = List<DownloadedTrack>.unmodifiable([
        for (final index in result.order)
          if (normalizedQuery.isEmpty ||
              result.metadataPaths.contains(downloadedTracks[index].path) ||
              _libraryLyricsSearch.matchesCurrent(
                downloadedTracks[index],
                normalizedQuery,
              ))
            downloadedTracks[index],
      ]);
      _visibleDownloadedTracksSource = downloadedTracks;
      _visibleDownloadedTracksQuery = normalizedQuery;
      _visibleDownloadedTracksSortMode = librarySortMode;
      return _visibleDownloadedTracksCache = filtered;
    }

    final sorted = _sortedDownloadedTracks;
    final filtered = normalizedQuery.isEmpty
        ? sorted
        : List<DownloadedTrack>.unmodifiable(
            sorted.where((track) {
              return _librarySearchIndexFor(
                    track,
                  ).matchesNormalizedQuery(normalizedQuery) ||
                  _libraryLyricsSearch.matches(track, normalizedQuery);
            }),
          );

    _visibleDownloadedTracksSource = downloadedTracks;
    _visibleDownloadedTracksQuery = normalizedQuery;
    _visibleDownloadedTracksSortMode = librarySortMode;
    _visibleDownloadedTracksCache = filtered;
    return filtered;
  }

  List<DownloadedTrack> get _sortedDownloadedTracks {
    // Query changes and incremental lyric matches do not change ordering.
    // Library edits replace the source list and invalidate both caches.
    if (identical(_sortedDownloadedTracksSource, downloadedTracks) &&
        _sortedDownloadedTracksSortMode == librarySortMode) {
      return _sortedDownloadedTracksCache;
    }

    final sorted = List<DownloadedTrack>.of(downloadedTracks);
    sorted.sort((a, b) {
      return switch (librarySortMode) {
        LibrarySortMode.downloadedAtDesc => b.downloadedAt.compareTo(
          a.downloadedAt,
        ),
        LibrarySortMode.titleAsc => _compareText(a.title, b.title),
        LibrarySortMode.artistAsc => _compareText(
          a.artist.isEmpty ? '未知歌手' : a.artist,
          b.artist.isEmpty ? '未知歌手' : b.artist,
        ),
      };
    });

    _sortedDownloadedTracksSource = downloadedTracks;
    _sortedDownloadedTracksSortMode = librarySortMode;
    _sortedDownloadedTracksCache = List<DownloadedTrack>.unmodifiable(sorted);
    return _sortedDownloadedTracksCache;
  }

  List<DownloadedTrack> get favoriteTracks =>
      _tracksForPaths(myMusic.favoriteTrackPaths);

  List<DownloadedTrack> get recentTracks => _tracksForPaths(
    myMusic.recentPlaybacks.map((playback) => playback.trackPath),
  );

  List<DownloadedTrack> tracksForPlaylist(String playlistId) {
    final playlist = playlistById(playlistId);
    return playlist == null
        ? const <DownloadedTrack>[]
        : _tracksForPaths(playlist.trackPaths);
  }

  MusicPlaylist? playlistById(String playlistId) {
    for (final playlist in myMusic.playlists) {
      if (playlist.id == playlistId) {
        return playlist;
      }
    }
    return null;
  }

  bool isFavorite(DownloadedTrack track) {
    final paths = myMusic.favoriteTrackPaths;
    if (!identical(_favoriteTrackPathsSource, paths)) {
      _favoriteTrackPathKeys = paths.map(_trackPathKey).toSet();
      _favoriteTrackPathsSource = paths;
    }
    return _favoriteTrackPathKeys.contains(_trackPathKey(track.path));
  }

  bool isTrackInPlaylist(String playlistId, DownloadedTrack track) {
    final playlist = playlistById(playlistId);
    if (playlist == null) {
      return false;
    }
    final key = _trackPathKey(track.path);
    return playlist.trackPaths.any((path) => _trackPathKey(path) == key);
  }

  Map<String, DownloadedTrack> get _downloadedTracksByPath {
    // Library edits replace the list, as with the visible-tracks cache.
    if (!identical(_downloadedTracksByPathSource, downloadedTracks)) {
      _downloadedTracksByPathCache = {
        for (final track in downloadedTracks) _trackPathKey(track.path): track,
      };
      _downloadedTracksByPathSource = downloadedTracks;
    }
    return _downloadedTracksByPathCache;
  }

  List<DownloadedTrack> _tracksForPaths(Iterable<String> paths) {
    final tracksByPath = _downloadedTracksByPath;
    final result = <DownloadedTrack>[];
    final seen = <String>{};
    for (final path in paths) {
      final key = _trackPathKey(path);
      final track = tracksByPath[key];
      if (track != null && seen.add(key)) {
        result.add(track);
      }
    }
    return List<DownloadedTrack>.unmodifiable(result);
  }

  Future<void> bootstrap() {
    if (_isDisposed || isReady) {
      return Future<void>.value();
    }
    final activeOperation = _bootstrapOperation;
    if (activeOperation != null) {
      return activeOperation;
    }

    late final Future<void> operation;
    operation = _runBootstrap().whenComplete(() {
      if (identical(_bootstrapOperation, operation)) {
        _bootstrapOperation = null;
      }
    });
    _bootstrapOperation = operation;
    return operation;
  }

  Future<void> _runBootstrap() async {
    _startupMaintenanceReady = false;
    bootstrapStatus = AppBootstrapStatus.loading;
    bootstrapError = null;
    _notify();
    try {
      settings = await storage.loadSettings();
      if (_isDisposed) {
        return;
      }
      await player.setVolume(settings!.volume.clamp(0, 100).toDouble());
      if (_isDisposed) {
        return;
      }
      final restoredData = await Future.wait<Object>([
        storage.loadMyMusic(),
        storage.loadDownloadedTracks(),
        storage.loadDownloadTasks(),
        storage.loadPlayerQueue(),
        storage.loadPendingAlbumMatches(),
      ]);
      if (_isDisposed) {
        return;
      }
      myMusic = restoredData[0] as MyMusicData;
      downloadedTracks = restoredData[1] as List<DownloadedTrack>;
      if (downloadedTracks.isNotEmpty &&
          downloadedTracks.length < backgroundLibraryThreshold) {
        unawaited(_pinyinCache.load());
      }
      if (_resolvePendingPlaylistTracks()) await _saveMyMusic();
      downloadTasks = restoredData[2] as List<DownloadTask>;
      final savedQueue = restoredData[3] as SavedPlayerQueue;
      final restoredPendingMatches = restoredData[4] as List<PendingAlbumMatch>;
      pendingAlbumMatches = _validRestoredPendingAlbumMatches(
        restoredPendingMatches,
      );
      final removedStalePendingMatches =
          pendingAlbumMatches.length != restoredPendingMatches.length;
      await _restoreDownloadTasks();
      if (_isDisposed) {
        return;
      }
      queue = savedQueue.items;
      currentQueueIndex = savedQueue.normalizedCurrentIndex;
      shuffleEnabled = savedQueue.shuffleEnabled;
      selectedIndex = settings!.defaultStartupPageIndex == 2 ? 2 : 0;
      final startupItem = settings!.autoPlayOnStartup ? currentItem : null;
      bootstrapStatus = AppBootstrapStatus.ready;
      AppLog.instance.info(
        'bootstrap',
        '应用数据加载完成',
        detail:
            'tracks=${downloadedTracks.length}, queue=${queue.length}, '
            'downloads=${downloadTasks.length}, '
            'pendingAlbums=${pendingAlbumMatches.length}',
      );
      _notify();
      if (removedStalePendingMatches) {
        unawaited(_savePendingAlbumMatchesBestEffort());
      }
      unawaited(_syncAndroidMediaControls(force: true));
      if (_preparingToExit) return;
      unawaited(
        _startupWork.start(
          firstFrame: waitForStartupFrame,
          primary: () async {
            if (startupItem != null && !_preparingToExit) {
              await _openCurrentItemForPlayback();
            }
          },
          maintenance: [
            () async => _scheduleDownloads(),
            () async {
              for (final task in downloadTasks.toList()) {
                if (_preparingToExit || _isDisposed) return;
                if (task.status == DownloadStatus.completed &&
                    task.libraryPending) {
                  await _importCompletedDownload(task.id);
                }
              }
            },
            _hydrateDownloadedTracksInBackground,
            () async {
              _startupMaintenanceReady = true;
              _scheduleDeferredAlbumWrites();
              _scheduleMetadataTagWrites();
            },
            _restoreCloudAndSync,
          ],
        ),
      );
    } catch (error, stackTrace) {
      if (_isDisposed) {
        return;
      }
      bootstrapStatus = AppBootstrapStatus.error;
      bootstrapError = error is StorageRecoveryException
          ? error.message
          : '应用数据加载失败，请检查存储权限后重试。';
      AppLog.instance.error(
        'bootstrap',
        '应用初始化失败',
        error: error,
        stackTrace: stackTrace,
      );
      _notify();
    }
  }

  Future<void> prepareForExit({bool strict = false}) async {
    _preparingToExit = true;
    _startupWork.cancel();
    _playbackRequestGeneration++;
    _albumMatchCancelRequested = true;
    await player.pause();
    await _bootstrapOperation;
    await _startupWork.done;
    for (final task in downloadTasks.toList()) {
      if (task.status == DownloadStatus.downloading ||
          task.status == DownloadStatus.queued) {
        pauseDownload(task.id);
      }
    }
    await downloads.waitForIdle();
    await _cloudSyncOperation;
    await flushPendingWrites(strict: strict);
  }

  void cancelUpdateExit() {
    _preparingToExit = false;
  }

  Future<void> flushPendingWrites({bool strict = false}) async {
    Object? firstError;
    final scan = _libraryScanOperation;
    if (scan != null) await scan;
    final batch = _libraryBatchOperation;
    if (batch != null) await batch;
    await Future.wait(_downloadImportOperations.values.toList());
    final albumMatchCompletion = _albumMatchCompletion;
    if (albumMatchCompletion != null) {
      _albumMatchCancelRequested = true;
      try {
        await albumMatchCompletion;
      } catch (error, stackTrace) {
        AppLog.instance.error(
          'storage',
          '退出前停止专辑匹配失败',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    if (_isDisposed) {
      await _automaticAlbumMatchQueue;
    }
    final automaticAlbumWork = _activeAutomaticAlbumMatch;
    if (automaticAlbumWork != null) await automaticAlbumWork;
    try {
      await preferences.flush();
    } catch (error, stackTrace) {
      firstError ??= error;
      AppLog.instance.error(
        'storage',
        '退出前保存设置失败',
        error: error,
        stackTrace: stackTrace,
      );
    }

    final pendingWrites = <Future<void>>[
      _pinyinCache.flush(),
      _lyricsCache.flush(),
      ?_metadataTagWriteOperation,
      _downloadedTracksSaveQueue.flush(),
      _myMusicSaveQueue.flush(),
      downloads.flush(),
      _pendingAlbumMatchesSaveQueue.flush(),
      _playerQueueSaveQueue.flush(),
    ];
    await Future.wait(
      pendingWrites.map((write) async {
        try {
          await write;
        } catch (error, stackTrace) {
          firstError ??= error;
          AppLog.instance.error(
            'storage',
            '等待待处理数据写入失败',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }),
    );
    try {
      // Also wait for direct settings saves already running in StorageService.
      await storage.flushPendingWrites();
      if (strict) {
        // Retry complete snapshots: an earlier background save may already have
        // failed and drained its queue before the user requested an upgrade.
        await Future.wait([
          if (settings != null) preferences.saveCurrent(),
          _saveDownloadedTracks(),
          _saveMyMusic(),
          _saveDownloadTasks(),
          _savePendingAlbumMatches(),
          _saveQueueState(),
        ]);
        await storage.flushPendingWrites();
      }
    } catch (error, stackTrace) {
      firstError ??= error;
      AppLog.instance.error(
        'storage',
        '等待存储写入失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    await AppLog.instance.flush();
    if (strict && firstError != null) {
      throw const FormatException('保存数据失败，已取消升级，请检查磁盘或存储权限后重试');
    }
  }

  void _handlePlayerChanged() {
    unawaited(_captureCurrentTrackDuration());
    unawaited(_syncAndroidMediaControls());
    _notify();
    _scheduleDeferredAlbumWrites();
    _scheduleMetadataTagWrites();
  }

  void _handlePlayerPositionChanged() {
    unawaited(_syncAndroidMediaControls());
    _maybePrefetchUpcomingTrack();
  }

  Future<void> _handleAndroidMediaControl(
    String action,
    Duration? position,
  ) async {
    if (_isDisposed || _preparingToExit) return;
    await bootstrap();
    if (_isDisposed || _preparingToExit || !isReady) return;
    switch (action) {
      case 'play':
        await _playCurrentItem();
        break;
      case 'pause':
        await player.pause();
        break;
      case 'stop':
        await _stopPlayback();
        break;
      case 'toggle':
        await togglePlayPause();
        break;
      case 'previous':
        await playPrevious();
        break;
      case 'next':
        await playNext();
        break;
      case 'seek':
        if (position != null) {
          await seekTo(position);
        }
        break;
    }
    await _syncAndroidMediaControls(force: true);
  }

  @visibleForTesting
  Future<void> handleBluetoothAudioRouteChanged() async {
    if (!player.isPlaying) {
      AppLog.instance.info('bluetooth', '蓝牙音频路由变化，当前未播放');
      return;
    }
    AppLog.instance.info('bluetooth', '蓝牙音频断开或切换，自动暂停播放');
    await player.pause();
  }

  Future<void> _handleMediaProperty(String property, Object value) async {
    if (_isDisposed || _preparingToExit) return;
    await bootstrap();
    if (_isDisposed || _preparingToExit || !isReady) return;
    switch (property) {
      case 'Volume':
        await setVolume((value as num).toDouble() * 100);
        break;
      case 'Shuffle':
        if (shuffleEnabled != value) toggleShuffleMode();
        break;
      case 'LoopStatus':
        repeatMode = switch (value) {
          'Track' => RepeatMode.one,
          'Playlist' => RepeatMode.all,
          _ => RepeatMode.none,
        };
        _notify();
        break;
    }
    await _syncAndroidMediaControls(force: true);
  }

  Future<void> _syncAndroidMediaControls({bool force = false}) async {
    if (_isDisposed || !AndroidMediaControlsService.isSupported) {
      return;
    }
    final item = currentItem;
    if (item == null) {
      if (_lastMediaControlsSignature != 'hidden' || force) {
        _lastMediaControlsSignature = 'hidden';
        await AndroidMediaControlsService.hide();
      }
      await AndroidMediaControlsService.updateState(
        volume: settings?.volume ?? 100,
        shuffle: shuffleEnabled,
        loopStatus: switch (repeatMode) {
          RepeatMode.one => 'Track',
          RepeatMode.all => 'Playlist',
          RepeatMode.none => 'None',
        },
      );
      return;
    }

    final positionBucket = player.isPlaying
        ? player.position.inSeconds ~/ 5
        : player.position.inSeconds;
    final canPlayPrevious =
        queue.length > 1 &&
        (currentQueueIndex > 0 || repeatMode == RepeatMode.all);
    final canPlayNext = queue.isNotEmpty;
    final signature = [
      item.id,
      item.title,
      item.artist,
      item.album,
      item.coverFilePath ?? '',
      player.isPlaying,
      player.duration.inMilliseconds,
      positionBucket,
      canPlayPrevious,
      canPlayNext,
      settings?.volume ?? 100,
      shuffleEnabled,
      repeatMode,
      player.isOpened(item),
    ].join('|');
    if (!force && signature == _lastMediaControlsSignature) {
      return;
    }
    _lastMediaControlsSignature = signature;
    await AndroidMediaControlsService.update(
      item: item,
      isPlaying: player.isPlaying,
      position: player.position,
      duration: player.duration,
      canPlayPrevious: canPlayPrevious,
      canPlayNext: canPlayNext,
      volume: settings?.volume ?? 100,
      shuffle: shuffleEnabled,
      loopStatus: switch (repeatMode) {
        RepeatMode.one => 'Track',
        RepeatMode.all => 'Playlist',
        RepeatMode.none => 'None',
      },
      isOpened: player.isOpened(item),
    );
  }

  @override
  void dispose() {
    updates?.dispose();
    // A failed bootstrap never committed the restored tasks to memory.
    if (_bootstrapOperation == null &&
        bootstrapStatus != AppBootstrapStatus.error) {
      unawaited(_persistDownloadTasksBestEffort());
    }
    unawaited(flushPendingWrites());
    _isDisposed = true;
    _pinyinCache.close();
    _lyricsCache.close();
    _startupWork.cancel();
    _songFiles.dispose();
    _libraryLyricsSearch.dispose();
    _libraryQueryWorker.dispose();
    _albumMatchCancelRequested = true;
    downloads.removeListener(_notify);
    downloads.dispose();
    AndroidMediaControlsService.setHandler(null);
    AndroidMediaControlsService.setPropertyHandler(null);
    AudioRouteService.setBluetoothRouteChangedHandler(null);
    unawaited(AndroidMediaControlsService.hide());
    preferences.removeListener(_handlePreferencesChanged);
    preferences.saveState.removeListener(_handleSettingsSaveState);
    preferences.dispose();
    onlineSearch.removeListener(_notify);
    onlineSearch.dispose();
    player.onChanged = null;
    player.positionListenable.removeListener(_handlePlayerPositionChanged);
    player.onCompleted = null;
    _cloudSyncProgressListenable.dispose();
    unawaited(audioCache.dispose());
    if (_ownsDownloadDio) {
      _downloadDio.close(force: true);
    }
    unawaited(player.dispose());
    super.dispose();
  }
}

class _LocalAudioMetadata {
  const _LocalAudioMetadata({
    this.title,
    this.artist,
    this.album,
    this.coverFilePath,
  });

  final String? title;
  final String? artist;
  final String? album;
  final String? coverFilePath;
}

class _HydratedTrack {
  const _HydratedTrack({required this.original, required this.updated});

  final DownloadedTrack original;
  final DownloadedTrack updated;
}

class _ParsedTrackFileName {
  const _ParsedTrackFileName({required this.title, required this.artist});

  final String title;
  final String artist;
}

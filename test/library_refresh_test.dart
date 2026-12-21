import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:qingting/anyshare_auth.dart';
import 'package:qingting/anyshare_client.dart';
import 'package:qingting/app_controller.dart';
import 'package:qingting/cloud_sync_service.dart';
import 'package:qingting/id3_lyrics_embedder.dart';
import 'package:qingting/models.dart';
import 'package:qingting/music_source.dart';
import 'package:qingting/pending_album_match.dart';
import 'package:qingting/player_service.dart';
import 'package:qingting/song_metadata.dart';
import 'package:qingting/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Directory music;
  late StorageService storage;
  late _Player player;
  late AppController controller;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('qingting-library-refresh-');
    music = await Directory(p.join(root.path, 'music')).create();
    storage = StorageService(
      supportDirectory: Directory(p.join(root.path, 'data')),
    );
    player = _Player();
  });
  tearDown(() async {
    controller.dispose();
    await controller.flushPendingWrites();
    await root.delete(recursive: true);
  });

  AppController create({
    CloudSyncService? cloud,
    StorageService? customStorage,
  }) {
    controller = AppController(
      source: _Source(),
      storage: customStorage ?? storage,
      player: player,
      cloudSyncService: cloud,
    );
    controller.settings = AppSettings(
      downloadDirectory: music.path,
      cloudFolderId: 'root',
    );
    controller.cloudConnected = true;
    return controller;
  }

  DownloadedTrack track(String name, {String? path}) => DownloadedTrack(
    id: name,
    title: name,
    artist: 'Artist',
    path: path ?? p.join(music.path, '$name.m4a'),
    format: 'm4a',
    downloadedAt: DateTime(2026),
    sourceUrl: 'https://example.test/$name',
  );
  PlayerItem item(DownloadedTrack track) => PlayerItem(
    id: track.id,
    title: track.title,
    artist: track.artist,
    uri: File(track.path).uri.toString(),
    localPath: track.path,
  );

  test('startup syncs without importing unrelated local files', () async {
    final cloud = _Cloud();
    cloud.result.complete(
      const CloudSyncResult(uploaded: 0, downloaded: 0, skipped: 0),
    );
    create(cloud: cloud);
    await storage.saveSettings(
      controller.settings!.copyWith(cloudSyncEnabled: true),
    );
    FlutterSecureStorage.setMockInitialValues({
      'anyshare.oauth.client':
          '{"id":"test-client","secret":"test-secret","clientType":"web"}',
      'anyshare.oauth.token':
          '{"accessToken":"test-access","refreshToken":"test-refresh",'
          '"expiresAt":"2026-01-01T00:00:00Z"}',
    });
    addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
    final existing = track('existing');
    final unimported = track('unimported');
    await File(existing.path).writeAsBytes([1]);
    await File(unimported.path).writeAsBytes([1]);
    await storage.saveDownloadedTracks([existing]);
    controller.cloudConnected = false;

    await controller.bootstrap();
    await controller.startupMaintenanceDone;

    expect(controller.isReady, isTrue);
    expect(controller.cloudConnected, isTrue);
    expect(cloud.started.isCompleted, isTrue);
    expect(controller.downloadedTracks.single.path, existing.path);
    await controller.playDownloaded(controller.downloadedTracks.single);
    expect(player.openedItem?.localPath, existing.path);
    expect(await controller.scanCurrentDownloadDirectory(), 1);
    expect(controller.downloadedTracks.map((song) => song.path), [
      unimported.path,
      existing.path,
    ]);
  });

  for (final action in ['local', 'queue', 'next', 'collection', 'random']) {
    for (final fails in [false, true]) {
      test('$action plays during cloud sync (failure=$fails)', () async {
        final blocked = _BlockedStorage(Directory(p.join(root.path, 'data')));
        final cloud = _Cloud();
        create(cloud: cloud, customStorage: blocked);
        final song = track('playable');
        await File(song.path).writeAsBytes([1]);
        controller.downloadedTracks = [song];
        controller.queue = [item(song)];
        final syncing = controller.syncCloud();
        await cloud.started.future;
        await File(p.join(music.path, 'new.mp3')).writeAsBytes(
          Id3LyricsEmbedder.embedMetadataBytes(
            [255, 251, 144, 100],
            title: 'New',
            artist: 'Artist',
            cover: Id3CoverImage(
              mimeType: 'image/jpeg',
              bytes: Uint8List.fromList([1, 2, 3]),
            ),
          ),
        );
        final playback = switch (action) {
          'queue' => controller.playQueueAt(0),
          'next' => controller.queueDownloadedNext(song),
          'collection' => controller.playDownloadedCollection([song]),
          'random' => controller.startRandomLibraryPlayback(),
          _ => controller.playDownloaded(song),
        };
        try {
          await playback.timeout(const Duration(seconds: 2));
          expect(controller.isCloudSyncing, isTrue);
          expect(player.openedItem?.localPath, song.path);
          expect(controller.playbackFailure, isNull);
        } finally {
          if (fails) {
            cloud.result.completeError(StateError('sync failed'));
          } else {
            cloud.result.complete(
              const CloudSyncResult(uploaded: 0, downloaded: 0, skipped: 0),
            );
          }
          blocked.release.complete();
          await syncing;
        }
      });
    }
  }

  for (final action in ['local', 'queue', 'next', 'collection', 'random']) {
    test('clearing the queue cancels $action waiting for its file', () async {
      final cloud = _Cloud();
      create(cloud: cloud);
      final song = track('waiting');
      await File(song.path).writeAsBytes([1]);
      controller.downloadedTracks = [song];
      controller.queue = [item(song)];
      final syncing = controller.syncCloud();
      await cloud.started.future;
      final writing = Completer<void>();
      final mutation = cloud.localFiles!.write!(
        song.path,
        () => writing.future,
      );
      final playback = switch (action) {
        'queue' => controller.playQueueAt(0),
        'next' => controller.queueDownloadedNext(song),
        'collection' => controller.playDownloadedCollection([song]),
        'random' => controller.startRandomLibraryPlayback(),
        _ => controller.playDownloaded(song),
      };
      await controller.clearQueue();
      writing.complete();
      expect(await mutation, isTrue);
      cloud.result.complete(
        const CloudSyncResult(uploaded: 0, downloaded: 0, skipped: 0),
      );
      await Future.wait([syncing, playback]);
      expect(player.openedItem, isNull);
      expect(controller.queue, isEmpty);
    });
  }

  test(
    'collection starts while a later file is locked and skips a missing song',
    () async {
      final cloud = _Cloud();
      create(cloud: cloud);
      final first = track('first'),
          missing = track('missing'),
          last = track('last');
      controller.downloadedTracks = [first, missing, last];
      await File(first.path).create();
      await File(last.path).create();
      final sync = controller.syncCloud();
      await cloud.started.future;
      final release = Completer<void>();
      final write = cloud.localFiles!.write!(last.path, () => release.future);
      try {
        await controller
            .playDownloadedCollection(controller.downloadedTracks)
            .timeout(const Duration(seconds: 2));
        expect(player.openedItem?.localPath, first.path);
        expect(controller.queue.map((item) => item.id), [
          'first',
          'missing',
          'last',
        ]);
      } finally {
        release.complete();
        await write;
        cloud.result.complete(
          const CloudSyncResult(uploaded: 0, downloaded: 0, skipped: 0),
        );
        await sync;
      }
      await controller.playNext();
      expect(player.openedItem?.localPath, last.path);
      expect(controller.queue.map((item) => item.id), ['first', 'last']);
    },
  );

  test(
    'switching songs discards a late sidecar read without delaying audio',
    () async {
      create();
      final first = track('first'),
          next = track('next').copyWith(metadataLyrics: 'Second lyric');
      await File(first.path).create();
      await File(next.path).create();
      controller.downloadedTracks = [first, next];
      final firstSidecar = p.setExtension(first.path, '.lrc');
      final delayed = _DelayedLyricsFile();
      final parent = Zone.current;
      await IOOverrides.runZoned(
        () async {
          final opening = controller.playDownloaded(first);
          try {
            await delayed.started.future.timeout(const Duration(seconds: 2));
            expect(player.openedItem?.localPath, first.path);
            await controller.playDownloaded(next);
            expect(controller.currentItem?.lyrics, 'Second lyric');
          } finally {
            delayed.result.complete('Late first lyric');
            await opening;
          }
          expect(player.openedItem?.localPath, next.path);
          expect(controller.currentItem?.lyrics, 'Second lyric');
        },
        createFile: (path) =>
            path == firstSidecar ? delayed : parent.run(() => File(path)),
      );
    },
  );

  test(
    'scan removes missing records and collection references even with no new songs',
    () async {
      create();
      final keep = track('keep'), gone = track('gone');
      final outside = track(
        'outside',
        path: p.join(root.path, 'other', 'outside.m4a'),
      );
      await File(keep.path).writeAsBytes([1, 2, 3]);
      controller.downloadedTracks = [gone, keep, outside];
      controller.myMusic = MyMusicData(
        favoriteTrackPaths: [gone.path, keep.path],
        playlists: [
          MusicPlaylist(
            id: 'playlist',
            name: 'Playlist',
            trackPaths: [gone.path, keep.path],
            createdAt: DateTime(2026),
          ),
        ],
        recentPlaybacks: [
          RecentPlayback(trackPath: gone.path, playedAt: DateTime(2026)),
        ],
      );
      controller.pendingAlbumMatches = [
        PendingAlbumMatch(
          trackId: gone.id,
          trackPath: gone.path,
          title: gone.title,
          artist: gone.artist,
          candidates: [],
        ),
      ];
      controller.queue = [item(gone), item(keep)];
      controller.currentQueueIndex = 0;
      player.isPlaying = true;
      controller.libraryQuery = 'gone';
      expect(controller.visibleDownloadedTracks, [gone]);
      expect(controller.favoriteTracks, [gone, keep]);

      expect(await controller.scanCurrentDownloadDirectory(), 0);
      expect(controller.downloadedTracks, [keep, outside]);
      expect(controller.visibleDownloadedTracks, isEmpty);
      expect(controller.favoriteTracks, [keep]);
      expect(controller.tracksForPlaylist('playlist'), [keep]);
      expect(controller.recentTracks, isEmpty);
      expect(controller.pendingAlbumMatches, isEmpty);
      expect(controller.queue.single.localPath, keep.path);
      expect(controller.currentQueueIndex, 0);
      expect(player.stops, 1);
      expect((await storage.loadDownloadedTracks()).map((track) => track.id), [
        'keep',
        'outside',
      ]);
      expect((await storage.loadMyMusic()).favoriteTrackPaths, [keep.path]);
      expect(
        (await storage.loadPlayerQueue()).items.single.localPath,
        keep.path,
      );
      expect(controller.globalMessage, contains('清理 1 首'));
    },
  );

  test(
    'scan imports additions and removes deleted files in one refresh',
    () async {
      create();
      controller.downloadedTracks = [track('gone')];
      final added = await File(
        p.join(music.path, 'Artist - added.m4a'),
      ).writeAsBytes([1]);
      expect(await controller.scanCurrentDownloadDirectory(), 1);
      expect(controller.downloadedTracks.single.path, added.path);
      expect((await storage.loadDownloadedTracks()).single.path, added.path);
    },
  );

  test(
    'a scan with no file changes still refreshes cached views and notifies completion',
    () async {
      create();
      final keep = track('keep');
      await File(keep.path).writeAsBytes([1]);
      controller.downloadedTracks = [keep];
      final before = controller.visibleDownloadedTracks;
      var completed = false;
      controller.addListener(() {
        if (!controller.isScanningDownloadDirectory) completed = true;
      });
      expect(await controller.scanCurrentDownloadDirectory(), 0);
      expect(controller.visibleDownloadedTracks, [keep]);
      expect(identical(before, controller.visibleDownloadedTracks), isFalse);
      expect(completed, isTrue);
    },
  );

  test(
    'an unavailable download directory does not erase library records',
    () async {
      create();
      final keep = track('keep');
      controller.downloadedTracks = [keep];
      await music.delete();
      expect(await controller.scanCurrentDownloadDirectory(), 0);
      expect(controller.downloadedTracks, [keep]);
      expect(controller.globalMessage, contains('目录不存在'));
    },
  );

  test(
    'scan retains a record whose missing file belongs to an unfinished download',
    () async {
      create();
      final pending = track('pending');
      controller.downloadedTracks = [pending];
      controller.downloadTasks = [
        DownloadTask(
          id: 'pending',
          track: pending.toTrackResult(),
          candidate: const AudioCandidate(
            url: 'https://example.test/song.m4a',
            format: 'm4a',
          ),
          status: DownloadStatus.paused,
          progress: 0,
          savePath: pending.path,
        ),
      ];
      expect(await controller.scanCurrentDownloadDirectory(), 0);
      expect(controller.downloadedTracks, [pending]);
    },
  );

  for (final fails in [false, true]) {
    test(
      'sync refreshes stale local records even when its deletion list is empty (failure=$fails)',
      () async {
        final cloud = _Cloud();
        create(cloud: cloud);
        final gone = track('gone');
        await File(gone.path).writeAsBytes([1]);
        controller.downloadedTracks = [gone];
        expect(controller.visibleDownloadedTracks, [gone]);
        final syncing = controller.syncCloud();
        await cloud.started.future;
        await File(gone.path).delete();
        if (fails) {
          cloud.result.completeError(
            StateError('sync interrupted after deletion'),
          );
        } else {
          cloud.result.complete(
            const CloudSyncResult(uploaded: 0, downloaded: 0, skipped: 0),
          );
        }
        await syncing;
        expect(controller.downloadedTracks, isEmpty);
        expect(controller.visibleDownloadedTracks, isEmpty);
        expect(await storage.loadDownloadedTracks(), isEmpty);
        expect(controller.isCloudSyncing, isFalse);
        expect(
          controller.cloudSyncError,
          fails ? contains('sync interrupted') : isNull,
        );
      },
    );
  }

  test(
    'flushing writes waits for a pending directory scan to save its result',
    () async {
      final blocked = _BlockedStorage(Directory(p.join(root.path, 'data')));
      create(customStorage: blocked);
      final file = File(p.join(music.path, 'covered.mp3'));
      await file.writeAsBytes(
        Id3LyricsEmbedder.embedMetadataBytes(
          [255, 251, 144, 100],
          cover: Id3CoverImage(
            mimeType: 'image/png',
            bytes: Uint8List.fromList([1, 2, 3]),
          ),
        ),
      );
      final scanning = controller.scanCurrentDownloadDirectory();
      await blocked.started.future;
      final playable = track('playable');
      await File(playable.path).writeAsBytes([1]);
      controller.downloadedTracks = [playable];
      try {
        await controller
            .playDownloaded(playable)
            .timeout(const Duration(seconds: 2));
        expect(player.openedItem?.localPath, playable.path);
        expect(controller.isScanningDownloadDirectory, isTrue);
      } catch (_) {
        blocked.release.complete();
        await scanning;
        rethrow;
      }
      var flushed = false;
      final flushing = controller.flushPendingWrites().then(
        (_) => flushed = true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(flushed, isFalse);
      blocked.release.complete();
      await scanning;
      await flushing;
      expect(
        (await blocked.loadDownloadedTracks()).map((track) => track.path),
        unorderedEquals([file.path, playable.path]),
      );
    },
  );

  test(
    'sync waits for an earlier manual scan and then scans the completed sync again',
    () async {
      final blocked = _BlockedStorage(Directory(p.join(root.path, 'data')));
      final cloud = _Cloud();
      create(cloud: cloud, customStorage: blocked);
      final gone = track('gone');
      await File(gone.path).writeAsBytes([1]);
      controller.downloadedTracks = [gone];
      final covered = File(p.join(music.path, 'covered.mp3'));
      await covered.writeAsBytes(
        Id3LyricsEmbedder.embedMetadataBytes(
          [255, 251, 144, 100],
          cover: Id3CoverImage(
            mimeType: 'image/png',
            bytes: Uint8List.fromList([1, 2, 3]),
          ),
        ),
      );
      final scanning = controller.scanCurrentDownloadDirectory();
      await blocked.started.future;
      final syncing = controller.syncCloud();
      await cloud.started.future;
      await File(gone.path).delete();
      final added = await File(
        p.join(music.path, 'cloud.m4a'),
      ).writeAsBytes([1]);
      cloud.result.complete(
        const CloudSyncResult(uploaded: 0, downloaded: 1, skipped: 0),
      );
      blocked.release.complete();
      await scanning;
      await syncing;
      expect(
        controller.downloadedTracks.map((track) => track.path),
        unorderedEquals([covered.path, added.path]),
      );
      expect(controller.isScanningDownloadDirectory, isFalse);
      expect(controller.isCloudSyncing, isFalse);
    },
  );
}

class _DelayedLyricsFile extends Fake implements File {
  final started = Completer<void>();
  final result = Completer<String>();
  @override
  Future<bool> exists() async => true;
  @override
  Future<String> readAsString({Encoding encoding = utf8}) {
    started.complete();
    return result.future;
  }
}

class _Player extends Fake implements PlaybackService {
  PlayerItem? openedItem;
  @override
  Future<void> open(PlayerItem item) async {
    openedItem = item;
    isPlaying = true;
  }

  @override
  PlaybackHealth health = const PlaybackHealth();

  final _position = ValueNotifier(Duration.zero);
  @override
  VoidCallback? onChanged;
  @override
  VoidCallback? onCompleted;
  @override
  bool isPlaying = false;
  int stops = 0;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => Duration.zero;
  @override
  ValueListenable<Duration> get positionListenable => _position;
  @override
  bool isOpened(PlayerItem item) => false;
  @override
  Future<void> setVolume(double value) async {}
  @override
  Future<void> stop() async {
    stops++;
    isPlaying = false;
  }

  @override
  Future<void> dispose() async => _position.dispose();
}

class _Source extends Fake implements MusicSource {
  @override
  String get name => 'test';
}

class _Cloud extends CloudSyncService {
  _Cloud() : super(client: AnyShareClient(auth: AnyShareAuth()));
  final started = Completer<void>();
  final result = Completer<CloudSyncResult>();
  CloudSyncLocalFiles? localFiles;
  @override
  Future<CloudSyncResult> sync({
    required String cloudFolderId,
    required Directory localDirectory,
    Set<String> skipPaths = const {},
    Map<String, DateTime> downloadedAtByPath = const {},
    bool preferLocalOrder = false,
    Set<String>? onlyPaths,
    void Function(CloudSyncProgress)? onProgress,
    void Function(bool)? onDeletionPolicyLoaded,
    bool Function()? shouldStop,
    Future<LocalSongMetadata?> Function(String)? readLocalMetadata,
    Set<String> deferFilePaths = const {},
    CloudSyncLocalFiles? localFiles,
  }) {
    this.localFiles = localFiles;
    started.complete();
    return result.future;
  }
}

class _BlockedStorage extends StorageService {
  _BlockedStorage(Directory support) : super(supportDirectory: support);
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<String> cacheCoverImage(
    Id3CoverImage cover, {
    required String cacheKey,
  }) async {
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    return super.cacheCoverImage(cover, cacheKey: cacheKey);
  }
}

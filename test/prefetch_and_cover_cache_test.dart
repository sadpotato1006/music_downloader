import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qingting/app_controller.dart';
import 'package:qingting/audio_cache_service.dart';
import 'package:qingting/cover_cache_service.dart';
import 'package:qingting/models.dart';
import 'package:qingting/music_source.dart';
import 'package:qingting/player_service.dart';
import 'package:qingting/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'CoverCacheService deduplicates fetches, serves disk hits, and prunes over maxBytes',
    () async {
      final dir = Directory.systemTemp.createTempSync('qingting-cover-cache-');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      var fetches = 0;
      final gate = Completer<void>();
      final firstBytes = Uint8List.fromList(List<int>.filled(64, 0xAB));
      final secondBytes = Uint8List.fromList(List<int>.filled(64, 0xCD));

      final cache = CoverCacheService(
        directory: () async => dir,
        maxBytes: 80,
        fetcher: (url, _) async {
          fetches++;
          if (url.endsWith('/1.jpg')) {
            await gate.future;
            return firstBytes;
          }
          return secondBytes;
        },
      );

      final req1 = cache.getOrFetch('https://example.test/1.jpg');
      final req2 = cache.getOrFetch('https://example.test/1.jpg');
      gate.complete();
      final results = await Future.wait([req1, req2]);
      expect(fetches, 1);
      expect(results[0], isNotNull);
      expect(results[0]!.path, results[1]!.path);
      expect(results[0]!.readAsBytesSync(), firstBytes);
      expect(cache.peek('https://example.test/1.jpg')?.path, results[0]!.path);

      // Fresh instance reads the existing disk entry without fetching again.
      var secondInstanceFetches = 0;
      final reopened = CoverCacheService(
        directory: () async => dir,
        maxBytes: 80,
        fetcher: (_, _) async {
          secondInstanceFetches++;
          return firstBytes;
        },
      );
      final diskHit = await reopened.getOrFetch('https://example.test/1.jpg');
      expect(secondInstanceFetches, 0);
      expect(diskHit?.readAsBytesSync(), firstBytes);

      // Adding a second 64-byte cover exceeds maxBytes (80) and prunes oldest.
      final firstFile = results[0]!;
      firstFile.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 5)),
      );
      final secondFile = await cache.getOrFetch('https://example.test/2.jpg');
      expect(secondFile, isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(firstFile.existsSync(), isFalse);
      expect(secondFile!.existsSync(), isTrue);
    },
  );

  test(
    'AudioCacheService.prefetch warms upcoming online track and AppController triggers it within 20s of track end',
    () async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);
      final dir = Directory.systemTemp.createTempSync('qingting-prefetch-');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final fakeMp3 = Uint8List.fromList([
        0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ...List<int>.filled(4096, 0xFF),
      ]);
      var hits = 0;
      final hitCompleter = Completer<void>();
      server.listen((request) {
        hits++;
        request.response.headers.contentLength = fakeMp3.length;
        request.response.add(fakeMp3);
        unawaited(request.response.close());
        if (!hitCompleter.isCompleted) hitCompleter.complete();
      });

      final dio = Dio();
      final player = _FakePlaybackService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: StorageService(supportDirectory: dir),
        player: player,
        downloadDio: dio,
      );
      addTearDown(() async {
        controller.dispose();
        await server.close(force: true);
        dio.close(force: true);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });

      final nextUrl = 'http://127.0.0.1:${server.port}/next.mp3';
      final nextCandidate = AudioCandidate(url: nextUrl, format: 'mp3');
      final nextKey = AudioCacheService.trackKey(
        const TrackSearchResult(
          id: 't2',
          title: 'Next',
          artist: 'Artist',
          source: 'test',
          detailUrl: 'https://example.test/2',
        ),
        nextCandidate,
      );

      controller.queue = [
        const PlayerItem(
          id: 't1',
          title: 'Current',
          artist: 'Artist',
          uri: 'https://example.test/1.mp3',
        ),
        PlayerItem(
          id: 't2',
          title: 'Next',
          artist: 'Artist',
          uri: nextUrl,
          audioCacheKey: nextKey,
          audioCacheFormat: 'mp3',
        ),
      ];
      controller.currentQueueIndex = 0;
      player.isPlaying = true;
      player.duration = const Duration(seconds: 100);

      // More than 20s remaining: should NOT prefetch yet.
      await player.seek(const Duration(seconds: 50));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(hits, 0);

      // Within 20s remaining: triggers prefetch once.
      await player.seek(const Duration(seconds: 85));
      await hitCompleter.future.timeout(const Duration(seconds: 5));
      await player.seek(const Duration(seconds: 90));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(hits, 1);

      // Subsequent playbackUri reuses the warmed cache entry without re-fetching.
      final uri = await controller.audioCache.playbackUri(
        nextKey,
        nextCandidate,
      );
      expect(uri.host, '127.0.0.1');
      expect(hits, 1);
    },
  );
}

class _FakePlaybackService implements PlaybackService {
  @override
  PlaybackHealth health = const PlaybackHealth();

  final _position = ValueNotifier<Duration>(Duration.zero);

  @override
  ValueListenable<Duration> get positionListenable => _position;

  @override
  VoidCallback? onChanged;

  @override
  VoidCallback? onCompleted;

  @override
  bool isPlaying = false;

  @override
  Duration position = Duration.zero;

  @override
  Duration duration = Duration.zero;

  @override
  bool isOpened(PlayerItem item) => true;

  @override
  Future<void> open(PlayerItem item) async {}

  @override
  Future<void> play() async => isPlaying = true;

  @override
  Future<void> playOrPause() async => isPlaying = !isPlaying;

  @override
  Future<void> pause() async => isPlaying = false;

  @override
  Future<void> seek(Duration value) async {
    position = value;
    _position.value = value;
  }

  @override
  Future<void> setVolume(double value) async {}

  @override
  Future<void> stop() async => isPlaying = false;

  @override
  Future<void> dispose() async => _position.dispose();
}

class _FakeMusicSource implements MusicSource {
  @override
  String get name => 'test';

  @override
  Future<List<TrackSearchResult>> search(String keyword, {int page = 1}) async =>
      const [];

  @override
  Future<TrackDetail> loadDetail(TrackSearchResult result) {
    throw UnimplementedError();
  }

  @override
  Future<List<AudioCandidate>> resolveCandidates(TrackDetail detail) {
    throw UnimplementedError();
  }
}

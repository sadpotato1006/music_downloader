import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qingting/app_controller.dart';
import 'package:qingting/main.dart' as app;
import 'package:qingting/models.dart';
import 'package:qingting/music_source.dart';
import 'package:qingting/pending_album_match.dart';
import 'package:qingting/player_service.dart';
import 'package:qingting/storage_service.dart';

void main() {
  testWidgets(
    'desktop shortcuts control playback, volume, and tabs outside text fields',
    (tester) async {
      final player = _FakePlaybackService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: player,
      );
      addTearDown(controller.dispose);
      controller.preferences.restore(
        const AppSettings(downloadDirectory: '', volume: 96),
      );
      const track1 = PlayerItem(
        id: 't1',
        title: 'First',
        artist: 'Artist 1',
        uri: 'https://example.test/1.mp3',
      );
      const track2 = PlayerItem(
        id: 't2',
        title: 'Second',
        artist: 'Artist 2',
        uri: 'https://example.test/2.mp3',
      );
      controller.queue = [track1, track2];
      controller.currentQueueIndex = 0;
      await player.open(track1);

      await tester.pumpWidget(
        MaterialApp(
          home: app.HomeShell(
            controller: controller,
            enableDesktopShortcuts: true,
          ),
        ),
      );
      await tester.pump();

      // Space toggles play/pause.
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(player.playOrPauseCalls, 1);

      // Ctrl+ArrowRight plays next track, Ctrl+ArrowLeft plays previous track.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(controller.currentQueueIndex, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(controller.currentQueueIndex, 0);

      // Ctrl+ArrowUp increases volume by 5 clamped to 100.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(controller.settings!.volume, 100);
      expect(player.volumeCalls.last, 100);

      // Ctrl+ArrowDown decreases volume by 5.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(controller.settings!.volume, 95);
      expect(player.volumeCalls.last, 95);

      // Ctrl+M mutes and restores previous volume.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pump();
      expect(controller.settings!.volume, 0);
      expect(controller.isMuted, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await tester.pump();
      expect(controller.settings!.volume, 95);
      expect(controller.isMuted, isFalse);

      // Ctrl+1..4 switches tabs.
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await tester.pumpAndSettle();
      expect(controller.selectedIndex, 1);

      // Ctrl+F jumps to search tab and focuses the search field.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(controller.selectedIndex, 0);

      // Escape unfocuses the text field.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit4);
      await tester.pumpAndSettle();
      expect(controller.selectedIndex, 3);

      await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
      await tester.pumpAndSettle();
      expect(controller.selectedIndex, 0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

      // Focus search text field and verify shortcuts are ignored while editing.
      final textField = find.byType(TextField).first;
      await tester.tap(textField);
      await tester.pump();

      final previousPlayPauseCalls = player.playOrPauseCalls;
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(player.playOrPauseCalls, previousPlayPauseCalls);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(controller.selectedIndex, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await controller.preferences.flush();
    },
  );

  testWidgets('desktop mini player renders interactive progress and volume controls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    addTearDown(controller.dispose);
    controller.preferences.restore(
      const AppSettings(downloadDirectory: '', volume: 80),
    );
    const track = PlayerItem(
      id: 't1',
      title: 'Desktop Track',
      artist: 'Artist',
      uri: 'https://example.test/1.mp3',
    );
    controller.queue = [track];
    controller.currentQueueIndex = 0;
    player.duration = const Duration(seconds: 200);
    await player.open(track);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: app.MiniPlayer(controller: controller, isDesktop: true),
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('desktop-mini-progress')), findsOneWidget);
    expect(find.byKey(const ValueKey('desktop-volume-slider')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('desktop-volume-mute')));
    await tester.pump();
    expect(controller.settings!.volume, 0);
    await tester.tap(find.byKey(const ValueKey('desktop-volume-mute')));
    await tester.pump();
    expect(controller.settings!.volume, 80);
    await controller.preferences.flush();
  });

  testWidgets('desktop lyrics opens in full-screen two-column layout', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    addTearDown(controller.dispose);
    controller.preferences.restore(
      const AppSettings(downloadDirectory: '', volume: 80),
    );
    const track = PlayerItem(
      id: 't-lyrics',
      title: 'Desktop Lyrics Song',
      artist: 'Singer',
      album: 'Album Name',
      uri: 'https://example.test/lyrics.mp3',
      lyrics: '[00:01.00]First line\n[00:05.00]Second line',
    );
    controller.queue = [track];
    controller.currentQueueIndex = 0;
    player.duration = const Duration(seconds: 120);
    await player.open(track);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: app.MiniPlayer(controller: controller, isDesktop: true),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Desktop Lyrics Song'));
    await tester.pumpAndSettle();

    expect(find.text('正在播放'), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-list')), findsOneWidget);
    expect(find.text('First line'), findsOneWidget);
    expect(find.byTooltip('歌曲信息'), findsOneWidget);
    expect(find.byTooltip('返回'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('正在播放'), findsNothing);
    await controller.preferences.flush();
  });

  testWidgets('song card right-click opens context menu and toggles favorite', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    addTearDown(controller.dispose);
    controller.preferences.restore(const AppSettings(downloadDirectory: ''));
    final track = DownloadedTrack(
      id: 'd1',
      title: 'Context Menu Song',
      artist: 'Artist',
      album: 'Album',
      path: '/tmp/context-menu-song.mp3',
      format: 'mp3',
      sourceUrl: 'https://example.test/context-menu-song.mp3',
      downloadedAt: DateTime(2026, 1, 1),
    );
    controller.downloadedTracks = [track];
    controller.selectedIndex = 2;

    await tester.pumpWidget(
      MaterialApp(home: app.HomeShell(controller: controller)),
    );
    await tester.pumpAndSettle();

    final tileCenter = tester.getCenter(find.text('Context Menu Song'));
    final gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.addPointer(location: tileCenter);
    await gesture.down(tileCenter);
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('立即播放'), findsOneWidget);
    expect(find.text('下一首播放'), findsOneWidget);
    expect(find.text('添加到我喜欢'), findsOneWidget);
    expect(find.text('打开位置'), findsOneWidget);
    expect(find.text('删除歌曲'), findsOneWidget);

    await tester.tap(find.text('添加到我喜欢'));
    await tester.pumpAndSettle();

    expect(controller.isFavorite(track), isTrue);
    await controller.preferences.flush();
  });
}

class _FakePlaybackService implements PlaybackService {
  @override
  PlaybackHealth health = const PlaybackHealth();

  final ValueNotifier<Duration> _positionListenable = ValueNotifier(
    Duration.zero,
  );

  @override
  VoidCallback? onChanged;

  @override
  VoidCallback? onCompleted;

  PlayerItem? openedItem;
  int playOrPauseCalls = 0;
  final List<double> volumeCalls = [];

  @override
  bool isPlaying = false;

  @override
  Duration position = Duration.zero;

  @override
  Duration duration = Duration.zero;

  @override
  ValueListenable<Duration> get positionListenable => _positionListenable;

  @override
  bool isOpened(PlayerItem item) {
    final opened = openedItem;
    return opened != null && opened.id == item.id && opened.uri == item.uri;
  }

  @override
  Future<void> open(PlayerItem item) async {
    openedItem = item;
    health = PlaybackHealth(itemKey: (item.id, item.uri));
    isPlaying = true;
  }

  @override
  Future<void> play() async {
    isPlaying = true;
  }

  @override
  Future<void> playOrPause() async {
    playOrPauseCalls += 1;
    isPlaying = !isPlaying;
  }

  @override
  Future<void> pause() async {
    isPlaying = false;
  }

  @override
  Future<void> seek(Duration value) async {
    position = value;
    _positionListenable.value = value;
  }

  @override
  Future<void> setVolume(double value) async {
    volumeCalls.add(value);
  }

  @override
  Future<void> stop() async {
    isPlaying = false;
  }

  @override
  Future<void> dispose() async {
    _positionListenable.dispose();
  }
}

class _FakeStorageService extends StorageService {
  @override
  Future<void> saveSettings(AppSettings settings) async {}

  @override
  Future<void> savePlayerQueue(
    List<PlayerItem> items,
    int currentIndex, {
    required bool shuffleEnabled,
  }) async {}

  @override
  Future<void> saveDownloadTasks(List<DownloadTask> tasks) async {}

  @override
  Future<void> saveMyMusic(MyMusicData value) async {}

  @override
  Future<void> saveDownloadedTracks(List<DownloadedTrack> tracks) async {}

  @override
  Future<void> savePendingAlbumMatches(List<PendingAlbumMatch> matches) async {}
}

class _FakeMusicSource implements MusicSource {
  @override
  String get name => 'fake';

  @override
  Future<List<TrackSearchResult>> search(String keyword, {int page = 1}) {
    throw UnimplementedError();
  }

  @override
  Future<TrackDetail> loadDetail(TrackSearchResult result) {
    throw UnimplementedError();
  }

  @override
  Future<List<AudioCandidate>> resolveCandidates(TrackDetail detail) {
    throw UnimplementedError();
  }
}

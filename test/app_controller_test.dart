import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qingting/album_metadata_service.dart';
import 'package:qingting/anyshare_auth.dart';
import 'package:qingting/anyshare_client.dart';
import 'package:qingting/app_controller.dart';
import 'package:qingting/app_info.dart';
import 'package:qingting/app_log.dart';
import 'package:qingting/app_update_service.dart';
import 'package:qingting/cloud_sync_service.dart';
import 'package:qingting/file_deletion_service.dart';
import 'package:qingting/id3_lyrics_embedder.dart';
import 'package:qingting/lyrics_service.dart';
import 'package:qingting/main.dart' as app;
import 'package:qingting/models.dart';
import 'package:qingting/music_source.dart';
import 'package:qingting/player_service.dart';
import 'package:qingting/pending_album_match.dart';
import 'package:qingting/storage_service.dart';
import 'package:qingting/song_metadata.dart';
import 'package:qingting/app_update_controller.dart';

BoxDecoration _capsuleDecoration(WidgetTester tester) {
  return tester
          .widget<DecoratedBox>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('navigation-capsule')),
                  matching: find.byType(DecoratedBox),
                  matchRoot: true,
                )
                .first,
          )
          .decoration
      as BoxDecoration;
}

void main() {
  // Initialize the process-wide log queue outside any widget's fake clock.
  setUpAll(() => AppLog.instance.flush());
  testWidgets(
    'runtime buffering and errors follow the current song and can retry',
    (tester) async {
      final player = _FakePlaybackService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: player,
      );
      addTearDown(controller.dispose);
      const item = PlayerItem(
        id: 'runtime',
        title: 'Runtime Song',
        artist: 'Artist',
        uri: 'https://example.test/song.mp3',
      );
      controller.queue = [item];
      controller.currentQueueIndex = 0;
      await player.open(item);
      await tester.pumpWidget(
        MaterialApp(home: app.HomeShell(controller: controller)),
      );
      player.health = PlaybackHealth(
        itemKey: (item.id, item.uri),
        buffering: true,
      );
      player.onChanged?.call();
      await tester.pump();
      expect(find.text('正在缓冲…'), findsOneWidget);
      expect(find.byTooltip('暂停'), findsOneWidget);
      player.health = PlaybackHealth(
        itemKey: (item.id, item.uri),
        error: '网络连接中断',
      );
      player.onChanged?.call();
      await tester.pump();
      expect(find.text('播放中断，点击重试'), findsOneWidget);
      await tester.tap(find.byTooltip('重试播放'));
      await tester.pumpAndSettle();
      expect(player.openCalls, 2);
      expect(find.text('播放中断，点击重试'), findsNothing);
      controller.queue = [item.copyWith(uri: 'https://example.test/new.mp3')];
      player.health = PlaybackHealth(
        itemKey: (item.id, item.uri),
        error: '上一首的错误',
      );
      player.onChanged?.call();
      await tester.pump();
      expect(controller.playbackStatusText, isNull);
      expect(find.byTooltip('重试播放'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'large library publishes only latest search and metadata snapshots',
    () async {
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
      );
      addTearDown(controller.dispose);
      final tracks = List.generate(
        600,
        (i) => DownloadedTrack(
          id: '$i',
          path: 'song-$i.mp3',
          title: i == 0 ? '晴天' : '歌曲 $i',
          artist: '歌手',
          album: '',
          format: 'mp3',
          sourceUrl: '',
          metadataLyrics: '',
          downloadedAt: DateTime(2026),
        ),
      );
      controller.downloadedTracks = tracks;
      controller.setLibraryQuery('不存在');
      controller.setLibraryQuery('qingtian');
      expect(controller.visibleDownloadedTracks, isEmpty);
      expect(controller.isPreparingLibraryView, isTrue);
      await controller.libraryViewReady;
      expect(controller.visibleDownloadedTracks, [tracks.first]);
      expect(controller.visibleDownloadedTracks.single, same(tracks.first));
      expect(controller.isPreparingLibraryView, isFalse);
      controller.setLibraryQuery('旧名字');
      final updated = tracks.first.copyWith(title: '新名字');
      controller.downloadedTracks = [updated, ...tracks.skip(1)];
      controller.setLibraryQuery('新名字');
      await controller.libraryViewReady;
      expect(controller.visibleDownloadedTracks, [updated]);
      controller.setLibraryQuery('');
      controller.setLibrarySortMode(LibrarySortMode.titleAsc);
      controller.visibleDownloadedTracks;
      await controller.libraryViewReady;
      final expected = List.of(
        controller.downloadedTracks,
      )..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      expect(controller.visibleDownloadedTracks, orderedEquals(expected));
    },
  );

  test('large library lyric matches survive repeated searches', () async {
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    addTearDown(controller.dispose);
    controller.downloadedTracks = List.generate(
      512,
      (i) => DownloadedTrack(
        id: '$i',
        path: 'song-$i.mp3',
        title: '歌曲 $i',
        artist: '歌手',
        format: 'mp3',
        sourceUrl: '',
        metadataLyrics: i == 10 ? '独特歌词' : '',
        downloadedAt: DateTime(2026),
      ),
    );
    for (var attempt = 0; attempt < 2; attempt++) {
      final found = Completer<void>();
      void listener() {
        if (controller.visibleDownloadedTracks.length == 1 &&
            !found.isCompleted) {
          found.complete();
        }
      }

      controller.addListener(listener);
      controller.setLibraryQuery('独特歌词');
      await found.future.timeout(const Duration(seconds: 5));
      expect(controller.visibleDownloadedTracks.single.id, '10');
      controller.removeListener(listener);
    }
  });
  for (final delayedPosition in [false, true]) {
    testWidgets(
      'progress previews and seeks once (delayed position: $delayedPosition)',
      (tester) async {
        final player = _FakePlaybackService()
          ..duration = const Duration(minutes: 3)
          ..delaySeekPosition = delayedPosition;
        final controller = AppController(
          source: _FakeMusicSource(),
          storage: _FakeStorageService(),
          player: player,
        );
        addTearDown(controller.dispose);
        const item = PlayerItem(
          id: 'seek-preview',
          title: 'Preview Song',
          artist: 'Artist',
          uri: 'https://example.test/song.mp3',
          lyrics: '[00:01]歌词',
        );
        controller.queue = [item];
        controller.currentQueueIndex = 0;
        player.openedItem = item;
        await tester.pumpWidget(
          MaterialApp(home: app.HomeShell(controller: controller)),
        );
        await tester.tap(find.text('Preview Song'));
        await tester.pumpAndSettle();
        final sliderFinder = find.byKey(const ValueKey('lyrics-progress'));
        final rect = tester.getRect(sliderFinder);
        final gesture = await tester.startGesture(
          Offset(rect.left + rect.width * .3, rect.center.dy),
        );
        await gesture.moveBy(Offset(rect.width * .2, 0));
        await tester.pump();
        final preview = tester.widget<Slider>(sliderFinder).value;
        expect(preview, greaterThan(0));
        expect(player.seekCalls, isEmpty);
        player.position = const Duration(seconds: 1);
        player._positionListenable.value = player.position;
        await tester.pump();
        expect(tester.widget<Slider>(sliderFinder).value, preview);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(player.seekCalls, [Duration(milliseconds: preview.round())]);
        if (delayedPosition) {
          expect(tester.widget<Slider>(sliderFinder).value, preview);
          player.position = Duration(milliseconds: preview.round());
          player._positionListenable.value = player.position;
          await tester.pump();
          expect(tester.widget<Slider>(sliderFinder).value, preview.round());
        }

        // A release belonging to the previous song must not seek the new song.
        final oldSlider = tester.widget<Slider>(sliderFinder);
        oldSlider.onChangeStart!(preview);
        oldSlider.onChanged!(5000);
        controller.queue = [
          item.copyWith(uri: 'https://example.test/other.mp3'),
        ];
        player.onChanged?.call();
        await tester.pump();
        oldSlider.onChangeEnd!(5000);
        await tester.pump();
        expect(player.seekCalls.length, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('manual lyric scroll stays put until following resumes', (
    tester,
  ) async {
    final player = _FakePlaybackService()
      ..duration = const Duration(minutes: 3);
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    addTearDown(controller.dispose);
    final item = PlayerItem(
      id: 'follow',
      title: 'Follow Song',
      artist: 'Artist',
      uri: 'https://example.test/song.mp3',
      lyrics: List.generate(
        60,
        (i) => '[00:${i.toString().padLeft(2, '0')}]歌词 $i',
      ).join('\n'),
    );
    controller.queue = [item];
    controller.currentQueueIndex = 0;
    player.openedItem = item;
    await player.seek(const Duration(seconds: 15));
    await tester.pumpWidget(
      MaterialApp(home: app.HomeShell(controller: controller)),
    );
    await tester.tap(find.text('Follow Song'));
    await tester.pumpAndSettle();
    final listFinder = find.byKey(const ValueKey('lyrics-list'));
    await tester.drag(listFinder, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(find.text('回到当前歌词'), findsOneWidget);
    final scroll = tester.widget<ListView>(listFinder).controller!;
    final manualOffset = scroll.offset;
    await player.seek(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(scroll.offset, manualOffset);
    await tester.tap(find.text('回到当前歌词'));
    await tester.pumpAndSettle();
    expect(find.text('回到当前歌词'), findsNothing);
    expect(scroll.offset, isNot(manualOffset));
    await tester.drag(listFinder, const Offset(0, 120));
    await tester.pumpAndSettle();
    controller.queue = [item.copyWith(uri: 'https://example.test/new.mp3')];
    player.onChanged?.call();
    await tester.pumpAndSettle();
    expect(find.text('回到当前歌词'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'search exposes loading, failure, retry, empty and source switching',
    (tester) async {
      final source = _ControlledSearchMusicSource();
      final other = _SearchMusicSource('other', 'Other Source');
      final controller = AppController(
        source: source,
        sources: [source, other],
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(home: app.HomeShell(controller: controller)),
      );
      expect(find.text('输入关键词开始搜索'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '关键词');
      await tester.tap(find.widgetWithText(FilledButton, '搜索'));
      await tester.pump();
      expect(find.text('正在搜索“关键词”…'), findsOneWidget);
      source.fail(0, '网络暂时不可用');
      await tester.pumpAndSettle();
      expect(find.text('搜索失败'), findsOneWidget);
      expect(find.text('网络暂时不可用'), findsOneWidget);
      await tester.tap(find.text('重试搜索'));
      await tester.pump();
      expect(source.keywords, ['关键词', '关键词']);
      source._pending[1].complete([]);
      await tester.pumpAndSettle();
      expect(find.text('没有找到相关歌曲'), findsOneWidget);
      expect(find.text('搜索失败'), findsNothing);
      await tester.tap(find.text('换源搜索'));
      await tester.pumpAndSettle();
      expect(other.lastKeyword, '关键词');
      expect(controller.source, other);
      expect(controller.searchResults.single.title, '关键词');
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        '关键词',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final size in [const Size(390, 844), const Size(1200, 900)]) {
    testWidgets('song card feedback and retry at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final source = _UxPlaybackSource();
      final player = _FakePlaybackService();
      final controller = AppController(
        source: source,
        storage: _FakeStorageService(),
        player: player,
        lyricsService: _FakeLyricsService(),
      );
      addTearDown(controller.dispose);
      controller.searchResults = [source.result];
      await tester.pumpWidget(
        MaterialApp(home: app.HomeShell(controller: controller)),
      );
      expect(find.text('音乐，随心而听'), findsNothing);
      if (size.width >= 980) {
        expect(tester.getSize(find.byType(app.TrackTile).first).height, 72);
      }
      await tester.tap(find.text('测试歌曲'));
      await tester.pump();
      expect(find.text('正在准备播放'), findsOneWidget);
      source.gate.completeError(const MusicSourceException('链接暂时失效'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('播放失败：链接暂时失效'), findsOneWidget);
      expect(find.byTooltip('重试播放'), findsOneWidget);
      source.gate = Completer<TrackDetail>();
      await tester.tap(find.byTooltip('重试播放'));
      await tester.pump();
      expect(find.text('正在准备播放'), findsOneWidget);
      expect(find.byTooltip('重试播放'), findsNothing);
      source.gate.complete(await source.detail());
      await tester.pumpAndSettle();
      expect(find.text('正在播放'), findsNothing);
      expect(player.openCalls, 1);
      final card = tester.widget<app.TrackTile>(
        find.byType(app.TrackTile).first,
      );
      expect(card.current, isTrue);
      player.isPlaying = false;
      player.onChanged?.call();
      await tester.pumpAndSettle();
      expect(find.text('已暂停'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  test(
    'theme settings migrate old glass preferences and reject unknown values',
    () {
      for (final legacy in [true, false]) {
        final settings = AppSettings.fromJson({
          'downloadDirectory': 'music',
          'liquidGlassEnabled': legacy,
        });
        expect(settings.theme, 'lightGreen');
        expect(settings.toJson().containsKey('liquidGlassEnabled'), isFalse);
      }
      for (final value in [null, 'missing-theme', 42]) {
        expect(
          AppSettings.fromJson({'downloadDirectory': '', 'theme': value}).theme,
          'lightGreen',
        );
      }
      final colors = <Color>{};
      final backgrounds = <Color>{};
      final borders = <Color>{};
      for (final theme in appThemeIds) {
        final data = app.qingTingTheme(theme: theme);
        expect(app.qingTingTheme(theme: theme), same(data));
        colors.add(data.colorScheme.primary);
        backgrounds.add(data.scaffoldBackgroundColor);
        borders.add(data.colorScheme.outlineVariant);
        expect(data.chipTheme.side!.color, data.colorScheme.outlineVariant);
        expect(
          data.inputDecorationTheme.enabledBorder!.borderSide.color,
          data.colorScheme.outlineVariant,
        );
        expect(data.colorScheme.surface.a, 1);
        expect(data.scaffoldBackgroundColor.a, 1);
        expect(
          1.05 / (data.colorScheme.primary.computeLuminance() + .05),
          greaterThanOrEqualTo(4.5),
        );
      }
      expect(colors.length, appThemeIds.length);
      expect(backgrounds.length, appThemeIds.length);
      expect(borders.length, appThemeIds.length);
    },
  );

  test(
    'theme preference survives storage and unrelated setting edits',
    () async {
      final directory = Directory.systemTemp.createTempSync('qingting-theme-');
      final storage = StorageService(supportDirectory: directory);
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: _FakePlaybackService(),
      );
      try {
        controller.settings = const AppSettings(downloadDirectory: 'music');
        for (final theme in appThemeIds) {
          controller.setTheme(theme);
          await controller.flushPendingWrites(strict: true);
          final restored = await StorageService(
            supportDirectory: directory,
          ).loadSettings();
          expect(restored.theme, theme);
          expect(restored.copyWith(volume: 42).theme, theme);
        }
        controller.setTheme('invalid');
        expect(controller.settings!.theme, 'lightGreen');
      } finally {
        controller.dispose();
        await storage.flushPendingWrites();
        directory.deleteSync(recursive: true);
      }
    },
  );

  for (final size in [const Size(390, 844), const Size(1200, 900)]) {
    testWidgets('theme picker updates colors and preserves editing at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
      );
      controller.settings = const AppSettings(downloadDirectory: 'D:/Music');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(home: app.HomeShell(controller: controller)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '保留搜索');
      final searchState = tester.state(find.byType(app.SearchPage));
      controller.selectIndex(3);
      await tester.pumpAndSettle();
      final pathField = find.descendant(
        of: find.byType(app.SettingsPage),
        matching: find.byType(TextField),
      );
      await tester.scrollUntilVisible(
        pathField,
        200,
        scrollable: find
            .descendant(
              of: find.byType(app.SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.enterText(pathField, 'D:/尚未保存');
      final editedPath = tester.widget<TextField>(pathField).controller!;
      FocusManager.instance.primaryFocus?.unfocus();
      final settingsScroll = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(app.SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      settingsScroll.position.jumpTo(0);
      await tester.pumpAndSettle();
      for (final theme in appThemeIds) {
        final choice = find.byKey(ValueKey('theme-$theme'));
        await tester.scrollUntilVisible(
          choice,
          250,
          scrollable: find
              .descendant(
                of: find.byType(app.SettingsPage),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(choice);
        await tester.pumpAndSettle();
        expect(controller.settings!.theme, theme);
        expect(editedPath.text, 'D:/尚未保存');
        final capsule = find.byKey(const ValueKey('navigation-capsule'));
        final actual = Theme.of(tester.element(capsule));
        final expected = app.qingTingTheme(theme: theme);
        expect(actual.colorScheme.primary, expected.colorScheme.primary);
        expect(
          actual.scaffoldBackgroundColor,
          expected.scaffoldBackgroundColor,
        );
        expect(_capsuleDecoration(tester).gradient, isNull);
        expect(_capsuleDecoration(tester).color, Colors.white);
        expect(
          (_capsuleDecoration(tester).border! as Border).top.color,
          expected.colorScheme.outlineVariant,
        );
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.text('液态玻璃'), findsNothing);
      }
      await tester.scrollUntilVisible(
        pathField,
        -250,
        scrollable: find
            .descendant(
              of: find.byType(app.SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(tester.widget<TextField>(pathField).controller, same(editedPath));
      expect(tester.widget<TextField>(pathField).controller!.text, 'D:/尚未保存');
      controller.selectIndex(0);
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(app.SearchPage)), same(searchState));
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        '保留搜索',
      );
      expect(tester.takeException(), isNull);
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final size in [
    const Size(360, 640),
    const Size(390, 844),
    const Size(1200, 900),
  ]) {
    testWidgets('theme layout and accessibility at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (const bool.fromEnvironment('THEME_SCREENSHOTS')) {
        await tester.runAsync(() async {
          for (final font in [
            ('Microsoft YaHei', 'C:/Windows/Fonts/msyh.ttc'),
            (
              'packages/font_awesome_flutter/FontAwesomeBrands',
              '.pub-cache/hosted/pub.dev/font_awesome_flutter-11.0.0/lib/fonts/Font-Awesome-7-Brands-Regular-400.otf',
            ),
            (
              'MaterialIcons',
              '.tooling/flutter/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
            ),
          ]) {
            final file = File(font.$2);
            if (file.existsSync()) {
              await (FontLoader(
                font.$1,
              )..addFont(file.readAsBytes().then(ByteData.sublistView))).load();
            }
          }
        });
      }
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
      );
      controller.settings = const AppSettings(downloadDirectory: 'D:/Music');
      addTearDown(controller.dispose);
      const previewKey = ValueKey('theme-preview');
      controller.downloadedTracks = List.generate(
        6,
        (i) => DownloadedTrack(
          id: 'theme-preview-$i',
          title: ['雨天', '天下', '明天过后', '这，就是爱', '流星雨', '绿光'][i],
          artist: '青听',
          album: '我的音乐',
          path: 'preview-$i.mp3',
          format: 'mp3',
          downloadedAt: DateTime(2026, 10, 30),
          sourceUrl: '',
        ),
      );
      Future<void> capture(String name) async {
        if (!const bool.fromEnvironment('THEME_SCREENSHOTS')) return;
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(previewKey),
        );
        await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            File(
              '.tooling/theme-${size.width.toInt()}-$name.png',
            ).writeAsBytesSync(bytes!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: app.qingTingTheme(),
          home: RepaintBoundary(
            key: previewKey,
            child: app.HomeShell(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await capture('search');
      for (final index in [1, 2, 3]) {
        controller.selectIndex(index);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await capture('settings');
      final settingsScroll = find
          .descendant(
            of: find.byType(app.SettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('theme-lightGreen')),
        250,
        scrollable: settingsScroll,
      );
      await tester.pumpAndSettle();
      final settingsPosition = tester
          .state<ScrollableState>(settingsScroll)
          .position;
      settingsPosition.jumpTo(
        (settingsPosition.pixels - 52).clamp(
          0,
          settingsPosition.maxScrollExtent,
        ),
      );
      await tester.pumpAndSettle();
      for (final theme in appThemeIds) {
        controller.setTheme(theme);
        await tester.pumpAndSettle();
        await capture('settings-$theme');
        expect(tester.takeException(), isNull);
      }
      controller.selectIndex(2);
      await tester.pumpAndSettle();
      Color? lastBorder;
      for (final theme in appThemeIds) {
        controller.setTheme(theme);
        await tester.pumpAndSettle();
        final card = tester.widget<Ink>(
          find.descendant(
            of: find.byType(app.TrackTile).first,
            matching: find.byType(Ink),
          ),
        );
        final border = (card.decoration! as BoxDecoration).border! as Border;
        expect(border.top.width, lessThanOrEqualTo(1));
        expect(border.top.color, isNot(lastBorder));
        lastBorder = border.top.color;
        await capture('library-$theme');
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: app.qingTingTheme(),
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              highContrast: true,
              disableAnimations: true,
              textScaler: TextScaler.linear(1.3),
            ),
            child: app.HomeShell(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BackdropFilter), findsNothing);
      for (final theme in appThemeIds) {
        controller.setTheme(theme);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      for (final index in [0, 1, 2, 3]) {
        controller.selectIndex(index);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final selectedTheme in ['lightGreen', 'graphite']) {
    for (final hz in [60, 90, 120, 144]) {
      testWidgets(
        'theme=$selectedTheme navigation keeps the requested destination at $hz Hz',
        (tester) async {
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          tester.view.padding = const FakeViewPadding(top: 32);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPadding);
          final controller = AppController(
            source: _FakeMusicSource(),
            storage: _FakeStorageService(),
            player: _FakePlaybackService(),
          );
          controller.settings = AppSettings(
            downloadDirectory: '',
            theme: selectedTheme,
          );
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            MaterialApp(home: app.HomeShell(controller: controller)),
          );
          await tester.pumpAndSettle();
          final capsule = find.byKey(const ValueKey('navigation-capsule'));
          expect(tester.getTopLeft(capsule).dy, greaterThanOrEqualTo(44));
          expect(tester.getSize(capsule).height, lessThanOrEqualTo(64));
          final scroll = tester
              .widget<PageView>(find.byType(PageView))
              .controller!;
          final selections = <int>[];
          controller.addListener(() {
            if (selections.isEmpty ||
                selections.last != controller.selectedIndex) {
              selections.add(controller.selectedIndex);
            }
          });
          controller.selectIndex(3);
          final step = Duration(microseconds: (1000000 / hz).round());
          var advancingFrames = 0;
          var previousX = tester
              .getTopLeft(find.byKey(const ValueKey('navigation-indicator')))
              .dx;
          for (var tick = 0; tick < (hz * .4).ceil(); tick++) {
            await tester.pump(step);
            expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
            expect(controller.selectedIndex, 3);
            final x = tester
                .getTopLeft(find.byKey(const ValueKey('navigation-indicator')))
                .dx;
            if (x > previousX) advancingFrames++;
            previousX = x;
            controller.showMessage('progress');
          }
          expect(scroll.page, closeTo(3, .001));
          expect(selections, [3]);
          expect(advancingFrames, greaterThan(hz * .2));
          // Reverse before the page rounds to its previous destination.
          controller.selectIndex(0);
          await tester.pump(const Duration(milliseconds: 45));
          controller.selectIndex(3);
          await tester.pumpAndSettle();
          expect(scroll.page, closeTo(3, .001));
          expect(controller.selectedIndex, 3);
          // Cached page state survives navigation; the removed headings stay gone.
          for (final index in [0, 1, 2, 3]) {
            controller.selectIndex(index);
            await tester.pumpAndSettle();
            expect(
              find.byKey(const ValueKey('glass-page-heading')),
              findsNothing,
            );
            expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }

  testWidgets('theme motion reuses static chrome paint records', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    controller.settings = const AppSettings(downloadDirectory: '');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(home: app.HomeShell(controller: controller)),
    );
    await tester.pumpAndSettle();

    List<RenderRepaintBoundary> surfaceBoundaries(String key) => tester
        .renderObjectList<RenderRepaintBoundary>(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(RepaintBoundary),
          ),
        )
        .toList();
    Iterable<PictureLayer> pictures(Layer layer) sync* {
      if (layer is PictureLayer) yield layer;
      if (layer is ContainerLayer) {
        for (
          var child = layer.firstChild;
          child != null;
          child = child.nextSibling
        ) {
          yield* pictures(child);
        }
      }
    }

    final navBoundaries = surfaceBoundaries('navigation-capsule');
    final playerBoundaries = surfaceBoundaries('mini-player-surface');
    final navShell = navBoundaries.first;
    final navContent = navBoundaries[1];
    final playerShell = playerBoundaries.first;
    final playerContent = playerBoundaries[1];

    controller.selectIndex(3);
    // Let the destination's selected labels rebuild once before sampling motion.
    await tester.pump();
    await tester.pump(const Duration(microseconds: 8333));
    final navPicture = pictures(navShell.debugLayer!).first.picture;
    final playerPictures = pictures(
      playerShell.debugLayer!,
    ).map((layer) => layer.picture).toList();
    for (final boundary in [navShell, navContent, playerShell, playerContent]) {
      boundary.debugResetMetrics();
    }
    var advancingFrames = 0;
    var previousX = tester
        .getTopLeft(find.byKey(const ValueKey('navigation-indicator')))
        .dx;
    for (var frame = 0; frame < 40; frame++) {
      await tester.pump(const Duration(microseconds: 8333));
      final x = tester
          .getTopLeft(find.byKey(const ValueKey('navigation-indicator')))
          .dx;
      if (x > previousX) advancingFrames++;
      previousX = x;
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
      expect(pictures(navShell.debugLayer!).first.picture, same(navPicture));
      expect(
        pictures(
          playerShell.debugLayer!,
        ).map((layer) => layer.picture).toList(),
        orderedEquals(playerPictures),
      );
    }
    expect(advancingFrames, greaterThan(25));
    expect(navContent.debugAsymmetricPaintCount, greaterThan(25));
    expect(navContent.debugSymmetricPaintCount, 0);
    expect(playerContent.debugSymmetricPaintCount, 0);

    // Vertical content scrolling must also leave the fixed chrome paint records
    // reusable, with no live backdrop filter reintroduced by the visible page.
    await tester.pumpAndSettle();
    final settingsScroll = find
        .descendant(
          of: find.byType(app.SettingsPage),
          matching: find.byType(Scrollable),
        )
        .first;
    final scrollState = tester.state<ScrollableState>(settingsScroll);
    final initialScroll = scrollState.position.pixels;
    await tester.drag(settingsScroll, const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(scrollState.position.pixels, greaterThan(initialScroll));
    expect(pictures(navShell.debugLayer!).first.picture, same(navPicture));
    expect(
      pictures(playerShell.debugLayer!).map((layer) => layer.picture).toList(),
      orderedEquals(playerPictures),
    );
    expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final persisted in [false, true]) {
    test(
      'expired download link is refreshed once (persisted=$persisted)',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'qingting-refresh-test-',
        );
        final path = '${root.path}/song.m4a';
        final source = _RefreshableDownloadSource();
        final adapter = _RefreshingDownloadAdapter();
        final dio = Dio()..httpClientAdapter = adapter;
        final controller = AppController(
          source: source,
          storage: _DownloadStorageService(path),
          player: _FakePlaybackService(),
          downloadDio: dio,
          albumMetadata: _RecordingAlbumMetadataService(),
          lyricsService: _FakeLyricsService(),
        );
        var task = DownloadTask(
          id: 'refresh',
          track: source.result,
          candidate: const AudioCandidate(
            url: 'https://example.test/expired.m4a',
            format: 'm4a',
          ),
          status: DownloadStatus.paused,
          progress: 0,
          savePath: path,
          lyrics: 'known',
          album: 'Album',
        );
        if (persisted) {
          task = DownloadTask.fromJson(
            jsonDecode(jsonEncode(task.toJson())) as Map<String, dynamic>,
          );
        }
        controller.downloadTasks = [task];
        try {
          controller.retryDownload('refresh');
          await controller.downloads.waitForIdle();
          expect(
            controller.downloadTasks.single.status,
            DownloadStatus.completed,
            reason: controller.downloadTasks.single.error,
          );
          expect(source.refreshCalls, 1);
          expect(adapter.paths, ['/expired.m4a', '/fresh.m4a']);
          expect(controller.downloadedTracks, hasLength(1));
          expect(
            controller.downloadTasks.single.candidate.url,
            endsWith('/fresh.m4a'),
          );
        } finally {
          controller.dispose();
          await controller.flushPendingWrites();
          dio.close(force: true);
          await root.delete(recursive: true);
        }
      },
    );
  }
  test(
    'a rejected refreshed URL does not create an infinite retry loop',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'qingting-refresh-reject-',
      );
      final path = '${root.path}/song.m4a';
      final source = _RefreshableDownloadSource();
      final adapter = _RefreshingDownloadAdapter(alwaysReject: true);
      final dio = Dio()..httpClientAdapter = adapter;
      final controller = AppController(
        source: source,
        storage: _DownloadStorageService(path),
        player: _FakePlaybackService(),
        downloadDio: dio,
        albumMetadata: _RecordingAlbumMetadataService(),
        lyricsService: _FakeLyricsService(),
      );
      controller.downloadTasks = [
        DownloadTask(
          id: 'refresh',
          track: source.result,
          candidate: const AudioCandidate(
            url: 'https://example.test/expired.m4a',
            format: 'm4a',
          ),
          status: DownloadStatus.paused,
          progress: 0,
          savePath: path,
          lyrics: 'known',
        ),
      ];
      try {
        controller.retryDownload('refresh');
        await controller.downloads.waitForIdle();
        expect(controller.downloadTasks.single.status, DownloadStatus.failed);
        expect(source.refreshCalls, 1);
        expect(adapter.paths, hasLength(2));
        expect(controller.downloadedTracks, isEmpty);
      } finally {
        controller.dispose();
        await controller.flushPendingWrites();
        dio.close(force: true);
        await root.delete(recursive: true);
      }
    },
  );
  test('canceling during link refresh does not restart the transfer', () async {
    final root = await Directory.systemTemp.createTemp(
      'qingting-refresh-cancel-',
    );
    final path = '${root.path}/song.m4a';
    final source = _RefreshableDownloadSource(blockRefresh: true);
    final adapter = _RefreshingDownloadAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final controller = AppController(
      source: source,
      storage: _DownloadStorageService(path),
      player: _FakePlaybackService(),
      downloadDio: dio,
      albumMetadata: _RecordingAlbumMetadataService(),
      lyricsService: _FakeLyricsService(),
    );
    controller.downloadTasks = [
      DownloadTask(
        id: 'refresh',
        track: source.result,
        candidate: const AudioCandidate(
          url: 'https://example.test/expired.m4a',
          format: 'm4a',
        ),
        status: DownloadStatus.paused,
        progress: 0,
        savePath: path,
        lyrics: 'known',
      ),
    ];
    try {
      controller.retryDownload('refresh');
      await source.started.future;
      controller.cancelDownload('refresh');
      source.release.complete();
      await controller.downloads.waitForIdle();
      expect(controller.downloadTasks.single.status, DownloadStatus.canceled);
      expect(adapter.paths, ['/expired.m4a']);
      expect(controller.downloadedTracks, isEmpty);
    } finally {
      controller.dispose();
      await controller.flushPendingWrites();
      dio.close(force: true);
      await root.delete(recursive: true);
    }
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('unrelated settings do not rebuild navigation player or search', (
    tester,
  ) async {
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    controller.downloadedTracks = [
      DownloadedTrack(
        id: 'library-test',
        title: 'library song',
        artist: 'artist',
        path: 'song.mp3',
        format: 'mp3',
        downloadedAt: DateTime(2026, 10, 31),
        sourceUrl: '',
      ),
    ];
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(home: app.HomeShell(controller: controller)),
    );
    await tester.pumpAndSettle();
    final capsule = find.byKey(const ValueKey('navigation-capsule'));
    final navigation = tester.widget(capsule);
    final mini = tester.widget(find.byType(app.MiniPlayer));
    final search = tester.widget(find.byType(app.SearchPage));
    await controller.setAutoPlayOnStartup(true);
    await tester.pumpAndSettle();
    expect(tester.widget(capsule), same(navigation));
    expect(tester.widget(find.byType(app.MiniPlayer)), same(mini));
    expect(tester.widget(find.byType(app.SearchPage)), same(search));
    controller.showMessage('notification only');
    await tester.pumpAndSettle();
    expect(find.text('notification only'), findsOneWidget);
    expect(tester.widget(capsule), same(navigation));
    expect(tester.widget(find.byType(app.MiniPlayer)), same(mini));
    expect(tester.widget(find.byType(app.SearchPage)), same(search));
    controller.selectIndex(2);
    await tester.pumpAndSettle();
    expect(tester.widget(capsule), isNot(same(navigation)));
    expect(find.byType(app.LibraryPage), findsOneWidget);
    final song = tester.widget<Text>(find.text('library song'));
    await controller.setAutoPlayOnStartup(false);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text('library song')), same(song));
    await tester.pumpWidget(const SizedBox());
  });

  for (final platform in [AppUpdatePlatform.android, AppUpdatePlatform.linux]) {
    testWidgets('${platform.name} settings shows the platform update action', (
      tester,
    ) async {
      final updates = AppUpdateController(
        source: _UpdatePanelSource(),
        platform: platform,
      );
      await updates.check();
      if (platform == AppUpdatePlatform.android) {
        await updates.download();
      } else {
        updates.release = AppUpdateRelease(
          version: UpdateVersion.parse('9.0.0+1'),
          notes: '测试更新说明',
          url: Uri.parse(appReleasePage),
          requiresManualInstall: true,
        );
      }
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
        updates: updates,
      );
      controller.settings = AppSettings(downloadDirectory: 'music');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: app.SettingsPage(controller: controller)),
        ),
      );
      final action = platform == AppUpdatePlatform.android ? '安装更新' : '前往下载';
      await tester.scrollUntilVisible(
        find.text(action),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('启动时检查更新'), findsOneWidget);
      expect(find.text('测试更新说明'), findsOneWidget);
      expect(find.text('重启并更新'), findsNothing);
      expect(find.text('下载更新'), findsNothing);
      if (platform == AppUpdatePlatform.android) {
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        expect(find.text('安装新版青听？'), findsOneWidget);
        expect(find.textContaining('系统安装器'), findsOneWidget);
        await tester.tap(find.text('稍后'));
        await tester.pumpAndSettle();
        expect(updates.status, AppUpdateStatus.ready);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'Windows update panel lets users opt out, download, and defer restart',
    (tester) async {
      final updateSource = _UpdatePanelSource();
      final updates = AppUpdateController(
        source: updateSource,
        platform: AppUpdatePlatform.windows,
      );
      updates.error = '更新版本号无效';
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
        updates: updates,
      );
      controller.settings = AppSettings(downloadDirectory: 'music');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: app.SettingsPage(controller: controller)),
        ),
      );
      await tester.scrollUntilVisible(
        find.text('启动时检查更新'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('软件更新'), findsOneWidget);
      expect(find.text('发现新版时提示'), findsNothing);
      expect(find.textContaining('下载和重启由你决定'), findsNothing);
      final versionBounds = tester.getRect(
        find.text('当前版本：$appReleaseVersion'),
      );
      final errorBounds = tester.getRect(find.text('更新版本号无效'));
      expect(errorBounds.top, versionBounds.top);
      expect(errorBounds.left, greaterThan(versionBounds.right));
      expect(find.text('检查更新'), findsOneWidget);
      final checkBounds = tester.getRect(
        find.widgetWithText(OutlinedButton, '检查更新'),
      );
      expect(checkBounds.left, greaterThan(errorBounds.right));
      expect(checkBounds.center.dy, closeTo(versionBounds.center.dy, 1));
      updateSource.available = false;
      await updates.check();
      await tester.pumpAndSettle();
      final currentBounds = tester.getRect(find.text('已是最新正式版'));
      final currentVersionBounds = tester.getRect(
        find.text('当前版本：$appReleaseVersion'),
      );
      expect(
        currentBounds.center.dy,
        closeTo(currentVersionBounds.center.dy, 1),
      );
      expect(currentBounds.left, greaterThan(currentVersionBounds.right));
      updateSource.available = true;
      await tester.tap(find.text('启动时检查更新'));
      await tester.pumpAndSettle();
      expect(controller.settings!.checkUpdatesOnStartup, isFalse);
      expect(updates.automaticCheckEnabled, isFalse);
      await tester.ensureVisible(find.text('检查更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(find.text('测试更新说明'), findsOneWidget);
      expect(find.text('下载更新'), findsOneWidget);
      await tester.ensureVisible(find.text('下载更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下载更新'));
      await tester.pumpAndSettle();
      expect(updates.status, AppUpdateStatus.ready);
      await tester.ensureVisible(find.text('重启并更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重启并更新'));
      await tester.pumpAndSettle();
      expect(find.text('重启并更新青听？'), findsOneWidget);
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
      expect(updates.status, AppUpdateStatus.ready);
      await tester.scrollUntilVisible(
        find.text('联系作者'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final releaseBounds = tester.getRect(find.text('打开发布页'));
      expect(
        releaseBounds.top,
        greaterThan(tester.getRect(find.text('源代码')).bottom),
      );
      expect(
        releaseBounds.bottom,
        lessThan(tester.getRect(find.text('联系作者')).top),
      );
      expect(tester.takeException(), isNull);
    },
  );
  test(
    'upgrade requires a fresh successful snapshot even after a save failure drained its queue',
    () async {
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FailingQueueStorageService(),
        player: _FakePlaybackService(),
      );
      controller.settings = AppSettings(downloadDirectory: 'music');
      addTearDown(controller.dispose);
      // Nothing remains in a queue, but the latest state still must be persisted.
      await controller.flushPendingWrites();
      await expectLater(
        controller.prepareForExit(strict: true),
        throwsFormatException,
      );
      controller.cancelUpdateExit();
    },
  );
  for (final format in ['mp3', 'flac']) {
    test(
      'cloud metadata refreshes existing library and queue without reordering ($format)',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'qingting-controller-metadata-',
        );
        final client = _DownloadSyncCloudClient();
        final controllers = <AppController>[];
        addTearDown(() async {
          for (final controller in controllers) {
            controller.dispose();
            await controller.flushPendingWrites();
          }
          await root.delete(recursive: true);
        });
        Future<AppController> device(String name) async {
          final local = await Directory('${root.path}/$name').create();
          final controller = AppController(
            source: _FakeMusicSource(),
            storage: StorageService(
              supportDirectory: Directory('${root.path}/$name-storage'),
            ),
            player: _FakePlaybackService(),
            lyricsService: _FakeLyricsService(),
            cloudSyncService: CloudSyncService(
              client: client,
              stateDirectory: Directory('${root.path}/$name-state'),
            ),
          );
          controller.settings = AppSettings(
            downloadDirectory: local.path,
            cloudFolderId: 'root',
          );
          controller.cloudConnected = true;
          controllers.add(controller);
          return controller;
        }

        final a = await device('a'), b = await device('b');
        for (final name in ['song', 'other']) {
          final file = File('${a.settings!.downloadDirectory}/$name.$format');
          await file.writeAsBytes(
            List<int>.generate(512, (i) => (i + name.length) % 256),
          );
          final values = SongMetadata(
            title: name,
            artist: 'Artist',
            album: 'Old',
            lyrics: '[00:01]old',
          );
          if (format == 'mp3') await values.writeMp3(file, null);
          a.downloadedTracks.add(
            DownloadedTrack(
              id: name,
              title: name,
              artist: 'Artist',
              path: file.path,
              format: format,
              downloadedAt: DateTime(name == 'song' ? 2020 : 2021),
              sourceUrl: '',
              album: 'Old',
              metadataLyrics: '[00:01]old',
            ),
          );
        }
        expect((await a.syncCloud())!.failures, isEmpty);
        expect((await b.syncCloud())!.failures, isEmpty);
        final original = b.downloadedTracks.singleWhere(
          (track) => track.title == 'song',
        );
        final ids = b.visibleDownloadedTracks.map((track) => track.id).toList();
        final bytes = await File(original.path).readAsBytes();
        await b.toggleFavorite(original);
        final playlist = (await b.createPlaylist('Keep'))!;
        await b.setTrackInPlaylist(playlist.id, original, included: true);
        await b.playDownloadedCollection([
          original,
          b.downloadedTracks.singleWhere((track) => track.title == 'other'),
        ]);
        final history = b.myMusic.recentPlaybacks
            .map((item) => item.trackPath)
            .toList();
        final coverFile = File('${root.path}/cover.png');
        await coverFile.writeAsBytes(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a/YsAAAAASUVORK5CYII=',
          ),
        );
        final source = a.downloadedTracks.singleWhere(
          (track) => track.title == 'song',
        );
        expect(
          await a.updateDownloadedTrack(
            source,
            title: 'Renamed',
            artist: 'New artist',
            album: 'New album',
            lyrics: '[00:01]new lyrics',
            coverInput: coverFile.path,
          ),
          isTrue,
        );
        expect((await a.syncCloud())!.failures, isEmpty);
        expect((await b.syncCloud())!.failures, isEmpty);
        final updated = b.downloadedTracks.singleWhere(
          (track) => track.path == original.path,
        );
        expect(updated.id, original.id);
        expect(updated.syncId, original.syncId);
        expect(updated.downloadedAt, original.downloadedAt);
        expect(updated.title, 'Renamed');
        expect(updated.artist, 'New artist');
        expect(updated.album, 'New album');
        expect(await b.readDownloadedLyrics(updated), '[00:01]new lyrics');
        expect(
          await File(updated.coverFilePath!).readAsBytes(),
          await coverFile.readAsBytes(),
        );
        expect(b.currentItem!.title, 'Renamed');
        expect(b.currentItem!.lyrics, '[00:01]new lyrics');
        expect(b.isFavorite(updated), isTrue);
        expect(b.playlistById(playlist.id)!.trackPaths, [original.path]);
        expect(
          b.myMusic.recentPlaybacks.map((item) => item.trackPath).toList(),
          history,
        );
        expect(
          b.visibleDownloadedTracks.map((track) => track.id).toList(),
          ids,
        );
        expect(await File(original.path).readAsBytes(), bytes);
        expect(updated.metadataPendingFileWrite, format == 'mp3');
        final persisted = (await b.storage.loadDownloadedTracks()).singleWhere(
          (track) => track.path == original.path,
        );
        expect(persisted.metadataLyrics, '[00:01]new lyrics');
        expect(persisted.syncId, original.syncId);
        final localEdit = a.downloadedTracks.singleWhere(
          (track) => track.path == source.path,
        );
        final savedEdit = (await a.storage.loadDownloadedTracks()).singleWhere(
          (track) => track.path == source.path,
        );
        expect(savedEdit.metadataDeviceId, localEdit.metadataDeviceId);
        expect(savedEdit.metadataEditSequence, 1);
        expect(
          await a.updateDownloadedTrack(
            source,
            title: 'Stale edit',
            artist: 'Artist',
            album: 'Old',
            lyrics: 'old',
            coverInput: '',
          ),
          isFalse,
        );
        final edited = a.downloadedTracks.singleWhere(
          (track) => track.path == source.path,
        );
        expect(
          await a.updateDownloadedTrack(
            edited,
            title: 'Renamed',
            artist: '',
            album: '',
            lyrics: '',
            coverInput: '${root.path}/not-an-image.txt',
            removeCover: true,
          ),
          isTrue,
        );
        await a.syncCloud();
        expect((await b.syncCloud())!.failures, isEmpty);
        final cleared = b.downloadedTracks.singleWhere(
          (track) => track.path == original.path,
        );
        expect(cleared.album, '');
        expect(cleared.artist, '');
        expect(cleared.coverFilePath, isNull);
        expect(await b.readDownloadedLyrics(cleared), '');
        await b.playQueueAt(0);
        expect(b.currentItem!.album, '');
        expect(b.currentItem!.lyrics, '');
        expect(b.currentItem!.coverFilePath, isNull);
        await b.playQueueAt(1);
        await _waitForCondition(
          () => !b.downloadedTracks
              .singleWhere((track) => track.path == original.path)
              .metadataPendingFileWrite,
        );
        if (format == 'mp3') {
          final tags = await Id3LyricsEmbedder.extractMetadata(
            File(original.path),
          );
          expect(tags.album ?? '', '');
          expect(tags.lyrics ?? '', '');
          expect(tags.cover, isNull);
        } else {
          expect(await File(original.path).readAsBytes(), bytes);
        }
        expect(
          b.visibleDownloadedTracks.map((track) => track.id).toList(),
          ids,
        );
      },
    );
  }
  test('system media properties wait for startup restoration', () async {
    final storage = _BlockedBootstrapStorageService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: storage,
      player: _FakePlaybackService(),
    );
    addTearDown(controller.dispose);
    final startup = controller.bootstrap();
    await storage.started.future;
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Future<void> setProperty(String property, Object value) async {
      final reply = Completer<void>();
      await messenger.handlePlatformMessage(
        'qingting/media_controls',
        codec.encodeMethodCall(
          MethodCall('setProperty', {'property': property, 'value': value}),
        ),
        (_) => reply.complete(),
      );
      await reply.future;
    }

    final volume = setProperty('Volume', 0.37);
    final shuffle = setProperty('Shuffle', true);
    await Future<void>.delayed(Duration.zero);
    expect(controller.isReady, isFalse);
    storage.release.complete();
    await Future.wait([startup, volume, shuffle]);
    expect(controller.settings!.volume, 37);
    expect(controller.shuffleEnabled, isTrue);
    await controller.flushPendingWrites();
  });
  test(
    'Linux directory selection preserves valid POSIX path characters',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-linux-path-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final selected = '${directory.path}/music\\set, ';
      await Directory(selected).create();
      final storage = _RecordingSettingsStorageService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: _FakePlaybackService(),
      );
      addTearDown(controller.dispose);
      expect(await controller.setDownloadDirectory(selected), isTrue);
      expect(storage.lastSettings!.downloadDirectory, selected);
      expect(await directory.list().length, 1);
    },
    skip: !Platform.isLinux,
  );

  test('rapid favorites changes persist only the latest collection', () async {
    final storage = _CoalescingStorageService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: storage,
      player: _FakePlaybackService(),
    );
    addTearDown(controller.dispose);
    final tracks = [
      for (var index = 0; index < 3; index++)
        DownloadedTrack(
          id: '$index',
          title: 'Song $index',
          artist: 'Artist',
          path: '$index.mp3',
          format: 'mp3',
          downloadedAt: DateTime(2026),
          sourceUrl: '',
        ),
    ];
    controller.downloadedTracks = tracks;
    await Future.wait([
      for (final track in tracks) controller.toggleFavorite(track),
    ]);
    expect(storage.collections, hasLength(1));
    expect(storage.collections.single.favoriteTrackPaths, [
      '2.mp3',
      '1.mp3',
      '0.mp3',
    ]);
  });

  test('flush persists the final queue order after rapid reorders', () async {
    final storage = _CoalescingStorageService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: storage,
      player: _FakePlaybackService(),
    );
    addTearDown(controller.dispose);
    controller.queue = List.of(_raceQueueItems);
    controller.currentQueueIndex = 0;
    controller.moveQueueItemTo(0, 1);
    controller.moveQueueItemTo(1, 0);
    await controller.flushPendingWrites();
    expect(storage.queues, hasLength(1));
    expect(storage.queues.single.items, _raceQueueItems);
    expect(storage.queues.single.currentIndex, 0);
  });

  test(
    'flush waits for a newer queue snapshot submitted during a write',
    () async {
      final storage = _CoalescingStorageService(blockFirstQueue: true);
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: _FakePlaybackService(),
      );
      addTearDown(controller.dispose);
      controller.queue = List.of(_raceQueueItems);
      controller.currentQueueIndex = 0;
      controller.moveQueueItemTo(0, 1);
      await storage.started.future;
      var flushed = false;
      final flushing = controller.flushPendingWrites().then((_) {
        flushed = true;
      });
      controller.moveQueueItemTo(1, 0);
      controller.toggleShuffleMode();
      await Future<void>.delayed(Duration.zero);
      expect(flushed, isFalse);
      storage.release.complete();
      await flushing;
      expect(storage.queues, hasLength(2));
      expect(storage.queues.last.items, _raceQueueItems);
      expect(storage.queues.last.currentIndex, 0);
      expect(storage.queues.last.shuffleEnabled, isFalse);
    },
  );
  for (final useDragIndex in [false, true]) {
    test(
      'pending playback follows a reordered item (drag=$useDragIndex)',
      () async {
        final player = _FakePlaybackService();
        final controller = AppController(
          source: _FakeMusicSource(),
          storage: _FakeStorageService(),
          player: player,
        );
        addTearDown(controller.dispose);
        controller.queue = List.of(_raceQueueItems);
        final playing = controller.playQueueAt(1);
        if (useDragIndex) {
          controller.moveQueueItem(1, 0);
        } else {
          controller.moveQueueItemTo(1, 0);
        }
        await playing;
        expect(controller.queue.map((item) => item.id), ['race-b', 'race-a']);
        expect(controller.currentQueueIndex, 0);
        expect(player.openedItem, same(_raceQueueItems[1]));
      },
    );
  }

  test(
    'clearing during playback hydration does not open or index a removed item',
    () async {
      final player = _FakePlaybackService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: player,
      );
      addTearDown(controller.dispose);
      controller.queue = List.of(_raceQueueItems);
      final playing = controller.playQueueAt(1);
      await controller.clearQueue();
      await playing;
      expect(controller.queue, isEmpty);
      expect(controller.currentQueueIndex, -1);
      expect(player.openCalls, 0);
    },
  );

  test('removing the pending item prevents playback', () async {
    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    addTearDown(controller.dispose);
    controller.queue = List.of(_raceQueueItems);
    final playing = controller.playQueueAt(1);
    await controller.removeQueueAt(1);
    await playing;
    expect(controller.queue, [_raceQueueItems[0]]);
    expect(player.openCalls, 0);
  });

  test('a later selection supersedes pending hydration', () async {
    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    addTearDown(controller.dispose);
    controller.queue = List.of(_raceQueueItems);
    await Future.wait([controller.playQueueAt(0), controller.playQueueAt(1)]);
    expect(player.openCalls, 1);
    expect(player.openedItem, same(_raceQueueItems[1]));
    expect(controller.currentItem, same(_raceQueueItems[1]));
  });

  test('clearing during a slow player open leaves playback stopped', () async {
    final player = _BlockingOpenPlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    addTearDown(controller.dispose);
    controller.queue = List.of(_raceQueueItems);
    final playing = controller.playQueueAt(0);
    await player.started.future;
    final clearing = controller.clearQueue();
    player.release.complete();
    await Future.wait([playing, clearing]);
    expect(controller.queue, isEmpty);
    expect(controller.currentQueueIndex, -1);
    expect(player.isPlaying, isFalse);
  });

  test('a later selection plays after an already running open', () async {
    final player = _BlockingOpenPlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    addTearDown(controller.dispose);
    controller.queue = List.of(_raceQueueItems);
    final first = controller.playQueueAt(0);
    await player.started.future;
    final second = controller.playQueueAt(1);
    player.release.complete();
    await Future.wait([first, second]);
    expect(player.openedItem, same(_raceQueueItems[1]));
    expect(controller.currentItem, same(_raceQueueItems[1]));
    expect(player.isPlaying, isTrue);
  });

  test('disposing during hydration does not open the player', () async {
    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    controller.queue = List.of(_raceQueueItems);
    final playing = controller.playQueueAt(0);
    controller.dispose();
    await playing;
    expect(player.openCalls, 0);
  });

  for (final status in DownloadStatus.values) {
    test('directory scan respects ${status.name} download files', () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-scan-download-',
      );
      final file = File(
        '${directory.path}${Platform.pathSeparator}Artist - Song.mp3',
      );
      final partialFile = File('${file.path}.part');
      await file.writeAsBytes([255, 251, 144, 100, 0]);
      await partialFile.writeAsBytes([255, 251, 144, 100, 0]);
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
      );
      controller.settings = AppSettings(downloadDirectory: directory.path);
      controller.downloadTasks = [_scanDownloadTask(file.path, status)];
      try {
        expect(
          await controller.scanCurrentDownloadDirectory(),
          status == DownloadStatus.completed ? 1 : 0,
        );
        expect(
          controller.downloadedTracks,
          hasLength(status == DownloadStatus.completed ? 1 : 0),
        );
        expect(await file.readAsBytes(), [255, 251, 144, 100, 0]);
      } finally {
        controller.dispose();
        await file.delete();
        await partialFile.delete();
        await directory.delete();
      }
    });
  }

  for (final completesDuringScan in [false, true]) {
    test(
      'scan rechecks download ownership after metadata I/O (complete=$completesDuringScan)',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'qingting-scan-race-',
        );
        final file = File('${directory.path}${Platform.pathSeparator}song.mp3');
        await file.writeAsBytes(
          Id3LyricsEmbedder.embedMetadataBytes(
            [255, 251, 144, 100, 0],
            title: 'Old title',
            artist: 'Artist',
            cover: Id3CoverImage(
              mimeType: 'image/png',
              bytes: Uint8List.fromList([1, 2, 3]),
            ),
          ),
        );
        final storage = _BlockingScanCoverStorage();
        final controller = AppController(
          source: _FakeMusicSource(),
          storage: storage,
          player: _FakePlaybackService(),
        );
        controller.settings = AppSettings(downloadDirectory: directory.path);
        try {
          final scanning = controller.scanCurrentDownloadDirectory();
          await storage.started.future;
          controller.downloadTasks = [
            _scanDownloadTask(
              file.path,
              completesDuringScan
                  ? DownloadStatus.completed
                  : DownloadStatus.downloading,
            ),
          ];
          final completed = DownloadedTrack(
            id: 'downloaded',
            title: 'New title',
            artist: 'Artist',
            path: file.path,
            format: 'mp3',
            downloadedAt: DateTime.now(),
            sourceUrl: 'https://example.test/song',
          );
          if (completesDuringScan) controller.downloadedTracks = [completed];
          storage.release.complete();
          expect(await scanning, 0);
          expect(
            controller.downloadedTracks,
            completesDuringScan ? [completed] : isEmpty,
          );
        } finally {
          controller.dispose();
          await file.delete();
          await directory.delete();
        }
      },
    );
  }

  test('first play toggle opens a restored queue item', () async {
    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    const item = PlayerItem(
      id: 'restored-track',
      title: 'Restored Track',
      artist: 'Artist',
      uri: 'https://example.test/audio.mp3',
    );
    controller.queue = [item];
    controller.currentQueueIndex = 0;

    await controller.togglePlayPause();

    expect(player.openCalls, 1);
    expect(player.playOrPauseCalls, 0);
    expect(player.openedItem, same(item));

    await controller.togglePlayPause();

    expect(player.openCalls, 1);
    expect(player.playOrPauseCalls, 1);

    controller.dispose();
  });

  test(
    'lyric seeking rejects missing, stale, and out-of-range times',
    () async {
      final player = _FakePlaybackService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: player,
      );
      const item = PlayerItem(
        id: 'current-track',
        title: 'Current Track',
        artist: 'Artist',
        uri: 'https://example.test/current.mp3',
        lyrics: '第一句\n第二句',
      );
      const staleItem = PlayerItem(
        id: 'stale-track',
        title: 'Stale Track',
        artist: 'Artist',
        uri: 'https://example.test/stale.mp3',
      );
      controller.queue = [item, staleItem];
      controller.currentQueueIndex = 0;
      player.openedItem = item;
      player.duration = const Duration(minutes: 3);
      addTearDown(controller.dispose);

      expect(await controller.seekToLyricLine(item, null), isFalse);
      expect(
        await controller.seekToLyricLine(item, const Duration(minutes: 3)),
        isFalse,
      );
      expect(
        await controller.seekToLyricLine(
          staleItem,
          const Duration(seconds: 30),
        ),
        isFalse,
      );
      expect(player.seekCalls, isEmpty);
      expect(controller.currentQueueIndex, 0);

      expect(
        await controller.seekToLyricLine(item, const Duration(seconds: 30)),
        isTrue,
      );
      expect(player.seekCalls, [const Duration(seconds: 30)]);
    },
  );

  testWidgets('tapping untimed lyrics does not seek or advance the queue', (
    tester,
  ) async {
    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    const item = PlayerItem(
      id: 'plain-lyrics-track',
      title: 'Plain Lyrics Track',
      artist: 'Artist',
      uri: 'https://example.test/plain.mp3',
      lyrics: '第一句无时间歌词\n第二句无时间歌词',
    );
    const nextItem = PlayerItem(
      id: 'next-track',
      title: 'Next Track',
      artist: 'Artist',
      uri: 'https://example.test/next.mp3',
    );
    controller.queue = [item, nextItem];
    controller.currentQueueIndex = 0;
    player.openedItem = item;
    player.duration = const Duration(minutes: 3);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(home: app.HomeShell(controller: controller)),
    );
    await tester.tap(find.text('Plain Lyrics Track'));
    await tester.pumpAndSettle();
    expect(find.text('第一句无时间歌词'), findsOneWidget);

    await tester.tap(find.text('第一句无时间歌词'));
    await tester.pump();

    expect(player.seekCalls, isEmpty);
    expect(controller.currentQueueIndex, 0);
    expect(player.openedItem, item);
  });

  testWidgets(
    'desktop lyrics cache follows seeks, offsets, content changes and toggles',
    (tester) async {
      const channel = MethodChannel('qingting/desktop_lyrics');
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final player = _FakePlaybackService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: player,
      );
      addTearDown(controller.dispose);
      const item = PlayerItem(
        id: 'cached-lyrics',
        title: 'Cached Lyrics',
        artist: 'Artist',
        uri: 'https://example.test/cached.mp3',
        lyrics: '[00:01.00]第一句\n[00:03.00]第二句',
      );
      controller.settings = const AppSettings(
        downloadDirectory: 'music',
        desktopLyrics: DesktopLyricsSettings(enabled: true),
      );
      controller.queue = [item];
      controller.currentQueueIndex = 0;
      await tester.pumpWidget(
        MaterialApp(home: app.HomeShell(controller: controller)),
      );
      await tester.pumpAndSettle();
      calls.clear();

      Future<void> seekTo(int milliseconds) async {
        await player.seek(Duration(milliseconds: milliseconds));
        await tester.pump();
      }

      void expectUpdate(String text) {
        expect(calls.map((call) => call.method), ['update']);
        expect((calls.single.arguments as Map)['text'], text);
        calls.clear();
      }

      void expectHidden() {
        expect(calls.map((call) => call.method), ['hide']);
        calls.clear();
      }

      await seekTo(1000);
      expectUpdate('第一句');
      await seekTo(1500);
      expect(calls, isEmpty); // The same line must not be sent again.
      await seekTo(3000);
      expectUpdate('第二句');
      await seekTo(1100);
      expectUpdate('第一句');
      await seekTo(900);
      expectHidden();

      controller.setDesktopLyricsSettings(
        const DesktopLyricsSettings(enabled: true, delayMilliseconds: -500),
      );
      await tester.pump();
      expectUpdate('第一句');
      controller.setDesktopLyricsSettings(
        const DesktopLyricsSettings(enabled: true, delayMilliseconds: 500),
      );
      await tester.pump();
      expectHidden();
      await seekTo(2000);
      expectUpdate('第一句');

      // Editing lyrics on the same song must invalidate the cached lines.
      controller.queue = [item.copyWith(lyrics: '[00:01.00]修改后的歌词')];
      player.onChanged?.call();
      await tester.pump();
      expectUpdate('修改后的歌词');
      controller.queue = [controller.queue.single.copyWith(title: '新标题')];
      player.onChanged?.call();
      await tester.pump();
      expect(calls, isEmpty);

      const nextItem = PlayerItem(
        id: 'cached-lyrics',
        title: 'Next Track',
        artist: 'Artist',
        uri: 'https://example.test/next.mp3',
      );
      controller.queue = [nextItem];
      player.onChanged?.call();
      await tester.pump();
      expectHidden();
      controller.queue = [nextItem.copyWith(lyrics: '[00:01.00]稍后补全的歌词')];
      player.onChanged?.call();
      await tester.pump();
      expectUpdate('稍后补全的歌词');
      controller.queue = [nextItem.copyWith(lyrics: '')];
      player.onChanged?.call();
      await tester.pump();
      expectHidden();
      controller.queue = [nextItem.copyWith(lyrics: '[00:01.00]恢复的歌词')];
      player.onChanged?.call();
      await tester.pump();
      expectUpdate('恢复的歌词');

      controller.setDesktopLyricsSettings(
        const DesktopLyricsSettings(enabled: false),
      );
      await tester.pump();
      expectHidden();
      controller.queue = [item.copyWith(lyrics: '[00:01.00]关闭时更换的歌词')];
      player.onChanged?.call();
      await seekTo(2500);
      expect(calls, isEmpty);
      controller.setDesktopLyricsSettings(
        const DesktopLyricsSettings(enabled: true),
      );
      await tester.pump();
      expectUpdate('关闭时更换的歌词');

      controller.queue = [];
      player.onChanged?.call();
      await tester.pump();
      expectHidden();
      await controller.preferences.flush();
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isWindows && !Platform.isAndroid,
  );

  test(
    'seeking to the progress end stays before playback completion',
    () async {
      final player = _FakePlaybackService()
        ..duration = const Duration(minutes: 3);
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: player,
      );
      addTearDown(controller.dispose);

      expect(
        controller.maximumSeekPosition,
        const Duration(minutes: 2, seconds: 59, milliseconds: 750),
      );

      await controller.seekTo(const Duration(minutes: 3));
      await controller.seekTo(const Duration(minutes: 4));
      await controller.seekTo(const Duration(seconds: -1));
      await controller.seekTo(const Duration(seconds: 30));

      expect(player.seekCalls, [
        const Duration(minutes: 2, seconds: 59, milliseconds: 750),
        const Duration(minutes: 2, seconds: 59, milliseconds: 750),
        Duration.zero,
        const Duration(seconds: 30),
      ]);
    },
  );

  test('finishing the queue starts a newly shuffled round', () async {
    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    const first = PlayerItem(
      id: 'first',
      title: 'First',
      artist: 'Artist',
      uri: 'https://example.test/first.mp3',
    );
    const second = PlayerItem(
      id: 'second',
      title: 'Second',
      artist: 'Artist',
      uri: 'https://example.test/second.mp3',
    );
    const third = PlayerItem(
      id: 'third',
      title: 'Third',
      artist: 'Artist',
      uri: 'https://example.test/third.mp3',
    );
    controller.queue = [first, second, third];
    controller.currentQueueIndex = 2;
    controller.shuffleEnabled = false;

    await controller.playNext();

    expect(controller.currentQueueIndex, 0);
    expect(controller.shuffleEnabled, isTrue);
    expect(controller.currentItem, isNot(third));
    expect(controller.queue.map((item) => item.id).toSet(), {
      'first',
      'second',
      'third',
    });
    expect(player.openedItem, controller.currentItem);
    controller.dispose();
  });

  test('rapid next requests share one queue transition', () async {
    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    controller.queue = const [
      PlayerItem(
        id: 'first',
        title: 'First',
        artist: 'Artist',
        uri: 'https://example.test/first.mp3',
      ),
      PlayerItem(
        id: 'second',
        title: 'Second',
        artist: 'Artist',
        uri: 'https://example.test/second.mp3',
      ),
      PlayerItem(
        id: 'third',
        title: 'Third',
        artist: 'Artist',
        uri: 'https://example.test/third.mp3',
      ),
    ];
    controller.currentQueueIndex = 2;

    await Future.wait([controller.playNext(), controller.playNext()]);

    expect(controller.currentQueueIndex, 0);
    expect(player.openCalls, 1);
    expect(player.openedItem, controller.currentItem);
    controller.dispose();
  });

  test('queue persistence failure does not prevent playback', () async {
    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FailingQueueStorageService(),
      player: player,
    );
    const item = PlayerItem(
      id: 'play-despite-save-error',
      title: 'Playable',
      artist: 'Artist',
      uri: 'https://example.test/playable.mp3',
    );
    controller.queue = [item];

    await controller.playQueueAt(0);

    expect(player.openedItem, item);
    expect(controller.globalMessage, contains('播放队列保存失败'));
    controller.dispose();
  });

  test('a single-item queue starts another round after completion', () async {
    final player = _FakePlaybackService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );
    const item = PlayerItem(
      id: 'only',
      title: 'Only',
      artist: 'Artist',
      uri: 'https://example.test/only.mp3',
    );
    controller.queue = [item];
    controller.currentQueueIndex = 0;

    player.onCompleted?.call();
    await Future<void>.delayed(Duration.zero);

    expect(controller.currentQueueIndex, 0);
    expect(player.openCalls, 1);
    expect(player.openedItem, item);
    controller.dispose();
  });

  test(
    'removing the current shuffled item hydrates the next embedded lyrics',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-remove-current-lyrics-',
      );
      final firstFile = File(
        '${directory.path}${Platform.pathSeparator}first.mp3',
      );
      final secondFile = File(
        '${directory.path}${Platform.pathSeparator}second.mp3',
      );
      final player = _FakePlaybackService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: player,
      );

      try {
        await firstFile.writeAsBytes(const [0xFF, 0xFB, 0x90, 0x64]);
        await secondFile.writeAsBytes(const [0xFF, 0xFB, 0x90, 0x64]);
        await Id3LyricsEmbedder.embedMetadata(
          firstFile,
          title: 'First',
          artist: 'Artist',
          lyrics: '[00:01.00]First lyric',
        );
        await Id3LyricsEmbedder.embedMetadata(
          secondFile,
          title: 'Second',
          artist: 'Artist',
          lyrics: '[00:01.00]Second lyric',
        );
        controller.downloadedTracks = [
          DownloadedTrack(
            id: 'first',
            title: 'First',
            artist: 'Artist',
            path: firstFile.path,
            format: 'mp3',
            downloadedAt: DateTime(2026),
            sourceUrl: '',
            album: 'Album',
          ),
          DownloadedTrack(
            id: 'second',
            title: 'Second',
            artist: 'Artist',
            path: secondFile.path,
            format: 'mp3',
            downloadedAt: DateTime(2026),
            sourceUrl: '',
            album: 'Album',
          ),
        ];

        await controller.startRandomLibraryPlayback();

        expect(controller.queue, hasLength(2));
        expect(controller.queue.first.lyrics, isNotEmpty);
        expect(controller.queue.last.lyrics, isNull);

        await controller.removeQueueAt(0);

        expect(controller.currentQueueIndex, 0);
        expect(controller.currentItem?.lyrics, isNotEmpty);
        expect(player.openedItem?.lyrics, isNull);
        expect(player.openedItem?.uri, controller.currentItem?.uri);
        expect(player.openCalls, 2);
      } finally {
        controller.dispose();
        await directory.delete(recursive: true);
      }
    },
  );

  test('switches music source and repeats the current search', () async {
    final sourceA = _SearchMusicSource('source-a', '来源 A');
    final sourceB = _SearchMusicSource('source-b', '来源 B');
    final controller = AppController(
      source: sourceA,
      sources: [sourceA, sourceB],
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );

    await controller.search('晴天');
    await controller.switchToNextSource();

    expect(controller.source, same(sourceB));
    expect(controller.searchResults.single.source, '来源 B');
    expect(sourceA.searchCalls, 1);
    expect(sourceB.searchCalls, 1);

    controller.dispose();
  });

  for (final status in [403, 429, 520]) {
    test('HTTP $status never blocks subsequent source requests', () async {
      final source = _ControlledSearchMusicSource();
      final controller = AppController(
        source: source,
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
      );
      addTearDown(controller.dispose);

      final rejected = controller.search('首次搜索');
      await source.waitForCalls(1);
      source.fail(0, 'HTTP $status');
      await rejected;

      expect(controller.searchError, contains('HTTP $status'));
      if (status == 403) {
        expect(controller.searchError, contains('代理'));
      }
      expect(controller.searchError, isNot(contains('青听已暂停')));
      expect(controller.searchError, isNot(contains('冷却')));

      final retry = controller.search('再次被拒绝');
      await source.waitForCalls(2);
      source.fail(1, 'HTTP $status');
      await retry;
      expect(controller.searchError, contains('HTTP $status'));

      final resumed = controller.search('恢复网络后重试');
      await source.waitForCalls(3);
      source.complete(2, keyword: '恢复网络后重试');
      await resumed;

      expect(controller.searchResults.single.title, '恢复网络后重试');
      expect(controller.searchError, isNull);
    });
  }

  test('only the latest overlapping search can update results', () async {
    final source = _ControlledSearchMusicSource();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );

    final olderSearch = controller.search('旧关键词');
    await source.waitForCalls(1);
    final newerSearch = controller.search('新关键词');
    source.complete(0, keyword: '旧关键词');
    await source.waitForCalls(2);
    source.complete(1, keyword: '新关键词');
    await Future.wait([olderSearch, newerSearch]);

    expect(controller.searchQuery, '新关键词');
    expect(controller.searchResults.single.title, '新关键词');
    expect(controller.searchError, isNull);
    expect(controller.isSearching, isFalse);
    controller.dispose();
  });

  test('a burst of searches only sends the latest keyword', () async {
    final source = _ControlledSearchMusicSource();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    addTearDown(controller.dispose);

    final searches = [
      for (var index = 0; index < 20; index += 1)
        controller.search('关键词 $index'),
    ];
    await source.waitForCalls(1);
    expect(source.keywords, ['关键词 19']);
    source.complete(0, keyword: '关键词 19');
    await Future.wait(searches);

    expect(source.calls, 1);
    expect(controller.searchResults.single.title, '关键词 19');
    expect(controller.searchError, isNull);
    expect(controller.isSearching, isFalse);
  });

  test('skips superseded searches queued behind an active request', () async {
    final source = _ControlledSearchMusicSource();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    addTearDown(controller.dispose);

    final active = controller.search('正在请求');
    await source.waitForCalls(1);
    final obsolete = controller.search('过期关键词');
    final latest = controller.search('最新关键词');
    source.complete(0, keyword: '正在请求');
    await source.waitForCalls(2);
    expect(source.keywords, ['正在请求', '最新关键词']);
    expect(controller.isSearching, isTrue);
    source.complete(1, keyword: '最新关键词');
    await Future.wait([active, obsolete, latest]);

    expect(source.calls, 2);
    expect(controller.searchResults.single.title, '最新关键词');
    expect(controller.searchError, isNull);
    expect(controller.isSearching, isFalse);
  });

  test('rechecks search relevance after waiting for the request gap', () async {
    final source = _ControlledSearchMusicSource();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    addTearDown(controller.dispose);

    final active = controller.search('首次搜索');
    await source.waitForCalls(1);
    source.complete(0, keyword: '首次搜索');
    await active;

    final obsolete = controller.search('等待间隔');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(source.calls, 1);
    final latest = controller.search('最后搜索');
    await source.waitForCalls(2);
    expect(source.keywords, ['首次搜索', '最后搜索']);
    expect(
      source.startedAt[1].difference(source.startedAt[0]),
      greaterThanOrEqualTo(const Duration(seconds: 2)),
    );
    source.complete(1, keyword: '最后搜索');
    await Future.wait([obsolete, latest]);

    expect(controller.searchResults.single.title, '最后搜索');
    expect(controller.searchError, isNull);
  });

  test('clearing the query drops queued searches without a request', () async {
    final source = _ControlledSearchMusicSource();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    addTearDown(controller.dispose);

    final active = controller.search('正在请求');
    await source.waitForCalls(1);
    final queued = controller.search('尚未请求');
    await controller.search('   ');
    source.complete(0, keyword: '正在请求');
    await Future.wait([active, queued]).timeout(const Duration(seconds: 1));

    expect(source.keywords, ['正在请求']);
    expect(controller.searchResults, isEmpty);
    expect(controller.searchError, isNull);
    expect(controller.isSearching, isFalse);
  });

  test('disposing drops searches that have not been sent', () async {
    final source = _ControlledSearchMusicSource();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );

    final active = controller.search('正在请求');
    await source.waitForCalls(1);
    final queued = controller.search('尚未请求');
    controller.dispose();
    source.complete(0, keyword: '正在请求');
    await Future.wait([active, queued]).timeout(const Duration(seconds: 1));

    expect(source.keywords, ['正在请求']);
  });

  test('disposing during search ignores the late response', () async {
    final source = _ControlledSearchMusicSource();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );

    final search = controller.search('稍后返回');
    await source.waitForCalls(1);
    controller.dispose();
    source.complete(0, keyword: '稍后返回');

    await search;
  });

  test('prevents adding the same track to the download queue twice', () async {
    final source = _PlayableMusicSource();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    final result = source.result;
    controller.downloadTasks = [
      DownloadTask(
        id: 'existing-task',
        track: result,
        candidate: const AudioCandidate(
          url: 'https://example.test/song.mp3',
          format: 'mp3',
        ),
        status: DownloadStatus.downloading,
        progress: 0.5,
        savePath: 'song.mp3',
      ),
    ];

    final start = await controller.startDownload(result);

    expect(start.didFail, isTrue);
    expect(start.message, contains('已在下载队列中'));
    expect(source.loadCalls, 0);
    controller.dispose();
  });

  test('failed queue persistence rolls back a new download task', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-download-persistence-failure-',
    );
    final savePath =
        '${directory.path}${Platform.pathSeparator}not-persisted.mp3';
    final source = _PlayableMusicSource();
    final controller = AppController(
      source: source,
      storage: _FailingDownloadTaskStorageService(savePath),
      player: _FakePlaybackService(),
    );
    controller.settings = AppSettings(downloadDirectory: directory.path);

    try {
      final start = await controller.startDownload(source.result);

      expect(start.didFail, isTrue);
      expect(controller.downloadTasks, isEmpty);
      expect(await File(savePath).exists(), isFalse);
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  });

  test('bootstrap restores a saved disabled shuffle mode', () async {
    const item = PlayerItem(
      id: 'saved-item',
      title: 'Saved Song',
      artist: 'Saved Artist',
      uri: 'https://example.test/saved.mp3',
    );
    final storage = _BootstrapStorageService(
      queue: const SavedPlayerQueue(
        items: [item],
        currentIndex: 0,
        shuffleEnabled: false,
      ),
    );
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: storage,
      player: _FakePlaybackService(),
    );

    await controller.bootstrap();

    expect(controller.bootstrapStatus, AppBootstrapStatus.ready);
    expect(controller.shuffleEnabled, isFalse);
    controller.dispose();
  });

  test(
    'bootstrap restores valid pending album reviews and removes stale ones',
    () async {
      final validTrack = DownloadedTrack(
        id: 'valid',
        title: 'Valid Song',
        artist: 'Artist',
        path: 'valid.mp3',
        format: 'mp3',
        downloadedAt: DateTime(2026, 7, 11),
        sourceUrl: '',
      );
      final completedTrack = DownloadedTrack(
        id: 'completed',
        title: 'Completed Song',
        artist: 'Artist',
        path: 'completed.mp3',
        format: 'mp3',
        downloadedAt: DateTime(2026, 7, 11),
        sourceUrl: '',
        album: 'Existing Album',
      );
      PendingAlbumMatch pendingFor(DownloadedTrack track) => PendingAlbumMatch(
        trackId: track.id,
        trackPath: track.path,
        title: track.title,
        artist: track.artist,
        candidates: const [
          AlbumMetadataMatch(
            album: 'Candidate Album',
            recordingTitle: 'Valid Song',
            recordingArtist: 'Artist',
            score: 90,
          ),
        ],
      );
      final storage = _BootstrapStorageService(
        tracks: [validTrack, completedTrack],
        pendingAlbumMatches: [
          pendingFor(validTrack),
          pendingFor(completedTrack),
        ],
      );
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: _FakePlaybackService(),
      );

      await controller.bootstrap();
      await controller.flushPendingWrites();

      expect(controller.pendingAlbumMatches, hasLength(1));
      expect(controller.pendingAlbumMatches.single.trackId, 'valid');
      expect(storage.savedPendingAlbumMatches, hasLength(1));
      controller.dispose();
    },
  );

  test('bootstrap exposes failure state and can retry', () async {
    final storage = _RetryBootstrapStorageService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: storage,
      player: _FakePlaybackService(),
    );

    await controller.bootstrap();

    expect(controller.bootstrapStatus, AppBootstrapStatus.error);
    expect(controller.bootstrapError, isNotEmpty);
    expect(controller.isReady, isFalse);

    await controller.bootstrap();

    expect(storage.loadSettingsCalls, 2);
    expect(controller.bootstrapStatus, AppBootstrapStatus.ready);
    expect(controller.bootstrapError, isNull);
    expect(controller.isReady, isTrue);
    controller.dispose();
  });

  test(
    'corrupt bootstrap shows recovery details and shutdown preserves restored files',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-bootstrap-corrupt-',
      );
      final storage = StorageService(supportDirectory: directory);
      await storage.saveSettings(
        AppSettings(downloadDirectory: directory.path),
      );
      await storage.saveDownloadTasks([]);
      final taskFile = File('${directory.path}/download_tasks.json');
      final taskModified = (await taskFile.stat()).modified;
      final primary = File('${directory.path}/downloads.json');
      final backup = File('${primary.path}.bak');
      await primary.writeAsString('{broken-primary');
      await backup.writeAsString('{broken-backup');
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: _FakePlaybackService(),
      );
      try {
        await controller.bootstrap();
        expect(controller.bootstrapStatus, AppBootstrapStatus.error);
        expect(controller.bootstrapError, contains('已保留原文件并暂停保存'));
        expect(controller.bootstrapError, contains(directory.path));
        expect(controller.bootstrapError, contains('downloads.json'));
        controller.dispose();
        await controller.flushPendingWrites();
        expect(await primary.readAsString(), '{broken-primary');
        expect(await backup.readAsString(), '{broken-backup');
        expect((await taskFile.stat()).modified, taskModified);
      } finally {
        await directory.delete(recursive: true);
      }
    },
  );

  test('bootstrap can retry after repairing damaged library data', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-bootstrap-repair-',
    );
    final storage = StorageService(supportDirectory: directory);
    await storage.saveSettings(AppSettings(downloadDirectory: directory.path));
    final primary = File('${directory.path}/downloads.json');
    await primary.writeAsString('{broken');
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: storage,
      player: _FakePlaybackService(),
    );
    try {
      await controller.bootstrap();
      expect(controller.bootstrapStatus, AppBootstrapStatus.error);
      await primary.writeAsString('[]');
      await controller.bootstrap();
      expect(controller.bootstrapStatus, AppBootstrapStatus.ready);
      expect(controller.bootstrapError, isNull);
      await storage.saveMyMusic(
        const MyMusicData(favoriteTrackPaths: ['song.mp3']),
      );
      expect((await storage.loadMyMusic()).favoriteTrackPaths, ['song.mp3']);
    } finally {
      controller.dispose();
      await controller.flushPendingWrites();
      await directory.delete(recursive: true);
    }
  });

  test('flushPendingWrites saves the latest debounced settings once', () async {
    final storage = _RecordingSettingsStorageService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: storage,
      player: _FakePlaybackService(),
    );
    controller.settings = const AppSettings(downloadDirectory: 'music');

    await controller.setVolume(37);
    controller.setDesktopLyricsSettings(
      const DesktopLyricsSettings(enabled: true, fontSize: 28),
    );

    expect(storage.saveSettingsCalls, 0);
    await controller.flushPendingWrites();

    expect(storage.saveSettingsCalls, 1);
    expect(storage.lastSettings?.volume, 37);
    expect(storage.lastSettings?.desktopLyrics.enabled, isTrue);
    expect(storage.lastSettings?.desktopLyrics.fontSize, 28);

    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(storage.saveSettingsCalls, 1);
    controller.dispose();
  });

  test('bootstrap pauses an interrupted persisted download', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-restored-download-',
    );
    final savePath = '${directory.path}${Platform.pathSeparator}partial.m4a';
    await File(savePath).writeAsBytes(const [1, 2, 3]);
    final source = _AlbumDownloadMusicSource();
    final interrupted = DownloadTask(
      id: 'interrupted-task',
      track: source.result,
      candidate: const AudioCandidate(
        url: 'https://example.test/test.m4a',
        format: 'm4a',
      ),
      status: DownloadStatus.downloading,
      progress: 0.1,
      savePath: savePath,
      receivedBytes: 1,
      totalBytes: 6,
    );
    final storage = _BootstrapStorageService(tasks: [interrupted]);
    final controller = AppController(
      source: source,
      storage: storage,
      player: _FakePlaybackService(),
    );

    try {
      await controller.bootstrap();

      final restored = controller.downloadTasks.single;
      expect(restored.status, DownloadStatus.paused);
      expect(restored.receivedBytes, 3);
      expect(restored.progress, 0.5);
      expect(storage.savedTasks.single.status, DownloadStatus.paused);
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  });

  test('resume download appends a valid HTTP range response', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-range-download-',
    );
    final savePath = '${directory.path}${Platform.pathSeparator}resume.m4a';
    await File(savePath).writeAsBytes(const [255, 251, 3]);
    final source = _AlbumDownloadMusicSource();
    final adapter = _RangeAudioDownloadAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final controller = AppController(
      source: source,
      storage: _DownloadStorageService(savePath),
      player: _FakePlaybackService(),
      downloadDio: dio,
      albumMetadata: _RecordingAlbumMetadataService(),
    );
    controller.downloadTasks = [
      DownloadTask(
        id: 'range-task',
        track: source.result,
        candidate: const AudioCandidate(
          url: 'https://example.test/test.m4a',
          format: 'm4a',
        ),
        status: DownloadStatus.paused,
        progress: 0.5,
        savePath: savePath,
        receivedBytes: 3,
        totalBytes: 6,
        resumeValidator: '"range-etag"',
      ),
    ];

    try {
      controller.retryDownload('range-task');
      for (var attempt = 0; attempt < 100; attempt += 1) {
        final status = controller.downloadTasks.single.status;
        if (status == DownloadStatus.completed ||
            status == DownloadStatus.failed) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      final task = controller.downloadTasks.single;
      expect(task.status, DownloadStatus.completed, reason: task.error);
      expect(adapter.rangeHeader, 'bytes=3-');
      expect(await File(savePath).readAsBytes(), const [255, 251, 3, 4, 5, 6]);
      expect(task.resumeValidator, '"range-etag"');
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  });

  test('resume download overwrites when the server ignores range', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-range-fallback-',
    );
    final savePath = '${directory.path}${Platform.pathSeparator}fallback.m4a';
    await File(savePath).writeAsBytes(const [255, 251, 3]);
    final source = _AlbumDownloadMusicSource();
    final adapter = _RangeAudioDownloadAdapter(
      statusCode: 200,
      payload: const [255, 251, 7, 8],
      contentRange: null,
    );
    final controller = AppController(
      source: source,
      storage: _DownloadStorageService(savePath),
      player: _FakePlaybackService(),
      downloadDio: Dio()..httpClientAdapter = adapter,
      albumMetadata: _RecordingAlbumMetadataService(),
    );
    controller.downloadTasks = [
      DownloadTask(
        id: 'range-fallback-task',
        track: source.result,
        candidate: const AudioCandidate(
          url: 'https://example.test/test.m4a',
          format: 'm4a',
        ),
        status: DownloadStatus.paused,
        progress: 0.5,
        savePath: savePath,
        receivedBytes: 3,
        totalBytes: 6,
        resumeValidator: '"range-etag"',
      ),
    ];

    try {
      controller.retryDownload('range-fallback-task');
      for (var attempt = 0; attempt < 100; attempt += 1) {
        final status = controller.downloadTasks.single.status;
        if (status == DownloadStatus.completed ||
            status == DownloadStatus.failed) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      final task = controller.downloadTasks.single;
      expect(task.status, DownloadStatus.completed, reason: task.error);
      expect(adapter.rangeHeader, 'bytes=3-');
      expect(await File(savePath).readAsBytes(), const [255, 251, 7, 8]);
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  });

  test('resume download restarts when the remote validator changed', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-range-validator-',
    );
    final savePath = '${directory.path}${Platform.pathSeparator}validator.m4a';
    await File(savePath).writeAsBytes(const [255, 251, 3]);
    final source = _AlbumDownloadMusicSource();
    final adapter = _ChangedValidatorDownloadAdapter();
    final controller = AppController(
      source: source,
      storage: _DownloadStorageService(savePath),
      player: _FakePlaybackService(),
      downloadDio: Dio()..httpClientAdapter = adapter,
      albumMetadata: _RecordingAlbumMetadataService(),
    );
    controller.downloadTasks = [
      DownloadTask(
        id: 'changed-validator-task',
        track: source.result,
        candidate: const AudioCandidate(
          url: 'https://example.test/test.m4a',
          format: 'm4a',
        ),
        status: DownloadStatus.paused,
        progress: 0.5,
        savePath: savePath,
        receivedBytes: 3,
        totalBytes: 6,
        resumeValidator: '"old-etag"',
      ),
    ];

    try {
      controller.retryDownload('changed-validator-task');
      for (var attempt = 0; attempt < 100; attempt += 1) {
        final status = controller.downloadTasks.single.status;
        if (status == DownloadStatus.completed ||
            status == DownloadStatus.failed) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      final task = controller.downloadTasks.single;
      expect(task.status, DownloadStatus.completed, reason: task.error);
      expect(adapter.calls, 2);
      expect(adapter.firstRangeHeader, 'bytes=3-');
      expect(await File(savePath).readAsBytes(), const [255, 251, 7, 6, 5, 4]);
      expect(task.resumeValidator, '"new-etag"');
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  });

  test(
    'oversized local range file is discarded and downloaded again',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-range-oversized-',
      );
      final savePath =
          '${directory.path}${Platform.pathSeparator}oversized.m4a';
      await File(savePath).writeAsBytes(const [1, 2, 3, 4, 5, 6, 7, 8]);
      final source = _AlbumDownloadMusicSource();
      final adapter = _Range416ThenFullDownloadAdapter();
      final controller = AppController(
        source: source,
        storage: _DownloadStorageService(savePath),
        player: _FakePlaybackService(),
        downloadDio: Dio()..httpClientAdapter = adapter,
        albumMetadata: _RecordingAlbumMetadataService(),
      );
      controller.downloadTasks = [
        DownloadTask(
          id: 'range-oversized-task',
          track: source.result,
          candidate: const AudioCandidate(
            url: 'https://example.test/test.m4a',
            format: 'm4a',
          ),
          status: DownloadStatus.paused,
          progress: 1,
          savePath: savePath,
          receivedBytes: 8,
          totalBytes: 6,
          resumeValidator: '"old-etag"',
        ),
      ];

      try {
        controller.retryDownload('range-oversized-task');
        for (var attempt = 0; attempt < 100; attempt += 1) {
          final status = controller.downloadTasks.single.status;
          if (status == DownloadStatus.completed ||
              status == DownloadStatus.failed) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }

        final task = controller.downloadTasks.single;
        expect(task.status, DownloadStatus.completed, reason: task.error);
        expect(adapter.calls, 2);
        expect(adapter.firstRangeHeader, 'bytes=8-');
        expect(await File(savePath).readAsBytes(), const [
          255,
          251,
          7,
          6,
          5,
          4,
        ]);
      } finally {
        controller.dispose();
        await directory.delete(recursive: true);
      }
    },
  );

  test('short download response is rejected as incomplete', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-short-download-',
    );
    final savePath = '${directory.path}${Platform.pathSeparator}short.m4a';
    final source = _AlbumDownloadMusicSource();
    final controller = AppController(
      source: source,
      storage: _DownloadStorageService(savePath),
      player: _FakePlaybackService(),
      downloadDio: Dio()..httpClientAdapter = _ShortAudioDownloadAdapter(),
      albumMetadata: _RecordingAlbumMetadataService(),
    );

    try {
      final start = await controller.startDownload(
        source.result,
        allowNonMp3: true,
      );
      expect(start.didStart, isTrue);
      for (var attempt = 0; attempt < 100; attempt += 1) {
        final status = controller.downloadTasks.single.status;
        if (status == DownloadStatus.completed ||
            status == DownloadStatus.failed) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      final task = controller.downloadTasks.single;
      expect(task.status, DownloadStatus.failed);
      expect(task.error, contains('下载响应提前结束'));
      expect(controller.downloadedTracks, isEmpty);
      expect(await File(savePath).readAsBytes(), const [1, 2, 3]);
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  });

  test('pause and immediate retry never runs the same task twice', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-single-download-worker-',
    );
    final savePath =
        '${directory.path}${Platform.pathSeparator}single-worker.m4a';
    final source = _ControlledDeferredDownloadSource();
    final adapter = _CountingAudioDownloadAdapter();
    final controller = AppController(
      source: source,
      storage: _DownloadStorageService(savePath),
      player: _FakePlaybackService(),
      downloadDio: Dio()..httpClientAdapter = adapter,
      albumMetadata: _RecordingAlbumMetadataService(),
    );
    controller.settings = const AppSettings(
      downloadDirectory: '',
      concurrentDownloads: 2,
    );
    controller.downloadTasks = [
      DownloadTask(
        id: 'single-worker-task',
        track: source.result,
        candidate: const AudioCandidate(
          url: 'deferred-download://prepare',
          format: 'm4a',
        ),
        status: DownloadStatus.paused,
        progress: 0,
        savePath: savePath,
        lyrics: '[00:01.00]测试歌词',
      ),
    ];

    try {
      controller.retryDownload('single-worker-task');
      await source.firstPreparationStarted.future;

      controller.pauseDownload('single-worker-task');
      controller.retryDownload('single-worker-task');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(source.prepareCalls, 1);
      expect(source.maxConcurrentPreparations, 1);
      expect(adapter.calls, 0);

      source.finishFirstPreparation();
      for (var attempt = 0; attempt < 100; attempt += 1) {
        final status = controller.downloadTasks.single.status;
        if (status == DownloadStatus.completed ||
            status == DownloadStatus.failed) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      final task = controller.downloadTasks.single;
      expect(task.status, DownloadStatus.completed, reason: task.error);
      expect(source.maxConcurrentPreparations, 1);
      expect(adapter.calls, 1);
    } finally {
      controller.dispose();
      await directory.delete(recursive: true);
    }
  });

  test('cancel during cover processing never becomes completed', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-cancel-post-processing-',
    );
    final savePath =
        '${directory.path}${Platform.pathSeparator}cancel-cover.mp3';
    final source = _CoverDownloadMusicSource();
    final adapter = _ControlledCoverDownloadAdapter();
    final controller = AppController(
      source: source,
      storage: _DownloadStorageService(savePath),
      player: _FakePlaybackService(),
      downloadDio: Dio()..httpClientAdapter = adapter,
      albumMetadata: _RecordingAlbumMetadataService(),
    );

    try {
      final start = await controller.startDownload(source.result);
      expect(start.didStart, isTrue);
      await adapter.coverRequestStarted.future;
      expect(
        controller.downloadTasks.single.status,
        DownloadStatus.downloading,
      );

      controller.cancelDownload(controller.downloadTasks.single.id);
      expect(controller.downloadTasks.single.status, DownloadStatus.canceled);
      adapter.finishCoverRequest();

      for (var attempt = 0; attempt < 100; attempt += 1) {
        if (!await File(savePath).exists()) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(controller.downloadTasks.single.status, DownloadStatus.canceled);
      expect(controller.downloadedTracks, isEmpty);
      expect(await File(savePath).exists(), isFalse);
    } finally {
      if (!adapter.coverRequestFinished.isCompleted) {
        adapter.finishCoverRequest();
      }
      controller.dispose();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    }
  });

  test(
    'oversized cover response is canceled without failing the song',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-oversized-cover-',
      );
      final savePath =
          '${directory.path}${Platform.pathSeparator}oversized-cover.mp3';
      final source = _CoverDownloadMusicSource();
      final adapter = _OversizedCoverDownloadAdapter();
      final controller = AppController(
        source: source,
        storage: _DownloadStorageService(savePath),
        player: _FakePlaybackService(),
        downloadDio: Dio()..httpClientAdapter = adapter,
        albumMetadata: _RecordingAlbumMetadataService(),
      );

      try {
        final start = await controller.startDownload(source.result);
        expect(start.didStart, isTrue);
        await _waitForDownloadImport(controller);

        final task = controller.downloadTasks.single;
        expect(task.status, DownloadStatus.completed, reason: task.error);
        expect(adapter.coverStreamCanceled, isTrue);
        expect(controller.downloadedTracks, hasLength(1));
      } finally {
        controller.dispose();
        await controller.flushPendingWrites();
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      }
    },
  );

  test(
    'download replaces a source album with the default Apple match',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-album-match-',
      );
      final savePath =
          '${directory.path}${Platform.pathSeparator}album-match.m4a';
      final source = _AlbumDownloadMusicSource();
      final albumMetadata = _RecordingAlbumMetadataService();
      final dio = Dio()..httpClientAdapter = const _AudioDownloadAdapter();
      final controller = AppController(
        source: source,
        storage: _DownloadStorageService(savePath),
        player: _FakePlaybackService(),
        downloadDio: dio,
        albumMetadata: albumMetadata,
      );

      try {
        final start = await controller.startDownload(
          source.result,
          allowNonMp3: true,
        );
        expect(start.didStart, isTrue);

        await _waitForDownloadImport(controller);

        final task = controller.downloadTasks.single;
        expect(task.status, DownloadStatus.completed, reason: task.error);
        expect(albumMetadata.calls, 1);
        expect(
          albumMetadata.receivedDuration,
          const Duration(minutes: 3, seconds: 20),
        );
        expect(task.album, 'Apple Album');
        expect(controller.downloadedTracks.single.album, 'Apple Album');
        expect(controller.downloadedTracks.single.durationMs, 200000);
      } finally {
        controller.dispose();
        await controller.flushPendingWrites();
        await directory.delete(recursive: true);
      }
    },
  );

  for (final confident in [true, false]) {
    test(
      'download writes its highest scored album (${confident ? 'high score' : 'low score'})',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'qingting-download-album-',
        );
        final savePath = '${directory.path}/new-song.mp3';
        final source = _AlbumDownloadMusicSource(album: '', format: 'mp3');
        final storage = _ImportFailureStorage(savePath);
        final metadata = _PostDownloadAlbumMetadataService(
          confident: confident,
        );
        final controller = AppController(
          source: source,
          storage: storage,
          player: _FakePlaybackService(),
          downloadDio: Dio()..httpClientAdapter = const _AudioDownloadAdapter(),
          albumMetadata: metadata,
          lyricsService: _FakeLyricsService(),
        );
        controller.downloadedTracks = [
          DownloadedTrack(
            id: 'old-song',
            title: 'Older Song',
            artist: 'Other Artist',
            path: '${directory.path}/old-song.m4a',
            format: 'm4a',
            downloadedAt: DateTime(2026),
            sourceUrl: '',
          ),
        ];
        try {
          expect(
            (await controller.startDownload(
              source.result,
              allowNonMp3: true,
            )).didStart,
            isTrue,
          );
          await _waitForDownloadImport(controller);
          await metadata.started.future.timeout(const Duration(seconds: 3));
          await _waitForCondition(() => !controller.isMatchingLocalAlbums);

          expect(metadata.preDownloadCalls, 1);
          expect(metadata.scannedTitles, ['Test Song']);
          expect(controller.albumMatchTotal, 1);
          final song = storage.savedDownloadedTracks.firstWhere(
            (track) => track.path == savePath,
          );
          expect(song.album, 'Scanned Album');
          expect(
            (await Id3LyricsEmbedder.extractMetadata(File(savePath))).album,
            'Scanned Album',
          );
          expect(
            controller.downloadedTracks
                .firstWhere((track) => track.id == 'old-song')
                .album,
            isEmpty,
          );
          expect(storage.savedPendingAlbumMatches, isEmpty);
        } finally {
          controller.dispose();
          await controller.flushPendingWrites();
          await directory.delete(recursive: true);
        }
      },
    );
  }

  test('download album scan waits for a manual candidate lookup', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-download-manual-album-',
    );
    final source = _AlbumDownloadMusicSource(album: '');
    final metadata = _PostDownloadAlbumMetadataService(waitForRelease: true);
    final controller = AppController(
      source: source,
      storage: _ImportFailureStorage('${directory.path}/new-song.m4a'),
      player: _FakePlaybackService(),
      downloadDio: Dio()..httpClientAdapter = const _AudioDownloadAdapter(),
      albumMetadata: metadata,
      lyricsService: _FakeLyricsService(),
    );
    final older = DownloadedTrack(
      id: 'old-song',
      title: 'Older Song',
      artist: 'Other Artist',
      path: '${directory.path}/old-song.m4a',
      format: 'm4a',
      downloadedAt: DateTime(2026),
      sourceUrl: '',
    );
    controller.downloadedTracks = [older];
    final lookup = controller.findDownloadedAlbumCandidates(older);
    try {
      await metadata.started.future.timeout(const Duration(seconds: 3));
      expect(
        (await controller.startDownload(
          source.result,
          allowNonMp3: true,
        )).didStart,
        isTrue,
      );
      await _waitForDownloadImport(controller);
      expect(metadata.scannedTitles, ['Older Song']);
      metadata.release.complete();
      await lookup;
      await _waitForCondition(
        () =>
            metadata.scannedTitles.length == 2 &&
            !controller.isMatchingLocalAlbums,
      );
      expect(metadata.scannedTitles, ['Older Song', 'Test Song']);
      expect(
        controller.downloadedTracks
            .firstWhere((track) => track.id == source.result.id)
            .album,
        'Scanned Album',
      );
    } finally {
      if (!metadata.release.isCompleted) metadata.release.complete();
      await lookup;
      controller.dispose();
      await controller.flushPendingWrites();
      await directory.delete(recursive: true);
    }
  });

  test(
    'automatic sync reuses a local copy and imports cloud downloads',
    () async {
      final root = await Directory.systemTemp.createTemp('qingting-auto-sync-');
      final client = _DownloadSyncCloudClient();
      final otherDevice = await Directory('${root.path}/other').create();
      final local = await Directory('${root.path}/songs').create();
      await File('${otherDevice.path}/shared.flac').writeAsBytes([1, 2, 3]);
      await File('${otherDevice.path}/remote.flac').writeAsBytes([4, 5, 6]);
      await File('${local.path}/shared.flac').writeAsBytes([1, 2, 3]);
      await File('${local.path}/unimported.flac').writeAsBytes([7, 8, 9]);
      final seed = CloudSyncService(
        client: client,
        stateDirectory: Directory('${root.path}/other-state'),
      );
      await seed.sync(
        cloudFolderId: 'root',
        localDirectory: otherDevice,
        readLocalMetadata: (_) async => null,
      );
      client.downloadedNames.clear();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: StorageService(
          supportDirectory: Directory('${root.path}/data'),
        ),
        player: _FakePlaybackService(),
        cloudSyncService: CloudSyncService(
          client: client,
          stateDirectory: Directory('${root.path}/state'),
        ),
      );
      controller.settings = AppSettings(
        downloadDirectory: local.path,
        cloudFolderId: 'root',
      );
      controller.cloudConnected = true;
      try {
        final result = await controller.syncCloud(importLocalFiles: false);
        expect(result?.downloaded, 1);
        expect(client.downloadedNames, isNot(contains('shared.flac')));
        expect(controller.downloadedTracks.single.title, 'remote');
        expect(await File('${local.path}/remote.flac').readAsBytes(), [
          4,
          5,
          6,
        ]);
        expect(await controller.scanCurrentDownloadDirectory(), 2);
      } finally {
        controller.dispose();
        await controller.flushPendingWrites();
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'sync uploads a new download without restarting after album scan',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-download-sync-',
      );
      final local = await Directory('${directory.path}/songs').create();
      final savePath = '${local.path}/new-song.mp3';
      final source = _AlbumDownloadMusicSource(album: '', format: 'mp3');
      final metadata = _PostDownloadAlbumMetadataService(waitForRelease: true);
      final client = _DownloadSyncCloudClient();
      final controller = AppController(
        source: source,
        storage: _ImportFailureStorage(savePath),
        player: _FakePlaybackService(),
        downloadDio: Dio()..httpClientAdapter = const _AudioDownloadAdapter(),
        albumMetadata: metadata,
        lyricsService: _FakeLyricsService(),
        cloudSyncService: CloudSyncService(
          client: client,
          stateDirectory: Directory('${directory.path}/state'),
        ),
      );
      controller.settings = AppSettings(
        downloadDirectory: local.path,
        cloudFolderId: 'root',
      );
      controller.cloudConnected = true;
      Future<CloudSyncResult?>? syncing;
      try {
        expect(
          (await controller.startDownload(source.result)).didStart,
          isTrue,
        );
        await _waitForDownloadImport(controller);
        await metadata.started.future.timeout(const Duration(seconds: 3));

        syncing = controller.syncCloud();
        expect(controller.cloudSyncProgress?.current, '等待新歌专辑处理');
        expect(client.firstListStarted.isCompleted, isFalse);
        metadata.release.complete();
        final result = await syncing.timeout(const Duration(seconds: 3));

        expect(controller.cloudSyncError, isNull);
        expect(result!.uploaded, 1);
        final remote = client.files.values.singleWhere(
          (file) => file.name == 'new-song.mp3',
        );
        expect(client.content[remote.id], await File(savePath).readAsBytes());
        expect(
          (await Id3LyricsEmbedder.extractMetadata(File(savePath))).album,
          'Scanned Album',
        );
        expect(controller.downloadedTracks.single.album, 'Scanned Album');
        expect(controller.isCloudSyncing, isFalse);
      } finally {
        if (!metadata.release.isCompleted) metadata.release.complete();
        await syncing;
        controller.dispose();
        await controller.flushPendingWrites();
        await directory.delete(recursive: true);
      }
    },
  );

  test('download album scan waits for an already running cloud sync', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-sync-download-',
    );
    final local = await Directory('${directory.path}/songs').create();
    final source = _AlbumDownloadMusicSource(album: '');
    final metadata = _PostDownloadAlbumMetadataService(waitForRelease: true);
    final syncGate = Completer<void>();
    final client = _DownloadSyncCloudClient(firstListGate: syncGate.future);
    final controller = AppController(
      source: source,
      storage: _ImportFailureStorage('${local.path}/new-song.m4a'),
      player: _FakePlaybackService(),
      downloadDio: Dio()..httpClientAdapter = const _AudioDownloadAdapter(),
      albumMetadata: metadata,
      lyricsService: _FakeLyricsService(),
      cloudSyncService: CloudSyncService(
        client: client,
        stateDirectory: Directory('${directory.path}/state'),
      ),
    );
    controller.settings = AppSettings(
      downloadDirectory: local.path,
      cloudFolderId: 'root',
    );
    controller.cloudConnected = true;
    final syncing = controller.syncCloud();
    try {
      await client.firstListStarted.future.timeout(const Duration(seconds: 3));
      expect(
        (await controller.startDownload(
          source.result,
          allowNonMp3: true,
        )).didStart,
        isTrue,
      );
      await _waitForDownloadImport(controller);
      expect(metadata.started.isCompleted, isFalse);

      syncGate.complete();
      await syncing.timeout(const Duration(seconds: 3));
      expect(controller.cloudSyncError, isNull);
      await metadata.started.future.timeout(const Duration(seconds: 3));
      metadata.release.complete();
      await _waitForCondition(() => !controller.isMatchingLocalAlbums);
      expect(controller.downloadedTracks.single.album, 'Scanned Album');
    } finally {
      if (!syncGate.isCompleted) syncGate.complete();
      if (!metadata.release.isCompleted) metadata.release.complete();
      await syncing;
      controller.dispose();
      await controller.flushPendingWrites();
      await directory.delete(recursive: true);
    }
  });

  test('online playback resolves lyrics and reports playback state', () async {
    final source = _PlayableMusicSource();
    final player = _FakePlaybackService();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: player,
      lyricsService: _FakeLyricsService(),
    );

    await controller.playSearchResult(source.result);

    expect(player.openCalls, 1);
    expect(player.openedItem?.uri, 'https://example.test/generated.mp3');
    await Future<void>.delayed(Duration.zero);
    expect(controller.currentItem?.lyrics, contains('[00:01.00]测试歌词'));
    expect(controller.globalMessage, '已开始播放：测试歌曲');
    controller.dispose();
  });

  test('runtime retry resolves the original online source again', () async {
    final source = _PlayableMusicSource();
    final player = _FakePlaybackService();
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: player,
      lyricsService: _FakeLyricsService(),
    );
    addTearDown(controller.dispose);
    await controller.playSearchResult(source.result);
    final item = controller.currentItem!;
    player.health = PlaybackHealth(
      itemKey: (item.id, item.uri),
      error: 'HTTP 403',
    );
    await controller.retryCurrentPlayback();
    expect(source.loadCalls, 2);
    expect(player.openCalls, 2);
    expect(controller.currentPlaybackHealth.error, isNull);
  });

  test(
    'cover cache failure keeps the finished download in the library',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-cache-failure-',
      );
      final storage = _ImportFailureStorage('${directory.path}/song.m4a')
        ..failCover = true;
      final adapter = _CountingAudioDownloadAdapter();
      final source = _AlbumDownloadMusicSource();
      final controller = AppController(
        source: source,
        storage: storage,
        player: _FakePlaybackService(),
        downloadDio: Dio()..httpClientAdapter = adapter,
        albumMetadata: _RecordingAlbumMetadataService(),
        lyricsService: _FakeLyricsService(),
      );
      try {
        await controller.startDownload(source.result, allowNonMp3: true);
        await _waitForDownloadImport(controller);
        final task = controller.downloadTasks.single;
        expect(task.status, DownloadStatus.completed);
        expect(task.libraryPending, isFalse);
        expect(task.error, isNull);
        expect(storage.savedDownloadedTracks.single.coverFilePath, isNull);
        expect(await File(task.savePath).exists(), isTrue);
        expect(adapter.calls, 1);
      } finally {
        controller.dispose();
        await controller.flushPendingWrites();
        await directory.delete(recursive: true);
      }
    },
  );

  for (final recovery in ['retry', 'restart']) {
    test(
      'library save failure recovers by $recovery without downloading again',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'qingting-import-retry-',
        );
        final storage = _ImportFailureStorage('${directory.path}/song.m4a')
          ..failLibrary = true;
        final adapter = _CountingAudioDownloadAdapter();
        final source = _AlbumDownloadMusicSource();
        AppController createController(StorageService store) => AppController(
          source: source,
          storage: store,
          player: _FakePlaybackService(),
          downloadDio: Dio()..httpClientAdapter = adapter,
          albumMetadata: _RecordingAlbumMetadataService(),
          lyricsService: _FakeLyricsService(),
        );
        var controller = createController(storage);
        try {
          await controller.startDownload(source.result, allowNonMp3: true);
          await _waitForDownloadImport(controller);
          final task = controller.downloadTasks.single;
          expect(task.status, DownloadStatus.completed);
          expect(task.libraryPending, isTrue);
          expect(task.error, contains('音频已下载'));
          expect(storage.savedTasks.single.libraryPending, isTrue);
          final originalBytes = await File(task.savePath).readAsBytes();
          if (recovery == 'retry') {
            controller.downloadedTracks = [
              controller.downloadedTracks.single.copyWith(
                title: 'Edited after failure',
              ),
            ];
            storage.failLibrary = false;
            storage.libraryGate = Completer<void>();
            final previousSaves = storage.librarySaves;
            controller.retryDownload(task.id);
            controller.retryDownload(task.id);
            controller.retryDownload(task.id);
            await Future<void>.delayed(const Duration(milliseconds: 20));
            expect(storage.librarySaves, previousSaves + 1);
            storage.libraryGate!.complete();
            await controller.flushPendingWrites();
            expect(
              storage.savedDownloadedTracks.single.title,
              'Edited after failure',
            );
            expect(storage.savedTasks, isEmpty);
          } else {
            final restored = _ImportFailureStorage(storage.savePath)
              ..savedTasks = storage.savedTasks;
            controller.dispose();
            await controller.flushPendingWrites();
            controller = createController(restored);
            await controller.bootstrap();
            await controller.startupMaintenanceDone;
            await controller.flushPendingWrites();
            expect(restored.savedDownloadedTracks, hasLength(1));
            expect(restored.savedTasks, isEmpty);
          }
          expect(
            controller.downloadTasks.single.status,
            DownloadStatus.completed,
          );
          expect(controller.downloadTasks.single.libraryPending, isFalse);
          expect(controller.downloadTasks.single.error, isNull);
          expect(await File(task.savePath).readAsBytes(), originalBytes);
          expect(adapter.calls, 1, reason: 'retry must only save the library');
        } finally {
          controller.dispose();
          await controller.flushPendingWrites();
          await directory.delete(recursive: true);
        }
      },
    );
  }

  test('pauses only when bluetooth changes during playback', () async {
    final player = _FakePlaybackService()..isPlaying = true;
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: player,
    );

    await controller.handleBluetoothAudioRouteChanged();

    expect(player.pauseCalls, 1);
    expect(player.isPlaying, isFalse);

    await controller.handleBluetoothAudioRouteChanged();

    expect(player.pauseCalls, 1);
    controller.dispose();
  });

  testWidgets('clicking source search history starts a search', (tester) async {
    final source = _SearchMusicSource('source-a', '来源 A');
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    controller.settings = const AppSettings(
      downloadDirectory: '',
      sourceSearchHistory: ['晴天'],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: app.SearchPage(controller: controller)),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.pump();
    final historyItem = find.text('晴天');
    expect(historyItem, findsOneWidget);

    final gesture = await tester.startGesture(tester.getCenter(historyItem));
    await tester.pump();
    expect(historyItem, findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();

    expect(source.searchCalls, 1);
    expect(source.lastKeyword, '晴天');
    controller.dispose();
  });

  testWidgets('home shell refreshes the active page from controller changes', (
    tester,
  ) async {
    final source = _SearchMusicSource('source-a', '来源 A');
    final controller = AppController(
      source: source,
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    controller.settings = const AppSettings(downloadDirectory: '');
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(home: app.HomeShell(controller: controller)),
    );
    expect(find.text('输入关键词开始搜索'), findsOneWidget);

    await controller.search('主动刷新');
    await tester.pump();

    expect(find.text('主动刷新'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
  });

  test(
    'directory scan imports supported files once and ignores other files',
    () async {
      final directory = Directory.systemTemp.createTempSync('qingting-scan-');
      final first = File(
        '${directory.path}${Platform.pathSeparator}歌手甲 - 歌曲甲.m4a',
      )..writeAsBytesSync(const [1, 2, 3]);
      final nested = Directory(
        '${directory.path}${Platform.pathSeparator}nested',
      )..createSync();
      final second = File(
        '${nested.path}${Platform.pathSeparator}歌手乙 - 歌曲乙.flac',
      )..writeAsBytesSync(const [4, 5, 6]);
      File(
        '${directory.path}${Platform.pathSeparator}说明.txt',
      ).writeAsStringSync('ignore');
      final storage = _FakeStorageService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: _FakePlaybackService(),
      );
      controller.settings = AppSettings(downloadDirectory: directory.path);
      addTearDown(() {
        controller.dispose();
        if (directory.existsSync()) {
          directory.deleteSync(recursive: true);
        }
      });

      expect(await controller.scanCurrentDownloadDirectory(), 2);
      expect(
        controller.downloadedTracks.map((track) => track.path),
        containsAll([first.path, second.path]),
      );
      expect(storage.savedDownloadedTracks, hasLength(2));

      expect(await controller.scanCurrentDownloadDirectory(), 0);
      expect(controller.downloadedTracks, hasLength(2));
    },
  );

  test(
    'album scan writes highest scored candidates to files and isolates failures',
    () async {
      final directory = Directory.systemTemp.createTempSync('qingting-albums-');
      final tracks = <DownloadedTrack>[];
      for (final title in ['自动匹配', '需要确认', '没有结果', '请求失败']) {
        final file = File(
          '${directory.path}${Platform.pathSeparator}$title.mp3',
        )..writeAsBytesSync(const [0xFF, 0xFB, 0x90, 0x64]);
        await Id3LyricsEmbedder.embedMetadata(
          file,
          title: title,
          artist: '测试歌手',
          lyrics: '[00:01.00]保留歌词',
        );
        tracks.add(
          DownloadedTrack(
            id: title,
            title: title,
            artist: '测试歌手',
            path: file.path,
            format: 'mp3',
            downloadedAt: DateTime(2026, 7, 11),
            sourceUrl: '',
            durationMs: 200000,
          ),
        );
      }
      final storage = _FakeStorageService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: _FakePlaybackService(),
        albumMetadata: _BatchAlbumMetadataService(),
      );
      controller.downloadedTracks = tracks;
      final previousPending = tracks.firstWhere((track) => track.id == '需要确认');
      controller.pendingAlbumMatches = [
        PendingAlbumMatch(
          trackId: previousPending.id,
          trackPath: previousPending.path,
          title: previousPending.title,
          artist: previousPending.artist,
          candidates: const [
            AlbumMetadataMatch(
              album: '旧候选专辑',
              recordingTitle: '需要确认',
              recordingArtist: '测试歌手',
              score: 70,
            ),
          ],
        ),
      ];
      addTearDown(() {
        controller.dispose();
        if (directory.existsSync()) {
          directory.deleteSync(recursive: true);
        }
      });

      expect(controller.eligibleAlbumMatchCount, 4);
      expect(await controller.matchMissingDownloadedAlbums(), 2);
      expect(controller.albumMatchProcessed, 4);
      expect(controller.albumMatchUpdated, 2);
      expect(controller.albumMatchNotFound, 1);
      expect(controller.albumMatchFailed, 1);
      expect(controller.pendingAlbumMatches, isEmpty);
      expect(
        controller.downloadedTracks
            .firstWhere((track) => track.id == '自动匹配')
            .album,
        '可靠专辑',
      );
      expect(
        controller.downloadedTracks
            .firstWhere((track) => track.id == '需要确认')
            .album,
        '候选专辑',
      );
      expect(storage.savedDownloadedTracks, hasLength(4));
      expect(storage.savedPendingAlbumMatches, isEmpty);
      for (final title in ['自动匹配', '需要确认']) {
        final track = controller.downloadedTracks.firstWhere(
          (track) => track.id == title,
        );
        final metadata = await Id3LyricsEmbedder.extractMetadata(
          File(track.path),
        );
        expect(metadata.album, title == '自动匹配' ? '可靠专辑' : '候选专辑');
        expect(metadata.lyrics, '[00:01.00]保留歌词');
      }
    },
  );

  test(
    'playing MP3 keeps highest album and writes only after next file opens',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-deferred-album-',
      );
      final tracks = <DownloadedTrack>[];
      for (final title in ['First Song', 'Next Song']) {
        final file = File('${directory.path}/$title.mp3');
        await file.writeAsBytes(const [0xFF, 0xFB, 0x90, 0x64]);
        await Id3LyricsEmbedder.embedMetadata(
          file,
          title: title,
          artist: 'Artist',
          album: title == 'Next Song' ? 'Existing Album' : '',
          lyrics: '[00:01.00]Lyrics',
        );
        tracks.add(
          DownloadedTrack(
            id: title,
            title: title,
            artist: 'Artist',
            album: title == 'Next Song' ? 'Existing Album' : '',
            path: file.path,
            format: 'mp3',
            downloadedAt: DateTime(2026),
            sourceUrl: '',
            durationMs: 200000,
          ),
        );
      }
      final metadata = _PostDownloadAlbumMetadataService(confident: false);
      final player = _BlockingSwitchPlaybackService();
      final storage = _FakeStorageService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: player,
        albumMetadata: metadata,
        lyricsService: _FakeLyricsService(),
      )..downloadedTracks = tracks;
      try {
        await controller.playDownloadedCollection(tracks);
        expect(await controller.matchMissingDownloadedAlbums(), 0);
        expect(controller.pendingAlbumMatches.single.automaticWrite, isTrue);
        expect(metadata.scannedTitles, ['First Song']);
        expect(
          (await Id3LyricsEmbedder.extractMetadata(
            File(tracks.first.path),
          )).album,
          isNull,
        );
        final switching = controller.playQueueAt(1);
        await player.switchStarted.future.timeout(const Duration(seconds: 3));
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(controller.pendingAlbumMatches, hasLength(1));
        expect(player.openedItem?.localPath, tracks.first.path);
        expect(
          (await Id3LyricsEmbedder.extractMetadata(
            File(tracks.first.path),
          )).album,
          isNull,
        );
        player.releaseSwitch.complete();
        await switching;
        await _waitForCondition(() => controller.pendingAlbumMatches.isEmpty);
        await controller.flushPendingWrites();
        final written = await Id3LyricsEmbedder.extractMetadata(
          File(tracks.first.path),
        );
        expect(written.album, 'Scanned Album');
        expect(written.lyrics, '[00:01.00]Lyrics');
        expect(player.openedItem?.localPath, tracks.last.path);
        expect(metadata.scannedTitles, ['First Song']);
        expect(storage.savedPendingAlbumMatches, isEmpty);
      } finally {
        if (!player.releaseSwitch.isCompleted) player.releaseSwitch.complete();
        controller.dispose();
        await controller.flushPendingWrites();
        await directory.delete(recursive: true);
      }
    },
  );

  test('deferred album survives restart and skips a changed album', () async {
    final directory = await Directory.systemTemp.createTemp(
      'qingting-resume-album-',
    );
    final file = File('${directory.path}/song.mp3');
    await file.writeAsBytes(const [0xFF, 0xFB, 0x90, 0x64]);
    await Id3LyricsEmbedder.embedMetadata(
      file,
      title: 'Song',
      artist: 'Artist',
      album: 'Old Album',
    );
    final track = DownloadedTrack(
      id: 'song',
      title: 'Song',
      artist: 'Artist',
      album: 'Old Album',
      path: file.path,
      format: 'mp3',
      downloadedAt: DateTime(2026),
      sourceUrl: '',
      durationMs: 200000,
    );
    final pending = PendingAlbumMatch.fromJson(
      PendingAlbumMatch(
        trackId: track.id,
        trackPath: track.path,
        title: track.title,
        artist: track.artist,
        originalAlbum: track.album,
        automaticWrite: true,
        candidates: const [
          AlbumMetadataMatch(
            album: 'New Album',
            recordingTitle: 'Song',
            recordingArtist: 'Artist',
            score: 99,
          ),
        ],
      ).toJson(),
    );
    final storage = _BootstrapStorageService(
      tracks: [track],
      pendingAlbumMatches: [pending],
    );
    final metadata = _PostDownloadAlbumMetadataService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: storage,
      player: _FakePlaybackService(),
      albumMetadata: metadata,
    );
    try {
      await controller.bootstrap();
      await _waitForCondition(
        () => controller.downloadedTracks.single.album == 'New Album',
      );
      await controller.flushPendingWrites();
      expect(controller.pendingAlbumMatches, isEmpty);
      expect(
        (await Id3LyricsEmbedder.extractMetadata(file)).album,
        'New Album',
      );
      expect(metadata.scannedTitles, isEmpty);
      // A retained old candidate must not overwrite a later user edit.
      expect(
        await controller.applyPendingAlbumMatch(
          pending,
          pending.candidates.single,
        ),
        isFalse,
      );
      expect(
        (await Id3LyricsEmbedder.extractMetadata(file)).album,
        'New Album',
      );
    } finally {
      controller.dispose();
      await controller.flushPendingWrites();
      await directory.delete(recursive: true);
    }
  });

  test(
    'single album lookup defers replacement while the MP3 is loaded',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-single-deferred-',
      );
      final file = File('${directory.path}/song.mp3');
      await file.writeAsBytes(const [0xFF, 0xFB, 0x90, 0x64]);
      await Id3LyricsEmbedder.embedMetadata(
        file,
        title: 'Song',
        artist: 'Artist',
        album: 'Old Album',
      );
      final track = DownloadedTrack(
        id: 'song',
        title: 'Song',
        artist: 'Artist',
        album: 'Old Album',
        path: file.path,
        format: 'mp3',
        downloadedAt: DateTime(2026),
        sourceUrl: '',
        durationMs: 200000,
      );
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
        lyricsService: _FakeLyricsService(),
      )..downloadedTracks = [track];
      try {
        await controller.playDownloaded(track);
        expect(
          await controller.applyDownloadedAlbumMatch(
            track,
            const AlbumMetadataMatch(
              album: 'Chosen Album',
              recordingTitle: 'Song',
              recordingArtist: 'Artist',
              score: 98,
            ),
          ),
          isTrue,
        );
        expect(
          controller.pendingAlbumMatches.single.originalAlbum,
          'Old Album',
        );
        expect(
          (await Id3LyricsEmbedder.extractMetadata(file)).album,
          'Old Album',
        );
        await controller.clearQueue();
        await _waitForCondition(() => controller.pendingAlbumMatches.isEmpty);
        await controller.flushPendingWrites();
        expect(
          (await Id3LyricsEmbedder.extractMetadata(file)).album,
          'Chosen Album',
        );
      } finally {
        controller.dispose();
        await controller.flushPendingWrites();
        await directory.delete(recursive: true);
      }
    },
  );

  test('album scan cancellation stops after the active request', () async {
    final directory = Directory.systemTemp.createTempSync(
      'qingting-album-cancel-',
    );
    final tracks = <DownloadedTrack>[];
    for (var index = 0; index < 2; index += 1) {
      final file = File(
        '${directory.path}${Platform.pathSeparator}song-$index.m4a',
      )..writeAsBytesSync(const [1]);
      tracks.add(
        DownloadedTrack(
          id: 'song-$index',
          title: 'Song $index',
          artist: 'Artist',
          path: file.path,
          format: 'm4a',
          downloadedAt: DateTime(2026, 7, 11),
          sourceUrl: '',
          durationMs: 180000,
        ),
      );
    }
    final metadata = _ControlledAlbumMetadataService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
      albumMetadata: metadata,
    );
    controller.downloadedTracks = tracks;
    addTearDown(() {
      controller.dispose();
      if (directory.existsSync()) {
        directory.deleteSync(recursive: true);
      }
    });

    final matching = controller.matchMissingDownloadedAlbums();
    await metadata.started.future;
    controller.cancelAlbumMatching();
    metadata.release.complete();
    expect(await matching, 0);

    expect(metadata.calls, 1);
    expect(controller.albumMatchProcessed, 1);
    expect(controller.albumMatchUpdated, 0);
    expect(
      controller.downloadedTracks.every((track) => track.album.isEmpty),
      isTrue,
    );
    expect(controller.globalMessage, contains('已停止'));
  });

  test(
    'flushPendingWrites stops album scan and saves the updated tail',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'qingting-album-flush-',
      );
      final tracks = <DownloadedTrack>[];
      for (var index = 0; index < 2; index += 1) {
        final file = File(
          '${directory.path}${Platform.pathSeparator}flush-$index.m4a',
        )..writeAsBytesSync(const [1]);
        tracks.add(
          DownloadedTrack(
            id: 'flush-$index',
            title: 'Flush $index',
            artist: 'Artist',
            path: file.path,
            format: 'm4a',
            downloadedAt: DateTime(2026, 7, 12),
            sourceUrl: '',
            durationMs: 180000,
          ),
        );
      }
      final storage = _FakeStorageService();
      final metadata = _FlushAwareAlbumMetadataService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: _FakePlaybackService(),
        albumMetadata: metadata,
      )..downloadedTracks = tracks;
      addTearDown(() {
        controller.dispose();
        if (directory.existsSync()) {
          directory.deleteSync(recursive: true);
        }
      });

      final matching = controller.matchMissingDownloadedAlbums();
      await metadata.secondStarted.future;
      await controller.flushPendingWrites();

      expect(await matching, 1);
      expect(controller.pendingAlbumMatches, isEmpty);
      expect(storage.savedPendingAlbumMatches, isEmpty);
      expect(storage.savedDownloadedTracks.first.album, 'Review Album');
      expect(controller.isMatchingLocalAlbums, isFalse);
    },
  );

  test('album scan never recreates a record deleted during lookup', () async {
    final directory = Directory.systemTemp.createTempSync(
      'qingting-album-stale-',
    );
    final file = File('${directory.path}${Platform.pathSeparator}stale.m4a')
      ..writeAsBytesSync(const [1]);
    final track = DownloadedTrack(
      id: 'stale',
      title: 'Song',
      artist: 'Artist',
      path: file.path,
      format: 'm4a',
      downloadedAt: DateTime(2026, 7, 11),
      sourceUrl: '',
      durationMs: 180000,
    );
    final metadata = _ControlledAlbumMetadataService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
      albumMetadata: metadata,
    );
    controller.downloadedTracks = [track];
    addTearDown(() {
      controller.dispose();
      if (directory.existsSync()) {
        directory.deleteSync(recursive: true);
      }
    });

    final matching = controller.matchMissingDownloadedAlbums();
    await metadata.started.future;
    await controller.removeDownloadedRecord(track);
    metadata.release.complete();
    expect(await matching, 0);

    expect(controller.downloadedTracks, isEmpty);
    expect(controller.albumMatchProcessed, 1);
    expect(controller.albumMatchFailed, 0);
    expect(controller.pendingAlbumMatches, isEmpty);
    expect(file.existsSync(), isTrue);
  });

  test(
    'single album lookup discards candidates after metadata changes',
    () async {
      final directory = Directory.systemTemp.createTempSync(
        'qingting-stale-single-album-',
      );
      final file = File('${directory.path}${Platform.pathSeparator}song.m4a')
        ..writeAsBytesSync(const [1]);
      final track = DownloadedTrack(
        id: 'stale-single',
        title: 'Song',
        artist: 'Artist',
        path: file.path,
        format: 'm4a',
        downloadedAt: DateTime(2026, 7, 12),
        sourceUrl: '',
        durationMs: 180000,
      );
      final metadata = _ControlledAlbumMetadataService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
        albumMetadata: metadata,
      )..downloadedTracks = [track];
      addTearDown(() {
        controller.dispose();
        if (directory.existsSync()) {
          directory.deleteSync(recursive: true);
        }
      });

      final lookup = controller.findDownloadedAlbumCandidates(track);
      await metadata.started.future;
      controller.downloadedTracks = [track.copyWith(album: 'Embedded Album')];
      metadata.release.complete();

      expect(await lookup, isEmpty);
      expect(controller.downloadedTracks.single.album, 'Embedded Album');
      expect(controller.globalMessage, contains('歌曲信息已经变化'));
    },
  );

  test('playback waits while album metadata is being persisted', () async {
    final directory = Directory.systemTemp.createTempSync(
      'qingting-album-playback-lock-',
    );
    final file = File('${directory.path}${Platform.pathSeparator}song.m4a')
      ..writeAsBytesSync(const [1]);
    final sidecar = File('${directory.path}${Platform.pathSeparator}song.lrc')
      ..writeAsStringSync('[00:01.00]Locked lyrics');
    final track = DownloadedTrack(
      id: 'locked-playback',
      title: 'Song',
      artist: 'Artist',
      path: file.path,
      format: 'm4a',
      downloadedAt: DateTime(2026, 7, 12),
      sourceUrl: '',
    );
    final storage = _BlockingDownloadedTracksStorage();
    final player = _FakePlaybackService();
    final controller =
        AppController(
            source: _FakeMusicSource(),
            storage: storage,
            player: player,
          )
          ..downloadedTracks = [track]
          ..pendingAlbumMatches = [
            PendingAlbumMatch(
              trackId: track.id,
              trackPath: track.path,
              title: track.title,
              artist: track.artist,
              candidates: const [
                AlbumMetadataMatch(
                  album: 'Album',
                  recordingTitle: 'Song',
                  recordingArtist: 'Artist',
                  score: 90,
                ),
              ],
            ),
          ];
    storage.savedPendingAlbumMatches = List<PendingAlbumMatch>.from(
      controller.pendingAlbumMatches,
    );
    addTearDown(() {
      controller.dispose();
      if (directory.existsSync()) {
        directory.deleteSync(recursive: true);
      }
    });

    final applying = controller.applyDownloadedAlbumName(track, 'Album');
    await storage.started.future;
    final playback = controller.playDownloaded(track);

    expect(player.openedItem, isNull);
    var lyricsReadCompleted = false;
    final lyricsRead = controller
        .readDownloadedLyrics(track)
        .whenComplete(() => lyricsReadCompleted = true);
    await Future<void>.delayed(Duration.zero);
    expect(lyricsReadCompleted, isFalse);
    expect(controller.playbackFailure, isNull);
    expect(controller.preparingPlaybackKey, controller.localPlaybackKey(track));
    storage.release.complete();
    expect(await applying, isTrue);
    expect(controller.pendingAlbumMatches, isEmpty);
    expect(storage.savedPendingAlbumMatches, isEmpty);
    expect(await lyricsRead, await sidecar.readAsString());
    await playback.timeout(const Duration(seconds: 2));
    expect(player.openedItem?.localPath, track.path);
    expect(player.openedItem?.album, 'Album');
    expect(controller.preparingPlaybackKey, isNull);
  });

  test(
    'playback captures a missing local duration for later album matching',
    () async {
      final player = _FakePlaybackService();
      final storage = _FakeStorageService();
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: storage,
        player: player,
      );
      final track = DownloadedTrack(
        id: 'duration-track',
        title: 'Duration Song',
        artist: 'Artist',
        path: 'C:\\Music\\duration-song.mp3',
        format: 'mp3',
        downloadedAt: DateTime(2026, 7, 11),
        sourceUrl: '',
      );
      controller.downloadedTracks = [track];
      controller.queue = const [
        PlayerItem(
          id: 'duration-track',
          title: 'Duration Song',
          artist: 'Artist',
          uri: 'file:///C:/Music/duration-song.mp3',
          localPath: 'C:\\Music\\duration-song.mp3',
        ),
      ];
      controller.currentQueueIndex = 0;
      player.duration = const Duration(minutes: 3, seconds: 21);
      addTearDown(controller.dispose);

      player.onChanged?.call();
      for (var attempt = 0; attempt < 20; attempt += 1) {
        if (controller.downloadedTracks.single.durationMs != null &&
            storage.savedDownloadedTracks.isNotEmpty) {
          break;
        }
        await Future<void>.delayed(Duration.zero);
      }

      expect(controller.downloadedTracks.single.durationMs, 201000);
      expect(storage.savedDownloadedTracks.single.durationMs, 201000);
    },
  );

  test('album matching can read sidecar lyrics for non-MP3 tracks', () async {
    final directory = Directory.systemTemp.createTempSync(
      'qingting-sidecar-lyrics-',
    );
    final audio = File('${directory.path}${Platform.pathSeparator}song.flac')
      ..writeAsBytesSync(const [1]);
    final lyrics = File('${directory.path}${Platform.pathSeparator}song.lrc')
      ..writeAsStringSync('[ti:Song]\n[ar:Artist]');
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    final track = DownloadedTrack(
      id: 'sidecar',
      title: 'Song',
      artist: 'Artist',
      path: audio.path,
      format: 'flac',
      downloadedAt: DateTime(2026, 7, 11),
      sourceUrl: '',
    );
    addTearDown(() {
      controller.dispose();
      if (directory.existsSync()) {
        directory.deleteSync(recursive: true);
      }
    });

    expect(
      await controller.readDownloadedLyrics(track),
      await lyrics.readAsString(),
    );
  });

  testWidgets(
    'active local search toggles off without opening the search sheet',
    (tester) async {
      final controller = AppController(
        source: _FakeMusicSource(),
        storage: _FakeStorageService(),
        player: _FakePlaybackService(),
      );
      controller.settings = const AppSettings(
        downloadDirectory: 'music',
        librarySearchHistory: ['目标'],
      );
      controller.librarySortMode = LibrarySortMode.titleAsc;
      controller.downloadedTracks = [
        for (final title in ['目标歌曲', '其他歌曲'])
          DownloadedTrack(
            id: title,
            title: title,
            artist: 'Artist',
            path: '$title.mp3',
            format: 'mp3',
            downloadedAt: DateTime(2026),
            sourceUrl: '',
            metadataLyrics: '',
          ),
      ];
      addTearDown(controller.dispose);
      controller.setLibraryQuery('目标');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: app.LibraryPage(controller: controller)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('目标歌曲'), findsOneWidget);
      expect(find.text('其他歌曲'), findsNothing);

      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pumpAndSettle();
      expect(controller.libraryQuery, isEmpty);
      expect(controller.settings!.librarySearchHistory, ['目标']);
      expect(controller.librarySortMode, LibrarySortMode.titleAsc);
      expect(find.text('目标歌曲'), findsOneWidget);
      expect(find.text('其他歌曲'), findsOneWidget);
      expect(find.text('本地搜索'), findsNothing);
      expect(find.byTooltip('搜索'), findsOneWidget);

      await tester.tap(find.byTooltip('搜索'));
      await tester.pumpAndSettle();
      expect(find.text('本地搜索'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '其他');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(controller.libraryQuery, '其他');
      expect(find.text('目标歌曲'), findsNothing);
      expect(find.text('其他歌曲'), findsOneWidget);
      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pumpAndSettle();
      expect(controller.libraryQuery, isEmpty);
      expect(find.text('目标歌曲'), findsOneWidget);
      expect(find.text('其他歌曲'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('deleting a library record keeps the song file', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final directory = Directory.systemTemp.createTempSync(
      'qingting-remove-record-',
    );
    final file = File('${directory.path}${Platform.pathSeparator}song.mp3');
    file.writeAsBytesSync(const [1, 2, 3]);
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    final track = DownloadedTrack(
      id: 'remove-record-song',
      title: '保留文件的歌',
      artist: '测试歌手',
      path: file.path,
      format: 'mp3',
      downloadedAt: DateTime(2026, 6, 30),
      sourceUrl: '',
    );
    controller.downloadedTracks = [track];
    addTearDown(() {
      controller.dispose();
      if (directory.existsSync()) {
        directory.deleteSync(recursive: true);
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: app.LibraryPage(controller: controller)),
      ),
    );
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('删除歌曲'), findsOneWidget);
    expect(find.text('删除记录'), findsOneWidget);

    await tester.ensureVisible(find.text('删除记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除记录'));
    await tester.pumpAndSettle();
    expect(find.text('确认删除记录'), findsOneWidget);
    expect(find.textContaining('不会删除歌曲文件本身'), findsOneWidget);
    expect(file.existsSync(), isTrue);
    expect(controller.downloadedTracks, [track]);

    await tester.tap(find.widgetWithText(TextButton, '删除记录'));
    await tester.pumpAndSettle();
    expect(file.existsSync(), isTrue);
    expect(controller.downloadedTracks, isEmpty);
    expect(controller.globalMessage, contains('歌曲文件仍保留'));
  });

  testWidgets('deleting a song warns before touching its file', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final directory = Directory.systemTemp.createTempSync(
      'qingting-delete-song-',
    );
    final file = File('${directory.path}${Platform.pathSeparator}song.mp3');
    file.writeAsBytesSync(const [1, 2, 3]);
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
      fileDeletionService: _FakeFileDeletionService(
        movesFilesToRecycleBin: true,
      ),
    );
    final track = DownloadedTrack(
      id: 'delete-song',
      title: '真正删除的歌',
      artist: '测试歌手',
      path: file.path,
      format: 'mp3',
      downloadedAt: DateTime(2026, 6, 30),
      sourceUrl: '',
    );
    controller.downloadedTracks = [track];
    addTearDown(() {
      controller.dispose();
      if (directory.existsSync()) {
        directory.deleteSync(recursive: true);
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: app.LibraryPage(controller: controller)),
      ),
    );
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('删除歌曲'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除歌曲'));
    await tester.pumpAndSettle();
    expect(find.text('确认删除歌曲'), findsOneWidget);
    expect(find.textContaining('将歌曲文件本身移入回收站'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '移入回收站'), findsOneWidget);
    expect(file.existsSync(), isTrue);
    expect(controller.downloadedTracks, [track]);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(file.existsSync(), isTrue);
    expect(controller.downloadedTracks, [track]);
  });

  testWidgets('mobile deletion warning says the file is permanent', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
      fileDeletionService: _FakeFileDeletionService(
        movesFilesToRecycleBin: false,
      ),
    );
    final track = DownloadedTrack(
      id: 'mobile-delete-song',
      title: '手机端删除的歌',
      artist: '测试歌手',
      path: '/storage/emulated/0/Music/song.mp3',
      format: 'mp3',
      downloadedAt: DateTime(2026, 7, 2),
      sourceUrl: '',
    );
    controller.downloadedTracks = [track];
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: app.LibraryPage(controller: controller)),
      ),
    );
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('删除歌曲'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除歌曲'));
    await tester.pumpAndSettle();

    expect(find.text('确认删除歌曲'), findsOneWidget);
    expect(find.textContaining('将直接永久删除'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '删除歌曲'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(controller.downloadedTracks, [track]);
  });

  testWidgets('deletion disables the track menu and shows progress', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fileDeletion = _ControlledFileDeletionService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
      fileDeletionService: fileDeletion,
    );
    final track = DownloadedTrack(
      id: 'deletion-progress-song',
      title: '正在删除的歌',
      artist: '测试歌手',
      path: 'C:\\Music\\deletion-progress.mp3',
      format: 'mp3',
      downloadedAt: DateTime(2026, 7, 2),
      sourceUrl: '',
    );
    controller.downloadedTracks = [track];
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: AnimatedBuilder(
          animation: controller,
          builder: (context, _) =>
              Scaffold(body: app.LibraryPage(controller: controller)),
        ),
      ),
    );

    final deletion = controller.deleteDownloadedTrack(track);
    await tester.pump();

    expect(fileDeletion.hasStarted, isTrue);
    expect(controller.isDeletingDownloadedTrack(track), isTrue);
    expect(find.byTooltip('正在删除歌曲'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is PopupMenuButton && !widget.enabled,
      ),
      findsOneWidget,
    );

    final duplicateResult = await controller.deleteDownloadedTrack(track);
    expect(duplicateResult, isFalse);
    expect(fileDeletion.calls, 1);

    fileDeletion.finish();
    await tester.pumpAndSettle();

    expect(await deletion, isTrue);
    expect(controller.isDeletingDownloadedTrack(track), isFalse);
    expect(controller.downloadedTracks, isEmpty);
  });

  testWidgets('diagnostics page displays recorded log entries', (tester) async {
    await AppLog.instance.clear();
    AppLog.instance.warning('test', '诊断测试日志');

    await tester.pumpWidget(const MaterialApp(home: app.DiagnosticsPage()));
    await tester.pump();

    expect(find.text('诊断与日志'), findsOneWidget);
    expect(find.text('版本：$appReleaseVersion'), findsOneWidget);
    expect(find.text('诊断测试日志'), findsOneWidget);
    expect(find.text('显示与动画'), findsNothing);
    expect(find.text('检测动画调度'), findsNothing);
    expect(find.textContaining('复制内容会自动去除'), findsNothing);
  });

  testWidgets('single album lookup writes the highest score without a dialog', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final directory = Directory.systemTemp.createTempSync(
      'qingting-single-best-album-',
    );
    final file = File('${directory.path}/song.mp3')
      ..writeAsBytesSync(const [0xFF, 0xFB, 0x90, 0x64]);
    final storage = _FakeStorageService();
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: storage,
      player: _FakePlaybackService(),
      albumMetadata: _PostDownloadAlbumMetadataService(confident: false),
    );
    controller.downloadedTracks = [
      DownloadedTrack(
        id: 'single-album',
        title: 'Song',
        artist: 'Artist',
        path: file.path,
        format: 'mp3',
        downloadedAt: DateTime(2026),
        sourceUrl: '',
      ),
    ];
    addTearDown(() {
      controller.dispose();
      directory.deleteSync(recursive: true);
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: app.LibraryPage(controller: controller)),
      ),
    );
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('获取专辑名称'));
      await tester.tap(find.text('获取专辑名称'));
      await tester.pumpAndSettle();
      await _waitForCondition(
        () => controller.downloadedTracks.single.album.isNotEmpty,
      );
      await controller.flushPendingWrites();
      expect(
        (await Id3LyricsEmbedder.extractMetadata(file)).album,
        'Scanned Album',
      );
    });
    await tester.pumpAndSettle();

    expect(find.text('选择专辑名称'), findsNothing);
    expect(storage.savedDownloadedTracks.single.album, 'Scanned Album');
    expect(controller.pendingAlbumMatches, isEmpty);
  });

  test(
    'cloud transfer progress does not notify unrelated controller listeners',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'qingting-cloud-progress-',
      );
      final service = _RecordingRetryCloudService()
        ..resultGate = Completer<CloudSyncResult>();
      final controller =
          AppController(
              source: _FakeMusicSource(),
              storage: _FakeStorageService(),
              player: _FakePlaybackService(),
              cloudSyncService: service,
            )
            ..settings = AppSettings(
              downloadDirectory: directory.path,
              cloudFolderId: 'root',
            )
            ..cloudConnected = true;
      var globalNotifications = 0;
      var progressNotifications = 0;
      controller.addListener(() => globalNotifications++);
      controller.cloudSyncProgressListenable.addListener(
        () => progressNotifications++,
      );
      final operation = controller.syncCloud();
      try {
        await _waitForCondition(() => service.reportProgress != null);
        final previousGlobal = globalNotifications;
        final previousProgress = progressNotifications;
        for (var i = 1; i <= 20; i++) {
          service.reportProgress!(
            CloudSyncProgress(
              completed: i,
              total: 20,
              uploaded: i,
              downloaded: 0,
              current: 'song-$i.mp3',
            ),
          );
        }
        expect(globalNotifications, previousGlobal);
        expect(progressNotifications, previousProgress + 20);
        expect(controller.cloudSyncProgress?.completed, 20);
      } finally {
        service.resultGate!.complete(
          const CloudSyncResult(uploaded: 0, downloaded: 0, skipped: 1),
        );
        await operation;
        controller.dispose();
        await controller.flushPendingWrites();
        await directory.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'cloud page shows mobile progress and retries only failed songs',
    (tester) async {
      final directory = Directory.systemTemp.createTempSync(
        'qingting-cloud-ui-',
      );
      final service = _RecordingRetryCloudService();
      final controller =
          AppController(
              source: _FakeMusicSource(),
              storage: _FakeStorageService(),
              player: _FakePlaybackService(),
              cloudSyncService: service,
            )
            ..settings = AppSettings(
              downloadDirectory: directory.path,
              cloudFolderId: 'root',
            )
            ..cloudConnected = true
            ..cloudDeletionPolicyEnabled = false
            ..isCloudSyncing = true
            ..cloudSyncProgress = const CloudSyncProgress(
              completed: 1,
              total: 3,
              uploaded: 1,
              downloaded: 0,
              current: '正在上传的歌曲.mp3',
              stage: CloudSyncStage.transferring,
              transfers: [
                CloudSyncTransferProgress(
                  path: '正在上传的歌曲.mp3',
                  stage: CloudSyncStage.uploading,
                  bytes: 1024 * 1024,
                  totalBytes: 2 * 1024 * 1024,
                  bytesPerSecond: 512 * 1024,
                ),
              ],
            )
            ..cloudSyncFailures = const [
              CloudSyncFailure(
                path: 'failed.mp3',
                stage: CloudSyncStage.downloading,
                message: '模拟错误',
              ),
            ];
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        controller.dispose();
        directory.deleteSync(recursive: true);
      });
      await tester.pumpWidget(
        MaterialApp(home: app.CloudSyncPage(controller: controller)),
      );
      expect(find.text('北科云盘歌曲同步(仅限USTBer)'), findsOneWidget);
      await tester.ensureVisible(
        find.text('50% · 1.0 MB / 2.0 MB · 512.0 KB/s'),
      );
      await tester.pump();
      expect(find.text('同步歌曲'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final syncButton = find.widgetWithText(FilledButton, '同步中…');
      final originalButton = tester.widget<FilledButton>(syncButton);
      controller.cloudSyncProgress = const CloudSyncProgress(
        completed: 2,
        total: 3,
        uploaded: 1,
        downloaded: 1,
        current: '继续传输.mp3',
        stage: CloudSyncStage.transferring,
        transfers: [
          CloudSyncTransferProgress(
            path: '继续传输.mp3',
            stage: CloudSyncStage.downloading,
            bytes: 1536 * 1024,
            totalBytes: 2 * 1024 * 1024,
            bytesPerSecond: 512 * 1024,
          ),
        ],
      );
      await tester.pump();
      expect(find.text('75% · 1.5 MB / 2.0 MB · 512.0 KB/s'), findsOneWidget);
      expect(
        identical(tester.widget<FilledButton>(syncButton), originalButton),
        isTrue,
      );
      final retry = find.widgetWithText(OutlinedButton, '一键重试失败歌曲');
      expect(tester.widget<OutlinedButton>(retry).onPressed, isNull);
      controller.isCloudSyncing = false;
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: app.CloudSyncPage(
              key: const ValueKey('ready'),
              controller: controller,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(retry);
        await tester.tap(retry);
        await _waitForCondition(
          () => service.retriedPaths != null && !controller.isCloudSyncing,
        );
        await controller.flushPendingWrites();
      });
      await tester.pumpAndSettle();
      expect(service.retriedPaths, {'failed.mp3'});
      expect(controller.cloudSyncFailures, isEmpty);
      expect(controller.cloudSyncProgress?.stage, CloudSyncStage.complete);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('settings reviews and applies pending album candidates', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final directory = Directory.systemTemp.createTempSync(
      'qingting-album-review-',
    );
    final file = File('${directory.path}${Platform.pathSeparator}review.m4a')
      ..writeAsBytesSync(const [1]);
    final track = DownloadedTrack(
      id: 'review',
      title: '待确认歌曲',
      artist: '测试歌手',
      path: file.path,
      format: 'm4a',
      downloadedAt: DateTime(2026, 7, 11),
      sourceUrl: '',
    );
    const candidate = AlbumMetadataMatch(
      album: '人工确认专辑',
      recordingTitle: '待确认歌曲',
      recordingArtist: '测试歌手',
      score: 82,
    );
    final controller = AppController(
      source: _FakeMusicSource(),
      storage: _FakeStorageService(),
      player: _FakePlaybackService(),
    );
    controller.settings = AppSettings(downloadDirectory: directory.path);
    controller.downloadedTracks = [track];
    controller.pendingAlbumMatches = [
      PendingAlbumMatch(
        trackId: track.id,
        trackPath: track.path,
        title: track.title,
        artist: track.artist,
        candidates: const [candidate],
      ),
    ];
    addTearDown(() {
      controller.dispose();
      if (directory.existsSync()) {
        directory.deleteSync(recursive: true);
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: app.SettingsPage(controller: controller)),
      ),
    );
    await tester.ensureVisible(find.text('审阅 1 个待确认结果'));
    await tester.tap(find.text('审阅 1 个待确认结果'));
    await tester.pumpAndSettle();

    expect(find.text('人工确认专辑'), findsOneWidget);
    await tester.tap(find.text('确认并继续'));
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (controller.pendingAlbumMatches.isNotEmpty &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();

    expect(find.text('待确认结果已处理完毕'), findsOneWidget);
    expect(controller.downloadedTracks.single.album, '人工确认专辑');
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
  });
}

const _raceQueueItems = [
  PlayerItem(
    id: 'race-a',
    title: 'A',
    artist: 'Artist',
    uri: 'https://example.test/a.mp3',
  ),
  PlayerItem(
    id: 'race-b',
    title: 'B',
    artist: 'Artist',
    uri: 'https://example.test/b.mp3',
  ),
];

DownloadTask _scanDownloadTask(String path, DownloadStatus status) =>
    DownloadTask(
      id: 'scan-download',
      track: const TrackSearchResult(
        id: 'song',
        title: 'Song',
        artist: 'Artist',
        source: 'fake',
        detailUrl: 'https://example.test/song',
      ),
      candidate: const AudioCandidate(
        url: 'https://example.test/song.mp3',
        format: 'mp3',
      ),
      status: status,
      progress: 0.05,
      savePath: path,
      receivedBytes: 5,
      totalBytes: 100,
    );

class _BlockingOpenPlaybackService extends _FakePlaybackService {
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> open(PlayerItem item) async {
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    await super.open(item);
  }
}

class _BlockingSwitchPlaybackService extends _FakePlaybackService {
  final switchStarted = Completer<void>();
  final releaseSwitch = Completer<void>();

  @override
  Future<void> open(PlayerItem item) async {
    if (openCalls == 1 && !switchStarted.isCompleted) {
      switchStarted.complete();
      await releaseSwitch.future;
    }
    await super.open(item);
  }
}

class _BlockingScanCoverStorage extends _FakeStorageService {
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String> cacheCoverImage(
    Id3CoverImage cover, {
    required String cacheKey,
  }) async {
    started.complete();
    await release.future;
    return 'scan-cover.png';
  }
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
  int openCalls = 0;
  int playOrPauseCalls = 0;
  int pauseCalls = 0;
  final List<Duration> seekCalls = [];
  bool delaySeekPosition = false;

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
    openCalls += 1;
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
    pauseCalls += 1;
    isPlaying = false;
  }

  @override
  Future<void> seek(Duration value) async {
    seekCalls.add(value);
    if (delaySeekPosition) return;
    position = value;
    _positionListenable.value = value;
  }

  @override
  Future<void> setVolume(double value) async {}

  @override
  Future<void> stop() async {
    isPlaying = false;
  }

  @override
  Future<void> dispose() async {
    _positionListenable.dispose();
  }
}

class _UpdatePanelSource extends AppUpdateSource {
  bool available = true;
  @override
  Future<AppUpdateRelease?> check(
    UpdateVersion current,
    CancelToken cancel,
  ) async => available
      ? AppUpdateRelease(
          version: UpdateVersion.parse('99.0.0+99'),
          notes: '测试更新说明',
          assetName: 'test.exe',
          url: Uri.https('github.com', '/test.exe'),
          size: 1024,
          sha256Hex: 'test',
        )
      : null;
  @override
  Future<File> download(
    AppUpdateRelease release,
    CancelToken cancel,
    void Function(int, int) progress,
  ) async => File('unused-test-installer.exe');
}

class _FakeStorageService extends StorageService {
  List<DownloadedTrack> savedDownloadedTracks = const [];
  List<PendingAlbumMatch> savedPendingAlbumMatches = const [];

  @override
  Future<List<PendingAlbumMatch>> loadPendingAlbumMatches() async =>
      savedPendingAlbumMatches;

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
  Future<void> saveDownloadedTracks(List<DownloadedTrack> tracks) async {
    savedDownloadedTracks = List<DownloadedTrack>.from(tracks);
  }

  @override
  Future<void> savePendingAlbumMatches(List<PendingAlbumMatch> matches) async {
    savedPendingAlbumMatches = List<PendingAlbumMatch>.from(matches);
  }
}

class _FailingQueueStorageService extends _FakeStorageService {
  @override
  Future<void> savePlayerQueue(
    List<PlayerItem> items,
    int currentIndex, {
    required bool shuffleEnabled,
  }) {
    throw const FileSystemException('queue storage unavailable');
  }
}

class _CoalescingStorageService extends _FakeStorageService {
  _CoalescingStorageService({this.blockFirstQueue = false});
  final bool blockFirstQueue;
  final started = Completer<void>();
  final release = Completer<void>();
  final collections = <MyMusicData>[];
  final queues = <SavedPlayerQueue>[];

  @override
  Future<void> saveMyMusic(MyMusicData data) async {
    collections.add(data);
  }

  @override
  Future<void> savePlayerQueue(
    List<PlayerItem> items,
    int currentIndex, {
    required bool shuffleEnabled,
  }) async {
    queues.add(
      SavedPlayerQueue(
        items: items,
        currentIndex: currentIndex,
        shuffleEnabled: shuffleEnabled,
      ),
    );
    if (blockFirstQueue && queues.length == 1) {
      started.complete();
      await release.future;
    }
  }
}

class _BlockingDownloadedTracksStorage extends _FakeStorageService {
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<void> saveDownloadedTracks(List<DownloadedTrack> tracks) async {
    if (!started.isCompleted) {
      started.complete();
      await release.future;
    }
    await super.saveDownloadedTracks(tracks);
  }
}

class _FakeFileDeletionService implements FileDeletionService {
  const _FakeFileDeletionService({required this.movesFilesToRecycleBin});

  @override
  final bool movesFilesToRecycleBin;

  @override
  Future<bool> deleteFile(String path) {
    throw StateError('The confirmation tests must not delete a real file.');
  }
}

class _ControlledFileDeletionService implements FileDeletionService {
  @override
  bool get movesFilesToRecycleBin => false;

  Completer<void>? _release;
  bool hasStarted = false;
  int calls = 0;

  @override
  Future<bool> deleteFile(String path) async {
    calls += 1;
    hasStarted = true;
    _release = Completer<void>();
    await _release!.future;
    return true;
  }

  void finish() => _release!.complete();
}

class _BootstrapStorageService extends _FakeStorageService {
  _BootstrapStorageService({
    this.queue = const SavedPlayerQueue(items: [], currentIndex: -1),
    this.tasks = const [],
    this.pendingAlbumMatches = const [],
    this.tracks = const [],
  });

  final SavedPlayerQueue queue;
  final List<DownloadTask> tasks;
  final List<PendingAlbumMatch> pendingAlbumMatches;
  final List<DownloadedTrack> tracks;
  List<DownloadTask> savedTasks = const [];

  @override
  Future<AppSettings> loadSettings() async {
    return const AppSettings(downloadDirectory: '');
  }

  @override
  Future<MyMusicData> loadMyMusic() async => const MyMusicData();

  @override
  Future<List<DownloadedTrack>> loadDownloadedTracks() async => tracks;

  @override
  Future<SavedPlayerQueue> loadPlayerQueue() async => queue;

  @override
  Future<List<DownloadTask>> loadDownloadTasks() async => tasks;

  @override
  Future<List<PendingAlbumMatch>> loadPendingAlbumMatches() async =>
      pendingAlbumMatches;

  @override
  Future<void> saveDownloadTasks(List<DownloadTask> tasks) async {
    savedTasks = List<DownloadTask>.from(tasks);
  }
}

class _BlockedBootstrapStorageService extends _BootstrapStorageService {
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<AppSettings> loadSettings() async {
    started.complete();
    await release.future;
    return const AppSettings(downloadDirectory: '', volume: 67);
  }
}

class _RetryBootstrapStorageService extends _BootstrapStorageService {
  int loadSettingsCalls = 0;

  @override
  Future<AppSettings> loadSettings() async {
    loadSettingsCalls += 1;
    if (loadSettingsCalls == 1) {
      throw const FileSystemException('temporary bootstrap failure');
    }
    return super.loadSettings();
  }
}

class _RecordingSettingsStorageService extends _FakeStorageService {
  int saveSettingsCalls = 0;
  AppSettings? lastSettings;

  @override
  Future<void> saveSettings(AppSettings settings) async {
    saveSettingsCalls += 1;
    lastSettings = settings;
  }
}

class _DownloadStorageService extends _FakeStorageService {
  _DownloadStorageService(this.savePath);

  final String savePath;

  @override
  Future<String> uniqueSavePath({
    required String downloadDirectory,
    required String title,
    required String artist,
    required String format,
    Iterable<String> reservedPaths = const [],
  }) async => savePath;

  @override
  Future<String?> cacheEmbeddedCover(
    File audioFile, {
    required String cacheKey,
  }) async => null;

  @override
  Future<void> saveDownloadedTracks(List<DownloadedTrack> tracks) async {}
}

class _FailingDownloadTaskStorageService extends _DownloadStorageService {
  _FailingDownloadTaskStorageService(super.savePath);

  @override
  Future<void> saveDownloadTasks(List<DownloadTask> tasks) {
    throw const FileSystemException('download task storage unavailable');
  }
}

class _ImportFailureStorage extends _DownloadStorageService {
  _ImportFailureStorage(super.savePath);
  bool failCover = false;
  bool failLibrary = false;
  int librarySaves = 0;
  Completer<void>? libraryGate;
  List<DownloadTask> savedTasks = [];

  @override
  Future<String?> cacheEmbeddedCover(
    File audioFile, {
    required String cacheKey,
  }) async {
    if (failCover) throw const FileSystemException('cover cache unavailable');
    return null;
  }

  @override
  Future<void> saveDownloadedTracks(List<DownloadedTrack> tracks) async {
    librarySaves++;
    if (failLibrary) throw const FileSystemException('library unavailable');
    final gate = libraryGate;
    if (gate != null) await gate.future;
    savedDownloadedTracks = List.of(tracks);
  }

  @override
  Future<void> saveDownloadTasks(List<DownloadTask> tasks) async {
    savedTasks = [
      for (final task in tasks) DownloadTask.fromJson(task.toJson()),
    ];
  }

  @override
  Future<AppSettings> loadSettings() async =>
      const AppSettings(downloadDirectory: '');
  @override
  Future<MyMusicData> loadMyMusic() async => const MyMusicData();
  @override
  Future<List<DownloadedTrack>> loadDownloadedTracks() async =>
      savedDownloadedTracks;
  @override
  Future<List<DownloadTask>> loadDownloadTasks() async => savedTasks;
  @override
  Future<SavedPlayerQueue> loadPlayerQueue() async =>
      const SavedPlayerQueue(items: [], currentIndex: -1);
  @override
  Future<int> cleanupCachedCovers(
    Iterable<String?> paths, {
    Duration minimumAge = const Duration(days: 1),
  }) async => 0;
}

Future<void> _waitForDownloadImport(AppController controller) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (true) {
    final task = controller.downloadTasks.single;
    if (task.status == DownloadStatus.completed &&
        !controller.isImportingDownload(task.id) &&
        (!task.libraryPending || task.error != null)) {
      return;
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('Download did not finish: ${task.status} ${task.error}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _RecordingAlbumMetadataService extends AlbumMetadataService {
  int calls = 0;
  Duration? receivedDuration;

  @override
  Future<AlbumMetadataMatch?> findBestAlbum({
    required String title,
    required String artist,
    String? lyrics,
    Future<String?> Function()? lyricsLoader,
    bool Function()? isCancelled,
    Duration? duration,
  }) async {
    calls += 1;
    receivedDuration = duration;
    return const AlbumMetadataMatch(
      album: 'Apple Album',
      recordingTitle: 'Test Song',
      recordingArtist: 'Test Artist',
      score: 96,
      recordingId: 'apple:track-1',
      releaseId: 'apple:album-1',
    );
  }
}

Future<void> _waitForCondition(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('Condition did not complete');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _PostDownloadAlbumMetadataService extends AlbumMetadataService {
  _PostDownloadAlbumMetadataService({
    this.confident = true,
    this.waitForRelease = false,
  });

  final bool confident;
  final bool waitForRelease;
  final started = Completer<void>();
  final release = Completer<void>();
  int preDownloadCalls = 0;
  final scannedTitles = <String>[];

  @override
  Future<AlbumMetadataMatch?> findBestAlbum({
    required String title,
    required String artist,
    String? lyrics,
    Future<String?> Function()? lyricsLoader,
    bool Function()? isCancelled,
    Duration? duration,
  }) async {
    preDownloadCalls++;
    return null;
  }

  @override
  Future<List<AlbumMetadataMatch>> findAlbumCandidates({
    required String title,
    required String artist,
    String? lyrics,
    Future<String?> Function()? lyricsLoader,
    bool Function()? isCancelled,
    Duration? duration,
    int limit = 5,
  }) async {
    scannedTitles.add(title);
    if (!started.isCompleted) started.complete();
    if (waitForRelease) await release.future;
    return [
      AlbumMetadataMatch(
        album: 'Lower Album',
        recordingTitle: title,
        recordingArtist: artist,
        score: 60,
      ),
      AlbumMetadataMatch(
        album: 'Scanned Album',
        recordingTitle: title,
        recordingArtist: artist,
        score: confident ? 95 : 82,
        titleSimilarity: 1,
        artistSimilarity: 1,
        durationVerified: true,
      ),
      AlbumMetadataMatch(
        album: 'Runner Up Album',
        recordingTitle: title,
        recordingArtist: artist,
        score: confident ? 94 : 81,
      ),
    ];
  }
}

class _RecordingRetryCloudService extends CloudSyncService {
  _RecordingRetryCloudService() : super(client: _DownloadSyncCloudClient());
  Set<String>? retriedPaths;
  Completer<CloudSyncResult>? resultGate;
  void Function(CloudSyncProgress)? reportProgress;

  @override
  Future<bool> readDeletionPolicy(String cloudFolderId) async => false;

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
  }) async {
    retriedPaths = onlyPaths;
    reportProgress = onProgress;
    if (resultGate != null) return resultGate!.future;
    return const CloudSyncResult(uploaded: 0, downloaded: 0, skipped: 1);
  }
}

class _DownloadSyncCloudClient extends AnyShareClient {
  _DownloadSyncCloudClient({this.firstListGate}) : super(auth: AnyShareAuth());

  final Future<void>? firstListGate;
  final firstListStarted = Completer<void>();
  final files = <String, AnyShareFile>{};
  final content = <String, List<int>>{};
  final downloadedNames = <String>[];
  final folders = <String, AnyShareFolder>{};
  final parents = <String, String>{};
  int revision = 0;

  @override
  Future<AnyShareChildren> listChildren(String folderId) async {
    if (!firstListStarted.isCompleted) {
      firstListStarted.complete();
      await firstListGate;
    }
    return AnyShareChildren(
      folders: folders.values
          .where((item) => parents[item.id] == folderId)
          .toList(),
      files: files.values
          .where((item) => parents[item.id] == folderId)
          .toList(),
    );
  }

  @override
  Future<AnyShareFolder> createFolder(String parentId, String name) async {
    final folder = AnyShareFolder(id: 'folder-${folders.length}', name: name);
    folders[folder.id] = folder;
    parents[folder.id] = parentId;
    return folder;
  }

  @override
  Future<AnyShareFile> uploadFile(
    File file,
    String parentId,
    String name, {
    AnyShareFile? replace,
    int ondup = 2,
    void Function(int, int)? onProgress,
  }) async {
    final bytes = await file.readAsBytes();
    final remote = AnyShareFile(
      id: replace?.id ?? 'file-${files.length}',
      name: name,
      rev: '${revision++}',
      size: bytes.length,
    );
    files[remote.id] = remote;
    parents[remote.id] = parentId;
    content[remote.id] = bytes;
    return remote;
  }

  @override
  Future<void> downloadFile(
    AnyShareFile remote,
    File destination, {
    void Function(int, int)? onProgress,
  }) async {
    downloadedNames.add(remote.name);
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(content[remote.id]!);
  }
}

class _BatchAlbumMetadataService extends AlbumMetadataService {
  @override
  Future<List<AlbumMetadataMatch>> findAlbumCandidates({
    required String title,
    required String artist,
    String? lyrics,
    Future<String?> Function()? lyricsLoader,
    bool Function()? isCancelled,
    Duration? duration,
    int limit = 5,
  }) async {
    if (title == '请求失败') {
      throw StateError('temporary album lookup failure');
    }
    if (title == '没有结果') {
      return const [];
    }
    if (title == '需要确认') {
      return const [
        AlbumMetadataMatch(
          album: '较低分专辑',
          recordingTitle: '需要确认',
          recordingArtist: '测试歌手',
          score: 60,
        ),
        AlbumMetadataMatch(
          album: '候选专辑',
          recordingTitle: '需要确认',
          recordingArtist: '测试歌手',
          score: 82,
          titleSimilarity: 1,
          artistSimilarity: 1,
          durationVerified: true,
        ),
        AlbumMetadataMatch(
          album: '接近分数专辑',
          recordingTitle: '需要确认',
          recordingArtist: '测试歌手',
          score: 81,
        ),
      ];
    }
    return const [
      AlbumMetadataMatch(
        album: '可靠专辑',
        recordingTitle: '自动匹配',
        recordingArtist: '测试歌手',
        score: 95,
        titleSimilarity: 1,
        artistSimilarity: 1,
        durationVerified: true,
      ),
    ];
  }
}

class _ControlledAlbumMetadataService extends AlbumMetadataService {
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();
  int calls = 0;

  @override
  Future<List<AlbumMetadataMatch>> findAlbumCandidates({
    required String title,
    required String artist,
    String? lyrics,
    Future<String?> Function()? lyricsLoader,
    bool Function()? isCancelled,
    Duration? duration,
    int limit = 5,
  }) async {
    calls += 1;
    if (!started.isCompleted) {
      started.complete();
    }
    await release.future;
    return const [
      AlbumMetadataMatch(
        album: 'Album',
        recordingTitle: 'Song',
        recordingArtist: 'Artist',
        score: 95,
        titleSimilarity: 1,
        artistSimilarity: 1,
        durationVerified: true,
      ),
    ];
  }
}

class _FlushAwareAlbumMetadataService extends AlbumMetadataService {
  final Completer<void> secondStarted = Completer<void>();
  int calls = 0;

  @override
  Future<List<AlbumMetadataMatch>> findAlbumCandidates({
    required String title,
    required String artist,
    String? lyrics,
    Future<String?> Function()? lyricsLoader,
    bool Function()? isCancelled,
    Duration? duration,
    int limit = 5,
  }) async {
    calls += 1;
    if (calls == 1) {
      return [
        AlbumMetadataMatch(
          album: 'Review Album',
          recordingTitle: title,
          recordingArtist: artist,
          score: 82,
          titleSimilarity: 1,
          artistSimilarity: 1,
          durationVerified: true,
        ),
      ];
    }
    if (!secondStarted.isCompleted) {
      secondStarted.complete();
    }
    while (!(isCancelled?.call() ?? false)) {
      await Future<void>.delayed(Duration.zero);
    }
    return const [];
  }
}

class _AudioDownloadAdapter implements HttpClientAdapter {
  const _AudioDownloadAdapter();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(
      Uint8List.fromList(const [0, 0, 0, 20, 102, 116, 121, 112]),
      200,
      headers: {
        Headers.contentLengthHeader: ['8'],
        Headers.contentTypeHeader: ['audio/mp4'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _RangeAudioDownloadAdapter implements HttpClientAdapter {
  _RangeAudioDownloadAdapter({
    this.statusCode = 206,
    this.payload = const [4, 5, 6],
    this.contentRange = 'bytes 3-5/6',
  });

  final int statusCode;
  final List<int> payload;
  final String? contentRange;
  String? rangeHeader;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    rangeHeader = options.headers[HttpHeaders.rangeHeader]?.toString();
    return ResponseBody.fromBytes(
      Uint8List.fromList(payload),
      statusCode,
      headers: {
        Headers.contentLengthHeader: ['${payload.length}'],
        if (contentRange != null) 'content-range': [contentRange!],
        'etag': ['"range-etag"'],
        Headers.contentTypeHeader: ['audio/mp4'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Range416ThenFullDownloadAdapter implements HttpClientAdapter {
  int calls = 0;
  String? firstRangeHeader;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls += 1;
    if (calls == 1) {
      firstRangeHeader = options.headers[HttpHeaders.rangeHeader]?.toString();
      return ResponseBody.fromBytes(
        Uint8List(0),
        416,
        headers: {
          HttpHeaders.contentRangeHeader: ['bytes */6'],
        },
      );
    }
    return ResponseBody.fromBytes(
      Uint8List.fromList(const [255, 251, 7, 6, 5, 4]),
      200,
      headers: {
        Headers.contentLengthHeader: ['6'],
        Headers.contentTypeHeader: ['audio/mp4'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ChangedValidatorDownloadAdapter implements HttpClientAdapter {
  int calls = 0;
  String? firstRangeHeader;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls += 1;
    if (calls == 1) {
      firstRangeHeader = options.headers[HttpHeaders.rangeHeader]?.toString();
      return ResponseBody.fromBytes(
        Uint8List.fromList(const [4, 5, 6]),
        206,
        headers: {
          HttpHeaders.contentLengthHeader: ['3'],
          HttpHeaders.contentRangeHeader: ['bytes 3-5/6'],
          HttpHeaders.etagHeader: ['"new-etag"'],
          Headers.contentTypeHeader: ['audio/mp4'],
        },
      );
    }
    return ResponseBody.fromBytes(
      Uint8List.fromList(const [255, 251, 7, 6, 5, 4]),
      200,
      headers: {
        HttpHeaders.contentLengthHeader: ['6'],
        HttpHeaders.etagHeader: ['"new-etag"'],
        Headers.contentTypeHeader: ['audio/mp4'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ShortAudioDownloadAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(
      Uint8List.fromList(const [1, 2, 3]),
      200,
      headers: {
        Headers.contentLengthHeader: ['6'],
        Headers.contentTypeHeader: ['audio/mp4'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _CountingAudioDownloadAdapter implements HttpClientAdapter {
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls += 1;
    return ResponseBody.fromBytes(
      Uint8List.fromList(const [0, 0, 0, 20, 102, 116, 121, 112]),
      200,
      headers: {
        Headers.contentLengthHeader: ['8'],
        Headers.contentTypeHeader: ['audio/mp4'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ControlledCoverDownloadAdapter implements HttpClientAdapter {
  final Completer<void> coverRequestStarted = Completer<void>();
  final Completer<void> coverRequestFinished = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.endsWith('/cover.jpg')) {
      if (!coverRequestStarted.isCompleted) {
        coverRequestStarted.complete();
      }
      await coverRequestFinished.future;
      return ResponseBody.fromBytes(
        Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xD9]),
        200,
        headers: {
          Headers.contentLengthHeader: ['4'],
          Headers.contentTypeHeader: ['image/jpeg'],
        },
      );
    }
    return ResponseBody.fromBytes(
      Uint8List.fromList(const [0xFF, 0xFB, 0x90, 0x64]),
      200,
      headers: {
        Headers.contentLengthHeader: ['4'],
        Headers.contentTypeHeader: ['audio/mpeg'],
      },
    );
  }

  void finishCoverRequest() {
    if (!coverRequestFinished.isCompleted) {
      coverRequestFinished.complete();
    }
  }

  @override
  void close({bool force = false}) {}
}

class _OversizedCoverDownloadAdapter implements HttpClientAdapter {
  bool coverStreamCanceled = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.endsWith('/cover.jpg')) {
      late final StreamController<Uint8List> controller;
      controller = StreamController<Uint8List>(
        sync: true,
        onCancel: () {
          coverStreamCanceled = true;
        },
      );
      return ResponseBody(
        controller.stream,
        200,
        headers: {
          Headers.contentLengthHeader: ['${5 * 1024 * 1024 + 1}'],
          Headers.contentTypeHeader: ['image/jpeg'],
        },
      );
    }
    return ResponseBody.fromBytes(
      Uint8List.fromList(const [0xFF, 0xFB, 0x90, 0x64]),
      200,
      headers: {
        Headers.contentLengthHeader: ['4'],
        Headers.contentTypeHeader: ['audio/mpeg'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ControlledDeferredDownloadSource
    implements MusicSource, DeferredDownloadMusicSource {
  final Completer<void> firstPreparationStarted = Completer<void>();
  final Completer<void> _firstPreparationRelease = Completer<void>();
  int prepareCalls = 0;
  int _activePreparations = 0;
  int maxConcurrentPreparations = 0;

  TrackSearchResult get result => const TrackSearchResult(
    id: 'single-worker-track',
    title: 'Single Worker',
    artist: 'Test Artist',
    source: 'controlled-deferred-source',
    detailUrl: 'https://example.test/detail',
    duration: '3:20',
  );

  @override
  String get name => 'controlled-deferred-source';

  @override
  Future<AudioCandidate> prepareDownloadCandidate(
    AudioCandidate candidate,
  ) async {
    prepareCalls += 1;
    _activePreparations += 1;
    if (_activePreparations > maxConcurrentPreparations) {
      maxConcurrentPreparations = _activePreparations;
    }
    try {
      if (prepareCalls == 1) {
        firstPreparationStarted.complete();
        await _firstPreparationRelease.future;
      }
      return const AudioCandidate(
        url: 'https://example.test/single-worker.m4a',
        format: 'm4a',
      );
    } finally {
      _activePreparations -= 1;
    }
  }

  void finishFirstPreparation() => _firstPreparationRelease.complete();

  @override
  Future<List<TrackSearchResult>> search(String keyword, {int page = 1}) async {
    return [result];
  }

  @override
  Future<TrackDetail> loadDetail(TrackSearchResult result) async {
    throw UnimplementedError();
  }

  @override
  Future<List<AudioCandidate>> resolveCandidates(TrackDetail detail) async {
    throw UnimplementedError();
  }
}

class _CoverDownloadMusicSource implements MusicSource {
  TrackSearchResult get result => const TrackSearchResult(
    id: 'cover-download',
    title: 'Cover Download',
    artist: 'Test Artist',
    source: 'cover-download-source',
    detailUrl: 'https://example.test/detail',
    duration: '3:20',
    coverUrl: 'https://example.test/cover.jpg',
  );

  @override
  String get name => 'cover-download-source';

  @override
  Future<List<TrackSearchResult>> search(String keyword, {int page = 1}) async {
    return [result];
  }

  @override
  Future<TrackDetail> loadDetail(TrackSearchResult result) async {
    return TrackDetail(
      title: result.title,
      artist: result.artist,
      sourceUrl: result.detailUrl,
      candidates: const [],
      rawMetadata: const {},
      coverUrl: result.coverUrl,
    );
  }

  @override
  Future<List<AudioCandidate>> resolveCandidates(TrackDetail detail) async {
    return const [
      AudioCandidate(url: 'https://example.test/song.mp3', format: 'mp3'),
    ];
  }
}

class _AlbumDownloadMusicSource implements MusicSource {
  _AlbumDownloadMusicSource({this.album = 'Site Album', this.format = 'm4a'});

  final String album;
  final String format;

  TrackSearchResult get result => TrackSearchResult(
    id: 'album-download',
    title: 'Test Song',
    artist: 'Test Artist',
    source: 'album-download-source',
    detailUrl: 'https://example.test/detail',
    duration: '3:20',
    album: album,
  );

  @override
  String get name => 'album-download-source';

  @override
  Future<List<TrackSearchResult>> search(String keyword, {int page = 1}) async {
    return [result];
  }

  @override
  Future<TrackDetail> loadDetail(TrackSearchResult result) async {
    return TrackDetail(
      title: result.title,
      artist: result.artist,
      sourceUrl: result.detailUrl,
      candidates: const [],
      rawMetadata: const {},
      album: album,
    );
  }

  @override
  Future<List<AudioCandidate>> resolveCandidates(TrackDetail detail) async {
    return [
      AudioCandidate(url: 'https://example.test/test.$format', format: format),
    ];
  }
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

class _SearchMusicSource implements MusicSource {
  _SearchMusicSource(this.sourceId, this.name);

  final String sourceId;

  @override
  final String name;

  int searchCalls = 0;
  String? lastKeyword;

  @override
  Future<List<TrackSearchResult>> search(String keyword, {int page = 1}) async {
    searchCalls += 1;
    lastKeyword = keyword;
    return [
      TrackSearchResult(
        id: '$sourceId-$keyword',
        title: keyword,
        artist: '测试歌手',
        source: name,
        detailUrl: 'https://example.test/$sourceId.mp3',
      ),
    ];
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

class _ControlledSearchMusicSource implements MusicSource {
  final List<Completer<List<TrackSearchResult>>> _pending = [];
  final List<String> keywords = [];
  final List<DateTime> startedAt = [];

  int get calls => _pending.length;

  void fail(int index, String message) {
    _pending[index].completeError(MusicSourceException(message));
  }

  @override
  String get name => 'controlled-search';

  @override
  Future<List<TrackSearchResult>> search(String keyword, {int page = 1}) {
    final completer = Completer<List<TrackSearchResult>>();
    keywords.add(keyword);
    startedAt.add(DateTime.now());
    _pending.add(completer);
    return completer.future;
  }

  Future<void> waitForCalls(int expected) async {
    for (var attempt = 0; attempt < 300 && calls < expected; attempt += 1) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(calls, expected);
  }

  void complete(int index, {required String keyword}) {
    _pending[index].complete([
      TrackSearchResult(
        id: 'controlled-$keyword',
        title: keyword,
        artist: '测试歌手',
        source: name,
        detailUrl: 'https://example.test/$keyword',
      ),
    ]);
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

class _PlayableMusicSource implements MusicSource {
  int loadCalls = 0;

  TrackSearchResult get result => const TrackSearchResult(
    id: 'playable-track',
    title: '测试歌曲',
    artist: '测试歌手',
    source: 'playable',
    detailUrl: 'https://example.test/detail',
    duration: '3:20',
  );

  @override
  String get name => 'playable';

  @override
  Future<List<TrackSearchResult>> search(String keyword, {int page = 1}) async {
    return [result];
  }

  @override
  Future<TrackDetail> loadDetail(TrackSearchResult result) async {
    loadCalls += 1;
    return TrackDetail(
      title: result.title,
      artist: result.artist,
      sourceUrl: result.detailUrl,
      candidates: const [],
      rawMetadata: const {},
    );
  }

  @override
  Future<List<AudioCandidate>> resolveCandidates(TrackDetail detail) async {
    return const [
      AudioCandidate(url: 'https://example.test/generated.mp3', format: 'mp3'),
    ];
  }
}

class _UxPlaybackSource extends _PlayableMusicSource {
  Completer<TrackDetail> gate = Completer<TrackDetail>();
  Future<TrackDetail> detail() => super.loadDetail(result);
  @override
  Future<TrackDetail> loadDetail(TrackSearchResult result) => gate.future;
}

class _FakeLyricsService extends LyricsService {
  @override
  Future<String?> findLyrics({
    required String title,
    required String artist,
    Duration? duration,
  }) async {
    expect(duration, const Duration(minutes: 3, seconds: 20));
    return '[00:01.00]测试歌词';
  }
}

class _RefreshableDownloadSource extends _AlbumDownloadMusicSource
    implements RefreshableDownloadMusicSource {
  _RefreshableDownloadSource({this.blockRefresh = false});
  final bool blockRefresh;
  int refreshCalls = 0;
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<AudioCandidate> refreshDownloadCandidate(
    TrackSearchResult track,
    AudioCandidate previous,
  ) async {
    refreshCalls++;
    if (!started.isCompleted) started.complete();
    if (blockRefresh) await release.future;
    return const AudioCandidate(
      url: 'https://example.test/fresh.m4a',
      format: 'm4a',
    );
  }
}

class _RefreshingDownloadAdapter implements HttpClientAdapter {
  _RefreshingDownloadAdapter({this.alwaysReject = false});
  final bool alwaysReject;
  final paths = <String>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    paths.add(options.uri.path);
    if (alwaysReject || options.uri.path.contains('expired')) {
      return ResponseBody.fromString('expired', 403);
    }
    return ResponseBody.fromBytes(
      [0, 0, 0, 16, 102, 116, 121, 112, 77, 52, 65, 32, 0, 0, 0, 0],
      200,
      headers: {
        'content-type': ['audio/mp4'],
        'content-length': ['16'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

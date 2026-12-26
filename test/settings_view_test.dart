import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qingting/app_info.dart';
import 'package:qingting/models.dart';
import 'package:qingting/settings_controller.dart';
import 'package:qingting/ui/settings.dart';
import 'package:qingting/ui/theme.dart';

void main() {
  testWidgets('failed automatic save keeps edits and exposes a working retry', (
    tester,
  ) async {
    var failSave = true;
    AppSettings? saved;
    final preferences = SettingsController(
      save: (value) async {
        if (failSave) throw StateError('disk unavailable');
        saved = value;
      },
    );
    addTearDown(preferences.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsView(
            controller: preferences,
            libraryTools: const SizedBox(),
            lyricsButton: const SizedBox(),
            syncEntry: const SizedBox(),
            showMessage: (_) {},
            openDiagnostics: (_) {},
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('settings-entry-download')));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.ensureVisible(field);
    await tester.enterText(field, 'unsaved path');
    preferences.setTheme('rose');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-save-error')), findsOneWidget);
    expect(preferences.value!.theme, 'rose');
    expect(tester.widget<TextField>(field).controller!.text, 'unsaved path');
    failSave = false;
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-save-error')), findsNothing);
    expect(saved!.theme, 'rose');
    expect(preferences.saveState.value.pending, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'failed switch save retains selection without an unhandled UI error',
    (tester) async {
      final preferences = SettingsController(
        save: (_) async => throw StateError('disk full'),
      );
      addTearDown(preferences.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsView(
              controller: preferences,
              libraryTools: const SizedBox(),
              lyricsButton: const SizedBox(),
              syncEntry: const SizedBox(),
              showMessage: (_) {},
              openDiagnostics: (_) {},
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('settings-entry-playback')));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(preferences.value!.autoPlayOnStartup, isTrue);
      expect(find.byKey(const ValueKey('settings-save-error')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('theme scope updates only when the theme changes', (
    tester,
  ) async {
    final preferences = SettingsController(save: (_) async {});
    addTearDown(preferences.dispose);
    var builds = 0;
    Color? color;
    await tester.pumpWidget(
      MaterialApp(
        home: AppThemeScope(
          theme: preferences.theme,
          child: Builder(
            builder: (context) {
              builds++;
              color = Theme.of(context).colorScheme.primary;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final initialBuilds = builds;
    preferences.update((value) => value.copyWith(volume: 25));
    await tester.pump();
    expect(builds, initialBuilds);
    preferences.setTheme('lavender');
    await tester.pump();
    expect(builds, initialBuilds + 1);
    expect(color, qingTingTheme(theme: 'lavender').colorScheme.primary);
    await preferences.flush();
  });

  testWidgets(
    'settings works independently and retains a draft across changes',
    (tester) async {
      final preferences = SettingsController(
        save: (_) async {},
        initial: const AppSettings(downloadDirectory: 'music'),
      );
      addTearDown(preferences.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsView(
              controller: preferences,
              libraryTools: const SizedBox(),
              lyricsButton: const Text('lyrics feature'),
              syncEntry: const Text('sync feature'),
              showMessage: (_) {},
              openDiagnostics: (_) {},
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('settings-entry-download')));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      await tester.ensureVisible(field);
      await tester.enterText(field, 'unsaved path');
      preferences.setTheme('rose');
      await preferences.setAutoPlayOnStartup(true);
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, 'unsaved path');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      preferences.restore(
        preferences.value!.copyWith(downloadDirectory: 'new path'),
      );
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, 'new path');
      await preferences.flush();
    },
  );

  test(
    'qingTingTheme preserves platform default font on Windows and uses Noto Sans CJK SC on Linux',
    () {
      final theme = qingTingTheme();
      final bodyMediumFont = theme.textTheme.bodyMedium?.fontFamily;
      if (Platform.isLinux) {
        expect(bodyMediumFont, 'Noto Sans CJK SC');
      } else {
        expect(
          bodyMediumFont,
          ThemeData.light().textTheme.bodyMedium?.fontFamily,
        );
        expect(bodyMediumFont, isNot('Microsoft YaHei'));
        if (Platform.isWindows) {
          debugDefaultTargetPlatformOverride = TargetPlatform.windows;
          try {
            final windowsTheme = qingTingTheme(theme: 'apricot');
            expect(windowsTheme.textTheme.bodyMedium?.fontFamily, 'Segoe UI');
            expect(
              windowsTheme.textTheme.bodyMedium?.fontFamily,
              isNot('Microsoft YaHei'),
            );
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        }
      }
    },
  );

  testWidgets('AppThemeScope provides localized text geometry', (tester) async {
    final preferences = SettingsController(save: (_) async {});
    addTearDown(preferences.dispose);
    TextStyle? bodyMedium;
    await tester.pumpWidget(
      MaterialApp(
        home: AppThemeScope(
          theme: preferences.theme,
          child: Builder(
            builder: (context) {
              bodyMedium = Theme.of(context).textTheme.bodyMedium;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    expect(bodyMedium, isNotNull);
    expect(bodyMedium!.fontSize, isNotNull);
    expect(bodyMedium!.fontWeight, isNotNull);
    expect(bodyMedium!.letterSpacing, isNotNull);
    expect(bodyMedium!.height, isNotNull);
    await preferences.flush();
  });

  test('dark themes are cached, distinct, opaque, and meet WCAG AA contrast', () {
    double contrast(Color a, Color b) {
      final la = a.computeLuminance();
      final lb = b.computeLuminance();
      final lighter = la > lb ? la : lb;
      final darker = la > lb ? lb : la;
      return (lighter + 0.05) / (darker + 0.05);
    }

    final primaries = <Color>{};
    final tints = <Color>{};
    final backgrounds = <Color>{};
    final surfaces = <Color>{};
    for (final id in appThemeIds) {
      final dark = qingTingTheme(theme: id, brightness: Brightness.dark);
      expect(qingTingTheme(theme: id, brightness: Brightness.dark), same(dark));
      expect(dark.brightness, Brightness.dark);
      expect(dark.colorScheme.brightness, Brightness.dark);
      expect(dark.colorScheme.surface.a, 1);
      expect(dark.scaffoldBackgroundColor.a, 1);
      primaries.add(dark.colorScheme.primary);
      tints.add(dark.colorScheme.primaryContainer);
      backgrounds.add(dark.scaffoldBackgroundColor);
      surfaces.add(dark.colorScheme.surface);
      expect(
        contrast(dark.colorScheme.primary, dark.colorScheme.surface),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrast(dark.colorScheme.primary, dark.colorScheme.primaryContainer),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrast(dark.colorScheme.onPrimary, dark.colorScheme.primary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrast(dark.colorScheme.onSurface, dark.colorScheme.surface),
        greaterThanOrEqualTo(4.5),
      );
      final overlay = systemUiOverlayStyleFor(dark);
      expect(overlay.statusBarIconBrightness, Brightness.light);
      expect(overlay.systemNavigationBarIconBrightness, Brightness.light);
    }
    expect(primaries.length, appThemeIds.length);
    expect(tints.length, appThemeIds.length);
    expect(backgrounds.length, 1);
    expect(surfaces.length, 1);
  });

  testWidgets(
    'AppThemeScope switches between light, dark, and system brightness',
    (tester) async {
      final preferences = SettingsController(save: (_) async {});
      addTearDown(preferences.dispose);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;

      Brightness? activeBrightness;
      Color? activeSurface;
      await tester.pumpWidget(
        MaterialApp(
          home: AppThemeScope(
            theme: preferences.theme,
            themeMode: preferences.themeMode,
            child: Builder(
              builder: (context) {
                activeBrightness = Theme.of(context).brightness;
                activeSurface = themeSurface(context);
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      expect(activeBrightness, Brightness.light);
      expect(activeSurface, Colors.white);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pump();
      expect(activeBrightness, Brightness.dark);
      expect(
        activeSurface,
        qingTingTheme(brightness: Brightness.dark).colorScheme.surface,
      );

      preferences.setThemeMode('light');
      await tester.pump();
      expect(activeBrightness, Brightness.light);

      preferences.setThemeMode('dark');
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pump();
      expect(activeBrightness, Brightness.dark);

      preferences.setThemeMode('system');
      await tester.pump();
      expect(activeBrightness, Brightness.light);
      await preferences.flush();
    },
  );

  testWidgets(
    'SettingsView theme mode picker switches light/dark/system and updates theme cards',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final preferences = SettingsController(
        save: (_) async {},
        initial: const AppSettings(downloadDirectory: 'music'),
      );
      addTearDown(preferences.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: AppThemeScope(
            theme: preferences.theme,
            themeMode: preferences.themeMode,
            child: Scaffold(
              body: SettingsView(
                controller: preferences,
                libraryTools: const SizedBox(),
                lyricsButton: const SizedBox(),
                syncEntry: const SizedBox(),
                showMessage: (_) {},
                openDiagnostics: (_) {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('跟随系统 · 青竹'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-entry-appearance')));
      await tester.pumpAndSettle();
      final darkButton = find.text('深色');
      await tester.tap(darkButton);
      await tester.pumpAndSettle();
      expect(preferences.value!.themeMode, 'dark');
      final lightGreenCardFinder = find.byKey(const ValueKey('theme-lightGreen'));
      final lightGreenCard = tester.widget<Material>(
        find
            .ancestor(
              of: lightGreenCardFinder,
              matching: find.byType(Material),
            )
            .first,
      );
      expect(
        lightGreenCard.color,
        qingTingTheme(brightness: Brightness.dark).scaffoldBackgroundColor,
      );

      await tester.tap(find.text('浅色'));
      await tester.pumpAndSettle();
      expect(preferences.value!.themeMode, 'light');

      await tester.tap(find.text('跟随系统'));
      await tester.pumpAndSettle();
      expect(preferences.value!.themeMode, 'system');

      // Pop back to Level 1 and verify summary stays synced.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('跟随系统 · 青竹'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-entry-about')));
      await tester.pumpAndSettle();
      expect(find.text('当前版本'), findsOneWidget);
      expect(find.text('v$appReleaseVersion'), findsOneWidget);
      await preferences.flush();
    },
  );
}

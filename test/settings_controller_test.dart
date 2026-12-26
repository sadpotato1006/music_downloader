import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:qingting/models.dart';
import 'package:qingting/settings_controller.dart';

void main() {
  test(
    'settings writes serialize and include edits made during an active save',
    () async {
      final firstWrite = Completer<void>();
      final saved = <AppSettings>[];
      var active = 0;
      final settings = SettingsController(
        save: (snapshot) async {
          expect(++active, 1);
          saved.add(snapshot);
          if (saved.length == 1) await firstWrite.future;
          active--;
        },
      );
      addTearDown(settings.dispose);
      final saving = settings.setConcurrentDownloads(3);
      settings.setTheme('lavender');
      final savingPlayback = settings.setAutoPlayOnStartup(true);
      firstWrite.complete();
      await Future.wait([saving, savingPlayback]);
      expect(saved.last.concurrentDownloads, 3);
      expect(saved.last.theme, 'lavender');
      expect(saved.last.autoPlayOnStartup, isTrue);
      expect(saved.last, same(settings.value));
    },
  );

  test(
    'failed update preference does not discard a simultaneous theme edit',
    () async {
      final write = Completer<void>();
      var fail = true;
      final saved = <AppSettings>[];
      final settings = SettingsController(
        save: (snapshot) async {
          if (fail) await write.future;
          saved.add(snapshot);
        },
      );
      addTearDown(settings.dispose);
      final operation = settings.setCheckUpdatesOnStartup(false);
      final failure = expectLater(operation, throwsStateError);
      settings.setTheme('rose');
      write.completeError(StateError('disk unavailable'));
      await failure;
      expect(settings.value!.theme, 'rose');
      expect(settings.value!.checkUpdatesOnStartup, isFalse);
      fail = false;
      await settings.flush();
      expect(saved.single.theme, 'rose');
      expect(saved.single.checkUpdatesOnStartup, isFalse);
    },
  );

  test(
    'theme signal ignores unrelated settings and identical theme selections',
    () async {
      final settings = SettingsController(save: (_) async {});
      addTearDown(settings.dispose);
      var themeChanges = 0;
      settings.theme.addListener(() => themeChanges++);
      settings.update((value) => value.copyWith(volume: 42));
      await settings.setConcurrentDownloads(2);
      expect(themeChanges, 0);
      settings.setTheme('skyBlue');
      settings.setTheme('skyBlue');
      expect(themeChanges, 1);
      await settings.flush();
    },
  );

  test(
    'restoration does not write settings and disposal suppresses late edits',
    () async {
      var saves = 0;
      var changes = 0;
      final settings = SettingsController(save: (_) async => saves++);
      settings.addListener(() => changes++);
      settings.restore(
        const AppSettings(downloadDirectory: 'restored', theme: 'rose'),
      );
      await settings.flush();
      expect(saves, 0);
      expect(changes, 1);
      settings.dispose();
      settings.setTheme('graphite');
      expect(settings.value!.theme, 'rose');
      expect(changes, 1);
    },
  );

  test(
    'themeMode defaults to system, rejects invalid values, and notifies only on change',
    () async {
      final saved = <AppSettings>[];
      final settings = SettingsController(save: (value) async => saved.add(value));
      addTearDown(settings.dispose);
      expect(settings.value!.themeMode, 'system');
      expect(settings.themeMode.value, 'system');
      expect(
        AppSettings.fromJson({'downloadDirectory': 'music'}).themeMode,
        'system',
      );
      for (final invalid in [null, 'oled', 123]) {
        expect(
          AppSettings.fromJson({
            'downloadDirectory': 'music',
            'themeMode': invalid,
          }).themeMode,
          'system',
        );
      }
      var modeChanges = 0;
      settings.themeMode.addListener(() => modeChanges++);
      settings.setTheme('lavender');
      settings.update((value) => value.copyWith(volume: 55));
      expect(modeChanges, 0);
      settings.setThemeMode('dark');
      settings.setThemeMode('dark');
      expect(modeChanges, 1);
      expect(settings.themeMode.value, 'dark');
      await settings.flush();
      expect(saved.last.themeMode, 'dark');
      final restored = AppSettings.fromJson(saved.last.toJson());
      expect(restored.themeMode, 'dark');
      settings.setThemeMode('light');
      expect(modeChanges, 2);
      expect(settings.themeMode.value, 'light');
      settings.setThemeMode('invalid-mode');
      expect(settings.themeMode.value, 'system');
      await settings.flush();
    },
  );
}

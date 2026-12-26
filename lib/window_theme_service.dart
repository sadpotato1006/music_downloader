import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

class WindowThemeService {
  static const _linuxChannel = MethodChannel('qingting/linux_desktop');
  static const _windowsChannel = MethodChannel('qingting/app_lifecycle');

  static (String, bool, int)? _lastApplied;

  static void sync({
    required String mode,
    required Brightness brightness,
    required Color backgroundColor,
  }) {
    final isDark = brightness == Brightness.dark;
    final argb = backgroundColor.toARGB32();
    final key = (mode, isDark, argb);
    if (_lastApplied == key) return;
    _lastApplied = key;

    if (Platform.isLinux) {
      unawaited(_invoke(_linuxChannel, mode, isDark, argb));
    } else if (Platform.isWindows) {
      unawaited(_invoke(_windowsChannel, mode, isDark, argb));
    }
  }

  static Future<void> _invoke(
    MethodChannel channel,
    String mode,
    bool isDark,
    int argb,
  ) async {
    try {
      await channel.invokeMethod<void>('setWindowTheme', {
        'mode': mode,
        'dark': isDark,
        'backgroundColor': argb,
      });
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }
}

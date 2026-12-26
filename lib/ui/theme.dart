import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../window_theme_service.dart';

class ThemePalette {
  const ThemePalette(
    this.id,
    this.name,
    this.primary,
    this.background,
    this.tint, {
    required this.darkPrimary,
    required this.darkButton,
    required this.darkOnPrimary,
    required this.darkBackground,
    required this.darkSurface,
    required this.darkTint,
    required this.darkBorder,
  });

  final String id;
  final String name;
  final Color primary;
  final Color background;
  final Color tint;

  final Color darkPrimary;
  final Color darkButton;
  final Color darkOnPrimary;
  final Color darkBackground;
  final Color darkSurface;
  final Color darkTint;
  final Color darkBorder;

  Color primaryFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkPrimary : primary;

  Color backgroundFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkBackground : background;

  Color surfaceFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkSurface : Colors.white;

  Color tintFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkTint : tint;

  Color borderFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkBorder : tint;
}

const _darkBackground = Color(0xFF0A0A0C);
const _darkSurface = Color(0xFF141417);
const _darkBorder = Color(0xFF26262B);
const _darkOnPrimary = Color(0xFF0A0A0C);

const themePalettes = [
  ThemePalette(
    'lightGreen',
    '青竹',
    Color(0xFF287858),
    Color(0xFFF0F6F1),
    Color(0xFFDDEEE2),
    darkPrimary: Color(0xFF3FA677),
    darkButton: Color(0xFF266B4C),
    darkOnPrimary: _darkOnPrimary,
    darkBackground: _darkBackground,
    darkSurface: _darkSurface,
    darkTint: Color(0xFF121F19),
    darkBorder: _darkBorder,
  ),
  ThemePalette(
    'skyBlue',
    '晴空',
    Color(0xFF2466A8),
    Color(0xFFF0F5FB),
    Color(0xFFDDEBFA),
    darkPrimary: Color(0xFF4E94DC),
    darkButton: Color(0xFF295C94),
    darkOnPrimary: _darkOnPrimary,
    darkBackground: _darkBackground,
    darkSurface: _darkSurface,
    darkTint: Color(0xFF111B26),
    darkBorder: _darkBorder,
  ),
  ThemePalette(
    'lavender',
    '暮紫',
    Color(0xFF7251A2),
    Color(0xFFF5F2F9),
    Color(0xFFECE2F7),
    darkPrimary: Color(0xFF9578CF),
    darkButton: Color(0xFF5E458F),
    darkOnPrimary: _darkOnPrimary,
    darkBackground: _darkBackground,
    darkSurface: _darkSurface,
    darkTint: Color(0xFF1B1526),
    darkBorder: _darkBorder,
  ),
  ThemePalette(
    'rose',
    '樱粉',
    Color(0xFFA13F66),
    Color(0xFFFCF2F5),
    Color(0xFFF7DFE8),
    darkPrimary: Color(0xFFCC6A8C),
    darkButton: Color(0xFF8C3859),
    darkOnPrimary: _darkOnPrimary,
    darkBackground: _darkBackground,
    darkSurface: _darkSurface,
    darkTint: Color(0xFF24141B),
    darkBorder: _darkBorder,
  ),
  ThemePalette(
    'apricot',
    '暖杏',
    Color(0xFF97521F),
    Color(0xFFFBF5ED),
    Color(0xFFF5E5D2),
    darkPrimary: Color(0xFFC9864B),
    darkButton: Color(0xFF874F1E),
    darkOnPrimary: _darkOnPrimary,
    darkBackground: _darkBackground,
    darkSurface: _darkSurface,
    darkTint: Color(0xFF231911),
    darkBorder: _darkBorder,
  ),
  ThemePalette(
    'graphite',
    '石墨',
    Color(0xFF4F5B68),
    Color(0xFFF2F4F6),
    Color(0xFFE0E5EB),
    darkPrimary: Color(0xFF8898A8),
    darkButton: Color(0xFF4C5864),
    darkOnPrimary: _darkOnPrimary,
    darkBackground: _darkBackground,
    darkSurface: _darkSurface,
    darkTint: Color(0xFF1B1E23),
    darkBorder: _darkBorder,
  ),
];

final _themeCache = <(String, Brightness), ThemeData>{};

ThemeMode flutterThemeMode(String mode) => switch (normalizeAppThemeMode(mode)) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

Brightness resolveThemeBrightness(BuildContext context, String mode) =>
    switch (normalizeAppThemeMode(mode)) {
      'light' => Brightness.light,
      'dark' => Brightness.dark,
      _ => MediaQuery.platformBrightnessOf(context),
    };

/// Every theme uses solid surfaces; changing a theme only changes colors.
ThemeData qingTingTheme({
  String theme = 'lightGreen',
  Brightness brightness = Brightness.light,
}) {
  final id = normalizeAppTheme(theme);
  return _themeCache.putIfAbsent((id, brightness), () {
    final palette = themePalettes.firstWhere((value) => value.id == id);
    final isDark = brightness == Brightness.dark;
    final primary = palette.primaryFor(brightness);
    final onPrimary = isDark ? palette.darkOnPrimary : Colors.white;
    final background = palette.backgroundFor(brightness);
    final surface = palette.surfaceFor(brightness);
    final tint = palette.tintFor(brightness);
    final border = palette.borderFor(brightness);
    final ink = isDark ? appDarkInk : appInk;
    final muted = isDark ? appDarkMuted : appMuted;
    final font = Platform.isLinux ? 'Noto Sans CJK SC' : null;

    final scheme =
        ColorScheme.fromSeed(
          seedColor: primary,
          brightness: brightness,
        ).copyWith(
          primary: primary,
          onPrimary: onPrimary,
          primaryContainer: tint,
          onPrimaryContainer: primary,
          secondary: primary,
          onSecondary: onPrimary,
          secondaryContainer: tint,
          onSecondaryContainer: primary,
          surface: surface,
          onSurface: ink,
          onSurfaceVariant: muted,
          outline: primary,
          outlineVariant: border,
        );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
    );
    final baseTextTheme = isDark
        ? ThemeData.dark().textTheme
        : ThemeData.light().textTheme;
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      dividerColor: border,
      fontFamily: font,
      textTheme: baseTextTheme.apply(
        fontFamily: font,
        bodyColor: ink,
        displayColor: ink,
      ),
      appBarTheme: AppBarThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: ink,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: isDark ? palette.darkButton : primary,
          foregroundColor: isDark ? appDarkInk : onPrimary,
          shape: shape,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: primary,
          backgroundColor: surface,
          side: BorderSide(color: border),
          shape: shape,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return tint;
            return surface;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) return primary;
            return ink;
          }),
          side: WidgetStatePropertyAll(BorderSide(color: border)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        hintStyle: TextStyle(color: muted, fontSize: 14),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: tint,
        side: BorderSide(color: border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        labelStyle: TextStyle(color: ink, fontWeight: FontWeight.w600),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: border),
        ),
      ),
    );
  });
}

Color themeLine(BuildContext context) => MediaQuery.highContrastOf(context)
    ? Theme.of(context).colorScheme.outline
    : Theme.of(context).colorScheme.outlineVariant;

Color themeAccent(BuildContext context) =>
    Theme.of(context).colorScheme.primary;
Color themeTint(BuildContext context) =>
    Theme.of(context).colorScheme.primaryContainer;
Color themeSurface(BuildContext context) =>
    Theme.of(context).colorScheme.surface;
Color themeInk(BuildContext context) =>
    Theme.of(context).colorScheme.onSurface;
Color themeMuted(BuildContext context) =>
    Theme.of(context).colorScheme.onSurfaceVariant;
bool isDarkTheme(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

SystemUiOverlayStyle systemUiOverlayStyleFor(ThemeData theme) {
  final isDark = theme.brightness == Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: theme.scaffoldBackgroundColor,
    statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
    statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: theme.scaffoldBackgroundColor,
    systemNavigationBarIconBrightness:
        isDark ? Brightness.light : Brightness.dark,
  );
}

class AppThemeScope extends StatefulWidget {
  const AppThemeScope({
    super.key,
    required this.theme,
    this.themeMode,
    required this.child,
  });

  final ValueListenable<String> theme;
  final ValueListenable<String>? themeMode;
  final Widget child;

  @override
  State<AppThemeScope> createState() => _AppThemeScopeState();
}

class _AppThemeScopeState extends State<AppThemeScope> {
  late Listenable _listenable;

  @override
  void initState() {
    super.initState();
    _listenable = _buildListenable();
  }

  @override
  void didUpdateWidget(covariant AppThemeScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.theme != widget.theme ||
        oldWidget.themeMode != widget.themeMode) {
      _listenable = _buildListenable();
    }
  }

  Listenable _buildListenable() => widget.themeMode == null
      ? widget.theme
      : Listenable.merge([widget.theme, widget.themeMode!]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _listenable,
    child: widget.child,
    builder: (context, child) {
      final id = widget.theme.value;
      final mode = normalizeAppThemeMode(widget.themeMode?.value);
      final brightness = resolveThemeBrightness(context, mode);
      final base = qingTingTheme(theme: id, brightness: brightness);
      final category =
          Localizations.of<MaterialLocalizations>(
            context,
            MaterialLocalizations,
          )?.scriptCategory ??
          ScriptCategory.englishLike;
      final localized = ThemeData.localize(
        base,
        base.typography.geometryThemeFor(category),
      );
      final overlayStyle = systemUiOverlayStyleFor(localized);
      WindowThemeService.sync(
        mode: mode,
        brightness: brightness,
        backgroundColor: localized.scaffoldBackgroundColor,
      );
      return Theme(
        data: localized,
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: child!,
        ),
      );
    },
  );
}

class ThemeSurface extends StatelessWidget {
  const ThemeSurface({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = 22,
    this.isolateContent = false,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool isolateContent;

  @override
  Widget build(BuildContext context) {
    final pane = DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: MediaQuery.highContrastOf(context)
              ? Theme.of(context).colorScheme.outline
              : Theme.of(context).colorScheme.outlineVariant,
        ),
      ),
      child: Padding(
        padding: padding,
        child: isolateContent ? RepaintBoundary(child: child) : child,
      ),
    );
    if (!isolateContent) return pane;
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: pane,
      ),
    );
  }
}

class NavigationButton extends StatelessWidget {
  const NavigationButton({
    super.key,
    required this.child,
    required this.onTap,
    this.selected = false,
  });

  final Widget child;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: child,
      ),
    ),
  );
}

const appInk = Color(0xFF1F2A24);

const appMuted = Color(0xFF6B756F);

const appDarkInk = Color(0xFFF2F2F5);

const appDarkMuted = Color(0xFF9898A2);

const systemUiOverlayStyle = SystemUiOverlayStyle(
  statusBarColor: Colors.white,
  statusBarIconBrightness: Brightness.dark,
  statusBarBrightness: Brightness.light,
  systemNavigationBarColor: Colors.white,
  systemNavigationBarIconBrightness: Brightness.dark,
);

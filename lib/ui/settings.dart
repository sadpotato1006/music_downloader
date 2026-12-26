import 'dart:io';

import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../app_info.dart' show appReleaseVersion;
import '../app_update_service.dart' show appReleasePage;
import '../models.dart';
import '../settings_controller.dart';
import 'components.dart';
import 'settings_save_notice.dart';
import 'theme.dart';

class SettingsView extends StatefulWidget {
  const SettingsView({
    super.key,
    required this.controller,
    required this.libraryTools,
    required this.lyricsButton,
    required this.syncEntry,
    required this.showMessage,
    required this.openDiagnostics,
    this.platformSettings,
    this.updatePanel,
    this.updateSummary,
  });

  final Widget libraryTools;
  final Widget lyricsButton;
  final Widget syncEntry;
  final Widget? platformSettings;
  final Widget? updatePanel;
  final Widget? updateSummary;
  final ValueChanged<String> showMessage;
  final void Function(BuildContext) openDiagnostics;
  final SettingsController controller;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  SettingsController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_handleSettingsChanged);
  }

  @override
  void didUpdateWidget(covariant SettingsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_handleSettingsChanged);
      controller.addListener(_handleSettingsChanged);
    }
  }

  void _handleSettingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    controller.removeListener(_handleSettingsChanged);
    super.dispose();
  }

  String _themeName(String id) {
    final normalized = normalizeAppTheme(id);
    for (final palette in themePalettes) {
      if (palette.id == normalized) return palette.name;
    }
    return themePalettes.first.name;
  }

  String _themeModeName(String mode) => switch (normalizeAppThemeMode(mode)) {
    'light' => '浅色',
    'dark' => '深色',
    _ => '跟随系统',
  };

  void _openSubPage(
    BuildContext context, {
    required String title,
    required WidgetBuilder builder,
    bool showSaveNotice = true,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _SettingsSubPage(
          title: title,
          controller: controller,
          showSaveNotice: showSaveNotice,
          builder: builder,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final settings = controller.value!;
    final startupLabel = settings.defaultStartupPageIndex == 2 ? '本地' : '搜索';
    final playbackSummary = settings.autoPlayOnStartup
        ? '自动播放 · $startupLabel'
        : '启动页：$startupLabel';
    final appearanceSummary =
        '${_themeModeName(settings.themeMode)} · ${_themeName(settings.theme)}';
    final downloadSummary = '同时下载 ${settings.concurrentDownloads}';

    return PageFrame(
      child: Column(
        children: [
          SettingsSaveNotice(controller: controller),
          Expanded(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  children: [
                    _SettingsGroupCard(
                      children: [
                        _SettingsMenuRow(
                          key: const ValueKey('settings-entry-playback'),
                          icon: Icons.play_circle_outline,
                          title: '播放设置',
                          trailingText: playbackSummary,
                          onTap: () => _openSubPage(
                            context,
                            title: '播放设置',
                            builder: (_) =>
                                _PlaybackSettingsBody(controller: controller),
                          ),
                        ),
                        _SettingsMenuRow(
                          key: const ValueKey('settings-entry-download'),
                          icon: Icons.folder_outlined,
                          title: '下载与曲库',
                          trailingText: downloadSummary,
                          onTap: () => _openSubPage(
                            context,
                            title: '下载与曲库',
                            builder: (_) => _DownloadSettingsBody(
                              controller: controller,
                              libraryTools: widget.libraryTools,
                              showMessage: widget.showMessage,
                            ),
                          ),
                        ),
                        _SettingsMenuRow(
                          key: const ValueKey('settings-entry-appearance'),
                          icon: Icons.palette_outlined,
                          title: '外观与歌词',
                          trailingText: appearanceSummary,
                          onTap: () => _openSubPage(
                            context,
                            title: '外观与歌词',
                            builder: (_) => _AppearanceSettingsBody(
                              controller: controller,
                              lyricsButton: widget.lyricsButton,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _SettingsGroupCard(
                      children: [
                        widget.syncEntry,
                        if (widget.platformSettings != null)
                          _SettingsMenuRow(
                            key: const ValueKey('settings-entry-linux'),
                            icon: Icons.desktop_windows_outlined,
                            title: 'Linux 桌面',
                            trailingText: '托盘与退出',
                            onTap: () => _openSubPage(
                              context,
                              title: 'Linux 桌面',
                              showSaveNotice: false,
                              builder: (context) => Container(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  4,
                                  16,
                                  16,
                                ),
                                decoration: tileDecoration(context),
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: widget.platformSettings!,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    _SettingsGroupCard(
                      children: [
                        if (widget.updatePanel != null)
                          _SettingsMenuRow(
                            key: const ValueKey('settings-entry-update'),
                            icon: Icons.system_update_outlined,
                            title: '软件更新',
                            trailingWidget: widget.updateSummary,
                            onTap: () => _openSubPage(
                              context,
                              title: '软件更新',
                              builder: (context) => Container(
                                padding: const EdgeInsets.all(16),
                                decoration: tileDecoration(context),
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: widget.updatePanel!,
                                ),
                              ),
                            ),
                          ),
                        _SettingsMenuRow(
                          key: const ValueKey('settings-entry-diagnostics'),
                          icon: Icons.health_and_safety_outlined,
                          title: '诊断与日志',
                          onTap: () => widget.openDiagnostics(context),
                        ),
                        _SettingsMenuRow(
                          key: const ValueKey('settings-entry-about'),
                          icon: Icons.info_outline,
                          title: '关于青听',
                          onTap: () => _openSubPage(
                            context,
                            title: '关于青听',
                            showSaveNotice: false,
                            builder: (_) => _AboutSettingsBody(
                              controller: controller,
                              showMessage: widget.showMessage,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Center(
                      child: Text(
                        '资源来源于网络，如有侵权请联系删除',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: themeMuted(context),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsSubPage extends StatelessWidget {
  const _SettingsSubPage({
    required this.title,
    required this.controller,
    required this.builder,
    this.showSaveNotice = true,
  });

  final String title;
  final SettingsController controller;
  final WidgetBuilder builder;
  final bool showSaveNotice;

  @override
  Widget build(BuildContext context) {
    return AppThemeScope(
      theme: controller.theme,
      themeMode: controller.themeMode,
      child: Builder(
        builder: (context) => Scaffold(
          appBar: AppBar(title: Text(title)),
          body: SafeArea(
            top: false,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  children: [
                    if (showSaveNotice)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: SettingsSaveNotice(controller: controller),
                      ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                        children: [builder(context)],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsGroupCard extends StatelessWidget {
  const _SettingsGroupCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: tileDecoration(context),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  indent: 52,
                  endIndent: 16,
                  color: themeLine(context),
                ),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

class _SettingsMenuRow extends StatelessWidget {
  const _SettingsMenuRow({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
    this.trailingText,
    this.trailingWidget,
  });

  final IconData icon;
  final String title;
  final String? trailingText;
  final Widget? trailingWidget;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final trailing = trailingWidget ??
        (trailingText == null
            ? null
            : Text(
                trailingText!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: themeMuted(context)),
              ));
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Icon(icon, color: themeAccent(context)),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (trailing != null) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: trailing,
            ),
            const SizedBox(width: 4),
          ],
          Icon(Icons.chevron_right, color: themeMuted(context)),
        ],
      ),
      onTap: onTap,
    );
  }
}

class _PlaybackSettingsBody extends StatelessWidget {
  const _PlaybackSettingsBody({required this.controller});

  final SettingsController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final settings = controller.value!;
        return SettingPanel(
          title: '播放',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('启动时自动播放音乐'),
                value: settings.autoPlayOnStartup,
                onChanged: (value) => runSettingsAction(
                  () => controller.setAutoPlayOnStartup(value),
                ),
              ),
              const SizedBox(height: 8),
              _SettingsOptionRow(
                label: '启动页面',
                child: SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(
                      value: 0,
                      icon: Icon(Icons.search),
                      label: Text('搜索'),
                    ),
                    ButtonSegment(
                      value: 2,
                      icon: Icon(Icons.library_music),
                      label: Text('本地'),
                    ),
                  ],
                  selected: {settings.defaultStartupPageIndex == 2 ? 2 : 0},
                  onSelectionChanged: (selection) => runSettingsAction(
                    () =>
                        controller.setDefaultStartupPageIndex(selection.first),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DownloadSettingsBody extends StatefulWidget {
  const _DownloadSettingsBody({
    required this.controller,
    required this.libraryTools,
    required this.showMessage,
  });

  final SettingsController controller;
  final Widget libraryTools;
  final ValueChanged<String> showMessage;

  @override
  State<_DownloadSettingsBody> createState() => _DownloadSettingsBodyState();
}

class _DownloadSettingsBodyState extends State<_DownloadSettingsBody> {
  late final TextEditingController pathController;
  late final FocusNode pathFocusNode;
  late String _lastDownloadDirectory;
  bool _concurrentWarningOpen = false;

  SettingsController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_handleSettingsChanged);
    pathController = TextEditingController(
      text: controller.value!.downloadDirectory,
    );
    pathFocusNode = FocusNode();
    _lastDownloadDirectory = controller.value!.downloadDirectory;
  }

  @override
  void didUpdateWidget(covariant _DownloadSettingsBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_handleSettingsChanged);
      controller.addListener(_handleSettingsChanged);
    }
    _syncDownloadPath();
  }

  void _handleSettingsChanged() {
    _syncDownloadPath();
    if (mounted) setState(() {});
  }

  void _syncDownloadPath() {
    final currentPath = controller.value!.downloadDirectory;
    if (_lastDownloadDirectory != currentPath) {
      _lastDownloadDirectory = currentPath;
      if (!pathFocusNode.hasFocus && pathController.text != currentPath) {
        pathController.text = currentPath;
      }
    }
  }

  @override
  void dispose() {
    controller.removeListener(_handleSettingsChanged);
    pathController.dispose();
    pathFocusNode.dispose();
    super.dispose();
  }

  Future<void> _saveDownloadDirectory(BuildContext context) async {
    pathFocusNode.unfocus();
    bool success;
    try {
      success = await controller.setDownloadDirectory(pathController.text);
    } catch (_) {
      return;
    }
    if (!context.mounted) return;
    if (!success && controller.lastDirectoryNeedsAllFilesAccess) {
      final openSettings = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('需要文件访问权限'),
          content: const Text('这个目录属于安卓公共存储。请在系统设置里允许青听访问所有文件，然后回到这里再次保存路径。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('稍后'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(context, true),
              icon: const Icon(Icons.settings),
              label: const Text('去授权'),
            ),
          ],
        ),
      );
      if (openSettings == true) {
        await controller.openAllFilesAccessSettings();
      }
      return;
    }
    widget.showMessage(success ? '下载目录已保存' : '下载目录不可用');
    if (success) pathController.text = controller.value!.downloadDirectory;
  }

  Future<void> _pickDownloadDirectory(BuildContext context) async {
    pathFocusNode.unfocus();
    final selected = await controller.pickDownloadDirectory();
    if (!context.mounted || selected == null || selected.trim().isEmpty) {
      return;
    }
    pathController.text = selected;
    await _saveDownloadDirectory(context);
  }

  Future<void> _setConcurrentDownloads(BuildContext context, int value) async {
    final normalized = value.clamp(1, 4).toInt();
    final current = controller.value?.concurrentDownloads ?? 1;
    if (normalized == current) return;
    if (normalized > current) {
      if (_concurrentWarningOpen) return;
      _concurrentWarningOpen = true;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('确认提高同时下载数？'),
          content: const Text(
            '同时下载越多，请求越频繁，可能更容易被网站拒绝访问或触发临时限制。建议保持 1，确认后再提高。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认提高'),
            ),
          ],
        ),
      );
      _concurrentWarningOpen = false;
      if (confirmed != true || !context.mounted) return;
    }
    await runSettingsAction(
      () => controller.setConcurrentDownloads(normalized),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = controller.value!;
    return Column(
      children: [
        SettingPanel(
          title: '下载设置',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: pathController,
                focusNode: pathFocusNode,
                minLines: 1,
                maxLines: 2,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.folder_outlined),
                  labelText: '下载目录',
                  hintText: '输入下载保存路径',
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    if (Platform.isWindows || Platform.isLinux)
                      OutlinedButton.icon(
                        onPressed: () => _pickDownloadDirectory(context),
                        icon: const Icon(Icons.folder_open),
                        label: const Text('选择文件夹'),
                      ),
                    FilledButton.icon(
                      onPressed: () => _saveDownloadDirectory(context),
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('保存路径'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _SettingsOptionRow(
                label: '同时下载',
                child: Row(
                  children: [
                    Expanded(
                      child: Slider(
                        min: 1,
                        max: 4,
                        divisions: 3,
                        label: '${settings.concurrentDownloads}',
                        value: settings.concurrentDownloads.toDouble(),
                        onChanged: (value) =>
                            _setConcurrentDownloads(context, value.round()),
                      ),
                    ),
                    SizedBox(
                      width: 32,
                      child: Text(
                        '${settings.concurrentDownloads}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SettingPanel(title: '曲库管理', child: widget.libraryTools),
      ],
    );
  }
}

class _AppearanceSettingsBody extends StatelessWidget {
  const _AppearanceSettingsBody({
    required this.controller,
    required this.lyricsButton,
  });

  final SettingsController controller;
  final Widget lyricsButton;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final settings = controller.value!;
        return Column(
          children: [
            SettingPanel(
              title: '主题外观',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SettingsOptionRow(
                    label: '深浅模式',
                    controlWidth: 320,
                    child: SegmentedButton<String>(
                      key: const ValueKey('theme-mode-picker'),
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                          value: 'light',
                          icon: Icon(Icons.light_mode_outlined, size: 17),
                          label: Text('浅色'),
                        ),
                        ButtonSegment(
                          value: 'dark',
                          icon: Icon(Icons.dark_mode_outlined, size: 17),
                          label: Text('深色'),
                        ),
                        ButtonSegment(
                          value: 'system',
                          icon: Icon(Icons.brightness_auto_outlined, size: 17),
                          label: Text('跟随系统'),
                        ),
                      ],
                      selected: {normalizeAppThemeMode(settings.themeMode)},
                      onSelectionChanged: (selection) =>
                          controller.setThemeMode(selection.first),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _ThemePicker(
                    selected: settings.theme,
                    onChanged: controller.setTheme,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SettingPanel(title: '歌词显示', child: lyricsButton),
          ],
        );
      },
    );
  }
}

class _AboutSettingsBody extends StatelessWidget {
  const _AboutSettingsBody({
    required this.controller,
    required this.showMessage,
  });

  final SettingsController controller;
  final ValueChanged<String> showMessage;

  Future<void> _openProjectRepository(BuildContext context) async {
    final opened = await controller.openProjectRepository();
    if (!context.mounted || opened) return;
    showMessage('无法打开 GitHub 链接');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SettingPanel(
          title: '当前版本',
          child: Row(
            children: [
              Icon(Icons.info_outline, color: themeMuted(context)),
              const SizedBox(width: 12),
              Expanded(
                child: SelectableText(
                  'v$appReleaseVersion',
                  style: TextStyle(
                    color: themeInk(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        SettingPanel(
          title: '源代码',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _openProjectRepository(context),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      FaIcon(
                        FontAwesomeIcons.github,
                        size: 22,
                        color: themeInk(context),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'https://github.com/sadpotato1006/music_downloader',
                          maxLines: 2,
                          softWrap: true,
                          overflow: TextOverflow.clip,
                          style: TextStyle(
                            color: themeAccent(context),
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            decoration: TextDecoration.underline,
                            decorationColor: themeAccent(context),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () async {
                  if (!await controller.openExternalUrl(appReleasePage)) {
                    showMessage('无法打开发布页');
                  }
                },
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('打开发布页'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        SettingPanel(
          title: '联系作者',
          child: Row(
            children: [
              Icon(Icons.mail_outline, color: themeMuted(context)),
              const SizedBox(width: 12),
              Expanded(
                child: SelectableText(
                  'zhangzzx06@gmail.com',
                  style: TextStyle(
                    color: themeInk(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Center(
          child: Text(
            '资源来源于网络，如有侵权请联系删除',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: themeMuted(context)),
          ),
        ),
      ],
    );
  }
}

class _SettingsOptionRow extends StatelessWidget {
  const _SettingsOptionRow({
    required this.label,
    required this.child,
    this.controlWidth = 280,
  });
  final String label;
  final Widget child;
  final double controlWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final title = Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.w600),
      );
      if (constraints.maxWidth >= 540) {
        return Row(
          children: [
            Expanded(child: title),
            SizedBox(width: controlWidth, child: child),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          title,
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: child),
        ],
      );
    },
  );
}

class _ThemePicker extends StatelessWidget {
  const _ThemePicker({required this.selected, required this.onChanged});

  final String selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final columns = constraints.maxWidth >= 600
          ? 6
          : constraints.maxWidth >= 280
          ? 3
          : 2;
      final width = (constraints.maxWidth - (columns - 1) * 10) / columns;
      final selectedId = normalizeAppTheme(selected);
      final brightness = Theme.of(context).brightness;
      return Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final palette in themePalettes)
            Builder(
              builder: (context) {
                final primary = palette.primaryFor(brightness);
                final background = palette.backgroundFor(brightness);
                final surface = palette.surfaceFor(brightness);
                final tint = palette.tintFor(brightness);
                return SizedBox(
                  width: width,
                  child: Semantics(
                    button: true,
                    selected: selectedId == palette.id,
                    label: '${palette.name}主题',
                    excludeSemantics: true,
                    child: Material(
                      color: background,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: selectedId == palette.id
                              ? primary
                              : themeLine(context),
                          width: selectedId == palette.id ? 2 : 1,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: ValueKey('theme-${palette.id}'),
                        onTap: () => onChanged(palette.id),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                height: 24,
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: surface,
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                        child: Padding(
                                          padding: const EdgeInsets.all(6),
                                          child: Align(
                                            alignment: Alignment.centerLeft,
                                            child: Container(
                                              width: 18,
                                              height: 4,
                                              color: tint,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      width: 22,
                                      height: 22,
                                      decoration: BoxDecoration(
                                        color: primary,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    palette.name,
                                    style: TextStyle(
                                      color: primary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (selectedId == palette.id) ...[
                                    const SizedBox(width: 4),
                                    Icon(
                                      Icons.check_circle,
                                      size: 15,
                                      color: primary,
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      );
    },
  );
}

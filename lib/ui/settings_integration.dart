part of '../main.dart';

/// Composition boundary: SettingsView only receives preferences and widgets.
/// Cross-feature actions are assembled here instead of inside the settings UI.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) => SettingsView(
    controller: controller.preferences,
    showMessage: controller.showMessage,
    openDiagnostics: (context) => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const DiagnosticsPage())),
    libraryTools: SelectedBuilder(
      listenable: controller,
      select: () => controller.libraryToolsViewState,
      builder: (context, _) => _SettingsLibraryTools(controller: controller),
    ),
    platformSettings: Platform.isLinux
        ? const LinuxDesktopSettings(active: true)
        : null,
    updatePanel: controller.updates == null
        ? null
        : _SoftwareUpdatePanel(controller: controller),
    updateSummary: controller.updates == null
        ? null
        : AnimatedBuilder(
            animation: controller.updates!,
            builder: (context, _) {
              final updates = controller.updates!;
              final hasNew =
                  updates.release != null ||
                  updates.status == AppUpdateStatus.ready;
              return Text(
                hasNew ? '发现新版本' : 'v$appReleaseVersion',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: hasNew ? FontWeight.w700 : FontWeight.normal,
                  color: hasNew ? themeAccent(context) : themeMuted(context),
                ),
              );
            },
          ),
    lyricsButton: AnimatedBuilder(
      animation: controller.preferences,
      builder: (context, _) => LyricsSettingsButton(
        controller: controller.preferences,
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          useSafeArea: true,
          isScrollControlled: true,
          backgroundColor: themeSurface(context),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          ),
          builder: (_) =>
              LyricsSettingsSheet(controller: controller.preferences),
        ),
      ),
    ),
    syncEntry: SelectedBuilder(
      listenable: controller,
      select: () =>
          (controller.settings?.cloudFolderName, controller.isCloudSyncing),
      builder: (context, _) {
        final folder = controller.settings?.cloudFolderName ?? '';
        final status = controller.isCloudSyncing
            ? '正在同步…'
            : folder.isEmpty
            ? '未连接'
            : folder;
        return ListTile(
          key: const ValueKey('settings-entry-sync'),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          leading: Icon(Icons.cloud_sync_outlined, color: themeAccent(context)),
          title: const Text(
            '北科云盘同步',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: themeMuted(context)),
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right, color: themeMuted(context)),
            ],
          ),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => CloudSyncPage(controller: controller),
            ),
          ),
        );
      },
    ),
  );
}

class _SettingsLibraryTools extends StatelessWidget {
  const _SettingsLibraryTools({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      _DirectoryScanButton(
        controller: controller,
        onPressed: controller.scanCurrentDownloadDirectory,
      ),
      const SizedBox(height: 10),
      _AlbumMatchButton(
        controller: controller,
        onPressed: () => _matchMissingAlbums(context),
        onReview: () => _showPendingAlbumMatchesSheet(context, controller),
      ),
    ],
  );

  Future<void> _matchMissingAlbums(BuildContext context) async {
    final count = controller.eligibleAlbumMatchCount;
    if (count >= 20) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('开始批量匹配专辑？'),
          content: Text(
            '将处理 $count 首歌曲。元数据服务需要限速访问，可能持续数分钟；'
            '每首歌曲默认选择得分最高的专辑并写入，过程中可以停止。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('开始匹配'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    await controller.matchMissingDownloadedAlbums();
  }
}

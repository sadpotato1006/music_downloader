part of '../main.dart';

class CloudSyncPage extends StatefulWidget {
  const CloudSyncPage({super.key, required this.controller});
  final AppController controller;

  @override
  State<CloudSyncPage> createState() => _CloudSyncPageState();
}

class _CloudSyncPageState extends State<CloudSyncPage> {
  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    unawaited(controller.refreshCloudDeletionPolicy());
  }

  Future<void> _login() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _CloudLoginPage(controller: controller),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _chooseFolder() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _CloudFolderPicker(controller: controller),
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final settings = controller.settings!;
      return Scaffold(
        appBar: AppBar(
          title: const Text(
            '北科云盘歌曲同步(仅限USTBer)',
            style: TextStyle(fontSize: 16),
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            SettingsSaveNotice(controller: controller.preferences),
            if (!controller.cloudConnected)
              FilledButton.icon(
                onPressed: _login,
                icon: const Icon(Icons.qr_code_2),
                label: const Text('扫码登录北科云盘'),
              )
            else ...[
              ListTile(
                leading: Icon(Icons.check_circle, color: themeAccent(context)),
                title: const Text('已连接北科云盘'),
                trailing: TextButton(
                  onPressed:
                      controller.isCloudSyncing ||
                          controller.isCloudPolicyLoading
                      ? null
                      : () => runSettingsAction(controller.disconnectCloud),
                  child: const Text('退出登录'),
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed:
                    controller.isCloudSyncing || controller.isCloudPolicyLoading
                    ? null
                    : _chooseFolder,
                icon: const Icon(Icons.folder_open),
                label: Text(
                  settings.cloudFolderId.isEmpty
                      ? '选择云盘文件夹'
                      : '当前文件夹：${settings.cloudFolderName}',
                ),
              ),
              TextButton(
                onPressed:
                    controller.isCloudSyncing || controller.isCloudPolicyLoading
                    ? null
                    : _login,
                child: const Text('重新扫码登录'),
              ),
              if (settings.cloudFolderId.isNotEmpty) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('打开青听时自动同步'),
                  value: settings.cloudSyncEnabled,
                  onChanged: controller.isCloudPolicyLoading
                      ? null
                      : (value) => runSettingsAction(
                          () => controller.setCloudSyncEnabled(value),
                        ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('此云盘文件夹的同步删除'),
                  value: controller.cloudDeletionPolicyEnabled ?? false,
                  onChanged:
                      controller.isCloudSyncing ||
                          controller.isCloudPolicyLoading ||
                          controller.cloudDeletionPolicyEnabled == null
                      ? null
                      : controller.setCloudSyncDeletionsEnabled,
                ),
                FilledButton.icon(
                  onPressed:
                      controller.isCloudSyncing ||
                          controller.isCloudPolicyLoading
                      ? null
                      : () => controller.syncCloud(),
                  icon: const Icon(Icons.sync),
                  label: Text(controller.isCloudSyncing ? '同步中…' : '立即同步'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed:
                      controller.isCloudSyncing ||
                          controller.isCloudPolicyLoading
                      ? null
                      : () => controller.syncCloud(preferLocalOrder: true),
                  icon: const Icon(Icons.sort),
                  label: const Text('以本机下载顺序为准'),
                ),
              ],
            ],
            if (controller.isCloudSyncing)
              _CloudSyncProgress(controller: controller),
            if (controller.cloudSyncFailures.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(
                '失败歌曲：${controller.cloudSyncFailures.length} 首',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed:
                    controller.isCloudSyncing || controller.isCloudPolicyLoading
                    ? null
                    : controller.retryFailedCloudSongs,
                icon: const Icon(Icons.refresh),
                label: const Text('一键重试失败歌曲'),
              ),
              for (final failure in controller.cloudSyncFailures)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    failure.path,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text('${failure.stage.label}：${failure.message}'),
                ),
            ],
            if (controller.cloudSyncError != null) ...[
              const SizedBox(height: 16),
              Text(
                controller.cloudSyncError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (controller.cloudSyncNotice != null) ...[
              const SizedBox(height: 16),
              Text(controller.cloudSyncNotice!),
            ],
            if (controller.lastCloudSyncAt != null) ...[
              const SizedBox(height: 16),
              Text('上次同步：${controller.lastCloudSyncAt!.toLocal()}'),
            ],
          ],
        ),
      );
    },
  );
}

class _CloudSyncProgress extends StatelessWidget {
  const _CloudSyncProgress({required this.controller});

  final AppController controller;

  @override
  Widget build(
    BuildContext context,
  ) => ValueListenableBuilder<CloudSyncProgress?>(
    valueListenable: controller.cloudSyncProgressListenable,
    builder: (context, progress, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 16),
        LinearProgressIndicator(
          value: progress == null || progress.total <= 0
              ? null
              : (progress.completed / progress.total).clamp(0.0, 1.0),
        ),
        if (progress != null) ...[
          const SizedBox(height: 8),
          Text(
            progress.stage.label,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          Text(
            '已处理 ${progress.completed}/${progress.total} · '
            '上传 ${progress.uploaded} · 下载 ${progress.downloaded} · 失败 ${progress.failed}',
          ),
          if (progress.transfers.isEmpty && progress.current.isNotEmpty)
            Text(
              progress.current,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          for (final transfer in progress.transfers) ...[
            const SizedBox(height: 12),
            Text(
              '${transfer.stage.label}：${transfer.path}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: transfer.fraction),
            const SizedBox(height: 4),
            Text(
              '${transfer.fraction == null ? '准备传输' : '${(transfer.fraction! * 100).round()}%'} · '
              '${_cloudBytes(transfer.bytes)} / ${transfer.totalBytes <= 0 ? '未知' : _cloudBytes(transfer.totalBytes)} · '
              '${_cloudBytes(transfer.bytesPerSecond)}/s',
            ),
          ],
        ],
      ],
    ),
  );
}

String _cloudBytes(num bytes) {
  if (bytes < 1024) return '${bytes.round()} B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
}

class _CloudLoginPage extends StatefulWidget {
  const _CloudLoginPage({required this.controller});
  final AppController controller;

  @override
  State<_CloudLoginPage> createState() => _CloudLoginPageState();
}

class _CloudLoginPageState extends State<_CloudLoginPage> {
  int _loginGeneration = 0;
  Uri? _activeUrl;
  Object? _loadError;
  String? _handledCallbackUrl;
  bool _finishing = false;
  String? _error;
  double _webProgress = 0;
  bool _useDesktopUserAgent = false;

  @override
  void initState() {
    super.initState();
    _startLogin();
  }

  void _retry() {
    setState(_startLogin);
  }

  void _toggleUserAgentMode() {
    setState(() {
      _useDesktopUserAgent = !_useDesktopUserAgent;
      _startLogin();
    });
  }

  void _startLogin() {
    final generation = ++_loginGeneration;
    _activeUrl = null;
    _loadError = null;
    _handledCallbackUrl = null;
    _error = null;
    _finishing = false;
    _webProgress = 0;
    unawaited(_prepareLogin(generation));
  }

  Future<void> _prepareLogin(int generation) async {
    try {
      if (Platform.isAndroid) {
        try {
          await CookieManager.instance().deleteAllCookies();
        } catch (error) {
          AppLog.instance.warning(
            'cloud_login',
            '清理云盘登录 Cookie 失败',
            detail: error,
          );
        }
      }
      if (!mounted || generation != _loginGeneration) return;
      final url = await widget.controller.beginCloudLogin();
      if (!mounted || generation != _loginGeneration) return;
      if (Platform.isLinux) {
        setState(() => _activeUrl = url);
        unawaited(_loginOnLinux(url, generation));
      } else {
        setState(() => _activeUrl = url);
      }
    } catch (error) {
      if (mounted && generation == _loginGeneration) {
        setState(() => _loadError = error);
      }
    }
  }

  Future<void> _loginOnLinux(Uri url, int generation) async {
    try {
      final callback = await LinuxDesktopService.login(
        url,
        Uri.parse(AnyShareAuth.callbackUrl),
      );
      if (!mounted || generation != _loginGeneration) return;
      if (callback == null) {
        setState(() => _error = '扫码登录已取消，可点击重试重新打开。');
      } else {
        await _finish(callback);
      }
    } catch (error) {
      if (mounted && generation == _loginGeneration) {
        setState(() => _error = '无法完成扫码登录：$error');
      }
    }
  }

  @override
  void dispose() {
    _loginGeneration += 1;
    if (Platform.isLinux) unawaited(LinuxDesktopService.cancelLogin());
    super.dispose();
  }

  void _logNavigation(String event, Uri? uri, {Object? detail}) {
    final target = uri == null ? '(null)' : sanitizeCloudLoginUrlForLog(uri);
    final suffix = detail == null ? '' : ' $detail';
    AppLog.instance.info('cloud_login', event, detail: '$target$suffix');
  }

  Future<void> _finish(Uri uri) async {
    final raw = uri.toString();
    if (_finishing || _handledCallbackUrl == raw) return;
    _finishing = true;
    _handledCallbackUrl = raw;
    if (mounted) setState(() {});
    _logNavigation('命中授权回调', uri);
    try {
      await widget.controller.finishCloudLogin(uri);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      AppLog.instance.warning(
        'cloud_login',
        '完成云盘登录失败',
        detail: error,
      );
      if (mounted) setState(() => _error = '$error');
      _finishing = false;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('扫码登录'),
      actions: [
        if (Platform.isAndroid)
          IconButton(
            tooltip: _useDesktopUserAgent ? '切换为手机版页面' : '切换为桌面版页面',
            icon: Icon(
              _useDesktopUserAgent ? Icons.smartphone : Icons.desktop_windows,
            ),
            onPressed: _finishing ? null : _toggleUserAgentMode,
          ),
        if (!Platform.isLinux)
          IconButton(
            tooltip: '清除会话并重试',
            icon: const Icon(Icons.refresh),
            onPressed: _finishing ? null : _retry,
          ),
      ],
    ),
    body: _buildBody(context),
  );

  Widget _buildBody(BuildContext context) {
    if (_loadError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('无法打开云盘登录页：$_loadError'),
              const SizedBox(height: 16),
              FilledButton(onPressed: _retry, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    final url = _activeUrl;
    if (url == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (Platform.isLinux) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.qr_code_2, size: 64),
              const SizedBox(height: 16),
              Text(
                _finishing ? '正在保存云盘授权…' : '请在青听的扫码登录窗口中点击“个人用户登录”，再用微信扫码。',
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                const SizedBox(height: 16),
                FilledButton(onPressed: _retry, child: const Text('重试')),
              ] else ...[
                const SizedBox(height: 16),
                const CircularProgressIndicator(),
              ],
            ],
          ),
        ),
      );
    }
    final isAndroid = Platform.isAndroid;
    final useDesktopUa = isAndroid && _useDesktopUserAgent;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            _finishing
                ? '正在保存云盘授权…'
                : isAndroid
                ? '点击“个人用户登录”，使用短信验证码、账号密码或微信完成北科云盘授权。'
                : '点击“个人用户登录”，再用微信扫描二维码完成北科云盘授权。',
          ),
        ),
        if (_webProgress < 1 && !_finishing)
          LinearProgressIndicator(value: _webProgress),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _retry, child: const Text('重试')),
              ],
            ),
          ),
        Expanded(
          child: Stack(
            children: [
              KeyedSubtree(
                key: ValueKey('$_loginGeneration:$url'),
                child: InAppWebView(
                  initialUrlRequest: URLRequest(url: WebUri(url.toString())),
                  initialSettings: InAppWebViewSettings(
                    // Android 禁用 shouldOverrideUrlLoading 异步拦截重放，
                    // 避免破坏北科 SSO 登录后的 POST 表单和 302 跳转。
                    useShouldOverrideUrlLoading: !isAndroid,
                    javaScriptCanOpenWindowsAutomatically: true,
                    supportMultipleWindows: false,
                    domStorageEnabled: true,
                    databaseEnabled: true,
                    thirdPartyCookiesEnabled: true,
                    useWideViewPort: true,
                    loadWithOverviewMode: true,
                    supportZoom: true,
                    builtInZoomControls: true,
                    displayZoomControls: false,
                    mixedContentMode:
                        MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
                    userAgent: useDesktopUa ? cloudLoginDesktopUserAgent : '',
                    preferredContentMode: useDesktopUa
                        ? UserPreferredContentMode.DESKTOP
                        : UserPreferredContentMode.RECOMMENDED,
                  ),
                  onProgressChanged: (webController, progress) {
                    if (mounted) {
                      setState(() => _webProgress = progress / 100);
                    }
                  },
                  onCreateWindow: (webController, createWindowAction) async {
                    final next = createWindowAction.request.url;
                    final nextUri = next == null
                        ? null
                        : Uri.tryParse(next.toString());
                    if (nextUri != null) {
                      if (isCloudLoginCallbackUri(nextUri)) {
                        unawaited(_finish(nextUri));
                      } else {
                        _logNavigation('页面请求新窗口', nextUri);
                        await webController.loadUrl(
                          urlRequest: createWindowAction.request,
                        );
                      }
                    }
                    return false;
                  },
                  shouldOverrideUrlLoading: isAndroid
                      ? null
                      : (webController, action) async {
                          final next = action.request.url;
                          final nextUri = next == null
                              ? null
                              : Uri.tryParse(next.toString());
                          if (isCloudLoginCallbackUri(nextUri)) {
                            unawaited(_finish(nextUri!));
                            return NavigationActionPolicy.CANCEL;
                          }
                          return NavigationActionPolicy.ALLOW;
                        },
                  onLoadStart: (webController, next) {
                    final nextUri = next == null
                        ? null
                        : Uri.tryParse(next.toString());
                    if (isCloudLoginCallbackUri(nextUri)) {
                      unawaited(webController.stopLoading());
                      unawaited(_finish(nextUri!));
                      return;
                    }
                    _logNavigation('开始加载', nextUri);
                  },
                  onLoadStop: (webController, next) {
                    final nextUri = next == null
                        ? null
                        : Uri.tryParse(next.toString());
                    _logNavigation('加载完成', nextUri);
                  },
                  onUpdateVisitedHistory: (webController, next, isReload) {
                    final nextUri = next == null
                        ? null
                        : Uri.tryParse(next.toString());
                    if (isCloudLoginCallbackUri(nextUri)) {
                      unawaited(webController.stopLoading());
                      unawaited(_finish(nextUri!));
                    }
                  },
                  onReceivedError: (webController, request, error) {
                    final nextUri = Uri.tryParse(request.url.toString());
                    if (isCloudLoginCallbackUri(nextUri)) {
                      unawaited(_finish(nextUri!));
                      return;
                    }
                    if (request.isForMainFrame == true) {
                      _logNavigation(
                        '加载失败',
                        nextUri,
                        detail: 'type=${error.type}',
                      );
                      if (mounted) {
                        setState(() {
                          _error = '页面加载失败（${error.type}）：${error.description}';
                        });
                      }
                    }
                  },
                  onReceivedHttpError: (webController, request, response) {
                    final status = response.statusCode ?? 0;
                    if (request.isForMainFrame == true && status >= 400) {
                      final nextUri = Uri.tryParse(request.url.toString());
                      _logNavigation(
                        'HTTP 错误',
                        nextUri,
                        detail: 'status=$status',
                      );
                      if (mounted) {
                        setState(() {
                          _error = '服务器返回错误（HTTP $status）';
                        });
                      }
                    }
                  },
                  onReceivedServerTrustAuthRequest:
                      (webController, challenge) async {
                        AppLog.instance.warning(
                          'cloud_login',
                          '安全证书校验失败',
                          detail: challenge.protectionSpace.host,
                        );
                        if (mounted) {
                          setState(() => _error = '安全证书校验失败，已阻止不安全的连接');
                        }
                        return ServerTrustAuthResponse(
                          action: ServerTrustAuthResponseAction.CANCEL,
                        );
                      },
                ),
              ),
              if (_finishing)
                Positioned.fill(
                  child: ColoredBox(
                    color: Theme.of(context).colorScheme.surface,
                    child: const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 16),
                          Text('正在保存云盘授权…'),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CloudFolderPicker extends StatefulWidget {
  const _CloudFolderPicker({required this.controller});
  final AppController controller;

  @override
  State<_CloudFolderPicker> createState() => _CloudFolderPickerState();
}

class _CloudFolderPickerState extends State<_CloudFolderPicker> {
  final List<AnyShareFolder> _path = [];
  List<AnyShareFolder> _folders = [];
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = _path.isEmpty
          ? await widget.controller.cloudRootFolders()
          : (await widget.controller.cloudFolderChildren(
              _path.last.id,
            )).folders;
      if (mounted) setState(() => _folders = items);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _select() async {
    if (_path.isEmpty || _saving) return;
    setState(() => _saving = true);
    try {
      await widget.controller.selectCloudFolder(_path.last);
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_path.isEmpty ? '选择云盘文件夹' : _path.last.name),
      actions: [
        if (_path.isNotEmpty)
          TextButton(
            onPressed: _saving ? null : _select,
            child: const Text('选定此文件夹'),
          ),
      ],
    ),
    body: Column(
      children: [
        if (_path.isNotEmpty)
          ListTile(
            leading: const Icon(Icons.arrow_upward),
            title: const Text('返回上一级'),
            onTap: () {
              _path.removeLast();
              unawaited(_load());
            },
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (_loading) const LinearProgressIndicator(),
        Expanded(
          child: ListView.builder(
            itemCount: _folders.length,
            itemBuilder: (context, index) {
              final folder = _folders[index];
              return ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(folder.name),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  _path.add(folder);
                  unawaited(_load());
                },
              );
            },
          ),
        ),
      ],
    ),
  );
}

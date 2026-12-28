import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';

import 'backup_config.dart';
import 'backup_manifest.dart';
import 'backup_remote.dart';
import 'backup_service.dart';

/// 设置页「数据备份」子面板：WebDAV / S3 配置、连通性测试、手动备份与恢复。
class BackupSettingsPanel extends StatefulWidget {
  const BackupSettingsPanel({
    super.key,
    required this.service,
    required this.configRepository,
    this.onRestored,
  });

  final BackupService service;
  final BackupConfigRepository configRepository;

  /// 恢复完成后通知外层刷新主题、偏好、阅读标记与创作草稿统计。
  final void Function(RestoreResult result)? onRestored;

  @override
  State<BackupSettingsPanel> createState() => _BackupSettingsPanelState();
}

class _BackupSettingsPanelState extends State<BackupSettingsPanel> {
  final _webdavUrlCtrl = TextEditingController();
  final _webdavUserCtrl = TextEditingController();
  final _webdavPassCtrl = TextEditingController();
  final _webdavPathCtrl = TextEditingController();

  final _s3EndpointCtrl = TextEditingController();
  final _s3RegionCtrl = TextEditingController();
  final _s3BucketCtrl = TextEditingController();
  final _s3AccessKeyCtrl = TextEditingController();
  final _s3SecretKeyCtrl = TextEditingController();
  final _s3PrefixCtrl = TextEditingController();

  bool _loading = true;
  bool _dirty = false;
  bool _saving = false;
  bool _testing = false;
  bool _running = false;
  String? _runningAction;
  bool _obscureWebdavPass = true;
  bool _obscureS3Secret = true;

  BackupConfig _config = const BackupConfig();
  BackupLastRecord? _lastRecord;
  LocalBackupSummary? _localSummary;
  BackupTaskProgress? _progress;
  BackupCancelToken? _cancelToken;
  String? _configStatusMessage;
  AkToastTone _configStatusTone = AkToastTone.info;
  String? _taskStatusMessage;
  AkToastTone _taskStatusTone = AkToastTone.info;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAll());
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _webdavUrlCtrl.dispose();
    _webdavUserCtrl.dispose();
    _webdavPassCtrl.dispose();
    _webdavPathCtrl.dispose();
    _s3EndpointCtrl.dispose();
    _s3RegionCtrl.dispose();
    _s3BucketCtrl.dispose();
    _s3AccessKeyCtrl.dispose();
    _s3SecretKeyCtrl.dispose();
    _s3PrefixCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    final config = await widget.configRepository.loadConfig();
    final record = await widget.configRepository.loadLastRecord();
    LocalBackupSummary? summary;
    try {
      summary = await widget.service.inspectLocalSummary();
    } catch (_) {
      summary = null;
    }
    if (!mounted) return;
    _applyConfigToControllers(config);
    setState(() {
      _config = config;
      _lastRecord = record;
      _localSummary = summary;
      _dirty = false;
      _loading = false;
    });
  }

  void _applyConfigToControllers(BackupConfig config) {
    _webdavUrlCtrl.text = config.webdav.baseUrl;
    _webdavUserCtrl.text = config.webdav.username;
    _webdavPassCtrl.text = config.webdav.password;
    _webdavPathCtrl.text = config.webdav.remotePath;

    _s3EndpointCtrl.text = config.s3.endpoint;
    _s3RegionCtrl.text = config.s3.region;
    _s3BucketCtrl.text = config.s3.bucket;
    _s3AccessKeyCtrl.text = config.s3.accessKeyId;
    _s3SecretKeyCtrl.text = config.s3.secretAccessKey;
    _s3PrefixCtrl.text = config.s3.prefix;
  }

  BackupConfig _collectConfig() => _config.copyWith(
    webdav: WebDavConfig(
      baseUrl: _webdavUrlCtrl.text,
      username: _webdavUserCtrl.text,
      password: _webdavPassCtrl.text,
      remotePath: _webdavPathCtrl.text,
    ),
    s3: S3Config(
      endpoint: _s3EndpointCtrl.text,
      region: _s3RegionCtrl.text,
      bucket: _s3BucketCtrl.text,
      accessKeyId: _s3AccessKeyCtrl.text,
      secretAccessKey: _s3SecretKeyCtrl.text,
      prefix: _s3PrefixCtrl.text,
      pathStyle: _config.s3.pathStyle,
    ),
  );

  void _markDirty() {
    if (!_dirty) {
      setState(() => _dirty = true);
    }
  }

  void _setConfigFeedback(
    String message, {
    AkToastTone tone = AkToastTone.info,
  }) {
    setState(() {
      _configStatusMessage = message;
      _configStatusTone = tone;
    });
  }

  void _setTaskFeedback(
    String message, {
    AkToastTone tone = AkToastTone.info,
  }) {
    setState(() {
      _taskStatusMessage = message;
      _taskStatusTone = tone;
    });
  }

  Future<bool> _saveConfig({bool showMessage = true}) async {
    if (_saving) return false;
    final next = _collectConfig();
    setState(() {
      _saving = true;
      _configStatusMessage = null;
    });
    try {
      await widget.configRepository.saveConfig(next);
      if (!mounted) return false;
      setState(() {
        _config = next;
        _dirty = false;
        _saving = false;
      });
      if (showMessage) {
        _setConfigFeedback('备份配置已保存', tone: AkToastTone.success);
      }
      return true;
    } catch (error) {
      if (!mounted) return false;
      setState(() => _saving = false);
      _setConfigFeedback(
        _describeError(error, '保存配置失败，请稍后重试'),
        tone: AkToastTone.danger,
      );
      return false;
    }
  }

  String _describeError(Object error, String fallback) {
    if (error is BackupException) return error.message;
    return fallback;
  }

  Future<void> _testConnection() async {
    if (_testing || _running) return;
    final current = _collectConfig();
    final validation = current.validateActiveProvider();
    if (validation != null) {
      _setConfigFeedback(validation, tone: AkToastTone.warning);
      return;
    }
    setState(() {
      _testing = true;
      _configStatusMessage = '正在测试连接…';
      _configStatusTone = AkToastTone.info;
    });
    try {
      await widget.service.testConnection(current);
      if (!mounted) return;
      setState(() => _testing = false);
      _setConfigFeedback('连接成功，凭据与远端目标可正常访问', tone: AkToastTone.success);
    } catch (error) {
      if (!mounted) return;
      setState(() => _testing = false);
      _setConfigFeedback(
        _describeError(error, '连接测试失败，请检查网络与服务配置'),
        tone: AkToastTone.danger,
      );
    }
  }

  Future<void> _startBackup() async {
    if (_running || _testing) return;
    final current = _collectConfig();
    final validation = current.validateActiveProvider();
    if (validation != null) {
      _setTaskFeedback(validation, tone: AkToastTone.warning);
      return;
    }
    if (!current.scope.hasAny) {
      _setTaskFeedback('请至少勾选一项要备份的内容', tone: AkToastTone.warning);
      return;
    }
    if (_dirty) {
      final saved = await _saveConfig(showMessage: false);
      if (!saved) return;
    }

    final preflightToken = BackupCancelToken();
    setState(() {
      _running = true;
      _runningAction = 'backup';
      _cancelToken = preflightToken;
      _progress = const BackupTaskProgress(stage: '正在检查远端备份差异…');
      _taskStatusMessage = null;
    });
    BackupPreflightReport preflight;
    try {
      preflight = await widget.service.inspectBackupPlan(
        current,
        cancelToken: preflightToken,
      );
    } catch (error) {
      if (!mounted) return;
      final cancelled = error is BackupException && error.isCancelled;
      setState(() {
        _running = false;
        _runningAction = null;
        _cancelToken = null;
        _progress = null;
      });
      _setTaskFeedback(
        cancelled ? '备份已取消' : '检查远端备份失败：${_describeError(error, '请检查网络与服务配置')}',
        tone: cancelled ? AkToastTone.info : AkToastTone.danger,
      );
      return;
    }

    if (!mounted) return;
    if (preflight.hasWarnings) {
      setState(() {
        _running = false;
        _runningAction = null;
        _cancelToken = null;
        _progress = null;
      });
      final proceed = await _confirmBackupRiskDialog(preflight);
      if (proceed != true || !mounted) return;
    }

    final cancelToken = BackupCancelToken();
    setState(() {
      _running = true;
      _runningAction = 'backup';
      _cancelToken = cancelToken;
      _progress = const BackupTaskProgress(stage: '正在准备备份…');
      _taskStatusMessage = null;
    });
    try {
      final result = await widget.service.backup(
        current,
        cancelToken: cancelToken,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _progress = progress);
        },
      );
      final record = await widget.configRepository.loadLastRecord();
      final summary = await widget.service.inspectLocalSummary();
      if (!mounted) return;
      setState(() {
        _running = false;
        _runningAction = null;
        _cancelToken = null;
        _progress = null;
        _lastRecord = record;
        _localSummary = summary;
      });
      final summaryText = result.toSummaryText();
      _setTaskFeedback(
        summaryText == '备份完成' ? '备份完成' : '备份完成：$summaryText',
        tone: result.skippedCorruptedDrafts > 0
            ? AkToastTone.warning
            : AkToastTone.success,
      );
    } catch (error) {
      final record = await widget.configRepository.loadLastRecord();
      if (!mounted) return;
      final cancelled = error is BackupException && error.isCancelled;
      setState(() {
        _running = false;
        _runningAction = null;
        _cancelToken = null;
        _progress = null;
        _lastRecord = record;
      });
      _setTaskFeedback(
        cancelled ? '备份已取消' : '备份失败：${_describeError(error, '请稍后重试')}',
        tone: cancelled ? AkToastTone.info : AkToastTone.danger,
      );
    }
  }

  Future<bool?> _confirmBackupRiskDialog(BackupPreflightReport report) {
    final reasons = <String>[];
    if (report.remoteOnlyProjects.isNotEmpty) {
      final titles = report.remoteOnlyProjects
          .take(3)
          .map((e) => '「${e.title}」')
          .join('、');
      final more = report.remoteOnlyProjects.length > 3
          ? ' 等 ${report.remoteOnlyProjects.length} 篇'
          : '（共 ${report.remoteOnlyProjects.length} 篇）';
      reasons.add('远端存在本机没有的创作作品：$titles$more。继续备份会以本机作品列表替换远端索引。');
    }
    if (report.remoteHasMoreProgress) {
      reasons.add(
        '远端阅读进度多于本机（远端断点 ${report.remoteCheckpointCount} 条 / 已读 ${report.remoteCompletedCount} 篇；'
        '本机断点 ${report.localCheckpointCount} 条 / 已读 ${report.localCompletedCount} 篇）。',
      );
    }
    if (report.remoteHasMoreCollections) {
      reasons.add(
        '远端个人收藏与摘录多于本机（远端 ${report.remoteCollectionCount} 条；本机 ${report.localCollectionCount} 条）。',
      );
    }
    if (report.skippedCorruptedDrafts > 0) {
      reasons.add(
        '检测到本地有 ${report.skippedCorruptedDrafts} 篇草稿已损坏或无法解析，本次备份将跳过这些草稿。',
      );
    }
    return showAkDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final c = AkControlTheme.colorsOf(dialogContext);
        return AkDialog(
          title: '确认覆盖远端备份索引',
          subtitle: '检测到本机数据与远端快照存在差异，建议先执行一次「从远端恢复（智能合并）」再备份。',
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < reasons.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  Text(
                    '• ${reasons[i]}',
                    style: TextStyle(fontSize: AkTypography.sm, color: c.fg),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            AkButton(
              label: '取消',
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            AkButton(
              key: const ValueKey('backup-confirm-overwrite-remote'),
              label: '仍以本机覆盖远端',
              variant: AkButtonVariant.danger,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        );
      },
    );
  }

  Future<void> _startRestore() async {
    if (_running || _testing) return;
    final current = _collectConfig();
    final validation = current.validateActiveProvider();
    if (validation != null) {
      _setTaskFeedback(validation, tone: AkToastTone.warning);
      return;
    }
    if (!current.scope.hasAny) {
      _setTaskFeedback('请至少勾选一项要恢复的内容', tone: AkToastTone.warning);
      return;
    }
    if (_dirty) {
      final saved = await _saveConfig(showMessage: false);
      if (!saved) return;
    }

    final fetchToken = BackupCancelToken();
    setState(() {
      _running = true;
      _runningAction = 'restore';
      _cancelToken = fetchToken;
      _progress = const BackupTaskProgress(stage: '正在读取远端备份清单…');
      _taskStatusMessage = null;
    });

    BackupManifest? manifest;
    try {
      manifest = await widget.service.fetchRemoteManifest(
        current,
        cancelToken: fetchToken,
      );
    } catch (error) {
      if (!mounted) return;
      final cancelled = error is BackupException && error.isCancelled;
      setState(() {
        _running = false;
        _runningAction = null;
        _cancelToken = null;
        _progress = null;
      });
      _setTaskFeedback(
        cancelled
            ? '已取消读取远端清单'
            : '读取远端清单失败：${_describeError(error, '请检查网络与服务配置')}',
        tone: cancelled ? AkToastTone.info : AkToastTone.danger,
      );
      return;
    }

    if (!mounted) return;
    setState(() {
      _running = false;
      _runningAction = null;
      _cancelToken = null;
      _progress = null;
    });

    if (manifest == null) {
      _setTaskFeedback('远端尚未找到备份记录，请先执行一次备份', tone: AkToastTone.warning);
      return;
    }

    final mode = await _confirmRestoreDialog(manifest, current.scope);
    if (mode == null || !mounted) return;

    final restoreToken = BackupCancelToken();
    setState(() {
      _running = true;
      _runningAction = 'restore';
      _cancelToken = restoreToken;
      _progress = const BackupTaskProgress(stage: '正在准备恢复…');
      _taskStatusMessage = null;
    });

    try {
      final result = await widget.service.restore(
        current,
        mode: mode,
        prefetchedManifest: manifest,
        cancelToken: restoreToken,
        onProgress: (progress) {
          if (!mounted) return;
          setState(() => _progress = progress);
        },
      );
      final record = await widget.configRepository.loadLastRecord();
      final summary = await widget.service.inspectLocalSummary();
      if (!mounted) return;
      setState(() {
        _running = false;
        _runningAction = null;
        _cancelToken = null;
        _progress = null;
        _lastRecord = record;
        _localSummary = summary;
      });
      _setTaskFeedback(
        '恢复完成：${result.toSummaryText()}',
        tone: AkToastTone.success,
      );
      widget.onRestored?.call(result);
    } catch (error) {
      final record = await widget.configRepository.loadLastRecord();
      if (!mounted) return;
      final cancelled = error is BackupException && error.isCancelled;
      setState(() {
        _running = false;
        _runningAction = null;
        _cancelToken = null;
        _progress = null;
        _lastRecord = record;
      });
      _setTaskFeedback(
        cancelled ? '恢复已取消' : '恢复失败：${_describeError(error, '请稍后重试')}',
        tone: cancelled ? AkToastTone.info : AkToastTone.danger,
      );
    }
  }

  Future<BackupRestoreMode?> _confirmRestoreDialog(
    BackupManifest manifest,
    BackupScope scope,
  ) {
    var mode = BackupRestoreMode.merge;
    return showAkDialog<BackupRestoreMode>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final c = AkControlTheme.colorsOf(context);
          final timeStr = _formatLocalTime(manifest.updatedAt);
          final device = manifest.deviceName.isEmpty
              ? '未知设备'
              : manifest.deviceName;
          return AkDialog(
            title: '确认从远端恢复',
            subtitle: '远端快照时间：$timeStr（$device）',
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _infoLine(
                    c,
                    '阅读进度',
                    !scope.includeReadingProgress
                        ? '未勾选（跳过）'
                        : manifest.progress == null
                        ? '远端无记录'
                        : '断点 ${manifest.progress!.checkpointCount} 条，已读 ${manifest.progress!.completedCount} 篇',
                  ),
                  const SizedBox(height: 6),
                  _infoLine(
                    c,
                    '个人收藏',
                    !scope.includeCollections
                        ? '未勾选（跳过）'
                        : manifest.collections == null
                        ? '远端无记录'
                        : '章节 ${manifest.collections!.chapterCount}、人物 ${manifest.collections!.characterCount}、摘录 ${manifest.collections!.quoteCount} 条',
                  ),
                  const SizedBox(height: 6),
                  _infoLine(
                    c,
                    '创作作品',
                    !scope.includeCreations
                        ? '未勾选（跳过）'
                        : '${manifest.projects.length} 篇（约 ${_formatBytes(manifest.totalProjectBytes)}）',
                  ),
                  const SizedBox(height: 6),
                  _infoLine(
                    c,
                    '应用偏好',
                    !scope.includeSettings
                        ? '未勾选（跳过）'
                        : manifest.settings == null
                        ? '远端无记录'
                        : '将恢复主题、博士称呼、音量与编辑器偏好',
                  ),
                  const AkDivider(spacing: 12),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          '恢复策略',
                          style: TextStyle(
                            fontSize: AkTypography.sm,
                            color: c.fgMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      AkHelpTip(
                        title: '恢复策略',
                        message: mode == BackupRestoreMode.merge
                            ? '已读剧情、章节与人物收藏取并集，断点与摘录保留较新记录；同 ID 创作冲突时，保留较新版本并将旧版另存为新副本。'
                            : '注意：所选范围内的本地进度、收藏或创作作品将被远端快照完全替换，本地独有数据会被删除。',
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  AkSelect<BackupRestoreMode>(
                    key: const ValueKey('backup-restore-mode-select'),
                    value: mode,
                    expand: true,
                    mobileSheetTitle: '选择恢复策略',
                    items: const [
                      AkMenuEntry(
                        value: BackupRestoreMode.merge,
                        label: '智能合并（推荐）',
                      ),
                      AkMenuEntry(
                        value: BackupRestoreMode.overwrite,
                        label: '覆盖本地',
                      ),
                    ],
                    onChanged: (next) {
                      if (next != null) setDialogState(() => mode = next);
                    },
                  ),
                  if (mode == BackupRestoreMode.overwrite) ...[
                    const SizedBox(height: 8),
                    Text(
                      '注意：所选范围内的本地进度、收藏或创作作品将被远端快照完全替换，本地独有数据会被删除。',
                      style: TextStyle(
                        fontSize: AkTypography.sm,
                        color: c.danger,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              AkButton(
                label: '取消',
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
              AkButton(
                label: mode == BackupRestoreMode.overwrite ? '确认覆盖恢复' : '开始恢复',
                variant: mode == BackupRestoreMode.overwrite
                    ? AkButtonVariant.danger
                    : AkButtonVariant.primary,
                onPressed: () => Navigator.of(dialogContext).pop(mode),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _infoLine(AkSemantic c, String label, String value) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 72,
        child: Text(
          label,
          style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
        ),
      ),
      Expanded(
        child: Text(
          value,
          style: TextStyle(fontSize: AkTypography.sm, color: c.fg),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    if (_loading) {
      return const AkPanel(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Center(child: AkSpinner()),
        ),
      );
    }

    final busy = _running || _testing || _saving;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.configRepository.usingFallbackSecretStorage) ...[
          _noticeBanner(
            c,
            icon: Icons.shield_outlined,
            color: c.warning,
            text:
                '当前环境无法访问系统加密钥匙串，备份密钥仅在本次运行期间暂存于内存（不写入本地磁盘），重启应用后需重新输入。',
          ),
          const SizedBox(height: 12),
        ],
        // 1. 远程存储配置卡片
        AkPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      '远程存储服务',
                      style: TextStyle(
                        fontSize: AkTypography.md,
                        fontWeight: FontWeight.w600,
                        color: c.fg,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  const AkHelpTip(
                    title: '远程存储服务',
                    message: '支持 WebDAV 与 S3 兼容对象存储，两套配置独立保存；密钥优先托管至系统安全存储。',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              AkSelect<BackupProviderType>(
                key: const ValueKey('backup-provider-segment'),
                value: _config.activeProvider,
                expand: true,
                mobileSheetTitle: '选择远程存储服务',
                items: const [
                  AkMenuEntry(
                    value: BackupProviderType.webdav,
                    label: 'WebDAV',
                  ),
                  AkMenuEntry(
                    value: BackupProviderType.s3,
                    label: 'S3 兼容存储',
                  ),
                ],
                onChanged: busy
                    ? null
                    : (provider) {
                        if (provider == null) return;
                        setState(() {
                          _config = _config.copyWith(activeProvider: provider);
                          _dirty = true;
                          _configStatusMessage = null;
                        });
                      },
              ),
              const SizedBox(height: 14),
              if (_config.activeProvider == BackupProviderType.webdav)
                ..._webdavFields(busy)
              else
                ..._s3Fields(busy),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  AkButton(
                    key: const ValueKey('backup-save-config'),
                    label: _dirty ? '保存配置' : '配置已保存',
                    icon: Icons.save_outlined,
                    variant: _dirty
                        ? AkButtonVariant.primary
                        : AkButtonVariant.standard,
                    loading: _saving,
                    onPressed: busy ? null : () => _saveConfig(),
                  ),
                  AkButton(
                    key: const ValueKey('backup-test-connection'),
                    label: '测试连接',
                    icon: Icons.wifi_tethering,
                    loading: _testing,
                    onPressed: busy ? null : _testConnection,
                  ),
                ],
              ),
              if (_configStatusMessage != null) ...[
                const SizedBox(height: 12),
                _toneBanner(
                  c,
                  tone: _configStatusTone,
                  text: _configStatusMessage!,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        // 2. 备份内容范围卡片
        AkPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '备份范围',
                style: TextStyle(
                  fontSize: AkTypography.md,
                  fontWeight: FontWeight.w600,
                  color: c.fg,
                ),
              ),
              const SizedBox(height: 8),
              AkListItem.switchTile(
                key: const ValueKey('backup-scope-progress'),
                padding: EdgeInsets.zero,
                title: '阅读进度',
                subtitle: _localSummary == null
                    ? '观看断点与已读完剧情列表'
                    : '当前本地：断点 ${_localSummary!.checkpointCount} 条，已读 ${_localSummary!.completedCount} 篇',
                value: _config.scope.includeReadingProgress,
                onChanged: busy
                    ? null
                    : (value) => setState(() {
                        _config = _config.copyWith(
                          scope: _config.scope.copyWith(
                            includeReadingProgress: value,
                          ),
                        );
                        _dirty = true;
                      }),
              ),
              const AkDivider(spacing: 6),
              AkListItem.switchTile(
                key: const ValueKey('backup-scope-collections'),
                padding: EdgeInsets.zero,
                title: '个人收藏与台词摘录',
                subtitle: _localSummary == null
                    ? '收藏章节、收藏人物、名台词书签与个人批注'
                    : '当前本地：章节 ${_localSummary!.favoriteChapterCount}、人物 ${_localSummary!.favoriteCharacterCount}、摘录 ${_localSummary!.quoteCount} 条',
                value: _config.scope.includeCollections,
                onChanged: busy
                    ? null
                    : (value) => setState(() {
                        _config = _config.copyWith(
                          scope: _config.scope.copyWith(
                            includeCollections: value,
                          ),
                        );
                        _dirty = true;
                      }),
              ),
              const AkDivider(spacing: 6),
              AkListItem.switchTile(
                key: const ValueKey('backup-scope-creations'),
                padding: EdgeInsets.zero,
                title: '创作作品',
                subtitle: _localSummary == null
                    ? '本地草稿结构、编辑定位与随稿素材（按内容去重增量上传）'
                    : '当前本地：${_localSummary!.projectCount} 篇作品'
                          '${_localSummary!.projectBytes == null ? '' : '（约 ${_formatBytes(_localSummary!.projectBytes!)}）'}',
                value: _config.scope.includeCreations,
                onChanged: busy
                    ? null
                    : (value) => setState(() {
                        _config = _config.copyWith(
                          scope: _config.scope.copyWith(
                            includeCreations: value,
                          ),
                        );
                        _dirty = true;
                      }),
              ),
              const AkDivider(spacing: 6),
              AkListItem.switchTile(
                key: const ValueKey('backup-scope-settings'),
                padding: EdgeInsets.zero,
                title: '应用偏好（可选）',
                subtitle: '主题、博士称呼、音量、播放速度与创作编辑器偏好设置',
                value: _config.scope.includeSettings,
                onChanged: busy
                    ? null
                    : (value) => setState(() {
                        _config = _config.copyWith(
                          scope: _config.scope.copyWith(includeSettings: value),
                        );
                        _dirty = true;
                      }),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // 3. 手动备份与恢复操作卡片
        AkPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      '手动备份与恢复',
                      style: TextStyle(
                        fontSize: AkTypography.md,
                        fontWeight: FontWeight.w600,
                        color: c.fg,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  const AkHelpTip(
                    title: '手动备份与恢复',
                    message: '上传时自动跳过远端已存在的素材数据块；恢复默认采用智能合并，不会直接抹除本地独有作品。',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  AkButton(
                    key: const ValueKey('backup-upload-now'),
                    label: '立即备份到远端',
                    icon: Icons.cloud_upload_outlined,
                    variant: AkButtonVariant.primary,
                    loading: _running && _runningAction == 'backup',
                    onPressed: busy ? null : _startBackup,
                  ),
                  AkButton(
                    key: const ValueKey('backup-restore-now'),
                    label: '从远端恢复',
                    icon: Icons.cloud_download_outlined,
                    loading: _running && _runningAction == 'restore',
                    onPressed: busy ? null : _startRestore,
                  ),
                  if (_running)
                    AkButton(
                      key: const ValueKey('backup-cancel-task'),
                      label: '取消',
                      variant: AkButtonVariant.danger,
                      onPressed: () => _cancelToken?.cancel(),
                    ),
                ],
              ),
              if (_progress != null) ...[
                const SizedBox(height: 12),
                Text(
                  _progress!.stage,
                  style: TextStyle(fontSize: AkTypography.sm, color: c.fg),
                ),
                const SizedBox(height: 6),
                AkProgress(value: _progress!.fraction),
              ],
              if (_taskStatusMessage != null) ...[
                const SizedBox(height: 12),
                _toneBanner(
                  c,
                  tone: _taskStatusTone,
                  text: _taskStatusMessage!,
                ),
              ],
              if (_lastRecord != null) ...[
                const AkDivider(spacing: 12),
                Text(
                  '最近记录：${_lastRecord!.action == 'backup' ? '备份' : '恢复'}'
                  '（${_lastRecord!.provider == BackupProviderType.webdav ? 'WebDAV' : 'S3'} · '
                  '${_formatLocalTime(_lastRecord!.at)}）'
                  '${_lastRecord!.success ? '成功' : '失败'}',
                  style: TextStyle(
                    fontSize: AkTypography.sm,
                    color: _lastRecord!.success ? c.fgMuted : c.danger,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _lastRecord!.summary,
                  style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _webdavFields(bool disabled) => [
    AkInput(
      key: const ValueKey('webdav-url-input'),
      controller: _webdavUrlCtrl,
      labelText: '服务器地址',
      hintText: 'https://dav.jianguoyun.com/dav/',
      enabled: !disabled,
      onChanged: (_) => _markDirty(),
    ),
    const SizedBox(height: 10),
    AkInput(
      key: const ValueKey('webdav-username-input'),
      controller: _webdavUserCtrl,
      labelText: '用户名',
      hintText: '账号邮箱或用户名',
      enabled: !disabled,
      onChanged: (_) => _markDirty(),
    ),
    const SizedBox(height: 10),
    AkInput(
      key: const ValueKey('webdav-password-input'),
      controller: _webdavPassCtrl,
      labelText: '密码 / 应用专用密码',
      hintText: '建议使用服务商提供的应用专用密码',
      obscureText: _obscureWebdavPass,
      enabled: !disabled,
      onChanged: (_) => _markDirty(),
      suffix: AkIconButton(
        tooltip: _obscureWebdavPass ? '显示密码' : '隐藏密码',
        size: AkControlSize.xs,
        icon: _obscureWebdavPass
            ? Icons.visibility_outlined
            : Icons.visibility_off_outlined,
        onPressed: () =>
            setState(() => _obscureWebdavPass = !_obscureWebdavPass),
      ),
    ),
    const SizedBox(height: 10),
    AkInput(
      key: const ValueKey('webdav-path-input'),
      controller: _webdavPathCtrl,
      labelText: '远端目录路径',
      hintText: '/ArkArchive',
      enabled: !disabled,
      onChanged: (_) => _markDirty(),
    ),
  ];

  List<Widget> _s3Fields(bool disabled) => [
    AkInput(
      key: const ValueKey('s3-endpoint-input'),
      controller: _s3EndpointCtrl,
      labelText: 'Endpoint',
      hintText: 'https://<account>.r2.cloudflarestorage.com',
      enabled: !disabled,
      onChanged: (_) => _markDirty(),
    ),
    const SizedBox(height: 10),
    Row(
      children: [
        Expanded(
          child: AkInput(
            key: const ValueKey('s3-region-input'),
            controller: _s3RegionCtrl,
            labelText: 'Region',
            hintText: 'auto / us-east-1',
            enabled: !disabled,
            onChanged: (_) => _markDirty(),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: AkInput(
            key: const ValueKey('s3-bucket-input'),
            controller: _s3BucketCtrl,
            labelText: 'Bucket',
            hintText: 'my-arkarchive-backup',
            enabled: !disabled,
            onChanged: (_) => _markDirty(),
          ),
        ),
      ],
    ),
    const SizedBox(height: 10),
    AkInput(
      key: const ValueKey('s3-access-key-input'),
      controller: _s3AccessKeyCtrl,
      labelText: 'Access Key ID',
      enabled: !disabled,
      onChanged: (_) => _markDirty(),
    ),
    const SizedBox(height: 10),
    AkInput(
      key: const ValueKey('s3-secret-key-input'),
      controller: _s3SecretKeyCtrl,
      labelText: 'Secret Access Key',
      obscureText: _obscureS3Secret,
      enabled: !disabled,
      onChanged: (_) => _markDirty(),
      suffix: AkIconButton(
        tooltip: _obscureS3Secret ? '显示密钥' : '隐藏密钥',
        size: AkControlSize.xs,
        icon: _obscureS3Secret
            ? Icons.visibility_outlined
            : Icons.visibility_off_outlined,
        onPressed: () => setState(() => _obscureS3Secret = !_obscureS3Secret),
      ),
    ),
    const SizedBox(height: 10),
    AkInput(
      key: const ValueKey('s3-prefix-input'),
      controller: _s3PrefixCtrl,
      labelText: '对象前缀（Prefix）',
      hintText: 'arkarchive/',
      enabled: !disabled,
      onChanged: (_) => _markDirty(),
    ),
    const SizedBox(height: 8),
    AkListItem(
      key: const ValueKey('s3-path-style-switch'),
      padding: EdgeInsets.zero,
      enabled: !disabled,
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Flexible(child: Text('使用路径风格寻址（Path-Style）')),
          const SizedBox(width: 4),
          const AkHelpTip(
            title: 'Path-Style 寻址',
            message: '形如 endpoint/bucket/key；MinIO 与多数自建兼容服务建议开启。',
          ),
        ],
      ),
      trailing: AkSwitch(
        value: _config.s3.pathStyle,
        semanticLabel: '使用路径风格寻址',
        onChanged: disabled
            ? null
            : (value) => setState(() {
                _config = _config.copyWith(
                  s3: _config.s3.copyWith(pathStyle: value),
                );
                _dirty = true;
              }),
      ),
      onTap: disabled
          ? null
          : () => setState(() {
              _config = _config.copyWith(
                s3: _config.s3.copyWith(pathStyle: !_config.s3.pathStyle),
              );
              _dirty = true;
            }),
    ),
  ];

  Widget _toneBanner(
    AkSemantic c, {
    required AkToastTone tone,
    required String text,
  }) => switch (tone) {
    AkToastTone.success => _noticeBanner(
      c,
      icon: Icons.check_circle_outline,
      color: c.success,
      text: text,
    ),
    AkToastTone.warning => _noticeBanner(
      c,
      icon: Icons.warning_amber_outlined,
      color: c.warning,
      text: text,
    ),
    AkToastTone.danger => _noticeBanner(
      c,
      icon: Icons.error_outline,
      color: c.danger,
      text: text,
    ),
    AkToastTone.info => _noticeBanner(
      c,
      icon: Icons.info_outline,
      color: c.accent,
      text: text,
    ),
  };

  Widget _noticeBanner(
    AkSemantic c, {
    required IconData icon,
    required Color color,
    required String text,
  }) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: c.bgSurface2,
      border: Border(
        left: BorderSide(color: color, width: 3),
        top: BorderSide(color: c.borderSubtle),
        right: BorderSide(color: c.borderSubtle),
        bottom: BorderSide(color: c.borderSubtle),
      ),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 17, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: AkTypography.sm, color: c.fg),
          ),
        ),
      ],
    ),
  );

  String _formatLocalTime(DateTime utc) {
    final local = utc.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

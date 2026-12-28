import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/backup/backup_config.dart';
import 'package:arknights_story_player/app/backup/backup_manifest.dart';
import 'package:arknights_story_player/app/backup/backup_remote.dart';
import 'package:arknights_story_player/app/backup/backup_service.dart';
import 'package:arknights_story_player/app/home/settings_page.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/file_cache.dart';

class _MemoryFileCache extends FileCache {
  final Map<Uri, Uint8List> data = {};

  @override
  Future<void> clear({Set<Uri> keep = const {}}) async {
    data.removeWhere((uri, _) => !keep.contains(uri));
  }

  @override
  Future<void> delete(Uri uri, {String? story}) async => data.remove(uri);

  @override
  Future<void> deleteStory(String story) async {}

  @override
  Future<String?> location() async => null;

  @override
  Future<void> openDirectory() async {}

  @override
  Future<Uint8List?> read(
    Uri uri, {
    String? story,
    bool allowShared = true,
  }) async => data[uri];

  @override
  Future<void> setDirectory(String parentPath) async {}

  @override
  Future<int> size() async => 0;

  @override
  Future<void> write(Uri uri, Uint8List bytes, {String? story}) async {
    data[uri] = Uint8List.fromList(bytes);
  }
}

class _MemorySecretStore implements BackupSecretStore {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class _MemoryEditorStorage extends EditorStorage {
  @override
  Future<List<EditorRawDraft>> listRawDrafts() async => const [];

  @override
  Future<EditorDraftScanResult> scanRawDrafts() async =>
      const EditorDraftScanResult(drafts: []);

  @override
  Future<int?> storageBytes() async => 0;
}

class _MemoryRemoteClient implements BackupRemoteClient {
  final Map<String, Uint8List> objects = {};

  @override
  void close() {}

  @override
  Future<void> delete(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    objects.remove(logicalPath);
  }

  @override
  Future<void> ensureDirectory(
    String logicalDirPath, {
    BackupCancelToken? cancelToken,
  }) async {}

  @override
  Future<Uint8List?> get(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async => objects[logicalPath];

  @override
  Future<bool> head(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async => objects.containsKey(logicalPath);

  @override
  Future<void> put(
    String logicalPath,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
    BackupCancelToken? cancelToken,
  }) async {
    objects[logicalPath] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> testConnection({BackupCancelToken? cancelToken}) async {}
}

void main() {
  testWidgets('设置页展示数据备份分类并支持配置 WebDAV / S3 与手动备份恢复', (
    tester,
  ) async {
    final store = AssetStore(cache: _MemoryFileCache());
    addTearDown(store.close);
    await store.markStoryCompleted('obt/main/level_main_00-01_beg');
    final repo = BackupConfigRepository(
      store: store,
      secretStore: _MemorySecretStore(),
    );
    final remote = _MemoryRemoteClient();
    final service = BackupService(
      store: store,
      editorStorage: _MemoryEditorStorage(),
      configRepository: repo,
      remoteFactory: (_) => remote,
      appVersion: '1.4.1+17',
    );
    RestoreResult? restoredResult;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(light: false),
        home: Scaffold(
          body: SettingsPage(
            concurrency: 4,
            onConcurrencyChanged: (_) {},
            isMobile: false,
            isDesktop: true,
            caching: false,
            onOpenDirectory: () {},
            onMoveDirectory: () {},
            directoryBusy: false,
            onClearCache: () {},
            backupService: service,
            backupConfigRepository: repo,
            onBackupRestored: (result) => restoredResult = result,
          ),
        ),
      ),
    );

    expect(find.text('数据备份'), findsOneWidget);
    await tester.tap(find.text('数据备份'));
    await tester.pumpAndSettle();

    // 默认显示 WebDAV 表单
    expect(find.byKey(const ValueKey('webdav-url-input')), findsOneWidget);

    // 切换到 S3 表单
    await tester.tap(find.byKey(const ValueKey('backup-provider-segment')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('S3 兼容存储').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('s3-endpoint-input')), findsOneWidget);

    // 切回 WebDAV 填写有效配置
    await tester.tap(find.byKey(const ValueKey('backup-provider-segment')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('WebDAV').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('webdav-url-input')),
      'https://dav.example.com/dav/',
    );
    await tester.enterText(
      find.byKey(const ValueKey('webdav-username-input')),
      'doctor',
    );
    await tester.enterText(
      find.byKey(const ValueKey('webdav-password-input')),
      'app-password',
    );
    await tester.pump();

    // 测试连接
    await tester.tap(find.byKey(const ValueKey('backup-test-connection')));
    await tester.pumpAndSettle();
    expect(find.textContaining('连接成功'), findsOneWidget);

    // 立即备份到远端
    final uploadBtn = find.byKey(const ValueKey('backup-upload-now'));
    await tester.ensureVisible(uploadBtn);
    await tester.tap(uploadBtn);
    await tester.pumpAndSettle();
    expect(find.textContaining('备份完成'), findsOneWidget);

    // 从远端恢复并确认弹窗
    final restoreBtn = find.byKey(const ValueKey('backup-restore-now'));
    await tester.ensureVisible(restoreBtn);
    await tester.tap(restoreBtn);
    await tester.pumpAndSettle();
    expect(find.text('确认从远端恢复'), findsOneWidget);
    await tester.tap(find.text('开始恢复'));
    await tester.pumpAndSettle();
    expect(find.textContaining('恢复完成'), findsOneWidget);
    expect(restoredResult, isNotNull);
    expect(restoredResult!.restoredProgress, isTrue);
  });

  testWidgets('远端存在本机缺失作品时，备份前弹出差异确认弹窗', (tester) async {
    final store = AssetStore(cache: _MemoryFileCache());
    addTearDown(store.close);
    final repo = BackupConfigRepository(
      store: store,
      secretStore: _MemorySecretStore(),
    );
    await repo.saveConfig(
      const BackupConfig(
        activeProvider: BackupProviderType.webdav,
        webdav: WebDavConfig(
          baseUrl: 'https://dav.example.com/dav/',
          username: 'doctor',
          password: 'app-password',
        ),
      ),
    );
    final remote = _MemoryRemoteClient();
    final remoteManifest = BackupManifest(
      appVersion: '1.4.1',
      updatedAt: DateTime.utc(2026, 12, 12, 9),
      deviceName: 'OtherDevice',
      projects: [
        BackupProjectEntry(
          id: '11111111111111111111111111111111',
          title: '另一台设备的作品',
          updatedAt: DateTime.utc(2026, 12, 12, 9),
          metaSha256:
              'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        ),
      ],
    );
    remote.objects[BackupRemotePaths.manifest] = remoteManifest.encodeBytes();

    final service = BackupService(
      store: store,
      editorStorage: _MemoryEditorStorage(),
      configRepository: repo,
      remoteFactory: (_) => remote,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(light: false),
        home: Scaffold(
          body: SettingsPage(
            concurrency: 4,
            onConcurrencyChanged: (_) {},
            isMobile: false,
            isDesktop: true,
            caching: false,
            onOpenDirectory: () {},
            onMoveDirectory: () {},
            directoryBusy: false,
            onClearCache: () {},
            backupService: service,
            backupConfigRepository: repo,
          ),
        ),
      ),
    );

    await tester.tap(find.text('数据备份'));
    await tester.pumpAndSettle();

    final uploadBtn = find.byKey(const ValueKey('backup-upload-now'));
    await tester.ensureVisible(uploadBtn);
    await tester.tap(uploadBtn);
    await tester.pumpAndSettle();

    expect(find.text('确认覆盖远端备份索引'), findsOneWidget);
    expect(find.textContaining('另一台设备的作品'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('backup-confirm-overwrite-remote')));
    await tester.pumpAndSettle();
    expect(find.textContaining('备份完成'), findsWidgets);
  });
}

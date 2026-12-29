import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'package:arknights_story_player/story_editor/platform/editor_export_name.dart';
import 'package:arknights_story_player/story_editor/platform/editor_file_picker.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

Future<Uint8List> _encodeDraft(Map<String, Object> metadata) =>
    Isolate.run(() => utf8.encode(jsonEncode(metadata)));

class EditorStorage {
  EditorStorage({this.assetLimitProvider});

  final int Function()? assetLimitProvider;
  final _savedAssetBytes = <String, int>{};

  static final _validId = RegExp(r'^[a-f0-9]{32}$');
  final _savedAssetKeys = <String>{};
  final _savedPrtsDigests = <String, String?>{};
  Future<Directory> get _root async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/story-editor-v1').create(recursive: true);
  }

  /// 返回本地草稿目录路径。
  Future<String?> directoryPath() async => (await _root).path;

  /// 统计本地草稿及随稿素材的总体积（字节）。
  Future<int?> storageBytes() async {
    final root = await _root;
    var total = 0;
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          total += await entity.length();
        } on FileSystemException {
          // 跳过并发写入或删除中的临时文件。
        }
      }
    }
    return total;
  }

  /// 在桌面文件管理器中打开本地草稿目录。
  Future<void> openDirectory() async {
    final root = await _root;
    final path = await root.resolveSymbolicLinks();
    if (Platform.isWindows) {
      await Process.start('explorer.exe', ['/n,', path]);
    } else if (Platform.isMacOS) {
      await Process.start('open', [path]);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [path]);
    } else {
      throw UnsupportedError('当前平台不支持打开草稿目录');
    }
  }

  Future<Directory> _assetsRoot(String id) async {
    if (!_validId.hasMatch(id)) {
      throw const FormatException('作品标识无效');
    }
    return Directory('${(await _root).path}/assets/$id')
        .create(recursive: true);
  }

  Future<Uint8List?> _loadAsset(String key) async {
    final parts = key.split('/');
    if (parts.length != 2 ||
        !_validId.hasMatch(parts.first) ||
        !RegExp(r'^(local|prts)_[a-f0-9]{64}$').hasMatch(parts.last)) {
      return null;
    }
    final file = File('${(await _assetsRoot(parts.first)).path}/${parts.last}');
    if (!await file.exists() || await file.length() > maxAssetBytes) {
      return null;
    }
    return file.readAsBytes();
  }

  /// 按需读取单个作品的素材字节（用于备份上传）。
  Future<Uint8List?> readAssetBytes(String id, String assetKey) =>
      _loadAsset('$id/$assetKey');

  /// 扫描本地所有草稿的轻量元数据，不加载素材字节。
  Future<List<EditorRawDraft>> listRawDrafts() async =>
      (await scanRawDrafts()).drafts;

  /// 扫描本地草稿并返回因损坏或超限而被跳过的数量，供备份前风险提示使用。
  Future<EditorDraftScanResult> scanRawDrafts() async {
    final root = await _root;
    final files = await root
        .list()
        .where((f) => f is File && f.path.endsWith('.json'))
        .cast<File>()
        .toList();
    final result = <EditorRawDraft>[];
    var skippedCorrupted = 0;
    for (final file in files) {
      try {
        if (await file.length() > maxDraftMetadataBytes) {
          skippedCorrupted++;
          continue;
        }
        final bytes = await file.readAsBytes();
        final idFromName = file.uri.pathSegments.last.replaceAll('.json', '');
        Uint8List? positionBytes;
        if (_validId.hasMatch(idFromName)) {
          final posFile = File('${root.path}/$idFromName.position');
          if (await posFile.exists() && await posFile.length() <= 1024) {
            positionBytes = await posFile.readAsBytes();
          }
        }
        result.add(parseEditorRawDraft(bytes, positionBytes: positionBytes));
      } on FormatException {
        skippedCorrupted++;
      } on FileSystemException {
        // 忽略并发删除的临时状态。
      }
    }
    result.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return EditorDraftScanResult(
      drafts: result,
      skippedCorruptedCount: skippedCorrupted,
    );
  }

  /// 原子写入恢复的草稿结构、可选游标与随稿素材。
  Future<void> writeRawDraft({
    required String id,
    required Uint8List metadataBytes,
    Uint8List? positionBytes,
    Map<String, Uint8List> assets = const {},
  }) async {
    if (!_validId.hasMatch(id)) throw const FormatException('作品标识无效');
    final root = await _root;
    if (assets.isNotEmpty) {
      final assetsDir = await _assetsRoot(id);
      for (final entry in assets.entries) {
        if (!RegExp(r'^(local|prts)_[a-f0-9]{64}$').hasMatch(entry.key)) {
          throw FormatException('草稿素材标识无效：${entry.key}');
        }
        final file = File('${assetsDir.path}/${entry.key}');
        final temp = File('${file.path}.tmp');
        await temp.writeAsBytes(entry.value, flush: true);
        await temp.rename(file.path);
      }
    }
    final file = File('${root.path}/$id.json');
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(metadataBytes, flush: true);
    await temp.rename(file.path);
    final posFile = File('${root.path}/$id.position');
    if (positionBytes != null && positionBytes.isNotEmpty) {
      final posTemp = File('${posFile.path}.tmp');
      await posTemp.writeAsBytes(positionBytes, flush: true);
      await posTemp.rename(posFile.path);
    } else if (await posFile.exists()) {
      await posFile.delete();
    }
    _savedAssetBytes.remove(id);
    _savedAssetKeys.removeWhere((key) => key.startsWith('$id/'));
    _savedPrtsDigests.removeWhere((key, _) => key.startsWith('$id/'));
  }

  Future<List<EditorProject>> list() async {
    final files = await (await _root)
        .list()
        .where((f) => f is File && f.path.endsWith('.json'))
        .cast<File>()
        .toList();
    final dated = await Future.wait(
      files.map((f) async => (f, await f.lastModified())),
    );
    dated.sort((a, b) => b.$2.compareTo(a.$2));
    final result = <EditorProject>[];
    for (final (file, _) in dated) {
      try {
        if (await file.length() <= maxDraftMetadataBytes) {
          final project = await EditorProject.decodeDraft(
            await file.readAsBytes(),
            _loadAsset,
            // 调低新增素材的配额后，已有草稿仍须可读写。
            assetLimit: maxStoredAssetBytes,
          );
          _savedAssetBytes[project.id] = project.assetBytes;
          result.add(await _restorePosition(project));
        }
      } on FormatException {
        // 保留损坏的文件，不阻止读取其他草稿。
      }
    }
    return result;
  }

  Future<EditorProject> _restorePosition(EditorProject project) async {
    final file = File('${(await _root).path}/${project.id}.position');
    try {
      if (!await file.exists() || await file.length() > 1024) return project;
      final data = jsonDecode(await file.readAsString());
      if (data is Map &&
          data['revision'] == project.updatedAt.toIso8601String()) {
        return project.copyWith(
          lastPosition: EditorPosition.fromJson(data['position']),
          updatedAt: project.updatedAt,
        );
      }
    } on FormatException {
      // 忽略损坏的位置记录，仍可打开草稿。
    } on FileSystemException {
      // 游标是可选记录，读取失败不影响草稿。
    }
    return project;
  }

  Future<void> savePosition(
    String id,
    DateTime revision,
    EditorPosition position,
  ) async {
    if (!_validId.hasMatch(id)) throw const FormatException('作品标识无效');
    final file = File('${(await _root).path}/$id.position');
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      jsonEncode({
        'revision': revision.toIso8601String(),
        'position': position.toJson(),
      }),
    );
    await temp.rename(file.path);
  }

  Future<void> save(EditorProject project) async {
    final metadata = project.toJson(inlineAssets: false);
    final bytes = await _encodeDraft(metadata);
    final limit = assetLimitProvider?.call() ?? maxProjectBytes;
    final previous = _savedAssetBytes[project.id] ?? 0;
    // 允许超出新配额的旧稿修改文本或缩减素材，禁止继续增加占用。
    project.validateDraftSize(
      metadataBytes: bytes.length,
      assetLimit: previous > limit ? previous : limit,
    );
    final assets = await _assetsRoot(project.id);
    for (final asset in project.assets.values) {
      final cacheKey = '${project.id}/${asset.key}';
      if (_savedAssetKeys.contains(cacheKey)) continue;
      final file = File('${assets.path}/${asset.key}');
      await file.writeAsBytes(asset.bytes, flush: true);
      _savedAssetKeys.add(cacheKey);
    }
    for (final asset in project.prtsAssets.values) {
      final bytes = asset.bytes;
      if (bytes == null) continue;
      final key = '${project.id}/${asset.storageKey}';
      if (_savedPrtsDigests[key] == asset.sha256) continue;
      final file = File('${assets.path}/${asset.storageKey}');
      final temp = File('${file.path}.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
      _savedPrtsDigests[key] = asset.sha256;
    }
    final file = File('${(await _root).path}/${project.id}.json');
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(file.path);
    _savedAssetBytes[project.id] = project.assetBytes;
  }

  Future<void> delete(String id) async {
    if (!_validId.hasMatch(id)) throw const FormatException('作品标识无效');
    final root = await _root;
    final file = File('${root.path}/$id.json');
    if (await file.exists()) await file.delete();
    final position = File('${root.path}/$id.position');
    if (await position.exists()) await position.delete();
    final assets = Directory('${root.path}/assets/$id');
    if (await assets.exists()) await assets.delete(recursive: true);
    _savedAssetBytes.remove(id);
    _savedAssetKeys.removeWhere((key) => key.startsWith('$id/'));
    _savedPrtsDigests.removeWhere((key, _) => key.startsWith('$id/'));
  }

  Future<Uint8List?> pickScriptFile() => pickEditorScriptFile();

  Future<EditorProject?> importProject({
    int assetLimit = maxProjectBytes,
  }) async {
    final file = await pickEditorFile(assetLimit: assetLimit);
    if (file == null) return null;
    return EditorProject.decode(file.$2, assetLimit: assetLimit);
  }

  Future<(String, Uint8List)?> pickMedia({required bool image}) =>
      pickEditorFile(image: image);

  Future<void> exportFile(
    String title,
    String extension,
    Uint8List bytes,
  ) async {
    final filename = editorExportFileName(title, extension, DateTime.now());
    if (Platform.isAndroid || Platform.isIOS) {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(bytes)],
          fileNameOverrides: [filename],
        ),
      );
      return;
    }
    final location = await getSaveLocation(suggestedName: filename);
    if (location != null) {
      await File(location.path).writeAsBytes(bytes, flush: true);
    }
  }
}

class EditorAudioFiles {
  Future<Directory>? _root;
  final _files = <Uri, Future<Uri>>{};
  bool _closed = false;

  Future<Uri> resolve(Uri source, Future<Uint8List> Function() load) {
    if (_closed) throw StateError('预览已关闭');
    return _files.putIfAbsent(source, () async {
      final folder = await (_root ??= Directory.systemTemp.createTemp(
        'arkarchive-preview-',
      ));
      if (_closed) throw StateError('预览已关闭');
      final extension = source.path.split('.').last.toLowerCase();
      final file = File(
        '${folder.path}/${newProjectId()}.${audioFormats.containsKey(extension) ? extension : 'mp3'}',
      );
      await file.writeAsBytes(await load());
      return file.uri;
    });
  }

  Future<void> dispose() async {
    _closed = true;
    for (final file in _files.values) {
      try {
        await file;
      } catch (_) {
        /* 已由播放流程报告。 */
      }
    }
    final root = _root;
    if (root != null) {
      try {
        await (await root).delete(recursive: true);
      } on FileSystemException {
        /* 系统可回收临时文件。 */
      }
    }
  }
}

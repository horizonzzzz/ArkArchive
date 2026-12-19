import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'package:arknights_story_player/story_editor/platform/editor_export_name.dart';
import 'package:arknights_story_player/story_editor/platform/editor_file_picker.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

String _blob(Uint8List bytes, String mime) => web.URL.createObjectURL(
  web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mime)),
);

class EditorStorage {
  static const _prefix = 'story-editor-v1';
  Future<web.Cache>? _cache;
  Future<web.Cache>? _assetCache;
  final _savedAssetKeys = <String>{};
  final _savedPrtsDigests = <String, String?>{};
  Future<web.Cache> get _drafts =>
      _cache ??= web.window.caches.open(_prefix).toDart;
  Future<web.Cache> get _assets =>
      _assetCache ??= web.window.caches.open('$_prefix-assets').toDart;
  String _key(String id) => 'https://editor.invalid/$_prefix/$id';
  String _positionKey(String id) => '${_key(id)}/position';
  String _assetKey(String id, String key) =>
      'https://editor.invalid/$_prefix-assets/$id/$key';

  Future<Uint8List?> _loadAsset(String key) async {
    final parts = key.split('/');
    if (parts.length != 2 ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(parts.first) ||
        !RegExp(r'^(local|prts)_[a-f0-9]{64}$').hasMatch(parts.last)) {
      return null;
    }
    final response = await (await _assets)
        .match(_assetKey(parts.first, parts.last).toJS)
        .toDart;
    if (response == null) return null;
    return (await response.arrayBuffer().toDart).toDart.asUint8List();
  }

  /// 按需读取单个作品的素材字节（用于备份上传）。
  Future<Uint8List?> readAssetBytes(String id, String assetKey) =>
      _loadAsset('$id/$assetKey');

  /// 扫描本地所有草稿的轻量元数据，不加载素材字节。
  Future<List<EditorRawDraft>> listRawDrafts() async =>
      (await scanRawDrafts()).drafts;

  /// 扫描本地草稿并返回因损坏而被跳过的数量，供备份前风险提示使用。
  Future<EditorDraftScanResult> scanRawDrafts() async {
    final cache = await _drafts;
    final result = <EditorRawDraft>[];
    var skippedCorrupted = 0;
    for (final request in (await cache.keys().toDart).toDart) {
      if (request.url.endsWith('/position')) continue;
      final response = await cache.match(request).toDart;
      if (response == null) continue;
      try {
        final bytes = (await response.arrayBuffer().toDart).toDart
            .asUint8List();
        final id = request.url.split('/').last;
        Uint8List? positionBytes;
        if (RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
          final posResp = await cache.match(_positionKey(id).toJS).toDart;
          if (posResp != null) {
            positionBytes = (await posResp.arrayBuffer().toDart).toDart
                .asUint8List();
          }
        }
        result.add(parseEditorRawDraft(bytes, positionBytes: positionBytes));
      } on FormatException {
        skippedCorrupted++;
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
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw const FormatException('作品标识无效');
    }
    if (assets.isNotEmpty) {
      final assetCache = await _assets;
      for (final entry in assets.entries) {
        if (!RegExp(r'^(local|prts)_[a-f0-9]{64}$').hasMatch(entry.key)) {
          throw FormatException('草稿素材标识无效：${entry.key}');
        }
        await assetCache
            .put(
              _assetKey(id, entry.key).toJS,
              web.Response(entry.value.toJS),
            )
            .toDart;
      }
    }
    final response = web.Response(metadataBytes.toJS);
    response.headers.set(
      'X-Edited-At',
      '${DateTime.now().millisecondsSinceEpoch}',
    );
    await (await _drafts).put(_key(id).toJS, response).toDart;
    if (positionBytes != null && positionBytes.isNotEmpty) {
      await (await _drafts)
          .put(_positionKey(id).toJS, web.Response(positionBytes.toJS))
          .toDart;
    } else {
      await (await _drafts).delete(_positionKey(id).toJS).toDart;
    }
    _savedAssetKeys.removeWhere((key) => key.startsWith('$id/'));
    _savedPrtsDigests.removeWhere((key, _) => key.startsWith('$id/'));
  }

  Future<List<EditorProject>> list() async {
    final cache = await _drafts;
    final result = <(EditorProject, int)>[];
    for (final request in (await cache.keys().toDart).toDart) {
      if (request.url.endsWith('/position')) continue;
      final response = await cache.match(request).toDart;
      if (response == null) continue;
      try {
        final bytes = (await response.arrayBuffer().toDart).toDart
            .asUint8List();
        result.add((
          await _restorePosition(
            await EditorProject.decodeDraft(bytes, _loadAsset),
          ),
          int.tryParse(response.headers.get('X-Edited-At') ?? '') ?? 0,
        ));
      } on FormatException {
        // 保留损坏的文件，不阻止读取其他草稿。
      }
    }
    result.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final item in result) item.$1];
  }

  Future<EditorProject> _restorePosition(EditorProject project) async {
    try {
      final response = await (await _drafts)
          .match(_positionKey(project.id).toJS)
          .toDart;
      if (response == null) return project;
      final data = jsonDecode((await response.text().toDart).toDart);
      if (data is Map &&
          data['revision'] == project.updatedAt.toIso8601String()) {
        return project.copyWith(
          lastPosition: EditorPosition.fromJson(data['position']),
          updatedAt: project.updatedAt,
        );
      }
    } catch (_) {
      // 游标是可选记录，读取失败不影响草稿。
    }
    return project;
  }

  Future<void> savePosition(
    String id,
    DateTime revision,
    EditorPosition position,
  ) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw const FormatException('作品标识无效');
    }
    final data = jsonEncode({
      'revision': revision.toIso8601String(),
      'position': position.toJson(),
    });
    await (await _drafts)
        .put(_positionKey(id).toJS, web.Response(data.toJS))
        .toDart;
  }

  Future<void> save(EditorProject project) async {
    final bytes = project.encodeDraft();
    final cache = await _assets;
    for (final asset in project.assets.values) {
      final cacheKey = '${project.id}/${asset.key}';
      if (_savedAssetKeys.contains(cacheKey)) continue;
      await cache
          .put(
            _assetKey(project.id, asset.key).toJS,
            web.Response(asset.bytes.toJS),
          )
          .toDart;
      _savedAssetKeys.add(cacheKey);
    }
    for (final asset in project.prtsAssets.values) {
      final bytes = asset.bytes;
      if (bytes == null) continue;
      final key = '${project.id}/${asset.storageKey}';
      if (_savedPrtsDigests[key] == asset.sha256) continue;
      await cache
          .put(
            _assetKey(project.id, asset.storageKey).toJS,
            web.Response(bytes.toJS),
          )
          .toDart;
      _savedPrtsDigests[key] = asset.sha256;
    }
    final response = web.Response(bytes.toJS);
    response.headers.set(
      'X-Edited-At',
      '${DateTime.now().millisecondsSinceEpoch}',
    );
    await (await _drafts).put(_key(project.id).toJS, response).toDart;
  }

  Future<void> delete(String id) async {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      throw const FormatException('作品标识无效');
    }
    await (await _drafts).delete(_key(id).toJS).toDart;
    await (await _drafts).delete(_positionKey(id).toJS).toDart;
    final cache = await _assets;
    final prefix = 'https://editor.invalid/$_prefix-assets/$id/';
    for (final request in (await cache.keys().toDart).toDart) {
      if (request.url.startsWith(prefix)) await cache.delete(request).toDart;
    }
    _savedAssetKeys.removeWhere((key) => key.startsWith('$id/'));
    _savedPrtsDigests.removeWhere((key, _) => key.startsWith('$id/'));
  }

  Future<Uint8List?> pickScriptFile() => pickEditorScriptFile();

  Future<EditorProject?> importProject() async {
    final file = await pickEditorFile();
    if (file == null) return null;
    return EditorProject.decode(file.$2);
  }

  Future<(String, Uint8List)?> pickMedia({required bool image}) =>
      pickEditorFile(image: image);

  Future<void> exportFile(
    String title,
    String extension,
    Uint8List bytes,
  ) async {
    final url = _blob(
      bytes,
      extension == 'json' ? 'application/json' : 'text/plain;charset=utf-8',
    );
    (web.HTMLAnchorElement()
          ..href = url
          ..download = editorExportFileName(title, extension, DateTime.now()))
        .click();
    await Future<void>.delayed(const Duration(seconds: 1));
    web.URL.revokeObjectURL(url);
  }

  Future<String?> directoryPath() async => null;

  Future<int?> storageBytes() async => null;

  Future<void> openDirectory() async {
    throw UnsupportedError('Web 端不支持打开本地草稿目录');
  }
}

class EditorAudioFiles {
  final _files = <Uri, Future<Uri>>{};
  bool _closed = false;

  Future<Uri> resolve(Uri source, Future<Uint8List> Function() load) {
    if (_closed) throw StateError('预览已关闭');
    return _files.putIfAbsent(source, () async {
      final bytes = await load();
      if (_closed) throw StateError('预览已关闭');
      return Uri.parse(
        _blob(bytes, audioFormats[source.path.split('.').last] ?? 'audio/mpeg'),
      );
    });
  }

  Future<void> dispose() async {
    _closed = true;
    for (final file in _files.values) {
      try {
        web.URL.revokeObjectURL((await file).toString());
      } catch (_) {
        /* 已由播放流程报告。 */
      }
    }
  }
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'backup_config.dart';
import 'backup_remote.dart';

/// 纯 Dart 实现的 WebDAV 客户端，基于 `package:http`。
class WebDavClient implements BackupRemoteClient {
  WebDavClient({
    required this.config,
    http.Client? client,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final WebDavConfig config;
  final http.Client _client;
  final bool _ownsClient;
  final Set<String> _createdDirs = {};

  String get _authHeader =>
      'Basic ${base64Encode(utf8.encode('${config.username.trim()}:${config.password}'))}';

  Uri _resolveUri(String logicalPath, {bool trailingSlash = false}) {
    final base = Uri.parse(config.baseUrl.trim());
    final segments = <String>[
      ...base.pathSegments.where((s) => s.isNotEmpty),
      ...splitLogicalPath(config.remotePath),
      ...splitLogicalPath(logicalPath),
    ];
    final encoded = segments.map(Uri.encodeComponent).join('/');
    final normalizedPath = trailingSlash
        ? (encoded.isEmpty ? '/' : '/$encoded/')
        : (encoded.isEmpty ? '/' : '/$encoded');
    return base.replace(path: normalizedPath, query: null, fragment: null);
  }

  Future<http.Response> _request(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Uint8List? body,
    BackupCancelToken? cancelToken,
  }) => sendBackupHttpRequest(
    client: _client,
    providerLabel: 'WebDAV',
    cancelToken: cancelToken,
    buildRequest: (abortTrigger) {
      final req = http.AbortableRequest(method, uri, abortTrigger: abortTrigger)
        ..headers['Authorization'] = _authHeader
        ..headers.addAll(headers);
      if (body != null) {
        req.bodyBytes = body;
      }
      return req;
    },
  );

  @override
  Future<void> testConnection({BackupCancelToken? cancelToken}) async {
    final validation = config.validate();
    if (validation != null) throw BackupException(validation);
    // 先确保配置的远端根目录存在，同时验证认证与写目录权限。
    await ensureDirectory('', cancelToken: cancelToken);
    final rootUri = _resolveUri('', trailingSlash: true);
    final resp = await _request('HEAD', rootUri, cancelToken: cancelToken);
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw mapHttpStatusError('WebDAV', resp.statusCode);
    }
    // 部分 WebDAV 服务端对目录 HEAD 返回 405/501，此时改用 OPTIONS 校验连通性。
    if (resp.statusCode == 405 || resp.statusCode == 501) {
      final opt = await _request('OPTIONS', rootUri, cancelToken: cancelToken);
      if (opt.statusCode >= 200 && opt.statusCode < 300) return;
      throw mapHttpStatusError('WebDAV', opt.statusCode);
    }
    if (resp.statusCode >= 200 && resp.statusCode < 400) return;
    throw mapHttpStatusError('WebDAV', resp.statusCode);
  }

  @override
  Future<bool> head(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final uri = _resolveUri(logicalPath);
    final resp = await _request('HEAD', uri, cancelToken: cancelToken);
    if (resp.statusCode >= 200 && resp.statusCode < 300) return true;
    if (resp.statusCode == 404) return false;
    throw mapHttpStatusError('WebDAV', resp.statusCode);
  }

  @override
  Future<Uint8List?> get(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final uri = _resolveUri(logicalPath);
    final resp = await _request('GET', uri, cancelToken: cancelToken);
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return resp.bodyBytes;
    }
    if (resp.statusCode == 404) return null;
    throw mapHttpStatusError('WebDAV', resp.statusCode);
  }

  @override
  Future<void> put(
    String logicalPath,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
    BackupCancelToken? cancelToken,
  }) async {
    final segments = splitLogicalPath(logicalPath);
    if (segments.length > 1) {
      await ensureDirectory(
        segments.sublist(0, segments.length - 1).join('/'),
        cancelToken: cancelToken,
      );
    }
    final uri = _resolveUri(logicalPath);
    final resp = await _request(
      'PUT',
      uri,
      headers: {'Content-Type': contentType},
      body: bytes,
      cancelToken: cancelToken,
    );
    if (resp.statusCode >= 200 && resp.statusCode < 300) return;
    throw mapHttpStatusError('WebDAV', resp.statusCode);
  }

  @override
  Future<void> delete(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final uri = _resolveUri(logicalPath);
    final resp = await _request('DELETE', uri, cancelToken: cancelToken);
    if ((resp.statusCode >= 200 && resp.statusCode < 300) ||
        resp.statusCode == 404) {
      return;
    }
    throw mapHttpStatusError('WebDAV', resp.statusCode);
  }

  static const _maxListDepth = 4;
  static const _maxListConcurrency = 4;

  static final _responsePattern = RegExp(
    r'<(?:[A-Za-z0-9_.-]+:)?response(?:\s[^>]*)?>(.*?)</(?:[A-Za-z0-9_.-]+:)?response>',
    caseSensitive: false,
    dotAll: true,
  );
  static final _hrefPattern = RegExp(
    r'<(?:[A-Za-z0-9_.-]+:)?href(?:\s[^>]*)?>(.*?)</(?:[A-Za-z0-9_.-]+:)?href>',
    caseSensitive: false,
    dotAll: true,
  );
  static final _resourcetypePattern = RegExp(
    r'<(?:[A-Za-z0-9_.-]+:)?resourcetype(?:\s[^>]*)?>(.*?)</(?:[A-Za-z0-9_.-]+:)?resourcetype>',
    caseSensitive: false,
    dotAll: true,
  );
  static final _collectionPattern = RegExp(
    r'<(?:[A-Za-z0-9_.-]+:)?collection(?:\s[^>]*)?(?:/>|>)',
    caseSensitive: false,
  );

  @override
  Future<List<String>> list(
    String logicalDirPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final rootSegments = _resolveUri('', trailingSlash: true)
        .pathSegments
        .where((segment) => segment.isNotEmpty)
        .toList();
    final initialDir = splitLogicalPath(logicalDirPath).join('/');
    final files = <String>{};
    final visitedDirs = <String>{initialDir};
    var currentLayer = <String>[initialDir];

    // 许多 WebDAV 服务拒绝 Depth: infinity；逐层使用 Depth: 1 展开分片子目录，
    // 并同时解析 <resourcetype><collection/> 与尾斜杠，避免将不带尾斜杠的目录误判为文件。
    for (var depth = 0; depth <= _maxListDepth && currentLayer.isNotEmpty; depth++) {
      final nextLayer = <String>[];
      var nextIndex = 0;
      Object? firstError;
      StackTrace? firstStack;

      Future<void> worker() async {
        while (firstError == null) {
          final index = nextIndex++;
          if (index >= currentLayer.length) return;
          final dir = currentLayer[index];
          try {
            cancelToken?.throwIfCancelled();
            final parsed = await _propfindDirectory(
              dir,
              rootSegments: rootSegments,
              cancelToken: cancelToken,
            );
            files.addAll(parsed.files);
            if (depth < _maxListDepth) {
              for (final subDir in parsed.directories) {
                if (visitedDirs.add(subDir)) {
                  nextLayer.add(subDir);
                }
              }
            }
          } catch (error, stack) {
            firstError ??= error;
            firstStack ??= stack;
            return;
          }
        }
      }

      final workerCount = currentLayer.length < _maxListConcurrency
          ? currentLayer.length
          : _maxListConcurrency;
      await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
      if (firstError != null) {
        Error.throwWithStackTrace(firstError!, firstStack!);
      }
      currentLayer = nextLayer;
    }
    return files.toList();
  }

  Future<({List<String> files, List<String> directories})> _propfindDirectory(
    String logicalDirPath, {
    required List<String> rootSegments,
    BackupCancelToken? cancelToken,
  }) async {
    final dirUri = _resolveUri(logicalDirPath, trailingSlash: true);
    final resp = await _request(
      'PROPFIND',
      dirUri,
      headers: const {'Depth': '1'},
      cancelToken: cancelToken,
    );
    // 404 或受限服务端不支持 PROPFIND 时返回空列表，由上层旧清单差集兜底清理。
    if (resp.statusCode == 404 ||
        resp.statusCode == 405 ||
        resp.statusCode == 501) {
      return (files: const <String>[], directories: const <String>[]);
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw mapHttpStatusError('WebDAV', resp.statusCode);
    }
    final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
    final targetSegments = splitLogicalPath(logicalDirPath);
    final files = <String>{};
    final directories = <String>{};

    for (final responseMatch in _responsePattern.allMatches(body)) {
      final block = responseMatch.group(1) ?? '';
      final hrefMatch = _hrefPattern.firstMatch(block);
      if (hrefMatch == null) continue;
      final decoded = _decodeXmlEntities((hrefMatch.group(1) ?? '').trim());
      if (decoded.isEmpty) continue;
      Uri? hrefUri;
      try {
        hrefUri = dirUri.resolve(decoded);
      } catch (_) {
        continue;
      }
      final segments = hrefUri.pathSegments
          .where((segment) => segment.isNotEmpty)
          .toList();
      if (segments.length < rootSegments.length) continue;
      var matchesRoot = true;
      for (var i = 0; i < rootSegments.length; i++) {
        if (segments[i] != rootSegments[i]) {
          matchesRoot = false;
          break;
        }
      }
      if (!matchesRoot) continue;
      final relative = segments.sublist(rootSegments.length);
      if (relative.length <= targetSegments.length) continue;
      var inDir = true;
      for (var i = 0; i < targetSegments.length; i++) {
        if (relative[i] != targetSegments[i]) {
          inDir = false;
          break;
        }
      }
      if (!inDir) continue;
      final logicalPath = relative.join('/');
      final isCollection =
          decoded.endsWith('/') || _hasCollectionResourceType(block);
      if (isCollection) {
        directories.add(logicalPath);
      } else {
        files.add(logicalPath);
      }
    }
    return (files: files.toList(), directories: directories.toList());
  }

  static bool _hasCollectionResourceType(String responseBlock) {
    for (final match in _resourcetypePattern.allMatches(responseBlock)) {
      final inner = match.group(1) ?? '';
      if (_collectionPattern.hasMatch(inner)) return true;
    }
    return false;
  }

  static String _decodeXmlEntities(String input) => input
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'");

  @override
  Future<void> ensureDirectory(
    String logicalDirPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final rootSegments = splitLogicalPath(config.remotePath);
    final subSegments = splitLogicalPath(logicalDirPath);
    final base = Uri.parse(config.baseUrl.trim());
    final baseSegments = base.pathSegments.where((s) => s.isNotEmpty).toList();
    final chain = <String>[...rootSegments, ...subSegments];
    final built = <String>[];
    for (final segment in chain) {
      built.add(segment);
      final cacheKey = built.join('/');
      if (_createdDirs.contains(cacheKey)) continue;
      final fullSegments = [...baseSegments, ...built];
      final dirUri = base.replace(
        path: '/${fullSegments.map(Uri.encodeComponent).join('/')}/',
        query: null,
        fragment: null,
      );
      final resp = await _request('MKCOL', dirUri, cancelToken: cancelToken);
      // 201 创建成功，405/301/200/204 表示目录已存在。
      if (resp.statusCode == 201 ||
          resp.statusCode == 405 ||
          resp.statusCode == 301 ||
          resp.statusCode == 200 ||
          resp.statusCode == 204) {
        _createdDirs.add(cacheKey);
        continue;
      }
      throw mapHttpStatusError('WebDAV', resp.statusCode);
    }
  }

  @override
  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}

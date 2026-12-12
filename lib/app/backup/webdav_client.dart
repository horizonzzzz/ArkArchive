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

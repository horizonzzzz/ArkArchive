import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'backup_config.dart';
import 'backup_manifest.dart';
import 'backup_remote.dart';

/// AWS Signature Version 4 (SigV4) 请求签名器（纯 Dart 实现）。
abstract final class S3SigV4Signer {
  /// 按 RFC 3986 规范对字符串进行百分号编码（SigV4 要求大写十六进制）。
  static String uriEncode(String input, {bool encodeSlash = true}) {
    final bytes = utf8.encode(input);
    final buf = StringBuffer();
    for (final byte in bytes) {
      final isUnreserved =
          (byte >= 0x41 && byte <= 0x5A) || // A-Z
          (byte >= 0x61 && byte <= 0x7A) || // a-z
          (byte >= 0x30 && byte <= 0x39) || // 0-9
          byte == 0x2D || // -
          byte == 0x2E || // .
          byte == 0x5F || // _
          byte == 0x7E; // ~
      if (isUnreserved || (!encodeSlash && byte == 0x2F)) {
        buf.writeCharCode(byte);
      } else {
        buf.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return buf.toString();
  }

  /// 生成带有 `Authorization`、`x-amz-date`、`x-amz-content-sha256`、`host` 的签名请求头。
  static Map<String, String> signRequest({
    required String method,
    required Uri uri,
    required String region,
    required String accessKeyId,
    required String secretAccessKey,
    Uint8List? payload,
    Map<String, String> headers = const {},
    DateTime? timestamp,
    String service = 's3',
  }) {
    final now = (timestamp ?? DateTime.now()).toUtc();
    final dateStamp = _formatDateStamp(now);
    final amzDate = _formatAmzDate(now);
    final payloadHash = sha256.convert(payload ?? const <int>[]).toString();

    final hostHeader = _formatHost(uri);
    final normalizedHeaders = <String, String>{
      for (final entry in headers.entries)
        entry.key.toLowerCase().trim(): _normalizeHeaderValue(entry.value),
      'host': hostHeader,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
    };

    final sortedHeaderKeys = normalizedHeaders.keys.toList()..sort();
    final canonicalHeaders = StringBuffer();
    for (final key in sortedHeaderKeys) {
      canonicalHeaders.writeln('$key:${normalizedHeaders[key]}');
    }
    final signedHeaders = sortedHeaderKeys.join(';');

    final canonicalUri = _canonicalUri(uri);
    final canonicalQuery = _canonicalQueryString(uri);
    final canonicalRequest = [
      method.toUpperCase(),
      canonicalUri,
      canonicalQuery,
      canonicalHeaders.toString(),
      signedHeaders,
      payloadHash,
    ].join('\n');

    final credentialScope = '$dateStamp/$region/$service/aws4_request';
    final stringToSign = [
      'AWS4-HMAC-SHA256',
      amzDate,
      credentialScope,
      sha256.convert(utf8.encode(canonicalRequest)).toString(),
    ].join('\n');

    final signingKey = _deriveSigningKey(
      secretAccessKey: secretAccessKey,
      dateStamp: dateStamp,
      region: region,
      service: service,
    );
    final signature = Hmac(
      sha256,
      signingKey,
    ).convert(utf8.encode(stringToSign)).toString();

    final authorization =
        'AWS4-HMAC-SHA256 '
        'Credential=$accessKeyId/$credentialScope, '
        'SignedHeaders=$signedHeaders, '
        'Signature=$signature';

    return {
      ...headers,
      'Host': hostHeader,
      'x-amz-date': amzDate,
      'x-amz-content-sha256': payloadHash,
      'Authorization': authorization,
    };
  }

  static String _canonicalUri(Uri uri) {
    final rawPath = uri.path;
    if (rawPath.isEmpty || rawPath == '/') return '/';
    final hasTrailingSlash = rawPath.endsWith('/');
    final segments = rawPath.split('/').where((s) => s.isNotEmpty).toList();
    final encoded = segments
        .map((segment) => uriEncode(Uri.decodeComponent(segment)))
        .join('/');
    return hasTrailingSlash ? '/$encoded/' : '/$encoded';
  }

  static String _canonicalQueryString(Uri uri) {
    if (uri.query.isEmpty) return '';
    final pairs = <(String, String)>[];
    for (final part in uri.query.split('&')) {
      if (part.isEmpty) continue;
      final eq = part.indexOf('=');
      if (eq == -1) {
        pairs.add((uriEncode(Uri.decodeQueryComponent(part)), ''));
      } else {
        final k = Uri.decodeQueryComponent(part.substring(0, eq));
        final v = Uri.decodeQueryComponent(part.substring(eq + 1));
        pairs.add((uriEncode(k), uriEncode(v)));
      }
    }
    pairs.sort((a, b) {
      final k = a.$1.compareTo(b.$1);
      return k != 0 ? k : a.$2.compareTo(b.$2);
    });
    return pairs.map((p) => '${p.$1}=${p.$2}').join('&');
  }

  static String _formatHost(Uri uri) {
    final isDefaultPort =
        !uri.hasPort ||
        (uri.scheme == 'http' && uri.port == 80) ||
        (uri.scheme == 'https' && uri.port == 443);
    return isDefaultPort ? uri.host : '${uri.host}:${uri.port}';
  }

  static String _normalizeHeaderValue(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ');

  static String _formatDateStamp(DateTime utc) =>
      '${utc.year.toString().padLeft(4, '0')}'
      '${utc.month.toString().padLeft(2, '0')}'
      '${utc.day.toString().padLeft(2, '0')}';

  static String _formatAmzDate(DateTime utc) =>
      '${_formatDateStamp(utc)}T'
      '${utc.hour.toString().padLeft(2, '0')}'
      '${utc.minute.toString().padLeft(2, '0')}'
      '${utc.second.toString().padLeft(2, '0')}Z';

  static List<int> _deriveSigningKey({
    required String secretAccessKey,
    required String dateStamp,
    required String region,
    required String service,
  }) {
    final kDate = Hmac(
      sha256,
      utf8.encode('AWS4$secretAccessKey'),
    ).convert(utf8.encode(dateStamp)).bytes;
    final kRegion = Hmac(sha256, kDate).convert(utf8.encode(region)).bytes;
    final kService = Hmac(sha256, kRegion).convert(utf8.encode(service)).bytes;
    return Hmac(sha256, kService).convert(utf8.encode('aws4_request')).bytes;
  }
}

/// 纯 Dart 实现的 S3 兼容对象存储客户端。
class S3Client implements BackupRemoteClient {
  S3Client({
    required this.config,
    http.Client? client,
    DateTime Function()? clock,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _clock = clock ?? DateTime.now;

  final S3Config config;
  final http.Client _client;
  final bool _ownsClient;
  final DateTime Function() _clock;

  Uri _buildUri(String? logicalPath) {
    final endpoint = Uri.parse(config.endpoint.trim());
    final baseSegments = endpoint.pathSegments
        .where((s) => s.isNotEmpty)
        .toList();
    final keySegments = logicalPath == null
        ? const <String>[]
        : <String>[
            ...splitLogicalPath(config.prefix),
            ...splitLogicalPath(logicalPath),
          ];
    final bucket = config.bucket.trim();
    if (config.pathStyle) {
      final allSegments = [...baseSegments, bucket, ...keySegments];
      final encoded = allSegments.map(S3SigV4Signer.uriEncode).join('/');
      return endpoint.replace(
        path: encoded.isEmpty ? '/' : '/$encoded',
        query: null,
        fragment: null,
      );
    }
    final allSegments = [...baseSegments, ...keySegments];
    final encoded = allSegments.map(S3SigV4Signer.uriEncode).join('/');
    return endpoint.replace(
      host: '$bucket.${endpoint.host}',
      path: encoded.isEmpty ? '/' : '/$encoded',
      query: null,
      fragment: null,
    );
  }

  Future<http.Response> _signedRequest(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Uint8List? body,
    BackupCancelToken? cancelToken,
  }) {
    final signedHeaders = S3SigV4Signer.signRequest(
      method: method,
      uri: uri,
      region: config.region.trim(),
      accessKeyId: config.accessKeyId.trim(),
      secretAccessKey: config.secretAccessKey,
      payload: body,
      headers: headers,
      timestamp: _clock(),
    );
    return sendBackupHttpRequest(
      client: _client,
      providerLabel: 'S3',
      cancelToken: cancelToken,
      buildRequest: (abortTrigger) {
        final req =
            http.AbortableRequest(method, uri, abortTrigger: abortTrigger)
              ..headers.addAll(signedHeaders);
        if (body != null) {
          req.bodyBytes = body;
        }
        return req;
      },
    );
  }

  @override
  Future<void> testConnection({BackupCancelToken? cancelToken}) async {
    final validation = config.validate();
    if (validation != null) throw BackupException(validation);
    // 使用目标前缀下的 manifest 对象做 HEAD 探针：200 或 404 均说明签名、网络与桶可达，
    // 避免仅授予对象级权限（GetObject/PutObject）的最小权限子账号在 HEAD bucket 时误报 403。
    final probeUri = _buildUri(BackupRemotePaths.manifest);
    final resp = await _signedRequest('HEAD', probeUri, cancelToken: cancelToken);
    if ((resp.statusCode >= 200 && resp.statusCode < 300) ||
        resp.statusCode == 404) {
      return;
    }
    throw mapHttpStatusError('S3', resp.statusCode);
  }

  @override
  Future<bool> head(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final uri = _buildUri(logicalPath);
    final resp = await _signedRequest('HEAD', uri, cancelToken: cancelToken);
    if (resp.statusCode >= 200 && resp.statusCode < 300) return true;
    if (resp.statusCode == 404) return false;
    throw mapHttpStatusError('S3', resp.statusCode);
  }

  @override
  Future<Uint8List?> get(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final uri = _buildUri(logicalPath);
    final resp = await _signedRequest('GET', uri, cancelToken: cancelToken);
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return resp.bodyBytes;
    }
    if (resp.statusCode == 404) return null;
    throw mapHttpStatusError('S3', resp.statusCode);
  }

  @override
  Future<void> put(
    String logicalPath,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
    BackupCancelToken? cancelToken,
  }) async {
    final uri = _buildUri(logicalPath);
    final resp = await _signedRequest(
      'PUT',
      uri,
      headers: {'Content-Type': contentType},
      body: bytes,
      cancelToken: cancelToken,
    );
    if (resp.statusCode >= 200 && resp.statusCode < 300) return;
    throw mapHttpStatusError('S3', resp.statusCode);
  }

  @override
  Future<void> delete(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final uri = _buildUri(logicalPath);
    final resp = await _signedRequest('DELETE', uri, cancelToken: cancelToken);
    if ((resp.statusCode >= 200 && resp.statusCode < 300) ||
        resp.statusCode == 404) {
      return;
    }
    throw mapHttpStatusError('S3', resp.statusCode);
  }

  @override
  Future<List<String>> list(
    String logicalDirPath, {
    BackupCancelToken? cancelToken,
  }) async {
    final dirSegments = splitLogicalPath(logicalDirPath);
    final configuredPrefix = splitLogicalPath(config.prefix).join('/');
    final rawPrefix = [
      if (configuredPrefix.isNotEmpty) configuredPrefix,
      ...dirSegments,
    ].join('/');
    final queryPrefix = rawPrefix.isEmpty ? '' : '$rawPrefix/';
    final results = <String>[];
    String? continuationToken;
    final seenTokens = <String>{};
    while (true) {
      cancelToken?.throwIfCancelled();
      final query = <String>[
        'list-type=2',
        'prefix=${S3SigV4Signer.uriEncode(queryPrefix)}',
        if (continuationToken != null)
          'continuation-token=${S3SigV4Signer.uriEncode(continuationToken)}',
      ].join('&');
      final uri = _buildUri(null).replace(query: query);
      final resp = await _signedRequest(
        'GET',
        uri,
        cancelToken: cancelToken,
      );
      if (resp.statusCode == 404) return results;
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw mapHttpStatusError('S3', resp.statusCode);
      }
      final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
      final keyPattern = RegExp(
        r'<(?:[A-Za-z0-9_]+:)?Key[^>]*>(.*?)</(?:[A-Za-z0-9_]+:)?Key>',
        caseSensitive: false,
        dotAll: true,
      );
      final dirPrefix = dirSegments.join('/');
      for (final match in keyPattern.allMatches(body)) {
        final key = _decodeXmlEntities((match.group(1) ?? '').trim());
        if (key.isEmpty || key.endsWith('/')) continue;
        var logical = key;
        if (configuredPrefix.isNotEmpty) {
          final withSlash = '$configuredPrefix/';
          if (!key.startsWith(withSlash)) continue;
          logical = key.substring(withSlash.length);
        }
        if (!logical.startsWith('$dirPrefix/')) continue;
        results.add(logical);
      }
      final truncated = RegExp(
        r'<(?:[A-Za-z0-9_]+:)?IsTruncated[^>]*>\s*true\s*</(?:[A-Za-z0-9_]+:)?IsTruncated>',
        caseSensitive: false,
      ).hasMatch(body);
      if (!truncated) break;
      final tokenMatch = RegExp(
        r'<(?:[A-Za-z0-9_]+:)?NextContinuationToken[^>]*>(.*?)</(?:[A-Za-z0-9_]+:)?NextContinuationToken>',
        caseSensitive: false,
        dotAll: true,
      ).firstMatch(body);
      final nextToken = tokenMatch == null
          ? null
          : _decodeXmlEntities((tokenMatch.group(1) ?? '').trim());
      if (nextToken == null ||
          nextToken.isEmpty ||
          !seenTokens.add(nextToken)) {
        break;
      }
      continuationToken = nextToken;
    }
    return results;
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
    // S3 对象存储无真实目录概念，无需创建目录。
  }

  @override
  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}

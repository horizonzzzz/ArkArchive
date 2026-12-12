import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

/// 远程备份取消令牌，可用于中止进行中的网络请求。
class BackupCancelToken {
  final _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;
  Future<void> get onCancel => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) {
      _completer.complete();
    }
  }

  void throwIfCancelled() {
    if (isCancelled) {
      throw const BackupException('操作已取消', isCancelled: true);
    }
  }
}

/// 远程备份统一异常。
class BackupException implements Exception {
  const BackupException(
    this.message, {
    this.statusCode,
    this.isCancelled = false,
    this.isCorsLikely = false,
  });

  final String message;
  final int? statusCode;
  final bool isCancelled;
  final bool isCorsLikely;

  @override
  String toString() => message;
}

/// 远端存储抽象接口（WebDAV 与 S3 共用）。
abstract class BackupRemoteClient {
  /// 测试凭据、服务连通性与目标目录/桶可访问性。
  Future<void> testConnection({BackupCancelToken? cancelToken});

  /// 检查远端逻辑路径是否存在。
  Future<bool> head(String logicalPath, {BackupCancelToken? cancelToken});

  /// 读取远端对象字节；不存在（404）时返回 null。
  Future<Uint8List?> get(String logicalPath, {BackupCancelToken? cancelToken});

  /// 写入远端对象字节。
  Future<void> put(
    String logicalPath,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
    BackupCancelToken? cancelToken,
  });

  /// 删除远端对象；若本就不存在（404）视为成功。
  Future<void> delete(String logicalPath, {BackupCancelToken? cancelToken});

  /// 确保远端逻辑目录存在（S3 可为空操作，WebDAV 按需逐级 MKCOL）。
  Future<void> ensureDirectory(
    String logicalDirPath, {
    BackupCancelToken? cancelToken,
  });

  void close();
}

/// 规范化逻辑路径，去除首尾斜杠、过滤空段并拒绝路径穿越段。
List<String> splitLogicalPath(String logicalPath) {
  final segments = <String>[];
  for (final raw in logicalPath.split('/')) {
    if (raw.isEmpty) continue;
    if (raw == '.' || raw == '..' || raw.contains('\\')) {
      throw BackupException('远端路径包含非法路径段：$logicalPath');
    }
    segments.add(raw);
  }
  return segments;
}

/// 将 HTTP 错误状态码映射为可读的中文提示。
BackupException mapHttpStatusError(
  String providerLabel,
  int statusCode, {
  String? detail,
}) {
  final suffix = detail != null && detail.trim().isNotEmpty
      ? '（${detail.trim()}）'
      : '';
  return switch (statusCode) {
    401 => BackupException(
      '$providerLabel 认证失败（HTTP 401），请检查账号、密码或密钥$suffix',
      statusCode: statusCode,
    ),
    403 => BackupException(
      '$providerLabel 权限不足（HTTP 403），请检查密钥权限、Region 或 Bucket 访问策略$suffix',
      statusCode: statusCode,
    ),
    404 => BackupException(
      '$providerLabel 目标路径或 Bucket 不存在（HTTP 404）$suffix',
      statusCode: statusCode,
    ),
    405 => BackupException(
      '$providerLabel 服务端不支持该请求方法（HTTP 405）$suffix',
      statusCode: statusCode,
    ),
    409 => BackupException(
      '$providerLabel 远端目录冲突或父目录尚未创建（HTTP 409）$suffix',
      statusCode: statusCode,
    ),
    429 => BackupException(
      '$providerLabel 请求过于频繁（HTTP 429），请稍后重试$suffix',
      statusCode: statusCode,
    ),
    507 => BackupException(
      '$providerLabel 远端存储空间不足（HTTP 507）$suffix',
      statusCode: statusCode,
    ),
    _ when statusCode >= 500 => BackupException(
      '$providerLabel 服务端暂时不可用（HTTP $statusCode）$suffix',
      statusCode: statusCode,
    ),
    _ => BackupException(
      '$providerLabel 请求失败（HTTP $statusCode）$suffix',
      statusCode: statusCode,
    ),
  };
}

/// 将底层网络异常转为统一的 `BackupException`。
BackupException mapNetworkError(
  String providerLabel,
  Object error, {
  BackupCancelToken? cancelToken,
}) {
  if (error is BackupException) return error;
  if (cancelToken?.isCancelled == true || error is http.RequestAbortedException) {
    return const BackupException('操作已取消', isCancelled: true);
  }
  if (error is TimeoutException) {
    return BackupException('$providerLabel 连接超时，请检查网络或服务地址');
  }
  if (kIsWeb && error is http.ClientException) {
    return BackupException(
      '$providerLabel 请求被浏览器拦截，可能是服务端未配置 CORS 跨域响应头，建议改用桌面/移动端或在服务端开启 CORS',
      isCorsLikely: true,
    );
  }
  return BackupException('$providerLabel 网络请求失败：$error');
}

/// 发送可取消、带超时与 429/503 退避重试的 HTTP 请求。
Future<http.Response> sendBackupHttpRequest({
  required http.Client client,
  required String providerLabel,
  required http.AbortableRequest Function(Future<void> abortTrigger) buildRequest,
  BackupCancelToken? cancelToken,
  Duration timeout = const Duration(seconds: 30),
  int maxRetries = 3,
}) async {
  var attempt = 0;
  while (true) {
    cancelToken?.throwIfCancelled();
    final abort = Completer<void>();
    StreamSubscription<void>? cancelSub;
    if (cancelToken != null) {
      cancelSub = cancelToken.onCancel.asStream().listen((_) {
        if (!abort.isCompleted) abort.complete();
      });
    }
    try {
      final request = buildRequest(abort.future);
      final streamed = await client.send(request).timeout(
        timeout,
        onTimeout: () {
          if (!abort.isCompleted) abort.complete();
          throw TimeoutException('请求超时');
        },
      );
      final response = await http.Response.fromStream(streamed).timeout(
        timeout,
        onTimeout: () {
          if (!abort.isCompleted) abort.complete();
          throw TimeoutException('读取响应超时');
        },
      );
      if ((response.statusCode == 429 || response.statusCode == 503) &&
          attempt < maxRetries) {
        attempt++;
        final delayMs = 600 * (1 << (attempt - 1));
        await _sleepWithCancel(Duration(milliseconds: delayMs), cancelToken);
        continue;
      }
      return response;
    } catch (error) {
      throw mapNetworkError(providerLabel, error, cancelToken: cancelToken);
    } finally {
      await cancelSub?.cancel();
    }
  }
}

Future<void> _sleepWithCancel(
  Duration duration,
  BackupCancelToken? cancelToken,
) async {
  if (cancelToken == null) {
    await Future<void>.delayed(duration);
    return;
  }
  await Future.any([Future<void>.delayed(duration), cancelToken.onCancel]);
  cancelToken.throwIfCancelled();
}

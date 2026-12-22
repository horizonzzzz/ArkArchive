/// 本机 IPC 与 MCP 服务共享的协议常量、错误模型与 NDJSON 帧编解码。
///
/// 桌面端 Flutter 进程内的 McpIpcHost 必须与这里的常量、帧字段和默认路径约定保持一致。
library;

import 'dart:convert';
import 'dart:typed_data';

/// 本机 IPC 协议名，用于握手时拒绝无关的本机连接。
const String kIpcProtocolName = 'arkarchive-mcp-ipc';

/// 本机 IPC 接口版本。主版本不同视为不兼容，只允许诊断。
const String kIpcApiVersion = '1.0.0';

/// MCP 服务端实现的协议版本（MCP 2025-11-25）。
const String kMcpProtocolVersion = '2025-11-25';

const String kServerName = 'arkarchive-mcp';
const String kServerVersion = '1.0.0';

/// 默认 socket 文件名、实例发现文件名与应用数据目录名。
const String kIpcSocketFileName = 'arkarchive-mcp.sock';
const String kIpcEndpointFileName = 'arkarchive-mcp.endpoint.json';
const String kIpcAppDataDirectoryName = 'arknights_story_player';

/// 本机 IPC 与环境变量覆盖项。
const String kIpcSocketEnvVar = 'ARKARCHIVE_MCP_SOCKET';
const String kIpcTokenEnvVar = 'ARKARCHIVE_MCP_TOKEN';

/// 结构化错误码。宿主可以使用自己更细的错误码，客户端对未知错误码原样透传。
abstract final class ArkErrorCode {
  static const String appNotRunning = 'APP_NOT_RUNNING';
  static const String versionMismatch = 'VERSION_MISMATCH';
  static const String unauthorized = 'UNAUTHORIZED';
  static const String invalidArgument = 'INVALID_ARGUMENT';
  static const String hostDisconnected = 'HOST_DISCONNECTED';
  static const String hostTimeout = 'HOST_TIMEOUT';
  static const String cancelled = 'CANCELLED';
  static const String hostProtocolError = 'HOST_PROTOCOL_ERROR';
  static const String internalError = 'INTERNAL_ERROR';

  /// 以下错误码通常由桌面应用宿主返回，客户端原样透传。
  static const String notAuthorized = 'NOT_AUTHORIZED';
  static const String revisionConflict = 'REVISION_CONFLICT';
  static const String assetMissing = 'ASSET_MISSING';
  static const String routeUnreachable = 'ROUTE_UNREACHABLE';
  static const String sessionNotFound = 'SESSION_NOT_FOUND';
  static const String jobNotFound = 'JOB_NOT_FOUND';
  static const String reportStale = 'REPORT_STALE';
}

/// 本机 IPC 调用失败的统一异常。字段与宿主返回的错误对象及 MCP 结构化错误对应。
class IpcException implements Exception {
  const IpcException(
    this.code,
    this.message, {
    this.hint,
    this.retryable = false,
    this.details,
  });

  /// 从宿主错误对象解析；兼容 `hint` 与 `suggestedAction` 两种建议动作字段。
  factory IpcException.fromJson(
    Object? json, {
    String fallbackCode = ArkErrorCode.hostProtocolError,
  }) {
    if (json is! Map) {
      return IpcException(fallbackCode, '宿主返回了无法识别的错误格式：$json');
    }
    final code = json['code'];
    final message = json['message'];
    final hint = json['hint'] ?? json['suggestedAction'];
    final retryable = json['retryable'];
    final details = json['details'];
    return IpcException(
      code is String && code.isNotEmpty ? code : fallbackCode,
      message is String && message.isNotEmpty ? message : '宿主返回了未说明的错误',
      hint: hint is String && hint.isNotEmpty ? hint : null,
      retryable: retryable == true,
      details: details,
    );
  }

  final String code;
  final String message;
  final String? hint;
  final bool retryable;
  final Object? details;

  @override
  String toString() => 'IpcException($code): $message';
}

/// 取语义化版本字符串的主版本号；无法解析时返回 null。
int? majorVersionOf(String version) {
  final match = RegExp(r'^\s*(\d+)').firstMatch(version);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// 主版本一致才视为接口兼容，避免小版本新增字段导致连接不可用。
bool isApiVersionCompatible(String hostApiVersion) {
  return majorVersionOf(hostApiVersion) == majorVersionOf(kIpcApiVersion);
}

/// 单帧 JSON 解码结果：有效消息或格式错误。
sealed class JsonFrameEvent {
  const JsonFrameEvent();
}

class JsonFrameMessage extends JsonFrameEvent {
  const JsonFrameMessage(this.message);

  final Map<String, dynamic> message;
}

class JsonFrameMalformed extends JsonFrameEvent {
  const JsonFrameMalformed(this.error);

  final String error;
}

/// 同时识别按行分隔的 JSON-RPC（NDJSON）与可选的 `Content-Length` 帧头。
///
/// MCP stdio 规范使用换行分隔的 JSON-RPC 2.0 消息；部分客户端会发送 LSP 风格的
/// `Content-Length` 帧头，这里逐帧自动识别，二者可以混合出现。畸形帧作为独立事件返回，
/// 不中断后续帧的解析。
class JsonFrameDecoder {
  static const List<int> _contentLengthHeader = [
    99, 111, 110, 116, 101, 110, 116, 45, 108, 101, 110, 103, 116, 104, 58, // "content-length:"
  ];

  final List<int> _buffer = <int>[];

  /// 追加一段字节流，返回已经完整解出的帧事件。
  List<JsonFrameEvent> add(List<int> chunk) {
    if (chunk.isNotEmpty) {
      _buffer.addAll(chunk);
    }
    final events = <JsonFrameEvent>[];
    while (_buffer.isNotEmpty) {
      final mode = _detectFrameMode();
      if (mode == _FrameMode.needMore) break;
      if (mode == _FrameMode.contentLength) {
        final event = _readContentLengthFrame();
        if (event == null) break;
        events.add(event);
      } else {
        final event = _readLineFrame();
        if (event == null) break;
        events.add(event);
      }
    }
    return events;
  }

  _FrameMode _detectFrameMode() {
    var start = 0;
    while (start < _buffer.length && _isWhitespace(_buffer[start])) {
      start++;
    }
    if (start >= _buffer.length) {
      // 只有空白的缓冲可以直接丢弃，避免无限等待。
      _buffer.clear();
      return _FrameMode.needMore;
    }
    final remaining = _buffer.length - start;
    final compareLength = remaining < _contentLengthHeader.length
        ? remaining
        : _contentLengthHeader.length;
    var matchesPrefix = true;
    for (var i = 0; i < compareLength; i++) {
      var byte = _buffer[start + i];
      if (byte >= 65 && byte <= 90) byte += 32; // ASCII 大写转小写
      if (byte != _contentLengthHeader[i]) {
        matchesPrefix = false;
        break;
      }
    }
    if (matchesPrefix) {
      return remaining < _contentLengthHeader.length
          ? _FrameMode.needMore
          : _FrameMode.contentLength;
    }
    return _FrameMode.line;
  }

  JsonFrameEvent? _readLineFrame() {
    var newline = -1;
    for (var i = 0; i < _buffer.length; i++) {
      if (_buffer[i] == 10) {
        newline = i;
        break;
      }
    }
    if (newline < 0) return null;
    var end = newline;
    if (end > 0 && _buffer[end - 1] == 13) end--;
    final lineBytes = _buffer.sublist(0, end);
    _buffer.removeRange(0, newline + 1);
    final line = utf8.decode(lineBytes, allowMalformed: true).trim();
    if (line.isEmpty) return const JsonFrameMalformed('空帧');
    return _decodeJsonFrame(line);
  }

  JsonFrameEvent? _readContentLengthFrame() {
    var headerEnd = -1;
    var separatorLength = 0;
    for (var i = 0; i < _buffer.length; i++) {
      if (_buffer[i] == 10) {
        final next = i + 1;
        if (next < _buffer.length && _buffer[next] == 10) {
          headerEnd = i;
          separatorLength = 1;
          break;
        }
        if (next + 1 < _buffer.length && _buffer[next] == 13 && _buffer[next + 1] == 10) {
          headerEnd = i;
          separatorLength = 2;
          break;
        }
      }
    }
    if (headerEnd < 0) return null;
    final headerText = utf8.decode(_buffer.sublist(0, headerEnd), allowMalformed: true);
    var contentLength = -1;
    for (final rawLine in headerText.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      final colon = line.indexOf(':');
      if (colon < 0) continue;
      final name = line.substring(0, colon).trim().toLowerCase();
      if (name == 'content-length') {
        contentLength = int.tryParse(line.substring(colon + 1).trim()) ?? -1;
      }
    }
    if (contentLength < 0) {
      _buffer.removeRange(0, headerEnd + 1 + separatorLength);
      return const JsonFrameMalformed('Content-Length 帧头缺失或无效');
    }
    final bodyStart = headerEnd + 1 + separatorLength;
    if (_buffer.length < bodyStart + contentLength) return null;
    final bodyBytes = _buffer.sublist(bodyStart, bodyStart + contentLength);
    _buffer.removeRange(0, bodyStart + contentLength);
    final body = utf8.decode(bodyBytes, allowMalformed: true).trim();
    if (body.isEmpty) return const JsonFrameMalformed('空帧');
    return _decodeJsonFrame(body);
  }

  JsonFrameEvent _decodeJsonFrame(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        return JsonFrameMessage(Map<String, dynamic>.from(decoded));
      }
      return const JsonFrameMalformed('帧内容不是 JSON 对象');
    } on FormatException catch (error) {
      return JsonFrameMalformed(error.message);
    }
  }

  static bool _isWhitespace(int byte) {
    return byte == 10 || byte == 13 || byte == 32 || byte == 9;
  }
}

enum _FrameMode { line, contentLength, needMore }

/// 把对象编码为单行 NDJSON 字节（UTF-8，末尾带 `\n`），中文不转义。
Uint8List encodeNdjsonFrame(Map<String, dynamic> message) {
  return Uint8List.fromList(utf8.encode('${jsonEncode(message)}\n'));
}

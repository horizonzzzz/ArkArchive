import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'ai_settings.dart';
import 'chat_model_adapter.dart';

/// 生成图片允许的最大体积。
const int maxGeneratedImageBytes = 32 * 1024 * 1024;

/// 下载重定向最大跳数。
const int maxImageDownloadRedirects = 5;

const Set<int> _redirectStatusCodes = {301, 302, 303, 307, 308};

/// 图片用途分类。
enum ImageUsageKind { background, cg, character, prop }

/// 参考图来源。
enum ImageReferenceSource { userAttachment, importedAsset, officialAsset }

/// 生图接口模式。
enum ImageGenMode { generations, edits }

/// 图片提议状态。
enum ImageProposalStatus {
  pending,
  inFlight,
  completed,
  rejected,
  expired,
  failed,
  downloadFailed,
  unknownBilling,
  cancelled,
}

/// 生图失败分类，供对话模型向用户解释并给出下一步建议。
enum ImageGenFailureCategory {
  unsupportedParam,
  contentPolicy,
  auth,
  rateLimit,
  serverError,
  network,
  timeout,
  validation,
  cancelled,
}

/// 下载链接放行校验函数类型（默认使用 [AiEndpointValidator.validateImageDownloadUrl]）。
typedef ImageDownloadUrlValidator =
    DownloadUrlDecision Function(
      Uri url, {
      Uri? configuredImageBaseUrl,
      bool allowLanHttp,
    });

/// 生图服务本地校验错误。
class ImageGenException implements Exception {
  const ImageGenException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'ImageGenException($code): $message';
}

/// 参考图输入；创建提议时会补齐字节、格式与 SHA-256。
class ImageReferenceInput {
  const ImageReferenceInput({
    required this.sourceType,
    required this.refId,
    this.label = '',
    this.role = 'reference',
    this.width,
    this.height,
    this.sha256,
    this.mimeType,
    this.bytes,
  });

  final ImageReferenceSource sourceType;
  final String refId;
  final String label;
  final String role;
  final int? width;
  final int? height;
  final String? sha256;
  final String? mimeType;
  final Uint8List? bytes;

  ImageReferenceInput copyWith({
    String? sha256,
    String? mimeType,
    Uint8List? bytes,
  }) => ImageReferenceInput(
    sourceType: sourceType,
    refId: refId,
    label: label,
    role: role,
    width: width,
    height: height,
    sha256: sha256 ?? this.sha256,
    mimeType: mimeType ?? this.mimeType,
    bytes: bytes ?? this.bytes,
  );
}

/// 生图提议；只存在于本地，绝不代表用户已确认发送。
class ImageProposal {
  ImageProposal({
    required this.proposalId,
    required this.sessionId,
    required this.projectRevision,
    required this.configVersion,
    required this.targetBeatRef,
    required this.usage,
    required this.prompt,
    required this.size,
    required this.count,
    required this.quality,
    required this.transparentRequested,
    required this.mode,
    required List<ImageReferenceInput> references,
    required this.serviceBaseUrl,
    required this.serviceDomain,
    required this.modelId,
    required this.estimatedCostNote,
    required this.confirmationFingerprint,
    required this.createdAt,
    required this.expiresAt,
    required this.status,
    this.transparentFallbackNote,
  }) : references = List.unmodifiable(references);

  final String proposalId;
  final String sessionId;
  final int projectRevision;
  final int configVersion;
  final String targetBeatRef;
  final ImageUsageKind usage;
  final String prompt;
  final String size;
  final int count;
  final String? quality;
  final bool transparentRequested;
  final String? transparentFallbackNote;
  final ImageGenMode mode;
  final List<ImageReferenceInput> references;
  final String serviceBaseUrl;
  final String serviceDomain;
  final String modelId;
  final String estimatedCostNote;
  final String confirmationFingerprint;
  final DateTime createdAt;
  final DateTime expiresAt;
  final ImageProposalStatus status;
}

/// 已清理元数据的生成图片。
class GeneratedImage {
  const GeneratedImage({
    required this.bytes,
    required this.sha256,
    required this.mimeType,
    this.sourceUrl,
  });

  final Uint8List bytes;
  final String sha256;
  final String mimeType;
  final String? sourceUrl;
}

/// 结构化生图失败信息。
class ImageGenFailure {
  const ImageGenFailure({
    required this.errorCode,
    required this.sanitizedMessage,
    required this.category,
    this.statusCode,
  });

  final int? statusCode;
  final String errorCode;
  final String sanitizedMessage;
  final ImageGenFailureCategory category;
}

/// 生图执行结果。
class ImageGenResult {
  const ImageGenResult({
    required this.success,
    required this.proposal,
    this.images = const [],
    this.failure,
    this.requestId,
    this.usage,
  });

  final bool success;
  final ImageProposal? proposal;
  final List<GeneratedImage> images;
  final ImageGenFailure? failure;
  final String? requestId;
  final Map<String, Object?>? usage;

  ImageGenResult _withCategory(ImageGenFailureCategory category) {
    final current = failure;
    if (current == null) return this;
    return ImageGenResult(
      success: success,
      proposal: proposal,
      images: images,
      requestId: requestId,
      usage: usage,
      failure: ImageGenFailure(
        statusCode: current.statusCode,
        errorCode: current.errorCode,
        sanitizedMessage: current.sanitizedMessage,
        category: category,
      ),
    );
  }
}

/// 生图与下载共用的取消令牌。
class ImageCancellationToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

/// 检测已支持图片格式的 MIME 类型，未知格式返回 null。
String? detectImageMimeType(Uint8List bytes) {
  if (_isPng(bytes)) return 'image/png';
  if (_isJpeg(bytes)) return 'image/jpeg';
  if (_isWebP(bytes)) return 'image/webp';
  return null;
}

bool _isPng(Uint8List bytes) {
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length < signature.length) return false;
  for (var i = 0; i < signature.length; i++) {
    if (bytes[i] != signature[i]) return false;
  }
  return true;
}

bool _isJpeg(Uint8List bytes) =>
    bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8;

bool _isWebP(Uint8List bytes) {
  if (bytes.length < 12) return false;
  return bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50;
}

/// 清理图片元数据：PNG 剔除文本/EXIF 块，JPEG 剔除 APP1/APP13/COM 段。
///
/// 未识别的格式或结构异常的输入会返回原字节的安全副本，避免破坏图像。
Uint8List stripImageMetadata(Uint8List bytes) {
  if (_isPng(bytes)) return _stripPngMetadata(bytes);
  if (_isJpeg(bytes)) return _stripJpegMetadata(bytes);
  return Uint8List.fromList(bytes);
}

Uint8List _stripPngMetadata(Uint8List bytes) {
  const strippedTypes = {'tEXt', 'zTXt', 'iTXt', 'eXIf'};
  final out = BytesBuilder(copy: false);
  out.add(bytes.sublist(0, 8));
  var offset = 8;
  while (offset < bytes.length) {
    if (offset + 12 > bytes.length) {
      return Uint8List.fromList(bytes);
    }
    final length =
        (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    final typeStart = offset + 4;
    final chunkEnd = offset + 12 + length;
    if (length < 0 || chunkEnd > bytes.length) {
      return Uint8List.fromList(bytes);
    }
    final type = String.fromCharCodes(bytes.sublist(typeStart, typeStart + 4));
    if (!strippedTypes.contains(type)) {
      out.add(bytes.sublist(offset, chunkEnd));
    }
    offset = chunkEnd;
  }
  return out.takeBytes();
}

Uint8List _stripJpegMetadata(Uint8List bytes) {
  final out = BytesBuilder(copy: false);
  out.add(bytes.sublist(0, 2));
  var offset = 2;
  while (offset < bytes.length) {
    if (bytes[offset] != 0xFF) {
      return Uint8List.fromList(bytes);
    }
    final markerStart = offset;
    while (offset < bytes.length && bytes[offset] == 0xFF) {
      offset++;
    }
    if (offset >= bytes.length) {
      return Uint8List.fromList(bytes);
    }
    final marker = bytes[offset];
    offset++;
    if (marker == 0xD9) {
      out.add(bytes.sublist(markerStart, offset));
      out.add(bytes.sublist(offset));
      return out.takeBytes();
    }
    if (marker == 0xDA) {
      // SOS 后紧跟压缩数据，必须整体保留，避免误删图像内容。
      out.add(bytes.sublist(markerStart));
      return out.takeBytes();
    }
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      out.add(bytes.sublist(markerStart, offset));
      continue;
    }
    if (offset + 2 > bytes.length) {
      return Uint8List.fromList(bytes);
    }
    final segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
    if (segmentLength < 2) {
      return Uint8List.fromList(bytes);
    }
    final segmentEnd = offset + segmentLength;
    if (segmentEnd > bytes.length) {
      return Uint8List.fromList(bytes);
    }
    final shouldStrip =
        marker == 0xE1 || marker == 0xED || marker == 0xFE;
    if (!shouldStrip) {
      out.add(bytes.sublist(markerStart, segmentEnd));
    }
    offset = segmentEnd;
  }
  return out.takeBytes();
}

class _CancelledException implements Exception {
  const _CancelledException();
}

class _DownloadFailure implements Exception {
  const _DownloadFailure(
    this.uri,
    this.statusCode,
    this.reason,
    this.category,
  );

  final Uri uri;
  final int? statusCode;
  final String reason;
  final ImageGenFailureCategory category;

  String get sanitizedMessage {
    final host = uri.host.isEmpty ? '未知主机' : uri.host;
    if (statusCode != null) {
      return '图片下载失败（主机：$host，HTTP 状态码：$statusCode）：$reason';
    }
    return '图片下载失败（主机：$host）：$reason';
  }
}

class _RawHttpResponse {
  const _RawHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyBytes,
  });

  final int statusCode;
  final Map<String, String> headers;
  final Uint8List bodyBytes;
}

class _ProposalDraft {
  const _ProposalDraft({
    required this.serviceBaseUrl,
    required this.serviceDomain,
    required this.modelId,
    required this.prompt,
    required this.size,
    required this.count,
    required this.quality,
    required this.mode,
    required this.transparentRequested,
    required this.transparentFallbackNote,
    required this.references,
    required this.fingerprint,
  });

  final String serviceBaseUrl;
  final String serviceDomain;
  final String modelId;
  final String prompt;
  final String size;
  final int count;
  final String? quality;
  final ImageGenMode mode;
  final bool transparentRequested;
  final String? transparentFallbackNote;
  final List<ImageReferenceInput> references;
  final String fingerprint;
}

/// OpenAI 兼容生图服务：强确认门控、协议适配与安全下载。
class ImageGenService {
  ImageGenService({
    http.Client Function()? clientFactory,
    Future<Uint8List?> Function(String refId)? resolveOfficialAsset,
    DateTime Function()? clock,
    this.proposalTtl = const Duration(minutes: 10),
    this.requestTimeout = const Duration(seconds: 60),
    this.downloadTimeout = const Duration(seconds: 30),
    ImageDownloadUrlValidator? downloadUrlValidator,
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _assetResolver = resolveOfficialAsset,
       _clock = clock ?? DateTime.now,
       _downloadUrlValidator =
           downloadUrlValidator ??
           ((url, {configuredImageBaseUrl, allowLanHttp = false}) =>
               AiEndpointValidator.validateImageDownloadUrl(
                 url,
                 configuredImageBaseUrl: configuredImageBaseUrl,
                 allowLanHttp: allowLanHttp,
               ));

  final http.Client Function() _clientFactory;
  final Future<Uint8List?> Function(String refId)? _assetResolver;
  final DateTime Function() _clock;
  final Duration proposalTtl;
  final Duration requestTimeout;
  final Duration downloadTimeout;
  final ImageDownloadUrlValidator _downloadUrlValidator;

  final Map<String, ImageProposal> _proposals = {};
  final Set<String> _usedRequestIds = {};
  final Map<String, List<String>> _pendingDownloadUrls = {};
  final Map<String, List<GeneratedImage>> _partialImages = {};
  final Map<String, Map<String, Object?>?> _lastUsage = {};
  int _proposalCounter = 0;

  /// 获取当前提议状态快照。
  ImageProposal? proposalById(String proposalId) => _proposals[proposalId];

  /// 拉取生图服务提供的 `/models` 模型列表；不创建提议，也不修改服务状态。
  Future<ModelDiscoveryResult> discoverModels({
    required AiImageConfig config,
    required String apiKey,
    ImageCancellationToken? cancelToken,
  }) async {
    final validation = AiEndpointValidator.normalizeImageBaseUrl(
      config.baseUrl,
      allowLanHttp: config.allowLanHttp,
    );
    final aiCancel = cancelToken == null ? null : AiCancelToken();
    void onCancel() => aiCancel?.cancel();
    cancelToken?.addListener(onCancel);
    try {
      return await fetchOpenAiCompatibleModels(
        validation: validation,
        currentModelId: config.modelId,
        apiKey: apiKey,
        innerClient:
            validation.isValid && (validation.modelsUrl?.isNotEmpty ?? false)
            ? _clientFactory()
            : null,
        cancelToken: aiCancel,
        timeout: downloadTimeout,
        selectPreferredChatModel: false,
      );
    } finally {
      cancelToken?.removeListener(onCancel);
    }
  }

  /// 创建本地提议；此方法绝不发起任何网络请求（官方素材解析除外）。
  Future<ImageProposal> createProposal({
    required String sessionId,
    required int projectRevision,
    required int configVersion,
    required String targetBeatRef,
    required ImageUsageKind usage,
    required String prompt,
    required String size,
    required int count,
    required AiImageConfig imageConfig,
    String? quality,
    List<ImageReferenceInput> references = const [],
    String? estimatedCostNote,
    Duration? ttl,
  }) async {
    final draft = await _buildDraft(
      sessionId: sessionId,
      projectRevision: projectRevision,
      targetBeatRef: targetBeatRef,
      usage: usage,
      prompt: prompt,
      size: size,
      count: count,
      quality: quality,
      references: references,
      imageConfig: imageConfig,
    );
    final now = _clock();
    final proposalId =
        'proposal_${now.microsecondsSinceEpoch}_${_proposalCounter++}';
    final proposal = ImageProposal(
      proposalId: proposalId,
      sessionId: sessionId,
      projectRevision: projectRevision,
      configVersion: configVersion,
      targetBeatRef: targetBeatRef,
      usage: usage,
      prompt: draft.prompt,
      size: draft.size,
      count: draft.count,
      quality: draft.quality,
      transparentRequested: draft.transparentRequested,
      transparentFallbackNote: draft.transparentFallbackNote,
      mode: draft.mode,
      references: draft.references,
      serviceBaseUrl: draft.serviceBaseUrl,
      serviceDomain: draft.serviceDomain,
      modelId: draft.modelId,
      estimatedCostNote: estimatedCostNote ?? '以服务商实际计费为准',
      confirmationFingerprint: draft.fingerprint,
      createdAt: now,
      expiresAt: now.add(ttl ?? proposalTtl),
      status: ImageProposalStatus.pending,
    );
    _proposals[proposalId] = proposal;
    return proposal;
  }

  /// 修改待确认提议并重新计算确认指纹；状态保持 pending。
  Future<ImageProposal> updateProposal(
    String proposalId, {
    String? prompt,
    String? size,
    int? count,
    String? quality,
    List<ImageReferenceInput>? references,
    required AiImageConfig imageConfig,
    int? configVersion,
  }) async {
    final existing = _proposals[proposalId];
    if (existing == null) {
      throw const ImageGenException('PROPOSAL_NOT_FOUND', '生图提议不存在');
    }
    if (existing.status != ImageProposalStatus.pending) {
      throw const ImageGenException('PROPOSAL_NOT_PENDING', '仅待确认的提议可以修改');
    }
    final draft = await _buildDraft(
      sessionId: existing.sessionId,
      projectRevision: existing.projectRevision,
      targetBeatRef: existing.targetBeatRef,
      usage: existing.usage,
      prompt: prompt ?? existing.prompt,
      size: size ?? existing.size,
      count: count ?? existing.count,
      quality: quality ?? existing.quality,
      references: references ?? existing.references,
      imageConfig: imageConfig,
    );
    final current = _proposals[proposalId];
    if (current == null || current.status != ImageProposalStatus.pending) {
      throw const ImageGenException('PROPOSAL_NOT_PENDING', '仅待确认的提议可以修改');
    }
    final updated = ImageProposal(
      proposalId: existing.proposalId,
      sessionId: existing.sessionId,
      projectRevision: existing.projectRevision,
      configVersion: configVersion ?? existing.configVersion,
      targetBeatRef: existing.targetBeatRef,
      usage: existing.usage,
      prompt: draft.prompt,
      size: draft.size,
      count: draft.count,
      quality: draft.quality,
      transparentRequested: draft.transparentRequested,
      transparentFallbackNote: draft.transparentFallbackNote,
      mode: draft.mode,
      references: draft.references,
      serviceBaseUrl: draft.serviceBaseUrl,
      serviceDomain: draft.serviceDomain,
      modelId: draft.modelId,
      estimatedCostNote: existing.estimatedCostNote,
      confirmationFingerprint: draft.fingerprint,
      createdAt: existing.createdAt,
      expiresAt: existing.expiresAt,
      status: ImageProposalStatus.pending,
    );
    _proposals[proposalId] = updated;
    return updated;
  }

  /// 拒绝提议，后续无法再确认发送。
  bool rejectProposal(String proposalId) {
    final existing = _proposals[proposalId];
    if (existing == null || existing.status != ImageProposalStatus.pending) {
      return false;
    }
    _proposals[proposalId] = _copyWithStatus(
      existing,
      ImageProposalStatus.rejected,
    );
    return true;
  }

  /// 使提议过期，后续无法再确认发送。
  bool expireProposal(String proposalId) {
    final existing = _proposals[proposalId];
    if (existing == null || existing.status != ImageProposalStatus.pending) {
      return false;
    }
    _proposals[proposalId] = _copyWithStatus(
      existing,
      ImageProposalStatus.expired,
    );
    return true;
  }

  /// 用户显式确认后执行一次生图请求；任何校验不通过均为 0 次 HTTP。
  Future<ImageGenResult> confirmAndGenerate({
    required String proposalId,
    required String confirmationFingerprint,
    required String requestId,
    required String currentSessionId,
    required int currentProjectRevision,
    required int currentConfigVersion,
    required AiImageConfig imageConfig,
    required String imageApiKey,
    ImageCancellationToken? cancellationToken,
  }) async {
    final existing = _proposals[proposalId];
    if (existing == null) {
      return _rejected(
        null,
        'PROPOSAL_NOT_FOUND',
        '生图提议不存在',
        requestId: requestId,
      );
    }
    if (existing.status != ImageProposalStatus.pending) {
      return _rejected(
        existing,
        'PROPOSAL_NOT_PENDING',
        '提议当前状态为 ${existing.status.name}，无法再次确认发送',
        requestId: requestId,
      );
    }
    if (!_clock().isBefore(existing.expiresAt)) {
      final expired = _copyWithStatus(existing, ImageProposalStatus.expired);
      _proposals[proposalId] = expired;
      return _rejected(
        expired,
        'PROPOSAL_EXPIRED',
        '生图提议已过期，请重新创建',
        requestId: requestId,
      );
    }
    if (currentSessionId != existing.sessionId) {
      return _rejected(
        existing,
        'SESSION_CHANGED',
        '会话已变更，请重新创建提议',
        requestId: requestId,
      );
    }
    if (currentProjectRevision != existing.projectRevision) {
      return _rejected(
        existing,
        'PROJECT_REVISION_CHANGED',
        '项目版本已变更，请重新创建提议',
        requestId: requestId,
      );
    }
    if (currentConfigVersion != existing.configVersion) {
      return _rejected(
        existing,
        'CONFIG_VERSION_CHANGED',
        'AI 配置已变更，请重新创建提议',
        requestId: requestId,
      );
    }
    if (!imageConfig.enabled) {
      return _rejected(
        existing,
        'IMAGE_SERVICE_DISABLED',
        '生图服务未启用',
        requestId: requestId,
      );
    }
    final normalized = AiEndpointValidator.normalizeImageBaseUrl(
      imageConfig.baseUrl,
      allowLanHttp: imageConfig.allowLanHttp,
    );
    if (!normalized.isValid) {
      return _rejected(
        existing,
        'INVALID_SERVICE_URL',
        normalized.error ?? '生图服务地址无效',
        requestId: requestId,
      );
    }
    if (normalized.baseUrl != existing.serviceBaseUrl ||
        imageConfig.modelId.trim() != existing.modelId) {
      return _rejected(
        existing,
        'FINGERPRINT_MISMATCH',
        '生图服务配置已变更，确认指纹失效',
        requestId: requestId,
      );
    }
    if (existing.mode == ImageGenMode.edits && !imageConfig.supportsEdits) {
      return _rejected(
        existing,
        'EDITS_NOT_SUPPORTED',
        '当前模型不支持参考图生图',
        requestId: requestId,
      );
    }
    if (confirmationFingerprint != existing.confirmationFingerprint ||
        confirmationFingerprint != _fingerprintOf(existing)) {
      return _rejected(
        existing,
        'FINGERPRINT_MISMATCH',
        '确认指纹不匹配，提议内容可能已变更',
        requestId: requestId,
      );
    }
    if (requestId.trim().isEmpty) {
      return _rejected(
        existing,
        'INVALID_REQUEST_ID',
        '请求标识不能为空',
        requestId: requestId,
      );
    }
    if (_usedRequestIds.contains(requestId)) {
      return _rejected(
        existing,
        'REQUEST_ID_REUSED',
        '请求标识已被使用，拒绝重复提交',
        requestId: requestId,
      );
    }
    if (cancellationToken?.isCancelled ?? false) {
      final cancelled = _copyWithStatus(
        existing,
        ImageProposalStatus.cancelled,
      );
      _proposals[proposalId] = cancelled;
      return _rejected(
        cancelled,
        'CANCELLED',
        '已取消生图',
        requestId: requestId,
      )._withCategory(ImageGenFailureCategory.cancelled);
    }

    // 同步完成状态切换与 requestId 占位，确保并发双击只发出一次请求。
    _usedRequestIds.add(requestId);
    final inFlight = _copyWithStatus(
      existing,
      ImageProposalStatus.inFlight,
    );
    _proposals[proposalId] = inFlight;

    final request = _buildHttpRequest(
      proposal: inFlight,
      imageConfig: imageConfig,
      imageApiKey: imageApiKey,
    );

    _RawHttpResponse response;
    try {
      response = await _sendHttpRequest(
        request,
        timeout: requestTimeout,
        token: cancellationToken,
      );
    } on _CancelledException {
      final cancelled = _copyWithStatus(
        inFlight,
        ImageProposalStatus.cancelled,
      );
      _proposals[proposalId] = cancelled;
      return _rejected(
        cancelled,
        'CANCELLED',
        '已取消生图',
        requestId: requestId,
      )._withCategory(ImageGenFailureCategory.cancelled);
    } on TimeoutException {
      final unknown = _copyWithStatus(
        inFlight,
        ImageProposalStatus.unknownBilling,
      );
      _proposals[proposalId] = unknown;
      return ImageGenResult(
        success: false,
        proposal: unknown,
        requestId: requestId,
        failure: const ImageGenFailure(
          errorCode: 'UNKNOWN_BILLING',
          sanitizedMessage: '请求超时，结果未知，可能已计费，请勿重复提交。',
          category: ImageGenFailureCategory.timeout,
        ),
      );
    } catch (_) {
      if (cancellationToken?.isCancelled ?? false) {
        final cancelled = _copyWithStatus(
          inFlight,
          ImageProposalStatus.cancelled,
        );
        _proposals[proposalId] = cancelled;
        return _rejected(
          cancelled,
          'CANCELLED',
          '已取消生图',
          requestId: requestId,
        )._withCategory(ImageGenFailureCategory.cancelled);
      }
      final unknown = _copyWithStatus(
        inFlight,
        ImageProposalStatus.unknownBilling,
      );
      _proposals[proposalId] = unknown;
      return ImageGenResult(
        success: false,
        proposal: unknown,
        requestId: requestId,
        failure: const ImageGenFailure(
          errorCode: 'UNKNOWN_BILLING',
          sanitizedMessage: '连接中断，结果未知，可能已计费，请勿重复提交。',
          category: ImageGenFailureCategory.network,
        ),
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final failure = _parseHttpFailure(
        response.statusCode,
        response.bodyBytes,
        imageApiKey,
      );
      final failed = _copyWithStatus(inFlight, ImageProposalStatus.failed);
      _proposals[proposalId] = failed;
      return ImageGenResult(
        success: false,
        proposal: failed,
        requestId: requestId,
        failure: failure,
      );
    }

    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } catch (_) {
      decoded = null;
    }
    if (decoded is! Map) {
      final failed = _copyWithStatus(inFlight, ImageProposalStatus.failed);
      _proposals[proposalId] = failed;
      return ImageGenResult(
        success: false,
        proposal: failed,
        requestId: requestId,
        failure: const ImageGenFailure(
          errorCode: 'INVALID_RESPONSE',
          sanitizedMessage: '生图服务返回了无法解析的响应',
          category: ImageGenFailureCategory.serverError,
        ),
      );
    }

    final usageRaw = decoded['usage'];
    final Map<String, Object?>? usage = usageRaw is Map
        ? Map<String, Object?>.from(usageRaw)
        : null;
    _lastUsage[proposalId] = usage;

    final data = decoded['data'];
    if (data is! List) {
      final failed = _copyWithStatus(inFlight, ImageProposalStatus.failed);
      _proposals[proposalId] = failed;
      return ImageGenResult(
        success: false,
        proposal: failed,
        requestId: requestId,
        failure: const ImageGenFailure(
          errorCode: 'INVALID_RESPONSE',
          sanitizedMessage: '生图服务响应缺少 data 列表',
          category: ImageGenFailureCategory.serverError,
        ),
      );
    }

    final images = <GeneratedImage>[];
    final urls = <String>[];
    for (final item in data) {
      if (item is! Map) continue;
      final b64Raw = item['b64_json'];
      if (b64Raw is String && b64Raw.trim().isNotEmpty) {
        final payload = _stripDataUrlPrefix(b64Raw.trim());
        Uint8List bytes;
        try {
          bytes = base64Decode(payload);
        } catch (_) {
          final failed = _copyWithStatus(
            inFlight,
            ImageProposalStatus.failed,
          );
          _proposals[proposalId] = failed;
          return ImageGenResult(
            success: false,
            proposal: failed,
            requestId: requestId,
            failure: const ImageGenFailure(
              errorCode: 'INVALID_IMAGE_DATA',
              sanitizedMessage: '生成图片的 base64 数据无效',
              category: ImageGenFailureCategory.serverError,
            ),
          );
        }
        final validated = _validateGeneratedImage(bytes);
        if (validated == null) {
          final failed = _copyWithStatus(
            inFlight,
            ImageProposalStatus.failed,
          );
          _proposals[proposalId] = failed;
          return ImageGenResult(
            success: false,
            proposal: failed,
            requestId: requestId,
            failure: const ImageGenFailure(
              errorCode: 'INVALID_IMAGE_DATA',
              sanitizedMessage: '生成图片格式不受支持或体积超过 32 MiB 限制',
              category: ImageGenFailureCategory.serverError,
            ),
          );
        }
        images.add(validated);
        continue;
      }
      final urlRaw = item['url'];
      if (urlRaw is String && urlRaw.trim().isNotEmpty) {
        urls.add(urlRaw.trim());
      }
    }

    if (images.isEmpty && urls.isEmpty) {
      final failed = _copyWithStatus(inFlight, ImageProposalStatus.failed);
      _proposals[proposalId] = failed;
      return ImageGenResult(
        success: false,
        proposal: failed,
        requestId: requestId,
        failure: const ImageGenFailure(
          errorCode: 'EMPTY_RESPONSE',
          sanitizedMessage: '生图服务未返回任何图片',
          category: ImageGenFailureCategory.serverError,
        ),
      );
    }

    if (urls.isNotEmpty) {
      try {
        final downloaded = <GeneratedImage>[];
        for (final url in urls) {
          downloaded.add(
            await _downloadImageUrl(
              url,
              proposal: inFlight,
              imageConfig: imageConfig,
              imageApiKey: imageApiKey,
              token: cancellationToken,
            ),
          );
        }
        images.addAll(downloaded);
      } on _CancelledException {
        _pendingDownloadUrls.remove(proposalId);
        _partialImages.remove(proposalId);
        final cancelled = _copyWithStatus(
          inFlight,
          ImageProposalStatus.cancelled,
        );
        _proposals[proposalId] = cancelled;
        return _rejected(
          cancelled,
          'CANCELLED',
          '已取消生图下载',
          requestId: requestId,
        )._withCategory(ImageGenFailureCategory.cancelled);
      } on _DownloadFailure catch (failure) {
        _pendingDownloadUrls[proposalId] = List<String>.of(urls);
        _partialImages[proposalId] = List<GeneratedImage>.of(images);
        final downloadFailed = _copyWithStatus(
          inFlight,
          ImageProposalStatus.downloadFailed,
        );
        _proposals[proposalId] = downloadFailed;
        return ImageGenResult(
          success: false,
          proposal: downloadFailed,
          requestId: requestId,
          failure: ImageGenFailure(
            statusCode: failure.statusCode,
            errorCode: 'IMAGE_DOWNLOAD_FAILED',
            sanitizedMessage: failure.sanitizedMessage,
            category: failure.category,
          ),
        );
      }
    }

    final completed = _copyWithStatus(
      inFlight,
      ImageProposalStatus.completed,
    );
    _proposals[proposalId] = completed;
    _pendingDownloadUrls.remove(proposalId);
    _partialImages.remove(proposalId);
    return ImageGenResult(
      success: true,
      proposal: completed,
      images: images,
      requestId: requestId,
      usage: usage,
    );
  }

  /// 仅重试下载已生成图片的 URL，绝不重新发起计费的生图请求。
  Future<ImageGenResult> retryDownload(
    String proposalId, {
    required AiImageConfig imageConfig,
    required String imageApiKey,
    ImageCancellationToken? cancellationToken,
  }) async {
    final existing = _proposals[proposalId];
    if (existing == null) {
      return _rejected(null, 'PROPOSAL_NOT_FOUND', '生图提议不存在');
    }
    if (existing.status != ImageProposalStatus.downloadFailed) {
      return _rejected(
        existing,
        'PROPOSAL_NOT_AWAITING_DOWNLOAD',
        '该提议当前不需要重试下载',
      );
    }
    if (cancellationToken?.isCancelled ?? false) {
      final cancelled = _copyWithStatus(
        existing,
        ImageProposalStatus.cancelled,
      );
      _proposals[proposalId] = cancelled;
      return _rejected(
        cancelled,
        'CANCELLED',
        '已取消生图下载',
      )._withCategory(ImageGenFailureCategory.cancelled);
    }
    final normalized = AiEndpointValidator.normalizeImageBaseUrl(
      imageConfig.baseUrl,
      allowLanHttp: imageConfig.allowLanHttp,
    );
    if (!normalized.isValid ||
        normalized.baseUrl != existing.serviceBaseUrl) {
      return _rejected(
        existing,
        'CONFIG_CHANGED',
        '生图服务配置已变更，无法重试下载',
      );
    }
    final urls = _pendingDownloadUrls[proposalId];
    if (urls == null || urls.isEmpty) {
      return _rejected(
        existing,
        'NO_PENDING_DOWNLOAD',
        '没有待重试的图片下载地址',
      );
    }
    try {
      final downloaded = <GeneratedImage>[];
      for (final url in urls) {
        downloaded.add(
          await _downloadImageUrl(
            url,
            proposal: existing,
            imageConfig: imageConfig,
            imageApiKey: imageApiKey,
            token: cancellationToken,
          ),
        );
      }
      final images = <GeneratedImage>[
        ...?_partialImages[proposalId],
        ...downloaded,
      ];
      final completed = _copyWithStatus(
        existing,
        ImageProposalStatus.completed,
      );
      _proposals[proposalId] = completed;
      final usage = _lastUsage[proposalId];
      _pendingDownloadUrls.remove(proposalId);
      _partialImages.remove(proposalId);
      return ImageGenResult(
        success: true,
        proposal: completed,
        images: images,
        usage: usage,
      );
    } on _CancelledException {
      final cancelled = _copyWithStatus(
        existing,
        ImageProposalStatus.cancelled,
      );
      _proposals[proposalId] = cancelled;
      _pendingDownloadUrls.remove(proposalId);
      _partialImages.remove(proposalId);
      return _rejected(
        cancelled,
        'CANCELLED',
        '已取消生图下载',
      )._withCategory(ImageGenFailureCategory.cancelled);
    } on _DownloadFailure catch (failure) {
      return ImageGenResult(
        success: false,
        proposal: existing,
        failure: ImageGenFailure(
          statusCode: failure.statusCode,
          errorCode: 'IMAGE_DOWNLOAD_FAILED',
          sanitizedMessage: failure.sanitizedMessage,
          category: failure.category,
        ),
      );
    }
  }

  Future<_ProposalDraft> _buildDraft({
    required String sessionId,
    required int projectRevision,
    required String targetBeatRef,
    required ImageUsageKind usage,
    required String prompt,
    required String size,
    required int count,
    required String? quality,
    required List<ImageReferenceInput> references,
    required AiImageConfig imageConfig,
  }) async {
    final trimmedPrompt = prompt.trim();
    if (trimmedPrompt.isEmpty) {
      throw const ImageGenException('EMPTY_PROMPT', '提示词不能为空');
    }
    final trimmedSize = size.trim();
    if (trimmedSize.isEmpty) {
      throw const ImageGenException('INVALID_SIZE', '图片尺寸不能为空');
    }
    if (count < 1 || count > 10) {
      throw const ImageGenException('INVALID_COUNT', '生成数量必须在 1 到 10 之间');
    }
    final modelId = imageConfig.modelId.trim();
    if (modelId.isEmpty) {
      throw const ImageGenException('MODEL_NOT_CONFIGURED', '未配置生图模型');
    }
    final normalized = AiEndpointValidator.normalizeImageBaseUrl(
      imageConfig.baseUrl,
      allowLanHttp: imageConfig.allowLanHttp,
    );
    if (!normalized.isValid) {
      throw ImageGenException(
        'INVALID_SERVICE_URL',
        normalized.error ?? '生图服务地址无效',
      );
    }
    final trimmedQuality = quality?.trim();
    final effectiveQuality =
        trimmedQuality == null || trimmedQuality.isEmpty
        ? null
        : trimmedQuality;

    final normalizedReferences = <ImageReferenceInput>[];
    if (references.isNotEmpty) {
      if (!imageConfig.supportsEdits) {
        throw const ImageGenException(
          'EDITS_NOT_SUPPORTED',
          '当前模型不支持参考图生图',
        );
      }
      if (references.length > imageConfig.maxReferenceImages) {
        throw ImageGenException(
          'TOO_MANY_REFERENCES',
          '参考图数量超出上限 ${imageConfig.maxReferenceImages} 张',
        );
      }
      for (final reference in references) {
        var bytes = reference.bytes;
        var fetchedOfficial = false;
        if (bytes == null &&
            reference.sourceType == ImageReferenceSource.officialAsset) {
          final resolver = _assetResolver;
          Uint8List? fetched;
          if (resolver != null) {
            try {
              fetched = await resolver(reference.refId);
            } catch (_) {
              fetched = null;
            }
          }
          if (fetched == null || fetched.isEmpty) {
            throw ImageGenException(
              'REFERENCE_FETCH_FAILED',
              '官方素材 ${reference.refId} 拉取失败',
            );
          }
          bytes = fetched;
          fetchedOfficial = true;
        }
        if (bytes == null || bytes.isEmpty) {
          throw ImageGenException(
            'REFERENCE_BYTES_MISSING',
            '参考图 ${reference.refId} 缺少图片字节',
          );
        }
        if (bytes.length > imageConfig.maxReferenceFileBytes) {
          throw ImageGenException(
            'REFERENCE_TOO_LARGE',
            '参考图 ${reference.refId} 超过体积上限',
          );
        }
        final detectedMime = detectImageMimeType(bytes);
        if (detectedMime == null) {
          throw ImageGenException(
            'INVALID_REFERENCE_FORMAT',
            '参考图 ${reference.refId} 仅支持 PNG、JPEG 或 WebP',
          );
        }
        final computedSha = sha256.convert(bytes).toString();
        final providedSha = reference.sha256?.trim();
        if (providedSha != null &&
            providedSha.isNotEmpty &&
            providedSha.toLowerCase() != computedSha) {
          throw ImageGenException(
            fetchedOfficial
                ? 'REFERENCE_FETCH_FAILED'
                : 'REFERENCE_HASH_MISMATCH',
            fetchedOfficial
                ? '官方素材 ${reference.refId} 校验失败'
                : '参考图 ${reference.refId} 的 SHA-256 不匹配',
          );
        }
        normalizedReferences.add(
          reference.copyWith(
            sha256: computedSha,
            mimeType: reference.mimeType ?? detectedMime,
            bytes: Uint8List.fromList(bytes),
          ),
        );
      }
    }

    final mode = normalizedReferences.isEmpty
        ? ImageGenMode.generations
        : ImageGenMode.edits;
    final wantsTransparent =
        usage == ImageUsageKind.character || usage == ImageUsageKind.prop;
    final transparentRequested =
        wantsTransparent && imageConfig.supportsTransparentBackground;
    final String? transparentFallbackNote = wantsTransparent &&
            !imageConfig.supportsTransparentBackground
        ? '当前生图模型不支持透明背景，立绘或道具可能输出纯色背景。'
        : null;

    final fingerprint = computeConfirmationFingerprint(
      sessionId: sessionId,
      projectRevision: projectRevision,
      targetBeatRef: targetBeatRef,
      serviceBaseUrl: normalized.baseUrl,
      modelId: modelId,
      mode: mode,
      prompt: trimmedPrompt,
      size: trimmedSize,
      count: count,
      quality: effectiveQuality,
      transparentRequested: transparentRequested,
      references: normalizedReferences,
    );

    return _ProposalDraft(
      serviceBaseUrl: normalized.baseUrl,
      serviceDomain: Uri.parse(normalized.baseUrl).host.toLowerCase(),
      modelId: modelId,
      prompt: trimmedPrompt,
      size: trimmedSize,
      count: count,
      quality: effectiveQuality,
      mode: mode,
      transparentRequested: transparentRequested,
      transparentFallbackNote: transparentFallbackNote,
      references: normalizedReferences,
      fingerprint: fingerprint,
    );
  }

  String _fingerprintOf(ImageProposal proposal) =>
      computeConfirmationFingerprint(
        sessionId: proposal.sessionId,
        projectRevision: proposal.projectRevision,
        targetBeatRef: proposal.targetBeatRef,
        serviceBaseUrl: proposal.serviceBaseUrl,
        modelId: proposal.modelId,
        mode: proposal.mode,
        prompt: proposal.prompt,
        size: proposal.size,
        count: proposal.count,
        quality: proposal.quality,
        transparentRequested: proposal.transparentRequested,
        references: proposal.references,
      );

  http.BaseRequest _buildHttpRequest({
    required ImageProposal proposal,
    required AiImageConfig imageConfig,
    required String imageApiKey,
  }) {
    final normalized = AiEndpointValidator.normalizeImageBaseUrl(
      imageConfig.baseUrl,
      allowLanHttp: imageConfig.allowLanHttp,
    );
    final isEdits = proposal.mode == ImageGenMode.edits;
    final url = isEdits
        ? (normalized.editsUrl ?? '${normalized.baseUrl}/images/edits')
        : (normalized.generationsUrl ??
              '${normalized.baseUrl}/images/generations');

    if (isEdits) {
      final request = http.MultipartRequest('POST', Uri.parse(url));
      request.headers['Authorization'] = 'Bearer $imageApiKey';
      request.headers['Accept'] = 'application/json';
      request.fields['model'] = proposal.modelId;
      request.fields['prompt'] = proposal.prompt;
      request.fields['n'] = proposal.count.toString();
      request.fields['size'] = proposal.size;
      if (proposal.quality != null) {
        request.fields['quality'] = proposal.quality!;
      }
      if (proposal.transparentRequested &&
          imageConfig.supportsTransparentBackground) {
        request.fields['background'] = 'transparent';
        request.fields['output_format'] = 'png';
      }
      if (imageConfig.effectiveSendResponseFormat) {
        request.fields['response_format'] = 'b64_json';
      }
      final fieldName =
          proposal.references.length == 1 ? 'image' : 'image[]';
      for (var i = 0; i < proposal.references.length; i++) {
        final reference = proposal.references[i];
        final cleaned = stripImageMetadata(reference.bytes!);
        request.files.add(
          http.MultipartFile.fromBytes(
            fieldName,
            cleaned,
            filename: 'reference_$i.${_extensionForMime(reference.mimeType)}',
          ),
        );
      }
      return request;
    }

    final body = <String, Object?>{
      'model': proposal.modelId,
      'prompt': proposal.prompt,
      'n': proposal.count,
      'size': proposal.size,
    };
    if (proposal.quality != null) {
      body['quality'] = proposal.quality;
    }
    if (imageConfig.effectiveSendResponseFormat) {
      body['response_format'] = 'b64_json';
    }
    if (proposal.transparentRequested &&
        imageConfig.supportsTransparentBackground) {
      body['background'] = 'transparent';
      body['output_format'] = 'png';
    }
    return http.Request('POST', Uri.parse(url))
      ..headers['Authorization'] = 'Bearer $imageApiKey'
      ..headers['Content-Type'] = 'application/json'
      ..headers['Accept'] = 'application/json'
      ..body = jsonEncode(body);
  }

  Future<_RawHttpResponse> _sendHttpRequest(
    http.BaseRequest request, {
    required Duration timeout,
    ImageCancellationToken? token,
  }) async {
    if (token?.isCancelled ?? false) {
      throw const _CancelledException();
    }
    final client = _clientFactory();
    final stopwatch = Stopwatch()..start();
    final cancelCompleter = Completer<void>();
    void onCancel() {
      if (!cancelCompleter.isCompleted) {
        cancelCompleter.complete();
      }
      client.close();
    }

    token?.addListener(onCancel);
    try {
      Future<T> race<T>(Future<T> future) {
        final remaining = timeout - stopwatch.elapsed;
        if (remaining <= Duration.zero) {
          return Future<T>.error(TimeoutException('request timeout'));
        }
        return Future.any<T>([
          future,
          cancelCompleter.future.then<T>((_) => throw const _CancelledException()),
        ]).timeout(remaining);
      }

      final streamed = await race(client.send(request));
      final bytes = await race(streamed.stream.toBytes());
      return _RawHttpResponse(
        statusCode: streamed.statusCode,
        headers: streamed.headers,
        bodyBytes: Uint8List.fromList(bytes),
      );
    } finally {
      token?.removeListener(onCancel);
      client.close();
    }
  }

  Future<GeneratedImage> _downloadImageUrl(
    String rawUrl, {
    required ImageProposal proposal,
    required AiImageConfig imageConfig,
    required String imageApiKey,
    ImageCancellationToken? token,
  }) async {
    Uri initial;
    try {
      initial = Uri.parse(rawUrl);
    } catch (_) {
      throw _DownloadFailure(
        Uri(),
        null,
        '下载地址格式无效',
        ImageGenFailureCategory.network,
      );
    }
    final endpointBase = Uri.parse(proposal.serviceBaseUrl);
    final endpointOrigin = AiEndpointValidator.originOf(endpointBase);
    final client = HttpClient()..connectionTimeout = downloadTimeout;
    final stopwatch = Stopwatch()..start();
    var forceClose = false;
    void onCancel() {
      forceClose = true;
      client.close(force: true);
    }

    token?.addListener(onCancel);
    try {
      var current = initial;
      var redirects = 0;
      final initialDecision = _downloadUrlValidator(
        current,
        configuredImageBaseUrl: endpointBase,
        allowLanHttp: imageConfig.allowLanHttp,
      );
      if (!initialDecision.isAllowed) {
        throw _DownloadFailure(
          current,
          null,
          initialDecision.error ?? '下载地址不安全',
          ImageGenFailureCategory.network,
        );
      }
      var bearerAllowed =
          initialDecision.sendBearerKey &&
          AiEndpointValidator.originOf(current) == endpointOrigin;

      while (true) {
        if (token?.isCancelled ?? false) {
          throw const _CancelledException();
        }
        final remaining = downloadTimeout - stopwatch.elapsed;
        if (remaining <= Duration.zero) {
          throw _DownloadFailure(
            current,
            null,
            '下载超时',
            ImageGenFailureCategory.timeout,
          );
        }
        final request = await client.getUrl(current).timeout(
          remaining,
          onTimeout: () {
            client.close(force: true);
            forceClose = true;
            throw _DownloadFailure(
              current,
              null,
              '下载超时',
              ImageGenFailureCategory.timeout,
            );
          },
        );
        request.followRedirects = false;
        request.headers.set(HttpHeaders.acceptHeader, 'image/*');
        if (bearerAllowed && imageApiKey.isNotEmpty) {
          request.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer $imageApiKey',
          );
        }
        final remainingForClose = downloadTimeout - stopwatch.elapsed;
        if (remainingForClose <= Duration.zero) {
          client.close(force: true);
          forceClose = true;
          throw _DownloadFailure(
            current,
            null,
            '下载超时',
            ImageGenFailureCategory.timeout,
          );
        }
        final response = await request.close().timeout(
          remainingForClose,
          onTimeout: () {
            client.close(force: true);
            forceClose = true;
            throw _DownloadFailure(
              current,
              null,
              '下载超时',
              ImageGenFailureCategory.timeout,
            );
          },
        );
        final status = response.statusCode;
        if (status == 401 || status == 403) {
          await response.drain<void>().catchError((_) {});
          throw _DownloadFailure(
            current,
            status,
            '下载鉴权失败',
            ImageGenFailureCategory.auth,
          );
        }
        if (_redirectStatusCodes.contains(status)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>().catchError((_) {});
          if (location == null || location.trim().isEmpty) {
            throw _DownloadFailure(
              current,
              status,
              '重定向缺少目标地址',
              ImageGenFailureCategory.network,
            );
          }
          if (redirects >= maxImageDownloadRedirects) {
            throw _DownloadFailure(
              current,
              status,
              '重定向次数过多',
              ImageGenFailureCategory.network,
            );
          }
          final next = current.resolve(location.trim());
          if (AiEndpointValidator.originOf(next) !=
              AiEndpointValidator.originOf(current)) {
            // 一旦跨源重定向，永久剥离 Authorization，即使后续跳回原源。
            bearerAllowed = false;
          }
          final decision = _downloadUrlValidator(
            next,
            configuredImageBaseUrl: endpointBase,
            allowLanHttp: imageConfig.allowLanHttp,
          );
          if (!decision.isAllowed) {
            throw _DownloadFailure(
              next,
              null,
              decision.error ?? '下载地址不安全',
              ImageGenFailureCategory.network,
            );
          }
          current = next;
          redirects++;
          continue;
        }
        if (status < 200 || status >= 300) {
          await response.drain<void>().catchError((_) {});
          throw _DownloadFailure(
            current,
            status,
            '下载返回非成功状态',
            ImageGenFailureCategory.network,
          );
        }
        final bytes = await _readLimitedBytes(
          response,
          current,
          status,
          stopwatch,
          token,
        );
        final validated = _validateGeneratedImage(bytes);
        if (validated == null) {
          throw _DownloadFailure(
            current,
            status,
            '图片格式不受支持或体积超过 32 MiB 限制',
            ImageGenFailureCategory.network,
          );
        }
        return GeneratedImage(
          bytes: validated.bytes,
          sha256: validated.sha256,
          mimeType: validated.mimeType,
          sourceUrl: current.toString(),
        );
      }
    } on _CancelledException {
      rethrow;
    } on _DownloadFailure {
      rethrow;
    } on TimeoutException {
      if (token?.isCancelled ?? false) throw const _CancelledException();
      throw _DownloadFailure(
        initial,
        null,
        '下载超时',
        ImageGenFailureCategory.timeout,
      );
    } catch (_) {
      if (token?.isCancelled ?? false) throw const _CancelledException();
      throw _DownloadFailure(
        initial,
        null,
        '网络连接失败',
        ImageGenFailureCategory.network,
      );
    } finally {
      token?.removeListener(onCancel);
      client.close(force: forceClose);
    }
  }

  Future<Uint8List> _readLimitedBytes(
    HttpClientResponse response,
    Uri uri,
    int statusCode,
    Stopwatch stopwatch,
    ImageCancellationToken? token,
  ) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    final remaining = downloadTimeout - stopwatch.elapsed;
    if (remaining <= Duration.zero) {
      throw _DownloadFailure(
        uri,
        statusCode,
        '下载超时',
        ImageGenFailureCategory.timeout,
      );
    }
    await for (final chunk in response.timeout(remaining)) {
      if (token?.isCancelled ?? false) {
        throw const _CancelledException();
      }
      total += chunk.length;
      if (total > maxGeneratedImageBytes) {
        throw _DownloadFailure(
          uri,
          statusCode,
          '图片体积超过 32 MiB 限制',
          ImageGenFailureCategory.network,
        );
      }
      builder.add(chunk);
    }
    if (token?.isCancelled ?? false) {
      throw const _CancelledException();
    }
    return builder.takeBytes();
  }

  GeneratedImage? _validateGeneratedImage(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxGeneratedImageBytes) return null;
    final mime = detectImageMimeType(bytes);
    if (mime == null) return null;
    final cleaned = stripImageMetadata(bytes);
    return GeneratedImage(
      bytes: cleaned,
      sha256: sha256.convert(cleaned).toString(),
      mimeType: mime,
    );
  }

  ImageGenFailure _parseHttpFailure(
    int statusCode,
    Uint8List bodyBytes,
    String apiKey,
  ) {
    String? errorCode;
    String? message;
    try {
      final decoded = jsonDecode(utf8.decode(bodyBytes, allowMalformed: true));
      if (decoded is Map) {
        final error = decoded['error'];
        if (error is Map) {
          final code = error['code'];
          final type = error['type'];
          if (code is String && code.trim().isNotEmpty) {
            errorCode = code.trim();
          } else if (type is String && type.trim().isNotEmpty) {
            errorCode = type.trim();
          }
          final rawMessage = error['message'];
          if (rawMessage is String && rawMessage.trim().isNotEmpty) {
            message = rawMessage;
          }
        } else if (error is String && error.trim().isNotEmpty) {
          message = error;
        } else {
          final rawMessage = decoded['message'];
          if (rawMessage is String && rawMessage.trim().isNotEmpty) {
            message = rawMessage;
          }
        }
      }
    } catch (_) {
      message = null;
    }
    final category = _categorizeFailure(statusCode, errorCode, message);
    final sanitized = _sanitizeMessage(
      message ?? '生图服务返回 HTTP $statusCode',
      apiKey,
    );
    return ImageGenFailure(
      statusCode: statusCode,
      errorCode: errorCode ?? 'http_$statusCode',
      sanitizedMessage: sanitized,
      category: category,
    );
  }

  ImageGenFailureCategory _categorizeFailure(
    int statusCode,
    String? errorCode,
    String? message,
  ) {
    if (statusCode == 401 || statusCode == 403) {
      return ImageGenFailureCategory.auth;
    }
    if (statusCode == 429) {
      return ImageGenFailureCategory.rateLimit;
    }
    if (statusCode >= 500) {
      return ImageGenFailureCategory.serverError;
    }
    final combined = '${errorCode ?? ''} ${message ?? ''}'.toLowerCase();
    final looksPolicy =
        combined.contains('content_policy') ||
        combined.contains('content policy') ||
        combined.contains('content_filter') ||
        combined.contains('moderation') ||
        combined.contains('safety') ||
        combined.contains('policy_violation') ||
        combined.contains('审核') ||
        combined.contains('违规') ||
        combined.contains('敏感');
    if (looksPolicy) {
      return ImageGenFailureCategory.contentPolicy;
    }
    if (statusCode >= 400) {
      return ImageGenFailureCategory.unsupportedParam;
    }
    return ImageGenFailureCategory.serverError;
  }

  String _sanitizeMessage(String message, String apiKey) {
    var value = message;
    if (apiKey.isNotEmpty) {
      value = value.replaceAll(apiKey, '[REDACTED]');
    }
    value = value.replaceAll(
      RegExp(r'Bearer\s+\S+', caseSensitive: false),
      'Bearer [REDACTED]',
    );
    value = value.replaceAll(
      RegExp(r'sk-[A-Za-z0-9_\-]{6,}'),
      '[REDACTED]',
    );
    value = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (value.length > 300) {
      value = '${value.substring(0, 300)}…';
    }
    return value.isEmpty ? '生图请求失败' : value;
  }

  ImageProposal _copyWithStatus(
    ImageProposal proposal,
    ImageProposalStatus status,
  ) => ImageProposal(
    proposalId: proposal.proposalId,
    sessionId: proposal.sessionId,
    projectRevision: proposal.projectRevision,
    configVersion: proposal.configVersion,
    targetBeatRef: proposal.targetBeatRef,
    usage: proposal.usage,
    prompt: proposal.prompt,
    size: proposal.size,
    count: proposal.count,
    quality: proposal.quality,
    transparentRequested: proposal.transparentRequested,
    transparentFallbackNote: proposal.transparentFallbackNote,
    mode: proposal.mode,
    references: proposal.references,
    serviceBaseUrl: proposal.serviceBaseUrl,
    serviceDomain: proposal.serviceDomain,
    modelId: proposal.modelId,
    estimatedCostNote: proposal.estimatedCostNote,
    confirmationFingerprint: proposal.confirmationFingerprint,
    createdAt: proposal.createdAt,
    expiresAt: proposal.expiresAt,
    status: status,
  );

  ImageGenResult _rejected(
    ImageProposal? proposal,
    String code,
    String message, {
    String? requestId,
  }) => ImageGenResult(
    success: false,
    proposal: proposal,
    requestId: requestId,
    failure: ImageGenFailure(
      errorCode: code,
      sanitizedMessage: message,
      category: ImageGenFailureCategory.validation,
    ),
  );
}

String _stripDataUrlPrefix(String value) {
  final match = RegExp(
    r'^data:image/[A-Za-z0-9.+\-]+;base64,',
    caseSensitive: false,
  ).firstMatch(value);
  if (match == null) return value;
  return value.substring(match.end);
}

String _extensionForMime(String? mimeType) {
  switch (mimeType?.toLowerCase()) {
    case 'image/png':
      return 'png';
    case 'image/webp':
      return 'webp';
    default:
      return 'jpg';
  }
}

/// 计算提议确认指纹：覆盖会话、版本、目标、服务、模型、模式、提示词、
/// 尺寸、数量、质量、透明背景以及有序参考图摘要列表。
String computeConfirmationFingerprint({
  required String sessionId,
  required int projectRevision,
  required String targetBeatRef,
  required String serviceBaseUrl,
  required String modelId,
  required ImageGenMode mode,
  required String prompt,
  required String size,
  required int count,
  required String? quality,
  required bool transparentRequested,
  required List<ImageReferenceInput> references,
}) {
  final buffer = StringBuffer();
  void field(String name, Object? value) {
    buffer
      ..write(name)
      ..write('=')
      ..write(value ?? '')
      ..write('\n');
  }

  field('sessionId', sessionId);
  field('projectRevision', projectRevision);
  field('targetBeatRef', targetBeatRef);
  field('serviceBaseUrl', serviceBaseUrl);
  field('modelId', modelId);
  field('mode', mode.name);
  field('prompt', prompt);
  field('size', size);
  field('count', count);
  field('quality', quality ?? '');
  field('transparentRequested', transparentRequested ? 'true' : 'false');
  for (final reference in references) {
    field(
      'reference',
      '${reference.sha256 ?? ''}|${reference.role}|${reference.refId}',
    );
  }
  return sha256.convert(utf8.encode(buffer.toString())).toString();
}

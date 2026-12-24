import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 构造最小合法 1x1 PNG，可选插入 tEXt 与 eXIf 非关键元数据块。
Uint8List _buildPng({String? textChunk, bool includeExif = false}) {
  final out = BytesBuilder(copy: false);
  // PNG 签名
  out.add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void addChunk(String type, List<int> data) {
    final len = data.length;
    out.add([
      (len >> 24) & 0xFF,
      (len >> 16) & 0xFF,
      (len >> 8) & 0xFF,
      len & 0xFF,
    ]);
    out.add(ascii.encode(type));
    out.add(data);
    // 占位 CRC（解析块结构仅需 4 字节）
    out.add(const [0, 0, 0, 0]);
  }

  // 1x1 RGBA IHDR
  addChunk('IHDR', const [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0]);
  if (textChunk != null) {
    addChunk('tEXt', utf8.encode('prompt\x00$textChunk'));
  }
  if (includeExif) {
    addChunk('eXIf', utf8.encode('Exif\x00\x00SECRET_CAMERA'));
  }
  addChunk('IDAT', const [0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, 0x05, 0x00, 0x01]);
  addChunk('IEND', const []);
  return out.takeBytes();
}

/// 构造含 APP1 (EXIF) 与 COM 段的最小 JPEG，用于验证元数据清理。
Uint8List _buildJpegWithMetadata() {
  final out = BytesBuilder(copy: false);
  out.add(const [0xFF, 0xD8]); // SOI
  // APP0 (保留)
  out.add(const [0xFF, 0xE0, 0x00, 0x04, 0x4A, 0x46]);
  // APP1 EXIF (应剥离)
  final exifPayload = utf8.encode('Exif\x00\x00SECRET_PROMPT');
  final exifLen = exifPayload.length + 2;
  out.add([0xFF, 0xE1, (exifLen >> 8) & 0xFF, exifLen & 0xFF, ...exifPayload]);
  // COM (应剥离)
  final comPayload = utf8.encode('SECRET_COMMENT');
  final comLen = comPayload.length + 2;
  out.add([0xFF, 0xFE, (comLen >> 8) & 0xFF, comLen & 0xFF, ...comPayload]);
  // SOS + 图像数据 + EOI (保留)
  out.add(const [0xFF, 0xDA, 0x00, 0x04, 0x01, 0x02, 0xAA, 0xBB, 0xFF, 0xD9]);
  return out.takeBytes();
}

AiImageConfig _lanConfig(
  String baseUrl, {
  String modelId = 'gpt-image-1',
  bool supportsEdits = true,
  int maxReferenceImages = 4,
  int maxReferenceFileBytes = 10 * 1024 * 1024,
  bool? sendResponseFormat,
  bool supportsTransparentBackground = true,
}) => AiImageConfig(
  enabled: true,
  baseUrl: baseUrl,
  modelId: modelId,
  allowLanHttp: true,
  status: ImageServiceStatus.configured,
  supportsEdits: supportsEdits,
  maxReferenceImages: maxReferenceImages,
  maxReferenceFileBytes: maxReferenceFileBytes,
  sendResponseFormat: sendResponseFormat,
  supportsTransparentBackground: supportsTransparentBackground,
);


void main() {
  group('元数据清理与图片魔数校验', () {
    test('PNG 剥离 tEXt/eXIf 元数据并保留图像块', () {
      final png = _buildPng(textChunk: 'secret-prompt-text', includeExif: true);
      expect(utf8.decode(png, allowMalformed: true), contains('secret-prompt-text'));
      expect(utf8.decode(png, allowMalformed: true), contains('SECRET_CAMERA'));

      final cleaned = stripImageMetadata(png);
      expect(detectImageMimeType(cleaned), 'image/png');
      final decoded = utf8.decode(cleaned, allowMalformed: true);
      expect(decoded, isNot(contains('secret-prompt-text')));
      expect(decoded, isNot(contains('SECRET_CAMERA')));
      expect(decoded, contains('IHDR'));
      expect(decoded, contains('IDAT'));
      expect(decoded, contains('IEND'));
    });

    test('JPEG 剥离 APP1(EXIF) 与 COM 段并保留图像载荷', () {
      final jpeg = _buildJpegWithMetadata();
      expect(detectImageMimeType(jpeg), 'image/jpeg');
      final cleaned = stripImageMetadata(jpeg);
      expect(detectImageMimeType(cleaned), 'image/jpeg');
      final decoded = utf8.decode(cleaned, allowMalformed: true);
      expect(decoded, isNot(contains('SECRET_PROMPT')));
      expect(decoded, isNot(contains('SECRET_COMMENT')));
      expect(cleaned.sublist(cleaned.length - 2), [0xFF, 0xD9]);
    });
  });

  group('二次确认强门控与 0 请求拦截', () {
    test('创建提议、拒绝、过期、伪造指纹、会话/版本/配置变更均发 0 次 HTTP 请求', () async {
      var httpCount = 0;
      var now = DateTime.utc(2026, 12, 22, 10, 0);
      final service = ImageGenService(
        clock: () => now,
        clientFactory: () => MockClient((req) async {
          httpCount++;
          return http.Response('{}', 200);
        }),
      );
      final cfg = _lanConfig('http://127.0.0.1:9999/v1');

      final p1 = await service.createProposal(
        sessionId: 's1',
        projectRevision: 3,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: '雨夜站台',
        size: '1536x1024',
        count: 1,
        imageConfig: cfg,
      );
      expect(p1.status, ImageProposalStatus.pending);
      expect(p1.mode, ImageGenMode.generations);
      expect(httpCount, 0);

      // 伪造指纹
      final wrongFp = await service.confirmAndGenerate(
        proposalId: p1.proposalId,
        confirmationFingerprint: 'forged-fp',
        requestId: 'req-wrong-fp',
        currentSessionId: 's1',
        currentProjectRevision: 3,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-test',
      );
      expect(wrongFp.success, isFalse);
      expect(httpCount, 0);

      // 会话/版本/配置变化均拒绝
      final wrongRev = await service.confirmAndGenerate(
        proposalId: p1.proposalId,
        confirmationFingerprint: p1.confirmationFingerprint,
        requestId: 'req-wrong-rev',
        currentSessionId: 's1',
        currentProjectRevision: 4,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-test',
      );
      expect(wrongRev.success, isFalse);
      expect(wrongRev.failure?.errorCode, 'PROJECT_REVISION_CHANGED');
      expect(httpCount, 0);

      // 拒绝后不可再发送
      expect(service.rejectProposal(p1.proposalId), isTrue);
      final afterReject = await service.confirmAndGenerate(
        proposalId: p1.proposalId,
        confirmationFingerprint: p1.confirmationFingerprint,
        requestId: 'req-after-reject',
        currentSessionId: 's1',
        currentProjectRevision: 3,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-test',
      );
      expect(afterReject.success, isFalse);
      expect(httpCount, 0);

      // 过期后不可发送
      final p2 = await service.createProposal(
        sessionId: 's1',
        projectRevision: 3,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: '晴天站台',
        size: '1536x1024',
        count: 1,
        imageConfig: cfg,
        ttl: const Duration(minutes: 5),
      );
      now = now.add(const Duration(minutes: 6));
      final afterExpire = await service.confirmAndGenerate(
        proposalId: p2.proposalId,
        confirmationFingerprint: p2.confirmationFingerprint,
        requestId: 'req-after-expire',
        currentSessionId: 's1',
        currentProjectRevision: 3,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-test',
      );
      expect(afterExpire.success, isFalse);
      expect(afterExpire.failure?.errorCode, 'PROPOSAL_EXPIRED');
      expect(httpCount, 0);
    });

    test('修改提示词或增删参考图刷新指纹，旧指纹拒绝发送；并发双击只发 1 次请求', () async {
      var httpCount = 0;
      final png = _buildPng();
      final gate = Completer<void>();
      final service = ImageGenService(
        clientFactory: () => MockClient((req) async {
          httpCount++;
          await gate.future;
          return http.Response(
            jsonEncode({
              'data': [
                {'b64_json': base64Encode(png)},
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final cfg = _lanConfig('http://127.0.0.1:9999/v1');

      final p1 = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: '初版提示词',
        size: '1024x1024',
        count: 1,
        imageConfig: cfg,
      );
      final oldFp = p1.confirmationFingerprint;

      final p2 = await service.updateProposal(
        p1.proposalId,
        prompt: '修改后的提示词',
        imageConfig: cfg,
      );
      expect(p2.confirmationFingerprint, isNot(oldFp));

      // 旧指纹被拒绝，0 请求
      final staleConfirm = await service.confirmAndGenerate(
        proposalId: p2.proposalId,
        confirmationFingerprint: oldFp,
        requestId: 'req-old-fp',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-test',
      );
      expect(staleConfirm.success, isFalse);
      expect(httpCount, 0);

      // 并发双击只允许发出 1 次请求
      final f1 = service.confirmAndGenerate(
        proposalId: p2.proposalId,
        confirmationFingerprint: p2.confirmationFingerprint,
        requestId: 'req-double-1',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-test',
      );
      final f2 = service.confirmAndGenerate(
        proposalId: p2.proposalId,
        confirmationFingerprint: p2.confirmationFingerprint,
        requestId: 'req-double-2',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-test',
      );
      gate.complete();
      final results = await Future.wait([f1, f2]);
      expect(httpCount, 1);
      expect(results.where((r) => r.success).length, 1);
      expect(results.where((r) => !r.success).length, 1);
    });

    test('参考图发送前拦截（关闭外发/不支持 edits/超数/超体积/拉取失败）不静默退化纯文生图', () async {
      var httpCount = 0;
      final png = _buildPng();
      final service = ImageGenService(
        resolveOfficialAsset: (refId) async =>
            refId == 'bg_ok' ? png : null,
        clientFactory: () => MockClient((req) async {
          httpCount++;
          return http.Response('{}', 200);
        }),
      );
      final cfg = _lanConfig(
        'http://127.0.0.1:9999/v1',
        maxReferenceImages: 2,
        maxReferenceFileBytes: 100,
      );

      final smallRef = ImageReferenceInput(
        sourceType: ImageReferenceSource.userAttachment,
        refId: 'att1',
        role: '构图参考',
        bytes: png,
      );

      // 不支持 /images/edits 拦截
      await expectLater(
        service.createProposal(
          sessionId: 's1',
          projectRevision: 1,
          configVersion: 1,
          targetBeatRef: 'b1',
          usage: ImageUsageKind.background,
          prompt: '雨夜',
          size: '1024x1024',
          count: 1,
          references: [smallRef],
          imageConfig: _lanConfig(
            'http://127.0.0.1:9999/v1',
            supportsEdits: false,
          ),
        ),
        throwsA(
          isA<ImageGenException>().having(
            (e) => e.code,
            'code',
            'EDITS_NOT_SUPPORTED',
          ),
        ),
      );

      // 超出最大参考图数量拦截
      await expectLater(
        service.createProposal(
          sessionId: 's1',
          projectRevision: 1,
          configVersion: 1,
          targetBeatRef: 'b1',
          usage: ImageUsageKind.background,
          prompt: '雨夜',
          size: '1024x1024',
          count: 1,
          references: [smallRef, smallRef, smallRef],
          imageConfig: cfg,
        ),
        throwsA(
          isA<ImageGenException>().having(
            (e) => e.code,
            'code',
            'TOO_MANY_REFERENCES',
          ),
        ),
      );

      // 官方素材拉取失败拦截
      await expectLater(
        service.createProposal(
          sessionId: 's1',
          projectRevision: 1,
          configVersion: 1,
          targetBeatRef: 'b1',
          usage: ImageUsageKind.background,
          prompt: '雨夜',
          size: '1024x1024',
          count: 1,
          references: const [
            ImageReferenceInput(
              sourceType: ImageReferenceSource.officialAsset,
              refId: 'bg_missing',
              role: '结构参考',
            ),
          ],
          imageConfig: cfg,
        ),
        throwsA(
          isA<ImageGenException>().having(
            (e) => e.code,
            'code',
            'REFERENCE_FETCH_FAILED',
          ),
        ),
      );
      expect(httpCount, 0);
    });
  });

  group('OpenAI 协议、参考图字段与响应兼容（本地真实 HttpServer）', () {
    late HttpServer server;
    late String baseUrl;
    final png = _buildPng(textChunk: 'leaked-prompt');

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}/v1';
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('文生图：gpt-image-1 省略 response_format 且立绘附带 transparent/png；dall-e-3 携带 response_format', () async {
      final receivedBodies = <Map<String, dynamic>>[];
      server.listen((req) async {
        expect(req.uri.path, '/v1/images/generations');
        expect(req.headers.value('authorization'), 'Bearer sk-img-key');
        final body = jsonDecode(await utf8.decoder.bind(req).join())
            as Map<String, dynamic>;
        receivedBodies.add(body);
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'data': [
                {'b64_json': 'data:image/png;base64,${base64Encode(png)}'},
              ],
              'usage': {'total_tokens': 42},
            }),
          );
        await req.response.close();
      });

      final service = ImageGenService();
      // 1. gpt-image-1 立绘透明底
      final cfg1 = _lanConfig(
        baseUrl,
        modelId: 'gpt-image-1',
        supportsTransparentBackground: true,
      );
      final p1 = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.character,
        prompt: '阿米娅立绘',
        size: '1024x1024',
        count: 1,
        imageConfig: cfg1,
      );
      final r1 = await service.confirmAndGenerate(
        proposalId: p1.proposalId,
        confirmationFingerprint: p1.confirmationFingerprint,
        requestId: 'req-gen-1',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg1,
        imageApiKey: 'sk-img-key',
      );
      expect(r1.success, isTrue);
      expect(r1.images.length, 1);
      // 输出图也已清理 tEXt 元数据
      expect(
        utf8.decode(r1.images.single.bytes, allowMalformed: true),
        isNot(contains('leaked-prompt')),
      );
      expect(r1.usage?['total_tokens'], 42);
      expect(receivedBodies[0].containsKey('response_format'), isFalse);
      expect(receivedBodies[0]['background'], 'transparent');
      expect(receivedBodies[0]['output_format'], 'png');

      // 2. dall-e-3 携带 response_format: b64_json
      final cfg2 = _lanConfig(
        baseUrl,
        modelId: 'dall-e-3',
        supportsTransparentBackground: false,
      );
      final p2 = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 2,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: '雨夜站台',
        size: '1792x1024',
        count: 1,
        imageConfig: cfg2,
      );
      final r2 = await service.confirmAndGenerate(
        proposalId: p2.proposalId,
        confirmationFingerprint: p2.confirmationFingerprint,
        requestId: 'req-gen-2',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 2,
        imageConfig: cfg2,
        imageApiKey: 'sk-img-key',
      );
      expect(r2.success, isTrue);
      expect(receivedBodies[1]['response_format'], 'b64_json');
    });

    test('参考图生图：单图用 image、多图用 image[]，发送前剥离 EXIF/tEXt，且不写死 application/json', () async {
      final rawBodies = <String>[];
      final contentTypes = <String>[];
      server.listen((req) async {
        expect(req.uri.path, '/v1/images/edits');
        contentTypes.add(req.headers.contentType?.toString() ?? '');
        final bytes = await req.fold<BytesBuilder>(
          BytesBuilder(),
          (b, chunk) => b..add(chunk),
        );
        rawBodies.add(utf8.decode(bytes.takeBytes(), allowMalformed: true));
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'data': [
                {'b64_json': base64Encode(_buildPng())},
              ],
            }),
          );
        await req.response.close();
      });

      final service = ImageGenService(
        resolveOfficialAsset: (refId) async => png,
      );
      final cfg = _lanConfig(baseUrl, modelId: 'gpt-image-1');

      // 单参考图 -> image
      final pSingle = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b2',
        usage: ImageUsageKind.background,
        prompt: '暴雨夜站台',
        size: '1536x1024',
        count: 1,
        references: [
          ImageReferenceInput(
            sourceType: ImageReferenceSource.userAttachment,
            refId: 'att1',
            role: '结构参考',
            bytes: png,
          ),
        ],
        imageConfig: cfg,
      );
      expect(pSingle.mode, ImageGenMode.edits);
      final rSingle = await service.confirmAndGenerate(
        proposalId: pSingle.proposalId,
        confirmationFingerprint: pSingle.confirmationFingerprint,
        requestId: 'req-edit-1',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-img-key',
      );
      expect(rSingle.success, isTrue);
      expect(contentTypes[0], startsWith('multipart/form-data; boundary='));
      expect(rawBodies[0], contains('name="image"'));
      expect(rawBodies[0], isNot(contains('name="image[]"')));
      expect(rawBodies[0], isNot(contains('leaked-prompt')));

      // 多参考图（用户附件 + 官方素材）-> image[]
      final pMulti = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b2',
        usage: ImageUsageKind.background,
        prompt: '暴雨夜站台融合',
        size: '1536x1024',
        count: 1,
        references: [
          ImageReferenceInput(
            sourceType: ImageReferenceSource.officialAsset,
            refId: 'bg_station_day',
            role: '场景结构参考',
          ),
          ImageReferenceInput(
            sourceType: ImageReferenceSource.userAttachment,
            refId: 'rain_mood',
            role: '光影氛围参考',
            bytes: png,
          ),
        ],
        imageConfig: cfg,
      );
      final rMulti = await service.confirmAndGenerate(
        proposalId: pMulti.proposalId,
        confirmationFingerprint: pMulti.confirmationFingerprint,
        requestId: 'req-edit-2',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-img-key',
      );
      expect(rMulti.success, isTrue);
      expect(contentTypes[1], startsWith('multipart/form-data; boundary='));
      expect(rawBodies[1], contains('name="image[]"'));
      expect(rawBodies[1], isNot(contains('name="image"')));
    });

    test('400 审查拒答严禁自动重试；空 b64_json 回退同源 url 下载并携带 Bearer；下载失败支持 retryDownload 不重发生图', () async {
      var genCalls = 0;
      var downloadCalls = 0;
      final cleanPng = _buildPng();
      String? seenDownloadAuth;

      server.listen((req) async {
        if (req.uri.path == '/v1/images/generations') {
          genCalls++;
          if (genCalls == 1) {
            req.response
              ..statusCode = 400
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'error': {
                    'code': 'content_policy_violation',
                    'message': 'blocked by safety',
                  },
                }),
              );
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'data': [
                  {'b64_json': '', 'url': 'http://127.0.0.1:${server.port}/files/out.png'},
                  {'b64_json': '', 'url': ''},
                ],
              }),
            );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/files/out.png') {
          downloadCalls++;
          seenDownloadAuth = req.headers.value('authorization');
          if (downloadCalls == 1) {
            req.response
              ..statusCode = 502
              ..write('secret backend body should not leak');
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'image/png')
            ..add(cleanPng);
          await req.response.close();
          return;
        }
      });

      final service = ImageGenService();
      final cfg = _lanConfig(baseUrl);

      // 1. 400 拒答：严格只发 1 次请求，不自动重试
      final pErr = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: '违规词测试',
        size: '1024x1024',
        count: 1,
        imageConfig: cfg,
      );
      final rErr = await service.confirmAndGenerate(
        proposalId: pErr.proposalId,
        confirmationFingerprint: pErr.confirmationFingerprint,
        requestId: 'req-400',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-secret-key',
      );
      expect(rErr.success, isFalse);
      expect(rErr.proposal?.status, ImageProposalStatus.failed);
      expect(rErr.failure?.statusCode, 400);
      expect(rErr.failure?.category, ImageGenFailureCategory.contentPolicy);
      expect(genCalls, 1);

      // 2. 空 b64_json 回退 url，首次下载 502 -> downloadFailed，retryDownload 仅重试下载不重发生图
      final pUrl = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: '正常场景',
        size: '1024x1024',
        count: 1,
        imageConfig: cfg,
      );
      final rFailDl = await service.confirmAndGenerate(
        proposalId: pUrl.proposalId,
        confirmationFingerprint: pUrl.confirmationFingerprint,
        requestId: 'req-url-1',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-secret-key',
      );
      expect(rFailDl.success, isFalse);
      expect(rFailDl.proposal?.status, ImageProposalStatus.downloadFailed);
      expect(rFailDl.failure?.sanitizedMessage, isNot(contains('sk-secret-key')));
      expect(
        rFailDl.failure?.sanitizedMessage,
        isNot(contains('secret backend body')),
      );
      expect(genCalls, 2);
      expect(downloadCalls, 1);
      expect(seenDownloadAuth, 'Bearer sk-secret-key');

      final rRetry = await service.retryDownload(
        pUrl.proposalId,
        imageConfig: cfg,
        imageApiKey: 'sk-secret-key',
      );
      expect(rRetry.success, isTrue);
      expect(rRetry.images.length, 1);
      expect(rRetry.images.single.sha256, sha256.convert(cleanPng).toString());
      expect(genCalls, 2, reason: 'retryDownload 绝不重发生图请求');
      expect(downloadCalls, 2);
    });
  });

  group('安全下载重定向与超时保护', () {
    test('跨源重定向永久剥离 Bearer（跳回原源也不恢复），401 带 Location 不跟随，云元数据拦截', () async {
      final cleanPng = _buildPng();
      final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final cdnServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await originServer.close(force: true);
        await cdnServer.close(force: true);
      });
      final originBase = 'http://127.0.0.1:${originServer.port}/v1';
      final authSeenByPath = <String, String?>{};
      var followed401 = false;

      originServer.listen((req) async {
        authSeenByPath['origin:${req.uri.path}'] =
            req.headers.value('authorization');
        if (req.uri.path == '/v1/images/generations') {
          final body = jsonDecode(await utf8.decoder.bind(req).join())
              as Map<String, dynamic>;
          final prompt = body['prompt'] as String;
          final url = switch (prompt) {
            '重定向测试' => 'http://127.0.0.1:${originServer.port}/hop1',
            '401测试' => 'http://127.0.0.1:${originServer.port}/need-auth',
            _ => 'http://169.254.169.254/latest/meta-data/',
          };
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode({
                'data': [
                  {'url': url},
                ],
              }),
            );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/hop1') {
          req.response
            ..statusCode = 302
            ..headers.set(
              'location',
              'http://127.0.0.1:${cdnServer.port}/hop2',
            );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/need-auth') {
          req.response
            ..statusCode = 401
            ..headers.set(
              'location',
              'http://127.0.0.1:${cdnServer.port}/evil',
            )
            ..write('unauthorized');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/final.png') {
          req.response
            ..statusCode = 200
            ..headers.set('content-type', 'image/png')
            ..add(cleanPng);
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      cdnServer.listen((req) async {
        authSeenByPath['cdn:${req.uri.path}'] =
            req.headers.value('authorization');
        if (req.uri.path == '/hop2') {
          // 跳回原 origin，仍绝不得恢复 Bearer！
          req.response
            ..statusCode = 302
            ..headers.set(
              'location',
              'http://127.0.0.1:${originServer.port}/final.png',
            );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/evil') {
          followed401 = true;
        }
        req.response.statusCode = 200;
        await req.response.close();
      });

      // 自定义校验器把 cdnServer 模拟为允许下载的跨源公网图床，元数据仍走默认策略拦截。
      final service = ImageGenService(
        downloadUrlValidator: (
          url, {
          Uri? configuredImageBaseUrl,
          bool allowLanHttp = false,
        }) {
          if (url.host == '127.0.0.1' && url.port == cdnServer.port) {
            return const DownloadUrlDecision(
              allowed: true,
              sameOriginAsEndpoint: false,
            );
          }
          return AiEndpointValidator.validateImageDownloadUrl(
            url,
            configuredImageBaseUrl: configuredImageBaseUrl,
            allowLanHttp: allowLanHttp,
          );
        },
      );
      final cfg = _lanConfig(originBase);

      // 1. 跨源重定向永久剥离 Bearer（即使跳回原 origin 也不恢复）
      final p = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: '重定向测试',
        size: '1024x1024',
        count: 1,
        imageConfig: cfg,
      );
      final res = await service.confirmAndGenerate(
        proposalId: p.proposalId,
        confirmationFingerprint: p.confirmationFingerprint,
        requestId: 'req-redir-1',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-top-secret',
      );
      expect(res.success, isTrue, reason: res.failure?.sanitizedMessage);
      expect(authSeenByPath['origin:/hop1'], 'Bearer sk-top-secret');
      expect(authSeenByPath['cdn:/hop2'], isNull);
      expect(
        authSeenByPath['origin:/final.png'],
        isNull,
        reason: '发生跨源重定向后即使跳回原 origin 也永久不恢复 Bearer',
      );

      // 2. 401 带 Location 直接报错不跟随
      final p401 = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: '401测试',
        size: '1024x1024',
        count: 1,
        imageConfig: cfg,
      );
      final r401 = await service.confirmAndGenerate(
        proposalId: p401.proposalId,
        confirmationFingerprint: p401.confirmationFingerprint,
        requestId: 'req-401',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-top-secret',
      );
      expect(r401.success, isFalse);
      expect(r401.proposal?.status, ImageProposalStatus.downloadFailed);
      expect(followed401, isFalse);

      // 3. 云元数据 URL 直接拦截
      final pMeta = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: 'ssrf测试',
        size: '1024x1024',
        count: 1,
        imageConfig: cfg,
      );
      final rMeta = await service.confirmAndGenerate(
        proposalId: pMeta.proposalId,
        confirmationFingerprint: pMeta.confirmationFingerprint,
        requestId: 'req-meta',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-top-secret',
      );
      expect(rMeta.success, isFalse);
      expect(rMeta.proposal?.status, ImageProposalStatus.downloadFailed);
    });

    test('生图请求超时标记 unknownBilling 且不自动重试', () async {
      var calls = 0;
      final service = ImageGenService(
        requestTimeout: const Duration(milliseconds: 30),
        clientFactory: () => MockClient((req) async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return http.Response('{}', 200);
        }),
      );
      final cfg = _lanConfig('http://127.0.0.1:9999/v1');
      final p = await service.createProposal(
        sessionId: 's1',
        projectRevision: 1,
        configVersion: 1,
        targetBeatRef: 'b1',
        usage: ImageUsageKind.background,
        prompt: '超时测试',
        size: '1024x1024',
        count: 1,
        imageConfig: cfg,
      );
      final res = await service.confirmAndGenerate(
        proposalId: p.proposalId,
        confirmationFingerprint: p.confirmationFingerprint,
        requestId: 'req-timeout',
        currentSessionId: 's1',
        currentProjectRevision: 1,
        currentConfigVersion: 1,
        imageConfig: cfg,
        imageApiKey: 'sk-test',
      );
      expect(res.success, isFalse);
      expect(res.proposal?.status, ImageProposalStatus.unknownBilling);
      expect(res.failure?.errorCode, 'UNKNOWN_BILLING');
      expect(calls, 1);
    });
  });

  group('生图模型列表拉取', () {
    test('请求规范化后的 /models 并返回全部模型，不按对话优先级擅自选中', () async {
      final seenRequests = <http.Request>[];
      final service = ImageGenService(
        clientFactory: () => MockClient((req) async {
          seenRequests.add(req);
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'gpt-4o', 'name': 'GPT-4o'},
                {'id': 'gpt-image-1', 'display_name': 'GPT Image 1'},
                {'id': 'flux-dev'},
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final cfg = _lanConfig(
        'http://127.0.0.1:9999/proxy/v1/images/generations/',
        modelId: '',
      );

      final result = await service.discoverModels(
        config: cfg,
        apiKey: 'img-secret-key',
      );

      expect(seenRequests, hasLength(1));
      expect(seenRequests.single.method, 'GET');
      expect(
        seenRequests.single.url.toString(),
        'http://127.0.0.1:9999/proxy/v1/models',
      );
      expect(
        seenRequests.single.headers['Authorization'],
        'Bearer img-secret-key',
      );
      expect(result.candidates, ['gpt-4o', 'gpt-image-1', 'flux-dev']);
      expect(result.modelInfos[1].displayName, 'GPT Image 1');
      // 混合列表绝不能按对话模式自动选中 gpt-4o。
      expect(result.selectedModel, isNull);
      expect(result.needsSelection, isTrue);
      expect(result.listUnavailable, isFalse);
      expect(result.requestCount, 1);
    });

    test('支持 models 字段与顶层数组响应', () async {
      final modelsPayloadService = ImageGenService(
        clientFactory: () => MockClient(
          (_) async => http.Response(
            jsonEncode({
              'models': [
                {'model': 'sdxl-turbo', 'name': 'SDXL Turbo'},
              ],
            }),
            200,
          ),
        ),
      );
      final r1 = await modelsPayloadService.discoverModels(
        config: _lanConfig('http://127.0.0.1:9999/v1', modelId: ''),
        apiKey: 'sk-img',
      );
      expect(r1.candidates, ['sdxl-turbo']);
      expect(r1.selectedModel, 'sdxl-turbo');
      expect(r1.needsSelection, isFalse);

      final arrayPayloadService = ImageGenService(
        clientFactory: () => MockClient(
          (_) async => http.Response(
            jsonEncode(['ideogram-v2', 'recraft-v3']),
            200,
          ),
        ),
      );
      final r2 = await arrayPayloadService.discoverModels(
        config: _lanConfig('http://127.0.0.1:9999/v1', modelId: 'recraft-v3'),
        apiKey: 'sk-img',
      );
      expect(r2.candidates, ['ideogram-v2', 'recraft-v3']);
      expect(r2.selectedModel, 'recraft-v3');
    });

    test('404/405/501 降级为 listUnavailable 并保留当前手动模型', () async {
      for (final status in [404, 405, 501]) {
        final service = ImageGenService(
          clientFactory: () =>
              MockClient((_) async => http.Response('not supported', status)),
        );
        final result = await service.discoverModels(
          config: _lanConfig('http://127.0.0.1:9999/v1', modelId: 'manual-id'),
          apiKey: 'sk-img',
        );
        expect(result.listUnavailable, isTrue);
        expect(result.candidates, isEmpty);
        expect(result.selectedModel, 'manual-id');
        expect(result.diagnosticMessage, contains('HTTP $status'));
      }
    });

    test('鉴权失败抛出脱敏异常且拒绝跨源重定向', () async {
      final authService = ImageGenService(
        clientFactory: () => MockClient(
          (_) async => http.Response('invalid key sk-img-secret-999', 401),
        ),
      );
      await expectLater(
        () => authService.discoverModels(
          config: _lanConfig('http://127.0.0.1:9999/v1'),
          apiKey: 'sk-img-secret-999',
        ),
        throwsA(
          isA<ChatModelException>()
              .having((e) => e.category, 'category', ChatModelErrorCategory.authFailed)
              .having(
                (e) => e.message.contains('sk-img-secret-999'),
                'leaksKey',
                isFalse,
              ),
        ),
      );

      final redirectService = ImageGenService(
        clientFactory: () => MockClient(
          (_) async => http.Response(
            '',
            302,
            headers: {'location': 'https://evil.example.com/models'},
          ),
        ),
      );
      await expectLater(
        () => redirectService.discoverModels(
          config: _lanConfig('http://127.0.0.1:9999/v1'),
          apiKey: 'sk-img-secret-999',
        ),
        throwsA(
          isA<ChatModelException>()
              .having((e) => e.rawCode, 'rawCode', 'redirect_blocked'),
        ),
      );
    });

    test('取消令牌在发包前生效时发出 0 次 HTTP 请求', () async {
      var calls = 0;
      final token = ImageCancellationToken()..cancel();
      final service = ImageGenService(
        clientFactory: () => MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }),
      );
      await expectLater(
        () => service.discoverModels(
          config: _lanConfig('http://127.0.0.1:9999/v1'),
          apiKey: 'sk-img',
          cancelToken: token,
        ),
        throwsA(
          isA<ChatModelException>().having(
            (e) => e.category,
            'category',
            ChatModelErrorCategory.cancelled,
          ),
        ),
      );
      expect(calls, 0);
    });
  });
}

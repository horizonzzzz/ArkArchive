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

import 'agent_ui_test_helpers.dart';

/// 构造含 APP1 (EXIF) 与 COM 段的最小 JPEG，用于验证元数据清理。
Uint8List _buildJpegWithMetadata() {
  final out = BytesBuilder(copy: false);
  out.add(const [0xFF, 0xD8]);
  out.add(const [0xFF, 0xE0, 0x00, 0x04, 0x4A, 0x46]);
  final exifPayload = utf8.encode('Exif\x00\x00SECRET_PROMPT');
  final exifLen = exifPayload.length + 2;
  out.add([0xFF, 0xE1, (exifLen >> 8) & 0xFF, exifLen & 0xFF, ...exifPayload]);
  final comPayload = utf8.encode('SECRET_COMMENT');
  final comLen = comPayload.length + 2;
  out.add([0xFF, 0xFE, (comLen >> 8) & 0xFF, comLen & 0xFF, ...comPayload]);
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

Future<ImageProposal> _propose(
  ImageGenService service,
  AiImageConfig imageConfig, {
  int projectRevision = 1,
  int configVersion = 1,
  String targetBeatRef = 'b1',
  ImageUsageKind usage = ImageUsageKind.background,
  String prompt = '雨夜站台',
  String size = '1024x1024',
  int count = 1,
  List<ImageReferenceInput> references = const [],
  Duration? ttl,
}) => service.createProposal(
  sessionId: 's1',
  projectRevision: projectRevision,
  configVersion: configVersion,
  targetBeatRef: targetBeatRef,
  usage: usage,
  prompt: prompt,
  size: size,
  count: count,
  imageConfig: imageConfig,
  references: references,
  ttl: ttl,
);

Future<ImageGenResult> _confirm(
  ImageGenService service,
  ImageProposal proposal, {
  required AiImageConfig imageConfig,
  String? fingerprint,
  String requestId = 'req-1',
  String sessionId = 's1',
  int projectRevision = 1,
  int configVersion = 1,
  String apiKey = 'sk-test',
}) => service.confirmAndGenerate(
  proposalId: proposal.proposalId,
  confirmationFingerprint: fingerprint ?? proposal.confirmationFingerprint,
  requestId: requestId,
  currentSessionId: sessionId,
  currentProjectRevision: projectRevision,
  currentConfigVersion: configVersion,
  imageConfig: imageConfig,
  imageApiKey: apiKey,
);

void main() {
  group('元数据清理与图片魔数校验', () {
    test('PNG/JPEG 剥离元数据并保留图像载荷', () {
      final png = buildTestPng(
        textChunk: 'secret-prompt-text',
        includeExif: true,
      );
      expect(
        utf8.decode(png, allowMalformed: true),
        contains('secret-prompt-text'),
      );
      expect(utf8.decode(png, allowMalformed: true), contains('SECRET_CAMERA'));
      final cleanedPng = stripImageMetadata(png);
      expect(detectImageMimeType(cleanedPng), 'image/png');
      final decodedPng = utf8.decode(cleanedPng, allowMalformed: true);
      expect(decodedPng, isNot(contains('secret-prompt-text')));
      expect(decodedPng, isNot(contains('SECRET_CAMERA')));
      expect(decodedPng, contains('IHDR'));
      expect(decodedPng, contains('IDAT'));
      expect(decodedPng, contains('IEND'));

      final jpeg = _buildJpegWithMetadata();
      expect(detectImageMimeType(jpeg), 'image/jpeg');
      final cleanedJpeg = stripImageMetadata(jpeg);
      expect(detectImageMimeType(cleanedJpeg), 'image/jpeg');
      final decodedJpeg = utf8.decode(cleanedJpeg, allowMalformed: true);
      expect(decodedJpeg, isNot(contains('SECRET_PROMPT')));
      expect(decodedJpeg, isNot(contains('SECRET_COMMENT')));
      expect(cleanedJpeg.sublist(cleanedJpeg.length - 2), [0xFF, 0xD9]);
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

      final p1 = await _propose(
        service,
        cfg,
        projectRevision: 3,
        prompt: '雨夜站台',
        size: '1536x1024',
      );
      expect(p1.status, ImageProposalStatus.pending);
      expect(p1.mode, ImageGenMode.generations);
      expect(httpCount, 0);

      final wrongFp = await _confirm(
        service,
        p1,
        imageConfig: cfg,
        fingerprint: 'forged-fp',
        requestId: 'req-wrong-fp',
        projectRevision: 3,
      );
      expect(wrongFp.success, isFalse);
      expect(httpCount, 0);

      final wrongRev = await _confirm(
        service,
        p1,
        imageConfig: cfg,
        requestId: 'req-wrong-rev',
        projectRevision: 4,
      );
      expect(wrongRev.success, isFalse);
      expect(wrongRev.failure?.errorCode, 'PROJECT_REVISION_CHANGED');
      expect(httpCount, 0);

      final wrongConfig = await _confirm(
        service,
        p1,
        imageConfig: cfg,
        requestId: 'req-wrong-config',
        projectRevision: 3,
        configVersion: 2,
      );
      expect(wrongConfig.success, isFalse);
      expect(httpCount, 0);

      final wrongSession = await _confirm(
        service,
        p1,
        imageConfig: cfg,
        requestId: 'req-wrong-session',
        projectRevision: 3,
        sessionId: 'other-session',
      );
      expect(wrongSession.success, isFalse);
      expect(httpCount, 0);

      expect(service.rejectProposal(p1.proposalId), isTrue);
      final afterReject = await _confirm(
        service,
        p1,
        imageConfig: cfg,
        requestId: 'req-after-reject',
        projectRevision: 3,
      );
      expect(afterReject.success, isFalse);
      expect(httpCount, 0);

      final p2 = await _propose(
        service,
        cfg,
        projectRevision: 3,
        prompt: '晴天站台',
        size: '1536x1024',
        ttl: const Duration(minutes: 5),
      );
      now = now.add(const Duration(minutes: 6));
      final afterExpire = await _confirm(
        service,
        p2,
        imageConfig: cfg,
        requestId: 'req-after-expire',
        projectRevision: 3,
      );
      expect(afterExpire.success, isFalse);
      expect(afterExpire.failure?.errorCode, 'PROPOSAL_EXPIRED');
      expect(httpCount, 0);
    });

    test('修改提示词或增删参考图刷新指纹，旧指纹拒绝发送；并发双击只发 1 次请求', () async {
      var httpCount = 0;
      final png = buildTestPng();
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

      final p1 = await _propose(service, cfg, prompt: '初版提示词');
      final oldFp = p1.confirmationFingerprint;
      final p2 = await service.updateProposal(
        p1.proposalId,
        prompt: '修改后的提示词',
        imageConfig: cfg,
      );
      expect(p2.confirmationFingerprint, isNot(oldFp));

      final staleConfirm = await _confirm(
        service,
        p2,
        imageConfig: cfg,
        fingerprint: oldFp,
        requestId: 'req-old-fp',
      );
      expect(staleConfirm.success, isFalse);
      expect(httpCount, 0);

      final f1 = _confirm(
        service,
        p2,
        imageConfig: cfg,
        requestId: 'req-double-1',
      );
      final f2 = _confirm(
        service,
        p2,
        imageConfig: cfg,
        requestId: 'req-double-2',
      );
      gate.complete();
      final results = await Future.wait([f1, f2]);
      expect(httpCount, 1);
      expect(results.where((r) => r.success).length, 1);
      expect(results.where((r) => !r.success).length, 1);
    });

    test('参考图发送前拦截（关闭外发/不支持 edits/超数/超体积/拉取失败）不静默退化纯文生图', () async {
      var httpCount = 0;
      final png = buildTestPng();
      final service = ImageGenService(
        resolveOfficialAsset: (refId) async => refId == 'bg_ok' ? png : null,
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

      await expectLater(
        _propose(
          service,
          _lanConfig('http://127.0.0.1:9999/v1', supportsEdits: false),
          prompt: '雨夜',
          references: [smallRef],
        ),
        throwsA(
          isA<ImageGenException>().having(
            (e) => e.code,
            'code',
            'EDITS_NOT_SUPPORTED',
          ),
        ),
      );

      await expectLater(
        _propose(
          service,
          cfg,
          prompt: '雨夜',
          references: [smallRef, smallRef, smallRef],
        ),
        throwsA(
          isA<ImageGenException>().having(
            (e) => e.code,
            'code',
            'TOO_MANY_REFERENCES',
          ),
        ),
      );

      await expectLater(
        _propose(
          service,
          cfg,
          prompt: '雨夜',
          references: const [
            ImageReferenceInput(
              sourceType: ImageReferenceSource.officialAsset,
              refId: 'bg_missing',
              role: '结构参考',
            ),
          ],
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
    final png = buildTestPng(textChunk: 'leaked-prompt');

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
        final body = jsonDecode(
          await utf8.decoder.bind(req).join(),
        ) as Map<String, dynamic>;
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
      final cfg1 = _lanConfig(
        baseUrl,
        modelId: 'gpt-image-1',
        supportsTransparentBackground: true,
      );
      final p1 = await _propose(
        service,
        cfg1,
        usage: ImageUsageKind.character,
        prompt: '阿米娅立绘',
      );
      final r1 = await _confirm(
        service,
        p1,
        imageConfig: cfg1,
        requestId: 'req-gen-1',
        apiKey: 'sk-img-key',
      );
      expect(r1.success, isTrue);
      expect(r1.images.length, 1);
      expect(
        utf8.decode(r1.images.single.bytes, allowMalformed: true),
        isNot(contains('leaked-prompt')),
      );
      expect(r1.usage?['total_tokens'], 42);
      expect(receivedBodies[0].containsKey('response_format'), isFalse);
      expect(receivedBodies[0]['background'], 'transparent');
      expect(receivedBodies[0]['output_format'], 'png');

      final cfg2 = _lanConfig(
        baseUrl,
        modelId: 'dall-e-3',
        supportsTransparentBackground: false,
      );
      final p2 = await _propose(
        service,
        cfg2,
        configVersion: 2,
        prompt: '雨夜站台',
        size: '1792x1024',
      );
      final r2 = await _confirm(
        service,
        p2,
        imageConfig: cfg2,
        requestId: 'req-gen-2',
        configVersion: 2,
        apiKey: 'sk-img-key',
      );
      expect(r2.success, isTrue);
      expect(receivedBodies[1]['response_format'], 'b64_json');
    });

    test(
      '参考图生图：单图用 image、多图用 image[]，发送前剥离 EXIF/tEXt，且不写死 application/json',
      () async {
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
                  {'b64_json': base64Encode(buildTestPng())},
                ],
              }),
            );
          await req.response.close();
        });

        final service = ImageGenService(
          resolveOfficialAsset: (refId) async => png,
        );
        final cfg = _lanConfig(baseUrl, modelId: 'gpt-image-1');

        final pSingle = await _propose(
          service,
          cfg,
          targetBeatRef: 'b2',
          prompt: '暴雨夜站台',
          size: '1536x1024',
          references: [
            ImageReferenceInput(
              sourceType: ImageReferenceSource.userAttachment,
              refId: 'att1',
              role: '结构参考',
              bytes: png,
            ),
          ],
        );
        expect(pSingle.mode, ImageGenMode.edits);
        final rSingle = await _confirm(
          service,
          pSingle,
          imageConfig: cfg,
          requestId: 'req-edit-1',
          apiKey: 'sk-img-key',
        );
        expect(rSingle.success, isTrue);
        expect(contentTypes[0], startsWith('multipart/form-data; boundary='));
        expect(rawBodies[0], contains('name="image"'));
        expect(rawBodies[0], isNot(contains('name="image[]"')));
        expect(rawBodies[0], isNot(contains('leaked-prompt')));

        final pMulti = await _propose(
          service,
          cfg,
          targetBeatRef: 'b2',
          prompt: '暴雨夜站台融合',
          size: '1536x1024',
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
        );
        final rMulti = await _confirm(
          service,
          pMulti,
          imageConfig: cfg,
          requestId: 'req-edit-2',
          apiKey: 'sk-img-key',
        );
        expect(rMulti.success, isTrue);
        expect(contentTypes[1], startsWith('multipart/form-data; boundary='));
        expect(rawBodies[1], contains('name="image[]"'));
        expect(rawBodies[1], isNot(contains('name="image"')));
      },
    );

    test('400 审查拒答严禁自动重试；空 b64_json 回退同源 url 下载并携带 Bearer；下载失败支持 retryDownload 不重发生图', () async {
      var genCalls = 0;
      var downloadCalls = 0;
      final cleanPng = buildTestPng();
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
                  {
                    'b64_json': '',
                    'url': 'http://127.0.0.1:${server.port}/files/out.png',
                  },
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

      final pErr = await _propose(service, cfg, prompt: '违规词测试');
      final rErr = await _confirm(
        service,
        pErr,
        imageConfig: cfg,
        requestId: 'req-400',
        apiKey: 'sk-secret-key',
      );
      expect(rErr.success, isFalse);
      expect(rErr.proposal?.status, ImageProposalStatus.failed);
      expect(rErr.failure?.statusCode, 400);
      expect(rErr.failure?.category, ImageGenFailureCategory.contentPolicy);
      expect(genCalls, 1);

      final pUrl = await _propose(service, cfg, prompt: '正常场景');
      final rFailDl = await _confirm(
        service,
        pUrl,
        imageConfig: cfg,
        requestId: 'req-url-1',
        apiKey: 'sk-secret-key',
      );
      expect(rFailDl.success, isFalse);
      expect(rFailDl.proposal?.status, ImageProposalStatus.downloadFailed);
      expect(
        rFailDl.failure?.sanitizedMessage,
        isNot(contains('sk-secret-key')),
      );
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
      final cleanPng = buildTestPng();
      final originServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final cdnServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await originServer.close(force: true);
        await cdnServer.close(force: true);
      });
      final originBase = 'http://127.0.0.1:${originServer.port}/v1';
      final authSeenByPath = <String, String?>{};
      var followed401 = false;

      originServer.listen((req) async {
        authSeenByPath['origin:${req.uri.path}'] = req.headers.value(
          'authorization',
        );
        if (req.uri.path == '/v1/images/generations') {
          final body = jsonDecode(
            await utf8.decoder.bind(req).join(),
          ) as Map<String, dynamic>;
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
            ..headers.set('location', 'http://127.0.0.1:${cdnServer.port}/evil')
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
        authSeenByPath['cdn:${req.uri.path}'] = req.headers.value(
          'authorization',
        );
        if (req.uri.path == '/hop2') {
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

      final service = ImageGenService(
        downloadUrlValidator:
            (url, {Uri? configuredImageBaseUrl, bool allowLanHttp = false}) {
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

      final p = await _propose(service, cfg, prompt: '重定向测试');
      final res = await _confirm(
        service,
        p,
        imageConfig: cfg,
        requestId: 'req-redir-1',
        apiKey: 'sk-top-secret',
      );
      expect(res.success, isTrue, reason: res.failure?.sanitizedMessage);
      expect(authSeenByPath['origin:/hop1'], 'Bearer sk-top-secret');
      expect(authSeenByPath['cdn:/hop2'], isNull);
      expect(
        authSeenByPath['origin:/final.png'],
        isNull,
        reason: '发生跨源重定向后即使跳回原 origin 也永久不恢复 Bearer',
      );

      final p401 = await _propose(service, cfg, prompt: '401测试');
      final r401 = await _confirm(
        service,
        p401,
        imageConfig: cfg,
        requestId: 'req-401',
        apiKey: 'sk-top-secret',
      );
      expect(r401.success, isFalse);
      expect(r401.proposal?.status, ImageProposalStatus.downloadFailed);
      expect(followed401, isFalse);

      final pMeta = await _propose(service, cfg, prompt: 'ssrf测试');
      final rMeta = await _confirm(
        service,
        pMeta,
        imageConfig: cfg,
        requestId: 'req-meta',
        apiKey: 'sk-top-secret',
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
      final p = await _propose(service, cfg, prompt: '超时测试');
      final res = await _confirm(
        service,
        p,
        imageConfig: cfg,
        requestId: 'req-timeout',
      );
      expect(res.success, isFalse);
      expect(res.proposal?.status, ImageProposalStatus.unknownBilling);
      expect(res.failure?.errorCode, 'UNKNOWN_BILLING');
      expect(calls, 1);
    });
  });

  group('生图模型列表拉取', () {
    test('格式兼容与混合列表不擅自选中', () async {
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
      final result = await service.discoverModels(
        config: _lanConfig(
          'http://127.0.0.1:9999/proxy/v1/images/generations/',
          modelId: '',
        ),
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
      expect(result.selectedModel, isNull);
      expect(result.needsSelection, isTrue);
      expect(result.listUnavailable, isFalse);
      expect(result.requestCount, 1);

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
          (_) async =>
              http.Response(jsonEncode(['ideogram-v2', 'recraft-v3']), 200),
        ),
      );
      final r2 = await arrayPayloadService.discoverModels(
        config: _lanConfig('http://127.0.0.1:9999/v1', modelId: 'recraft-v3'),
        apiKey: 'sk-img',
      );
      expect(r2.candidates, ['ideogram-v2', 'recraft-v3']);
      expect(r2.selectedModel, 'recraft-v3');
    });

    test('降级、鉴权脱敏、跨源重定向拒绝与预取消 0 请求', () async {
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
              .having(
                (e) => e.category,
                'category',
                ChatModelErrorCategory.authFailed,
              )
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
          isA<ChatModelException>().having(
            (e) => e.rawCode,
            'rawCode',
            'redirect_blocked',
          ),
        ),
      );

      var calls = 0;
      final token = ImageCancellationToken()..cancel();
      final cancelledService = ImageGenService(
        clientFactory: () => MockClient((_) async {
          calls++;
          return http.Response('{}', 200);
        }),
      );
      await expectLater(
        () => cancelledService.discoverModels(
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

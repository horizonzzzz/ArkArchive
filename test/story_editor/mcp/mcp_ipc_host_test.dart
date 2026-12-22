import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/mcp/mcp.dart';
import 'package:arknights_story_player/story_editor/preview_runner/story_preview_service.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shared/test_helpers.dart';

class _Flags {
  bool imageAllowed = false;
  bool appForeground = true;
  bool focusFollow = true;
}

class _FocusState {
  bool throws = false;
  bool returnsFocused = true;
  final List<Map<String, Object?>> calls = [];
}

class _TestRenderer implements PreviewFrameRenderer {
  _TestRenderer(this.png);

  final Uint8List png;
  bool block = false;
  Completer<void>? gate;
  int frameCalls = 0;

  void hold() {
    block = true;
    gate = Completer<void>();
  }

  void release() {
    block = false;
    final active = gate;
    if (active != null && !active.isCompleted) active.complete();
    gate = null;
  }

  @override
  Future<Uint8List?> renderFrame(PreviewRenderRequest request) async {
    frameCalls += 1;
    if (block) {
      final active = gate;
      if (active != null) await active.future;
    }
    return png;
  }

  @override
  Future<Uint8List?> composeContactSheet({
    required List<PreviewFrame> frames,
    required int width,
    required int height,
  }) async {
    return null;
  }
}

class _Harness {
  _Harness._({
    required this.tmp,
    required this.workspace,
    required this.auth,
    required this.host,
    required this.renderer,
    required this.flags,
    required this.focusState,
    required this.imageAsset,
    required this.sourceRef,
  });

  final Directory tmp;
  final EditorWorkspaceService workspace;
  final McpSessionAuth auth;
  final McpIpcHost host;
  final _TestRenderer renderer;
  final _Flags flags;
  final _FocusState focusState;
  final EditorAsset imageAsset;
  final String sourceRef;

  String get socketPath => host.socketPath;
  String get endpointFilePath => host.endpointFilePath;
  String get projectId => workspace.projectId;
  String get token => auth.pairingToken ?? '';

  static Future<_Harness> create({
    String title = '测试作品',
    bool requireToken = true,
    bool withAsset = true,
    bool withFocusHandler = false,
    DateTime Function()? clock,
  }) async {
    final tmp = Directory.systemTemp.createTempSync('ark_mcp_host_');
    final base = sampleProject(title: title);
    final asset = EditorAsset.create(
      'bg.png',
      pngBytes(4, 4),
      width: 4,
      height: 4,
    );
    final project = withAsset
        ? base.copyWith(assets: {asset.key: asset})
        : base;
    final workspace = await EditorWorkspaceService.open(
      project: project,
      sessionStore: MemoryAgentSessionStore(),
      repository: FakeWorkspaceRepository([project]),
    );
    final flags = _Flags();
    final focusState = _FocusState();
    final auth = McpSessionAuth(
      requirePairingToken: requireToken,
      isImageEgressAllowed: () => flags.imageAllowed,
    );
    final renderer = _TestRenderer(pngBytes(6, 5));
    final previewService = StoryPreviewService(renderer: renderer);
    final host = McpIpcHost(
      auth: auth,
      workspace: workspace,
      previewService: previewService,
      socketPath: '${tmp.path}/arkarchive-mcp.sock',
      endpointFilePath: '${tmp.path}/arkarchive-mcp.endpoint.json',
      focusHandler: withFocusHandler
          ? ({
              required sessionId,
              required projectId,
              sceneRef,
              beatRef,
              commandRef,
            }) async {
              focusState.calls.add({
                'sessionId': sessionId,
                'projectId': projectId,
                'sceneRef': sceneRef,
                'beatRef': beatRef,
                'commandRef': commandRef,
              });
              if (focusState.throws) {
                throw StateError('模拟界面定位失败');
              }
              return {
                'focused': focusState.returnsFocused,
                'sceneRef': sceneRef,
                'beatRef': beatRef,
                'commandRef': commandRef,
              };
            }
          : null,
      isAppForeground: () => flags.appForeground,
      isFocusFollowEnabled: () => flags.focusFollow,
      thumbnailer: (bytes, maxSize) async => pngBytes(4, 3),
      clock: clock,
    );
    await host.start();
    final harness = _Harness._(
      tmp: tmp,
      workspace: workspace,
      auth: auth,
      host: host,
      renderer: renderer,
      flags: flags,
      focusState: focusState,
      imageAsset: asset,
      sourceRef: 'source-main',
    );
    addTearDown(harness.dispose);
    return harness;
  }

  Future<void> dispose() async {
    renderer.release();
    if (host.isRunning) await host.stop();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  }

  McpProjectGrant authorize(
    _TestClient client, {
    bool canWrite = false,
    bool allowImageReturn = false,
    Set<String> importDirs = const {},
    Set<String> attachmentRefs = const {},
  }) {
    final clientId = client.clientId;
    if (clientId == null) fail('客户端尚未完成握手');
    return auth.authorizeProject(
      McpProjectGrant(
        clientId: clientId,
        sourceRef: sourceRef,
        projectId: projectId,
        canWrite: canWrite,
        allowImageReturn: allowImageReturn,
        allowedImportDirs: importDirs,
        allowedAttachmentRefs: attachmentRefs,
      ),
    );
  }
}

class _TestClient {
  _TestClient(this.socket)
    : _lines = StreamIterator(
        socket.cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty),
      );

  final Socket socket;
  final StreamIterator<String> _lines;
  int _seq = 0;
  String? clientId;

  static Future<_TestClient> connect(String socketPath) async {
    final socket = await Socket.connect(
      InternetAddress(socketPath, type: InternetAddressType.unix),
      0,
    );
    return _TestClient(socket);
  }

  void send(Map<String, Object?> frame) {
    socket.add(utf8.encode('${jsonEncode(frame)}\n'));
  }

  Future<Map<String, dynamic>> nextFrame({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final hasNext = await _lines.moveNext().timeout(timeout);
    if (!hasNext) {
      fail('IPC 连接已关闭，未收到期望帧');
    }
    final decoded = jsonDecode(_lines.current);
    if (decoded is! Map) fail('收到非对象帧：${_lines.current}');
    return Map<String, dynamic>.from(decoded);
  }

  Future<Map<String, dynamic>> hello({
    String? protocol,
    String? apiVersion,
    String? token,
    String? clientName,
    String id = 'hello-1',
  }) async {
    send({
      'type': 'hello',
      'id': id,
      'protocol': protocol ?? 'arkarchive-mcp-ipc',
      'apiVersion': apiVersion ?? '1.0.0',
      'token': ?token,
      'clientName': clientName ?? '测试 MCP 客户端',
    });
    final frame = await nextFrame();
    expect(frame['type'], 'hello_ack');
    expect(frame['id'], id);
    if (frame['ok'] == true) {
      clientId = frame['sessionId'] as String?;
    }
    return frame;
  }

  Future<Map<String, dynamic>> request(
    String method,
    Map<String, Object?> params, {
    String? id,
  }) async {
    final requestId = id ?? 'req-${++_seq}';
    send({
      'type': 'request',
      'id': requestId,
      'method': method,
      'params': params,
    });
    while (true) {
      final frame = await nextFrame();
      if (frame['type'] == 'response' && frame['id'] == requestId) {
        return frame;
      }
    }
  }

  Future<void> close() async {
    socket.destroy();
    try {
      await _lines.cancel();
    } on Object {
      // 连接已销毁时忽略流取消异常。
    }
  }
}

Map<String, Object?> _resultStructured(Map<String, dynamic> response) {
  expect(response['ok'], isTrue, reason: '请求应成功：$response');
  final result = response['result'] as Map;
  return Map<String, Object?>.from(result['structured'] as Map);
}

List<Map<String, Object?>> _resultImages(Map<String, dynamic> response) {
  expect(response['ok'], isTrue, reason: '请求应成功：$response');
  final result = response['result'] as Map;
  return [
    for (final image in (result['images'] as List? ?? const []))
      Map<String, Object?>.from(image as Map),
  ];
}

void _expectError(Map<String, dynamic> response, String code) {
  expect(response['ok'], isFalse, reason: '请求应失败：$response');
  final error = response['error'] as Map;
  expect(error['code'], code, reason: '错误码不匹配：$response');
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<String> _openSession(
  _TestClient client, {
  required String sourceRef,
  bool expectWrite = false,
}) async {
  final response = await client.request('story_open', {
    'sourceRef': sourceRef,
    'mode': 'copy',
  });
  final structured = _resultStructured(response);
  expect(structured['canWrite'], expectWrite);
  final sessionId = structured['sessionId'] as String;
  expect(sessionId, startsWith('sess_'));
  return sessionId;
}

Map<String, Object?> _previewParams(
  String sessionId, {
  int waitMs = 0,
}) => {
  'sessionId': sessionId,
  'waitMs': waitMs,
  'samples': [
    {
      'commandRef': 'c1',
      'label': '开场',
      'offsetMs': [0],
    },
  ],
  'evidence': ['frames'],
};

void main() {
  group('McpIpcHost 路径解析与生命周期', () {
    test('默认 socket 路径与 CLI 的 resolveArkarchiveSocketPath 规则一致', () {
      expect(
        resolveMcpSocketPath(
          environment: const {'APPDATA': r'C:\Users\demo\AppData\Roaming'},
          platform: 'windows',
          home: r'C:\Users\demo',
        ),
        r'C:\Users\demo\AppData\Roaming\arknights_story_player\arkarchive-mcp.sock',
      );
      expect(
        resolveMcpSocketPath(
          environment: const {'USERPROFILE': r'C:\Users\demo'},
          platform: 'windows',
        ),
        r'C:\Users\demo\AppData\Roaming\arknights_story_player\arkarchive-mcp.sock',
      );
      expect(
        resolveMcpSocketPath(
          environment: const {},
          platform: 'macos',
          home: '/Users/demo',
        ),
        '/Users/demo/Library/Application Support/arknights_story_player/arkarchive-mcp.sock',
      );
      expect(
        resolveMcpSocketPath(
          environment: const {'XDG_DATA_HOME': '/data'},
          platform: 'linux',
          home: '/home/demo',
        ),
        '/data/arknights_story_player/arkarchive-mcp.sock',
      );
      expect(
        resolveMcpSocketPath(
          environment: const {'HOME': '/home/demo'},
          platform: 'linux',
        ),
        '/home/demo/.local/share/arknights_story_player/arkarchive-mcp.sock',
      );
    });

    test('启动写发现文件、停止清理 socket 与 endpoint 文件', () async {
      final harness = await _Harness.create();
      expect(harness.host.isRunning, isTrue);

      final endpointFile = File(harness.endpointFilePath);
      expect(endpointFile.existsSync(), isTrue);
      final endpoint = jsonDecode(endpointFile.readAsStringSync()) as Map;
      expect(endpoint['socketPath'], harness.socketPath);
      expect(endpoint['apiVersion'], '1.0.0');
      expect(endpoint['pid'], pid);
      expect(File(harness.socketPath).existsSync(), isTrue);

      await harness.host.stop();
      expect(harness.host.isRunning, isFalse);
      expect(File(harness.socketPath).existsSync(), isFalse);
      expect(endpointFile.existsSync(), isFalse);
    });

    test('启动时清理残留旧 socket 文件', () async {
      final tmp = Directory.systemTemp.createTempSync('ark_mcp_stale_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final socketPath = '${tmp.path}/ark.sock';
      final stale = File(socketPath)..writeAsStringSync('stale');
      expect(stale.existsSync(), isTrue);
      final workspace = await EditorWorkspaceService.open(
        project: sampleProject(),
        sessionStore: MemoryAgentSessionStore(),
        repository: FakeWorkspaceRepository([sampleProject()]),
      );
      final host = McpIpcHost(
        workspace: workspace,
        auth: McpSessionAuth(requirePairingToken: false),
        socketPath: socketPath,
        endpointFilePath: '${tmp.path}/endpoint.json',
      );
      await host.start();
      addTearDown(() async {
        if (host.isRunning) await host.stop();
      });
      final client = await _TestClient.connect(socketPath);
      addTearDown(client.close);
      final ack = await client.hello(token: null, clientName: 'stale-test');
      expect(ack['ok'], isTrue);
    });
  });

  group('McpIpcHost 握手、诊断与未授权隔离', () {
    test('协议、版本、令牌校验与未授权仅诊断且不泄露作品信息', () async {
      final harness = await _Harness.create(title: '绝密作品标题_不应对未授权连接可见');
      final client = await _TestClient.connect(harness.socketPath);
      addTearDown(client.close);

      // 未握手前请求只返回 UNAUTHORIZED。
      final beforeHello = await client.request('story_status', const {});
      _expectError(beforeHello, 'UNAUTHORIZED');

      final wrongProtocol = await client.hello(
        protocol: 'other-protocol',
        token: harness.token,
        id: 'h-protocol',
      );
      expect(wrongProtocol['ok'], isFalse);
      expect((wrongProtocol['error'] as Map)['code'], 'HOST_PROTOCOL_ERROR');

      final wrongVersion = await client.hello(
        apiVersion: '2.0.0',
        token: harness.token,
        id: 'h-version',
      );
      expect(wrongVersion['ok'], isFalse);
      expect(wrongVersion['apiVersion'], '1.0.0');
      expect((wrongVersion['error'] as Map)['code'], 'VERSION_MISMATCH');

      final wrongToken = await client.hello(
        token: 'invalid-token',
        id: 'h-token',
      );
      expect(wrongToken['ok'], isFalse);
      expect((wrongToken['error'] as Map)['code'], 'UNAUTHORIZED');

      final ack = await client.hello(
        token: harness.token,
        clientName: '外部 Agent',
        id: 'h-ok',
      );
      expect(ack['ok'], isTrue);
      expect(ack['apiVersion'], '1.0.0');
      expect(ack['hostName'], '方舟档案室');
      expect(ack['hostVersion'], '1.0.0');
      expect(client.clientId, startsWith('client_'));
      final capabilities = Map<String, Object?>.from(
        ack['capabilities'] as Map,
      );
      final tools = (capabilities['tools'] as List).cast<String>();
      expect(tools, hasLength(14));
      expect(tools, containsAll(<String>[
        'story_status',
        'story_open',
        'story_read',
        'command_catalog',
        'asset_search',
        'asset_preview',
        'asset_import',
        'story_patch',
        'story_validate',
        'story_preview',
        'story_job',
        'evidence_read',
        'story_undo',
        'story_focus',
      ]));
      expect(tools, isNot(contains('image_propose')));

      // 重复握手被拒绝。
      final duplicateHello = await client.hello(
        token: harness.token,
        id: 'h-dup',
      );
      expect(duplicateHello['ok'], isFalse);
      expect(
        (duplicateHello['error'] as Map)['code'],
        'HOST_PROTOCOL_ERROR',
      );

      // 未授权诊断不泄露作品标题、作品 ID、来源引用或任何会话信息。
      final statusResponse = await client.request('story_status', const {});
      final status = _resultStructured(statusResponse);
      expect(status['authorized'], isFalse);
      expect(status['canWrite'], isFalse);
      expect(status['authorizedProjects'], isEmpty);
      expect(status['activeSessions'], isEmpty);
      final rawStatus = jsonEncode(statusResponse);
      expect(rawStatus, isNot(contains('绝密作品标题')));
      expect(rawStatus, isNot(contains(harness.projectId)));
      expect(rawStatus, isNot(contains(harness.sourceRef)));

      final openDenied = await client.request('story_open', {
        'sourceRef': harness.sourceRef,
        'mode': 'copy',
      });
      _expectError(openDenied, 'NOT_AUTHORIZED');
      expect(jsonEncode(openDenied), isNot(contains('绝密作品标题')));

      // 未知工具与禁止暴露的工具一律拒绝。
      final imagePropose = await client.request('image_propose', {
        'prompt': '生成一张图',
      });
      _expectError(imagePropose, 'INVALID_ARGUMENT');
      final readFile = await client.request('read_file', {
        'path': harness.socketPath,
      });
      _expectError(readFile, 'INVALID_ARGUMENT');
      final secrets = await client.request('get_config', const {});
      _expectError(secrets, 'INVALID_ARGUMENT');

      // 命令目录属于公开静态资料，可正常查询。
      final catalog = await client.request('command_catalog', {
        'keyword': 'dialogue',
      });
      expect(catalog['ok'], isTrue);

      final clientId = client.clientId!;
      await client.close();
      await _waitUntil(
        () => harness.auth.client(clientId)?.state ==
            McpClientState.disconnected,
      );
    });

    test('hello 令牌旋转后旧令牌立即失效', () async {
      final harness = await _Harness.create();
      final oldToken = harness.token;
      final newToken = harness.auth.rotatePairingToken();
      expect(newToken, isNot(oldToken));
      final client = await _TestClient.connect(harness.socketPath);
      addTearDown(client.close);
      final oldAck = await client.hello(token: oldToken, id: 'h-old');
      expect(oldAck['ok'], isFalse);
      expect((oldAck['error'] as Map)['code'], 'UNAUTHORIZED');
      final newAck = await client.hello(token: newToken, id: 'h-new');
      expect(newAck['ok'], isTrue);
    });
  });

  group('McpIpcHost 只读会话、路径边界与图片门控', () {
    test('只读会话拒绝写入、导入、撤销，合法 importEntryRef 路径受控', () async {
      final harness = await _Harness.create(title: '只读测试作品');
      final importDir = Directory('${harness.tmp.path}/imports')..createSync();
      final importFile = File('${importDir.path}/candidate.png')
        ..writeAsBytesSync(pngBytes(5, 5));
      final client = await _TestClient.connect(harness.socketPath);
      addTearDown(client.close);
      final ack = await client.hello(
        token: harness.token,
        clientName: '只读客户端',
      );
      expect(ack['ok'], isTrue);
      harness.authorize(
        client,
        canWrite: false,
        allowImageReturn: true,
        importDirs: {importDir.path},
        attachmentRefs: const {'att-1'},
      );
      final sessionId = await _openSession(
        client,
        sourceRef: harness.sourceRef,
      );

      final readResponse = await client.request('story_read', {
        'sessionId': sessionId,
        'view': 'outline',
      });
      expect(readResponse['ok'], isTrue);

      // 只读会话禁止修改、导入与撤销。
      final patchDenied = await client.request('story_patch', {
        'sessionId': sessionId,
        'baseRevision': harness.workspace.revision,
        'requestId': 'readonly-patch',
        'operations': [
          {'op': 'set_metadata', 'title': '不应写入'},
        ],
      });
      _expectError(patchDenied, 'NOT_AUTHORIZED');
      final undoDenied = await client.request('story_undo', {
        'sessionId': sessionId,
        'baseRevision': harness.workspace.revision,
        'requestId': 'readonly-undo',
      });
      _expectError(undoDenied, 'NOT_AUTHORIZED');

      // asset_search 仅返回不透明 importEntryRef，不暴露磁盘路径。
      final searchResponse = await client.request('asset_search', {
        'sessionId': sessionId,
      });
      final search = _resultStructured(searchResponse);
      final items = (search['items'] as List)
          .map((item) => Map<String, Object?>.from(item as Map))
          .toList();
      final importItem = items.firstWhere(
        (item) => item['source'] == 'importDir',
      );
      final entryRef = importItem['importEntryRef'] as String;
      expect(entryRef, startsWith('imp_'));
      expect(importItem.containsKey('path'), isFalse);
      expect(importItem.containsKey('uri'), isFalse);
      expect(importItem.containsKey('directoryPath'), isFalse);
      final searchJson = jsonEncode(searchResponse);
      expect(searchJson, isNot(contains(importDir.path)));
      expect(searchJson, isNot(contains(importFile.path)));

      final importDenied = await client.request('asset_import', {
        'sessionId': sessionId,
        'importEntryRef': entryRef,
      });
      _expectError(importDenied, 'NOT_AUTHORIZED');

      // 直接传磁盘路径或穿越路径不会进入文件读取。
      final directPathDenied = await client.request('asset_import', {
        'sessionId': sessionId,
        'importEntryRef': importFile.path,
      });
      _expectError(directPathDenied, 'NOT_AUTHORIZED');
      final traversalDenied = await client.request('asset_import', {
        'sessionId': sessionId,
        'importEntryRef': '${importDir.path}/../outside.png',
      });
      _expectError(traversalDenied, 'NOT_AUTHORIZED');
    });

    test('asset_preview、story_preview、evidence_read 受全局与会话双重图片门控', () async {
      final harness = await _Harness.create(title: '图片门控作品');
      final client = await _TestClient.connect(harness.socketPath);
      addTearDown(client.close);
      final ack = await client.hello(token: harness.token, clientName: '图片客户端 A');
      expect(ack['ok'], isTrue);
      harness.authorize(
        client,
        allowImageReturn: true,
        attachmentRefs: const {'att-image'},
      );
      final sessionA = await _openSession(
        client,
        sourceRef: harness.sourceRef,
      );

      // 全局图片外发关闭，即使会话允许也不返回字节。
      harness.flags.imageAllowed = false;
      final blockedAsset = await client.request('asset_preview', {
        'sessionId': sessionA,
        'assetRef': harness.imageAsset.key,
        'size': 64,
      });
      final blockedAssetStructured = _resultStructured(blockedAsset);
      expect(_resultImages(blockedAsset), isEmpty);
      expect(blockedAssetStructured['imageEgressBlocked'], isTrue);
      expect(blockedAssetStructured['visualReviewRequired'], isTrue);

      final blockedPreview = await client.request(
        'story_preview',
        _previewParams(sessionA, waitMs: 5000),
      );
      final blockedPreviewStructured = _resultStructured(blockedPreview);
      expect(_resultImages(blockedPreview), isEmpty);
      expect(blockedPreviewStructured['imageEgressBlocked'], isTrue);
      expect(blockedPreviewStructured['visualReviewRequired'], isTrue);
      final blockedReportId = blockedPreviewStructured['reportId'] as String;

      final blockedEvidence = await client.request('evidence_read', {
        'reportId': blockedReportId,
        'includeImage': true,
      });
      final blockedEvidenceStructured = _resultStructured(blockedEvidence);
      expect(_resultImages(blockedEvidence), isEmpty);
      expect(blockedEvidenceStructured['imageEgressBlocked'], isTrue);

      // 全局允许但会话未允许（B 为 read-only + allowImageReturn=false）同样不返回字节。
      final clientB = await _TestClient.connect(harness.socketPath);
      addTearDown(clientB.close);
      final ackB = await clientB.hello(
        token: harness.token,
        clientName: '图片客户端 B',
      );
      expect(ackB['ok'], isTrue);
      harness.authorize(clientB, allowImageReturn: false);
      final sessionB = await _openSession(
        clientB,
        sourceRef: harness.sourceRef,
      );
      harness.flags.imageAllowed = true;
      final sessionBlockedAsset = await clientB.request('asset_preview', {
        'sessionId': sessionB,
        'assetRef': harness.imageAsset.key,
        'size': 64,
      });
      final sessionBlockedStructured = _resultStructured(sessionBlockedAsset);
      expect(_resultImages(sessionBlockedAsset), isEmpty);
      expect(sessionBlockedStructured['imageEgressBlocked'], isTrue);

      final sessionBlockedPreview = await clientB.request(
        'story_preview',
        _previewParams(sessionB, waitMs: 5000),
      );
      final sessionBlockedPreviewStructured =
          _resultStructured(sessionBlockedPreview);
      expect(_resultImages(sessionBlockedPreview), isEmpty);
      expect(
        sessionBlockedPreviewStructured['imageEgressBlocked'],
        isTrue,
      );

      // 全局与会话同时允许：返回合法 image/png base64 并记录 sentFrameIds。
      final allowedAsset = await client.request('asset_preview', {
        'sessionId': sessionA,
        'assetRef': harness.imageAsset.key,
        'size': 64,
      });
      final allowedAssetImages = _resultImages(allowedAsset);
      expect(allowedAssetImages, hasLength(1));
      expect(allowedAssetImages.single['mimeType'], 'image/png');
      expect(
        base64Decode(allowedAssetImages.single['data'] as String),
        isNotEmpty,
      );

      final allowedPreview = await client.request(
        'story_preview',
        _previewParams(sessionA, waitMs: 5000),
      );
      final allowedPreviewStructured = _resultStructured(allowedPreview);
      final allowedImages = _resultImages(allowedPreview);
      expect(allowedImages, isNotEmpty);
      for (final image in allowedImages) {
        expect(image['mimeType'], 'image/png');
        expect(
          base64Decode(image['data'] as String),
          isNotEmpty,
        );
      }
      final sentFrameIds = (allowedPreviewStructured['sentFrameIds'] as List)
          .cast<String>();
      expect(sentFrameIds, isNotEmpty);
      final imageFrameIds = [
        for (final image in allowedImages)
          if (image['frameId'] is String) image['frameId'] as String,
      ];
      for (final frameId in imageFrameIds) {
        expect(sentFrameIds, contains(frameId));
      }
      expect(allowedPreviewStructured['imageReturned'], isTrue);

      final allowedEvidence = await client.request('evidence_read', {
        'reportId': allowedPreviewStructured['reportId'],
        'includeImage': true,
      });
      final allowedEvidenceStructured = _resultStructured(allowedEvidence);
      final evidenceImages = _resultImages(allowedEvidence);
      expect(evidenceImages, isNotEmpty);
      for (final image in evidenceImages) {
        expect(image['mimeType'], 'image/png');
        expect(base64Decode(image['data'] as String), isNotEmpty);
      }
      expect(allowedEvidenceStructured['sentFrameIds'], isNotEmpty);
    });

    test('story_focus 在后台、关闭跟随、定位失败时温和降级且不抛错', () async {
      final harness = await _Harness.create(withFocusHandler: true);
      final client = await _TestClient.connect(harness.socketPath);
      addTearDown(client.close);
      final ack = await client.hello(token: harness.token, clientName: '焦点客户端');
      expect(ack['ok'], isTrue);
      harness.authorize(client);
      final sessionId = await _openSession(
        client,
        sourceRef: harness.sourceRef,
      );

      // 应用在后台
      harness.flags.appForeground = false;
      final background = await client.request('story_focus', {
        'sessionId': sessionId,
        'sceneRef': 'scene-1',
      });
      final backgroundStructured = _resultStructured(background);
      expect(backgroundStructured['focused'], isFalse);
      expect(backgroundStructured['reason'], 'app_background');
      expect(harness.focusState.calls, isEmpty);

      // 用户关闭跟随定位
      harness.flags.appForeground = true;
      harness.flags.focusFollow = false;
      final followDisabled = await client.request('story_focus', {
        'sessionId': sessionId,
        'sceneRef': 'scene-1',
      });
      final followStructured = _resultStructured(followDisabled);
      expect(followStructured['focused'], isFalse);
      expect(followStructured['reason'], 'follow_disabled');
      expect(harness.focusState.calls, isEmpty);

      // 回调抛错时降级为 focus_failed，不向客户端抛异常。
      harness.flags.focusFollow = true;
      harness.focusState.throws = true;
      final failed = await client.request('story_focus', {
        'sessionId': sessionId,
        'sceneRef': 'scene-1',
      });
      final failedStructured = _resultStructured(failed);
      expect(failedStructured['focused'], isFalse);
      expect(failedStructured['reason'], 'focus_failed');

      // 正常回调返回定位结果。
      harness.focusState.throws = false;
      harness.focusState.returnsFocused = true;
      final focused = await client.request('story_focus', {
        'sessionId': sessionId,
        'sceneRef': 'scene-1',
        'beatRef': 'beat-2',
        'commandRef': 'c3',
      });
      final focusedStructured = _resultStructured(focused);
      expect(focusedStructured['focused'], isTrue);
      expect(focusedStructured['sceneRef'], 'scene-1');
      expect(focusedStructured['beatRef'], 'beat-2');
      expect(focusedStructured['commandRef'], 'c3');
      expect(harness.focusState.calls, hasLength(2));
    });
  });

  group('McpIpcHost 写流程、跨会话隔离、任务与接管', () {
    test('补丁幂等/冲突、预览任务查询取消、证据过期与跨会话隔离', () async {
      final harness = await _Harness.create(title: '写流程作品');
      harness.flags.imageAllowed = true;

      final clientA = await _TestClient.connect(harness.socketPath);
      addTearDown(clientA.close);
      final ackA = await clientA.hello(
        token: harness.token,
        clientName: '写会话 A',
      );
      expect(ackA['ok'], isTrue);
      harness.authorize(clientA, canWrite: true, allowImageReturn: true);
      final sessionA = await _openSession(
        clientA,
        sourceRef: harness.sourceRef,
        expectWrite: true,
      );
      expect(harness.workspace.revision, 0);

      final clientB = await _TestClient.connect(harness.socketPath);
      addTearDown(clientB.close);
      final ackB = await clientB.hello(
        token: harness.token,
        clientName: '只读会话 B',
      );
      expect(ackB['ok'], isTrue);
      harness.authorize(clientB, canWrite: false, allowImageReturn: true);
      final sessionB = await _openSession(
        clientB,
        sourceRef: harness.sourceRef,
      );

      // 会话 B 不能读取会话 A。
      final crossRead = await clientB.request('story_read', {
        'sessionId': sessionA,
        'view': 'outline',
      });
      _expectError(crossRead, 'NOT_AUTHORIZED');

      // 过期版本冲突。
      final conflict = await clientA.request('story_patch', {
        'sessionId': sessionA,
        'baseRevision': 99,
        'requestId': 'conflict-1',
        'operations': [
          {'op': 'set_metadata', 'title': '冲突写入'},
        ],
      });
      _expectError(conflict, 'REVISION_CONFLICT');

      // 正式提交并验证幂等重放。
      final patchParams = {
        'sessionId': sessionA,
        'baseRevision': 0,
        'requestId': 'edit-001',
        'operations': [
          {'op': 'set_metadata', 'title': 'MCP 改名'},
        ],
      };
      final applied = await clientA.request('story_patch', patchParams);
      final appliedStructured = _resultStructured(applied);
      expect(appliedStructured['revision'], 1);
      expect(harness.workspace.revision, 1);
      final replayed = await clientA.request('story_patch', patchParams);
      final replayedStructured = _resultStructured(replayed);
      expect(replayedStructured['replayed'], isTrue);
      expect(replayedStructured['revision'], 1);
      expect(harness.workspace.revision, 1);

      // 试播完成后证据可读，并记录 sentFrameIds。
      final previewResponse = await clientA.request(
        'story_preview',
        _previewParams(sessionA, waitMs: 5000),
      );
      final previewStructured = _resultStructured(previewResponse);
      expect(previewStructured['status'], 'completed');
      final reportId = previewStructured['reportId'] as String;
      final jobId = previewStructured['jobId'] as String;
      expect(previewStructured['stale'], isFalse);
      expect(_resultImages(previewResponse), isNotEmpty);

      // 会话 B 无法读取 A 的报告或查询/取消 A 的任务。
      final crossEvidence = await clientB.request('evidence_read', {
        'reportId': reportId,
      });
      _expectError(crossEvidence, 'NOT_AUTHORIZED');
      final crossJob = await clientB.request('story_job', {
        'jobId': jobId,
        'action': 'status',
      });
      _expectError(crossJob, 'JOB_NOT_FOUND');
      final crossCancel = await clientB.request('story_job', {
        'jobId': jobId,
        'action': 'cancel',
      });
      _expectError(crossJob, 'JOB_NOT_FOUND');
      expect(crossCancel['ok'], isFalse);

      final ownJob = await clientA.request('story_job', {
        'jobId': jobId,
        'action': 'status',
      });
      final ownJobStructured = _resultStructured(ownJob);
      expect(ownJobStructured['jobId'], jobId);
      expect(ownJobStructured['reportId'], reportId);
      expect(ownJobStructured['status'], 'completed');

      // 写入新批次后旧报告被标记过期。
      final patchTwo = await clientA.request('story_patch', {
        'sessionId': sessionA,
        'baseRevision': 1,
        'requestId': 'edit-002',
        'operations': [
          {'op': 'set_metadata', 'title': 'MCP 二次改名'},
        ],
      });
      final patchTwoStructured = _resultStructured(patchTwo);
      expect(patchTwoStructured['revision'], 2);
      final staleEvidence = await clientA.request('evidence_read', {
        'reportId': reportId,
        'includeImage': false,
      });
      final staleStructured = _resultStructured(staleEvidence);
      expect(staleStructured['stale'], isTrue);

      // 撤销自己的最近批次，版本继续推进且内容恢复。
      final undone = await clientA.request('story_undo', {
        'sessionId': sessionA,
        'baseRevision': 2,
        'requestId': 'undo-001',
        'targetRequestId': 'edit-002',
      });
      final undoneStructured = _resultStructured(undone);
      expect(undoneStructured['revision'], 3);
      expect(harness.workspace.project.title, 'MCP 改名');

      // 只读会话 B 撤销被拒绝。
      final readOnlyUndo = await clientB.request('story_undo', {
        'sessionId': sessionB,
        'baseRevision': 3,
        'requestId': 'undo-b',
        'targetRequestId': 'edit-001',
      });
      _expectError(readOnlyUndo, 'NOT_AUTHORIZED');

      // 撤销 A 会话后，A 的写请求失效；B 获得写权限但不能撤销 A 的旧批次。
      await harness.host.revokeSession(sessionA);
      final revokedPatch = await clientA.request('story_patch', {
        'sessionId': sessionA,
        'baseRevision': harness.workspace.revision,
        'requestId': 'late-after-revoke',
        'operations': [
          {'op': 'set_metadata', 'title': '撤销后写入'},
        ],
      });
      _expectError(revokedPatch, 'NOT_AUTHORIZED');

      harness.authorize(clientB, canWrite: true, allowImageReturn: true);
      final sessionBWrite = await _openSession(
        clientB,
        sourceRef: harness.sourceRef,
        expectWrite: true,
      );
      final crossUndo = await clientB.request('story_undo', {
        'sessionId': sessionBWrite,
        'baseRevision': harness.workspace.revision,
        'requestId': 'undo-foreign',
        'targetRequestId': 'edit-001',
      });
      _expectError(crossUndo, 'NOT_AUTHORIZED');

      // B 提交自己的批次。
      final bPatch = await clientB.request('story_patch', {
        'sessionId': sessionBWrite,
        'baseRevision': harness.workspace.revision,
        'requestId': 'edit-b',
        'operations': [
          {'op': 'set_metadata', 'title': 'B 会话改名'},
        ],
      });
      final bPatchStructured = _resultStructured(bPatch);
      expect(harness.workspace.project.title, 'B 会话改名');
      expect(bPatchStructured['revision'], 4);

      // 启动一个阻塞的后台试播任务，然后由用户接管作品。
      harness.renderer.hold();
      final runningPreview = await clientB.request(
        'story_preview',
        _previewParams(sessionBWrite, waitMs: 0),
      );
      final runningStructured = _resultStructured(runningPreview);
      final runningJobId = runningStructured['jobId'] as String;
      expect(runningStructured.containsKey('reportId'), isTrue);

      // 并发上限：同会话再发起预览被拒绝。
      final overLimit = await clientB.request(
        'story_preview',
        _previewParams(sessionBWrite, waitMs: 0),
      );
      _expectError(overLimit, 'INVALID_ARGUMENT');

      await harness.host.takeoverProject(harness.projectId);
      final cancelledJob = await clientB.request('story_job', {
        'jobId': runningJobId,
        'action': 'status',
      });
      final cancelledStructured = _resultStructured(cancelledJob);
      expect(cancelledStructured['status'], 'cancelled');
      harness.renderer.release();

      // 用户接管后即使 baseRevision 未变，旧会话迟到写入也被拒绝。
      final currentRevision = harness.workspace.revision;
      expect(currentRevision, 4);
      final latePatch = await clientB.request('story_patch', {
        'sessionId': sessionBWrite,
        'baseRevision': currentRevision,
        'requestId': 'late-after-takeover',
        'operations': [
          {'op': 'set_metadata', 'title': '接管后迟到写入'},
        ],
      });
      _expectError(latePatch, 'NOT_AUTHORIZED');
      final lateUndo = await clientB.request('story_undo', {
        'sessionId': sessionBWrite,
        'baseRevision': currentRevision,
        'requestId': 'undo-after-takeover',
      });
      _expectError(lateUndo, 'NOT_AUTHORIZED');
      expect(harness.workspace.revision, currentRevision);

      // 未注入 focusHandler 时温和降级。
      final noHandlerFocus = await clientB.request('story_focus', {
        'sessionId': sessionB,
      });
      final noHandlerStructured = _resultStructured(noHandlerFocus);
      expect(noHandlerStructured['focused'], isFalse);
      expect(noHandlerStructured['reason'], 'focus_not_supported');
    });

    test('story_job 取消本会话运行中任务', () async {
      final harness = await _Harness.create(title: '取消任务作品');
      final client = await _TestClient.connect(harness.socketPath);
      addTearDown(client.close);
      final ack = await client.hello(token: harness.token, clientName: '取消客户端');
      expect(ack['ok'], isTrue);
      harness.authorize(client, canWrite: true);
      final sessionId = await _openSession(
        client,
        sourceRef: harness.sourceRef,
        expectWrite: true,
      );

      harness.renderer.hold();
      final start = await client.request(
        'story_preview',
        _previewParams(sessionId, waitMs: 0),
      );
      final startStructured = _resultStructured(start);
      final jobId = startStructured['jobId'] as String;
      expect(jobId, startsWith('job_'));

      final status = await client.request('story_job', {
        'jobId': jobId,
        'action': 'status',
        'waitMs': 100,
      });
      final statusStructured = _resultStructured(status);
      expect(statusStructured['jobId'], jobId);
      expect(statusStructured['status'], anyOf('queued', 'running'));

      final cancel = await client.request('story_job', {
        'jobId': jobId,
        'action': 'cancel',
      });
      final cancelStructured = _resultStructured(cancel);
      expect(cancelStructured['status'], 'cancelled');
      harness.renderer.release();

      final unknownJob = await client.request('story_job', {
        'jobId': 'job_not_exists',
        'action': 'status',
      });
      _expectError(unknownJob, 'JOB_NOT_FOUND');
    });

    test('关闭连接立即取消在途任务并使临时授权失效', () async {
      final harness = await _Harness.create(title: '断线作品');
      final client = await _TestClient.connect(harness.socketPath);
      final ack = await client.hello(token: harness.token, clientName: '断线客户端');
      expect(ack['ok'], isTrue);
      final clientId = client.clientId!;
      harness.authorize(client, canWrite: true);
      final sessionId = await _openSession(
        client,
        sourceRef: harness.sourceRef,
        expectWrite: true,
      );
      harness.renderer.hold();
      final start = await client.request(
        'story_preview',
        _previewParams(sessionId, waitMs: 0),
      );
      final jobId = _resultStructured(start)['jobId'] as String;
      await client.close();
      await _waitUntil(
        () => harness.auth.client(clientId)?.state ==
            McpClientState.disconnected,
      );
      expect(harness.auth.session(sessionId)?.revoked, isTrue);
      expect(harness.auth.projectGrantsForClient(clientId), isEmpty);
      expect(harness.workspace.revision, 0);
      harness.renderer.release();

      // 重连后是新的客户端连接，没有旧授权，也不能继续访问旧任务。
      final reconnect = await _TestClient.connect(harness.socketPath);
      addTearDown(reconnect.close);
      final reconnectAck = await reconnect.hello(
        token: harness.token,
        clientName: '断线重连客户端',
      );
      expect(reconnectAck['ok'], isTrue);
      expect(reconnect.clientId, isNot(clientId));
      final oldStatus = await reconnect.request('story_job', {
        'jobId': jobId,
        'action': 'status',
      });
      _expectError(oldStatus, 'JOB_NOT_FOUND');
      final oldOpen = await reconnect.request('story_open', {
        'sourceRef': harness.sourceRef,
      });
      _expectError(oldOpen, 'NOT_AUTHORIZED');
    });
  });
}

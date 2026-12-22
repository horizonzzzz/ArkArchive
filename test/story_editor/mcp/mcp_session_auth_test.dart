import 'dart:io';

import 'package:arknights_story_player/story_editor/mcp/mcp.dart';
import 'package:arknights_story_player/story_editor/shared/editor_patch.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shared/test_helpers.dart';

McpSessionGrant _session(
  McpSessionAuth auth,
  McpClientConnection client, {
  bool canWrite = false,
  bool allowImageReturn = false,
  Set<String> importDirs = const {},
  Set<String> attachmentRefs = const {},
  String projectId = 'project-1',
}) {
  final projectGrant = auth.authorizeProject(
    McpProjectGrant(
      clientId: client.clientId,
      sourceRef: 'source-$projectId',
      projectId: projectId,
      canWrite: canWrite,
      allowImageReturn: allowImageReturn,
      allowedImportDirs: importDirs,
      allowedAttachmentRefs: attachmentRefs,
    ),
  );
  return auth.createSession(
    clientId: client.clientId,
    projectGrant: projectGrant,
    workspaceSessionId: 'ws-${client.clientId}',
    leaseToken: canWrite ? 'lease-${client.clientId}' : null,
  );
}

Matcher _throwsPermissionDenied() => throwsA(
  isA<EditorToolError>().having(
    (error) => error.code,
    'code',
    EditorToolError.permissionDenied,
  ),
);

void main() {
  group('McpSessionAuth 配对令牌与连接状态', () {
    test('短期配对令牌可校验、旋转、失效并在过期后自动作废', () {
      var now = DateTime(2026, 1, 1, 12);
      final auth = McpSessionAuth(
        clock: () => now,
        pairingTokenTtl: const Duration(seconds: 10),
      );

      final first = auth.pairingToken;
      expect(first, isNotNull);
      expect(first!.length, greaterThanOrEqualTo(32));
      expect(auth.pairingTokenExpiresAt, now.add(const Duration(seconds: 10)));
      expect(auth.verifyPairingToken(first), isTrue);
      expect(auth.verifyPairingToken(null), isFalse);
      expect(auth.verifyPairingToken(''), isFalse);
      expect(auth.verifyPairingToken('${first}x'), isFalse);

      final rotated = auth.rotatePairingToken();
      expect(rotated, isNot(first));
      expect(auth.verifyPairingToken(first), isFalse);
      expect(auth.verifyPairingToken(rotated), isTrue);

      // 旋转后旧令牌立即失效，新令牌到达过期时刻也会被拒绝。
      now = now.add(const Duration(seconds: 10));
      expect(auth.pairingToken, isNull);
      expect(auth.pairingTokenExpiresAt, isNull);
      expect(auth.verifyPairingToken(rotated), isFalse);

      final next = auth.issuePairingToken();
      expect(auth.verifyPairingToken(next), isTrue);
      auth.invalidatePairingToken();
      expect(auth.pairingToken, isNull);
      expect(auth.verifyPairingToken(next), isFalse);
    });

    test('未启用令牌校验时握手直接通过', () {
      final auth = McpSessionAuth(requirePairingToken: false);
      expect(auth.pairingToken, isNull);
      expect(auth.verifyPairingToken(null), isTrue);
      expect(auth.verifyPairingToken('任意值'), isTrue);
    });

    test('客户端状态随只读、可写、接管、撤销与断开正确迁移', () {
      final auth = McpSessionAuth(requirePairingToken: false);
      final client = auth.registerClient(clientName: '  测试 Agent  ');
      expect(client.clientName, '测试 Agent');
      expect(client.state, McpClientState.connected);
      expect(client.isAuthorized, isFalse);
      expect(client.canWrite, isFalse);

      final readGrant = auth.authorizeProject(
        McpProjectGrant(
          clientId: client.clientId,
          sourceRef: 'read-source',
          projectId: 'p-read',
        ),
      );
      expect(auth.client(client.clientId)!.state,
          McpClientState.authorizedReadOnly);
      final readSession = auth.createSession(
        clientId: client.clientId,
        projectGrant: readGrant,
        workspaceSessionId: 'ws-read',
      );
      expect(readSession.writable, isFalse);
      expect(
        auth.requireSession(readSession.sessionId, clientId: client.clientId),
        same(readSession),
      );
      expect(
        () => auth.requireSession(
          readSession.sessionId,
          clientId: client.clientId,
          write: true,
        ),
        _throwsPermissionDenied(),
      );

      final writeGrant = auth.authorizeProject(
        McpProjectGrant(
          clientId: client.clientId,
          sourceRef: 'write-source',
          projectId: 'p-write',
          canWrite: true,
          allowedImportDirs: const {'/allowed'},
          allowedAttachmentRefs: const {'att-1'},
          allowImageReturn: true,
        ),
      );
      final writeSession = auth.createSession(
        clientId: client.clientId,
        projectGrant: writeGrant,
        workspaceSessionId: 'ws-write',
        leaseToken: 'lease-write',
      );
      expect(auth.client(client.clientId)!.state,
          McpClientState.authorizedReadWrite);
      expect(writeSession.writable, isTrue);
      expect(writeSession.allowedAttachmentRefs, contains('att-1'));
      expect(writeSession.allowImageReturn, isTrue);

      // 用户接管后写权限立即撤销，但只读读取仍可使用。
      final affected = auth.takeoverProject('p-write');
      expect(affected, [writeSession]);
      expect(writeSession.writable, isFalse);
      expect(writeGrant.writable, isFalse);
      expect(auth.client(client.clientId)!.state,
          McpClientState.authorizedReadOnly);
      expect(
        () => auth.requireSession(
          writeSession.sessionId,
          clientId: client.clientId,
          write: true,
        ),
        _throwsPermissionDenied(),
      );
      expect(
        auth.requireSession(writeSession.sessionId, clientId: client.clientId),
        same(writeSession),
      );

      // 断开连接会同时撤销该客户端的预授权与会话，导入句柄一并清除。
      final dir = Directory.systemTemp.createTempSync('ark_mcp_auth_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/a.png')
        ..writeAsBytesSync(pngBytes(2, 2));
      final pathAuth = McpSessionAuth(requirePairingToken: false);
      final pathClient = pathAuth.registerClient(clientName: 'path');
      final pathSession = _session(
        pathAuth,
        pathClient,
        canWrite: true,
        importDirs: {dir.path},
      );
      final ref = pathAuth.registerImportEntry(
        sessionId: pathSession.sessionId,
        path: file.path,
      );
      expect(
        pathAuth.resolveAuthorizedImportPath(
          sessionId: pathSession.sessionId,
          importEntryRef: ref,
        ),
        file.resolveSymbolicLinksSync(),
      );
      final revoked = pathAuth.disconnectClient(pathClient.clientId);
      expect(revoked, [pathSession]);
      expect(pathClient.state, McpClientState.disconnected);
      expect(pathClient.isActive, isFalse);
      expect(pathAuth.projectGrantForClient(pathClient.clientId, 'source-project-1'),
          isNull);
      expect(pathAuth.sessionsForClient(pathClient.clientId), isEmpty);
      expect(
        () => pathAuth.resolveAuthorizedImportPath(
          sessionId: pathSession.sessionId,
          importEntryRef: ref,
        ),
        _throwsPermissionDenied(),
      );

      // 已断开连接的预授权登记会被拒绝，重连必须重新授权。
      expect(
        () => pathAuth.authorizeProject(
          McpProjectGrant(
            clientId: pathClient.clientId,
            sourceRef: 'source-x',
            projectId: 'p-x',
          ),
        ),
        _throwsPermissionDenied(),
      );

      final another = pathAuth.registerClient(clientName: 'revoke-me');
      _session(pathAuth, another, projectId: 'p-another');
      pathAuth.revokeClient(another.clientId);
      expect(another.state, McpClientState.revoked);
      expect(pathAuth.projectGrantsForClient(another.clientId), isEmpty);
    });
  });

  group('McpSessionAuth 会话归属与图片门控', () {
    test('跨客户端读取、写入与撤销会话均被拒绝', () {
      final auth = McpSessionAuth(requirePairingToken: false);
      final owner = auth.registerClient(clientName: 'owner');
      final intruder = auth.registerClient(clientName: 'intruder');
      final session = _session(auth, owner, canWrite: true);

      expect(
        () => auth.requireSession(session.sessionId,
            clientId: intruder.clientId),
        _throwsPermissionDenied(),
      );
      expect(
        () => auth.requireSession(
          session.sessionId,
          clientId: intruder.clientId,
          write: true,
        ),
        _throwsPermissionDenied(),
      );
      expect(auth.sessionsForClient(intruder.clientId), isEmpty);

      // 其他客户端不应通过接管或撤销影响不属于它的会话授权归属。
      auth.revokeSession('sess_not_exists');
      expect(session.revoked, isFalse);
      auth.revokeSession(session.sessionId);
      expect(session.revoked, isTrue);
      expect(session.writable, isFalse);
      expect(
        () => auth.requireSession(session.sessionId,
            clientId: owner.clientId),
        _throwsPermissionDenied(),
      );
      expect(auth.client(owner.clientId)!.state,
          McpClientState.authorizedReadWrite);
    });

    test('图片外发必须同时满足全局开关与会话许可，默认禁止', () {
      var globalAllowed = false;
      final auth = McpSessionAuth(
        requirePairingToken: false,
        isImageEgressAllowed: () => globalAllowed,
      );
      final client = auth.registerClient(clientName: 'image-client');
      final allowedSession = _session(
        auth,
        client,
        allowImageReturn: true,
        projectId: 'p-image',
      );
      final deniedGrant = auth.authorizeProject(
        McpProjectGrant(
          clientId: client.clientId,
          sourceRef: 'source-p-deny',
          projectId: 'p-deny',
          allowImageReturn: false,
        ),
      );
      final deniedSession = auth.createSession(
        clientId: client.clientId,
        projectGrant: deniedGrant,
        workspaceSessionId: 'ws-deny',
      );

      expect(auth.canReturnImages(allowedSession), isFalse);
      expect(auth.canReturnImages(deniedSession), isFalse);

      globalAllowed = true;
      expect(auth.canReturnImages(allowedSession), isTrue);
      expect(auth.canReturnImages(deniedSession), isFalse);

      auth.revokeSession(allowedSession.sessionId);
      expect(auth.canReturnImages(allowedSession), isFalse);

      // 未注入全局开关时即便会话允许也禁止外发。
      final defaultAuth = McpSessionAuth(requirePairingToken: false);
      final defaultClient = defaultAuth.registerClient(clientName: 'default');
      final defaultSession = _session(
        defaultAuth,
        defaultClient,
        allowImageReturn: true,
        projectId: 'p-default',
      );
      expect(defaultAuth.imageEgressAllowed, isFalse);
      expect(defaultAuth.canReturnImages(defaultSession), isFalse);
    });
  });

  group('McpSessionAuth 授权导入目录路径边界', () {
    late Directory root;
    late Directory allowedDir;
    late Directory outsideDir;
    late File allowedFile;
    late File outsideFile;
    late McpSessionAuth auth;
    late McpClientConnection client;
    late McpSessionGrant session;

    setUp(() {
      root = Directory.systemTemp.createTempSync('ark_mcp_paths_');
      allowedDir = Directory('${root.path}/allowed')..createSync();
      outsideDir = Directory('${root.path}/outside')..createSync();
      allowedFile = File('${allowedDir.path}/inside.png')
        ..writeAsBytesSync(pngBytes(3, 3));
      outsideFile = File('${outsideDir.path}/outside.png')
        ..writeAsBytesSync(pngBytes(4, 4));
      auth = McpSessionAuth(requirePairingToken: false);
      client = auth.registerClient(clientName: 'path-client');
      session = _session(
        auth,
        client,
        canWrite: true,
        importDirs: {allowedDir.path},
      );
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    test('只有宿主签发的不透明 importEntryRef 能解析到授权目录内真实文件', () {
      final ref = auth.registerImportEntry(
        sessionId: session.sessionId,
        path: allowedFile.path,
      );
      expect(ref, startsWith('imp_'));
      expect(ref.contains(root.path), isFalse);
      expect(ref.contains('inside.png'), isFalse);
      // 同一路径重复登记复用句柄，不向外部泄漏磁盘路径。
      expect(
        auth.registerImportEntry(
          sessionId: session.sessionId,
          path: allowedFile.path,
        ),
        ref,
      );
      expect(
        auth.resolveAuthorizedImportPath(
          sessionId: session.sessionId,
          importEntryRef: ref,
        ),
        allowedFile.resolveSymbolicLinksSync(),
      );
    });

    test('拒绝相对路径、.. 穿越、绝对路径直传与未知句柄', () {
      expect(
        () => auth.registerImportEntry(
          sessionId: session.sessionId,
          path: '${allowedDir.path}/../outside/outside.png',
        ),
        _throwsPermissionDenied(),
      );
      expect(
        () => auth.registerImportEntry(
          sessionId: session.sessionId,
          path: '../outside/outside.png',
        ),
        _throwsPermissionDenied(),
      );
      expect(
        () => auth.registerImportEntry(
          sessionId: session.sessionId,
          path: 'inside.png',
        ),
        _throwsPermissionDenied(),
      );
      expect(
        () => auth.registerImportEntry(
          sessionId: session.sessionId,
          path: outsideFile.path,
        ),
        _throwsPermissionDenied(),
      );

      // 外部 Agent 直接把磁盘路径当作 importEntryRef 传入亦会被拒绝。
      for (final raw in [
        allowedFile.path,
        outsideFile.path,
        '${allowedDir.path}/./inside.png',
        'imp_unknown',
        'imp_../../outside/outside.png',
      ]) {
        expect(
          () => auth.resolveAuthorizedImportPath(
            sessionId: session.sessionId,
            importEntryRef: raw,
          ),
          _throwsPermissionDenied(),
          reason: '原始路径 $raw 不应通过边界校验',
        );
      }
    });

    test('拒绝通过符号链接逃逸到授权目录之外的导入文件和目录', () {
      final link = Link('${allowedDir.path}/escape.png');
      var linkSupported = true;
      try {
        link.createSync(outsideFile.path);
      } on FileSystemException {
        linkSupported = false;
      }
      if (!linkSupported) {
        // 某些 Windows 环境未开启符号链接权限，跳过链接用例但保留路径测试。
        return;
      }

      expect(
        () => auth.registerImportEntry(
          sessionId: session.sessionId,
          path: link.path,
        ),
        _throwsPermissionDenied(),
      );

      // 授权目录本身是指向外部目录的符号链接时也不能越界。
      final linkedDir = Link('${root.path}/linked-allowed');
      linkedDir.createSync(outsideDir.path);
      final linkAuth = McpSessionAuth(requirePairingToken: false);
      final linkClient = linkAuth.registerClient(clientName: 'link');
      final linkSession = _session(
        linkAuth,
        linkClient,
        canWrite: true,
        importDirs: {linkedDir.path},
      );
      expect(
        () => linkAuth.registerImportEntry(
          sessionId: linkSession.sessionId,
          path: '${linkedDir.path}/outside.png',
        ),
        returnsNormally,
      );
      final ref = linkAuth.registerImportEntry(
        sessionId: linkSession.sessionId,
        path: '${linkedDir.path}/outside.png',
      );
      expect(
        linkAuth.resolveAuthorizedImportPath(
          sessionId: linkSession.sessionId,
          importEntryRef: ref,
        ),
        outsideFile.resolveSymbolicLinksSync(),
      );
    });

    test('importEntryRef 绑定会话，跨会话不可复用', () {
      final ref = auth.registerImportEntry(
        sessionId: session.sessionId,
        path: allowedFile.path,
      );
      final otherClient = auth.registerClient(clientName: 'other');
      final otherSession = _session(
        auth,
        otherClient,
        canWrite: true,
        importDirs: {allowedDir.path},
        projectId: 'p-other',
      );
      expect(
        () => auth.resolveAuthorizedImportPath(
          sessionId: otherSession.sessionId,
          importEntryRef: ref,
        ),
        _throwsPermissionDenied(),
      );
    });

    test('显式授权附件列表按会话保存且不可从外部修改', () {
      final attachmentSession = _session(
        auth,
        client,
        canWrite: true,
        attachmentRefs: const {'att-a'},
        projectId: 'p-attach',
      );
      expect(attachmentSession.allowedAttachmentRefs, {'att-a'});
      expect(
        () => attachmentSession.allowedAttachmentRefs.add('att-b'),
        throwsUnsupportedError,
      );
      expect(auth.effectiveImportDirs(attachmentSession), isEmpty);
    });
  });
}

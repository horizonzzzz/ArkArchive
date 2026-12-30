import 'dart:convert';
import 'dart:io';

import 'package:arknights_story_player/story_editor/mcp/mcp.dart';
import 'package:flutter_test/flutter_test.dart';

Matcher _throwsMcpError(String code, {String? messageContains}) {
  var matcher = isA<McpToolError>().having((error) => error.code, 'code', code);
  if (messageContains != null) {
    matcher = matcher.having(
      (error) => error.message,
      'message',
      contains(messageContains),
    );
  }
  return throwsA(matcher);
}

void main() {
  group('McpAuthManager 令牌管理', () {
    test('自动生成高熵令牌并支持设置、轮换与校验', () {
      final auth = McpAuthManager();
      addTearDown(auth.dispose);

      final first = auth.token;
      expect(first, isNotNull);
      expect(first, isNotEmpty);
      final decoded = base64Url.decode(base64Url.normalize(first!));
      expect(decoded.length, greaterThanOrEqualTo(32));
      expect(auth.verifyToken(first), isTrue);
      expect(auth.verifyToken('$first-x'), isFalse);
      expect(auth.verifyToken(''), isFalse);
      expect(auth.verifyToken(null), isFalse);

      final rotated = auth.rotateToken();
      expect(rotated, isNot(first));
      expect(auth.verifyToken(first), isFalse);
      expect(auth.verifyToken(rotated), isTrue);
      expect(auth.pairingToken, rotated);
    });

    test('关闭自动生成时不暴露令牌，明文设置后校验区分内容', () {
      final auth = McpAuthManager(autoGenerateToken: false);
      addTearDown(auth.dispose);

      expect(auth.hasToken, isFalse);
      expect(auth.verifyToken('anything'), isFalse);

      auth.setToken('secret-token');
      expect(auth.hasToken, isTrue);
      expect(auth.verifyToken('secret-token'), isTrue);
      expect(auth.verifyToken('secret-tokem'), isFalse);
      expect(auth.verifyToken('secret-token-longer'), isFalse);

      expect(() => auth.setToken('   '), throwsArgumentError);

      auth.clearToken();
      expect(auth.hasToken, isFalse);
      expect(auth.verifyToken('secret-token'), isFalse);
    });
  });

  group('McpAuthManager 作品授权', () {
    test('默认授权直接可写，可降级为只读并可撤销', () {
      final auth = McpAuthManager(autoGenerateToken: false);
      addTearDown(auth.dispose);

      auth.authorizeProject('p1', title: '第一幕');
      final grant = auth.grantFor('p1');
      expect(grant, isNotNull);
      expect(grant!.canWrite, isTrue);
      expect(grant.writable, isTrue);
      expect(grant.projectTitle, '第一幕');
      expect(auth.isAuthorized('p1'), isTrue);
      expect(auth.canWriteProject('p1'), isTrue);
      expect(auth.isAuthorized('p2'), isFalse);

      auth.setProjectWritable('p1', false);
      expect(auth.canWriteProject('p1'), isFalse);
      expect(auth.grantFor('p1')!.canWrite, isFalse);

      auth.setProjectWritable('p1', true);
      expect(auth.canWriteProject('p1'), isTrue);

      auth.revokeProject('p1');
      expect(auth.isAuthorized('p1'), isFalse);
      expect(auth.grantFor('p1'), isNull);
      expect(auth.grants, isEmpty);
    });

    test('重复授权更新标题与权限，空作品 ID 被拒绝', () {
      final auth = McpAuthManager(autoGenerateToken: false);
      addTearDown(auth.dispose);

      auth.authorizeProject('p1', title: '旧标题');
      auth.authorizeProject('p1', title: '新标题', canWrite: false);
      expect(auth.grants, hasLength(1));
      expect(auth.grantFor('p1')!.projectTitle, '新标题');
      expect(auth.canWriteProject('p1'), isFalse);

      expect(() => auth.authorizeProject('  '), throwsArgumentError);
    });

    test('停止并接管作品后旧会话立即失去写许可但保留只读访问', () {
      final auth = McpAuthManager(autoGenerateToken: false);
      addTearDown(auth.dispose);

      auth.authorizeProject('p1');
      final session = auth.registerSession(clientName: 'cli', clientVersion: '1');
      auth.bindSessionProject(session.mcpSessionId, 'p1');
      expect(auth.canSessionWrite(session, 'p1'), isTrue);

      var notifications = 0;
      auth.addListener(() => notifications += 1);

      expect(auth.stopAndTakeOverProject('p1'), isTrue);
      expect(auth.grantFor('p1')!.writeRevoked, isTrue);
      expect(auth.canWriteProject('p1'), isFalse);
      expect(auth.isAuthorized('p1'), isTrue);
      expect(auth.canSessionWrite(session, 'p1'), isFalse);
      expect(notifications, 1);

      auth.authorizeProject('p1', title: '重新授权');
      expect(auth.canWriteProject('p1'), isTrue);
      expect(auth.canSessionWrite(session, 'p1'), isTrue);
    });
  });

  group('McpAuthManager 会话追踪', () {
    test('注册会话生成唯一 ID 并记录客户端信息', () {
      final auth = McpAuthManager(autoGenerateToken: false);
      addTearDown(auth.dispose);

      final first = auth.registerSession(clientName: 'claude', clientVersion: '0.1');
      final second = auth.registerSession(clientName: 'codex', clientVersion: '2.0');
      expect(first.mcpSessionId, startsWith('mcp_'));
      expect(second.mcpSessionId, isNot(first.mcpSessionId));
      expect(first.clientName, 'claude');
      expect(first.clientVersion, '0.1');
      expect(first.boundProjectId, isNull);
      expect(first.revoked, isFalse);
      expect(auth.activeSessions, hasLength(2));
      expect(() => auth.registerSession(mcpSessionId: first.mcpSessionId), throwsArgumentError);
    });

    test('绑定作品切换租约并支持写入计数', () {
      final auth = McpAuthManager(autoGenerateToken: false);
      addTearDown(auth.dispose);

      final session = auth.registerSession();
      expect(
        auth.bindSessionProject(
          session.mcpSessionId,
          'p1',
          workspaceSessionId: 'ws1',
          leaseToken: 'lease1',
        ),
        isTrue,
      );
      expect(session.boundProjectId, 'p1');
      expect(session.workspaceSessionId, 'ws1');
      expect(session.leaseToken, 'lease1');

      auth.bindSessionProject(
        session.mcpSessionId,
        'p1',
        workspaceSessionId: 'ws2',
      );
      expect(session.workspaceSessionId, 'ws2');
      expect(session.leaseToken, 'lease1');

      auth.bindSessionProject(
        session.mcpSessionId,
        'p2',
        workspaceSessionId: 'ws3',
        leaseToken: 'lease3',
      );
      expect(session.boundProjectId, 'p2');
      expect(session.workspaceSessionId, 'ws3');
      expect(session.leaseToken, 'lease3');

      expect(auth.recordSessionWrite(session.mcpSessionId), isTrue);
      expect(auth.recordSessionWrite(session.mcpSessionId), isTrue);
      expect(session.writeCount, 2);

      auth.clearSessionBinding(session.mcpSessionId);
      expect(session.boundProjectId, isNull);
      expect(session.workspaceSessionId, isNull);
      expect(session.leaseToken, isNull);
    });

    test('单会话可覆盖返图开关并恢复跟随全局配置', () {
      final auth = McpAuthManager(autoGenerateToken: false);
      addTearDown(auth.dispose);

      final session = auth.registerSession();
      expect(session.allowImageReturn, isTrue);
      expect(session.allowImageReturnOverridden, isFalse);

      expect(auth.setSessionAllowImageReturn(session.mcpSessionId, false), isTrue);
      expect(session.allowImageReturn, isFalse);
      expect(session.allowImageReturnOverridden, isTrue);

      auth.setDefaultAllowImageReturn(true);
      expect(session.allowImageReturn, isFalse);

      expect(auth.setSessionAllowImageReturn(session.mcpSessionId, null), isTrue);
      expect(session.allowImageReturn, isTrue);
      expect(session.allowImageReturnOverridden, isFalse);

      auth.setDefaultAllowImageReturn(false);
      expect(session.allowImageReturn, isFalse);
      expect(auth.registerSession().allowImageReturn, isFalse);
    });

    test('停止并接管会话或吊销会话会阻止后续写入与访问', () {
      final auth = McpAuthManager(autoGenerateToken: false);
      addTearDown(auth.dispose);

      auth.authorizeProject('p1');
      final writable = auth.registerSession();
      final revoked = auth.registerSession();

      expect(auth.stopAndTakeOverSession(writable.mcpSessionId), isTrue);
      expect(writable.writeRevoked, isTrue);
      expect(writable.revoked, isFalse);
      expect(writable.canWrite, isFalse);
      expect(auth.canSessionWrite(writable, 'p1'), isFalse);
      expect(auth.recordSessionWrite(writable.mcpSessionId), isTrue);

      expect(auth.revokeSession(revoked.mcpSessionId), isTrue);
      expect(revoked.revoked, isTrue);
      expect(auth.activeSessions, isNot(contains(revoked)));
      expect(auth.recordSessionWrite(revoked.mcpSessionId), isFalse);
      expect(revoked.writeCount, 0);
    });
  });

  group('McpAuthManager 本地导入白名单', () {
    late Directory root;
    late Directory allowedDir;
    late Directory siblingDir;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('arkarchive_mcp_auth_');
      allowedDir = Directory('${root.path}${Platform.pathSeparator}assets')
        ..createSync(recursive: true);
      siblingDir = Directory('${root.path}${Platform.pathSeparator}assets-shadow')
        ..createSync(recursive: true);
    });

    tearDown(() async {
      if (root.existsSync()) {
        await root.delete(recursive: true);
      }
    });

    test('允许白名单目录内普通文件并返回规范化真实路径', () {
      final file = File('${allowedDir.path}${Platform.pathSeparator}image.png')
        ..writeAsBytesSync([1, 2, 3, 4]);
      final auth = McpAuthManager(
        autoGenerateToken: false,
        allowedImportDirs: [allowedDir.path],
      );
      addTearDown(auth.dispose);

      final verified = auth.validateImportFilePath(file.path);
      expect(verified.path, file.resolveSymbolicLinksSync());
      expect(verified.existsSync(), isTrue);

      auth.addAllowedImportDir(siblingDir.path);
      expect(auth.allowedImportDirs, hasLength(2));
      auth.removeAllowedImportDir(siblingDir.path);
      expect(auth.allowedImportDirs, hasLength(1));
      auth.clearAllowedImportDirs();
      expect(auth.allowedImportDirs, isEmpty);
    });

    test('拒绝空路径、相对路径、父目录、URL 与空字节', () {
      final auth = McpAuthManager(
        autoGenerateToken: false,
        allowedImportDirs: [allowedDir.path],
      );
      addTearDown(auth.dispose);

      final file = File('${allowedDir.path}${Platform.pathSeparator}image.png')
        ..writeAsBytesSync([1]);
      final invalidPaths = <String, String>{
        '': 'INVALID_ARGUMENT',
        '   ': 'INVALID_ARGUMENT',
        'relative/image.png': 'INVALID_ARGUMENT',
        '${allowedDir.path}${Platform.pathSeparator}..${Platform.pathSeparator}escape.png':
            'INVALID_ARGUMENT',
        '${allowedDir.path}/../escape.png': 'INVALID_ARGUMENT',
        'file:///${file.path}': 'INVALID_ARGUMENT',
        'https://example.com/image.png': 'INVALID_ARGUMENT',
        '${allowedDir.path}${Platform.pathSeparator}bad\u0000name.png':
            'INVALID_ARGUMENT',
      };

      for (final entry in invalidPaths.entries) {
        expect(
          () => auth.validateImportFilePath(entry.key),
          _throwsMcpError(entry.value),
          reason: '路径 ${entry.key} 应被拒绝',
        );
      }
    });

    test('拒绝未配置白名单、不存在的文件和目录目标', () {
      final file = File('${allowedDir.path}${Platform.pathSeparator}image.png')
        ..writeAsBytesSync([1]);
      final noDirs = McpAuthManager(autoGenerateToken: false);
      addTearDown(noDirs.dispose);
      expect(
        () => noDirs.validateImportFilePath(file.path),
        _throwsMcpError('NOT_AUTHORIZED'),
      );

      final auth = McpAuthManager(
        autoGenerateToken: false,
        allowedImportDirs: [allowedDir.path],
      );
      addTearDown(auth.dispose);
      expect(
        () => auth.validateImportFilePath(
          '${allowedDir.path}${Platform.pathSeparator}missing.png',
        ),
        _throwsMcpError('INVALID_ARGUMENT', messageContains: '不存在'),
      );
      expect(
        () => auth.validateImportFilePath(allowedDir.path),
        _throwsMcpError('INVALID_ARGUMENT'),
      );
    });

    test('严格目录前缀匹配防止同名兄弟目录与目录外文件绕过', () {
      final siblingFile = File('${siblingDir.path}${Platform.pathSeparator}secret.png')
        ..writeAsBytesSync([1, 2, 3]);
      final outsideFile = File('${root.path}${Platform.pathSeparator}outside.png')
        ..writeAsBytesSync([1, 2, 3]);
      final auth = McpAuthManager(
        autoGenerateToken: false,
        allowedImportDirs: [allowedDir.path],
      );
      addTearDown(auth.dispose);

      expect(
        () => auth.validateImportFilePath(siblingFile.path),
        _throwsMcpError('NOT_AUTHORIZED'),
      );
      expect(
        () => auth.validateImportFilePath(outsideFile.path),
        _throwsMcpError('NOT_AUTHORIZED'),
      );

      if (Platform.isWindows) {
        final upperDir = allowedDir.path.toUpperCase();
        final file = File('${allowedDir.path}${Platform.pathSeparator}case.png')
          ..writeAsBytesSync([1]);
        final mixedPath = '$upperDir${Platform.pathSeparator}case.png';
        final verified = auth.validateImportFilePath(mixedPath);
        expect(verified.path, file.resolveSymbolicLinksSync());
      }
    });

    test('拒绝超过大小上限的文件并接受恰好等于上限的文件', () {
      final exact = File('${allowedDir.path}${Platform.pathSeparator}exact.bin')
        ..writeAsBytesSync([1, 2, 3, 4]);
      final oversized = File('${allowedDir.path}${Platform.pathSeparator}big.bin')
        ..writeAsBytesSync([1, 2, 3, 4, 5]);
      final auth = McpAuthManager(
        autoGenerateToken: false,
        maxAssetBytes: 4,
        allowedImportDirs: [allowedDir.path],
      );
      addTearDown(auth.dispose);

      expect(auth.validateImportFilePath(exact.path).path, exact.resolveSymbolicLinksSync());
      expect(
        () => auth.validateImportFilePath(oversized.path),
        _throwsMcpError('INVALID_ARGUMENT', messageContains: '过大'),
      );
    });

    test('拒绝通过符号链接或目录联接逃逸到白名单目录之外的文件', () {
      final outsideDir = Directory('${root.path}${Platform.pathSeparator}outside')
        ..createSync(recursive: true);
      final outsideFile = File('${outsideDir.path}${Platform.pathSeparator}secret.png')
        ..writeAsBytesSync([9, 9, 9]);
      final linkPath = '${allowedDir.path}${Platform.pathSeparator}escape-link';
      var linked = false;
      if (Platform.isWindows) {
        final result = Process.runSync(
          'cmd',
          ['/c', 'mklink', '/J', linkPath, outsideDir.path],
          runInShell: false,
        );
        linked = result.exitCode == 0;
      } else {
        Link(linkPath).createSync(outsideDir.path);
        linked = true;
      }
      expect(linked, isTrue, reason: '测试环境需要能够创建符号链接或目录联接');
      addTearDown(() {
        try {
          Link(linkPath).deleteSync();
        } on FileSystemException {
          try {
            Directory(linkPath).deleteSync();
          } on FileSystemException {
            // 清理失败不影响断言结果，临时根目录随后会递归删除。
          }
        }
      });

      final escapedFile = Platform.isWindows
          ? File('$linkPath${Platform.pathSeparator}secret.png')
          : File('$linkPath${Platform.pathSeparator}secret.png');
      expect(escapedFile.existsSync(), isTrue);
      expect(escapedFile.path, isNot(outsideFile.path));

      final auth = McpAuthManager(
        autoGenerateToken: false,
        allowedImportDirs: [allowedDir.path],
      );
      addTearDown(auth.dispose);
      expect(
        () => auth.validateImportFilePath(escapedFile.path),
        _throwsMcpError('NOT_AUTHORIZED'),
      );
    });
  });
}

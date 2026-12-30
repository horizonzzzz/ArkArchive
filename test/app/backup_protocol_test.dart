import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:arknights_story_player/app/backup/backup_config.dart';
import 'package:arknights_story_player/app/backup/backup_manifest.dart';
import 'package:arknights_story_player/app/backup/backup_remote.dart';
import 'package:arknights_story_player/app/backup/s3_client.dart';
import 'package:arknights_story_player/app/backup/webdav_client.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import '../helpers/backup_fakes.dart';
import '../helpers/memory_cache.dart';

void main() {
  group('S3SigV4Signer 与 S3Client', () {
    test('与 AWS 官方 S3 SigV4 GET 测试向量完全一致', () {
      // 参考 AWS S3 Signature Version 4 官方文档示例：GET Object
      final headers = S3SigV4Signer.signRequest(
        method: 'GET',
        uri: Uri.parse('https://examplebucket.s3.amazonaws.com/test.txt'),
        region: 'us-east-1',
        accessKeyId: 'AKIAIOSFODNN7EXAMPLE',
        secretAccessKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
        headers: const {'Range': 'bytes=0-9'},
        timestamp: DateTime.utc(2013, 5, 24, 0, 0, 0),
      );
      expect(headers['x-amz-date'], '20130524T000000Z');
      expect(
        headers['x-amz-content-sha256'],
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        headers['Authorization'],
        'AWS4-HMAC-SHA256 '
        'Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, '
        'SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, '
        'Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41',
      );
    });

    test('支持 Path-Style 与 Virtual-Host Style 路由并映射状态码', () async {
      final seenUris = <Uri>[];
      final mock = MockClient((request) async {
        seenUris.add(request.url);
        expect(
          request.headers['Authorization'],
          startsWith('AWS4-HMAC-SHA256 '),
        );
        if (request.method == 'HEAD' && request.url.path.endsWith('/missing')) {
          return http.Response('', 404);
        }
        if (request.method == 'GET') {
          return http.Response.bytes(utf8.encode('ok'), 200);
        }
        return http.Response('', 200);
      });

      final pathClient = S3Client(
        config: const S3Config(
          endpoint: 'https://r2.example.com',
          region: 'auto',
          bucket: 'ark-bucket',
          accessKeyId: 'ak',
          secretAccessKey: 'sk',
          prefix: 'backup/',
          pathStyle: true,
        ),
        client: mock,
        clock: () => DateTime.utc(2026, 12, 12),
      );
      await pathClient.testConnection();
      expect(await pathClient.head('missing'), isFalse);
      final bytes = await pathClient.get('manifest.json');
      expect(utf8.decode(bytes!), 'ok');
      expect(
        seenUris[0].toString(),
        'https://r2.example.com/ark-bucket/backup/manifest.json',
      );
      expect(
        seenUris[2].toString(),
        'https://r2.example.com/ark-bucket/backup/manifest.json',
      );

      final vhostClient = S3Client(
        config: const S3Config(
          endpoint: 'https://s3.us-east-1.amazonaws.com',
          region: 'us-east-1',
          bucket: 'ark-bucket',
          accessKeyId: 'ak',
          secretAccessKey: 'sk',
          prefix: 'v1',
          pathStyle: false,
        ),
        client: mock,
        clock: () => DateTime.utc(2026, 12, 12),
      );
      await vhostClient.put('manifest.json', Uint8List.fromList([1, 2, 3]));
      expect(
        seenUris.last.toString(),
        'https://ark-bucket.s3.us-east-1.amazonaws.com/v1/manifest.json',
      );
    });
  });

  group('WebDavClient', () {
    test('自动逐级 MKCOL、缓存已建目录并正确发送 Basic Auth', () async {
      final requests = <(String, String)>[];
      final mock = MockClient((request) async {
        requests.add((request.method, request.url.path));
        expect(
          request.headers['Authorization'],
          'Basic ${base64Encode(utf8.encode('doctor:secret'))}',
        );
        if (request.method == 'MKCOL') {
          return http.Response(
            '',
            request.url.path.endsWith('/ArkArchive/') ? 405 : 201,
          );
        }
        if (request.method == 'PUT') return http.Response('', 201);
        if (request.method == 'GET') return http.Response('hello', 200);
        if (request.method == 'HEAD') return http.Response('', 200);
        return http.Response('', 200);
      });

      final client = WebDavClient(
        config: const WebDavConfig(
          baseUrl: 'https://dav.example.com/dav/',
          username: 'doctor',
          password: 'secret',
          remotePath: '/ArkArchive',
        ),
        client: mock,
      );

      await client.put(
        'blobs/ab/ab12',
        Uint8List.fromList(utf8.encode('hello')),
      );
      // 再次向同一目录写入时不应重复 MKCOL。
      await client.put(
        'blobs/ab/ab34',
        Uint8List.fromList(utf8.encode('world')),
      );
      expect(requests.where((r) => r.$1 == 'MKCOL').map((r) => r.$2).toList(), [
        '/dav/ArkArchive/',
        '/dav/ArkArchive/blobs/',
        '/dav/ArkArchive/blobs/ab/',
      ]);
      expect(requests.where((r) => r.$1 == 'PUT').map((r) => r.$2).toList(), [
        '/dav/ArkArchive/blobs/ab/ab12',
        '/dav/ArkArchive/blobs/ab/ab34',
      ]);
    });

    test('401 返回明确认证失败异常，429 自动退避重试', () async {
      var attempts = 0;
      final retryMock = MockClient((request) async {
        attempts++;
        if (attempts == 1) return http.Response('', 429);
        return http.Response('ok', 200);
      });
      final retryClient = WebDavClient(
        config: const WebDavConfig(
          baseUrl: 'https://dav.example.com/dav',
          username: 'u',
          password: 'p',
        ),
        client: retryMock,
      );
      final data = await retryClient.get('manifest.json');
      expect(utf8.decode(data!), 'ok');
      expect(attempts, 2);

      final authFailMock = MockClient((_) async => http.Response('', 401));
      final authFailClient = WebDavClient(
        config: const WebDavConfig(
          baseUrl: 'https://dav.example.com/dav',
          username: 'u',
          password: 'wrong',
        ),
        client: authFailMock,
      );
      await expectLater(
        authFailClient.testConnection(),
        throwsA(
          isA<BackupException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having((e) => e.message, 'message', contains('认证失败')),
        ),
      );
    });
  });

  group('BackupConfigRepository 与安全存储降级', () {
    test('密钥默认写入安全存储，清空缓存后仍保留配置与密钥', () async {
      final cache = MemoryCache();
      final store = AssetStore(cache: cache);
      addTearDown(store.close);
      final secrets = MemoryBackupSecretStore();
      final repo = BackupConfigRepository(store: store, secretStore: secrets);

      const config = BackupConfig(
        activeProvider: BackupProviderType.s3,
        webdav: WebDavConfig(
          baseUrl: 'https://dav.example.com/dav/',
          username: 'alice',
          password: 'dav-password',
        ),
        s3: S3Config(
          endpoint: 'https://r2.example.com',
          region: 'auto',
          bucket: 'ark',
          accessKeyId: 'AK',
          secretAccessKey: 'SK-SECRET',
        ),
        scope: BackupScope(
          includeConfig: true,
          includeStoryData: true,
          includeCreations: true,
        ),
      );

      await repo.saveConfig(config);
      expect(repo.usingFallbackSecretStorage, isFalse);
      // 公开配置 JSON 不应泄露明文密码。
      final publicRaw = utf8.decode(cache.data[AssetStore.backupConfigUri]!);
      expect(publicRaw, isNot(contains('dav-password')));
      expect(publicRaw, isNot(contains('SK-SECRET')));

      // 清空媒体缓存后备份配置仍应保留。
      await store.clearCache();
      final loaded = await repo.loadConfig();
      expect(loaded, config);
    });

    test('安全存储不可用时仅内存暂存且不落盘明文，并清理历史降级文件', () async {
      final cache = MemoryCache();
      final store = AssetStore(cache: cache);
      addTearDown(store.close);
      // 预置旧版本可能残留的明文降级文件，验证读写时会被自动清理。
      await store.writeLocalRecord(
        AssetStore.backupSecretFallbackUri,
        Uint8List.fromList(utf8.encode('{"webdavPassword":"legacy-plain"}')),
      );
      final brokenSecrets = MemoryBackupSecretStore(shouldThrow: true);
      final repo = BackupConfigRepository(
        store: store,
        secretStore: brokenSecrets,
      );

      const config = BackupConfig(
        webdav: WebDavConfig(
          baseUrl: 'https://dav.example.com/dav/',
          username: 'alice',
          password: 'memory-only-password',
        ),
      );

      await repo.saveConfig(config);
      expect(repo.usingFallbackSecretStorage, isTrue);
      // 磁盘缓存中不应存在明文降级记录。
      expect(
        cache.data.containsKey(AssetStore.backupSecretFallbackUri),
        isFalse,
      );

      // 同一次运行期内可从内存读取。
      final loaded = await repo.loadConfig();
      expect(loaded.webdav.password, 'memory-only-password');
      expect(repo.usingFallbackSecretStorage, isTrue);

      // 模拟应用重启（新建 Repository 实例）：内存清空后不再恢复明文密码。
      final restartedRepo = BackupConfigRepository(
        store: store,
        secretStore: brokenSecrets,
      );
      final afterRestart = await restartedRepo.loadConfig();
      expect(afterRestart.webdav.password, isEmpty);
      expect(restartedRepo.usingFallbackSecretStorage, isTrue);
    });

    test('S3 连接测试使用对象级 HEAD 探针，404 视为可达，403 报错', () async {
      final seenPaths = <String>[];
      final mockOk = MockClient((request) async {
        seenPaths.add('${request.method} ${request.url.path}');
        return http.Response('', 404);
      });
      final s3Ok = S3Client(
        config: const S3Config(
          endpoint: 'https://s3.example.com',
          region: 'us-east-1',
          bucket: 'my-bucket',
          accessKeyId: 'AK',
          secretAccessKey: 'SK',
          prefix: 'ArkArchive',
        ),
        client: mockOk,
      );
      await s3Ok.testConnection();
      expect(seenPaths, ['HEAD /my-bucket/ArkArchive/manifest.json']);

      final s3Denied = S3Client(
        config: const S3Config(
          endpoint: 'https://s3.example.com',
          region: 'us-east-1',
          bucket: 'my-bucket',
          accessKeyId: 'AK',
          secretAccessKey: 'SK',
        ),
        client: MockClient((_) async => http.Response('', 403)),
      );
      await expectLater(
        s3Denied.testConnection(),
        throwsA(
          isA<BackupException>().having((e) => e.statusCode, 'statusCode', 403),
        ),
      );
    });

    test('路径穿越、畸形摘要与长标题冲突副本截断校验', () {
      expect(
        () => splitLogicalPath('blobs/../secret'),
        throwsA(isA<BackupException>()),
      );
      expect(() => BackupRemotePaths.blob('short'), throwsFormatException);
      final validSha = 'ab${'0' * 62}';
      expect(
        BackupRemotePaths.isValidContentAddressedPath(
          'objects/ab/$validSha',
          dir: 'objects',
        ),
        isTrue,
      );
      expect(
        BackupRemotePaths.isValidContentAddressedPath(
          'blobs/ab/$validSha',
          dir: 'blobs',
        ),
        isTrue,
      );
      expect(
        BackupRemotePaths.isValidContentAddressedPath(
          'objects/ab/$validSha',
          dir: 'blobs',
        ),
        isFalse,
      );
      expect(
        BackupRemotePaths.isValidContentAddressedPath('objects/ab'),
        isFalse,
      );
      expect(
        BackupRemotePaths.isValidContentAddressedPath('blobs/ab'),
        isFalse,
      );
      expect(
        BackupRemotePaths.isValidContentAddressedPath('objects/cd/$validSha'),
        isFalse,
      );
      expect(
        BackupRemotePaths.isValidContentAddressedPath('manifest.json'),
        isFalse,
      );
      expect(
        BackupRemotePaths.isValidContentAddressedPath('objects/ab/not-a-sha'),
        isFalse,
      );
      expect(
        () => BackupProjectEntry.fromJson({
          'id': '11111111111111111111111111111111',
          'title': 't',
          'updatedAt': '2026-12-12T00:00:00Z',
          'metaSha256': 'not-a-sha256',
        }),
        throwsFormatException,
      );

      final longTitle = 'A' * 115;
      final copyTitle = buildConflictCopyTitle(
        longTitle,
        DateTime.utc(2026, 12, 12, 8, 30),
      );
      expect(copyTitle.length, lessThanOrEqualTo(120));
      expect(copyTitle, contains('冲突副本'));
    });
  });
  group('备份范围与 AI 设置快照协议', () {
    test('清单序列化保留 contentAddressedObjects 供 v1.5.0 识别', () {
      final manifest = BackupManifest(
        appVersion: '1.5.1',
        updatedAt: DateTime.utc(2026, 12, 20),
        deviceName: 'TestPC',
      );
      final json = manifest.toJson();
      expect(json['contentAddressedObjects'], isTrue);
    });
    test('BackupScope 兼容旧四字段 JSON 并判定 hasAny', () {
      final migrated = BackupScope.fromJson(<String, Object>{
        'includeReadingProgress': false,
        'includeCollections': true,
        'includeCreations': false,
        'includeSettings': true,
      });
      expect(migrated.includeConfig, isFalse);
      expect(migrated.includeCreations, isFalse);
      expect(migrated.includeStoryData, isTrue);

      final legacyOff = BackupScope.fromJson(<String, Object>{
        'includeReadingProgress': false,
        'includeCollections': false,
        'includeCreations': false,
        'includeSettings': false,
      });
      expect(legacyOff.includeConfig, isFalse);
      expect(legacyOff.includeStoryData, isFalse);
      expect(legacyOff.hasAny, isFalse);

      final modern = BackupScope.fromJson(<String, Object>{
        'includeConfig': true,
        'includeCreations': false,
        'includeStoryData': false,
      });
      expect(modern.includeConfig, isTrue);
      expect(modern.includeStoryData, isFalse);
      expect(modern.hasAny, isTrue);

      const defaults = BackupScope();
      expect(defaults.includeConfig, isFalse);
      expect(defaults.includeCreations, isTrue);
      expect(defaults.includeStoryData, isTrue);
      expect(
        const BackupScope(
          includeCreations: false,
          includeStoryData: false,
        ).hasAny,
        isFalse,
      );
    });

    test('BackupAiSettingsSummary 序列化与畸形摘要拒收', () {
      const summary = BackupAiSettingsSummary(
        sha256:
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        providerCount: 2,
        keyCount: 3,
        hasImageConfig: true,
      );
      final parsed = BackupAiSettingsSummary.fromJson(summary.toJson());
      expect(parsed, isNotNull);
      expect(parsed!.sha256, summary.sha256);
      expect(parsed.providerCount, 2);
      expect(parsed.keyCount, 3);
      expect(parsed.hasImageConfig, isTrue);
      expect(BackupAiSettingsSummary.fromJson(null), isNull);

      expect(
        () => BackupAiSettingsSummary.fromJson(<String, Object>{
          'sha256': 'not-a-hash',
          'providerCount': 0,
          'keyCount': 0,
          'hasImageConfig': false,
        }),
        throwsFormatException,
      );
      expect(
        () => BackupAiSettingsSummary.fromJson(<String, Object>{
          'sha256': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          'providerCount': -1,
          'keyCount': 0,
          'hasImageConfig': false,
        }),
        throwsFormatException,
      );
    });

    test('AiSettingsSnapshot 往返序列化且拒收非法格式不泄露密钥', () {
      const settings = AiSettings(
        chat: AiChatConfig(
          enabled: true,
          activeProviderId: 'p1',
          providers: <AiChatProviderProfile>[
            AiChatProviderProfile(
              id: 'p1',
              name: '主供应商',
              protocol: ChatApiProtocol.openaiCompletions,
              baseUrl: 'https://api.example.com/v1',
              activeModelId: 'm1',
              modelProfiles: <String, AiModelProfile>{
                'm1': AiModelProfile(modelId: 'm1', displayName: '模型一'),
              },
              compat: ChatApiCompat(
                authHeaderMode: ChatAuthHeaderMode.bearer,
                customHeaders: <String, String>{'X-Test': '1'},
              ),
              lastLatencyMs: 120,
            ),
          ],
        ),
        image: AiImageConfig(
          enabled: true,
          baseUrl: 'https://img.example.com/v1',
          modelId: 'img-1',
        ),
        configVersion: 3,
      );
      final snapshot = AiSettingsSnapshot(
        settings: settings,
        providerApiKeys: const <String, String>{'p1': 'sk-secret-1', 'p2': ''},
        imageApiKey: 'img-secret',
      );
      final encoded = snapshot.encodeBytes();
      final raw = jsonDecode(utf8.decode(encoded)) as Map<String, dynamic>;
      expect(raw['version'], 1);
      final secrets = raw['secrets'] as Map<String, dynamic>;
      expect(secrets['providerApiKeys'], <String, String>{'p1': 'sk-secret-1'});
      expect(secrets['imageApiKey'], 'img-secret');

      final decoded = AiSettingsSnapshot.decodeBytes(encoded);
      expect(decoded.settings, settings);
      expect(decoded.providerApiKeys, <String, String>{'p1': 'sk-secret-1'});
      expect(decoded.imageApiKey, 'img-secret');

      final noKeys = AiSettingsSnapshot(
        settings: settings,
        providerApiKeys: const <String, String>{},
        imageApiKey: '',
      ).encodeBytes();
      final noKeysRaw = jsonDecode(utf8.decode(noKeys)) as Map<String, dynamic>;
      final noKeysSecrets = noKeysRaw['secrets'] as Map<String, dynamic>;
      expect(noKeysSecrets['providerApiKeys'], isEmpty);
      expect(noKeysSecrets.containsKey('imageApiKey'), isFalse);

      final malformed = <String>[
        '[]',
        '{"version":0,"settings":{},"secrets":{}}',
        '{"version":1,"settings":"bad"}',
        '{"version":1,"settings":{},"secrets":[]}',
        '{"version":1,"settings":{},"secrets":{"providerApiKeys":[]}}',
        '{"version":1,"settings":{},"secrets":{"providerApiKeys":{"p":1}}}',
        '{"version":1,"settings":{},"secrets":{"imageApiKey":2}}',
      ];
      for (final text in malformed) {
        expect(
          () => AiSettingsSnapshot.decodeBytes(
            Uint8List.fromList(utf8.encode(text)),
          ),
          throwsA(isA<FormatException>()),
        );
      }

      // 校验失败的错误消息不能带出密钥明文。
      const leakAttempt =
          '{"version":0,"settings":{},"secrets":{"imageApiKey":"sk-very-secret"}}';
      try {
        AiSettingsSnapshot.decodeBytes(
          Uint8List.fromList(utf8.encode(leakAttempt)),
        );
        fail('应抛出 FormatException');
      } on FormatException catch (error) {
        expect(error.message, isNot(contains('sk-very-secret')));
      }
    });
  });

  group('WebDavClient.list', () {
    test('PROPFIND 逐层展开分片目录、解码 URL 并跳过目录自身与集合节点', () async {
      final seenRequests = <http.Request>[];
      final mock = MockClient((request) async {
        seenRequests.add(request);
        expect(request.method, 'PROPFIND');
        expect(request.headers['Depth'], '1');
        if (request.url.path == '/dav/ArkArchive/objects/') {
          return http.Response.bytes(
            utf8.encode(
              '<?xml version="1.0" encoding="utf-8"?>'
              '<d:multistatus xmlns:d="DAV:">'
              '<d:response><d:href>/dav/ArkArchive/objects/</d:href>'
              '<d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>'
              '</d:response>'
              '<d:response><d:href>/dav/ArkArchive/objects/ab/</d:href>'
              '<d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>'
              '</d:response>'
              '<D:response><D:href>/dav/ArkArchive/objects/cd</D:href>'
              '<D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>'
              '</D:response>'
              '</d:multistatus>',
            ),
            207,
            headers: {'content-type': 'application/xml; charset=utf-8'},
          );
        }
        if (request.url.path == '/dav/ArkArchive/objects/ab/') {
          return http.Response.bytes(
            utf8.encode(
              '<?xml version="1.0" encoding="utf-8"?>'
              '<d:multistatus xmlns:d="DAV:">'
              '<d:response><d:href>/dav/ArkArchive/objects/ab/</d:href></d:response>'
              '<d:response><d:href>/dav/ArkArchive/objects/ab/abc%20def</d:href>'
              '<d:propstat><d:prop><d:resourcetype/></d:prop></d:propstat>'
              '</d:response>'
              '</d:multistatus>',
            ),
            207,
            headers: {'content-type': 'application/xml; charset=utf-8'},
          );
        }
        if (request.url.path == '/dav/ArkArchive/objects/cd/') {
          return http.Response.bytes(
            utf8.encode(
              '<?xml version="1.0" encoding="utf-8"?>'
              '<D:multistatus xmlns="DAV:">'
              '<D:response><D:href>/dav/ArkArchive/objects/cd</D:href>'
              '<D:propstat><D:prop><D:resourcetype><D:collection></D:collection></D:resourcetype></D:prop></D:propstat>'
              '</D:response>'
              '<D:response><D:href>/dav/ArkArchive/objects/cd/hash-cd</D:href>'
              '<D:propstat><D:prop><D:resourcetype/></D:prop></D:propstat>'
              '</D:response>'
              '</D:multistatus>',
            ),
            207,
            headers: {'content-type': 'application/xml; charset=utf-8'},
          );
        }
        return http.Response('', 404);
      });
      final client = WebDavClient(
        config: const WebDavConfig(
          baseUrl: 'https://dav.example.com/dav/',
          username: 'doctor',
          password: 'secret',
          remotePath: '/ArkArchive',
        ),
        client: mock,
      );
      final paths = await client.list('objects');
      expect(
        seenRequests.map((r) => r.url.path),
        unorderedEquals([
          '/dav/ArkArchive/objects/',
          '/dav/ArkArchive/objects/ab/',
          '/dav/ArkArchive/objects/cd/',
        ]),
      );
      expect(paths, unorderedEquals([
        'objects/ab/abc def',
        'objects/cd/hash-cd',
      ]));
    });

    test('目录不存在或服务端不支持 PROPFIND 时返回空列表', () async {
      for (final status in [404, 405, 501]) {
        final client = WebDavClient(
          config: const WebDavConfig(
            baseUrl: 'https://dav.example.com/dav/',
            username: 'doctor',
            password: 'secret',
          ),
          client: MockClient((_) async => http.Response('', status)),
        );
        expect(await client.list('objects'), isEmpty);
      }
    });
  });

  group('S3Client.list', () {
    test('ListObjectsV2 分页、剥离前缀并跳过目录占位与无关对象', () async {
      final requests = <Uri>[];
      final mock = MockClient((request) async {
        requests.add(request.url);
        final token = request.url.queryParameters['continuation-token'];
        if (token == null) {
          return http.Response.bytes(
            utf8.encode(
              '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
              '<IsTruncated>true</IsTruncated>'
              '<Contents><Key>backup/objects/aa/hash-aa</Key></Contents>'
              '<Contents><Key>backup/objects/</Key></Contents>'
              '<Contents><Key>other/objects/zz/nope</Key></Contents>'
              '<NextContinuationToken>tok/1+2</NextContinuationToken>'
              '</ListBucketResult>',
            ),
            200,
          );
        }
        expect(token, 'tok/1+2');
        return http.Response.bytes(
          utf8.encode(
            '<s3:ListBucketResult xmlns:s3="http://s3.amazonaws.com/doc/2006-03-01/">'
            '<s3:IsTruncated>false</s3:IsTruncated>'
            '<s3:Contents><s3:Key>backup/objects/bb/hash-bb</s3:Key></s3:Contents>'
            '</s3:ListBucketResult>',
          ),
          200,
        );
      });
      final client = S3Client(
        config: const S3Config(
          endpoint: 'https://r2.example.com',
          region: 'auto',
          bucket: 'ark-bucket',
          accessKeyId: 'ak',
          secretAccessKey: 'sk',
          prefix: 'backup/',
        ),
        client: mock,
        clock: () => DateTime.utc(2026, 12, 20),
      );
      final paths = await client.list('objects');
      expect(paths, unorderedEquals([
        'objects/aa/hash-aa',
        'objects/bb/hash-bb',
      ]));
      expect(requests.length, 2);
      expect(requests.first.queryParameters['list-type'], '2');
      expect(requests.first.queryParameters['prefix'], 'backup/objects/');
      expect(
        requests.last.query,
        contains('continuation-token=tok%2F1%2B2'),
      );
    });

    test('ListObjectsV2 返回 404 时视为空目录', () async {
      final client = S3Client(
        config: const S3Config(
          endpoint: 'https://r2.example.com',
          region: 'auto',
          bucket: 'ark-bucket',
          accessKeyId: 'ak',
          secretAccessKey: 'sk',
        ),
        client: MockClient((_) async => http.Response('', 404)),
      );
      expect(await client.list('blobs'), isEmpty);
    });
  });
}

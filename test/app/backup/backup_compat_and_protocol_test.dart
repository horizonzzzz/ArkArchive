import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:arknights_story_player/app/backup/backup_config.dart';
import 'package:arknights_story_player/app/backup/backup_manifest.dart';
import 'package:arknights_story_player/app/backup/s3_client.dart';
import 'package:arknights_story_player/app/backup/webdav_client.dart';

void main() {
  group('备份兼容字段与协议解析', () {
    test('旧字段 includeSettings 不再静默开启含 API Key 的配置备份', () {
      final legacyOn = BackupScope.fromJson(<String, Object>{
        'includeReadingProgress': false,
        'includeCollections': true,
        'includeCreations': false,
        'includeSettings': true,
      });
      expect(legacyOn.includeConfig, isFalse);
      expect(legacyOn.includeCreations, isFalse);
      expect(legacyOn.includeStoryData, isTrue);

      final explicitOn = BackupScope.fromJson(<String, Object>{
        'includeConfig': true,
      });
      expect(explicitOn.includeConfig, isTrue);
    });

    test('清单序列化保留 contentAddressedObjects 供 v1.5.0 识别', () {
      final manifest = BackupManifest(
        appVersion: '1.5.1',
        updatedAt: DateTime.utc(2026, 12, 20),
        deviceName: 'TestPC',
      );
      final json = manifest.toJson();
      expect(json['contentAddressedObjects'], isTrue);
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
              '<D:multistatus xmlns:D="DAV:">'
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

    test('BackupRemotePaths.isValidContentAddressedPath 拒绝分片目录与畸形路径', () {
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

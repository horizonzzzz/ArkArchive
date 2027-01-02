import 'dart:convert';
import 'dart:io';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../tool/asset_pipeline/remote_verify.dart';

void main() {
  late Directory tempRoot;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('asset_remote_verify_');
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<Directory> writeFixture(
    String name, {
    required List<Map<String, dynamic>> people,
    required Map<String, Map<String, dynamic>> details,
    List<Map<String, dynamic>> topics = const [],
    Map<String, Map<String, dynamic>> topicDetails = const {},
  }) async {
    final assets = Directory('${tempRoot.path}/$name');
    final detailsDir = Directory('${assets.path}/characters/details');
    await detailsDir.create(recursive: true);
    await File('${assets.path}/characters/index.json').writeAsString(
      jsonEncode({
        'schema': 1,
        'coverage': {'complete': true},
        'people': people,
      }),
    );
    for (final entry in details.entries) {
      await File('${detailsDir.path}/${entry.key}')
          .writeAsString(jsonEncode(entry.value));
    }
    if (topics.isNotEmpty) {
      final rogueDir = Directory('${assets.path}/lore_extra/roguelike');
      await rogueDir.create(recursive: true);
      await File('${rogueDir.path}/index.json')
          .writeAsString(jsonEncode({'schema': 1, 'topics': topics}));
      for (final entry in topicDetails.entries) {
        final raw = utf8.encode(jsonEncode(entry.value));
        final bytes = entry.key.endsWith('.gz') ? gzip.encode(raw) : raw;
        await File('${rogueDir.path}/${entry.key}').writeAsBytes(bytes);
      }
    }
    return assets;
  }

  Map<String, dynamic> personEntry(String id) => {
    'id': id,
    'name': id,
    'kind': id.startsWith('op:') ? 'operator' : 'npc',
    'detailFile': characterDetailFilename(id),
  };

  http.Response jsonOk(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  http.Response defaultOkHandler(http.Request request) {
    final url = request.url.toString();
    if (request.method == 'HEAD') {
      if (url.endsWith('.mp3') || url.endsWith('.wav')) {
        return http.Response(
          '',
          200,
          headers: {'content-type': 'audio/mpeg', 'content-length': '128'},
        );
      }
      return http.Response(
        '',
        200,
        headers: {'content-type': 'image/png', 'content-length': '256'},
      );
    }
    if (url == 'https://monster-siren.hypergryph.com/api/albums') {
      return jsonOk({
        'code': 0,
        'data': [
          {'cid': 'album_1', 'name': 'Test Album'},
        ],
      });
    }
    if (url == 'https://monster-siren.hypergryph.com/api/songs') {
      return jsonOk({
        'code': 0,
        'data': {
          'list': [
            {'cid': 'song_1', 'name': 'Test Song'},
          ],
        },
      });
    }
    if (url == 'https://terra-historicus.hypergryph.com/api/comic') {
      return jsonOk({
        'code': 0,
        'data': [
          {'cid': 'comic_1', 'title': 'Test Comic'},
          {'cid': 'comic_2', 'title': 'Second Comic'},
        ],
      });
    }
    if (RegExp(r'^https://terra-historicus\.hypergryph\.com/api/comic/[^/]+$')
        .hasMatch(url)) {
      return jsonOk({
        'code': 0,
        'data': {
          'episodes': [
            {'cid': 'ep_1', 'title': 'EP 1'},
          ],
        },
      });
    }
    if (url.contains('/page?pageNum=1')) {
      return jsonOk({
        'code': 0,
        'data': {
          'url': 'https://res01.hycdn.cn/signed/page1.jpg?token=SECRET_TOKEN&sig=SECRET_SIG',
        },
      });
    }
    return http.Response('unexpected: $url', 500);
  }

  group('characterVoiceAudioCandidates shared path helper', () {
    test('delegates consistently with CharacterVoiceLang.audioCandidates', () {
      final cases = [
        (
          lang: 'CN_MANDARIN',
          audioDir: '',
          wordKey: 'char_002_amiya',
          voiceId: 'CN_001',
          expectedDir: 'voice_cn',
        ),
        (
          lang: 'JP',
          audioDir: '',
          wordKey: 'char_002_amiya',
          voiceId: 'CN_002',
          expectedDir: 'voice',
        ),
        (
          lang: 'EN',
          audioDir: '',
          wordKey: 'char_002_amiya',
          voiceId: 'CN_003',
          expectedDir: 'voice_en',
        ),
        (
          lang: 'KR',
          audioDir: '',
          wordKey: 'char_002_amiya',
          voiceId: 'CN_004',
          expectedDir: 'voice_kr',
        ),
        (
          lang: 'ITA',
          audioDir: '',
          wordKey: 'char_102_texas_ITA',
          voiceId: 'CN_005',
          expectedDir: 'voice_custom',
        ),
        (
          lang: 'LINKAGE',
          audioDir: 'VOICE_CN',
          wordKey: 'char_4019_ncdeer',
          voiceId: 'CN_001',
          expectedDir: 'voice_cn',
        ),
        (
          lang: 'LINKAGE',
          audioDir: '../evil',
          wordKey: 'char_4019_ncdeer',
          voiceId: 'CN_001',
          expectedDir: 'voice_custom',
        ),
      ];
      for (final c in cases) {
        final model = CharacterVoiceLang.fromJson({
          'lang': c.lang,
          'wordKey': c.wordKey,
          'audioDir': c.audioDir,
        });
        final fromModel = model.audioCandidates(c.voiceId);
        final fromHelper = characterVoiceAudioCandidates(
          lang: c.lang,
          wordKey: c.wordKey,
          voiceId: c.voiceId,
          audioDir: c.audioDir,
        );
        expect(fromModel, fromHelper);
        expect(fromHelper.map((u) => u.toString()).toList(), [
          'https://torappu.prts.wiki/assets/audio/${c.expectedDir}/${c.wordKey.toLowerCase()}/${c.voiceId.toLowerCase()}.mp3',
          'https://torappu.prts.wiki/assets/audio/${c.expectedDir}/${c.wordKey.toLowerCase()}/${c.voiceId.toLowerCase()}.wav',
        ]);
      }
    });
  });

  group('verifyRemote sampling, full mode, and diff coverage', () {
    test('samples verified assets, skips unverified, and returns JSON report', () async {
      final op1 = 'op:char_001_alpha';
      final op2 = 'op:char_002_beta';
      final assets = await writeFixture(
        'sample',
        people: [personEntry(op1), personEntry(op2)],
        details: {
          characterDetailFilename(op1): {
            'id': op1,
            'artCandidates': [
              {
                'kind': 'elite0',
                'verified': true,
                'url': 'https://media.prts.wiki/a/aa/alpha_0.png',
                'thumbnailUrl': 'https://media.prts.wiki/thumb/a/aa/alpha_0.png/240px-alpha_0.png',
              },
              {
                'kind': 'skin',
                'verified': false,
                'url': 'https://media.prts.wiki/a/aa/alpha_unverified.png',
              },
            ],
            'voiceLangs': {
              'char_001_alpha': [
                {
                  'lang': 'CN_MANDARIN',
                  'wordKey': 'char_001_alpha',
                  'audioDir': '',
                },
                {
                  'lang': 'LINKAGE',
                  'wordKey': 'char_001_alpha_link',
                  'audioDir': 'voice_cn',
                },
              ],
            },
            'voices': [
              for (var i = 1; i <= 8; i++)
                {'id': 'CN_00$i', 'formId': 'char_001_alpha'},
            ],
          },
          characterDetailFilename(op2): {
            'id': op2,
            'artCandidates': [
              {
                'kind': 'elite0',
                'verified': true,
                'url': 'https://media.prts.wiki/b/bb/beta_0.png',
              },
            ],
            'voiceLangs': {
              'char_002_beta': [
                {'lang': 'JP', 'wordKey': 'char_002_beta', 'audioDir': ''},
              ],
            },
            'voices': [
              for (var i = 1; i <= 6; i++)
                {'id': 'CN_00$i', 'formId': 'char_002_beta'},
            ],
          },
        },
        topics: [
          {'id': 'rogue_1', 'file': 'rogue_1.json.gz'},
        ],
        topicDetails: {
          'rogue_1.json.gz': {
            'id': 'rogue_1',
            'relics': [
              for (var i = 1; i <= 8; i++)
                {
                  'id': 'r_$i',
                  'verified': true,
                  'iconUrl':
                      'https://torappu.prts.wiki/assets/roguelike_topic_itempic/r_$i.png',
                },
              {
                'id': 'r_unverified',
                'verified': false,
                'iconUrl': 'https://torappu.prts.wiki/assets/roguelike_topic_itempic/skip.png',
              },
            ],
          },
        },
      );

      final requested = <String>[];
      final client = MockClient((req) async {
        requested.add('${req.method} ${req.url}');
        return defaultOkHandler(req);
      });

      final report = await verifyRemote(
        assets,
        client,
        retryDelay: Duration.zero,
      );

      // Must be JSON-serializable.
      final decoded = jsonDecode(jsonEncode(report)) as Map<String, dynamic>;
      expect(decoded['failures'], isEmpty);
      expect(decoded['checked'], isA<int>());
      expect(decoded['checked'] as int, greaterThan(0));
      expect(decoded['mode'], 'sample');

      expect(requested.any((r) => r.contains('alpha_unverified.png')), isFalse);
      expect(requested.any((r) => r.contains('skip.png')), isFalse);

      final groups = decoded['groups'] as Map<String, dynamic>;
      final relicGroup = groups['relicIcons'] as Map<String, dynamic>;
      expect(relicGroup['total'], 8);
      expect(relicGroup['checked'], 5);
      expect(relicGroup['unchecked'], 3);

      final voiceGroup = groups['voices'] as Map<String, dynamic>;
      expect(voiceGroup['total'], 22);
      expect(voiceGroup['checked'], 12); // 4 per stratum * 3 strata
      expect(voiceGroup['unchecked'], 10);

      // full: true checks all verified images, relics, and linkage voices,
      // while keeping regular voices sampled.
      requested.clear();
      final fullReport = await verifyRemote(
        assets,
        client,
        full: true,
        retryDelay: Duration.zero,
      );
      expect(fullReport['failures'], isEmpty);
      expect(fullReport['mode'], 'full');
      final fullGroups = fullReport['groups'] as Map<String, dynamic>;
      expect((fullGroups['artwork'] as Map)['unchecked'], 0);
      expect((fullGroups['relicIcons'] as Map)['unchecked'], 0);
      final fullVoices = fullGroups['voices'] as Map<String, dynamic>;
      expect(fullVoices['linkageTotal'], 8);
      expect(fullVoices['linkageChecked'], 8);
      // Regular voices (8 CN + 6 JP = 14) still sampled (4 + 4 = 8).
      expect(fullVoices['checked'], 16);
      expect(fullVoices['unchecked'], 6);
    });

    test('previous diff always checks added or changed URLs', () async {
      final op1 = 'op:char_001_alpha';
      final prev = await writeFixture(
        'prev',
        people: [personEntry(op1)],
        details: {
          characterDetailFilename(op1): {
            'id': op1,
            'artCandidates': [
              for (var i = 1; i <= 12; i++)
                {
                  'kind': 'skin',
                  'verified': true,
                  'url': 'https://media.prts.wiki/s/s$i.png',
                },
            ],
            'voiceLangs': {
              'char_001_alpha': [
                {
                  'lang': 'CN_MANDARIN',
                  'wordKey': 'char_001_alpha',
                  'audioDir': '',
                },
              ],
            },
            'voices': [
              {'id': 'CN_001', 'formId': 'char_001_alpha'},
            ],
          },
        },
        topics: [
          {'id': 'rogue_1', 'file': 'rogue_1.json.gz'},
        ],
        topicDetails: {
          'rogue_1.json.gz': {
            'id': 'rogue_1',
            'relics': [
              for (var i = 1; i <= 8; i++)
                {
                  'id': 'r_$i',
                  'verified': true,
                  'iconUrl':
                      'https://torappu.prts.wiki/assets/roguelike_topic_itempic/r_$i.png',
                },
            ],
          },
        },
      );

      final curr = await writeFixture(
        'curr',
        people: [personEntry(op1)],
        details: {
          characterDetailFilename(op1): {
            'id': op1,
            'artCandidates': [
              for (var i = 1; i <= 12; i++)
                {
                  'kind': 'skin',
                  'verified': true,
                  'url': 'https://media.prts.wiki/s/s$i.png',
                },
              {
                'kind': 'skin',
                'verified': true,
                'url': 'https://media.prts.wiki/s/new_skin.png',
              },
            ],
            'voiceLangs': {
              'char_001_alpha': [
                {
                  'lang': 'CN_MANDARIN',
                  'wordKey': 'char_001_alpha',
                  'audioDir': '',
                },
              ],
            },
            'voices': [
              {'id': 'CN_001', 'formId': 'char_001_alpha'},
              {'id': 'CN_099', 'formId': 'char_001_alpha'},
            ],
          },
        },
        topics: [
          {'id': 'rogue_1', 'file': 'rogue_1.json.gz'},
        ],
        topicDetails: {
          'rogue_1.json.gz': {
            'id': 'rogue_1',
            'relics': [
              for (var i = 1; i <= 8; i++)
                {
                  'id': 'r_$i',
                  'verified': true,
                  'iconUrl':
                      'https://torappu.prts.wiki/assets/roguelike_topic_itempic/r_$i.png',
                },
              {
                'id': 'r_new',
                'verified': true,
                'iconUrl': 'https://torappu.prts.wiki/assets/roguelike_topic_itempic/r_new.png',
              },
            ],
          },
        },
      );

      final requested = <String>{};
      final client = MockClient((req) async {
        requested.add(req.url.toString());
        if (req.url.toString().endsWith('new_skin.png')) {
          return http.Response('', 404);
        }
        return defaultOkHandler(req);
      });

      final report = await verifyRemote(
        curr,
        client,
        previous: prev,
        retryDelay: Duration.zero,
      );

      final diff = report['diff'] as Map<String, dynamic>;
      expect(diff['enabled'], isTrue);
      expect(diff['addedOrChangedArtwork'], 1);
      expect(diff['addedOrChangedRelicIcons'], 1);
      expect(diff['addedOrChangedVoices'], 1);

      expect(requested, contains('https://media.prts.wiki/s/new_skin.png'));
      expect(
        requested,
        contains(
          'https://torappu.prts.wiki/assets/roguelike_topic_itempic/r_new.png',
        ),
      );
      expect(
        requested,
        contains(
          'https://torappu.prts.wiki/assets/audio/voice_cn/char_001_alpha/cn_099.mp3',
        ),
      );

      final failures = report['failures'] as List;
      expect(failures, hasLength(1));
      final f = failures.first as Map<String, dynamic>;
      expect(f['status'], statusMissing);
      expect(f['changed'], isTrue);
    });
  });

  group('verifyRemote status classification, fallback, retry, and concurrency', () {
    test('classifies missing, invalidContent, transientFailure, and retries', () async {
      final op = 'op:char_003_gamma';
      final assets = await writeFixture(
        'statuses',
        people: [personEntry(op)],
        details: {
          characterDetailFilename(op): {
            'id': op,
            'artCandidates': [
              {
                'kind': 'elite0',
                'verified': true,
                'url': 'https://media.prts.wiki/g/missing.png',
              },
              {
                'kind': 'elite0',
                'verified': true,
                'url': 'https://media.prts.wiki/g/html_mime.png',
              },
              {
                'kind': 'elite0',
                'verified': true,
                'url': 'https://media.prts.wiki/g/empty.png',
              },
              {
                'kind': 'elite0',
                'verified': true,
                'url': 'https://media.prts.wiki/g/flaky_ok.png',
              },
              {
                'kind': 'elite0',
                'verified': true,
                'url': 'https://media.prts.wiki/g/always_503.png',
              },
              {
                'kind': 'elite0',
                'verified': true,
                'url': 'https://evil.example.com/blocked.png',
              },
            ],
            'voiceLangs': {
              'char_003_gamma': [
                {
                  'lang': 'CN_MANDARIN',
                  'wordKey': 'char_003_gamma',
                  'audioDir': '',
                },
              ],
            },
            'voices': [
              {
                'id': 'CN_001',
                'formId': 'char_003_gamma',
              }, // mp3 404 -> wav 200
              {'id': 'CN_002', 'formId': 'char_003_gamma'}, // both 404
              {'id': 'CN_003', 'formId': 'char_003_gamma'}, // mp3 HTML mime
            ],
          },
        },
      );

      final attempts = <String, int>{};
      final client = MockClient((req) async {
        final url = req.url.toString();
        attempts[url] = (attempts[url] ?? 0) + 1;
        switch (url) {
          case 'https://media.prts.wiki/g/missing.png':
            return http.Response('', 404);
          case 'https://media.prts.wiki/g/html_mime.png':
            return http.Response(
              '',
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            );
          case 'https://media.prts.wiki/g/empty.png':
            return http.Response(
              '',
              200,
              headers: {'content-type': 'image/png', 'content-length': '0'},
            );
          case 'https://media.prts.wiki/g/flaky_ok.png':
            if (attempts[url]! < 3) return http.Response('', 503);
            return http.Response(
              '',
              200,
              headers: {'content-type': 'image/png', 'content-length': '42'},
            );
          case 'https://media.prts.wiki/g/always_503.png':
            return http.Response('', 503);
          case 'https://torappu.prts.wiki/assets/audio/voice_cn/char_003_gamma/cn_001.mp3':
            return http.Response('', 404);
          case 'https://torappu.prts.wiki/assets/audio/voice_cn/char_003_gamma/cn_001.wav':
            return http.Response(
              '',
              200,
              headers: {'content-type': 'audio/wav', 'content-length': '80'},
            );
          case 'https://torappu.prts.wiki/assets/audio/voice_cn/char_003_gamma/cn_002.mp3':
          case 'https://torappu.prts.wiki/assets/audio/voice_cn/char_003_gamma/cn_002.wav':
            return http.Response('', 410);
          case 'https://torappu.prts.wiki/assets/audio/voice_cn/char_003_gamma/cn_003.mp3':
            return http.Response(
              '',
              200,
              headers: {'content-type': 'text/html'},
            );
          default:
            return defaultOkHandler(req);
        }
      });

      final report = await verifyRemote(
        assets,
        client,
        maxRetries: 2,
        retryDelay: Duration.zero,
      );

      final byTarget = {
        for (final f in (report['failures'] as List).cast<Map>())
          f['target'] as String: f,
      };

      expect(
        byTarget['https://media.prts.wiki/g/missing.png']?['status'],
        statusMissing,
      );
      expect(attempts['https://media.prts.wiki/g/missing.png'], 1);

      expect(
        byTarget['https://media.prts.wiki/g/html_mime.png']?['status'],
        statusInvalidContent,
      );
      expect(
        byTarget['https://media.prts.wiki/g/empty.png']?['status'],
        statusInvalidContent,
      );
      expect(
        byTarget['https://evil.example.com/blocked.png']?['status'],
        statusInvalidContent,
      );
      expect(
        attempts.containsKey('https://evil.example.com/blocked.png'),
        isFalse,
      );

      expect(
        byTarget.containsKey('https://media.prts.wiki/g/flaky_ok.png'),
        isFalse,
      );
      expect(attempts['https://media.prts.wiki/g/flaky_ok.png'], 3);

      expect(
        byTarget['https://media.prts.wiki/g/always_503.png']?['status'],
        statusTransientFailure,
      );
      expect(attempts['https://media.prts.wiki/g/always_503.png'], 3);

      // Voice MP3 404 -> WAV 200 succeeds without failure.
      expect(
        byTarget.containsKey(
          'https://torappu.prts.wiki/assets/audio/voice_cn/char_003_gamma/cn_001.mp3',
        ),
        isFalse,
      );
      // Both MP3 and WAV missing -> missing.
      expect(
        byTarget['https://torappu.prts.wiki/assets/audio/voice_cn/char_003_gamma/cn_002.mp3']?['status'],
        statusMissing,
      );
      // Invalid MIME on MP3 is NOT masked by WAV fallback.
      expect(
        byTarget['https://torappu.prts.wiki/assets/audio/voice_cn/char_003_gamma/cn_003.mp3']?['status'],
        statusInvalidContent,
      );
      expect(
        attempts.containsKey(
          'https://torappu.prts.wiki/assets/audio/voice_cn/char_003_gamma/cn_003.wav',
        ),
        isFalse,
      );
    });

    test('enforces timeout and bounded concurrency', () async {
      final op = 'op:char_004_delta';
      final assets = await writeFixture(
        'concurrency',
        people: [personEntry(op)],
        details: {
          characterDetailFilename(op): {
            'id': op,
            'artCandidates': [
              for (var i = 1; i <= 8; i++)
                {
                  'kind': 'skin',
                  'verified': true,
                  'url': 'https://media.prts.wiki/c/c$i.png',
                },
            ],
          },
        },
      );

      var inFlight = 0;
      var peak = 0;
      final client = MockClient((req) async {
        if (req.method == 'HEAD') {
          inFlight++;
          if (inFlight > peak) peak = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 15));
          inFlight--;
          if (req.url.toString().endsWith('c8.png')) {
            await Future<void>.delayed(const Duration(milliseconds: 120));
          }
          return http.Response(
            '',
            200,
            headers: {'content-type': 'image/png', 'content-length': '10'},
          );
        }
        return defaultOkHandler(req);
      });

      final report = await verifyRemote(
        assets,
        client,
        concurrency: 2,
        timeout: const Duration(milliseconds: 60),
        maxRetries: 0,
        retryDelay: Duration.zero,
      );

      expect(peak, lessThanOrEqualTo(2));
      final failures = report['failures'] as List;
      expect(failures, hasLength(1));
      expect((failures.first as Map)['status'], statusTransientFailure);
      expect(
        (failures.first as Map)['target'],
        'https://media.prts.wiki/c/c8.png',
      );
    });
  });

  group('verifyRemote music and comic safety invariants', () {
    test(
      'never downloads songs/lyrics/comic pages or persists signed URLs',
      () async {
        final assets = await writeFixture(
          'media_only',
          people: const [],
          details: const {},
        );

        final seenRequests = <String>[];
        final client = MockClient((req) async {
          final url = req.url.toString();
          seenRequests.add(url);
          if (url.contains('/page?pageNum=1')) {
            return jsonOk({
              'code': 0,
              'data': {
                // Non-HTTPS triggers failure: must NOT leak token/signature.
                'url': 'http://res01.hycdn.cn/signed/p1.jpg?token=SUPER_SECRET&sig=XYZ123',
              },
            });
          }
          return defaultOkHandler(req);
        });

        final report = await verifyRemote(
          assets,
          client,
          retryDelay: Duration.zero,
        );

        // Only official catalog metadata + comic detail + page resolution.
        expect(seenRequests.any((u) => u.contains('/api/song/')), isFalse);
        expect(seenRequests.any((u) => u.contains('res01.hycdn.cn')), isFalse);
        expect(seenRequests.any((u) => u.contains('web.hycdn.cn')), isFalse);

        final serialized = jsonEncode(report);
        expect(serialized, isNot(contains('SUPER_SECRET')));
        expect(serialized, isNot(contains('XYZ123')));
        expect(serialized, isNot(contains('res01.hycdn.cn')));

        final failures = report['failures'] as List;
        expect(failures, hasLength(1));
        expect((failures.first as Map)['status'], statusInvalidContent);
        expect((failures.first as Map)['group'], 'comic');
        expect(
          (failures.first as Map)['target'],
          'comic:comic_1/episode:ep_1/page:1',
        );
      },
    );

    test('rejects invalid comic cid and music business errors', () async {
      final assets = await writeFixture(
        'bad_api',
        people: const [],
        details: const {},
      );

      final client = MockClient((req) async {
        final url = req.url.toString();
        if (url == 'https://monster-siren.hypergryph.com/api/albums') {
          return jsonOk({'code': 5001, 'msg': 'error'});
        }
        if (url == 'https://terra-historicus.hypergryph.com/api/comic') {
          return jsonOk({
            'code': 0,
            'data': [
              {'cid': '../escape?a=1'},
              {'cid': 'valid_comic'},
            ],
          });
        }
        return defaultOkHandler(req);
      });

      final report = await verifyRemote(
        assets,
        client,
        retryDelay: Duration.zero,
      );
      final failures = (report['failures'] as List).cast<Map>();
      expect(
        failures.any(
          (f) => f['group'] == 'music' && f['status'] == statusInvalidContent,
        ),
        isTrue,
      );
      expect(
        failures.any((f) => (f['target'] as String).contains('escape')),
        isFalse,
      );
    });
  });

  group('verifyRemote against real bundled assets (MockClient)', () {
    test(
      'samples default mode and covers all images + linkage in full mode',
      () async {
        final assetsDir = Directory('assets');
        expect(await assetsDir.exists(), isTrue);

        final client = MockClient((req) async => defaultOkHandler(req));

        final sample = await verifyRemote(
          assetsDir,
          client,
          concurrency: 16,
          retryDelay: Duration.zero,
        );
        expect(sample['failures'], isEmpty);
        final sampleVoices =
            (sample['groups'] as Map)['voices'] as Map<String, dynamic>;
        // Should never probe anywhere near all ~64k regular voices.
        expect(sampleVoices['checked'] as int, lessThan(200));
        expect(sampleVoices['total'] as int, greaterThan(50000));

        final full = await verifyRemote(
          assetsDir,
          client,
          full: true,
          concurrency: 32,
          retryDelay: Duration.zero,
        );
        expect(full['failures'], isEmpty);
        final fullGroups = full['groups'] as Map<String, dynamic>;
        expect((fullGroups['artwork'] as Map)['unchecked'], 0);
        expect((fullGroups['relicIcons'] as Map)['unchecked'], 0);
        final fullVoices = fullGroups['voices'] as Map<String, dynamic>;
        expect(fullVoices['linkageChecked'], fullVoices['linkageTotal']);
        expect(fullVoices['linkageTotal'] as int, greaterThan(0));
        // Even in full mode, regular voices stay sampled.
        expect(fullVoices['checked'] as int, lessThan(2000));
      },
    );
  });
}

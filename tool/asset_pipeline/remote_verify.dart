import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:arknights_story_player/app/character/character_archive_paths.dart';

/// 资源统一流水线联网验证状态。
const String statusValid = 'valid';
const String statusMissing = 'missing';
const String statusInvalidContent = 'invalidContent';
const String statusTransientFailure = 'transientFailure';
const String statusUnchecked = 'unchecked';

const Set<String> _trustedAssetHosts = {'media.prts.wiki', 'torappu.prts.wiki'};

final _safeIdPattern = RegExp(r'^[a-zA-Z0-9_-]+$');
final _safeFilePattern = RegExp(r'^[a-zA-Z0-9._-]+$');

final _msrAlbumsUri = Uri.parse(
  'https://monster-siren.hypergryph.com/api/albums',
);
final _msrSongsUri = Uri.parse(
  'https://monster-siren.hypergryph.com/api/songs',
);
final _terraComicsUri = Uri.parse(
  'https://terra-historicus.hypergryph.com/api/comic',
);

const int _defaultArtPerKind = 10;
const int _defaultRelicsPerTopic = 5;
const int _defaultVoicesPerStratum = 4;
const int _defaultComicSamples = 1;
const int _fullComicSamples = 3;

/// 对随包人物档案、肉鸽藏品图标及音乐/漫画官方元数据执行联网校验。
///
/// - 默认分层抽样；`full: true` 覆盖全部已验证图片与联动语音，避免全量探测约六万条普通语音。
/// - `previous` 非空且存在对应索引时，新增或变更的图片/图标/语音 URL 必检。
/// - 音乐与漫画仅校验官方目录 API JSON 元数据，并少量抽查漫画章节换链，不下载歌曲、歌词或漫画页图片，
///   也不在报告中写入签名或敏感查询参数。
Future<Map<String, dynamic>> verifyRemote(
  Directory assets,
  http.Client client, {
  Directory? previous,
  bool full = false,
  int concurrency = 8,
  Duration timeout = const Duration(seconds: 12),
  int maxRetries = 2,
  Duration retryDelay = const Duration(milliseconds: 200),
}) async {
  if (concurrency < 1) {
    throw ArgumentError.value(concurrency, 'concurrency', '必须大于等于 1');
  }
  if (maxRetries < 0) {
    throw ArgumentError.value(maxRetries, 'maxRetries', '不能为负数');
  }

  final current = await _loadInventory(assets);
  final prev = previous != null ? await _loadInventory(previous) : null;

  final prober = _HttpProber(
    client: client,
    timeout: timeout,
    maxRetries: maxRetries,
    retryDelay: retryDelay,
  );

  // 计算增量新增/变更集合（仅在 previous 含有对应数据时启用）。
  final changedArtUrls = prev != null && prev.hasCharacters
      ? current.artByUrl.keys
            .where((u) => !prev.artByUrl.containsKey(u))
            .toSet()
      : <String>{};
  final changedRelicUrls = prev != null && prev.hasRoguelike
      ? current.relicsByUrl.keys
            .where((u) => !prev.relicsByUrl.containsKey(u))
            .toSet()
      : <String>{};
  final changedVoiceKeys = prev != null && prev.hasCharacters
      ? current.voicesByKey.keys
            .where((k) => !prev.voicesByKey.containsKey(k))
            .toSet()
      : <String>{};

  // 选择待校验的目标。
  final artSelected = _selectArtTargets(
    current.artByUrl,
    full: full,
    requiredUrls: changedArtUrls,
  );
  final relicSelected = _selectRelicTargets(
    current.relicsByUrl,
    full: full,
    requiredUrls: changedRelicUrls,
  );
  final voiceSelected = _selectVoiceTargets(
    current.voicesByKey,
    full: full,
    requiredKeys: changedVoiceKeys,
  );

  final failures = <Map<String, dynamic>>[];

  // 1. 校验人物立绘/时装/头像/剧情立绘（含独立缩略图）。
  final artJobs = artSelected
      .map(
        (entry) =>
            () => _checkImageUrl(
              prober: prober,
              group: 'artwork',
              kind: entry.kind,
              rawUrl: entry.url,
              changed: changedArtUrls.contains(entry.url),
            ),
      )
      .toList();
  final artResults = await _runBounded(artJobs, concurrency);
  final artGroup = _summarizeKeyedGroup(
    allItems: current.artByUrl.values.map((e) => e.kind),
    results: artResults,
    bucketField: 'byKind',
    failures: failures,
  );

  // 2. 校验集成战略藏品图标。
  final relicJobs = relicSelected
      .map(
        (entry) =>
            () => _checkImageUrl(
              prober: prober,
              group: 'relicIcons',
              kind: entry.topicId,
              rawUrl: entry.url,
              changed: changedRelicUrls.contains(entry.url),
            ),
      )
      .toList();
  final relicResults = await _runBounded(relicJobs, concurrency);
  final relicGroup = _summarizeKeyedGroup(
    allItems: current.relicsByUrl.values.map((e) => e.topicId),
    results: relicResults,
    bucketField: 'byTopic',
    failures: failures,
  );

  // 3. 校验多语种语音目录与语种（MP3 优先，404/410 回退 WAV）。
  final voiceJobs = voiceSelected
      .map(
        (entry) =>
            () => _checkVoiceEntry(
              prober: prober,
              entry: entry,
              changed: changedVoiceKeys.contains(entry.primaryUrl),
            ),
      )
      .toList();
  final voiceResults = await _runBounded(voiceJobs, concurrency);
  final voiceGroup = _summarizeKeyedGroup(
    allItems: current.voicesByKey.values.map((e) => e.stratum),
    results: voiceResults,
    bucketField: 'byStratum',
    failures: failures,
  );
  voiceGroup['linkageTotal'] = current.voicesByKey.values
      .where((e) => e.isLinkage)
      .length;
  voiceGroup['linkageChecked'] = voiceSelected.where((e) => e.isLinkage).length;

  // 4. 校验塞壬唱片官方目录 JSON 元数据（绝不请求单曲详情、音频或歌词）。
  final musicReport = await _checkMusicCatalog(prober, failures);

  // 5. 校验泰拉记事社官方目录 JSON 元数据并少量抽查漫画章节换链（不下载图片，不落盘签名）。
  final comicReport = await _checkComicCatalog(
    prober,
    failures,
    maxSamples: full ? _fullComicSamples : _defaultComicSamples,
  );

  final allGroups = [
    artGroup,
    relicGroup,
    voiceGroup,
    musicReport,
    comicReport,
  ];
  int sumField(String field) =>
      allGroups.fold<int>(0, (sum, g) => sum + (g[field] as int));

  final validCount = sumField(statusValid);
  final missingCount = sumField(statusMissing);
  final invalidCount = sumField(statusInvalidContent);
  final transientCount = sumField(statusTransientFailure);
  final uncheckedCount = sumField(statusUnchecked);
  final checkedCount =
      validCount + missingCount + invalidCount + transientCount;

  return {
    'schema': 1,
    'mode': full ? 'full' : 'sample',
    'hasPrevious': prev != null,
    'checked': checkedCount,
    'summary': {
      statusValid: validCount,
      statusMissing: missingCount,
      statusInvalidContent: invalidCount,
      statusTransientFailure: transientCount,
      statusUnchecked: uncheckedCount,
    },
    'groups': {
      'artwork': artGroup,
      'relicIcons': relicGroup,
      'voices': voiceGroup,
      'music': musicReport,
      'comic': comicReport,
    },
    'diff': {
      'enabled': prev != null,
      'previousHasCharacters': prev?.hasCharacters ?? false,
      'previousHasRoguelike': prev?.hasRoguelike ?? false,
      'addedOrChangedArtwork': changedArtUrls.length,
      'addedOrChangedRelicIcons': changedRelicUrls.length,
      'addedOrChangedVoices': changedVoiceKeys.length,
    },
    'failures': failures,
  };
}

class _ArtEntry {
  _ArtEntry({required this.url, required this.kind});
  final String url;
  final String kind;
}

class _RelicEntry {
  _RelicEntry({required this.url, required this.topicId});
  final String url;
  final String topicId;
}

class _VoiceEntry {
  _VoiceEntry({
    required this.primaryUrl,
    required this.candidates,
    required this.stratum,
    required this.isLinkage,
    required this.wordKey,
  });
  final String primaryUrl;
  final List<Uri> candidates;
  final String stratum;
  final bool isLinkage;
  final String wordKey;
}

class _AssetInventory {
  final bool hasCharacters;
  final bool hasRoguelike;
  final Map<String, _ArtEntry> artByUrl;
  final Map<String, _RelicEntry> relicsByUrl;
  final Map<String, _VoiceEntry> voicesByKey;

  _AssetInventory({
    required this.hasCharacters,
    required this.hasRoguelike,
    required this.artByUrl,
    required this.relicsByUrl,
    required this.voicesByKey,
  });
}

Future<_AssetInventory> _loadInventory(Directory assets) async {
  final artByUrl = SplayTreeMap<String, _ArtEntry>();
  final relicsByUrl = SplayTreeMap<String, _RelicEntry>();
  final voicesByKey = SplayTreeMap<String, _VoiceEntry>();

  var hasCharacters = false;
  final charIndexFile = File('${assets.path}/characters/index.json');
  if (await charIndexFile.exists()) {
    hasCharacters = true;
    final decoded = jsonDecode(await charIndexFile.readAsString());
    if (decoded is Map<String, dynamic> && decoded['people'] is List) {
      for (final rawPerson in decoded['people'] as List) {
        if (rawPerson is! Map<String, dynamic>) continue;
        final id = rawPerson['id'] as String? ?? '';
        final detailFile = rawPerson['detailFile'] as String? ?? '';
        if (id.isEmpty || detailFile != characterDetailFilename(id)) continue;
        final file = File('${assets.path}/characters/details/$detailFile');
        if (!await file.exists()) continue;
        final detail = jsonDecode(await file.readAsString());
        if (detail is! Map<String, dynamic>) continue;

        final artCandidates = detail['artCandidates'];
        if (artCandidates is List) {
          for (final rawArt in artCandidates) {
            if (rawArt is! Map<String, dynamic>) continue;
            if (rawArt['verified'] != true) continue;
            final kind = (rawArt['kind'] as String? ?? 'unknown').trim();
            final url = (rawArt['url'] as String? ?? '').trim();
            final thumb = (rawArt['thumbnailUrl'] as String? ?? '').trim();
            if (url.isNotEmpty) {
              artByUrl.putIfAbsent(url, () => _ArtEntry(url: url, kind: kind));
            }
            if (thumb.isNotEmpty && thumb != url) {
              artByUrl.putIfAbsent(
                thumb,
                () => _ArtEntry(url: thumb, kind: '${kind}_thumb'),
              );
            }
          }
        }

        final voiceLangs = detail['voiceLangs'];
        final voices = detail['voices'];
        if (voiceLangs is Map<String, dynamic> && voices is List) {
          final parsedVoices = <({String id, String formId})>[];
          for (final rawVoice in voices) {
            if (rawVoice is! Map<String, dynamic>) continue;
            final voiceId = (rawVoice['id'] as String? ?? '').trim();
            if (voiceId.isEmpty) continue;
            parsedVoices.add((
              id: voiceId,
              formId: (rawVoice['formId'] as String? ?? '').trim(),
            ));
          }
          for (final formEntry in voiceLangs.entries) {
            final formId = formEntry.key;
            final langs = formEntry.value;
            if (langs is! List) continue;
            final formVoices = parsedVoices
                .where((v) => v.formId.isEmpty || v.formId == formId)
                .toList();
            for (final rawLang in langs) {
              if (rawLang is! Map<String, dynamic>) continue;
              final lang = (rawLang['lang'] as String? ?? '').trim();
              final wordKey = (rawLang['wordKey'] as String? ?? '').trim();
              final audioDir = (rawLang['audioDir'] as String? ?? '')
                  .trim()
                  .toLowerCase();
              if (lang.isEmpty || wordKey.isEmpty) continue;
              final resolvedDir = resolveVoiceAudioDir(
                lang: lang,
                audioDir: audioDir,
              );
              final isLinkage = lang == 'LINKAGE' || audioDir.isNotEmpty;
              final stratum = '$resolvedDir:$lang';
              for (final voice in formVoices) {
                final candidates = characterVoiceAudioCandidates(
                  lang: lang,
                  wordKey: wordKey,
                  voiceId: voice.id,
                  audioDir: audioDir,
                );
                final primaryUrl = candidates.first.toString();
                final existing = voicesByKey[primaryUrl];
                if (existing == null || (isLinkage && !existing.isLinkage)) {
                  voicesByKey[primaryUrl] = _VoiceEntry(
                    primaryUrl: primaryUrl,
                    candidates: candidates,
                    stratum: stratum,
                    isLinkage: isLinkage,
                    wordKey: wordKey,
                  );
                }
              }
            }
          }
        }
      }
    }
  }

  var hasRoguelike = false;
  final rogueIndexFile = File('${assets.path}/lore_extra/roguelike/index.json');
  if (await rogueIndexFile.exists()) {
    hasRoguelike = true;
    final decoded = jsonDecode(await rogueIndexFile.readAsString());
    if (decoded is Map<String, dynamic> && decoded['topics'] is List) {
      for (final rawTopic in decoded['topics'] as List) {
        if (rawTopic is! Map<String, dynamic>) continue;
        final topicId = (rawTopic['id'] as String? ?? 'unknown').trim();
        final fileName = (rawTopic['file'] as String? ?? '').trim();
        if (fileName.isEmpty || !_safeFilePattern.hasMatch(fileName)) continue;
        final file = File('${assets.path}/lore_extra/roguelike/$fileName');
        if (!await file.exists()) continue;
        final rawBytes = await file.readAsBytes();
        final text = fileName.endsWith('.gz')
            ? utf8.decode(gzip.decode(rawBytes))
            : utf8.decode(rawBytes);
        final topicJson = jsonDecode(text);
        if (topicJson is! Map<String, dynamic> ||
            topicJson['relics'] is! List) {
          continue;
        }
        for (final rawRelic in topicJson['relics'] as List) {
          if (rawRelic is! Map<String, dynamic>) continue;
          if (rawRelic['verified'] != true) continue;
          final iconUrl = (rawRelic['iconUrl'] as String? ?? '').trim();
          if (iconUrl.isEmpty) continue;
          relicsByUrl.putIfAbsent(
            iconUrl,
            () => _RelicEntry(url: iconUrl, topicId: topicId),
          );
        }
      }
    }
  }

  return _AssetInventory(
    hasCharacters: hasCharacters,
    hasRoguelike: hasRoguelike,
    artByUrl: artByUrl,
    relicsByUrl: relicsByUrl,
    voicesByKey: voicesByKey,
  );
}

List<_ArtEntry> _selectArtTargets(
  Map<String, _ArtEntry> artByUrl, {
  required bool full,
  required Set<String> requiredUrls,
}) {
  if (full) return artByUrl.values.toList();
  final selected = <String, _ArtEntry>{};
  for (final url in requiredUrls) {
    final entry = artByUrl[url];
    if (entry != null) selected[url] = entry;
  }
  final byKind = <String, List<_ArtEntry>>{};
  for (final entry in artByUrl.values) {
    byKind.putIfAbsent(entry.kind, () => []).add(entry);
  }
  for (final entries in byKind.values) {
    for (final picked in _evenSample(entries, _defaultArtPerKind)) {
      selected.putIfAbsent(picked.url, () => picked);
    }
  }
  return selected.values.toList();
}

List<_RelicEntry> _selectRelicTargets(
  Map<String, _RelicEntry> relicsByUrl, {
  required bool full,
  required Set<String> requiredUrls,
}) {
  if (full) return relicsByUrl.values.toList();
  final selected = <String, _RelicEntry>{};
  for (final url in requiredUrls) {
    final entry = relicsByUrl[url];
    if (entry != null) selected[url] = entry;
  }
  final byTopic = <String, List<_RelicEntry>>{};
  for (final entry in relicsByUrl.values) {
    byTopic.putIfAbsent(entry.topicId, () => []).add(entry);
  }
  for (final entries in byTopic.values) {
    for (final picked in _evenSample(entries, _defaultRelicsPerTopic)) {
      selected.putIfAbsent(picked.url, () => picked);
    }
  }
  return selected.values.toList();
}

List<_VoiceEntry> _selectVoiceTargets(
  Map<String, _VoiceEntry> voicesByKey, {
  required bool full,
  required Set<String> requiredKeys,
}) {
  final selected = <String, _VoiceEntry>{};
  // 增量变更必检。
  for (final key in requiredKeys) {
    final entry = voicesByKey[key];
    if (entry != null) selected[key] = entry;
  }
  // full 模式下全量覆盖联动语音。
  if (full) {
    for (final entry in voicesByKey.values) {
      if (entry.isLinkage) selected[entry.primaryUrl] = entry;
    }
  }
  // 所有目录/语种分层抽样，避免全量探测约六万条普通语音。
  final byStratum = <String, List<_VoiceEntry>>{};
  for (final entry in voicesByKey.values) {
    if (full && entry.isLinkage) continue;
    byStratum.putIfAbsent(entry.stratum, () => []).add(entry);
  }
  for (final entries in byStratum.values) {
    // 优先分散到不同 wordKey（不同干员/形态）。
    final perWordKey = <String, _VoiceEntry>{};
    for (final entry in entries) {
      perWordKey.putIfAbsent(entry.wordKey, () => entry);
    }
    final pool = perWordKey.length >= _defaultVoicesPerStratum
        ? perWordKey.values.toList()
        : entries;
    for (final picked in _evenSample(pool, _defaultVoicesPerStratum)) {
      selected.putIfAbsent(picked.primaryUrl, () => picked);
    }
  }
  return selected.values.toList();
}

List<T> _evenSample<T>(List<T> items, int limit) {
  if (items.length <= limit) return List<T>.of(items);
  if (limit <= 1) return [items.first];
  final picked = <T>[];
  final step = (items.length - 1) / (limit - 1);
  var lastIndex = -1;
  for (var i = 0; i < limit; i++) {
    final idx = (i * step).round().clamp(0, items.length - 1);
    if (idx != lastIndex) {
      picked.add(items[idx]);
      lastIndex = idx;
    }
  }
  return picked;
}

class _ProbeResult {
  _ProbeResult({
    required this.group,
    required this.bucket,
    required this.target,
    required this.status,
    required this.attempts,
    this.httpStatus,
    this.reason,
    this.changed = false,
    this.fallbackUsed = false,
    this.fallbackTarget,
  });

  final String group;
  final String bucket;
  final String target;
  final String status;
  final int attempts;
  final int? httpStatus;
  final String? reason;
  final bool changed;
  final bool fallbackUsed;
  final String? fallbackTarget;

  Map<String, dynamic> toFailureJson() => {
    'group': group,
    'bucket': bucket,
    'target': target,
    'status': status,
    'attempts': attempts,
    'httpStatus': ?httpStatus,
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
    if (changed) 'changed': true,
    if (fallbackUsed) 'fallbackUsed': true,
    'fallbackTarget': ?fallbackTarget,
  };
}

typedef _Response = ({
  String status,
  int attempts,
  int? httpStatus,
  String? reason,
  Map<String, dynamic>? json,
});

class _HttpProber {
  _HttpProber({
    required this.client,
    required this.timeout,
    required this.maxRetries,
    required this.retryDelay,
  });

  final http.Client client;
  final Duration timeout;
  final int maxRetries;
  final Duration retryDelay;

  Future<_Response> headCheck(Uri uri, {required String expectedMimePrefix}) =>
      _request(uri, mimePrefix: expectedMimePrefix);

  Future<_Response> getJson(Uri uri) => _request(uri);

  Future<_Response> _request(Uri uri, {String? mimePrefix}) async {
    for (var attempt = 1; ; attempt++) {
      int? code;
      _Response result(
        String status, [
        String? reason,
        Map<String, dynamic>? json,
      ]) => (
        status: status,
        attempts: attempt,
        httpStatus: code,
        reason: reason,
        json: json,
      );
      try {
        final response =
            await (mimePrefix == null ? client.get(uri) : client.head(uri))
                .timeout(timeout);
        final status = code = response.statusCode;
        if (status == 404 || status == 410) {
          return result(statusMissing, 'HTTP $status');
        }
        if (status < 200 || status >= 300) {
          if (attempt > maxRetries || !_isRetryableStatus(status)) {
            return result(statusTransientFailure, 'HTTP $status');
          }
        } else {
          final mime = _mediaType(response.headers['content-type']);
          if (status == 204 ||
              response.headers['content-length']?.trim() == '0') {
            return result(statusInvalidContent, '空响应');
          }
          if (mimePrefix != null) {
            return mime.startsWith(mimePrefix)
                ? result(statusValid)
                : result(
                    statusInvalidContent,
                    'MIME 不匹配 $mime，期望 $mimePrefix*',
                  );
          }
          if (mime != 'application/json' &&
              mime != 'text/json' &&
              !mime.endsWith('+json')) {
            return result(statusInvalidContent, 'MIME 不匹配 $mime，期望 JSON');
          }
          final decoded = jsonDecode(utf8.decode(response.bodyBytes));
          if (decoded is! Map<String, dynamic>) {
            return result(statusInvalidContent, 'JSON 根节点不是对象');
          }
          if (decoded['code'] != null && decoded['code'] != 0) {
            return result(statusInvalidContent, '接口业务错误');
          }
          return result(statusValid, null, decoded);
        }
      } on FormatException {
        return result(statusInvalidContent, 'JSON 解析失败');
      } on Exception catch (error) {
        if (error is! TimeoutException &&
            error is! IOException &&
            error is! http.ClientException) {
          rethrow;
        }
        if (attempt > maxRetries) {
          return result(statusTransientFailure, '网络异常（${error.runtimeType}）');
        }
      }
      await _backoff(attempt);
    }
  }

  bool _isRetryableStatus(int code) =>
      code == 408 || code == 429 || code >= 500;

  Future<void> _backoff(int attempt) async {
    if (retryDelay > Duration.zero) {
      await Future<void>.delayed(retryDelay * attempt);
    }
  }
}

String _mediaType(String? contentType) {
  if (contentType == null) return '';
  return contentType.split(';').first.trim().toLowerCase();
}

String _sanitizeUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl);
  if (uri == null || uri.scheme.isEmpty || uri.host.isEmpty) {
    return rawUrl.split('?').first.split('#').first;
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  ).toString();
}

Uri? _parseTrustedAssetUri(String rawUrl) {
  final uri = Uri.tryParse(rawUrl);
  if (uri == null ||
      uri.scheme != 'https' ||
      !_trustedAssetHosts.contains(uri.host)) {
    return null;
  }
  return uri;
}

Future<_ProbeResult> _checkImageUrl({
  required _HttpProber prober,
  required String group,
  required String kind,
  required String rawUrl,
  required bool changed,
}) async {
  final target = _sanitizeUrl(rawUrl);
  final uri = _parseTrustedAssetUri(rawUrl);
  if (uri == null) {
    return _ProbeResult(
      group: group,
      bucket: kind,
      target: target,
      status: statusInvalidContent,
      attempts: 0,
      reason: '不受信任的图片地址',
      changed: changed,
    );
  }
  final res = await prober.headCheck(uri, expectedMimePrefix: 'image/');
  return _ProbeResult(
    group: group,
    bucket: kind,
    target: target,
    status: res.status,
    attempts: res.attempts,
    httpStatus: res.httpStatus,
    reason: res.reason,
    changed: changed,
  );
}

Future<_ProbeResult> _checkVoiceEntry({
  required _HttpProber prober,
  required _VoiceEntry entry,
  required bool changed,
}) async {
  final primary = entry.candidates.first;
  final primaryTarget = _sanitizeUrl(primary.toString());
  final first = await prober.headCheck(primary, expectedMimePrefix: 'audio/');
  if (first.status != statusMissing || entry.candidates.length < 2) {
    return _ProbeResult(
      group: 'voices',
      bucket: entry.stratum,
      target: primaryTarget,
      status: first.status,
      attempts: first.attempts,
      httpStatus: first.httpStatus,
      reason: first.reason,
      changed: changed,
    );
  }

  // 主地址 .mp3 返回 404/410 时回退检测 .wav。
  final fallback = entry.candidates[1];
  final fallbackTarget = _sanitizeUrl(fallback.toString());
  final second = await prober.headCheck(fallback, expectedMimePrefix: 'audio/');
  return _ProbeResult(
    group: 'voices',
    bucket: entry.stratum,
    target: primaryTarget,
    status: second.status,
    attempts: first.attempts + second.attempts,
    httpStatus: second.httpStatus,
    reason: second.status == statusMissing
        ? 'MP3 与 WAV 均缺失（${second.reason ?? ''}）'
        : second.reason,
    changed: changed,
    fallbackUsed: second.status == statusValid,
    fallbackTarget: fallbackTarget,
  );
}

/// 仅记录逻辑定位符和错误分类，避免漫画签名 URL、响应体和异常详情进入报告。
class _CatalogChecks {
  _CatalogChecks(this.group, this.prober, this.failures);
  final String group;
  final _HttpProber prober;
  final List<Map<String, dynamic>> failures;
  final counts = {
    statusValid: 0,
    statusMissing: 0,
    statusInvalidContent: 0,
    statusTransientFailure: 0,
  };

  Future<T?> read<T>(
    String bucket,
    Uri uri,
    T? Function(dynamic) parse, {
    String? target,
  }) async {
    final response = await prober.getJson(uri);
    final value = response.status == statusValid
        ? parse(response.json!['data'])
        : null;
    final status = value == null && response.status == statusValid
        ? statusInvalidContent
        : response.status;
    counts[status] = counts[status]! + 1;
    if (status != statusValid) {
      failures.add(
        _ProbeResult(
          group: group,
          bucket: bucket,
          target: target ?? uri.toString(),
          status: status,
          attempts: response.attempts,
          httpStatus: response.httpStatus,
          reason: response.reason ?? '官方接口返回的 $bucket 内容为空或格式无效',
        ).toFailureJson(),
      );
    }
    return value;
  }

  Map<String, dynamic> summary({int unchecked = 0}) {
    final checked = counts.values.reduce((a, b) => a + b);
    return {
      'total': checked + unchecked,
      'checked': checked,
      ...counts,
      statusUnchecked: unchecked,
    };
  }
}

String? _cid(dynamic data) {
  final id = data is Map ? data['cid'] : null;
  return id is String && _safeIdPattern.hasMatch(id) ? id : null;
}

Future<Map<String, dynamic>> _checkMusicCatalog(
  _HttpProber prober,
  List<Map<String, dynamic>> failures,
) async {
  final checks = _CatalogChecks('music', prober, failures);
  int? count(dynamic data) =>
      data is List &&
          data.isNotEmpty &&
          data.every((item) => _cid(item) != null)
      ? data.length
      : null;
  final albums = await checks.read('albums', _msrAlbumsUri, count);
  final songs = await checks.read(
    'songs',
    _msrSongsUri,
    (data) => count(data is Map ? data['list'] : data),
  );
  return {...checks.summary(), 'albumCount': ?albums, 'songCount': ?songs};
}

Future<Map<String, dynamic>> _checkComicCatalog(
  _HttpProber prober,
  List<Map<String, dynamic>> failures, {
  required int maxSamples,
}) async {
  final checks = _CatalogChecks('comic', prober, failures);
  final comics = await checks.read('catalog', _terraComicsUri, (data) {
    if (data is! List || data.isEmpty) return null;
    final ids = data.map(_cid).whereType<String>().toList();
    return ids.length == data.length ? ids : null;
  });
  var sampledEpisodes = 0;
  final selected = _evenSample(comics ?? <String>[], maxSamples);
  for (final cid in selected) {
    final uri = Uri.parse('$_terraComicsUri/$cid');
    final ep = await checks.read('detail', uri, (data) {
      final episodes = data is Map ? data['episodes'] : null;
      return episodes is List && episodes.isNotEmpty
          ? _cid(episodes.first)
          : null;
    }, target: 'comic:$cid');
    if (ep == null) continue;
    sampledEpisodes++;
    await checks.read(
      'pageResolve',
      Uri.parse('$uri/episode/$ep/page?pageNum=1'),
      (data) {
        final url = data is Map ? data['url'] : null;
        final page = url is String ? Uri.tryParse(url) : null;
        return page != null && page.scheme == 'https' && page.host.isNotEmpty
            ? true
            : null;
      },
      target: 'comic:$cid/episode:$ep/page:1',
    );
  }
  return {
    ...checks.summary(
      unchecked: comics == null
          ? maxSamples * 2
          : selected.length - sampledEpisodes,
    ),
    'comicCount': ?comics?.length,
    'sampledEpisodes': sampledEpisodes,
  };
}

Map<String, dynamic> _summarizeKeyedGroup({
  required Iterable<String> allItems,
  required List<_ProbeResult> results,
  required String bucketField,
  required List<Map<String, dynamic>> failures,
}) {
  final buckets = SplayTreeMap<String, Map<String, int>>();
  Map<String, int> bucketOf(String key) => buckets.putIfAbsent(
    key,
    () => {
      'total': 0,
      'checked': 0,
      statusValid: 0,
      statusMissing: 0,
      statusInvalidContent: 0,
      statusTransientFailure: 0,
      statusUnchecked: 0,
    },
  );

  for (final key in allItems) {
    final b = bucketOf(key);
    b['total'] = b['total']! + 1;
  }

  var valid = 0;
  var missing = 0;
  var invalid = 0;
  var transient = 0;

  for (final r in results) {
    final b = bucketOf(r.bucket);
    b['checked'] = b['checked']! + 1;
    b[r.status] = b[r.status]! + 1;
    switch (r.status) {
      case statusValid:
        valid++;
      case statusMissing:
        missing++;
        failures.add(r.toFailureJson());
      case statusInvalidContent:
        invalid++;
        failures.add(r.toFailureJson());
      case statusTransientFailure:
        transient++;
        failures.add(r.toFailureJson());
    }
  }

  for (final b in buckets.values) {
    b[statusUnchecked] = b['total']! - b['checked']!;
  }

  final total = allItems.length;
  final checked = valid + missing + invalid + transient;
  return {
    'total': total,
    'checked': checked,
    statusValid: valid,
    statusMissing: missing,
    statusInvalidContent: invalid,
    statusTransientFailure: transient,
    statusUnchecked: total - checked,
    bucketField: buckets,
  };
}

Future<List<T>> _runBounded<T>(
  List<Future<T> Function()> tasks,
  int concurrency,
) async {
  if (tasks.isEmpty) return const [];
  final results = List<T?>.filled(tasks.length, null);
  var nextIndex = 0;
  final workerCount = concurrency < tasks.length ? concurrency : tasks.length;

  Future<void> worker() async {
    while (true) {
      final index = nextIndex++;
      if (index >= tasks.length) return;
      results[index] = await tasks[index]();
    }
  }

  await Future.wait(List.generate(workerCount, (_) => worker()));
  return results.cast<T>();
}

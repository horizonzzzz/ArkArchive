import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;

import '../script.dart';
import 'asset_package.dart';
import 'asset_store.dart';
import 'cache_control.dart';
import 'media_catalog.dart';

const _gameplayIds = <String, String>{
  '特殊': 'special',
  '危机合约': 'crisis',
  '荷谟伊智境': 'act1lock',
  '长夜临光': 'act13side',
  '断罪者的挑战状': 'apf2020',
  '泰拉 说唱之夜！': 'apf2021',
  '狂弹要塞！罗德大兵集结': 'act3fun',
  '主播U：全能系美少女': 'act4fun',
  '好得不能再好了！泰拉投资大师课': 'act5fun',
  'ARKnoNIGHTS': 'act6fun',
  'Rhodes Island Epic 黑色博士坠落': 'act7fun',
  '刻俄柏的灰蕈迷境': 'rogue_0',
  '傀影与猩红孤钻': 'rogue_1',
  '水月与深蓝之树': 'rogue_2',
  '探索者的银凇止境': 'rogue_3',
  '萨卡兹的无终奇语': 'rogue_4',
  '岁的界园志异': 'rogue_5',
  '沉沦者的黑流树海': 'rogue_6',
};

class StoryDocument {
  const StoryDocument({
    required this.title,
    required this.script,
    this.sourceHash,
  });
  final String title;
  final StoryScript script;

  /// 原始脚本字节的 SHA-256；不同于观看断点使用的指令指纹。
  final String? sourceHash;
}

class StoryEntry {
  const StoryEntry(
    this.title,
    this.path, {
    this.code = '',
    this.name = '',
    this.tag = '',
  });
  final String title;
  final String path;
  final String code;
  final String name;
  final String tag;
}

class StoryGroup {
  const StoryGroup(
    this.name,
    this.entries, {
    this.entryType = 'NONE',
    this.id = '',
  });
  final String name;
  final List<StoryEntry> entries;
  final String entryType;
  final String id;
}

class CachedStory {
  const CachedStory(
    this.entry, {
    this.groupName = '',
    this.groupId = '',
    this.entryType = 'NONE',
  });

  final StoryEntry entry;
  final String groupName;
  final String groupId;
  final String entryType;

  Map<String, String> toJson() => {
    'path': entry.path,
    'title': entry.title,
    'code': entry.code,
    'name': entry.name,
    'tag': entry.tag,
    'groupName': groupName,
    'groupId': groupId,
    'entryType': entryType,
  };

  static CachedStory fromJson(dynamic value) {
    if (value is String) return CachedStory(StoryEntry(value, value));
    final map = value as Map<String, dynamic>;
    final path = map['path'] as String;
    return CachedStory(
      StoryEntry(
        map['title'] as String? ?? path,
        path,
        code: map['code'] as String? ?? '',
        name: map['name'] as String? ?? '',
        tag: map['tag'] as String? ?? '',
      ),
      groupName: map['groupName'] as String? ?? '',
      groupId: map['groupId'] as String? ?? '',
      entryType: map['entryType'] as String? ?? 'NONE',
    );
  }
}

enum RawScriptSource { storyCache, sharedCache, downloaded }

class LoadedRawScript {
  const LoadedRawScript({
    required this.uri,
    required this.source,
    required this.document,
  });

  final Uri uri;
  final RawScriptSource source;
  final StoryDocument document;
}

class StoryRepository {
  StoryRepository(this.store);
  final AssetStore store;

  /// PRTS 静态数据站同时提供剧情索引和原始脚本。
  static final indexUri = Uri.parse(
    'https://torappu.prts.wiki/gamedata/latest/excel/story_review_table.json',
  );
  static final storyBase = Uri.parse(
    'https://torappu.prts.wiki/gamedata/latest/story/',
  );

  /// PRTS 静态站漏同步过整个活动的剧情脚本（act13mini「好久不见」、
  /// act24side「落叶逐火」全部条目 404，上游解包仓库文件存在）；主源
  /// 取不到脚本时按序回退到同一解包仓库的 CDN 与 GitHub 直连镜像，
  /// 文件与主源同源。仅覆盖 story 脚本，索引表与素材镜像没有缺失。
  static final _storyMirrorBases = <Uri>[
    Uri.parse(
      'https://cdn.jsdelivr.net/gh/yuanyan3060/ArknightsGameResource@main/gamedata/story/',
    ),
    Uri.parse(
      'https://raw.githubusercontent.com/yuanyan3060/ArknightsGameResource/main/gamedata/story/',
    ),
  ];
  static final gameplayIndexUri = _wikiApiUri('剧情一览');
  static Uri _wikiApiUri(String page) => Uri.https('prts.wiki', '/api.php', {
    'action': 'parse',
    'format': 'json',
    'prop': 'text',
    'origin': '*',
    'page': page,
  });

  static String _wikiApiHtml(String text) {
    final data = jsonDecode(text);
    final parsed = data is Map ? data['parse'] : null;
    final values = parsed is Map ? parsed['text'] : null;
    final content = values is Map ? values['*'] : null;
    if (content is! String || content.isEmpty) {
      throw const FormatException('PRTS 接口未返回页面内容');
    }
    return content;
  }

  static final _offlineIndexUri = Uri.parse(
    'https://local.invalid/offline-stories-v1',
  );
  Future<void> _indexWrite = Future.value();
  MediaCatalog? _cacheCatalog;
  final Set<String> _activeDownloads = {};

  Future<MediaCatalog> _loadCacheCatalog() async =>
      _cacheCatalog ??
      await MediaCatalog.load(store)
          .then((catalog) => _cacheCatalog ??= catalog);

  Future<void> _changeCachedStories(
    void Function(Map<String, CachedStory>) change,
  ) {
    final write = _indexWrite.catchError((_) {}).then((_) async {
      final entries = {
        for (final item in await cachedStoryDetails()) item.entry.path: item,
      };
      change(entries);
      await store.writeCache(
        _offlineIndexUri,
        utf8.encode(
          jsonEncode(entries.values.map((item) => item.toJson()).toList()),
        ),
      );
    });
    _indexWrite = write;
    return write;
  }

  Future<List<CachedStory>> cachedStoryDetails() async {
    final data = await store.readCache(_offlineIndexUri);
    if (data == null) return [];
    return (jsonDecode(utf8.decode(data)) as List)
        .map(CachedStory.fromJson)
        .toList();
  }

  Future<Set<String>> cachedStories() async =>
      (await cachedStoryDetails()).map((item) => item.entry.path).toSet();

  Future<void> restoreCachedMetadata(List<StoryGroup> groups) async {
    final lookup = <String, CachedStory>{
      for (final group in groups)
        for (final entry in group.entries)
          entry.path: CachedStory(
            entry,
            groupName: group.name,
            groupId: group.id,
            entryType: group.entryType,
          ),
    };
    if (lookup.isEmpty) return;
    await _changeCachedStories((items) {
      for (final path in items.keys.toList()) {
        final existing = items[path]!;
        final replacement = lookup[path];
        if ((existing.entry.title == path || existing.groupName.isEmpty) &&
            replacement != null) {
          items[path] = replacement;
        }
      }
    });
  }

  Future<void> clearCache() async {
    await _changeCachedStories((entries) => entries.clear());
    _cacheCatalog = null;
    // 保留目录供下次离线启动浏览，先撤销离线标记以防清理中途失败。
    await store.clearCache(keep: {indexUri, gameplayIndexUri});
  }

  Future<void> forgetCachedStory(StoryEntry entry) =>
      _changeCachedStories((entries) => entries.remove(entry.path));

  /// 删除剧情离线记录并整块回收它的独立缓存目录。
  /// 目录内素材只属于这一幕剧情，无需考虑其他剧情共用。
  Future<void> deleteCachedStory(StoryEntry entry) {
    final deletion = _indexWrite.catchError((_) {}).then((_) async {
      final entries = {
        for (final item in await cachedStoryDetails()) item.entry.path: item,
      };
      if (entries.remove(entry.path) != null) {
        await store.writeCache(
          _offlineIndexUri,
          utf8.encode(
            jsonEncode(entries.values.map((item) => item.toJson()).toList()),
          ),
        );
      }
      await store.deleteStoryAssets(entry.path);
    });
    _indexWrite = deletion.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return deletion;
  }

  Future<List<String>> cacheEntry(
    StoryEntry entry, {
    StoryGroup? group,
    CacheControl? control,
    void Function(int, int)? onProgress,
  }) => store.runCacheDownload(
    () async {
      if (_activeDownloads.contains(entry.path)) throw StateError('剧情正在缓存');
      _activeDownloads.add(entry.path);
      var completed = false;
      try {
        await control?.checkpoint();
        await _changeCachedStories((entries) => entries.remove(entry.path));
        final (scriptUri, document) = await _loadEntryDocument(entry);
        if (!document.script.commands.any(
          (c) => c.tag == 'dialogue' || c.text.isNotEmpty,
        )) {
          throw const FormatException('脚本中没有可播放内容');
        }
        final (_, assets, warnings) = await _scanDependencies(
          document.script,
          await _loadCacheCatalog(),
          refreshOnMissing: true,
        );
        // 目录索引与解析表格是全局资源，只保存在共享层；
        // 剧情脚本与媒体素材进入该剧情的独立目录。
        final shared = {indexUri, ...MediaCatalog.tableUris};
        final owned = {scriptUri, ...assets};
        final errors = [...warnings];
        errors.addAll(
          await store.preload(
            shared,
            shared: true,
            onProgress: (done, total) =>
                onProgress?.call(done, total + owned.length),
          ),
        );
        errors.addAll(
          await store.preload(
            owned,
            onProgress: (done, total) =>
                onProgress?.call(shared.length + done, shared.length + total),
          ),
        );
        await control?.checkpoint();
        if (errors.isEmpty) {
          await control?.checkpoint();
          await _changeCachedStories((entries) {
            if (control?.cancelled != true) {
              entries[entry.path] = CachedStory(
                entry,
                groupName: group?.name ?? '',
                groupId: group?.id ?? '',
                entryType: group?.entryType ?? 'NONE',
              );
            }
          });
          if (control?.cancelled == true) {
            await _changeCachedStories((entries) => entries.remove(entry.path));
            throw const CacheCancelled();
          }
          completed = true;
        }
        return errors;
      } finally {
        try {
          if (!completed) await store.deleteStoryAssets(entry.path);
        } finally {
          _activeDownloads.remove(entry.path);
        }
      }
    },
    control: control,
    story: entry.path,
  );
  Future<StoryDocument> load(Uri uri, {String? title}) async {
    final bytes = await store.load(uri);
    return _parseDocument(uri, bytes, title: title);
  }

  StoryDocument _parseDocument(Uri uri, List<int> bytes, {String? title}) {
    final text = utf8.decode(bytes);
    if (uri.host == 'prts.wiki' || uri.host == 'www.prts.wiki') {
      final page = html.parse(
        uri.path == '/api.php' ? _wikiApiHtml(text) : text,
      );
      final script = page.querySelector('#datas_txt')?.text;
      if (script == null || script.trim().isEmpty) {
        throw const FormatException('页面没有 #datas_txt 剧情脚本');
      }
      return StoryDocument(
        title:
            title ??
            page.querySelector('#firstHeading')?.text.trim() ??
            uri.path,
        script: StoryScript.parse(script),
      );
    }
    if (text.trimLeft().startsWith('<')) {
      throw const FormatException('地址返回了 HTML，请提供原始 .txt 地址或 PRTS 剧情页');
    }
    return StoryDocument(
      title: title ?? uri.pathSegments.last,
      script: StoryScript.parse(text),
      sourceHash: sha256.convert(bytes).toString(),
    );
  }

  Uri _entryUri(StoryEntry entry) {
    final uri = Uri.tryParse(entry.path);
    if (uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'prts.wiki' &&
        uri.path.startsWith('/w/')) {
      // uri.path 保留百分号编码（如 %E5%8D%B1…），直接作为 query 参数
      // 会被 _wikiApiUri 再次编码成 %25E5…，MediaWiki 把字面量
      // “%E5%8D%B1…”当标题并返回 invalidtitle，因此先解码出明文页面名。
      return _wikiApiUri(Uri.decodeComponent(uri.path.substring(3)));
    }
    return storyBase.resolve('${entry.path}.txt');
  }

  /// PRTS 页面条目没有镜像可回退；story 静态脚本主源缺失时按序回退
  /// 到同一解包仓库的 CDN 与直连镜像。
  List<Uri> _entryUriCandidates(StoryEntry entry) {
    final primary = _entryUri(entry);
    if (primary.host != storyBase.host ||
        !primary.path.startsWith(storyBase.path)) {
      return [primary];
    }
    return [
      primary,
      for (final base in _storyMirrorBases) base.resolve('${entry.path}.txt'),
    ];
  }

  /// 瞬态读取原始剧情脚本，供剧情助手参考官方演出：只查本地缓存或联网，
  /// 全程不读写 playbackScope，也不写入磁盘缓存与共享内存。
  Future<LoadedRawScript> loadRawScriptTransient(
    StoryEntry entry, {
    CacheControl? control,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    await control?.checkpoint();
    final candidates = _entryUriCandidates(entry);
    for (final uri in candidates) {
      await control?.checkpoint();
      try {
        final bytes = await store.readStoryCache(uri, entry.path);
        if (bytes != null && bytes.isNotEmpty) {
          return LoadedRawScript(
            uri: uri,
            source: RawScriptSource.storyCache,
            document: _parseDocument(uri, bytes, title: entry.title),
          );
        }
      } on CacheCancelled {
        rethrow;
      } catch (_) {
        // 缓存损坏或不可读时继续尝试其他来源。
      }
    }
    for (final uri in candidates) {
      await control?.checkpoint();
      try {
        final bytes = await store.readCache(uri);
        if (bytes != null && bytes.isNotEmpty) {
          return LoadedRawScript(
            uri: uri,
            source: RawScriptSource.sharedCache,
            document: _parseDocument(uri, bytes, title: entry.title),
          );
        }
      } on CacheCancelled {
        rethrow;
      } catch (_) {
        // 缓存损坏或不可读时继续尝试其他来源。
      }
    }
    final stopwatch = Stopwatch()..start();
    Object? failure;
    for (final uri in candidates) {
      await control?.checkpoint();
      final remaining = timeout - stopwatch.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('加载超时：$uri');
      }
      try {
        // 本地剧情层与共享层已全量校验，网络回退跳过磁盘缓存以免重读损坏缓存。
        final bytes = await store.loadTransient(
          uri,
          control: control,
          timeout: remaining,
          skipCache: true,
        );
        return LoadedRawScript(
          uri: uri,
          source: RawScriptSource.downloaded,
          document: _parseDocument(uri, bytes, title: entry.title),
        );
      } on http.ClientException catch (error) {
        if (error is http.RequestAbortedException) rethrow;
        failure ??= error;
      }
    }
    throw failure ?? FormatException('资源为空：${candidates.first}');
  }

  Future<StoryDocument> loadEntry(StoryEntry entry) async {
    if (store.playbackScope == entry.path) {
      for (final uri in _entryUriCandidates(entry)) {
        final bytes = await store.readStoryCache(uri, entry.path);
        if (bytes != null && bytes.isNotEmpty) {
          return _parseDocument(uri, bytes, title: entry.title);
        }
      }
      throw const FormatException('离线剧情脚本缺失，请重新缓存该剧情');
    }
    final (_, document) = await _loadEntryDocument(entry);
    return document;
  }

  /// 按候选顺序加载脚本，返回命中的地址供离线缓存把脚本与素材归入
  /// 同一剧情目录；全部源失败时抛出主源异常，保持原有报错语义。
  /// 解析错误与超时不切换源：它们不是“源上没有这个文件”。
  Future<(Uri, StoryDocument)> _loadEntryDocument(StoryEntry entry) async {
    final candidates = _entryUriCandidates(entry);
    Object? failure;
    for (final uri in candidates) {
      try {
        return (uri, await load(uri, title: entry.title));
      } on http.ClientException catch (error) {
        if (error is http.RequestAbortedException) rethrow;
        failure ??= error;
      }
    }
    throw failure!;
  }

  /// 构建一篇剧情的素材导出清单：脚本优先读剧情层缓存，未命中走网络；
  /// 素材条目由 MediaCatalog.collect 聚合，脚本镜像作为备用地址。
  /// 只加载脚本，不下载任何素材字节。
  Future<AssetPackage> packageEntry(
    StoryEntry entry, {
    StoryGroup? group,
  }) async {
    final (scriptUri, document) = await _loadDocumentForExport(entry);
    final candidates = _entryUriCandidates(entry);
    final catalog = await _loadCacheCatalog();
    final warnings = <String>[];
    final refs = catalog.collect(document.script, warnings);
    return AssetPackage.fromRefs(
      storyTitle: entry.title,
      storyPath: entry.path,
      groupName: group?.name ?? '',
      entryType: group?.entryType ?? 'NONE',
      refs: refs,
      script: [
        AssetFile(
          scriptUri,
          'script/${_scriptExportName(entry)}',
          alternates: [
            for (final uri in candidates)
              if (uri != scriptUri) uri,
          ],
        ),
      ],
      unresolved: warnings,
    );
  }

  /// 导出用的脚本文件名：静态脚本取末段，PRTS 页面条目取页面名。
  String _scriptExportName(StoryEntry entry) {
    final uri = Uri.tryParse(entry.path);
    final last = uri != null && uri.hasScheme
        ? Uri.decodeComponent(uri.pathSegments.last)
        : entry.path.split('/').last;
    return '${sanitizeFileName(last)}.txt';
  }

  /// 导出清单加载顺序：先按候选地址读剧情层缓存，全部未命中再联网。
  Future<StoryDocument> loadForEditor(StoryEntry entry) async =>
      (await _loadDocumentForExport(entry)).$2;
  Future<(Uri, StoryDocument)> _loadDocumentForExport(StoryEntry entry) async {
    for (final uri in _entryUriCandidates(entry)) {
      try {
        final bytes = await store.readStoryCache(uri, entry.path);
        if (bytes != null && bytes.isNotEmpty) {
          return (uri, _parseDocument(uri, bytes, title: entry.title));
        }
      } catch (_) {
        // 缓存不可读时继续尝试下一个候选。
      }
    }
    return _loadEntryDocument(entry);
  }

  List<StoryGroup> _parseGameplayIndex(String source) {
    final document = html.parse(source);
    final table = document
        .querySelectorAll('table')
        .where(
          (table) => table
              .querySelectorAll('th')
              .any((th) => th.text.trim() == '活动剧情一览'),
        )
        .firstOrNull;
    if (table == null) throw const FormatException('未找到活动剧情一览');
    final groups = <StoryGroup>[];
    String? section;
    var remaining = 0;
    for (final row in table.querySelectorAll('tr')) {
      final cells = row.children;
      final headers = cells.where((cell) => cell.localName == 'th').toList();
      final values = cells.where((cell) => cell.localName == 'td').toList();
      if (headers.isEmpty || values.isEmpty) continue;
      final first = headers.first;
      final span = int.tryParse(first.attributes['rowspan'] ?? '');
      if (span != null) {
        section = first.text.trim();
        remaining = span;
      }
      if (remaining > 0 && {'特殊', '四月辑录', '集成战略'}.contains(section)) {
        final name = headers.last.text.trim();
        final groupName = name == '剧情' ? section! : name;
        final entries = <StoryEntry>[];
        for (final link in values.first.querySelectorAll('a[href]')) {
          final title = link.text.trim();
          final uri = gameplayIndexUri.resolve(link.attributes['href']!);
          if (title.isEmpty ||
              uri.scheme != 'https' ||
              uri.host != 'prts.wiki' ||
              !uri.path.startsWith('/w/')) {
            continue;
          }
          entries.add(StoryEntry(title, uri.toString(), name: title));
        }
        if (entries.isNotEmpty) {
          groups.add(
            StoryGroup(
              groupName,
              entries,
              id: _gameplayIds[groupName] ?? groupName,
              entryType: 'GAMEPLAY',
            ),
          );
        }
      }
      if (remaining > 0) remaining--;
      if (remaining == 0) section = null;
    }
    if (groups.isEmpty) throw const FormatException('活动剧情一览没有玩法剧情');
    return groups;
  }

  Future<List<StoryGroup>> _loadGameplayIndex() async {
    try {
      final bytes = await store.fetchRemote(gameplayIndexUri);
      final groups = _parseGameplayIndex(_wikiApiHtml(utf8.decode(bytes)));
      try {
        await store.writeCache(gameplayIndexUri, bytes);
      } catch (_) {}
      return groups;
    } catch (_) {
      final cached = await store.readCache(gameplayIndexUri);
      if (cached == null) return [];
      try {
        return _parseGameplayIndex(_wikiApiHtml(utf8.decode(cached)));
      } catch (_) {
        return [];
      }
    }
  }

  /// 目录来自 PRTS 的剧情索引表；播放器组件不关心它的来源。
  Future<List<StoryGroup>> loadIndex() async {
    final result = _parseMainIndex(await store.loadShared(indexUri));
    return [...result, ...await _loadGameplayIndex()];
  }

  Future<List<StoryGroup>> refreshIndex() async {
    final bytes = await store.fetchRemote(indexUri);
    final groups = _parseMainIndex(bytes);
    await store.writeCache(indexUri, bytes);
    return [...groups, ...await _loadGameplayIndex()];
  }

  Future<List<StoryGroup>> loadLocalIndex() async {
    final result = <StoryGroup>[];
    final main = await store.readCache(indexUri);
    if (main != null) {
      try {
        result.addAll(_parseMainIndex(main));
      } catch (_) {}
    }
    final gameplay = await store.readCache(gameplayIndexUri);
    if (gameplay != null) {
      try {
        result.addAll(_parseGameplayIndex(_wikiApiHtml(utf8.decode(gameplay))));
      } catch (_) {}
    }
    return result;
  }

  List<StoryGroup> _parseMainIndex(List<int> bytes) {
    final groups = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final result = <StoryGroup>[];
    for (final group in groups.values) {
      final entries = <StoryEntry>[];
      for (final story in (group['infoUnlockDatas'] as List? ?? const [])) {
        final path = story['storyTxt']?.toString() ?? '';
        // storyCanShow 只表示游戏内“剧情回顾”是否列出该条目：主线与干员密录在该处恒为 0。
        // 存档播放不依赖它，因此只按 storyTxt 是否可用过滤。
        if (path.isEmpty) continue;
        final label = [
          story['storyCode'],
          story['storyName'],
          story['avgTag'],
        ].where((s) => s != null && s.toString().isNotEmpty).join(' ');
        entries.add(
          StoryEntry(
            label,
            path,
            code: story['storyCode']?.toString() ?? '',
            name: story['storyName']?.toString() ?? '',
            tag: story['avgTag']?.toString() ?? '',
          ),
        );
      }
      if (entries.isNotEmpty) {
        result.add(
          StoryGroup(
            group['name']?.toString() ?? '${group['id']}',
            entries,
            id: group['id']?.toString() ?? '',
            entryType: group['entryType']?.toString() ?? 'NONE',
          ),
        );
      }
    }
    return result;
  }

  Future<(MediaCatalog, Set<Uri>, List<String>)> _scanDependencies(
    StoryScript script,
    MediaCatalog catalog, {
    required bool refreshOnMissing,
  }) async {
    final warnings = <String>[];
    var missingMapping = false;
    final assets = catalog.dependencies(
      script,
      warnings,
      onMissingMapping: () => missingMapping = true,
    );
    if (!refreshOnMissing || !missingMapping) {
      return (catalog, assets, warnings);
    }

    final MediaCatalog refreshed;
    try {
      refreshed = _cacheCatalog = await MediaCatalog.refresh(store);
    } on CacheCancelled {
      rethrow;
    } on http.RequestAbortedException {
      rethrow;
    } on Exception {
      return (catalog, assets, warnings);
    }
    final refreshedWarnings = <String>[];
    final refreshedAssets = refreshed.dependencies(script, refreshedWarnings);
    return (refreshed, refreshedAssets, refreshedWarnings);
  }

  /// 剧本纯文本阅读模式的轻量准备：只读取共享资源映射表，不预载整幕音频、
  /// 视频与立绘，图片由阅读视图按视口懒加载；映射表离线缺失时回退空表以保正文可读。
  Future<PreparedStory> prepareForReader(StoryDocument document) async {
    final warnings = <String>[];
    MediaCatalog catalog;
    try {
      catalog = await _loadCacheCatalog();
    } catch (_) {
      catalog = MediaCatalog(
        variables: const {},
        characters: const {},
        backgroundPpu: const {},
      );
      warnings.add('未能读取资源映射表，部分内联图片或变量可能无法解析。');
    }
    return PreparedStory(document, catalog, store, warnings);
  }

  Future<PreparedStory> prepare(
    StoryDocument document, {
    void Function(int, int)? onProgress,
  }) async {
    final (catalog, assets, warnings) = await _scanDependencies(
      document.script,
      await MediaCatalog.load(store),
      refreshOnMissing: store.playbackScope == null,
    );
    warnings.addAll(await store.preload(assets, onProgress: onProgress));
    return PreparedStory(document, catalog, store, warnings);
  }
}

class PreparedStory {
  const PreparedStory(
    this.document,
    this.catalog,
    this.assets,
    this.warnings, {
    this.localBytes = const {},
    this.audioResolver,
  });
  final StoryDocument document;
  final MediaCatalog catalog;
  final AssetStore assets;
  final List<String> warnings;

  /// 本次播放专属的本地或内嵌素材字节，优先于 [AssetStore.peek] 读取，
  /// 避免草稿素材进入全局缓存。
  final Map<Uri, Uint8List> localBytes;

  /// 可选音频播放地址解析器，供播放器透传给 JustAudioOutput。
  final Future<Uri> Function(Uri uri)? audioResolver;
}

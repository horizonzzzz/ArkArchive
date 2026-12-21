import 'dart:collection';
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'story_index_format.dart';

/// 使用 `dart:io` 解压 GZip 压缩的索引分片。
Uint8List _decodeGzipBytes(Uint8List bytes) =>
    Uint8List.fromList(gzip.decode(bytes));

/// 检索引擎取消令牌，用于在防抖新查询到来时中断旧查询。
class StorySearchCancelToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }
}

/// 索引数据读取接口，适配 Flutter `rootBundle`、本地目录及内存测试。
abstract class StoryIndexReader {
  Future<Uint8List> readMetaCompressed();
  Future<Uint8List> readPostingBucketCompressed(int bucketId);
  Future<Uint8List> readChunkCompressed(int chunkId);
}

/// 结果排序方式。
enum StorySearchSort {
  relevance('按相关度'),
  storyOrder('按剧情顺序');

  const StorySearchSort(this.label);
  final String label;
}

/// 结构化全文查询条件。
class StorySearchQuery {
  const StorySearchQuery({
    this.rawQuery = '',
    this.groupTypes = const {},
    this.chapter,
    this.personId,
    this.speakerContains,
    this.lineTypes = const {},
    this.sort = StorySearchSort.relevance,
    this.maxStories = 50,
    this.maxHitsPerStory = 5,
    this.contextRadius = 1,
  });

  final String rawQuery;
  final Set<String> groupTypes;
  final String? chapter;
  final String? personId;
  final String? speakerContains;
  final Set<StoryLineType> lineTypes;
  final StorySearchSort sort;
  final int maxStories;
  final int maxHitsPerStory;
  final int contextRadius;

  StorySearchQuery copyWith({
    String? rawQuery,
    Set<String>? groupTypes,
    String? chapter,
    String? personId,
    String? speakerContains,
    Set<StoryLineType>? lineTypes,
    StorySearchSort? sort,
    int? maxStories,
    int? maxHitsPerStory,
    int? contextRadius,
  }) {
    return StorySearchQuery(
      rawQuery: rawQuery ?? this.rawQuery,
      groupTypes: groupTypes ?? this.groupTypes,
      chapter: chapter ?? this.chapter,
      personId: personId ?? this.personId,
      speakerContains: speakerContains ?? this.speakerContains,
      lineTypes: lineTypes ?? this.lineTypes,
      sort: sort ?? this.sort,
      maxStories: maxStories ?? this.maxStories,
      maxHitsPerStory: maxHitsPerStory ?? this.maxHitsPerStory,
      contextRadius: contextRadius ?? this.contextRadius,
    );
  }
}

/// 解析后的词项：必含词（短语或普通词）与排除词。
class ParsedTerms {
  const ParsedTerms({required this.includes, required this.excludes});
  final List<String> includes;
  final List<String> excludes;

  static ParsedTerms parse(String raw) {
    final includes = <String>[];
    final excludes = <String>[];
    final text = raw.trim();
    if (text.isEmpty) return const ParsedTerms(includes: [], excludes: []);

    var i = 0;
    while (i < text.length) {
      while (i < text.length && text[i].trim().isEmpty) {
        i++;
      }
      if (i >= text.length) break;
      var negate = false;
      if (text[i] == '-' &&
          i + 1 < text.length &&
          text[i + 1].trim().isNotEmpty) {
        negate = true;
        i++;
      }
      String term;
      if (text[i] == '"') {
        i++;
        final start = i;
        while (i < text.length && text[i] != '"') {
          i++;
        }
        term = text.substring(start, i);
        if (i < text.length && text[i] == '"') i++;
      } else {
        final start = i;
        while (i < text.length && text[i].trim().isNotEmpty) {
          i++;
        }
        term = text.substring(start, i);
      }
      final normalized = normalizeForSearch(term).trim();
      if (normalized.isEmpty) continue;
      if (negate) {
        excludes.add(normalized);
      } else {
        includes.add(normalized);
      }
    }
    return ParsedTerms(includes: includes, excludes: excludes);
  }
}

/// 单条命中结果（含可选上下文行）。
class StoryLineHit {
  const StoryLineHit({
    required this.lineIndex,
    required this.line,
    required this.rawSpeaker,
    required this.personId,
    required this.contextBefore,
    required this.contextAfter,
  });

  /// 该条文本在所属 `IndexedStoryBlock.lines` 中的下标，用于上下文抽屉精准定位。
  final int lineIndex;
  final IndexedLine line;
  final String rawSpeaker;
  final String? personId;
  final List<IndexedLine> contextBefore;
  final List<IndexedLine> contextAfter;
}

/// 单篇剧情的聚合命中结果。
class StorySearchGroup {
  const StorySearchGroup({
    required this.story,
    required this.totalHitsInStory,
    required this.hits,
    required this.score,
  });

  final IndexedStoryMeta story;
  final int totalHitsInStory;
  final List<StoryLineHit> hits;
  final double score;
}

/// 单次检索的诊断指标，用于基准分析与调优。
class SearchDiagnostics {
  const SearchDiagnostics({
    required this.elapsedMicros,
    required this.bucketsLoaded,
    required this.candidateStories,
    required this.chunksDecompressed,
    required this.matchedStories,
    required this.matchedLines,
    this.notice,
  });

  final int elapsedMicros;
  final int bucketsLoaded;
  final int candidateStories;
  final int chunksDecompressed;
  final int matchedStories;
  final int matchedLines;
  final String? notice;
}

class StorySearchResult {
  const StorySearchResult({
    required this.groups,
    required this.terms,
    required this.hasMore,
    required this.diagnostics,
    this.cancelled = false,
  });

  final List<StorySearchGroup> groups;
  final ParsedTerms terms;
  final bool hasMore;
  final SearchDiagnostics diagnostics;
  final bool cancelled;
}

/// 纯 Dart 全量剧情检索引擎（支持跨平台按需分片加载与 LRU 缓存）。
class StorySearchEngine {
  StorySearchEngine._(
    this.reader,
    this.meta,
    this._maxCachedChunks,
    this._maxCachedBuckets,
  );

  final StoryIndexReader reader;
  final StoryIndexMeta meta;
  final int _maxCachedChunks;
  final int _maxCachedBuckets;

  final LinkedHashMap<int, Map<String, List<int>>> _bucketCache =
      LinkedHashMap();
  final LinkedHashMap<int, Map<int, IndexedStoryBlock>> _chunkCache =
      LinkedHashMap();

  static Future<StorySearchEngine> open(
    StoryIndexReader reader, {
    int maxCachedChunks = 24,
    int maxCachedBuckets = 16,
  }) async {
    final compressed = await reader.readMetaCompressed();
    final jsonBytes = _decodeGzipBytes(compressed);
    final decoded = jsonDecode(utf8.decode(jsonBytes)) as Map<String, dynamic>;
    final meta = StoryIndexMeta.fromJson(decoded);
    return StorySearchEngine._(
      reader,
      meta,
      maxCachedChunks,
      maxCachedBuckets,
    );
  }

  void clearCaches() {
    _bucketCache.clear();
    _chunkCache.clear();
  }

  String speakerNameOf(int speakerId) {
    if (speakerId < 0 || speakerId >= meta.speakers.length) return '';
    return meta.speakers[speakerId].rawName;
  }

  Future<Map<String, List<int>>> _loadBucket(int bucketId) async {
    final cached = _bucketCache.remove(bucketId);
    if (cached != null) {
      _bucketCache[bucketId] = cached;
      return cached;
    }
    final compressed = await reader.readPostingBucketCompressed(bucketId);
    final raw = _decodeGzipBytes(compressed);
    final parsed = decodePostingBucket(raw);
    _bucketCache[bucketId] = parsed;
    while (_bucketCache.length > _maxCachedBuckets) {
      _bucketCache.remove(_bucketCache.keys.first);
    }
    return parsed;
  }

  Future<Map<int, IndexedStoryBlock>> _loadChunk(int chunkId) async {
    final cached = _chunkCache.remove(chunkId);
    if (cached != null) {
      _chunkCache[chunkId] = cached;
      return cached;
    }
    final compressed = await reader.readChunkCompressed(chunkId);
    final raw = _decodeGzipBytes(compressed);
    final parsed = decodeStoryChunk(raw);
    _chunkCache[chunkId] = parsed;
    while (_chunkCache.length > _maxCachedChunks) {
      _chunkCache.remove(_chunkCache.keys.first);
    }
    return parsed;
  }

  /// 读取单篇剧情完整文本（用于上下文抽屉展开更多前后对话）。
  Future<IndexedStoryBlock?> loadStory(int storyId) async {
    if (storyId < 0 || storyId >= meta.stories.length) return null;
    final chunk = await _loadChunk(meta.stories[storyId].chunkId);
    return chunk[storyId];
  }

  Future<StorySearchResult> search(
    StorySearchQuery query, {
    StorySearchCancelToken? cancelToken,
  }) async {
    final watch = Stopwatch()..start();
    final terms = ParsedTerms.parse(query.rawQuery);

    StorySearchResult cancelledResult({
      int bucketsLoaded = 0,
      int candidateStories = 0,
      int chunksDecompressed = 0,
    }) {
      watch.stop();
      return StorySearchResult(
        groups: const [],
        terms: terms,
        hasMore: false,
        cancelled: true,
        diagnostics: SearchDiagnostics(
          elapsedMicros: watch.elapsedMicroseconds,
          bucketsLoaded: bucketsLoaded,
          candidateStories: candidateStories,
          chunksDecompressed: chunksDecompressed,
          matchedStories: 0,
          matchedLines: 0,
        ),
      );
    }

    if (cancelToken?.isCancelled ?? false) {
      return cancelledResult();
    }
    final hasFilter =
        query.groupTypes.isNotEmpty ||
        (query.chapter != null && query.chapter!.trim().isNotEmpty) ||
        (query.personId != null && query.personId!.isNotEmpty) ||
        (query.speakerContains != null &&
            query.speakerContains!.trim().isNotEmpty);

    if (terms.includes.isEmpty && !hasFilter) {
      watch.stop();
      return StorySearchResult(
        groups: const [],
        terms: terms,
        hasMore: false,
        diagnostics: SearchDiagnostics(
          elapsedMicros: watch.elapsedMicroseconds,
          bucketsLoaded: 0,
          candidateStories: 0,
          chunksDecompressed: 0,
          matchedStories: 0,
          matchedLines: 0,
        ),
      );
    }

    // 1. 提取倒排 token；若存在纯单字关键词且没有任何范围筛选，给出明确提示。
    final queryTokens = <String>{};
    for (final term in terms.includes) {
      queryTokens.addAll(tokenizeForIndex(term));
    }
    if (terms.includes.isNotEmpty && queryTokens.isEmpty && !hasFilter) {
      watch.stop();
      return StorySearchResult(
        groups: const [],
        terms: terms,
        hasMore: false,
        diagnostics: SearchDiagnostics(
          elapsedMicros: watch.elapsedMicroseconds,
          bucketsLoaded: 0,
          candidateStories: 0,
          chunksDecompressed: 0,
          matchedStories: 0,
          matchedLines: 0,
          notice: '请输入至少 2 个汉字或英文词，或先选择分类/说话人后再检索单字。',
        ),
      );
    }

    // 2. 通过倒排桶求候选 storyId 交集。
    List<int>? candidates;
    var bucketsLoaded = 0;
    if (queryTokens.isNotEmpty) {
      final bucketTokens = <int, List<String>>{};
      for (final token in queryTokens) {
        final bucketId = postingBucketOf(token, meta.bucketCount);
        bucketTokens.putIfAbsent(bucketId, () => []).add(token);
      }
      final postingLists = <List<int>>[];
      for (final entry in bucketTokens.entries) {
        if (cancelToken?.isCancelled ?? false) {
          return cancelledResult(bucketsLoaded: bucketsLoaded);
        }
        final wasCached = _bucketCache.containsKey(entry.key);
        final bucket = await _loadBucket(entry.key);
        if (!wasCached) bucketsLoaded++;
        if (cancelToken?.isCancelled ?? false) {
          return cancelledResult(bucketsLoaded: bucketsLoaded);
        }
        for (final token in entry.value) {
          final list = bucket[token];
          if (list == null || list.isEmpty) {
            watch.stop();
            return StorySearchResult(
              groups: const [],
              terms: terms,
              hasMore: false,
              diagnostics: SearchDiagnostics(
                elapsedMicros: watch.elapsedMicroseconds,
                bucketsLoaded: bucketsLoaded,
                candidateStories: 0,
                chunksDecompressed: 0,
                matchedStories: 0,
                matchedLines: 0,
              ),
            );
          }
          postingLists.add(list);
        }
      }
      postingLists.sort((a, b) => a.length.compareTo(b.length));
      candidates = postingLists.first;
      for (var i = 1; i < postingLists.length; i++) {
        candidates = _intersectSorted(candidates!, postingLists[i]);
        if (candidates.isEmpty) break;
      }
    } else {
      candidates = [for (var i = 0; i < meta.stories.length; i++) i];
    }

    // 2.5 若指定了 personId 且元数据包含人物出场倒排表，直接前置求交剪枝。
    if (query.personId != null && query.personId!.isNotEmpty) {
      final personList = meta.personStories[query.personId!];
      if (personList == null || personList.isEmpty) {
        watch.stop();
        return StorySearchResult(
          groups: const [],
          terms: terms,
          hasMore: false,
          diagnostics: SearchDiagnostics(
            elapsedMicros: watch.elapsedMicroseconds,
            bucketsLoaded: bucketsLoaded,
            candidateStories: 0,
            chunksDecompressed: 0,
            matchedStories: 0,
            matchedLines: 0,
          ),
        );
      }
      candidates = _intersectSorted(candidates!, personList);
    }

    // 3. 元数据级前置过滤（分类、章节）。
    final normalizedChapter = query.chapter == null
        ? null
        : normalizeForSearch(query.chapter!).trim();
    final filteredCandidates = <int>[];
    for (final storyId in candidates!) {
      final story = meta.stories[storyId];
      if (query.groupTypes.isNotEmpty &&
          !query.groupTypes.contains(story.groupType)) {
        continue;
      }
      if (normalizedChapter != null &&
          normalizedChapter.isNotEmpty &&
          !normalizeForSearch(story.chapter).contains(normalizedChapter)) {
        continue;
      }
      filteredCandidates.add(storyId);
    }

    if (filteredCandidates.isEmpty) {
      watch.stop();
      return StorySearchResult(
        groups: const [],
        terms: terms,
        hasMore: false,
        diagnostics: SearchDiagnostics(
          elapsedMicros: watch.elapsedMicroseconds,
          bucketsLoaded: bucketsLoaded,
          candidateStories: 0,
          chunksDecompressed: 0,
          matchedStories: 0,
          matchedLines: 0,
        ),
      );
    }

    // 4. 预先算出允许的 speakerId 集合，避免在热循环中反复做字符串匹配。
    Set<int>? allowedSpeakers;
    final speakerFilter = query.speakerContains == null
        ? null
        : normalizeForSearch(query.speakerContains!).trim();
    if ((query.personId != null && query.personId!.isNotEmpty) ||
        (speakerFilter != null && speakerFilter.isNotEmpty)) {
      allowedSpeakers = <int>{};
      for (final speaker in meta.speakers) {
        if (query.personId != null &&
            query.personId!.isNotEmpty &&
            speaker.personId != query.personId) {
          continue;
        }
        if (speakerFilter != null &&
            speakerFilter.isNotEmpty &&
            !normalizeForSearch(speaker.rawName).contains(speakerFilter)) {
          continue;
        }
        allowedSpeakers.add(speaker.id);
      }
      if (allowedSpeakers.isEmpty) {
        watch.stop();
        return StorySearchResult(
          groups: const [],
          terms: terms,
          hasMore: false,
          diagnostics: SearchDiagnostics(
            elapsedMicros: watch.elapsedMicroseconds,
            bucketsLoaded: bucketsLoaded,
            candidateStories: filteredCandidates.length,
            chunksDecompressed: 0,
            matchedStories: 0,
            matchedLines: 0,
          ),
        );
      }
    }

    // 5. 按 chunk 分组解压并做精确子串验证。
    final byChunk = <int, List<int>>{};
    for (final storyId in filteredCandidates) {
      final chunkId = meta.stories[storyId].chunkId;
      byChunk.putIfAbsent(chunkId, () => []).add(storyId);
    }

    var chunksDecompressed = 0;
    var totalMatchedStories = 0;
    var totalMatchedLines = 0;
    final groups = <StorySearchGroup>[];

    var chunksProcessed = 0;
    for (final entry in byChunk.entries) {
      if (cancelToken?.isCancelled ?? false) {
        return cancelledResult(
          bucketsLoaded: bucketsLoaded,
          candidateStories: filteredCandidates.length,
          chunksDecompressed: chunksDecompressed,
        );
      }
      final wasCached = _chunkCache.containsKey(entry.key);
      final chunk = await _loadChunk(entry.key);
      if (!wasCached) chunksDecompressed++;
      chunksProcessed++;
      if (cancelToken?.isCancelled ?? false) {
        return cancelledResult(
          bucketsLoaded: bucketsLoaded,
          candidateStories: filteredCandidates.length,
          chunksDecompressed: chunksDecompressed,
        );
      }
      for (final storyId in entry.value) {
        final block = chunk[storyId];
        if (block == null) continue;
        final lines = block.lines;
        final hits = <StoryLineHit>[];
        var storyHitCount = 0;

        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          if (query.lineTypes.isNotEmpty &&
              !query.lineTypes.contains(line.type)) {
            continue;
          }
          if (allowedSpeakers != null &&
              !allowedSpeakers.contains(line.speakerId)) {
            continue;
          }
          final normalizedText = normalizeForSearch(line.text);
          var matched = true;
          for (final inc in terms.includes) {
            if (!normalizedText.contains(inc)) {
              matched = false;
              break;
            }
          }
          if (!matched) continue;
          for (final exc in terms.excludes) {
            if (normalizedText.contains(exc)) {
              matched = false;
              break;
            }
          }
          if (!matched) continue;

          storyHitCount++;
          if (hits.length < query.maxHitsPerStory) {
            final speaker = line.speakerId >= 0
                ? meta.speakers[line.speakerId]
                : null;
            final beforeStart = (i - query.contextRadius).clamp(0, i);
            final afterEnd = (i + 1 + query.contextRadius).clamp(
              i + 1,
              lines.length,
            );
            hits.add(
              StoryLineHit(
                lineIndex: i,
                line: line,
                rawSpeaker: speaker?.rawName ?? '',
                personId: speaker?.personId,
                contextBefore: lines.sublist(beforeStart, i),
                contextAfter: lines.sublist(i + 1, afterEnd),
              ),
            );
          }
        }

        if (storyHitCount > 0) {
          totalMatchedStories++;
          totalMatchedLines += storyHitCount;
          final storyMeta = meta.stories[storyId];
          final density = storyMeta.lineCount > 0
              ? storyHitCount / storyMeta.lineCount
              : 0.0;
          final score = storyHitCount.toDouble() + density * 5.0;
          groups.add(
            StorySearchGroup(
              story: storyMeta,
              totalHitsInStory: storyHitCount,
              hits: hits,
              score: score,
            ),
          );
        }
      }
      // 每处理 4 个分片让出一次事件循环，避免大批量解压与匹配卡住界面，同时让取消信号及时生效。
      if (chunksProcessed % 4 == 0) {
        await Future<void>.delayed(Duration.zero);
        if (cancelToken?.isCancelled ?? false) {
          return cancelledResult(
            bucketsLoaded: bucketsLoaded,
            candidateStories: filteredCandidates.length,
            chunksDecompressed: chunksDecompressed,
          );
        }
      }
    }

    if (query.sort == StorySearchSort.relevance) {
      groups.sort((a, b) {
        final scoreCmp = b.score.compareTo(a.score);
        if (scoreCmp != 0) return scoreCmp;
        return a.story.storyId.compareTo(b.story.storyId);
      });
    } else {
      groups.sort((a, b) => a.story.storyId.compareTo(b.story.storyId));
    }

    final hasMore = query.maxStories > 0 && groups.length > query.maxStories;
    final capped = hasMore ? groups.sublist(0, query.maxStories) : groups;

    watch.stop();
    return StorySearchResult(
      groups: capped,
      terms: terms,
      hasMore: hasMore,
      diagnostics: SearchDiagnostics(
        elapsedMicros: watch.elapsedMicroseconds,
        bucketsLoaded: bucketsLoaded,
        candidateStories: filteredCandidates.length,
        chunksDecompressed: chunksDecompressed,
        matchedStories: totalMatchedStories,
        matchedLines: totalMatchedLines,
      ),
    );
  }
}

List<int> _intersectSorted(List<int> a, List<int> b) {
  final result = <int>[];
  var i = 0;
  var j = 0;
  while (i < a.length && j < b.length) {
    final va = a[i];
    final vb = b[j];
    if (va == vb) {
      result.add(va);
      i++;
      j++;
    } else if (va < vb) {
      i++;
    } else {
      j++;
    }
  }
  return result;
}

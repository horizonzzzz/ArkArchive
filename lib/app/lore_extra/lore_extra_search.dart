import 'dart:math' as math;

import 'package:flutter/services.dart' show AssetBundle, rootBundle;

import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';

/// 扩展档案查询参数。
class LoreExtraSearchQuery {
  const LoreExtraSearchQuery({
    this.rawQuery = '',
    this.sourceTypes = const <LoreExtraSourceType>{},
    this.personId,
    this.formId,
    this.topicId,
    this.subType,
    this.limit = 40,
  });

  final String rawQuery;

  /// 为空表示检索全部扩展来源（模组、语音、时装、集成战略）。
  final Set<LoreExtraSourceType> sourceTypes;
  final String? personId;
  final String? formId;
  final String? topicId;
  final String? subType;
  final int limit;
}

class LoreExtraHit {
  const LoreExtraHit({
    required this.doc,
    required this.excerpt,
    required this.matchedTerms,
    required this.score,
  });

  final LoreExtraDoc doc;
  final String excerpt;
  final List<String> matchedTerms;
  final int score;
}

class LoreExtraSearchResult {
  const LoreExtraSearchResult({
    required this.hits,
    required this.totalMatches,
    required this.terms,
    this.hasMore = false,
  });

  final List<LoreExtraHit> hits;
  final int totalMatches;
  final List<String> terms;
  final bool hasMore;
}

class _ParsedExtraQuery {
  const _ParsedExtraQuery({
    required this.includeTerms,
    required this.excludeTerms,
    required this.indexTokens,
  });

  final List<String> includeTerms;
  final List<String> excludeTerms;
  final List<String> indexTokens;
}

/// 扩展档案离线倒排检索引擎（覆盖模组、语音、时装与集成战略）。
class LoreExtraSearchEngine {
  LoreExtraSearchEngine(this.index);

  final LoreExtraSearchIndex index;

  int get docCount => index.docs.length;

  static Future<LoreExtraSearchEngine> open({
    AssetBundle? bundle,
    String assetPath = 'assets/lore_extra/search_index.bin.gz',
  }) async {
    final data = await (bundle ?? rootBundle).load(assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    return LoreExtraSearchEngine(LoreExtraSearchIndex.decodeCompressed(bytes));
  }

  static _ParsedExtraQuery _parseQuery(String raw) {
    final include = <String>[];
    final exclude = <String>[];
    final normalized = normalizeForSearch(raw).trim();
    final pattern = RegExp(r'(-?)"([^"]+)"|(\S+)');
    for (final m in pattern.allMatches(normalized)) {
      if (m.group(2) != null) {
        final phrase = m.group(2)!.trim();
        if (phrase.isEmpty) continue;
        if (m.group(1) == '-') {
          exclude.add(phrase);
        } else {
          include.add(phrase);
        }
      } else {
        final token = (m.group(3) ?? '').trim();
        if (token.isEmpty) continue;
        if (token.startsWith('-') && token.length > 1) {
          exclude.add(token.substring(1));
        } else {
          include.add(token);
        }
      }
    }
    final tokens = <String>{};
    for (final term in include) {
      tokens.addAll(tokenizeForIndex(term));
    }
    return _ParsedExtraQuery(
      includeTerms: include,
      excludeTerms: exclude,
      indexTokens: tokens.toList(growable: false),
    );
  }

  static List<int> _intersectSorted(List<int> a, List<int> b) {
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

  LoreExtraSearchResult search(LoreExtraSearchQuery query) {
    final parsed = _parseQuery(query.rawQuery);
    final personId = query.personId?.trim() ?? '';
    final formId = query.formId?.trim() ?? '';
    final topicId = query.topicId?.trim() ?? '';
    final subType = query.subType?.trim() ?? '';

    if (parsed.includeTerms.isEmpty &&
        personId.isEmpty &&
        formId.isEmpty &&
        topicId.isEmpty &&
        query.sourceTypes.isEmpty) {
      return const LoreExtraSearchResult(
        hits: <LoreExtraHit>[],
        totalMatches: 0,
        terms: <String>[],
      );
    }

    List<int>? candidates;
    if (personId.isNotEmpty) {
      candidates = index.personDocs[personId] ?? const <int>[];
      if (candidates.isEmpty) {
        return LoreExtraSearchResult(
          hits: const <LoreExtraHit>[],
          totalMatches: 0,
          terms: parsed.includeTerms,
        );
      }
    }

    if (parsed.indexTokens.isNotEmpty) {
      final lists = <List<int>>[];
      for (final token in parsed.indexTokens) {
        final list = index.postings[token];
        if (list == null || list.isEmpty) {
          return LoreExtraSearchResult(
            hits: const <LoreExtraHit>[],
            totalMatches: 0,
            terms: parsed.includeTerms,
          );
        }
        lists.add(list);
      }
      lists.sort((a, b) => a.length.compareTo(b.length));
      var current = lists.first;
      for (var i = 1; i < lists.length; i++) {
        current = _intersectSorted(current, lists[i]);
        if (current.isEmpty) {
          return LoreExtraSearchResult(
            hits: const <LoreExtraHit>[],
            totalMatches: 0,
            terms: parsed.includeTerms,
          );
        }
      }
      candidates = candidates == null
          ? current
          : _intersectSorted(candidates, current);
    }

    final Iterable<int> docIds =
        candidates ?? Iterable<int>.generate(index.docs.length);

    final matched = <LoreExtraHit>[];
    for (final docId in docIds) {
      if (docId < 0 || docId >= index.docs.length) continue;
      final doc = index.docs[docId];
      if (query.sourceTypes.isNotEmpty &&
          !query.sourceTypes.contains(doc.source)) {
        continue;
      }
      if (personId.isNotEmpty && !doc.matchesPerson(personId)) continue;
      if (formId.isNotEmpty && doc.formId != formId) continue;
      if (topicId.isNotEmpty && doc.topicId != topicId) continue;
      if (subType.isNotEmpty && doc.subType != subType) continue;

      final normTitle = normalizeForSearch(
        '${doc.personName} ${doc.formName} ${doc.topicName} ${doc.title} ${doc.subtitle}',
      );
      final normText = normalizeForSearch(doc.text);
      final normAll = '$normTitle $normText';

      var excluded = false;
      for (final neg in parsed.excludeTerms) {
        if (normAll.contains(neg)) {
          excluded = true;
          break;
        }
      }
      if (excluded) continue;

      var allIncluded = true;
      var score = 1;
      for (final term in parsed.includeTerms) {
        final inTitle = normTitle.contains(term);
        final inText = normText.contains(term);
        if (!inTitle && !inText) {
          allIncluded = false;
          break;
        }
        if (inTitle) score += 6;
        if (inText) score += 2;
      }
      if (!allIncluded) continue;

      matched.add(
        LoreExtraHit(
          doc: doc,
          excerpt: _buildExcerpt(doc.text, parsed.includeTerms),
          matchedTerms: parsed.includeTerms,
          score: score,
        ),
      );
    }

    matched.sort((a, b) {
      final s = b.score.compareTo(a.score);
      if (s != 0) return s;
      return a.doc.docId.compareTo(b.doc.docId);
    });

    final total = matched.length;
    final limit = query.limit;
    final hasMore = limit > 0 && total > limit;
    final page = limit > 0 ? matched.take(limit).toList() : matched;
    return LoreExtraSearchResult(
      hits: page,
      totalMatches: total,
      terms: parsed.includeTerms,
      hasMore: hasMore,
    );
  }

  static String _buildExcerpt(String text, List<String> terms) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.length <= 160) return flat;
    final norm = normalizeForSearch(flat);
    var anchor = -1;
    for (final term in terms) {
      final idx = norm.indexOf(term);
      if (idx >= 0 && (anchor < 0 || idx < anchor)) {
        anchor = idx;
      }
    }
    if (anchor < 0) return '${flat.substring(0, 160)}…';
    final start = math.max(0, anchor - 40);
    final end = math.min(flat.length, start + 160);
    final prefix = start > 0 ? '…' : '';
    final suffix = end < flat.length ? '…' : '';
    return '$prefix${flat.substring(start, end)}$suffix';
  }
}

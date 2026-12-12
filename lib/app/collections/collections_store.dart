import 'package:flutter/foundation.dart';

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';

import 'collections_model.dart';

/// 个人收藏与台词摘录本的持久化仓库与可观察状态容器。
class CollectionsStore extends ChangeNotifier {
  CollectionsStore(this._store, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final AssetStore _store;
  final DateTime Function() _clock;
  UserCollections _snapshot = UserCollections.empty;
  UserCollections _persistedSnapshot = UserCollections.empty;
  int _writeEpoch = 0;
  Future<void> _pendingWrite = Future.value();

  UserCollections get snapshot => _snapshot;

  List<FavoriteChapter> get chapters => _snapshot.chapters;
  List<FavoriteCharacter> get characters => _snapshot.characters;
  List<QuoteBookmark> get quotes => _snapshot.quotes;

  bool isChapterFavorited(StoryGroup group) =>
      _snapshot.isChapterFavorited(FavoriteChapter.stableKeyOf(group));

  bool isChapterKeyFavorited(String groupId) =>
      _snapshot.isChapterFavorited(groupId);

  bool isCharacterFavorited(String characterId) =>
      _snapshot.isCharacterFavorited(characterId);

  /// 汇总所有摘录中使用过的标签（按频次降序、字典序兜底）。
  List<String> get allTags {
    final counts = <String, int>{};
    for (final quote in _snapshot.quotes) {
      for (final tag in quote.tags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    final list = counts.keys.toList()
      ..sort((a, b) {
        final diff = counts[b]!.compareTo(counts[a]!);
        return diff != 0 ? diff : a.compareTo(b);
      });
    return list;
  }

  /// 从本地持久记录加载收藏数据；损坏或缺失时安全回退为空集合。
  Future<void> load() async {
    try {
      final raw = await _store.readLocalRecord(AssetStore.collectionsUri);
      if (raw == null || raw.isEmpty) {
        _snapshot = UserCollections.empty;
      } else {
        _snapshot = UserCollections.decodeBytes(raw);
      }
    } catch (_) {
      _snapshot = UserCollections.empty;
    }
    _persistedSnapshot = _snapshot;
    notifyListeners();
  }

  /// 整体替换收藏快照（供远程恢复调用）。
  Future<void> replaceAll(UserCollections next) => _commit(next);

  /// 切换章节收藏状态，返回切换后是否处于已收藏状态。
  Future<bool> toggleChapter(StoryGroup group) async {
    final key = FavoriteChapter.stableKeyOf(group);
    final existed = _snapshot.isChapterFavorited(key);
    final nextChapters = existed
        ? _snapshot.chapters.where((c) => c.groupId != key).toList()
        : [
            FavoriteChapter(
              groupId: key,
              groupName: group.name,
              entryType: group.entryType,
              addedAt: _clock().toUtc(),
            ),
            ..._snapshot.chapters,
          ];
    await _commit(
      UserCollections(
        chapters: List.unmodifiable(nextChapters),
        characters: _snapshot.characters,
        quotes: _snapshot.quotes,
      ),
    );
    return !existed;
  }

  /// 移除指定章节收藏键。
  Future<void> removeChapter(String groupId) async {
    final nextChapters = _snapshot.chapters
        .where((c) => c.groupId != groupId)
        .toList();
    if (nextChapters.length == _snapshot.chapters.length) return;
    await _commit(
      UserCollections(
        chapters: List.unmodifiable(nextChapters),
        characters: _snapshot.characters,
        quotes: _snapshot.quotes,
      ),
    );
  }

  /// 切换人物收藏状态，返回切换后是否处于已收藏状态。
  Future<bool> toggleCharacter(CharacterSummary person) async {
    final existed = _snapshot.isCharacterFavorited(person.id);
    final nextCharacters = existed
        ? _snapshot.characters.where((c) => c.characterId != person.id).toList()
        : [
            FavoriteCharacter(
              characterId: person.id,
              name: person.name,
              appellation: person.appellation,
              faction: person.faction,
              isOperator: person.isOperator,
              aliases: List.unmodifiable(person.aliases),
              addedAt: _clock().toUtc(),
            ),
            ..._snapshot.characters,
          ];
    await _commit(
      UserCollections(
        chapters: _snapshot.chapters,
        characters: List.unmodifiable(nextCharacters),
        quotes: _snapshot.quotes,
      ),
    );
    return !existed;
  }

  /// 按 ID 移除收藏人物（供档案变更后的无效条目清理）。
  Future<void> removeCharacter(String characterId) async {
    final nextCharacters = _snapshot.characters
        .where((c) => c.characterId != characterId)
        .toList();
    if (nextCharacters.length == _snapshot.characters.length) return;
    await _commit(
      UserCollections(
        chapters: _snapshot.chapters,
        characters: List.unmodifiable(nextCharacters),
        quotes: _snapshot.quotes,
      ),
    );
  }

  /// 新增或更新台词摘录。
  Future<QuoteBookmark> saveQuote({
    String? id,
    required String storyPath,
    required String chapterName,
    required String storyTitle,
    String? scriptHash,
    required List<QuoteLine> lines,
    String note = '',
    List<String> tags = const [],
  }) async {
    final now = _clock().toUtc();
    final cleanedTags = tags
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toSet()
        .toList();
    final existing = id == null
        ? null
        : _snapshot.quotes.where((q) => q.id == id).firstOrNull;
    final bookmark = QuoteBookmark(
      id: existing?.id ?? id ?? newQuoteBookmarkId(),
      storyPath: storyPath,
      chapterName: chapterName,
      storyTitle: storyTitle,
      scriptHash: scriptHash ?? existing?.scriptHash,
      lines: List.unmodifiable(lines.take(QuoteBookmark.maxLinesPerQuote)),
      note: note.trim(),
      tags: List.unmodifiable(cleanedTags),
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );
    final nextQuotes = [
      bookmark,
      for (final item in _snapshot.quotes)
        if (item.id != bookmark.id) item,
    ];
    await _commit(
      UserCollections(
        chapters: _snapshot.chapters,
        characters: _snapshot.characters,
        quotes: List.unmodifiable(nextQuotes),
      ),
    );
    return bookmark;
  }

  /// 删除指定 ID 的台词摘录。
  Future<void> deleteQuote(String id) async {
    final nextQuotes = _snapshot.quotes.where((q) => q.id != id).toList();
    if (nextQuotes.length == _snapshot.quotes.length) return;
    await _commit(
      UserCollections(
        chapters: _snapshot.chapters,
        characters: _snapshot.characters,
        quotes: List.unmodifiable(nextQuotes),
      ),
    );
  }

  Future<void> _commit(UserCollections next) {
    final epoch = ++_writeEpoch;
    _snapshot = next;
    notifyListeners();
    final bytes = next.encodeBytes();
    final write = _pendingWrite.catchError((Object _) {}).then((_) async {
      try {
        await _store.writeLocalRecord(AssetStore.collectionsUri, bytes);
        _persistedSnapshot = next;
      } catch (_) {
        // 仅当期间无更新的写入时回滚到最近一次成功落盘的快照，避免误覆盖后续提交。
        if (epoch == _writeEpoch) {
          _snapshot = _persistedSnapshot;
          notifyListeners();
        }
        rethrow;
      }
    });
    _pendingWrite = write;
    return write;
  }
}

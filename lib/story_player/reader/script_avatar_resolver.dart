import 'package:arknights_story_player/app/character/character_archive_data.dart';

/// 基于随包人物档案索引解析说话人头像地址。
///
/// 不依赖舞台在场立绘绑定，避免立绘未切换或多人同框时张冠李戴；
/// 未匹配到的路人或群体称呼返回 null，由界面以战术首字徽章占位。
class ScriptAvatarResolver {
  const ScriptAvatarResolver._(this._urlByKey);

  static const empty = ScriptAvatarResolver._({});

  final Map<String, String> _urlByKey;

  factory ScriptAvatarResolver.fromIndex(CharacterIndex index) {
    final primary = <String, String>{};
    final secondary = <String, ({String url, int weight})>{};

    String pickUrl(CharacterSummary person) =>
        person.thumbnailUrl.isNotEmpty ? person.thumbnailUrl : person.portraitUrl;

    void registerSecondary(String raw, String url, int weight) {
      final key = normalizeCharacterQuery(raw);
      if (key.isEmpty || primary.containsKey(key)) return;
      final existing = secondary[key];
      if (existing == null || weight > existing.weight) {
        secondary[key] = (url: url, weight: weight);
      }
    }

    for (final person in index.people) {
      final url = pickUrl(person);
      if (url.isEmpty) continue;
      final key = normalizeCharacterQuery(person.name);
      if (key.isNotEmpty && !primary.containsKey(key)) {
        primary[key] = url;
      }
    }

    for (final person in index.people) {
      final url = pickUrl(person);
      if (url.isEmpty) continue;
      final weight = person.lineCount * 10 + person.storyCount;
      for (final form in person.forms) {
        registerSecondary(form.name, url, weight);
      }
      for (final alias in person.aliases) {
        registerSecondary(alias, url, weight);
      }
    }

    return ScriptAvatarResolver._({
      for (final entry in secondary.entries) entry.key: entry.value.url,
      ...primary,
    });
  }

  /// 按说话人展示名查询头像 HTTPS 地址；匹配不到返回 null。
  String? avatarUrlFor(String speaker) {
    final key = normalizeCharacterQuery(speaker);
    if (key.isEmpty) return null;
    return _urlByKey[key];
  }
}

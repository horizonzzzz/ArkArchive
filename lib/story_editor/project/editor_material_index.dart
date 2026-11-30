import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

class EditorMaterialDetails {
  const EditorMaterialDetails({
    required this.label,
    required this.category,
    this.aliases = const [],
  });

  final String label;
  final String category;
  final List<String> aliases;
}

/// 展示与筛选元数据不改变写入剧本的规范资源键。
class EditorMaterialIndex {
  static const _scenes = <String, EditorMaterialDetails>{
    'bg_corridor': EditorMaterialDetails(
      label: '罗德岛走廊',
      category: '基地·室内',
      aliases: ['走廊', '罗德岛', 'corridor', 'rhodes island'],
    ),
    'bg_lungmen_n': EditorMaterialDetails(
      label: '龙门夜景街角',
      category: '城邦·街景',
      aliases: ['龙门', '夜景', '街角', 'lungmen', 'night street'],
    ),
  };

  static const _commonScenes = {'bg_corridor', 'bg_lungmen_n'};

  static const _commonCharacters = {'char_002_amiya', 'char_003_kalts'};
  static EditorMaterialDetails describe({
    required FieldType type,
    required String key,
    CharacterIndex? characters,
  }) {
    if (key.startsWith('local_')) {
      return EditorMaterialDetails(label: key, category: '本地上传');
    }
    if (type == FieldType.background || type == FieldType.cg) {
      return (type == FieldType.background
              ? _scenes[key.toLowerCase()]
              : null) ??
          EditorMaterialDetails(
            label: readableKey(key),
            category: '其他',
            aliases: [key],
          );
    }
    if (type == FieldType.character && characters != null) {
      final base = key.split(RegExp(r'[@#]')).first.toLowerCase();
      for (final person in characters.people) {
        final id = person.id.toLowerCase().replaceFirst('op:', '');
        if (base != id && !base.startsWith('${id}_')) continue;
        final marker = key.indexOf(RegExp(r'[@#]'));
        final variant = marker < 0 ? '' : key.substring(marker);
        final category = person.isOperator && person.faction == '罗德岛'
            ? '罗德岛'
            : person.kind == 'npc' || person.kind == 'enemy'
            ? 'NPC·敌人'
            : '其他';
        return EditorMaterialDetails(
          label: '${person.name}${variant.isEmpty ? '' : ' · $variant'}',
          category: category,
          aliases: [person.id, base, person.appellation, ...person.aliases],
        );
      }
      return EditorMaterialDetails(label: key, category: '其他', aliases: [key]);
    }
    return EditorMaterialDetails(label: key, category: '其他', aliases: [key]);
  }

  static List<String> categories(FieldType type) => switch (type) {
    FieldType.background ||
    FieldType.cg => const ['全部', '常用', '基地·室内', '城邦·街景', '荒野·废墟', '本地上传', '其他'],
    FieldType.character => const ['全部', '常用角色', '罗德岛', 'NPC·敌人', '本地上传', '其他'],
    FieldType.music ||
    FieldType.sound ||
    FieldType.fx => const ['全部', '本地上传', '其他'],
    _ => const ['全部', '其他'],
  };

  static bool inCategory({
    required FieldType type,
    required String key,
    required String category,
    CharacterIndex? characters,
  }) {
    if (category == '全部') return true;
    if (category == '常用') return _commonScenes.contains(key.toLowerCase());
    final details = describe(type: type, key: key, characters: characters);
    if (category == '常用角色') {
      return type == FieldType.character &&
          _commonCharacters.any((id) {
            final base = key.split(RegExp(r'[@#]')).first.toLowerCase();
            return base == id || base.startsWith('${id}_');
          });
    }
    return details.category == category;
  }

  static bool matches({
    required String query,
    required String key,
    required EditorMaterialDetails details,
  }) {
    final needle = query.trim().toLowerCase();
    return needle.isEmpty ||
        [
          key,
          details.label,
          ...details.aliases,
        ].join(' ').toLowerCase().contains(needle);
  }

  static String readableKey(String key) =>
      key.replaceAll(RegExp(r'([a-z])([A-Z])'), r'$1 $2').replaceAll('_', ' ');
}

import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('背景映射只改变展示名，中文别名和原始 key 都可搜索', () {
    const type = FieldType.background;
    const key = 'bg_corridor';
    final details = EditorMaterialIndex.describe(type: type, key: key);

    expect(details.label, '罗德岛走廊');
    expect(details.category, '基地·室内');
    expect(
      EditorMaterialIndex.matches(query: '走廊', key: key, details: details),
      isTrue,
    );
    expect(
      EditorMaterialIndex.matches(
        query: 'corridor',
        key: key,
        details: details,
      ),
      isTrue,
    );
    expect(
      EditorMaterialIndex.inCategory(type: type, key: key, category: '常用'),
      isTrue,
    );
  });

  test('未知键可读化但归入其他，分类不会猜测资源语义', () {
    const type = FieldType.background;
    const key = 'bg_unreviewed_scene';
    final details = EditorMaterialIndex.describe(type: type, key: key);

    expect(details.label, 'bg unreviewed scene');
    expect(details.category, '其他');
    final cg = EditorMaterialIndex.describe(type: FieldType.cg, key: key);
    expect(cg.label, 'bg unreviewed scene');
    expect(cg.category, '其他');
    expect(
      EditorMaterialIndex.inCategory(type: type, key: key, category: '基地·室内'),
      isFalse,
    );
  });

  test('人物档案映射保留差分后缀与规范 key', () {
    const type = FieldType.character;
    const key = 'char_002_amiya_1@alt';
    final characters = CharacterIndex.fromJson({
      'schema': 1,
      'coverage': <String, dynamic>{'complete': true},
      'version': 'test',
      'generatedAt': '',
      'people': [
        {
          'id': 'op:char_002_amiya',
          'name': '阿米娅',
          'kind': 'operator',
          'appellation': '阿米娅',
          'aliases': ['阿米娅'],
          'faction': '罗德岛',
          'class': '术师',
          'rarity': 6,
          'forms': [],
          'thumbnailUrl': '',
          'portraitUrl': '',
          'firstStory': '',
          'storyCount': 0,
          'lineCount': 0,
          'detailFile': 'op_char_002_amiya.json',
        },
      ],
      'stories': <String, dynamic>{},
    });
    final details = EditorMaterialIndex.describe(
      type: type,
      key: key,
      characters: characters,
    );

    expect(details.label, '阿米娅 · @alt');
    expect(details.category, '罗德岛');
    expect(
      EditorMaterialIndex.inCategory(
        type: type,
        key: 'char_002_amiya_1',
        category: '常用角色',
        characters: characters,
      ),
      isTrue,
    );
    expect(details.aliases, contains('char_002_amiya_1'));
  });

  test('本地素材独立分类', () {
    final details = EditorMaterialIndex.describe(
      type: FieldType.background,
      key: 'local_123',
    );
    expect(details.category, '本地上传');
    expect(
      EditorMaterialIndex.inCategory(
        type: FieldType.background,
        key: 'local_123',
        category: '本地上传',
      ),
      isTrue,
    );
  });
}

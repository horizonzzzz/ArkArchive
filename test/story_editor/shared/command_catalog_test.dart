import 'dart:convert';

import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final catalog = CommandCatalog.instance;

  group('CommandCatalog 生成', () {
    test('覆盖全部可编辑指令与原始 tag', () {
      for (final name in editorFields.keys) {
        final definition = catalog.command(name);
        expect(definition, isNotNull, reason: name);
        expect(definition!.support, CommandSupport.full, reason: name);
        expect(definition.isEditable, isTrue);
        expect(definition.playable, isTrue);
        expect(definition.exportable, isTrue);
      }
      for (final name in rawTagNames.keys) {
        expect(catalog.command(name), isNotNull, reason: name);
      }
      expect(catalog.command('showitem')!.support, CommandSupport.partial);
      expect(catalog.command('showitem')!.isEditable, isTrue);
      expect(catalog.command('interlude')!.support, CommandSupport.rawOnly);
      expect(catalog.command('interlude')!.isEditable, isFalse);
      expect(catalog.command('interlude')!.playable, isFalse);
      expect(catalog.command('not_a_real_tag'), isNull);
      expect(CommandCatalog.unknownCommandNote, contains('仅保留原文'));
    });

    test('区分检查器初值与运行默认值并提供参数约束', () {
      final delay = catalog.command('delay')!;
      final time = delay.arguments.firstWhere((arg) => arg.key == 'time');
      expect(time.runtimeDefault, '0');
      expect(time.omittedBehavior, contains('不等待'));
      expect(time.unit, '秒');
      expect(time.omittedBehavior, contains('秒'));

      void expectArgDefault(
        String commandName,
        String key,
        String runtimeDefault, {
        String? noteContains,
      }) {
        final definition = catalog.command(commandName)!;
        final arg = definition.arguments.firstWhere((item) => item.key == key);
        expect(arg.runtimeDefault, runtimeDefault, reason: '$commandName.$key');
        if (noteContains != null) {
          expect(arg.runtimeNote, contains(noteContains));
        }
      }

      expectArgDefault('playmusic', 'crossfade', '0.4');
      expectArgDefault('backgroundtween', 'duration', '0');
      expectArgDefault('imagetween', 'duration', '0');
      expectArgDefault('focusout', 'duration', '0', noteContains: '省略为 0');
      expect(
        catalog
            .command('focusout')!
            .arguments
            .any((arg) => arg.key == 'fadetime'),
        isFalse,
      );
      expectArgDefault('cameraeffect', 'keep', 'false', noteContains: '默认 false');

      final playsound = catalog.command('playsound')!;
      final volume = playsound.arguments.firstWhere(
        (arg) => arg.key == 'volume',
      );
      expect(volume.runtimeDefault, '1');
      expect(volume.unit, '0–1');
      expect(volume.omittedBehavior, '省略时运行默认 1（0–1）');

      final stopMusic = catalog.command('stopmusic')!;
      final fadetime = stopMusic.arguments.firstWhere(
        (arg) => arg.key == 'fadetime',
      );
      expect(fadetime.runtimeDefault, '0');
      expect(fadetime.runtimeNote, contains('淡出'));

      final blocker = catalog.command('blocker')!;
      final a = blocker.arguments.firstWhere((arg) => arg.key == 'a');
      expect(a.runtimeDefault, '1');
      expect(a.runtimeNote, contains('保持 1'));
      final block = blocker.arguments.firstWhere((arg) => arg.key == 'block');
      expect(block.runtimeDefault, 'false');

      final charslot = catalog.command('charslot')!;
      final isblock = charslot.arguments.firstWhere(
        (arg) => arg.key == 'isblock',
      );
      expect(isblock.runtimeDefault, 'false');
      expect(isblock.runtimeNote, contains('false'));
      expect(isblock.runtimeNote, contains('block'));
      expect(charslot.runtimeSummary, contains('isblock 省略时按 false'));
      expect(charslot.runtimeSummary, contains('省略 slot'));
      expect(charslot.runtimeSummary, contains('char_empty'));
      expect(charslot.runtimeSummary, isNot(contains('回退到 block')));

      final background = catalog.command('background')!;
      final image = background.arguments.firstWhere(
        (arg) => arg.key == 'image',
      );
      expect(image.assetType, FieldType.background);

      final charslotName = charslot.arguments.firstWhere(
        (arg) => arg.key == 'name',
      );
      expect(charslotName.runtimeNote, contains('char_002_amiya_1'));
      expect(charslotName.runtimeNote, contains('local_*'));
      expect(charslotName.runtimeNote, contains('不要填写中文角色名'));
      final example = charslot.examples.single;
      expect(example, contains('name="char_002_amiya_1"'));
      expect(example, isNot(contains('阿米娅')));
      expect(background.inheritsState, contains('background'));
    });

    test('对白清除与状态继承语义', () {
      final dialog = catalog.command('dialog')!;
      expect(dialog.clearsDialogue, isTrue);
      expect(dialog.arguments, isEmpty);
      expect(catalog.command('dialogue')!.clearsDialogue, isFalse);
      expect(catalog.command('background')!.inheritsState, isNotEmpty);
      expect(catalog.command('playmusic')!.inheritsState, isNotEmpty);
      expect(
        catalog.command('cameraeffect')!.inheritsState,
        contains('cameraEffect'),
      );
    });

    test('query 支持关键词、分类、指定指令与示例开关', () {
      final byKeyword = catalog.query(keyword: '淡出');
      expect(byKeyword.commands, isNotEmpty);
      expect(byKeyword.recipes, isNotEmpty);

      final byCategory = catalog.query(category: '音频');
      expect(byCategory.commands, isNotEmpty);
      expect(
        byCategory.commands.every((command) => command.category == '音频'),
        isTrue,
      );

      final single = catalog.query(
        commandName: 'delay',
        includeExamples: false,
      );
      expect(single.commands.single.name, 'delay');
      expect(single.commands.single.examples, isEmpty);
      expect(single.recipes, isEmpty);

      final withExamples = catalog.query(commandName: 'delay');
      expect(withExamples.commands.single.examples, isNotEmpty);

      final unknown = catalog.query(commandName: 'mystery_tag');
      expect(unknown.commands, isEmpty);
      expect(unknown.unknownCommands, ['mystery_tag']);
    });

    test('无过滤与模糊查询默认返回紧凑索引，精确指定指令或显式关闭时返回完整定义', () {
      final compact = catalog.query();
      expect(compact.compact, isTrue);
      expect(compact.note, contains('紧凑索引'));
      expect(compact.note, contains(CommandCatalog.unknownCommandNote));
      final compactJson = compact.toJson();
      final full = catalog.query(compact: false);
      expect(full.compact, isFalse);
      final fullJson = full.toJson();

      final compactBytes = utf8.encode(jsonEncode(compactJson)).length;
      final fullBytes = utf8.encode(jsonEncode(fullJson)).length;
      expect(compactBytes, lessThan(15 * 1024));
      expect(compactBytes * 2, lessThan(fullBytes));

      final compactCommands = (compactJson['commands'] as List)
          .cast<Map<String, Object?>>();
      expect(compactCommands.length, (fullJson['commands'] as List).length);
      final background = compactCommands.firstWhere(
        (command) => command['name'] == 'background',
      );
      expect(
        background.keys.toSet(),
        {'name', 'title', 'category', 'description', 'support', 'args'},
      );
      expect(
        background['args'],
        containsAll(['image', 'fadetime', 'block']),
      );
      final compactRecipes = (compactJson['recipes'] as List)
          .cast<Map<String, Object?>>();
      expect(compactRecipes, isNotEmpty);
      expect(compactRecipes.first.keys.toSet(), {'id', 'title'});

      final fullCommands = (fullJson['commands'] as List)
          .cast<Map<String, Object?>>();
      final fullBackground = fullCommands.firstWhere(
        (command) => command['name'] == 'background',
      );
      expect(fullBackground['arguments'], isA<List>());
      final firstArg = (fullBackground['arguments'] as List).first as Map;
      expect(firstArg, contains('key'));
      // 完整定义应省略 null 与空串/空集合等冗余字段以压缩上下文体积。
      expect(firstArg.containsKey('min'), isFalse);
      expect(firstArg.containsKey('excludes'), isFalse);
      expect(fullBackground.containsKey('pinyin'), isFalse);
      expect(fullBackground['examples'], isA<List>());

      final byCommand = catalog.query(commandName: 'background');
      expect(byCommand.compact, isFalse);
      final byCommandJson = byCommand.toJson();
      expect(
        ((byCommandJson['commands'] as List).single as Map)['examples'],
        isA<List>(),
      );
      // keyword 与 category 模糊检索默认返回紧凑索引，大幅缩减单次响应体积。
      final byKeyword = catalog.query(keyword: '淡出');
      expect(byKeyword.compact, isTrue);
      final byCategory = catalog.query(category: '画面');
      expect(byCategory.compact, isTrue);
      final byCategoryBytes = utf8.encode(jsonEncode(byCategory.toJson())).length;
      expect(byCategoryBytes, lessThan(8 * 1024));
    });

    test('批量 commandNames 查询支持混合已知与未知指令并合并 commandName', () {
      final result = catalog.query(
        commandName: 'background',
        commandNames: ['BACKGROUND', 'charslot', 'unknown_cmd', 'charslot'],
      );
      expect(result.compact, isFalse);
      expect(result.recipes, isEmpty);
      expect(
        result.commands.map((command) => command.name).toList(),
        ['background', 'charslot'],
      );
      expect(result.unknownCommands, ['unknown_cmd']);
      expect(result.commands.first.examples, isNotEmpty);
      final json = result.toJson();
      final jsonCommands = (json['commands'] as List).cast<Map<String, Object?>>();
      expect(jsonCommands.first['arguments'], isA<List>());
      expect(json['unknownCommands'], ['unknown_cmd']);
    });

    test('background 与 image 明确说明 screenadapt="coverall" 用法并更新示例', () {
      final background = catalog.command('background')!;
      expect(background.runtimeSummary, contains('screenadapt="coverall"'));
      expect(background.runtimeSummary, contains('16:9'));
      final screenadapt = background.arguments.firstWhere(
        (arg) => arg.key == 'screenadapt',
      );
      expect(screenadapt.runtimeNote, contains('coverall'));
      expect(screenadapt.runtimeNote, contains('黑边'));
      expect(
        background.examples.single,
        '[background image="bg_corridor" screenadapt="coverall" fadetime=0.4 block=true]',
      );

      final image = catalog.command('image')!;
      expect(image.runtimeSummary, contains('screenadapt="coverall"'));
      expect(image.runtimeSummary, contains('1280×720'));
      expect(image.runtimeSummary, contains('立绘'));
      final imageScreenadapt = image.arguments.firstWhere(
        (arg) => arg.key == 'screenadapt',
      );
      expect(imageScreenadapt.runtimeNote, contains('coverall'));
      expect(imageScreenadapt.runtimeNote, contains('1280×720'));
      expect(
        image.examples.single,
        '[image image="cg_001" screenadapt="coverall" fadetime=0.3 block=true]',
      );
    });

    test('常见演出配方齐全且不包含未知指令', () {
      final recipes = catalog.query(compact: false).recipes;
      expect(
        recipes.map((recipe) => recipe.id),
        containsAll([
          'clear_dialogue_before_scene_switch',
          'scene_switch_inside_blocker',
          'lower_bgm_keep_track',
        ]),
      );
      final clear = recipes.firstWhere(
        (recipe) => recipe.id == 'clear_dialogue_before_scene_switch',
      );
      expect(clear.commands.first, '[dialog]');
      expect(clear.affectedFollowingBeats, isTrue);

      final lower = recipes.firstWhere(
        (recipe) => recipe.id == 'lower_bgm_keep_track',
      );
      expect(lower.commands.single, contains('musicvolume'));
      expect(lower.notes.join(), contains('不会重新起播'));

      for (final recipe in recipes) {
        for (final source in recipe.commands) {
          final tag = RegExp(r'^\[([a-zA-Z_]+)').firstMatch(source)?.group(1);
          expect(tag, isNotNull, reason: source);
          expect(catalog.command(tag!), isNotNull, reason: source);
          expect(catalog.command(tag)!.playable, isTrue, reason: source);
        }
      }
    });
  });
}

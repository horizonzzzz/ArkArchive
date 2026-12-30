import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/story_editor/panels/editor_inspector.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_prts_bundle.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/editor_storage_fake.dart';

void main() {
  test('PRTS assets embed and survive draft blob round-trip', () async {
    final asset = PrtsAsset(
      uri: Uri.parse('https://torappu.prts.wiki/assets/avg/background/bg.png'),
      kind: 'image',
      sourceKey: 'bg',
    ).withBytes(Uint8List.fromList([1, 2, 3]));
    final project = EditorProject.create('PRTS')
        .copyWith(prtsAssets: {asset.uri: asset});
    final embedded = EditorProject.decode(project.export(embedPrts: true));
    expect(embedded.prtsAssets[asset.uri]!.bytes, orderedEquals([1, 2, 3]));
    final draft = project.encodeDraft();
    expect(utf8.decode(draft), isNot(contains('data')));
    final restored = await EditorProject.decodeDraft(
      draft,
      (key) async => key.endsWith(asset.storageKey) ? asset.bytes : null,
    );
    expect(restored.prtsAssets[asset.uri]!.sha256, asset.sha256);
  });

  test('素材配额按原始字节统计本地和内嵌素材，草稿结构单独校验', () {
    final local = EditorAsset.create(
      'local.png',
      Uint8List.fromList([1]),
      width: 1,
      height: 1,
    );
    final prts = PrtsAsset(
      uri: Uri.parse('https://torappu.prts.wiki/assets/avg/background/bg.png'),
      kind: 'image',
      sourceKey: 'bg',
    ).withBytes(Uint8List.fromList([2]));
    final project = EditorProject.create('容量校验')
        .copyWith(assets: {local.key: local}, prtsAssets: {prts.uri: prts});

    expect(maxProjectBytes, 1024 * 1024 * 1024);
    expect(project.assetBytes, 2);
    project.validateDraftSize(
      metadataBytes: maxDraftMetadataBytes,
      assetLimit: 2,
    );
    expect(
      () => project.validateDraftSize(metadataBytes: 0, assetLimit: 1),
      throwsFormatException,
    );
    expect(
      () => project.validateDraftSize(metadataBytes: maxDraftMetadataBytes + 1),
      throwsFormatException,
    );
    final files = List.filled(32, maxAssetBytes);
    EditorProject.validateDraftByteSizes(metadataBytes: 1, assetBytes: files);
    expect(
      () => EditorProject.validateDraftByteSizes(
        metadataBytes: 0,
        assetBytes: [...files, 1],
      ),
      throwsFormatException,
    );
    EditorProject.validateDraftByteSizes(
      metadataBytes: 1,
      assetBytes: [...files, 1],
      assetLimit: maxProjectBytes * 2,
    );
    final bytes = project.export(embedPrts: true, assetLimit: 2);
    expect(EditorProject.decode(bytes, assetLimit: 2).assetBytes, 2);
    expect(
      () => EditorProject.decode(bytes, assetLimit: 1),
      throwsFormatException,
    );
    expect(
      () => project.export(embedPrts: true, assetLimit: 1),
      throwsFormatException,
    );
    expect(project.portableSize(), project.export(assetLimit: 1).length);
    expect(
      () => EditorProject.validateDraftByteSizes(
        metadataBytes: 0,
        assetBytes: [maxAssetBytes + 1],
      ),
      throwsFormatException,
    );
  });

  test('dialogue escaping survives editor export and import', () {
    const original = '引号 "回声"\n第二行\t反斜杠 \\ 尾端\r\n';
    const dialogue = EditCommand('dialogue', {'name': '阿米娅', 'text': original});
    final project = EditorProject.fromScript(
      '往返测试',
      StoryScript.parse(dialogue.source),
    );

    final restored = EditorProject.decode(project.export()).compile();
    expect(restored.script.commands.single.text, original);
    expect(
      StoryScript.parse(restored.source).commands.single.text,
      restored.script.commands.single.text,
    );
  });

  test('portable project preserves local media and 100 beats', () {
    final asset = EditorAsset.create(
      'bg.png',
      Uint8List.fromList([1, 2, 3]),
      width: 16,
      height: 9,
    );
    final command = EditCommand('background', {'image': asset.key});
    final project = EditorProject.create('大作品').copyWith(
      assets: {asset.key: asset},
      scenes: [
        EditorScene('第一幕', [
          for (var i = 0; i < 100; i++) StoryBeat('分镜 ${i + 1}', [command]),
        ]),
      ],
    );

    final restored = EditorProject.decode(project.export());
    expect(restored.scenes.single.beats, hasLength(100));
    expect(restored.assets[asset.key]!.bytes, asset.bytes);
    expect(restored.validate(), isEmpty);
  });

  test('validation locates broken jumps and unreferenced local assets', () {
    final missing = EditorProject.create('异常作品').copyWith(
      scenes: [
        EditorScene('开场', [
          const StoryBeat('分镜', [
            EditCommand('warp', {'name': '不存在'}),
            EditCommand('background', {'image': 'local_missing'}),
          ]),
        ]),
      ],
    );

    final issues = missing.validate();
    expect(issues, contains(contains('跳转目标不存在')));
    expect(issues, contains(contains('本地素材缺失')));
  });

  test('validateIssues 携带可前往定位的 (幕/分镜/指令)', () {
    final project = EditorProject.create('定位作品').copyWith(
      scenes: [
        const EditorScene('第一幕', [
          StoryBeat('分镜 1', [
            EditCommand('dialogue', {'name': '阿米娅', 'text': '开场'}),
          ]),
          StoryBeat('分镜 2', [
            EditCommand('dialogue', {'name': '陈', 'text': '过场'}),
            EditCommand('subtitle', {'text': '越界', 'y': '-10'}),
          ]),
        ]),
        const EditorScene('第二幕', [
          StoryBeat('分镜 3', [
            EditCommand('warp', {'name': '不存在'}),
          ]),
        ]),
      ],
    );

    final issues = project.validateIssues();
    final outOfRange = issues.singleWhere(
      (issue) => issue.message.contains('超出舞台范围'),
    );
    expect(outOfRange.locatable, isTrue);
    expect(outOfRange.sceneIndex, 0);
    expect(outOfRange.beatIndex, 1);
    expect(outOfRange.commandIndex, 1);

    final brokenWarp = issues.singleWhere(
      (issue) => issue.message.contains('跳转目标不存在'),
    );
    expect(brokenWarp.locatable, isTrue);
    expect(brokenWarp.sceneIndex, 1);
    expect(brokenWarp.beatIndex, 0);
    expect(brokenWarp.commandIndex, 0);

    // validate() 与结构化结果保持一致的消息。
    expect(
      project.validate(),
      equals([for (final issue in issues) issue.message]),
    );
  });

  test('同名分镜的相同校验问题都保留，位置互不覆盖', () {
    final project = EditorProject.create('同名分镜').copyWith(
      scenes: [
        const EditorScene('第一幕', [
          StoryBeat('分镜 2', [
            EditCommand('subtitle', {'text': '越界', 'y': '-10'}),
          ]),
          StoryBeat('分镜 2', [
            EditCommand('subtitle', {'text': '越界', 'y': '-10'}),
          ]),
        ]),
      ],
    );

    final issues = project.validateIssues();
    // 两个分镜同名且消息相同：按消息去重会丢掉前一个的「前往」地址。
    expect(issues, hasLength(2));
    expect(issues[0].beatIndex, 0);
    expect(issues[1].beatIndex, 1);
  });

  test('assets reject invalid type, dimensions and digest changes', () {
    expect(
      () => EditorAsset.create('story.exe', Uint8List.fromList([1])),
      throwsFormatException,
    );
    expect(
      () => EditorAsset.create(
        'bg.png',
        Uint8List.fromList([1]),
        width: 0,
        height: 1,
      ),
      throwsFormatException,
    );
    final asset = EditorAsset.create(
      'voice.mp3',
      Uint8List.fromList([1, 2, 3]),
    );
    final json = asset.toJson()..['data'] = base64Encode([9, 9, 9]);
    expect(() => EditorAsset.fromJson(json), throwsFormatException);
  });
  test('project metadata survives export and import', () {
    final project = EditorProject.create('派生作品')
        .copyWith(derivedFrom: 'story/main.txt');

    final restored = EditorProject.decode(project.export());
    expect(restored.title, '派生作品');
    expect(restored.derivedFrom, 'story/main.txt');
    expect(restored.updatedAt, project.updatedAt);
  });
  test('draft keeps assets separate and verifies them when restored', () async {
    final asset = EditorAsset.create(
      'bg.png',
      Uint8List.fromList([1, 2, 3]),
      width: 16,
      height: 9,
    );
    final project = EditorProject.create('草稿')
        .copyWith(assets: {asset.key: asset});
    final draft = project.encodeDraft();
    final draftJson = utf8.decode(draft);

    expect(draftJson, contains('"draftAssets":1'));
    expect(draftJson, isNot(contains('"data"')));
    expect(draftJson, isNot(contains('"script"')));

    final restored = await EditorProject.decodeDraft(
      draft,
      (key) async => key == '${project.id}/${asset.key}' ? asset.bytes : null,
    );
    expect(restored.assets[asset.key]!.bytes, asset.bytes);
    expect(
      EditorProject.decode(project.export()).assets[asset.key]!.bytes,
      asset.bytes,
    );

    await expectLater(
      EditorProject.decodeDraft(draft, (_) async => Uint8List.fromList([9])),
      throwsFormatException,
    );
  });

  test('立绘清除命令保留引擎识别的 char_empty 标记', () {
    const clear = EditCommand('charslot', {'slot': 'm', 'name': 'char_empty'});
    final command = StoryScript.parse(clear.source).commands.single;

    expect(command.tag, 'charslot');
    expect(command.value('slot'), 'm');
    expect(command.value('name'), 'char_empty');
  });
  test('官方 Character 双人立绘导入为可编辑节点并保留未编辑参数', () {
    const source =
        '[Character(name="char_108_silent_1#3",name2="char_242_mayer#2",fadetime=1,blackstart=0.2)]';
    final project = EditorProject.fromScript('双人立绘', StoryScript.parse(source));
    final imported = project.scenes.single.beats.single.commands.single;

    expect(imported.tag, 'character');
    expect(imported.raw, isNull);
    expect(imported.value('name'), 'char_108_silent_1#3');
    expect(imported.value('name2'), 'char_242_mayer#2');
    expect(editorFields['character']?.$1, contains('立绘'));

    final edited = imported.withArgs({'focus': '2'});
    expect(edited.value('blackstart'), '0.2');
    final roundTrip = EditorProject.decode(
      project
          .copyWith(
            scenes: [
              project.scenes.single.copyWith(
                beats: [
                  project.scenes.single.beats.single.copyWith(
                    commands: [edited],
                  ),
                ],
              ),
            ],
          )
          .export(),
    ).compile().script.commands.single;
    expect(roundTrip.tag, 'character');
    expect(roundTrip.value('name2'), 'char_242_mayer#2');
    expect(roundTrip.value('focus'), '2');
    expect(roundTrip.value('blackstart'), '0.2');
  });
  test('valid label after a completed beat begins a new scene', () {
    final project = EditorProject.fromScript(
      'label split',
      StoryScript.parse(
        '[name="阿米娅"]第一镜\n[label(name="second")]\n[name="阿米娅"]第二镜',
      ),
    );
    expect(project.scenes, hasLength(2));
    expect(project.scenes.map((scene) => scene.beats.length), [1, 1]);
    expect(project.scenes.map((scene) => scene.title), [
      '第 1 幕',
      '第 2 幕 · second',
    ]);
  });

  test('example project starts with three editable dialogue beats', () {
    final project = EditorProject.example();

    expect(project.title, '三镜对白示例');
    expect(project.beatCount, 3);
    expect(project.scenes.single.beats.map((beat) => beat.title), [
      '走廊相遇',
      '确认来意',
      '开始行动',
    ]);
    final commands = project.scenes.single.beats
        .expand((beat) => beat.commands)
        .toList();
    expect(commands, hasLength(4));
    expect(commands.first.tag, 'background');
    expect(commands.first.args['image'], 'bg_corridor');
  });

  test('official imports split long stories into manageable scenes', () {
    final script = StoryScript.parse(
      List.generate(61, (i) => '[name="阿米娅"] 台词 $i').join('\n'),
    );
    final sentenceProject = EditorProject.fromScript(
      '长篇',
      script,
      splitMode: ScriptSplitMode.sentence,
    );

    expect(sentenceProject.scenes.map((scene) => scene.beats.length), [30, 30, 1]);
    expect(sentenceProject.compile().script.commands, hasLength(61));
    expect(sentenceProject.validateIssues(), isEmpty);
    expect(sentenceProject.scenes.first.title, '第 1 幕');
    expect(sentenceProject.scenes.first.beats.first.title, '阿米娅：台词 0');

    // 默认按段合并模式：每 6 句合并一镜，避免碎片化拆镜和强劈多幕。
    final paragraphProject = EditorProject.fromScript('长篇', script);
    expect(paragraphProject.scenes, hasLength(1));
    expect(
      paragraphProject.scenes.single.beats.map((beat) => beat.commands.length),
      [6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 1],
    );
    expect(paragraphProject.compile().script.commands, hasLength(61));
    expect(paragraphProject.validateIssues(), isEmpty);
  });

  test('paragraph split mode respects scene limit, visual/branch breaks and materialIndex labels', () {
    // 61 次背景切换形成 61 镜，验证单幕上限放宽至 60 镜。
    final manyBg = StoryScript.parse([
      for (var i = 0; i < 61; i++) '[Background(image="bg_$i")]\n[name="阿米娅"] 第 $i 句',
    ].join('\n'));
    final capped = EditorProject.fromScript('多场景', manyBg);
    expect(capped.scenes.map((scene) => scene.beats.length), [60, 1]);

    // 验证 image 切换、黑幕、decision 与中文场景名。
    final index = EditorMaterialIndex(
      data: const EditorMaterialIndexData(
        backgrounds: {
          'bg_act5side': MaterialMetadata(label: '龙门近卫局', category: '城邦·街景'),
          'bg_corridor': MaterialMetadata(label: '罗德岛走廊', category: '室内·建筑'),
        },
        cgs: {
          'cg_01': MaterialMetadata(label: '初次相遇', category: '主线'),
        },
      ),
    );
    final mixed = StoryScript.parse([
      '[Background(image="bg_act5side")]',
      '[name="阿米娅"] 句 1',
      '[name="阿米娅"] 句 2',
      '[Image(image="cg_01")]',
      '[name="博士"] 看这里',
      '[Decision(options="继续;返回", values="1;2")]',
      '[blocker(a=1, r=0, g=0, b=0)]',
      '[Background(image="bg_corridor")]',
      '[name="凯尔希"] 欢迎回来。',
      '[label(name="ending")]',
      '[Background(image="bg_act5side")]',
      '[name="阿米娅"] 结束。',
    ].join('\n'));
    final project = EditorProject.fromScript(
      '按段拆镜',
      mixed,
      materialIndex: index,
    );
    expect(project.scenes.map((scene) => scene.title), [
      '第 1 幕 · 龙门近卫局',
      '第 2 幕 · 罗德岛走廊',
      '第 3 幕 · ending',
    ]);
    expect(project.scenes[0].beats.length, 4);
    expect(project.scenes[0].beats[2].title, '选项 · 继续');
    expect(project.compile().script.commands.length, mixed.commands.length);
  });

  test('non-black blocker does not trigger black transition scene split', () {
    final project = EditorProject.fromScript(
      '白闪',
      StoryScript.parse(
        '[Background(image="room_a")]\n[name="阿米娅"] 开始\n'
        '[blocker(a=1, r=1, g=1, b=1)]\n[Background(image="room_b")]\n[name="阿米娅"] 继续',
      ),
    );
    expect(project.scenes, hasLength(1));
    expect(project.scenes.single.beats, hasLength(2));
  });

  test('official import keeps command order when splitting on background', () {
    final script = StoryScript.parse(
      [
        '[Background(image="room_a")]',
        for (var i = 0; i < 8; i++) '[name="阿米娅"] 台词 $i',
        '[Background(image="room_b")]',
        '[name="阿米娅"] 新背景',
      ].join('\n'),
    );
    final project = EditorProject.fromScript(
      '背景切换',
      script,
      splitMode: ScriptSplitMode.sentence,
    );

    expect(project.scenes.map((scene) => scene.beats.length), [8, 1]);
    expect(project.scenes.map((scene) => scene.title), [
      '第 1 幕 · room_a',
      '第 2 幕 · room_b',
    ]);
    expect(
      project.compile().script.commands.map(
        (command) => (command.tag, command.value('image'), command.text),
      ),
      orderedEquals(
        script.commands.map(
          (command) => (command.tag, command.value('image'), command.text),
        ),
      ),
    );
  });
  test('black transition plus a new background starts a new scene', () {
    final project = EditorProject.fromScript(
      '转场',
      StoryScript.parse(
        '[Background(image="room_a")]\n[name="阿米娅"] 开始\n[blocker(a=1)]\n[Background(image="room_b")]\n[name="阿米娅"] 继续',
      ),
    );

    expect(project.scenes, hasLength(2));
    expect(project.scenes.map((scene) => scene.title), [
      '第 1 幕 · room_a',
      '第 2 幕 · room_b',
    ]);
    expect(project.compile().script.commands, hasLength(5));
  });

  test('EditorMarker / EditorPosition 序列化向后兼容并可无损还原', () {
    final project =
        EditorProject(
          id: '22222222222222222222222222222222',
          title: '第二期测试作品',
          updatedAt: DateTime.utc(2026, 11, 26, 10, 0),
          scenes: [
            EditorScene('第一幕：出发', [
              StoryBeat('分镜一：夜色甲板', [
                EditCommand('dialogue', {'name': '阿米娅', 'text': '博士，天快亮了。'}),
                EditCommand('dialogue', {'name': '凯尔希', 'text': '保持冷静，注意航线。'}),
              ], const EditorMarker(color: 'amber', note: '待润色台词')),
              StoryBeat('分镜二：舰桥继承', [
                EditCommand('dialogue', {'name': '阿米娅', 'text': '前方发现不明信号。'}),
              ]),
            ], const EditorMarker(color: 'cyan', note: '主线开场')),
            EditorScene('第二幕：抵达', [
              StoryBeat('分镜三：黎明港口', [
                EditCommand('dialogue', {'name': '博士', 'text': '终于到了。'}),
              ]),
            ]),
          ],
        ).copyWith(
          lastPosition: const EditorPosition(scene: 1, beat: 0, command: 0),
        );
    final encoded = Uint8List.fromList(
      utf8.encode(jsonEncode(project.toJson())),
    );
    final decoded = EditorProject.decode(encoded);
    expect(decoded.scenes.first.marker.color, 'cyan');
    expect(decoded.scenes.first.marker.note, '主线开场');
    expect(decoded.scenes.first.beats.first.marker.color, 'amber');
    expect(decoded.scenes.first.beats.first.marker.note, '待润色台词');
    expect(decoded.lastPosition?.scene, 1);
    expect(decoded.lastPosition?.beat, 0);
    expect(decoded.lastPosition?.command, 0);
    expect(decoded.beatCount, 3);
    expect(decoded.estimatedSeconds, greaterThan(0));
  });

  test('空标题分镜与含 dialog() 的派生脚本可正常保存并往返解码', () async {
    final legacyEmptyBeat = EditorProject(
      id: '33333333333333333333333333333333',
      title: '空分镜标题兼容',
      scenes: [
        EditorScene('第 1 幕', [
          StoryBeat('', [EditCommand('dialog', const {})]),
        ]),
      ],
    );
    final restoredLegacy = await EditorProject.decodeDraft(
      legacyEmptyBeat.encodeDraft(),
      (_) async => null,
    );
    expect(restoredLegacy.scenes.single.beats.single.title, isEmpty);
    expect(
      EditorProject.decode(legacyEmptyBeat.export()).scenes.single.beats.single.title,
      isEmpty,
    );

    final derived = EditorProject.fromScript(
      '官方派生',
      StoryScript.parse('''
[blocker(a=1, fadetime=0, block=true)]
[dialog()]
[name="阿米娅"]准备出发。
[dialog()]
'''),
    );
    expect(
      derived.scenes.single.beats.every((beat) => beat.title.trim().isNotEmpty),
      isTrue,
    );
    final restoredDerived = await EditorProject.decodeDraft(
      derived.encodeDraft(),
      (_) async => null,
    );
    expect(restoredDerived.beatCount, derived.beatCount);
  });

  test('镜头与混音第一梯队指令可结构化解析、往返导出并通过校验与时长估算', () {
    const tier1Tags = [
      'musicvolume',
      'soundvolume',
      'backgroundtween',
      'imagetween',
      'cameraeffect',
      'camerashake',
      'focusout',
      'focusparam',
      'curtain',
    ];
    for (final tag in tier1Tags) {
      expect(editorFields.containsKey(tag), isTrue, reason: '缺少 $tag 定义');
    }

    final imported = EditorProject.fromScript(
      '镜头与混音',
      StoryScript.parse('''
[Background(image="bg_corridor")]
[PlayMusic(key="\$bgm_test", volume=0.8)]
[MusicVolume(volume=0.3, fadetime=1.5)]
[SoundVolume(channel="rain", volume=0.5, fadetime=1)]
[BackgroundTween(xfrom=0, xto=80, xscaleto=1.15, yscaleto=1.15, duration=2, ease="OutQuad", block=true)]
[ImageTween(xscalefrom=1.1, xscaleto=1, duration=1.5, loop=true)]
[CameraEffect(effect="Grayscale", amount=0.8, keep=true, fadetime=0.4, block=true)]
[CameraShake(duration=0.6, xstrength=25, ystrength=20, vibrato=30, fadeout=true, block=true)]
[FocusParam(blur=true, effect="Grayscale")]
[FocusOut(type="bg", to=0.8, duration=0.5, block=true)]
[Curtain(direction=0, fillfrom=0, fillto=0.15, a=1, fadetime=0.4, delay=0.2, block=true)]
'''),
    );
    final commands = imported.scenes.single.beats.single.commands;
    for (final command in commands) {
      expect(command.raw, isNull, reason: '${command.tag} 应解析为结构化指令');
    }
    expect(imported.scenes.single.beats.single.hasAudio, isTrue);
    expect(imported.scenes.single.beats.single.hasFx, isTrue);
    expect(imported.validate(), isEmpty);

    // 验证估算时长：backgroundtween(2) + cameraeffect(0.4) + camerashake(0.6) + focusout(0.5) + curtain(0.4+0.2) = 4.1s
    expect(
      imported.scenes.single.beats.single.estimatedSeconds,
      closeTo(4.1, 1e-6),
    );

    final restored = EditorProject.decode(imported.export());
    expect(
      restored.compile().script.commands.map((c) => c.tag),
      imported.compile().script.commands.map((c) => c.tag),
    );

    // 边界校验：循环运镜 + block、cgitem 缺 ID、curtain 方向越界
    final invalid = EditorProject.create('异常镜头').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('校验分镜', [
            EditCommand('backgroundtween', {
              'xto': '50',
              'duration': '2',
              'loop': 'true',
              'block': 'true',
            }),
            EditCommand('focusout', {'type': 'cgitem', 'to': '0.5'}),
            EditCommand('curtain', {'direction': '9', 'fillto': '0.2'}),
          ]),
        ]),
      ],
    );
    final messages = invalid.validate();
    expect(messages, contains(contains('循环运镜与等待演出完成同时开启')));
    expect(messages, contains(contains('CG 道具景深模糊缺少道具 ID')));
    expect(messages, contains(contains('幕布方向应为 0–7')));
  });

  test('分支跳转、立绘切入与扩展参数可结构化导入、校验与往返编译', () {
    final script = StoryScript.parse('''
[Background(image="bg_corridor", xscale=1.2, yscale=1.2)]
[Image(image="cg_01", xscale=1.1, yscale=1.1)]
[Blocker(style="slider", inverse=true, afrom=0, a=1, r=0, g=0, b=0, fadetime=0.5)]
[CharSlot(slot="m", name="char_002_amiya", focus="m", action="zoom", scale=1.2, poszoom="0.5,0.5", afrom=0, ato=1, bstart=0.2, bend=0.8, duration=0.4)]
[CharacterCutin(widgetID="1", name="char_002_amiya", fadestyle="horiz_expand_center", offsetx=-120, offsety=0, width=220, zoom=1.1, fadetime=0.4, block=true)]
[Decision(options="继续前进;&暂缓行动", values="1;2")]
[Predicate(references="1")]
[Warp(name="ending")]
[Predicate(references="")]
[Label(name="ending")]
''');
    final imported = EditorProject.fromScript('分支与切入', script);
    final allCommands = [
      for (final s in imported.scenes)
        for (final b in s.beats) ...b.commands,
    ];
    expect(allCommands.every((c) => c.raw == null), isTrue);
    expect(imported.validate(), isEmpty);

    // decision 导入分镜标题正确提取首项文案
    final decisionBeat = imported.scenes
        .expand((s) => s.beats)
        .firstWhere((b) => b.commands.any((c) => c.tag == 'decision'));
    expect(decisionBeat.title, '选项 · 继续前进');
    expect(decisionBeat.hasBranch, isTrue);

    // charactercutin 影响 visualSignature 与阻塞耗时
    final cutin = allCommands.firstWhere((c) => c.tag == 'charactercutin');
    expect(cutin.value('widgetid'), '1');
    expect(estimateCommandSeconds(cutin), closeTo(0.4, 1e-6));
    expect(
      StoryBeat('a', [cutin]).visualSignature,
      isNot(StoryBeat('a', const []).visualSignature),
    );

    // 导出解码往返一致
    final restored = EditorProject.decode(imported.export());
    expect(
      restored.compile().script.commands.map((c) => c.tag),
      imported.compile().script.commands.map((c) => c.tag),
    );

    // 边界校验覆盖：decision/predicate/label/warp/charactercutin/charslot
    final invalid = EditorProject.create('异常分支与参数').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('校验分镜', [
            EditCommand('decision', {
              'options': '一;二;三;四;五',
              'values': '1;1;0;abc',
            }),
            EditCommand('predicate', {'references': '1;bad'}),
            EditCommand('label', {'name': ''}),
            EditCommand('label', {'name': 'dup'}),
            EditCommand('label', {'name': 'dup'}),
            EditCommand('warp', {'name': ''}),
            EditCommand('charactercutin', {
              'widgetid': '',
              'width': '0',
              'zoom': '-1',
            }),
            EditCommand('charslot', {
              'slot': 'm',
              'name': 'char_002_amiya',
              'action': 'zoom',
              'poszoom': 'bad',
              'afrom': '0.2',
              'bstart': '0.3',
            }),
          ]),
        ]),
      ],
    );
    final messages = invalid.validate();
    expect(messages, contains(contains('分支选项超过 4 个')));
    expect(messages, contains(contains('文案数与选项值数不一致')));
    expect(messages, contains(contains('分支选项的值应为正整数')));
    expect(messages, contains(contains('包含重复的选项值')));
    expect(messages, contains(contains('分支条件的选项值应为以分号分隔的正整数')));
    expect(messages, contains(contains('跳转标签缺少名称')));
    expect(messages, contains(contains('存在重复的跳转标签：dup')));
    expect(messages, contains(contains('未填写跳转目标标签')));
    expect(messages, contains(contains('立绘切入缺少窗口 ID')));
    expect(messages, contains(contains('立绘切入宽度应大于 0')));
    expect(messages, contains(contains('立绘切入缩放应大于 0')));
    expect(messages, contains(contains('立绘透明度过渡需同时填写')));
    expect(messages, contains(contains('顶部黑化需将终点设为大于 0')));
    expect(messages, contains(contains('立绘缩放动作需填写缩放倍数')));
    expect(messages, contains(contains('缩放轴心')));
  });

  test('可选字段空值在 withArgs、source、compile 与导入往返中统一省略', () {
    // 1. withArgs 清空字段会移除对应键，不再产生 afrom="" / scale="" 等空值序列化。
    final charslot = const EditCommand('charslot', {
      'slot': 'm',
      'name': 'char_002_amiya',
      'action': 'zoom',
      'scale': '1.2',
      'poszoom': '0.5,0.5',
      'afrom': '0',
      'ato': '1',
    }).withArgs({
      'action': '',
      'scale': '',
      'poszoom': '',
      'afrom': '',
      'ato': '',
    });
    expect(charslot.args, {'slot': 'm', 'name': 'char_002_amiya'});
    expect(charslot.source, '[charslot(slot="m", name="char_002_amiya")]');

    // 2. 直接构造或从旧脚本导入带空值的指令时，source / compile / 往返均自动洗净。
    const dirtyBlocker = EditCommand('blocker', {
      'r': '0',
      'g': '0',
      'b': '0',
      'a': '1',
      'afrom': '',
      'style': '',
      'inverse': '',
    });
    expect(dirtyBlocker.source, isNot(contains('=""')));
    expect(dirtyBlocker.source, isNot(contains('afrom')));

    final project = EditorProject.create('空值治理').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('测试镜', [
            dirtyBlocker,
            EditCommand('backgroundtween', {
              'xscalefrom': '',
              'yscalefrom': '',
              'xscaleto': '1.15',
              'yscaleto': '1.15',
              'duration': '2',
            }),
            EditCommand('curtain', {'direction': '', 'fadetime': '0.4'}),
          ]),
        ]),
      ],
    );
    final compiled = project.compile();
    expect(compiled.source, isNot(contains('=""')));
    expect(compiled.script.commands[0].args.containsKey('afrom'), isFalse);
    expect(compiled.script.commands[1].args.containsKey('xscalefrom'), isFalse);
    expect(compiled.script.commands[2].args.containsKey('direction'), isFalse);

    // 旧版带空值脚本导入也应清洗空值键，并在导出解码往返后保持一致。
    final imported = EditorProject.fromScript(
      '旧脚本清洗',
      StoryScript.parse(
        '[blocker(r="0", g="0", b="0", a="1", afrom="")]\n'
        '[charslot(slot="m", name="char_002_amiya", scale="", posfrom="")]',
      ),
    );
    final importedCommands = imported.scenes.single.beats.single.commands;
    expect(importedCommands[0].args.containsKey('afrom'), isFalse);
    expect(importedCommands[1].args.containsKey('scale'), isFalse);
    expect(importedCommands[1].args.containsKey('posfrom'), isFalse);
    final restored = EditorProject.decode(imported.export());
    expect(restored.compile().source, isNot(contains('=""')));
  });

  test('批量替换素材按字段类型隔离同键背景与 CG（P1 #05）', () {
    final project = EditorProject.fromScript(
      '同键隔离',
      StoryScript.parse(
        '[Background(image="shared.png")]\n'
        '[name="阿米娅"] 背景镜头\n'
        '[Image(image="shared.png")]\n'
        '[name="阿米娅"] CG 镜头',
      ),
    );
    final references = project
        .referencedMaterials()
        .where((reference) => reference.key == 'shared.png');
    expect(references.map((reference) => reference.type).toSet(), {
      FieldType.background,
      FieldType.cg,
    });

    final backgroundPreview = project.previewMaterialReplace(
      from: 'shared.png',
      to: 'bg_new.png',
      type: FieldType.background,
    );
    expect(backgroundPreview.commandCount, 1);
    final backgroundOnly = project.applyMaterialReplace(backgroundPreview);
    expect(
      backgroundOnly
          .referencedMaterials()
          .singleWhere((reference) => reference.type == FieldType.background)
          .key,
      'bg_new.png',
    );
    expect(
      backgroundOnly
          .referencedMaterials()
          .singleWhere((reference) => reference.type == FieldType.cg)
          .key,
      'shared.png',
    );

    // 本地素材「替换文件」不限定类型，需要迁移同键的全部引用。
    final allPreview = project.previewMaterialReplace(
      from: 'shared.png',
      to: 'replaced.png',
    );
    expect(allPreview.commandCount, 2);
    final migrated = project.applyMaterialReplace(allPreview);
    expect(
      migrated.referencedMaterials().where(
        (reference) => reference.key == 'replaced.png',
      ),
      hasLength(2),
    );
  });

  group('素材引用与批量替换模型', () {
    EditorProject sample() => EditorProject(
      id: '44444444444444444444444444444444',
      title: '批量替换测试',
      scenes: [
        EditorScene('第一幕', [
          StoryBeat('分镜一', [
            EditCommand('background', {'image': 'bg_1_night'}),
            EditCommand('playmusic', {'key': 'm_bat_1'}),
            EditCommand('charslot', {'name': 'char_002_ace#2\$1', 'slot': 'm'}),
          ]),
          StoryBeat('分镜二', [
            EditCommand('background', {'image': 'bg_1_night', 'fadetime': '1'}),
            EditCommand('charslot', {'name': 'char_002_ace#3\$2'}),
          ]),
        ]),
      ],
    );

    test('referencedMaterials 汇总素材类型与引用次数', () {
      final references = sample().referencedMaterials();
      final byKey = {for (final item in references) item.key: item};
      expect(byKey.keys, containsAll(['bg_1_night', 'm_bat_1']));
      expect(byKey['bg_1_night']!.type, FieldType.background);
      expect(byKey['bg_1_night']!.commandCount, 2);
      expect(byKey['bg_1_night']!.beatCount, 2);
      expect(byKey['bg_1_night']!.sceneCount, 1);
      expect(byKey['m_bat_1']!.type, FieldType.music);
      expect(byKey['m_bat_1']!.commandCount, 1);
      expect(
        references.where((item) => item.type == FieldType.character).length,
        2,
      );
    });

    test('previewMaterialReplace 只改目标素材并统计影响范围', () {
      final preview = sample().previewMaterialReplace(
        from: 'bg_1_night',
        to: 'bg_2_dawn',
      );
      expect(preview.commandCount, 2);
      expect(preview.beatCount, 2);
      expect(preview.sceneCount, 1);
      final replaced = sample().applyMaterialReplace(preview);
      final first = replaced.scenes.first.beats.first.commands.first;
      expect(first.value('image'), 'bg_2_dawn');
      // 其他参数与其它指令保持原样
      expect(
        replaced.scenes.first.beats.last.commands.first.value('fadetime'),
        '1',
      );
      expect(
        replaced.scenes.first.beats.first.commands[1].value('key'),
        'm_bat_1',
      );
    });

    test('立绘按基础键替换时保留差分，缺差分回落默认表情', () {
      final known = {
        'char_1001_amiya2#2\$1',
        'char_1001_amiya2#3\$9',
        'char_002_ace',
      };
      final preview = sample().previewMaterialReplace(
        from: 'char_002_ace',
        to: 'char_1001_amiya2',
        characterBase: true,
        knownCharacters: known,
      );
      expect(preview.commandCount, 2);
      final replaced = sample().applyMaterialReplace(preview);
      final names = [
        for (final beat in replaced.scenes.first.beats)
          for (final command in beat.commands)
            if (command.tag == 'charslot') command.value('name'),
      ];
      expect(names, ['char_1001_amiya2#2\$1', 'char_1001_amiya2']);
    });

    test('applyMaterialReplace 可同时替换素材表', () {
      final asset = EditorAsset.create('bg_2_dawn.mp3', Uint8List(4));
      final replaced = sample().applyMaterialReplace(
        sample().previewMaterialReplace(from: 'bg_1_night', to: asset.key),
        assets: {asset.key: asset},
      );
      expect(replaced.assets[asset.key]?.name, 'bg_2_dawn.mp3');
    });

    test('recentMaterials 向后兼容：旧草稿缺省为空列表', () async {
      final legacy = sample();
      expect(legacy.recentMaterials, isEmpty);
      final restored = await EditorProject.decodeDraft(
        legacy.encodeDraft(),
        (_) async => null,
      );
      expect(restored.recentMaterials, isEmpty);

      final withRecent = legacy.copyWith(recentMaterials: const ['m_bat_1']);
      final encoded = jsonDecode(utf8.decode(withRecent.encodeDraft())) as Map;
      expect(encoded['recentMaterials'], ['m_bat_1']);
      final again = await EditorProject.decodeDraft(
        withRecent.encodeDraft(),
        (_) async => null,
      );
      expect(again.recentMaterials, ['m_bat_1']);
    });
  });

  testWidgets('软删除写盘失败保留原分组，重试成功后才移入最近删除（P1 #06）', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var failSaves = true;
    final storage = EditorStorageFake(
      beforeSave: (_) async {
        if (failSaves) throw StateError('disk full');
      },
    );
    final project = EditorProject.create('待删除作品');
    storage.projects[project.id] = project;
    final store = AssetStore();
    addTearDown(store.close);

    await _pumpEditor(tester, storage, store);
    await _deleteFirstProject(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('删除失败'), findsOneWidget);
    expect(storage.projects[project.id]!.deletedAt, isNull);
    expect(find.text('待删除作品'), findsOneWidget);

    failSaves = false;
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(storage.projects[project.id]!.deletedAt, isNotNull);
    expect(find.text('待删除作品'), findsNothing);
    expect(find.text('最近删除（保留 30 天）'), findsOneWidget);

    // 模拟重启：新的页面实例应从磁盘读回软删除标记。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    final reopenedStore = AssetStore();
    addTearDown(reopenedStore.close);
    await _pumpEditor(tester, storage, reopenedStore);
    expect(find.text('最近删除（保留 30 天）'), findsOneWidget);
    await tester.tap(find.text('最近删除（保留 30 天）'));
    await tester.pumpAndSettle();
    expect(find.text('待删除作品'), findsOneWidget);
  });

  testWidgets('恢复写盘失败保持最近删除，重试成功后才恢复（P1 #06）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var failSaves = true;
    final storage = EditorStorageFake(
      beforeSave: (_) async {
        if (failSaves) throw StateError('disk full');
      },
    );
    final project = EditorProject.create('待恢复作品').copyWith(
      deletedAt: DateTime.now().subtract(const Duration(days: 1)),
    );
    storage.projects[project.id] = project;
    final store = AssetStore();
    addTearDown(store.close);

    await _pumpEditor(tester, storage, store);
    await tester.tap(find.textContaining('最近删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('恢复失败'), findsOneWidget);
    expect(storage.projects[project.id]!.deletedAt, isNotNull);
    expect(find.text('待恢复作品'), findsOneWidget);

    failSaves = false;
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(storage.projects[project.id]!.deletedAt, isNull);
    expect(find.text('待恢复作品'), findsOneWidget);
  });

  testWidgets('最近删除超过 30 天时在启动阶段清理（P1 #06）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final storage = EditorStorageFake();
    final stale = EditorProject.create('过期作品').copyWith(
      deletedAt: DateTime.now().subtract(const Duration(days: 31)),
    );
    final recent = EditorProject.create('保留作品').copyWith(
      deletedAt: DateTime.now().subtract(const Duration(days: 5)),
    );
    storage.projects[stale.id] = stale;
    storage.projects[recent.id] = recent;
    final store = AssetStore();
    addTearDown(store.close);

    await _pumpEditor(tester, storage, store);

    expect(storage.projects.containsKey(stale.id), isFalse);
    expect(storage.projects.containsKey(recent.id), isTrue);
    await tester.tap(find.textContaining('最近删除'));
    await tester.pumpAndSettle();
    expect(find.text('过期作品'), findsNothing);
    expect(find.text('保留作品'), findsOneWidget);
  });

  testWidgets('删除慢写盘期间禁止继续编辑，已改台词在删除前落盘且旧自动保存不会覆盖删除标记', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final project = EditorProject.create('慢写删除').copyWith(
      scenes: const [
        EditorScene('幕', [
          StoryBeat('镜', [
            EditCommand('dialogue', {'name': '甲', 'text': '原台词'}),
          ]),
        ]),
      ],
    );
    final gate = Completer<void>();
    var deleteStarted = false;
    final storage = EditorStorageFake(
      beforeSave: (next) async {
        if (next.deletedAt != null) {
          deleteStarted = true;
          await gate.future;
        }
      },
    )..projects[project.id] = project;
    final store = AssetStore();
    addTearDown(store.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(
            storage: storage,
            store: store,
            incoming: project,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 删除前先修改台词（此时自动保存计时器已挂起但尚未落盘），紧接着触发删除作品。
    await tester.tap(find.text('对白：原台词'));
    await tester.pumpAndSettle();
    final textField = find
        .descendant(
          of: find.byType(EditorInspector),
          matching: find.byType(TextFormField),
        )
        .last;
    await tester.enterText(textField, '删除前已改台词');
    await tester.pump();

    await tester.tap(find.byTooltip('作品操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除作品'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(deleteStarted, isTrue);

    // 写盘期间界面已锁定且释放焦点：再次点击检查器无法进入输入态。
    await tester.tap(textField, warnIfMissed: false);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);

    gate.complete();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 800));

    // 删除完成后作品位于最近删除，磁盘保留 deletedAt 且保留删除前最新台词。
    expect(find.text('最近删除（保留 30 天）'), findsOneWidget);
    final stored = storage.projects[project.id]!;
    expect(stored.deletedAt, isNotNull);
    expect(
      stored.scenes.first.beats.first.commands.first.value('text'),
      '删除前已改台词',
    );
  });

  testWidgets('旧保存阻塞且软删除写盘失败时，最新台词重新入队落盘且重开不丢失', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final project = EditorProject.create('并发草稿').copyWith(
      scenes: const [
        EditorScene('幕', [
          StoryBeat('镜', [
            EditCommand('dialogue', {'name': '甲', 'text': '原台词'}),
          ]),
        ]),
      ],
    );
    final gate = Completer<void>();
    var firstSaveBlocked = false;
    var deleteFailed = false;
    final storage = EditorStorageFake(
      beforeSave: (next) async {
        if (next.deletedAt != null) {
          deleteFailed = true;
          throw const FormatException('删除未写入');
        }
        final text = next.scenes.first.beats.first.commands.first.value('text');
        if (!firstSaveBlocked && text == '先前台词') {
          firstSaveBlocked = true;
          await gate.future;
        }
      },
    )..projects[project.id] = project;
    final store = AssetStore();
    addTearDown(store.close);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(
            storage: storage,
            store: store,
            incoming: project,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(find.text('对白：原台词'));
    await tester.pumpAndSettle();
    final field = find
        .descendant(
          of: find.byType(EditorInspector),
          matching: find.byType(TextFormField),
        )
        .last;

    // 第一次修改触发写盘并被阻塞；紧接着第二次修改排队进入保存队列。
    await tester.enterText(field, '先前台词');
    await tester.pump(const Duration(milliseconds: 600));
    expect(firstSaveBlocked, isTrue);

    await tester.enterText(field, '最后台词');
    await tester.pump(const Duration(milliseconds: 600));

    // 删除写盘失败，放行先前阻塞的写盘任务。
    await tester.tap(find.byTooltip('作品操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除作品'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(deleteFailed, isTrue);
    expect(find.text('删除失败：存储未写入，作品仍在原分组'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('对白：最后台词'), findsOneWidget);

    // 等待防抖自动保存落盘。
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      storage.projects[project.id]!.scenes.first.beats.first.commands.first
          .value('text'),
      '最后台词',
    );
    expect(storage.projects[project.id]!.deletedAt, isNull);

    // 返回列表并重新打开编辑器，确认磁盘和界面均保留「最后台词」。
    await tester.tap(find.byTooltip('本地作品'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();

    final reopenedStore = AssetStore();
    addTearDown(reopenedStore.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StoryEditorPage(
            storage: storage,
            store: reopenedStore,
            incoming: storage.projects[project.id]!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('对白：最后台词'), findsOneWidget);
  });
}

Future<void> _pumpEditor(
  WidgetTester tester,
  EditorStorageFake storage,
  AssetStore store,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: StoryEditorPage(storage: storage, store: store),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _deleteFirstProject(WidgetTester tester) async {
  await tester.tap(find.byTooltip('作品操作').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('删除'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('删除'));
}

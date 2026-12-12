import 'package:flutter_test/flutter_test.dart';

import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/reader/script_reader_builder.dart';
import 'package:arknights_story_player/story_player/reader/script_reader_document.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/script.dart';

MediaCatalog _catalog([Map<String, dynamic> vars = const {}]) =>
    MediaCatalog(variables: vars, characters: const {}, backgroundPpu: const {});

void main() {
  group('ScriptReaderBuilder', () {
    test('解析对白、旁白、连句归组、multiline 合并与称呼模板', () {
      final script = StoryScript.parse('''
[HEADER(key="title_test", is_skippable=true)] 序章
[name="阿米娅"]你好，{@nickname}。
[name="阿米娅"]欢迎回到罗德岛。
这是旁白段落。
[multiline(name="凯尔希")]第一段，
[multiline(name="凯尔希", end=true)]第二段。
[Subtitle(text="屏幕中央字幕", x=300, y=350, alignment="center", size=24)]
[Subtitle(text="（续）", x=300, y=350, multi=true)]
[Subtitle(text="隐藏日志", hidelog=true)]
[animtext(name="group_location_stamp", pos="-400,-200")]<p=1>1097年 秋</><p=2>伦蒂尼姆</>
[EndTip]未完待续
''');

      final doc = ScriptReaderBuilder(
        script: script,
        catalog: _catalog(),
        doctorName: '指挥官',
      ).build();

      expect(doc.title, '序章');
      expect(doc.isVideoOnly, isFalse);
      expect(doc.totalLines, 6);
      expect(doc.locations.single.displayText, '1097年 秋 · 伦蒂尼姆');

      final lines = doc.blocks.whereType<ScriptLineBlock>().toList();
      expect(lines.length, 6);
      expect(lines[0].speaker, '阿米娅');
      expect(lines[0].text, '你好，指挥官。');
      expect(lines[0].rawText, '你好，{@nickname}。');
      expect(lines[0].groupedWithPrevious, isFalse);

      expect(lines[1].speaker, '阿米娅');
      expect(lines[1].groupedWithPrevious, isTrue);

      expect(lines[2].kind, ScriptLineKind.narration);
      expect(lines[2].speaker, '');

      expect(lines[3].speaker, '凯尔希');
      expect(lines[3].text, '第一段，第二段。');

      expect(lines[4].kind, ScriptLineKind.subtitle);
      expect(lines[4].text, '屏幕中央字幕（续）');

      expect(lines[5].kind, ScriptLineKind.endtip);
      expect(lines[5].text, '未完待续');
    });

    test('内联 CG 去重、连续差分聚合、忽略空关闭并回填后继跳转点', () {
      final script = StoryScript.parse('''
[Image(image="cg_01", fadetime=1)]
[Image(image="cg_01", fadetime=0.5)]
[Image(image="cg_01_diff", fadetime=0.5)]
[name="阿米娅"]看到那道光了吗？
[Image]
[showitem(image="item_letter")]
[name="凯尔希"]这是一封信。
''');

      final doc = ScriptReaderBuilder(
        script: script,
        catalog: _catalog(),
      ).build();

      final cgs = doc.blocks.whereType<ScriptCgBlock>().toList();
      expect(cgs.length, 2);
      expect(cgs[0].items.map((e) => e.key), ['cg_01', 'cg_01_diff']);
      // CG 跳转锚点回填到紧随其后的首句对白（commandIndex 3）。
      expect(cgs[0].jumpTarget?.commandIndex, 3);
      expect(cgs[1].items.single.kindLabel, '物品特写');
      expect(cgs[1].jumpTarget?.commandIndex, 6);
    });

    test('结构化选项分支、多选项共通分组与非默认分支 choiceOverrides 推导', () {
      final script = StoryScript.parse('''
[name="阿米娅"]请选择路线。
[Decision(options="走左路;走右路;&锁定路线", values="1;2;3")]
[Predicate(references="1")]
[name="阿米娅"]左边很安全。
[Predicate(references="2")]
[name="凯尔希"]右边藏着秘密伏笔。
[Predicate(references="1;2")]
[name="博士"]先汇合一下。
[Predicate(references="1;2;3")]
[name="阿米娅"]大家继续前进。
''');

      final doc = ScriptReaderBuilder(
        script: script,
        catalog: _catalog(),
      ).build();

      expect(doc.blocks.length, 3);
      final decision = doc.blocks[1] as ScriptDecisionBlock;
      expect(decision.options.length, 3);
      expect(decision.options[2].disabled, isTrue);
      expect(decision.branches.length, 3);
      expect(decision.branches[0].title, '走左路');
      expect(decision.branches[1].title, '走右路');
      expect(decision.branches[2].title, '选项 1 · 2 共通');

      // 分支 2 中的台词携带 choiceOverrides = {decisionIndex: '2'}。
      final branch2Line = decision.branches[1].blocks.single as ScriptLineBlock;
      expect(branch2Line.speaker, '凯尔希');
      expect(branch2Line.jumpTarget?.choiceOverrides, {1: '2'});

      // 搜索分支内关键词时，返回顶层决策索引及需自动展开的分支下标。
      final matches = doc.search('伏笔');
      expect(matches.length, 1);
      expect(matches.single.topLevelIndex, 1);
      expect(matches.single.expandedBranches, {1: {1}});

      // 汇合后的对白位于顶层块，不再带分支覆盖。
      final afterMerge = doc.blocks[2] as ScriptLineBlock;
      expect(afterMerge.text, '大家继续前进。');
      expect(afterMerge.jumpTarget?.choiceOverrides, isEmpty);
    });

    test('含 warp/label 的非常规剧本安全降级为线性渲染不丢句', () {
      final script = StoryScript.parse('''
[Decision(options="甲;乙", values="1;2")]
[Predicate(references="1")]
[name="干员A"]第一段。
[warp(name="end")]
[Predicate(references="2")]
[name="干员B"]第二段。
[label(name="end")]
[name="干员C"]结尾。
''');

      final doc = ScriptReaderBuilder(
        script: script,
        catalog: _catalog(),
      ).build();

      final lines = doc.blocks.whereType<ScriptLineBlock>().toList();
      expect(lines.map((l) => l.plainText), ['第一段。', '第二段。', '结尾。']);
    });

    test('决策后先播共通内容再立即汇合时不丢句且位于决策块之后', () {
      final script = StoryScript.parse('''
[Decision(options="回答甲;回答乙", values="1;2")]
[name="阿米娅"]无论你怎么选，这句话都会出现。
[Predicate]
[name="凯尔希"]继续前进。
''');
      final doc = ScriptReaderBuilder(
        script: script,
        catalog: _catalog(),
      ).build();

      expect(doc.blocks.length, 3);
      expect(doc.blocks[0], isA<ScriptDecisionBlock>());
      final decision = doc.blocks[0] as ScriptDecisionBlock;
      expect(decision.branches, isEmpty);
      final common = doc.blocks[1] as ScriptLineBlock;
      expect(common.plainText, '无论你怎么选，这句话都会出现。');
      expect(common.jumpTarget?.choiceOverrides, isEmpty);
      final after = doc.blocks[2] as ScriptLineBlock;
      expect(after.plainText, '继续前进。');
    });

    test('嵌套 decision 达到 2 层上限时安全收口降级且不丢失台词', () {
      final script = StoryScript.parse('''
[Decision(options="A1;A2", values="1;2")]
[Predicate(references="1")]
[name="甲"]一层内台词。
[Decision(options="B1;B2", values="1;2")]
[Predicate(references="1")]
[name="乙"]二层内台词。
[Decision(options="C1;C2", values="1;2")]
[Predicate(references="1")]
[name="丙"]三层内台词。
[Predicate]
[name="丁"]收尾。
''');
      final doc = ScriptReaderBuilder(
        script: script,
        catalog: _catalog(),
      ).build();

      // 确认全部 4 句台词均可通过搜索定位，无静默丢失。
      expect(doc.totalLines, 4);
      expect(doc.search('一层内台词'), isNotEmpty);
      expect(doc.search('二层内台词'), isNotEmpty);
      expect(doc.search('三层内台词'), isNotEmpty);
      expect(doc.search('收尾'), isNotEmpty);
    });

    test('地点印章剥离段内富文本标签，不露出原始标签文本', () {
      final script = StoryScript.parse('''
[animtext(name="group_location_stamp", pos="-400,-200")]<p=1><color=#ffffff>切尔诺伯格</color></><p=2><i>1097年12月</i></>
[name="阿米娅"]抵达目标区域。
''');
      final doc = ScriptReaderBuilder(
        script: script,
        catalog: _catalog(),
      ).build();

      expect(doc.locations.single.primary, '切尔诺伯格');
      expect(doc.locations.single.secondary, '1097年12月');
      expect(doc.locations.single.displayText, '切尔诺伯格 · 1097年12月');
    });

    test('越界 subtitle 与重复 id 非阻塞 sticker 不直指自身，改由后继停点回填', () {
      final script = StoryScript.parse('''
[Subtitle(text="越界字幕", x=-50, y=100)]
[Sticker(id="s1", text="首条贴纸", x=100, y=100)]
[Sticker(id="s1", text="同id再次触发不阻塞")]
[name="阿米娅"]合法停点。
''');
      final doc = ScriptReaderBuilder(
        script: script,
        catalog: _catalog(),
      ).build();

      final lines = doc.blocks.whereType<ScriptLineBlock>().toList();
      expect(lines.length, 4);
      // 越界 subtitle 回填到下一合法停点（index 1 的首条贴纸）。
      expect(lines[0].jumpTarget?.commandIndex, 1);
      // 首条合法贴纸直指自身（index 1）。
      expect(lines[1].jumpTarget?.commandIndex, 1);
      // 同 id 重复贴纸默认 block=false，回填到后继对白（index 3）。
      expect(lines[2].jumpTarget?.commandIndex, 3);
      expect(lines[3].jumpTarget?.commandIndex, 3);
    });
  });

  group('StoryEngine 分支覆盖与字幕跳转', () {
    test('seekToCommand 传入 choiceOverrides 可精准跳入非默认分支', () async {
      final script = StoryScript.parse('''
[name="阿米娅"]开始。
[Decision(options="选项一;选项二", values="1;2")]
[Predicate(references="1")]
[name="阿米娅"]选择了选项一。
[Predicate(references="2")]
[name="凯尔希"]选择了选项二。
[Predicate(references="1;2")]
[name="阿米娅"]汇合。
''');
      final engine = StoryEngine(script);
      addTearDown(engine.dispose);

      // 不传 choiceOverrides 时，选项二分支内的 commandIndex 5 无法到达。
      expect(await engine.seekToCommand(5), isFalse);

      // 传入 choiceOverrides = {1: '2'} 后，可精准定位到选项二分支。
      expect(
        await engine.seekToCommand(5, choiceOverrides: const {1: '2'}),
        isTrue,
      );
      expect(engine.state.speaker, '凯尔希');
      expect(engine.state.text, '选择了选项二。');
    });

    test('seekToCommand 支持定位到阻塞型 subtitle 指令', () async {
      final script = StoryScript.parse('''
[name="阿米娅"]第一句。
[Subtitle(text="黑屏字幕独白", x=300, y=350, alignment="center", size=24)]
[name="阿米娅"]第二句。
''');
      final engine = StoryEngine(script);
      addTearDown(engine.dispose);

      expect(await engine.seekToCommand(1), isTrue);
      expect(engine.state.subtitle?.text, '黑屏字幕独白');
    });

    test('越界 subtitle 与重复 id 非阻塞 sticker seek 失败时无副作用并恢复原现场', () async {
      final script = StoryScript.parse('''
[name="阿米娅"]初始现场句。
[Subtitle(text="越界字幕", x=-50, y=100)]
[Sticker(id="s1", text="首条贴纸", x=100, y=100)]
[Sticker(id="s1", text="同id再次触发不阻塞")]
[name="凯尔希"]尾句。
''');
      final engine = StoryEngine(script, typingInterval: Duration.zero);
      addTearDown(engine.dispose);

      // 先推进到第 1 句并暂停，建立有效现场。
      await engine.start();
      await engine.setPaused(true);
      expect(engine.state.text, '初始现场句。');
      expect(engine.waitingInput, isTrue);

      // 1. 越界 subtitle（index 1）在入口即拒绝，现场完好。
      expect(await engine.seekToCommand(1), isFalse);
      expect(engine.state.text, '初始现场句。');
      expect(engine.waitingInput, isTrue);
      expect(engine.paused, isTrue);

      // 2. 同 id 重复 sticker（index 3）在重放阶段因 existing!=null 不阻塞而失败，
      //    必须自动回滚到跳转前的第 1 句现场，而非停在空舞台。
      expect(await engine.seekToCommand(3), isFalse);
      expect(engine.state.text, '初始现场句。');
      expect(engine.waitingInput, isTrue);
      expect(engine.paused, isTrue);
    });
  });

  group('PlaybackSettings 阅读偏好序列化', () {
    test('旧版 JSON 缺失阅读字段时平滑回退默认值并支持新字段读写', () {
      final legacy = PlaybackSettings.fromJson({
        'master': 0.5,
        'lightTheme': true,
      });
      expect(legacy.storyOpenMode, StoryOpenMode.theater);
      expect(legacy.readerFontSize, PlaybackSettings.defaultReaderFontSize);
      expect(legacy.readerShowAvatars, isTrue);
      expect(legacy.readerShowCg, isTrue);
      expect(legacy.readerBranchExpandMode, ReaderBranchExpandMode.first);

      final updated = legacy.copyWith(
        storyOpenMode: StoryOpenMode.script,
        readerFontSize: 20,
        readerShowAvatars: false,
        readerShowCg: false,
        readerBranchExpandMode: ReaderBranchExpandMode.all,
      );
      final restored = PlaybackSettings.fromJson(updated.toJson());
      expect(restored.storyOpenMode, StoryOpenMode.script);
      expect(restored.readerFontSize, 20);
      expect(restored.readerShowAvatars, isFalse);
      expect(restored.readerShowCg, isFalse);
      expect(restored.readerBranchExpandMode, ReaderBranchExpandMode.all);
    });
  });
}

import 'dart:convert';

import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

void main() {
  group('EditorPatch 批量结构与指令操作', () {
    test('支持 set_metadata、批内 tempRef、insert_scene/beat/commands、update_args 与 unset', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);

      final result = EditorPatch.apply(
        project: project,
        refs: refs,
        operations: [
          {'op': 'set_metadata', 'title': '雨夜站台'},
          {
            'op': 'insert_scene',
            'title': '第三幕',
            'tempRef': 'new_scene',
            'after': 's2',
          },
          {
            'op': 'insert_beat',
            'sceneRef': 'new_scene',
            'title': '尾声',
            'tempRef': 'new_beat',
          },
          {
            'op': 'insert_commands',
            'beatRef': 'new_beat',
            'commands': [
              {'tag': 'dialog', 'args': <String, String>{}},
              {'tag': 'stopmusic', 'args': {'fadetime': '0.2'}},
              {
                'tag': 'dialogue',
                'args': {'name': '阿米娅', 'text': '雨停了。'},
              },
            ],
          },
          {
            'op': 'insert_commands',
            'beatRef': 'new_beat',
            'tempRef': 'new_cmd',
            'commands': [
              {
                'tag': 'dialogue',
                'args': {'name': '凯尔希', 'text': '准备出发。'},
              },
            ],
          },
          {
            'op': 'update_args',
            'commandRef': 'c2',
            'args': {'time': '0.5'},
          },
          {
            'op': 'update_args',
            'commandRef': 'new_cmd',
            'unset': ['name'],
          },
          {
            'op': 'set_marker',
            'ref': 'new_beat',
            'color': 'cyan',
            'note': '收尾确认',
          },
        ],
      );

      expect(result.project.title, '雨夜站台');
      expect(result.project.scenes.length, 3);
      expect(result.tempRefs['new_scene'], isNotNull);
      expect(result.tempRefs['new_beat'], isNotNull);
      expect(result.tempRefs['new_cmd'], isNotNull);
      // 原 project 与 refs 不被修改
      expect(project.title, '测试作品');
      expect(project.scenes.length, 2);
      // 更新参数生效
      expect(result.project.scenes[0].beats[0].commands[1].args['time'], '0.5');
      // unset 移除了 name
      final lastBeat = result.project.scenes[2].beats.last;
      expect(lastBeat.marker.color, 'cyan');
      expect(lastBeat.marker.note, '收尾确认');
      expect(lastBeat.commands.last.args.containsKey('name'), isFalse);
      expect(lastBeat.commands.last.args['text'], '准备出发。');

      {
        final project = sampleProject();
        final refs = EditorRefTable.fromProject(project);
        final result = EditorPatch.apply(
          project: project,
          refs: refs,
          operations: [
            {'op': 'set_marker', 'ref': 'b1', 'color': 'red'},
            {'op': 'set_marker', 'ref': 'b2', 'color': 'cyan'},
          ],
        );
        expect(result.changes[0]['affectedRefs'], ['b1']);
        expect(result.changes[1]['affectedRefs'], ['b2']);
      }
    });

    test('支持 replace_command、replace_raw（保留未知参数并拒绝多条指令）、move、duplicate、remove', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);

      final result = EditorPatch.apply(
        project: project,
        refs: refs,
        operations: [
          {
            'op': 'replace_command',
            'ref': 'c2',
            'tag': 'delay',
            'args': {'time': '0.3'},
          },
          {
            'op': 'replace_raw',
            'commandRef': 'c3',
            'raw': '[CustomEffect(alpha=0.5, unknownParam="keep_me")]',
          },
          {'op': 'duplicate', 'ref': 'c1', 'tempRef': 'dup_c1'},
          {'op': 'move', 'ref': 'dup_c1', 'beatRef': 'b3', 'before': 'c4'},
          {'op': 'remove', 'ref': 'c2'},
        ],
      );

      // 未知 raw 指令原文完整保留
      final rawCmd = result.project.scenes[0].beats[1].commands[0];
      expect(rawCmd.raw, contains('unknownParam="keep_me"'));
      // duplicate 分配了新引用并成功跨幕移动到 b3
      final dupRef = result.tempRefs['dup_c1']!;
      expect(dupRef, isNot('c1'));
      expect(result.refs.beatRefOf(dupRef), 'b3');
      // remove 使 c2 失效
      expect(result.refs.isValid('c2'), isFalse);
      expect(result.removedRefs, contains('c2'));

      // replace_raw 传入多条指令必须拒绝
      expect(
        () => EditorPatch.apply(
          project: project,
          refs: refs,
          operations: [
            {
              'op': 'replace_raw',
              'commandRef': 'c1',
              'raw': '[delay(time=1)]\n[delay(time=2)]',
            },
          ],
        ),
        throwsA(
          isA<EditorToolError>()
              .having((e) => e.code, 'code', EditorToolError.invalidOperation)
              .having((e) => e.failedOpIndex, 'failedOpIndex', 0),
        ),
      );
    });

    test('支持 insert_dialogues、import_script 与素材 attach/replace/rename', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);
      final bgA = EditorAsset.create('rain_a.png', pngBytes(1280, 720), width: 1280, height: 720);
      final bgB = EditorAsset.create('rain_b.png', pngBytes(1280, 720, padding: 8), width: 1280, height: 720);

      final result = EditorPatch.apply(
        project: project,
        refs: refs,
        availableAssets: {bgA.key: bgA, bgB.key: bgB},
        operations: [
          {
            'op': 'insert_dialogues',
            'beatRef': 'b1',
            'lines': [
              {'speaker': '凯尔希', 'text': '注意时间。'},
              {'speaker': '阿米娅', 'text': '明白了。'},
            ],
          },
          {
            'op': 'attach_asset',
            'name': bgA.name,
            'assetRef': bgA.key,
          },
          {
            'op': 'attach_asset',
            'name': bgB.name,
            'assetRef': bgB.key,
          },
          {
            'op': 'update_args',
            'ref': 'c3',
            'args': {'image': bgA.key},
          },
          {
            'op': 'rename_asset',
            'key': bgA.key,
            'name': 'rain_station_v1.png',
          },
          {
            'op': 'replace_asset',
            'type': 'background',
            'key': bgA.key,
            'newKey': bgB.key,
          },
        ],
      );

      expect(result.project.scenes[0].beats[0].commands.length, 4);
      expect(result.project.scenes[0].beats[1].commands[0].args['image'], bgB.key);
      expect(result.project.assets.containsKey(bgB.key), isTrue);
      expect(result.project.assets[bgA.key]?.name, 'rain_station_v1.png');
    });

    test('中间操作失败整体回滚并携带 failedOpIndex；限定范围禁止越界修改', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);

      expect(
        () => EditorPatch.apply(
          project: project,
          refs: refs,
          operations: [
            {'op': 'set_metadata', 'title': '不应生效'},
            {'op': 'remove', 'ref': 'non_existent_ref'},
          ],
        ),
        throwsA(
          isA<EditorToolError>()
              .having((e) => e.failedOpIndex, 'failedOpIndex', 1)
              .having((e) => e.code, 'code', EditorToolError.staleReference),
        ),
      );
      expect(project.title, '测试作品');

      // 范围仅限 s1 时修改 s2 内的 c4 必须返回 PERMISSION_DENIED
      expect(
        () => EditorPatch.apply(
          project: project,
          refs: refs,
          scope: const EditorScope.limited(sceneRefs: {'s1'}),
          operations: [
            {
              'op': 'update_args',
              'commandRef': 'c4',
              'args': {'text': '越权修改'},
            },
          ],
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.permissionDenied,
          ),
        ),
      );
    });

    test('attach_asset 为暂存 PNG 补齐无扩展名中文名并保留 local_<sha256> 键', () {
      final source = EditorAsset.create(
        'generated_abc.png',
        pngBytes(1024, 1536),
        width: 1024,
        height: 1536,
      );
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);

      final first = EditorPatch.apply(
        project: project,
        refs: refs,
        availableAssets: {source.key: source},
        operations: [
          {
            'op': 'attach_asset',
            'name': '兜帽博士立绘',
            'assetRef': source.key,
          },
        ],
      );
      expect(first.project.assets.containsKey(source.key), isTrue);
      expect(first.project.assets[source.key]?.name, '兜帽博士立绘.png');
      expect(first.attachedAssets.keys, [source.key]);

      // existing 已在 assets 中时用同一 key 改显示名，仍保留字节哈希键。
      final renamed = EditorPatch.apply(
        project: first.project,
        refs: first.refs,
        operations: [
          {
            'op': 'attach_asset',
            'name': '改名后的立绘',
            'assetRef': source.key,
          },
        ],
      );
      expect(renamed.project.assets.keys, [source.key]);
      expect(renamed.project.assets[source.key]?.name, '改名后的立绘.png');
      expect(source.key, startsWith('local_'));

      {
        final source = EditorAsset.create(
          'cover.png',
          pngBytes(320, 240),
          width: 320,
          height: 240,
        );
        final project = sampleProject();
        final result = EditorPatch.apply(
          project: project,
          refs: EditorRefTable.fromProject(project),
          availableAssets: {source.key: source},
          operations: [
            {
              'op': 'attach_asset',
              'name': 'cover.jpg',
              'assetRef': source.key,
            },
          ],
        );
        expect(result.project.assets[source.key]?.name, 'cover.png');
      }
      {
        final project = sampleProject();
        final result = EditorPatch.apply(
          project: project,
          refs: EditorRefTable.fromProject(project),
          operations: [
            {
              'op': 'attach_asset',
              'name': '无后缀立绘',
              'base64': base64Encode(pngBytes(32, 48)),
            },
          ],
        );
        final asset = result.project.assets.values.single;
        expect(asset.name, '无后缀立绘.png');
        expect(asset.key, startsWith('local_'));
        expect(asset.width, 32);
        expect(asset.height, 48);
      }
    });



    test('attach_asset 对非法魔数与超限尺寸返回 unsupportedAsset', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);

      expect(
        () => EditorPatch.apply(
          project: project,
          refs: refs,
          operations: [
            {
              'op': 'attach_asset',
              'name': '坏图.png',
              'base64': base64Encode([1, 2, 3, 4]),
            },
          ],
        ),
        throwsA(
          isA<EditorToolError>()
              .having((e) => e.code, 'code', EditorToolError.unsupportedAsset)
              .having((e) => e.failedOpIndex, 'failedOpIndex', 0)
              .having((e) => e.message, 'message', contains('魔数')),
        ),
      );

      expect(
        () => EditorPatch.apply(
          project: project,
          refs: refs,
          operations: [
            {
              'op': 'attach_asset',
              'name': '超大图.png',
              'base64': base64Encode(pngBytes(9000, 100)),
            },
          ],
        ),
        throwsA(
          isA<EditorToolError>()
              .having((e) => e.code, 'code', EditorToolError.unsupportedAsset)
              .having((e) => e.failedOpIndex, 'failedOpIndex', 0)
              .having((e) => e.message, 'message', contains('8192')),
        ),
      );
    });


    test('set_metadata 兼容 args.title、警告 description 并拒绝空写入', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);
      final viaArgs = EditorPatch.apply(
        project: project,
        refs: refs,
        operations: [
          {
            'op': 'set_metadata',
            'args': {'title': '参数标题'},
          },
        ],
      );
      expect(viaArgs.project.title, '参数标题');
      expect(viaArgs.changes.single['affectedRefs'], ['title']);

      final withDescription = EditorPatch.apply(
        project: project,
        refs: refs,
        operations: [
          {
            'op': 'set_metadata',
            'title': '新标题',
            'args': {'description': '不支持'}
          },
        ],
      );
      expect(withDescription.project.title, '新标题');
      expect(withDescription.warnings.join(), contains('description'));

      expect(
        () => EditorPatch.apply(
          project: project,
          refs: refs,
          operations: [
            {'op': 'set_metadata', 'description': '只有描述'},
          ],
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.invalidOperation,
          ),
        ),
      );
      expect(
        () => EditorPatch.apply(
          project: project,
          refs: refs,
          operations: [
            {'op': 'set_metadata', 'title': '  '},
          ],
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.invalidOperation,
          ),
        ),
      );
      {
        final project = sampleProject();
        final refs = EditorRefTable.fromProject(project);
        final result = EditorPatch.apply(
          project: project,
          refs: refs,
          operations: [
            {'op': 'insert_beat', 'sceneRef': 's1', 'beatTitle': '备选标题'},
            {'op': 'insert_beat', 'sceneRef': 's1'},
            {'op': 'rename', 'ref': 's1', 'title': '改名第一幕'},
            {'op': 'rename', 'beatRef': 'b1', 'title': '改名分镜'},
          ],
        );
        expect(result.project.scenes[0].title, '改名第一幕');
        expect(
          result.project.scenes[0].beats.map((beat) => beat.title).toList(),
          ['改名分镜', '转景', '备选标题', '新分镜'],
        );

        expect(
          () => EditorPatch.apply(
            project: project,
            refs: refs,
            operations: [
              {'op': 'rename', 'ref': 'c1', 'title': '非法'},
            ],
          ),
          throwsA(
            isA<EditorToolError>().having(
              (e) => e.message,
              'message',
              contains('重命名仅支持幕或分镜引用'),
            ),
          ),
        );
        expect(
          () => EditorPatch.apply(
            project: project,
            refs: refs,
            operations: [
              {'op': 'rename', 'ref': 's1', 'title': ' '},
            ],
          ),
          throwsA(
            isA<EditorToolError>().having(
              (e) => e.code,
              'code',
              EditorToolError.invalidOperation,
            ),
          ),
        );
        expect(
          () => EditorPatch.apply(
            project: project,
            refs: refs,
            scope: const EditorScope.limited(sceneRefs: {'s1'}),
            operations: [
              {'op': 'rename', 'ref': 's2', 'title': '越权'},
            ],
          ),
          throwsA(
            isA<EditorToolError>().having(
              (e) => e.code,
              'code',
              EditorToolError.permissionDenied,
            ),
          ),
        );
      }
      {
        final project = sampleProject();
        final refs = EditorRefTable.fromProject(project);
        expect(
          () => EditorPatch.apply(
            project: project,
            refs: refs,
            operations: [
              {
                'op': 'set_marker',
                'ref': 'b1',
                'marker': {'color': 'pink'},
              },
            ],
          ),
          throwsA(
            isA<EditorToolError>()
                .having((e) => e.code, 'code', EditorToolError.invalidOperation)
                .having((e) => e.message, 'message', contains('不支持的标记颜色')),
          ),
        );
        expect(
          () => EditorPatch.apply(
            project: project,
            refs: refs,
            operations: [
              {'op': 'set_marker', 'ref': 'b1', 'color': 'orange'},
            ],
          ),
          throwsA(
            isA<EditorToolError>().having(
              (e) => e.code,
              'code',
              EditorToolError.invalidOperation,
            ),
          ),
        );
      }

    });



    test('insert_commands 省略 beatRef 时可从 after/before 反查并校验跨分镜与权限', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);
      final afterRes = EditorPatch.apply(
        project: project,
        refs: refs,
        operations: [
          {
            'op': 'insert_commands',
            'after': 'c1',
            'commands': [
              {
                'tag': 'delay',
                'args': {'time': '0.5'},
              },
            ],
          },
        ],
      );
      expect(afterRes.project.scenes[0].beats[0].commands.length, 3);
      expect(
        afterRes.project.scenes[0].beats[0].commands[1].args['time'],
        '0.5',
      );

      final beforeRes = EditorPatch.apply(
        project: project,
        refs: EditorRefTable.fromProject(project),
        operations: [
          {
            'op': 'insert_commands',
            'before': 'c3',
            'commands': [
              {
                'tag': 'delay',
                'args': {'time': '0.2'},
              },
            ],
          },
        ],
      );
      expect(beforeRes.project.scenes[0].beats[1].commands[0].tag, 'delay');

      expect(
        () => EditorPatch.apply(
          project: project,
          refs: EditorRefTable.fromProject(project),
          operations: [
            {
              'op': 'insert_commands',
              'before': 'c1',
              'after': 'c3',
              'commands': [
                {
                  'tag': 'delay',
                  'args': {'time': '1'},
                },
              ],
            },
          ],
        ),
        throwsA(
          isA<EditorToolError>()
              .having((e) => e.code, 'code', EditorToolError.invalidOperation)
              .having((e) => e.message, 'message', contains('同一分镜')),
        ),
      );

      expect(
        () => EditorPatch.apply(
          project: project,
          refs: EditorRefTable.fromProject(project),
          scope: const EditorScope.limited(beatRefs: {'b1'}),
          operations: [
            {
              'op': 'insert_commands',
              'after': 'c3',
              'commands': [
                {
                  'tag': 'delay',
                  'args': {'time': '1'},
                },
              ],
            },
          ],
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.permissionDenied,
          ),
        ),
      );

      expect(
        () => EditorPatch.apply(
          project: project,
          refs: EditorRefTable.fromProject(project),
          operations: [
            {
              'op': 'insert_commands',
              'commands': [
                {
                  'tag': 'delay',
                  'args': {'time': '1'},
                },
              ],
            },
          ],
        ),
        throwsA(
          isA<EditorToolError>()
              .having((e) => e.code, 'code', EditorToolError.invalidOperation)
              .having((e) => e.message, 'message', contains('beatRef')),
        ),
      );
    });

    test('insert_commands 禁止字符串指令静默退化为 rawOnly，显式 raw 对象仍保留', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);
      final structured = EditorPatch.apply(
        project: project,
        refs: refs,
        operations: [
          {
            'op': 'insert_commands',
            'beatRef': 'b1',
            'commands': ['[delay(time="2")]'],
          },
        ],
      );
      expect(structured.project.scenes[0].beats[0].commands.last.raw, isNull);
      expect(
        structured.project.scenes[0].beats[0].commands.last.args['time'],
        '2',
      );

      for (final bad in [
        '[unknown_cmd(foo="1")]',
        '[delay(unknown="1")]',
        '[delay(time="")]',
      ]) {
        expect(
          () => EditorPatch.apply(
            project: project,
            refs: EditorRefTable.fromProject(project),
            operations: [
              {
                'op': 'insert_commands',
                'beatRef': 'b1',
                'commands': [bad],
              },
            ],
          ),
          throwsA(
            isA<EditorToolError>()
                .having((e) => e.code, 'code', EditorToolError.invalidOperation)
                .having((e) => e.message, 'message', contains('结构化指令')),
          ),
        );
      }

      final explicitRaw = EditorPatch.apply(
        project: project,
        refs: EditorRefTable.fromProject(project),
        operations: [
          {
            'op': 'insert_commands',
            'beatRef': 'b1',
            'commands': [
              {'raw': '[unknown_cmd(foo="1")]'},
            ],
          },
        ],
      );
      expect(
        explicitRaw.project.scenes[0].beats[0].commands.last.raw,
        '[unknown_cmd(foo="1")]',
      );
    });
  });
}

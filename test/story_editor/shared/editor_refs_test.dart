import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

void main() {
  group('EditorRefTable 稳定引用', () {
    test('从作品构建并分配 scene/beat/command 引用', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);
      expect(refs.sceneRefs, ['s1', 's2']);
      expect(refs.beatRefsOf('s1'), ['b1', 'b2']);
      expect(refs.beatRefsOf('s2'), ['b3']);
      expect(refs.commandRefsOf('b1'), ['c1', 'c2']);
      expect(refs.commandRefsOf('b2'), ['c3']);
      expect(refs.commandRefsOf('b3'), ['c4']);
      expect(refs.matches(project), isTrue);
      expect(refs.isValid('s1'), isTrue);
      expect(refs.isValid('b2'), isTrue);
      expect(refs.isValid('c4'), isTrue);
      expect(refs.sceneRefOf('c2'), 's1');
      expect(refs.beatRefOf('c2'), 'b1');
      expect(refs.sceneRefAt(1), 's2');
      expect(refs.beatRefAt(0, 1), 'b2');
      expect(refs.commandRefAt(1, 0, 0), 'c4');
      expect(refs.beatLocation('b2'), (scene: 0, beat: 1));
      expect(refs.commandLocation('c3'), (scene: 0, beat: 1, command: 0));
    });

    test('移动保留引用，新增分配新引用，删除使旧引用失效', () {
      final refs = EditorRefTable.fromProject(sampleProject());
      refs.moveScene(0, 1);
      expect(refs.sceneRefs, ['s2', 's1']);
      expect(refs.beatRefsOf('s1'), ['b1', 'b2']);
      expect(refs.commandRefsOf('b1'), ['c1', 'c2']);

      refs.moveBeat(1, 0, 1, 1);
      expect(refs.beatRefsOf('s1'), ['b2', 'b1']);
      expect(refs.commandLocation('c1')?.scene, 1);

      expect(refs.addScene(0), 's3');
      expect(refs.addBeat(0, 0), 'b4');
      expect(refs.addCommand(0, 0, 0), 'c5');
      expect(refs.sceneRefs.length, 3);
      expect(refs.beatRefsOf('s3'), ['b4']);
      expect(refs.commandRefsOf('b4'), ['c5']);

      final removedScene = refs.removeScene(2);
      expect(removedScene, 's1');
      expect(refs.isValid('s1'), isFalse);
      expect(refs.invalidated, containsAll(['s1', 'b1', 'b2', 'c1', 'c2']));
      expect(refs.sceneIndex('s1'), isNull);
      expect(refs.isValid('s2'), isTrue);

      {
        final refs = EditorRefTable.fromProject(sampleProject());
        refs.removeCommand(0, 0, 0);
        expect(refs.commandRefsOf('b1'), ['c2']);
        expect(refs.invalidated, contains('c1'));
        expect(refs.isValid('c1'), isFalse);

        refs.removeBeat(0, 1);
        expect(refs.beatRefsOf('s1'), ['b1']);
        expect(refs.invalidated, containsAll(['b2', 'c3']));

        refs.removeScene(0);
        expect(refs.sceneRefs, ['s2']);
        expect(refs.invalidated, containsAll(['s1', 'b1', 'c2']));

      }
      {
        final refs = EditorRefTable.fromProject(sampleProject());
        final clone = refs.clone();
        clone.removeBeat(0, 0);
        expect(refs.isValid('b1'), isTrue);
        expect(clone.isValid('b1'), isFalse);
      }

    });


    test('序列化往返校验作品形状', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);
      final decoded = EditorRefTable.decode(refs.encode(), project: project);
      expect(decoded.matches(project), isTrue);
      expect(decoded.sceneRefs, refs.sceneRefs);
      expect(decoded.commandRefsOf('b1'), ['c1', 'c2']);

      final changed = EditorProject(
        id: project.id,
        title: project.title,
        scenes: [project.scenes.first],
      );
      expect(
        () => EditorRefTable.decode(refs.encode(), project: changed),
        throwsFormatException,
      );
    });

    test('整份重导入重置并使旧引用全部失效', () {
      final project = sampleProject();
      final refs = EditorRefTable.fromProject(project);
      final changed = EditorProject(
        id: project.id,
        title: project.title,
        scenes: [project.scenes.first],
      );
      final fresh = refs.reset(changed);
      expect(fresh.matches(changed), isTrue);
      expect(fresh.isValid('s2'), isFalse);
      expect(fresh.invalidated, containsAll(refs.allRefs));
      expect(fresh.realign(changed), same(fresh));

      {
        final project = sampleProject();
        final refs = EditorRefTable.fromProject(project);
        final changed = project.copyWith(
          scenes: [
            EditorScene('第一幕', [project.scenes.first.beats.first]),
            project.scenes.last,
          ],
        );
        expect(refs.matches(changed), isFalse);
        final realigned = refs.realign(changed);
        expect(realigned.matches(changed), isTrue);
        expect(realigned.invalidated, contains('b2'));
        expect(realigned.isValid('b1'), isFalse);
      }

    });


  });

  group('选区与权限模型', () {
    test('EditorActiveContext JSON 往返，所有字段可空', () {
      const empty = EditorActiveContext();
      expect(empty.toJson()['sceneRef'], isNull);
      expect(empty.isEmpty, isTrue);
      expect(EditorActiveContext.fromJson(null), isNull);
      expect(EditorActiveContext.fromJson(const {})!.isEmpty, isTrue);

      const context = EditorActiveContext(
        sceneRef: 's1',
        beatRef: 'b2',
        commandRefs: ['c1', 'c2'],
        playheadTimeMs: 1500,
      );
      final restored = EditorActiveContext.fromJson(context.toJson())!;
      expect(restored.sceneRef, 's1');
      expect(restored.beatRef, 'b2');
      expect(restored.commandRefs, ['c1', 'c2']);
      expect(restored.playheadTimeMs, 1500);
    });

    test('EditorScope 判定幕/分镜/指令授权范围', () {
      final refs = EditorRefTable.fromProject(sampleProject());
      const whole = EditorScope.all();
      expect(whole.allows(refs, 'c4'), isTrue);
      expect(EditorScope.fromJson(whole.toJson()).wholeProject, isTrue);

      const limited = EditorScope.limited(sceneRefs: {'s1'}, beatRefs: {'b3'});
      expect(limited.allows(refs, 's1'), isTrue);
      expect(limited.allows(refs, 'b1'), isTrue);
      expect(limited.allows(refs, 'b2'), isTrue);
      expect(limited.allows(refs, 'c2'), isTrue);
      expect(limited.allows(refs, 'b3'), isTrue);
      expect(limited.allows(refs, 'c4'), isTrue);
      expect(limited.allows(refs, 's2'), isFalse);
      final restored = EditorScope.fromJson(limited.toJson());
      expect(restored.sceneRefs, {'s1'});
      expect(restored.beatRefs, {'b3'});
    });

    test('SessionPermission 读写级别与授权字段', () {
      const readOnly = SessionPermission.readOnly();
      expect(readOnly.canWrite, isFalse);
      expect(readOnly.allowsAttachment('att1'), isFalse);
      expect(readOnly.allowsImportPath('/tmp/a.png'), isFalse);

      const write = SessionPermission.readWrite(
        allowImageEgress: true,
        allowedAttachmentRefs: {'att1'},
        allowedImportDirs: {'C:/imports'},
      );
      expect(write.canWrite, isTrue);
      expect(write.allowsAttachment('att1'), isTrue);
      expect(write.allowsAttachment('att2'), isFalse);
      expect(write.allowsImportPath('C:/imports/a.png'), isTrue);
      expect(write.allowsImportPath('C:\\imports\\sub\\a.png'), isTrue);
      expect(write.allowsImportPath('C:/imports2/a.png'), isFalse);
      final restored = SessionPermission.fromJson(write.toJson());
      expect(restored.canWrite, isTrue);
      expect(restored.allowImageEgress, isTrue);
      expect(restored.allowedAttachmentRefs, {'att1'});
      expect(restored.allowedImportDirs, {'C:/imports'});
    });

    test('SessionPermission.allowsImportPath 拦截路径穿越、边界逃逸并规范化分隔符与盘符大小写', () {
      const permission = SessionPermission.readWrite(
        allowedImportDirs: {
          'C:/imports/',
          '/tmp/foo',
          r'\\server\share\dir',
        },
      );
      final cases = <(String path, bool allowed)>[
        ('C:/imports/a.png', true),
        (r'c:\IMPORTS\sub\a.png', true),
        ('C:/imports/./a.png', true),
        ('C:/imports//sub//a.png', true),
        ('C:/imports/foo..bar.png', true),
        ('C:/imports', true),
        ('C:/imports2/a.png', false),
        ('D:/imports/a.png', false),
        ('C:/imports/../secret.png', false),
        (r'C:\imports\sub\..\..\secret.png', false),
        ('C:/imports/..', false),
        ('C:/imports/a\u0000.png', false),
        ('C:imports/a.png', false),
        ('/tmp/foo', true),
        ('/tmp/foo/a.png', true),
        ('/tmp/foobar/a.png', false),
        ('/tmp/foobar', false),
        ('/tmp/foo/../bar/a.png', false),
        ('/tmp/foo/./nested/a.png', true),
        (r'\\SERVER\share\dir\a.png', true),
        (r'\\server\share\dir2\a.png', false),
        (r'\\server\share\dir\..\other\a.png', false),
      ];
      for (final (path, expected) in cases) {
        expect(
          permission.allowsImportPath(path),
          expected,
          reason: '路径判定不符合预期: $path',
        );
      }

      const roots = SessionPermission.readWrite(
        allowedImportDirs: {'/', 'C:/'},
      );
      expect(roots.allowsImportPath('/a/b.png'), isTrue);
      expect(roots.allowsImportPath('relative/a.png'), isFalse);
      expect(roots.allowsImportPath('c:/a.png'), isTrue);
      expect(roots.allowsImportPath('d:/a.png'), isFalse);
      expect(roots.allowsImportPath('C:/a/../b.png'), isFalse);
    });
  });
}

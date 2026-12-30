import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/preview_runner/preview_runner.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';

EditorProject sampleProject({String title = '测试作品'}) => EditorProject(
  id: 'a' * 32,
  title: title,
  scenes: [
    EditorScene('第一幕', [
      StoryBeat('相遇', [
        const EditCommand('dialogue', {'name': '阿米娅', 'text': '你终于到了。'}),
        const EditCommand('delay', {'time': '2'}),
      ]),
      StoryBeat('转景', [
        const EditCommand('background', {'image': 'bg_corridor'}),
      ]),
    ]),
    EditorScene('第二幕', [
      StoryBeat('道别', [
        const EditCommand('dialogue', {'name': '博士', 'text': '再见。'}),
      ]),
    ]),
  ],
);

/// 最小 PNG 头，满足魔数与宽高校验即可。
Uint8List pngBytes(int width, int height, {int padding = 0}) {
  final out = Uint8List(33 + padding);
  const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  out.setRange(0, 8, sig);
  out[8] = 0;
  out[9] = 0;
  out[10] = 0;
  out[11] = 13;
  out.setRange(12, 16, 'IHDR'.codeUnits);
  final data = ByteData.sublistView(out, 16, 24);
  data.setUint32(0, width);
  data.setUint32(4, height);
  return out;
}

Uint8List mp3Bytes({int padding = 0}) {
  final out = Uint8List(64 + padding);
  out.setRange(0, 3, 'ID3'.codeUnits);
  out[3] = 3;
  return out;
}

class FakeWorkspaceRepository implements EditorWorkspaceRepository {
  FakeWorkspaceRepository([Iterable<EditorProject> initial = const []]) {
    for (final project in initial) {
      projects[project.id] = project;
    }
  }

  final Map<String, EditorProject> projects = {};

  @override
  Future<List<EditorProject>> listProjects() async => projects.values.toList();

  @override
  Future<EditorProject?> load(String id) async => projects[id];

  @override
  Future<void> save(EditorProject project) async {
    projects[project.id] = project;
  }

  @override
  Future<void> delete(String id) async {
    projects.remove(id);
  }
}

class FakePreviewFrameRenderer implements PreviewFrameRenderer {
  FakePreviewFrameRenderer({
    this.uniqueBytes = false,
    this.bytes,
    this.onRender,
  });

  final bool uniqueBytes;
  final Uint8List? bytes;
  Future<void> Function(int call)? onRender;
  int renderCalls = 0;
  int sheetCalls = 0;
  int? sheetTileCount;

  @override
  Future<Uint8List?> renderFrame(PreviewRenderRequest request) async {
    renderCalls++;
    await onRender?.call(renderCalls);
    if (uniqueBytes) {
      return Uint8List.fromList([1, 2, 3, renderCalls & 0xff]);
    }
    return bytes ?? Uint8List.fromList([9, 9, 9]);
  }

  @override
  Future<Uint8List?> composeContactSheet({
    required List<PreviewFrame> frames,
    required int width,
    required int height,
  }) async {
    sheetCalls++;
    sheetTileCount = frames.length;
    return bytes ?? Uint8List.fromList([7, 7, frames.length]);
  }
}

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

class EditorStorageFake extends EditorStorage {
  EditorStorageFake({this.roundTripJsonImport = false, this.beforeSave});

  final bool roundTripJsonImport;
  Future<void> Function(EditorProject project)? beforeSave;
  final Map<String, EditorProject> projects = {};
  final List<(String title, String ext, Uint8List bytes)> exported = [];
  final Map<String, EditorPosition> positions = {};
  int contentWrites = 0;

  Uint8List? get lastExportedBytes =>
      exported.isEmpty ? null : exported.last.$3;

  @override
  Future<void> savePosition(
    String id,
    DateTime revision,
    EditorPosition position,
  ) async {
    if (projects[id]?.updatedAt == revision) positions[id] = position;
  }

  @override
  Future<List<EditorProject>> list() async =>
      projects.values.toList(growable: false);

  @override
  Future<void> save(EditorProject project) async {
    await beforeSave?.call(project);
    projects[project.id] = project;
    contentWrites++;
  }

  @override
  Future<void> delete(String id) async {
    projects.remove(id);
  }

  @override
  Future<EditorProject?> importProject({
    int assetLimit = maxProjectBytes,
  }) async => roundTripJsonImport && exported.isNotEmpty
      ? EditorProject.decode(exported.last.$3, assetLimit: assetLimit)
      : null;

  @override
  Future<(String, Uint8List)?> pickMedia({required bool image}) async => null;

  @override
  Future<void> exportFile(
    String title,
    String extension,
    Uint8List bytes,
  ) async {
    if (roundTripJsonImport) {
      expect(extension, 'json');
    }
    exported.add((title, extension, bytes));
  }
}

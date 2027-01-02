import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'build.dart' show writeOutput;
import 'catalog.dart';

/// 将验收通过的快照打包为只读文本资源；不包含图片或下载缓存。
/// 若构建目录包含 `lore_extra/`，自动同步打包至 [loreExtraDestination]
/// （缺省为与 [destination] 同级的 `lore_extra/` 目录）。
Future<String> bundleArchive(
  Directory source,
  Directory destination, {
  Directory? loreExtraDestination,
}) async {
  Future<Map<String, dynamic>> read(String name) async => object(
    jsonDecode(await File('${source.path}/$name').readAsString()),
    name,
  );
  final report = await read('report.json');
  final index = await read('index.json');
  if (report['releaseReady'] != true ||
      object(index['coverage'], 'coverage')['complete'] != true ||
      report['generatedAt'] != index['generatedAt']) {
    throw StateError('仅允许打包完整且通过质量验收的同一批人物数据');
  }
  final details = <String, String>{};
  final hashes = <String, String>{};
  for (final value in array(index['people'], 'people')) {
    final person = object(value, 'person');
    final filename = detailFilename(person['id'] as String);
    if (person['detailFile'] != filename) {
      throw FormatException('详情引用不安全：${person['detailFile']}');
    }
    final detail = await read('details/$filename');
    if (detail['id'] != person['id']) {
      throw FormatException('详情人物不匹配：$filename');
    }
    details[filename] = jsonEncode(detail);
    hashes[filename] = sha256
        .convert(utf8.encode(details[filename]!))
        .toString();
  }
  index.remove('stage');
  final statistics = object(report['statistics'], 'statistics');
  final artwork = statistics['artVerification'];
  index['quality'] = {
    'namedLineCoverage': statistics['namedLineCoverage'],
    'top200NamedLineCoverage': statistics['top200NamedLineCoverage'],
    'baseFormPortraitCoverage': statistics['baseFormPortraitCoverage'],
    'operatorPortraitCoverage': artwork is Map
        ? artwork['operatorPortraitCoverage']
        : null,
  };
  // 版本只由内容决定，重复构建的生成时间不制造新版本。
  final stableIndex = Map<String, dynamic>.from(index)..remove('generatedAt');
  final version = sha256
      .convert(utf8.encode(jsonEncode([stableIndex, hashes])))
      .toString()
      .substring(0, 16);
  index['version'] = version;
  final indexText = jsonEncode(index);
  final loreExtraSource = Directory('${source.path}/lore_extra');
  final loreManifestFile = File('${loreExtraSource.path}/manifest.json');
  final expectsLoreExtra = statistics['loreExtra'] != null;
  if (expectsLoreExtra && !await loreManifestFile.exists()) {
    throw StateError('完整构建声明包含扩展档案，但缺失 lore_extra/manifest.json');
  }
  Map<String, List<int>>? loreExtraBytes;
  String? loreExtraManifestText;
  if (await loreManifestFile.exists()) {
    final rawLoreManifestText = await loreManifestFile.readAsString();
    final loreManifest = object(
      jsonDecode(rawLoreManifestText),
      'lore_extra/manifest.json',
    );
    if (loreManifest['generatedAt'] != index['generatedAt']) {
      throw StateError('扩展档案与人物档案生成批次不一致，拒绝打包');
    }
    final files = object(loreManifest['files'], 'lore_extra manifest files');
    loreExtraBytes = <String, List<int>>{};
    for (final entry in files.entries) {
      final rel = entry.key;
      if (rel.contains('..') ||
          rel.startsWith('/') ||
          rel.startsWith(r'\') ||
          !RegExp(r'^[a-zA-Z0-9_./-]+$').hasMatch(rel)) {
        throw FormatException('扩展档案路径不安全：$rel');
      }
      final file = File('${loreExtraSource.path}/$rel');
      if (!await file.exists()) {
        throw FormatException('扩展档案缺失文件：$rel');
      }
      final bytes = await file.readAsBytes();
      final actualHash = sha256.convert(bytes).toString();
      if (actualHash != entry.value) {
        throw FormatException('扩展档案文件校验和不匹配：$rel');
      }
      loreExtraBytes[rel] = bytes;
    }
    loreManifest['characterArchiveVersion'] = version;
    loreExtraManifestText = jsonEncode(loreManifest);
  }
  await writeOutput(destination, (directory) async {
    await Directory('${directory.path}/details').create();
    await File('${directory.path}/index.json').writeAsString(indexText);
    for (final entry in details.entries) {
      await File('${directory.path}/details/${entry.key}')
          .writeAsString(entry.value);
    }
    await File('${directory.path}/manifest.json').writeAsString(
      jsonEncode({
        'schema': 1,
        'version': version,
        'generatedAt': index['generatedAt'],
        'indexSha256': sha256.convert(utf8.encode(indexText)).toString(),
        'details': hashes,
        'attribution': 'PRTS Wiki / ArknightsGameResource',
      }),
    );
  });
  if (loreExtraBytes != null && loreExtraManifestText != null) {
    final targetLoreExtra =
        loreExtraDestination ??
        Directory('${destination.parent.path}/lore_extra');
    await writeOutput(targetLoreExtra, (directory) async {
      for (final entry in loreExtraBytes!.entries) {
        final target = File('${directory.path}/${entry.key}');
        await target.parent.create(recursive: true);
        await target.writeAsBytes(entry.value);
      }
      await File(
        '${directory.path}/manifest.json',
      ).writeAsString(loreExtraManifestText!);
    });
  }
  return version;
}

Future<void> main(List<String> args) async {
  if (args.length != 2 && args.length != 3) {
    stderr.writeln(
      '用法：dart run tool/character_index/bundle.dart <构建目录> <人物资源目录> [扩展档案目录]',
    );
    exitCode = 1;
    return;
  }
  try {
    final version = await bundleArchive(
      Directory(args[0]),
      Directory(args[1]),
      loreExtraDestination: args.length == 3 ? Directory(args[2]) : null,
    );
    stdout.writeln('已打包人物档案（含扩展档案）版本 $version → ${args[1]}');
  } on Object catch (error) {
    stderr.writeln('人物档案打包失败：$error');
    exitCode = 1;
  }
}

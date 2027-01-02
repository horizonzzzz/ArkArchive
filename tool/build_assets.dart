import 'dart:io';

import 'asset_pipeline/pipeline.dart';

Future<void> main(List<String> args) async {
  if (args.contains('--help')) {
    stdout.write(usage);
    return;
  }
  try {
    await AssetPipeline().run(Options(args));
  } on Object catch (error) {
    stderr.writeln('资源工作流失败 $error');
    exitCode = 1;
  }
}

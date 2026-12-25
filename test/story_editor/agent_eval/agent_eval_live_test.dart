import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'eval_config.dart';
import 'eval_runner.dart';

bool _isLiveEvalEnabled() {
  const fromDefine = String.fromEnvironment('AGENT_EVAL_ENABLE');
  if (fromDefine == '1' || fromDefine.toLowerCase() == 'true') return true;
  final fromEnv = Platform.environment['AGENT_EVAL_ENABLE']?.trim() ?? '';
  return fromEnv == '1' || fromEnv.toLowerCase() == 'true';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final enabled = _isLiveEvalEnabled();
  HttpOverrides? previousHttpOverrides;

  setUpAll(() {
    if (!enabled) return;
    previousHttpOverrides = HttpOverrides.current;
    // flutter_test 默认拦截外部 HTTP 请求；启用真实评估时临时放开。
    HttpOverrides.global = null;
  });

  tearDownAll(() {
    if (!enabled) return;
    HttpOverrides.global = previousHttpOverrides;
  });

  test(
    '真实视觉大模型无头全链路评估跑道',
    () async {
      final config = AgentEvalConfig.load();
      final missing = config.validateForLive();
      if (missing.isNotEmpty) {
        fail(
          '真实评估配置不完整，请先在 .temp/agent_eval.json 或环境变量中配置：\n'
          '${missing.map((item) => '- $item').join('\n')}\n'
          '配置示例见 test/story_editor/agent_eval/README.md。',
        );
      }

      final runner = AgentEvalRunner(
        config: config,
        // ignore: avoid_print
        onLog: print,
      );
      final batch = await runner.runBatch();

      final buffer = StringBuffer()
        ..writeln()
        ..writeln('=== Agent 无头全链路评估完成 ===')
        ..writeln('runId: ${batch.runId}')
        ..writeln('summary.md: ${batch.summaryMarkdownPath}')
        ..writeln('summary.json: ${batch.summaryJsonPath}');
      for (final result in batch.results) {
        final m = result.metrics;
        buffer.writeln(
          '- [${result.status.name}] ${result.scenarioId}: '
          '轮次=${result.turnsExecuted} 请求=${m.modelRequestCount} '
          'Token=${m.tokensKnown ? m.totalTokens : '未知'} '
          '补丁=${m.patchCount} 报错=${m.totalToolErrors} '
          '帧=${m.previewFrameCount} '
          '异常=${m.anomalies.isEmpty ? '无' : m.anomalies.join(',')}',
        );
      }
      // ignore: avoid_print
      print(buffer.toString());
    },
    skip: enabled ? false : '未设置 AGENT_EVAL_ENABLE=1，日常 flutter test 默认跳过真实联网评估。',
    timeout: const Timeout(Duration(minutes: 90)),
  );
}

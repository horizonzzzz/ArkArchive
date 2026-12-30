import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:arknights_story_player/app/theme/app_theme.dart';

export 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

/// 共享 1x1 PNG，供附件缩略图、卡片与下载测试复用。
final Uint8List kTinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

/// 构造最小合法 1x1 PNG，可选插入 tEXt 与 eXIf 非关键元数据块。
Uint8List buildTestPng({String? textChunk, bool includeExif = false}) {
  final out = BytesBuilder(copy: false);
  out.add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void addChunk(String type, List<int> data) {
    final len = data.length;
    out.add([
      (len >> 24) & 0xFF,
      (len >> 16) & 0xFF,
      (len >> 8) & 0xFF,
      len & 0xFF,
    ]);
    out.add(ascii.encode(type));
    out.add(data);
    // 占位 CRC（解析块结构仅需 4 字节）
    out.add(const [0, 0, 0, 0]);
  }

  addChunk('IHDR', const [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0]);
  if (textChunk != null) {
    addChunk('tEXt', utf8.encode('prompt\x00$textChunk'));
  }
  if (includeExif) {
    addChunk('eXIf', utf8.encode('Exif\x00\x00SECRET_CAMERA'));
  }
  addChunk('IDAT', const [
    0x78,
    0x9C,
    0x63,
    0x00,
    0x01,
    0x00,
    0x00,
    0x05,
    0x00,
    0x01,
  ]);
  addChunk('IEND', const []);
  return out.takeBytes();
}

/// 构造纯色 PNG，供去底入口等需要检测纯色背景的卡片测试使用。
Future<Uint8List> buildSolidPng(Color color, {int size = 16}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(size, size);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

Widget wrapAgentWidget(
  Widget child, {
  double? width,
  double? height,
  bool scrollable = true,
}) {
  Widget body = child;
  if (scrollable) {
    body = SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: body,
    );
  }
  if (width != null || height != null) {
    body = Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: width, height: height, child: body),
    );
  }
  return MaterialApp(
    theme: buildAppTheme(light: false),
    builder: (context, inner) => AkControlTheme(
      colors: AkSemantic.dark,
      child: inner ?? const SizedBox.shrink(),
    ),
    home: Scaffold(body: body),
  );
}

void setTestSurface(
  WidgetTester tester, {
  Size size = const Size(1280, 900),
  bool teardown = true,
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  if (teardown) {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }
}

Future<void> tapKey(
  WidgetTester tester,
  String key, {
  bool settle = true,
}) async {
  final target = find.byKey(Key(key));
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Future<void> tapVisible(
  WidgetTester tester,
  Finder finder, {
  bool settle = true,
}) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Future<void> enterKey(WidgetTester tester, String key, String text) async {
  final target = find.byKey(Key(key));
  await tester.ensureVisible(target);
  await tester.enterText(
    find.descendant(of: target, matching: find.byType(EditableText)),
    text,
  );
  await tester.pump();
}

String inputText(WidgetTester tester, String key) {
  final editable = tester.widget<EditableText>(
    find.descendant(
      of: find.byKey(Key(key)),
      matching: find.byType(EditableText),
    ),
  );
  return editable.controller.text;
}

AiChatProviderProfile testProvider({
  String id = 'p1',
  String? name,
  ChatApiProtocol protocol = ChatApiProtocol.openaiCompletions,
  String baseUrl = 'https://api.example.com/v1',
  String modelId = 'demo-model',
  String presetId = '',
  ChatApiCompat compat = const ChatApiCompat(),
  Map<String, AiModelProfile>? models,
  bool allowLanHttp = false,
  bool supportsVision = true,
  bool supportsThinking = false,
  String reasoningEffort = '',
  List<String> reasoningEfforts = const [],
  int? thinkingBudgetTokens,
  int? maxOutputTokens,
  int? contextWindowTokens,
  ModelCapabilityCache? capabilityCache,
  int? lastLatencyMs,
  int sortOrder = 0,
}) {
  return AiChatProviderProfile(
    id: id,
    name: name ?? id,
    protocol: protocol,
    presetId: presetId,
    baseUrl: baseUrl,
    allowLanHttp: allowLanHttp,
    activeModelId: modelId,
    modelProfiles:
        models ??
        <String, AiModelProfile>{
          modelId: AiModelProfile(
            modelId: modelId,
            supportsVision: supportsVision,
            supportsThinking: supportsThinking,
            reasoningEfforts: reasoningEfforts,
            reasoningEffort: reasoningEffort,
            thinkingBudgetTokens: thinkingBudgetTokens,
            maxOutputTokens: maxOutputTokens,
            contextWindowTokens: contextWindowTokens,
          ),
        },
    compat: compat,
    capabilityCache: capabilityCache,
    lastLatencyMs: lastLatencyMs,
    sortOrder: sortOrder,
  );
}

AiChatConfig testChatConfig(
  AiChatProviderProfile provider, {
  bool enabled = true,
}) {
  return AiChatConfig(
    enabled: enabled,
    activeProviderId: provider.id,
    providers: <AiChatProviderProfile>[provider],
  );
}

http.Response jsonResponse(Object body, {int status = 200}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: const <String, String>{
      'content-type': 'application/json; charset=utf-8',
    },
  );
}

http.Response sseResponse(List<Map<String, Object?>> events) {
  final payload = events
      .map((event) => 'data: ${jsonEncode(event)}\n\n')
      .join();
  return http.Response(
    payload,
    200,
    headers: const <String, String>{
      'content-type': 'text/event-stream; charset=utf-8',
    },
  );
}

Map<String, Object?> openAiChunk({
  String? content,
  List<Map<String, Object?>>? toolCalls,
  String? finishReason,
  int choiceIndex = 0,
  Map<String, Object?>? usage,
  bool includeRole = false,
}) {
  final delta = <String, Object?>{
    if (includeRole) 'role': 'assistant',
    'content': ?content,
    'tool_calls': ?toolCalls,
  };
  return <String, Object?>{
    'id': 'chatcmpl-test',
    'object': 'chat.completion.chunk',
    'created': 1700000000,
    'model': 'demo-model',
    'choices': <Map<String, Object?>>[
      <String, Object?>{
        'index': choiceIndex,
        'delta': delta,
        'finish_reason': finishReason,
      },
    ],
    'usage': ?usage,
  };
}

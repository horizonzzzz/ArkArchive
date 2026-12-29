import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

import 'package:arknights_story_player/story_editor/project/editor_project.dart';

/// image 为 null 时选择作品文件，否则选择相应类型的本地素材。
Future<(String, Uint8List)?> pickEditorFile({
  bool? image,
  int assetLimit = maxProjectBytes,
}) async {
  final types = switch (image) {
    true => const XTypeGroup(
      label: '图片',
      extensions: ['png', 'jpg', 'jpeg', 'webp'],
      mimeTypes: ['image/png', 'image/jpeg', 'image/webp'],
      uniformTypeIdentifiers: [
        'public.png',
        'public.jpeg',
        'org.webmproject.webp',
      ],
    ),
    false => const XTypeGroup(
      label: '音频',
      extensions: ['mp3', 'wav', 'm4a', 'ogg'],
      mimeTypes: ['audio/mpeg', 'audio/wav', 'audio/mp4', 'audio/ogg'],
      uniformTypeIdentifiers: [
        'public.mp3',
        'com.microsoft.waveform-audio',
        'public.mpeg-4-audio',
        'org.xiph.ogg',
      ],
    ),
    null => const XTypeGroup(
      label: '剧情作品',
      extensions: ['json'],
      mimeTypes: ['application/json'],
      uniformTypeIdentifiers: ['public.json'],
    ),
  };
  final file = await openFile(acceptedTypeGroups: [types]);
  if (file == null) return null;
  if (await file.length() >
      (image == null ? portableFileLimit(assetLimit) : maxAssetBytes)) {
    throw FormatException(
      image == null ? '作品文件过大，请检查素材上限和剧本大小' : '单个素材超过 32 MiB',
    );
  }
  return (file.name, await file.readAsBytes());
}

const maxEditorScriptBytes = 1024 * 1024;

Future<Uint8List?> pickEditorScriptFile() async {
  final file = await openFile(
    acceptedTypeGroups: [
      const XTypeGroup(
        label: '剧本文本',
        extensions: ['txt'],
        mimeTypes: ['text/plain'],
        uniformTypeIdentifiers: ['public.plain-text'],
      ),
    ],
  );
  if (file == null) return null;
  if (!file.name.toLowerCase().endsWith('.txt')) {
    throw const FormatException('请选择 .txt 剧本文件');
  }
  if (await file.length() > maxEditorScriptBytes) {
    throw const FormatException('剧本文本不能超过 1 MiB');
  }
  return file.readAsBytes();
}

/// 单条消息最多携带的助手附件数量。
const maxAgentAttachmentsPerMessage = 6;

/// 文本附件字节上限（2 MiB）。
const maxAgentTextBytes = 2 * 1024 * 1024;

class PickedAgentAttachment {
  const PickedAgentAttachment({
    required this.name,
    required this.bytes,
    required this.mimeType,
  });

  final String name;
  final Uint8List bytes;
  final String mimeType;

  bool get isImage => mimeType.startsWith('image/');
  bool get isAudio => mimeType.startsWith('audio/');
  bool get isText => mimeType.startsWith('text/');
}

class PickAgentAttachmentsResult {
  const PickAgentAttachmentsResult({
    required this.items,
    this.rejectedReasons = const [],
    this.truncatedCount = 0,
  });

  final List<PickedAgentAttachment> items;
  final List<String> rejectedReasons;
  final int truncatedCount;
}

/// 根据扩展名推断助手附件 MIME；不支持的类型返回 null。
String? inferAgentAttachmentMimeType(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot < 0 || dot == fileName.length - 1) return null;
  return switch (fileName.substring(dot + 1).toLowerCase()) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'webp' => 'image/webp',
    'mp3' => 'audio/mpeg',
    'wav' => 'audio/wav',
    'm4a' => 'audio/mp4',
    'ogg' => 'audio/ogg',
    'txt' => 'text/plain',
    'md' => 'text/markdown',
    _ => null,
  };
}

const _agentImageTypeGroup = XTypeGroup(
  label: '图片',
  extensions: ['png', 'jpg', 'jpeg', 'webp'],
  mimeTypes: ['image/png', 'image/jpeg', 'image/webp'],
  uniformTypeIdentifiers: [
    'public.png',
    'public.jpeg',
    'org.webmproject.webp',
  ],
);

const _agentAudioTypeGroup = XTypeGroup(
  label: '音频',
  extensions: ['mp3', 'wav', 'm4a', 'ogg'],
  mimeTypes: ['audio/mpeg', 'audio/wav', 'audio/mp4', 'audio/ogg'],
  uniformTypeIdentifiers: [
    'public.mp3',
    'com.microsoft.waveform-audio',
    'public.mpeg-4-audio',
    'org.xiph.ogg',
  ],
);

const _agentTextTypeGroup = XTypeGroup(
  label: '剧本文本',
  extensions: ['txt', 'md'],
  mimeTypes: ['text/plain', 'text/markdown'],
  uniformTypeIdentifiers: ['public.plain-text'],
);

/// 选择并校验助手附件：不支持或超限的文件进入 rejectedReasons，超量部分计入 truncatedCount。
Future<PickAgentAttachmentsResult> pickAgentAttachments({
  int maxCount = maxAgentAttachmentsPerMessage,
}) async {
  final files = await openFiles(
    acceptedTypeGroups: const [
      _agentImageTypeGroup,
      _agentAudioTypeGroup,
      _agentTextTypeGroup,
    ],
  );
  final items = <PickedAgentAttachment>[];
  final rejectedReasons = <String>[];
  var truncatedCount = 0;
  final limit = maxCount < 0 ? 0 : maxCount;
  for (final file in files) {
    final mimeType = inferAgentAttachmentMimeType(file.name);
    if (mimeType == null) {
      rejectedReasons.add('不支持的文件类型：${file.name}');
      continue;
    }
    final isText = mimeType.startsWith('text/');
    final size = await file.length();
    if (size > (isText ? maxAgentTextBytes : maxAssetBytes)) {
      rejectedReasons.add(
        isText
            ? '文本文件不能超过 2 MiB：${file.name}'
            : '图片或音频不能超过 32 MiB：${file.name}',
      );
      continue;
    }
    if (items.length >= limit) {
      truncatedCount += 1;
      continue;
    }
    items.add(
      PickedAgentAttachment(
        name: file.name,
        bytes: await file.readAsBytes(),
        mimeType: mimeType,
      ),
    );
  }
  return PickAgentAttachmentsResult(
    items: items,
    rejectedReasons: rejectedReasons,
    truncatedCount: truncatedCount,
  );
}

import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/platform/editor_file_picker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('助手附件纯逻辑', () {
    test('inferAgentAttachmentMimeType 推断支持的类型并忽略大小写', () {
      expect(inferAgentAttachmentMimeType('a.png'), 'image/png');
      expect(inferAgentAttachmentMimeType('A.JPG'), 'image/jpeg');
      expect(inferAgentAttachmentMimeType('b.jpeg'), 'image/jpeg');
      expect(inferAgentAttachmentMimeType('c.webp'), 'image/webp');
      expect(inferAgentAttachmentMimeType('d.mp3'), 'audio/mpeg');
      expect(inferAgentAttachmentMimeType('e.WAV'), 'audio/wav');
      expect(inferAgentAttachmentMimeType('f.m4a'), 'audio/mp4');
      expect(inferAgentAttachmentMimeType('g.ogg'), 'audio/ogg');
      expect(inferAgentAttachmentMimeType('h.txt'), 'text/plain');
      expect(inferAgentAttachmentMimeType('i.MD'), 'text/markdown');
    });

    test('inferAgentAttachmentMimeType 拒绝不支持或缺少扩展名的文件', () {
      expect(inferAgentAttachmentMimeType('a.gif'), isNull);
      expect(inferAgentAttachmentMimeType('a.pdf'), isNull);
      expect(inferAgentAttachmentMimeType('noext'), isNull);
      expect(inferAgentAttachmentMimeType('trailing.'), isNull);
    });

    test('附件常量与类型判断', () {
      expect(maxAgentAttachmentsPerMessage, 6);
      expect(maxAgentTextBytes, 2 * 1024 * 1024);
      final image = PickedAgentAttachment(
        name: 'a.png',
        bytes: Uint8List(0),
        mimeType: 'image/png',
      );
      final audio = PickedAgentAttachment(
        name: 'a.mp3',
        bytes: Uint8List(0),
        mimeType: 'audio/mpeg',
      );
      final text = PickedAgentAttachment(
        name: 'a.txt',
        bytes: Uint8List(0),
        mimeType: 'text/plain',
      );
      expect(image.isImage, isTrue);
      expect(audio.isAudio, isTrue);
      expect(text.isText, isTrue);
      expect(image.isText, isFalse);
    });
  });
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

const maxPrtsAssetBytes = 32 * 1024 * 1024;

int base64Size(int length) => ((length + 2) ~/ 3) * 4;

class PrtsAsset {
  const PrtsAsset({
    required this.uri,
    required this.kind,
    required this.sourceKey,
    this.sha256,
    this.bytes,
    this.characterArt = const {},
    this.audioKeys = const {},
  });

  final Uri uri;
  final String kind;
  final String sourceKey;
  final String? sha256;
  final Uint8List? bytes;
  final Map<String, PrtsCharacterArt> characterArt;
  final Set<String> audioKeys;

  PrtsAsset withReference({
    String? audioKey,
    String? characterKey,
    PrtsCharacterArt? art,
  }) => PrtsAsset(
    uri: uri,
    kind: kind,
    sourceKey: sourceKey,
    sha256: sha256,
    bytes: bytes,
    audioKeys: audioKey == null
        ? audioKeys
        : {...audioKeys, audioKey.trim().toLowerCase()},
    characterArt: characterKey == null
        ? characterArt
        : {...characterArt, characterKey: art!},
  );

  PrtsAsset withStoredBytes(PrtsAsset stored) => PrtsAsset(
    uri: uri,
    kind: kind,
    sourceKey: sourceKey,
    sha256: stored.sha256,
    bytes: stored.bytes,
    audioKeys: audioKeys,
    characterArt: characterArt,
  );

  static String keyFor(Uri uri) =>
      'prts_${crypto.sha256.convert(utf8.encode(uri.toString()))}';
  String get storageKey => keyFor(uri);

  PrtsAsset withBytes(Uint8List data) {
    if (data.isEmpty || data.length > maxPrtsAssetBytes) {
      throw FormatException('PRTS 素材为空或超过 32 MiB：$uri');
    }
    return PrtsAsset(
      uri: uri,
      kind: kind,
      sourceKey: sourceKey,
      sha256: crypto.sha256.convert(data).toString(),
      bytes: data.asUnmodifiableView(),
      audioKeys: audioKeys,
      characterArt: characterArt,
    );
  }

  Map<String, Object> toJson({
    required bool inline,
    required bool includeDigest,
  }) => {
    'uri': uri.toString(),
    'kind': kind,
    'sourceKey': sourceKey,
    if (includeDigest && bytes != null) 'sha256': sha256!,
    if (inline && bytes != null) 'data': base64Encode(bytes!),
    if (includeDigest && bytes != null && audioKeys.isNotEmpty)
      'audioKeys': audioKeys.toList(),
    if (includeDigest && bytes != null && characterArt.isNotEmpty)
      'characterArt': {
        for (final e in characterArt.entries) e.key: e.value.toJson(),
      },
  };

  static bool isPrtsUri(Uri uri) =>
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      uri.port == 443 &&
      ((uri.host == 'torappu.prts.wiki' && uri.path.startsWith('/assets/')) ||
          uri.host == 'media.prts.wiki');
  static Uri parseUri(Object? value) {
    final uri = value is String ? Uri.tryParse(value) : null;
    if (uri == null || !PrtsAsset.isPrtsUri(uri)) {
      throw const FormatException('PRTS 素材地址无效');
    }
    return uri;
  }

  static PrtsAsset fromJson(
    Map<String, dynamic> json, {
    Uint8List? bytes,
    required bool draft,
  }) {
    final uri = parseUri(json['uri']);
    final kind = json['kind'];
    final sourceKey = json['sourceKey'];
    if ((kind != 'image' && kind != 'audio') ||
        sourceKey is! String ||
        sourceKey.isEmpty) {
      throw const FormatException('PRTS 素材清单无效');
    }
    final asset = PrtsAsset(
      uri: uri,
      kind: kind as String,
      sourceKey: sourceKey,
      audioKeys:
          (json['audioKeys'] as List?)
              ?.whereType<String>()
              .map((key) => key.trim().toLowerCase())
              .toSet() ??
          const {},
      characterArt: {
        for (final e
            in (json['characterArt'] as Map<String, dynamic>? ??
                    const <String, dynamic>{})
                .entries)
          e.key: PrtsCharacterArt.fromJson(e.value as Map<String, dynamic>),
      },
    );
    final digest = json['sha256'];
    if (!draft) {
      if (!json.containsKey('data') && !json.containsKey('sha256')) {
        return asset;
      }
      final encoded = json['data'];
      if (encoded is! String ||
          encoded.length > ((maxPrtsAssetBytes + 2) ~/ 3) * 4) {
        throw FormatException('PRTS 素材数据无效：$uri');
      }
      bytes = base64Decode(encoded);
    }
    if (bytes == null || digest is! String) {
      throw FormatException('PRTS 素材缺失：$uri');
    }
    final checked = asset.withBytes(bytes);
    if (checked.sha256 != digest) throw FormatException('PRTS 素材校验失败：$uri');
    return checked;
  }
}

/// 立绘几何和差分地址无法从图片 URL 推导，随已内嵌的立绘主体保留。
class PrtsCharacterArt {
  const PrtsCharacterArt(this.geometry, {this.face});

  // 宽、高、X、Y；有表情差分时追加差分的 X、Y、宽、高。
  final List<double> geometry;
  final Uri? face;

  Map<String, Object> toJson() => {
    'geometry': geometry,
    if (face != null) 'face': face.toString(),
  };

  factory PrtsCharacterArt.fromJson(Map<String, dynamic> json) {
    final face = json['face'] == null ? null : PrtsAsset.parseUri(json['face']);
    final values = (json['geometry'] as List).cast<num>();
    if (values.length != (face == null ? 4 : 8) ||
        values.any((n) => !n.isFinite || n.abs() > 1000000)) {
      throw const FormatException('PRTS 立绘位置或尺寸无效');
    }
    return PrtsCharacterArt(
      values.map((n) => n.toDouble()).toList(),
      face: face,
    );
  }
}

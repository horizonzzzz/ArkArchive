import 'package:arknights_story_player/app/update/app_update.dart';

/// 应用内一键安装 FFmpeg 的阶段枚举。
enum FfmpegInstallPhase {
  downloading,
  verifying,
  extracting,
  probing,
  completed,
  cancelled,
}

/// 一键安装 FFmpeg 时的实时进度快照。
class FfmpegInstallProgress {
  const FfmpegInstallProgress({
    required this.phase,
    required this.label,
    required this.fraction,
    this.detail = '',
    this.receivedBytes = 0,
    this.totalBytes,
    this.sourceHost,
  });

  final FfmpegInstallPhase phase;
  final String label;
  final String detail;
  final double fraction;
  final int receivedBytes;
  final int? totalBytes;
  final String? sourceHost;
}

/// 用户主动取消 FFmpeg 下载或安装时抛出的异常。
class FfmpegInstallCancelledException implements Exception {
  const FfmpegInstallCancelledException();

  @override
  String toString() => '已取消 FFmpeg 组件安装';
}

/// 单个桌面平台/架构对应的静态 FFmpeg 下载清单条目。
class FfmpegInstallSpec {
  const FfmpegInstallSpec({
    required this.os,
    required this.arch,
    required this.assetName,
    required this.downloadUri,
    required this.archiveSha256,
    required this.binarySha256,
    required this.estimatedBytes,
    required this.executableName,
    required this.displayLabel,
  });

  final String os;
  final String arch;
  final String assetName;
  final Uri downloadUri;

  /// `.gz` 压缩包的官方 SHA-256 摘要（用于验证公开代理通道完整性）。
  final String archiveSha256;

  /// 解压后可执行文件的官方 SHA-256 摘要（二次校验防流式解压损坏）。
  final String binarySha256;

  /// 预计压缩包大小（字节），用于下载前向用户展示体积提示。
  final int estimatedBytes;

  /// 落盘后的可执行文件名（Windows 为 `ffmpeg.exe`，其余为 `ffmpeg`）。
  final String executableName;

  /// 供界面展示的目标平台描述（例如 `Windows x64 · 约 28 MB`）。
  final String displayLabel;
}

/// 托管 FFmpeg 静态构建清单（固定版本 + 官方 SHA-256）。
///
/// 采用 `eugeneware/ffmpeg-static` 发布的 `b6.1.1`（FFmpeg 6.1.1 单文件静态构建），
/// 包含 `libx264`、`libvpx-vp9`、`aac`、`libopus` 与 `loudnorm` 滤镜，
/// 不依赖 GitHub REST API（规避匿名限流），且所有目标均内置已核验 SHA-256 摘要，
/// 可安全经由 [githubProxyPrefixes] 公开加速通道下载并以直连 GitHub 兜底。
abstract final class FfmpegInstallCatalog {
  static const String releaseTag = 'b6.1.1';
  static const String _releaseBase =
      'https://github.com/eugeneware/ffmpeg-static/releases/download/$releaseTag';

  static final FfmpegInstallSpec windowsX64 = FfmpegInstallSpec(
    os: 'windows',
    arch: 'x64',
    assetName: 'ffmpeg-win32-x64.gz',
    downloadUri: Uri.parse('$_releaseBase/ffmpeg-win32-x64.gz'),
    archiveSha256:
        '8883a3dffbd0a16cf4ef95206ea05283f78908dbfb118f73c83f4951dcc06d77',
    binarySha256:
        '04e1307997530f9cf2fe35cba2ca7e8875ca91da02f89d6c7243df819c94ad00',
    estimatedBytes: 29569843,
    executableName: 'ffmpeg.exe',
    displayLabel: 'Windows x64 · 约 28 MB',
  );

  static final FfmpegInstallSpec macosArm64 = FfmpegInstallSpec(
    os: 'macos',
    arch: 'arm64',
    assetName: 'ffmpeg-darwin-arm64.gz',
    downloadUri: Uri.parse('$_releaseBase/ffmpeg-darwin-arm64.gz'),
    archiveSha256:
        '8923876afa8db5585022d7860ec7e589af192f441c56793971276d450ed3bbfa',
    binarySha256:
        'a90e3db6a3fd35f6074b013f948b1aa45b31c6375489d39e572bea3f18336584',
    estimatedBytes: 19293798,
    executableName: 'ffmpeg',
    displayLabel: 'macOS Apple Silicon · 约 18 MB',
  );

  static final FfmpegInstallSpec macosX64 = FfmpegInstallSpec(
    os: 'macos',
    arch: 'x64',
    assetName: 'ffmpeg-darwin-x64.gz',
    downloadUri: Uri.parse('$_releaseBase/ffmpeg-darwin-x64.gz'),
    archiveSha256:
        '929b375c1182d956c51f7ac25e0b2b0411fb01f6f407aa15c9758efeb4242106',
    binarySha256:
        'ebdddc936f61e14049a2d4b549a412b8a40deeff6540e58a9f2a2da9e6b18894',
    estimatedBytes: 25270681,
    executableName: 'ffmpeg',
    displayLabel: 'macOS Intel · 约 24 MB',
  );

  static final FfmpegInstallSpec linuxX64 = FfmpegInstallSpec(
    os: 'linux',
    arch: 'x64',
    assetName: 'ffmpeg-linux-x64.gz',
    downloadUri: Uri.parse('$_releaseBase/ffmpeg-linux-x64.gz'),
    archiveSha256:
        'bfe8a8fc511530457b528c48d77b5737527b504a3797a9bc4866aeca69c2dffa',
    binarySha256:
        'e7e7fb30477f717e6f55f9180a70386c62677ef8a4d4d1a5d948f4098aa3eb99',
    estimatedBytes: 29360128,
    executableName: 'ffmpeg',
    displayLabel: 'Linux x64 · 约 28 MB',
  );

  static final FfmpegInstallSpec linuxArm64 = FfmpegInstallSpec(
    os: 'linux',
    arch: 'arm64',
    assetName: 'ffmpeg-linux-arm64.gz',
    downloadUri: Uri.parse('$_releaseBase/ffmpeg-linux-arm64.gz'),
    archiveSha256:
        '754a678672298bc68156adff58aa7385a592c2b30b1d0ae8750c45c915c4bac0',
    binarySha256:
        '6bb182d0d75d23028db82e9e4f723ca69b853d055698486e6984ddb2c06fb8ce',
    estimatedBytes: 25585254,
    executableName: 'ffmpeg',
    displayLabel: 'Linux ARM64 · 约 24 MB',
  );

  /// 从 `Platform.version`（如 `3.13.7 (...) on "windows_x64"`）提取 CPU 架构名。
  static String? parseDartRuntimeArch(String platformVersion) {
    final match = RegExp(
      r'on\s+"(?:windows|macos|linux)_([a-z0-9_]+)"',
      caseSensitive: false,
    ).firstMatch(platformVersion);
    if (match == null) return null;
    return normalizeArch(match.group(1)!);
  }

  /// 将各平台常见架构别名归一化为 `x64` / `arm64` 等标准标识。
  static String normalizeArch(String raw) {
    final lower = raw.trim().toLowerCase();
    switch (lower) {
      case 'x64':
      case 'x86_64':
      case 'amd64':
        return 'x64';
      case 'arm64':
      case 'aarch64':
        return 'arm64';
      case 'ia32':
      case 'x86':
      case 'i386':
      case 'i686':
        return 'ia32';
      default:
        return lower;
    }
  }

  /// 按操作系统与归一化架构匹配下载规格；不支持的组合返回 null。
  static FfmpegInstallSpec? resolveForHost({
    required String os,
    required String? arch,
  }) {
    final normalizedOs = os.trim().toLowerCase();
    final normalizedArch = arch == null ? null : normalizeArch(arch);
    switch (normalizedOs) {
      case 'windows':
        // Windows ARM64 原生支持 x64 仿真运行，统一使用 win32-x64 静态构建。
        if (normalizedArch == null ||
            normalizedArch == 'x64' ||
            normalizedArch == 'arm64') {
          return windowsX64;
        }
        return null;
      case 'macos':
        if (normalizedArch == 'arm64') return macosArm64;
        if (normalizedArch == 'x64') return macosX64;
        return null;
      case 'linux':
        if (normalizedArch == 'arm64') return linuxArm64;
        if (normalizedArch == 'x64') return linuxX64;
        return null;
      default:
        return null;
    }
  }

  /// 生成多源下载列表：带可信 SHA-256 的 GitHub 资产优先走公开加速代理，最后直连兜底。
  static List<Uri> candidateSources(FfmpegInstallSpec spec) {
    final uri = spec.downloadUri;
    final isGitHub = uri.host == 'github.com' || uri.host == 'www.github.com';
    if (!isGitHub || spec.archiveSha256.trim().isEmpty) {
      return [uri];
    }
    return [
      for (final prefix in githubProxyPrefixes) Uri.parse('$prefix$uri'),
      uri,
    ];
  }
}

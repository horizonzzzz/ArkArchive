import 'package:flutter/painting.dart';

/// ArkArchive 圆角令牌：直角为原则。
///
/// - [none]：默认 0px，适用于所有按钮、面板、卡片、弹窗、菜单、开关、标签。
/// - [input]：仅输入框允许 2px 微圆角。
/// - [pill]：仅在显式语义圆形/胶囊处使用（单选钮、单数字计数徽标、环形进度）。
abstract final class AkRadius {
  static const none = BorderRadius.zero;
  static const input = BorderRadius.all(Radius.circular(2));
  static const pill = BorderRadius.all(Radius.circular(999));
}

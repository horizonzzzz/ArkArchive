import 'package:material_ui/material_ui.dart';

import '../ak_control_theme.dart';
import '../tokens/tokens.dart';

/// 紧凑输入框（默认 32px / 紧凑 28px，2px 圆角，focus 青边 + 3px 淡青外圈）。
class AkInput extends StatefulWidget {
  const AkInput({
    super.key,
    this.controller,
    this.focusNode,
    this.hintText,
    this.labelText,
    this.errorText,
    this.prefixIcon,
    this.suffix,
    this.onChanged,
    this.onSubmitted,
    this.keyboardType,
    this.textInputAction,
    this.maxLines = 1,
    this.minLines,
    this.enabled = true,
    this.readOnly = false,
    this.autofocus = false,
    this.obscureText = false,
    this.compact = false,
    this.style,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String? hintText;
  final String? labelText;
  final String? errorText;
  final IconData? prefixIcon;
  final Widget? suffix;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final int? maxLines;
  final int? minLines;
  final bool enabled;
  final bool readOnly;
  final bool autofocus;
  final bool obscureText;
  final bool compact;
  final TextStyle? style;

  @override
  State<AkInput> createState() => _AkInputState();
}

class _AkInputState extends State<AkInput> {
  FocusNode? _internalFocus;
  bool _focused = false;

  FocusNode get _effectiveFocus => widget.focusNode ?? _internalFocus!;

  @override
  void initState() {
    super.initState();
    if (widget.focusNode == null) {
      _internalFocus = FocusNode();
    }
    _effectiveFocus.addListener(_onFocusChanged);
    _focused = _effectiveFocus.hasFocus;
  }

  @override
  void didUpdateWidget(AkInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _internalFocus)?.removeListener(_onFocusChanged);
      if (widget.focusNode == null && _internalFocus == null) {
        _internalFocus = FocusNode();
      }
      _effectiveFocus.addListener(_onFocusChanged);
      _focused = _effectiveFocus.hasFocus;
    }
  }

  void _onFocusChanged() {
    if (mounted && _focused != _effectiveFocus.hasFocus) {
      setState(() => _focused = _effectiveFocus.hasFocus);
    }
  }

  @override
  void dispose() {
    _effectiveFocus.removeListener(_onFocusChanged);
    _internalFocus?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final isSingleLine = widget.maxLines == 1;
    final hasError = widget.errorText != null && widget.errorText!.isNotEmpty;
    final height = widget.compact ? AkSizing.inputSm : AkSizing.inputMd;

    final borderColor = hasError
        ? c.danger
        : (_focused ? c.borderFocus : c.borderStrong);

    Widget field = AnimatedContainer(
      duration: AkMotion.duration(context, AkMotion.fast),
      constraints: BoxConstraints(minHeight: height),
      decoration: BoxDecoration(
        color: c.bgInset,
        border: Border.all(color: borderColor, width: 1),
        borderRadius: AkRadius.input,
        boxShadow: _focused && !hasError ? c.shadowAccent : null,
      ),
      padding: EdgeInsets.symmetric(
        horizontal: 10,
        vertical: isSingleLine ? 0 : 7,
      ),
      child: Row(
        crossAxisAlignment: isSingleLine
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          if (widget.prefixIcon != null) ...[
            Icon(
              widget.prefixIcon,
              size: 15,
              color: _focused ? c.accent : c.fgMuted,
            ),
            const SizedBox(width: 7),
          ],
          Expanded(
            child: TextField(
              controller: widget.controller,
              focusNode: _effectiveFocus,
              enabled: widget.enabled,
              readOnly: widget.readOnly,
              autofocus: widget.autofocus,
              obscureText: widget.obscureText,
              keyboardType: widget.keyboardType,
              textInputAction: widget.textInputAction,
              maxLines: widget.maxLines,
              minLines: widget.minLines,
              onChanged: widget.onChanged,
              onSubmitted: widget.onSubmitted,
              style:
                  widget.style ??
                  TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: widget.compact ? AkTypography.sm : AkTypography.md,
                    color: widget.enabled ? c.fg : c.fgDisabled,
                    height: 1.3,
                  ),
              cursorColor: c.accent,
              decoration: InputDecoration(
                isDense: true,
                isCollapsed: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: widget.hintText,
                hintStyle: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: widget.compact ? AkTypography.sm : AkTypography.md,
                  color: c.fgSubtle,
                ),
              ),
            ),
          ),
          if (widget.suffix != null) ...[
            const SizedBox(width: 6),
            widget.suffix!,
          ],
        ],
      ),
    );

    if (!widget.enabled) field = Opacity(opacity: 0.45, child: field);

    if (widget.labelText == null && !hasError) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.labelText != null) ...[
          Text(
            widget.labelText!,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
              color: c.fgSecondary,
            ),
          ),
          const SizedBox(height: 4),
        ],
        field,
        if (hasError) ...[
          const SizedBox(height: 3),
          Text(
            widget.errorText!,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.overline,
              color: c.danger,
            ),
          ),
        ],
      ],
    );
  }
}

/// 紧凑搜索框（内置搜索图标与清除按钮）。
class AkSearch extends StatelessWidget {
  const AkSearch({
    super.key,
    required this.controller,
    this.focusNode,
    this.hintText = '搜索',
    this.onChanged,
    this.onSubmitted,
    this.onClear,
    this.compact = false,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hintText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onClear;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) => AkInput(
        controller: controller,
        focusNode: focusNode,
        hintText: hintText,
        prefixIcon: Icons.search,
        compact: compact,
        textInputAction: TextInputAction.search,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        suffix: value.text.isEmpty
            ? null
            : GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  controller.clear();
                  onChanged?.call('');
                  onClear?.call();
                },
                child: Tooltip(
                  message: '清空',
                  child: Icon(Icons.close, size: 14, color: c.fgMuted),
                ),
              ),
      ),
    );
  }
}

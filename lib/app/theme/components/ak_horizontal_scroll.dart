import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../tokens/tokens.dart';
import 'ak_button.dart';

/// 横向滚动条包装器：移动端保持原生手滑，桌面端补充鼠标滚轮、鼠标拖拽与溢出时的左右翻页按钮。
class AkHorizontalScroll extends StatefulWidget {
  const AkHorizontalScroll({
    super.key,
    required this.builder,
    this.controller,
    this.enableMouseDrag = true,
    this.showArrows = true,
    this.arrowButtonSize = AkControlSize.xs,
  });

  /// 使用提供的 [ScrollController] 构建水平滚动视图（如 `ListView` 或 `SingleChildScrollView`）。
  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  /// 可选外部控制器；省略时由组件内部创建并释放。
  final ScrollController? controller;

  /// 是否允许桌面端按住鼠标左键拖动横向滚动。
  ///
  /// 子项本身带有 `Draggable` 时应设为 `false`，避免与拖放手势争抢。
  final bool enableMouseDrag;

  /// 内容超出视口宽度时是否在两端显示翻页箭头按钮。
  final bool showArrows;

  /// 左右翻页箭头按钮尺寸。
  final AkControlSize arrowButtonSize;

  @override
  State<AkHorizontalScroll> createState() => _AkHorizontalScrollState();
}

class _AkHorizontalScrollState extends State<AkHorizontalScroll> {
  ScrollController? _ownedController;
  bool _canLeft = false;
  bool _canRight = false;
  bool _edgeUpdateScheduled = false;

  ScrollController get _controller => widget.controller ?? _ownedController!;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _ownedController = ScrollController();
    }
    _controller.addListener(_syncEdges);
    _scheduleEdgeSync();
  }

  @override
  void didUpdateWidget(covariant AkHorizontalScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _ownedController)?.removeListener(_syncEdges);
      if (widget.controller == null && _ownedController == null) {
        _ownedController = ScrollController();
      } else if (widget.controller != null && _ownedController != null) {
        _ownedController!.dispose();
        _ownedController = null;
      }
      _controller.addListener(_syncEdges);
    }
    _scheduleEdgeSync();
  }

  @override
  void dispose() {
    _controller.removeListener(_syncEdges);
    _ownedController?.dispose();
    super.dispose();
  }

  void _scheduleEdgeSync() {
    if (_edgeUpdateScheduled) return;
    _edgeUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _edgeUpdateScheduled = false;
      if (mounted) _syncEdges();
    });
  }

  void _syncEdges() {
    if (!mounted || !_controller.hasClients) return;
    final pos = _controller.position;
    if (!pos.hasContentDimensions) return;
    final nextLeft = pos.pixels > pos.minScrollExtent + 1.0;
    final nextRight = pos.pixels < pos.maxScrollExtent - 1.0;
    if (nextLeft == _canLeft && nextRight == _canRight) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      _scheduleEdgeSync();
      return;
    }
    setState(() {
      _canLeft = nextLeft;
      _canRight = nextRight;
    });
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (!_controller.hasClients) return;
    final pos = _controller.position;
    if (!pos.hasContentDimensions || pos.maxScrollExtent <= 0) return;
    // 仅把纯垂直鼠标滚轮转为横向滚动；触控板双指横滑或横向滚轮交给原生水平 Scrollable。
    if (event.scrollDelta.dx != 0 || event.scrollDelta.dy == 0) return;
    final target = (pos.pixels + event.scrollDelta.dy)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble();
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (_controller.hasClients) {
        _controller.jumpTo(target);
      }
    });
  }

  void _scrollBy(int direction) {
    if (!_controller.hasClients) return;
    final pos = _controller.position;
    if (!pos.hasContentDimensions) return;
    final step = math.max(120.0, pos.viewportDimension * 0.7);
    final target = (pos.pixels + direction * step)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble();
    final duration = AkMotion.duration(context, AkMotion.normal);
    if (duration == Duration.zero) {
      _controller.jumpTo(target);
    } else {
      _controller.animateTo(target, duration: duration, curve: AkMotion.easeOut);
    }
  }

  @override
  Widget build(BuildContext context) {
    final baseBehavior = ScrollConfiguration.of(context);
    final behavior = widget.enableMouseDrag
        ? baseBehavior.copyWith(
            dragDevices: {...baseBehavior.dragDevices, PointerDeviceKind.mouse},
            scrollbars: false,
          )
        : baseBehavior.copyWith(scrollbars: false);

    final scrollable = Listener(
      onPointerSignal: _handlePointerSignal,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          _scheduleEdgeSync();
          return false;
        },
        child: ScrollConfiguration(
          behavior: behavior,
          child: widget.builder(context, _controller),
        ),
      ),
    );

    if (!widget.showArrows) return scrollable;

    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth) return scrollable;
        return Row(
          children: [
            if (_canLeft)
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: AkIconButton(
                  tooltip: '向左滚动',
                  size: widget.arrowButtonSize,
                  icon: Icons.chevron_left,
                  onPressed: () => _scrollBy(-1),
                ),
              ),
            Expanded(child: scrollable),
            if (_canRight)
              Padding(
                padding: const EdgeInsets.only(left: 2),
                child: AkIconButton(
                  tooltip: '向右滚动',
                  size: widget.arrowButtonSize,
                  icon: Icons.chevron_right,
                  onPressed: () => _scrollBy(1),
                ),
              ),
          ],
        );
      },
    );
  }
}

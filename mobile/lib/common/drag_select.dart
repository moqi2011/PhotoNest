import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';

/// 可以拖动连选的格子：用它包住每一格，[index] 是格子的序号
class DragSelectTarget extends StatelessWidget {
  const DragSelectTarget({super.key, required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      MetaData(metaData: _Target(index), behavior: HitTestBehavior.opaque, child: child);
}

class _Target {
  const _Target(this.index);

  final int index;
}

/// 横向开始的拖动是连选（之后可以上下拖），竖向的仍是滚动。经过的格子由 [DragSelectTarget] 标出；
/// 拖到上下边缘时滚动 [controller]（不是倒序的列表）。
class DragSelectRegion extends StatefulWidget {
  const DragSelectRegion({
    super.key,
    required this.controller,
    required this.onStart,
    required this.onUpdate,
    required this.child,
  });

  final ScrollController controller;

  /// 从第 index 格开始拖动
  final void Function(int index) onStart;

  /// 拖到了第 index 格
  final void Function(int index) onUpdate;
  final Widget child;

  @override
  State<DragSelectRegion> createState() => _DragSelectRegionState();
}

class _DragSelectRegionState extends State<DragSelectRegion> {
  Offset? _position;
  Timer? _timer;
  var _active = false;

  static const _edge = 48.0;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  int? _indexAt(Offset local) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return null;
    final result = BoxHitTestResult();
    box.hitTest(result, position: local);
    for (final entry in result.path) {
      if (entry.target case RenderMetaData(:final _Target metaData)) return metaData.index;
    }
    return null;
  }

  void _start(DragStartDetails details) {
    final index = _indexAt(details.localPosition);
    if (index == null) return;
    _active = true;
    _position = details.localPosition;
    widget.onStart(index);
  }

  void _update(DragUpdateDetails details) {
    if (!_active) return;
    _position = details.localPosition;
    final index = _indexAt(details.localPosition);
    if (index != null) widget.onUpdate(index);
    final height = (context.size ?? Size.zero).height;
    final nearEdge = details.localPosition.dy < _edge || details.localPosition.dy > height - _edge;
    if (nearEdge) {
      _timer ??= Timer.periodic(const Duration(milliseconds: 16), (_) => _tick());
    } else {
      _stopTimer();
    }
  }

  void _tick() {
    final position = _position;
    final controller = widget.controller;
    if (position == null || !controller.hasClients || !mounted) return _stopTimer();
    final height = (context.size ?? Size.zero).height;
    final delta = position.dy < _edge ? -12.0 : (position.dy > height - _edge ? 12.0 : 0.0);
    final p = controller.position;
    final next = (controller.offset + delta).clamp(p.minScrollExtent, p.maxScrollExtent);
    if (next == controller.offset) return;
    controller.jumpTo(next);
    final index = _indexAt(position);
    if (index != null) widget.onUpdate(index);
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _end() {
    _stopTimer();
    _active = false;
    _position = null;
  }

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      gestures: {
        HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
          HorizontalDragGestureRecognizer.new,
          (r) => r
            ..onStart = _start
            ..onUpdate = _update
            ..onEnd = ((_) => _end())
            ..onCancel = _end,
        ),
      },
      child: widget.child,
    );
  }
}

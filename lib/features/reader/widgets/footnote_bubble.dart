import '../../../app/theme/motion.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/theme/reading_theme.dart';

Future<bool> showFootnoteBubble(
  BuildContext context,
  Offset point,
  String text,
  ReadingTheme theme,
) async {
  final overlay =
      Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  final anchor = overlay.globalToLocal(point);
  return await showDialog<bool>(
        context: context,
        animationStyle: kSmoothSheetAnimation,
        useRootNavigator: false,
        useSafeArea: false,
        barrierColor: Colors.black12,
        builder: (context) {
          final safe = MediaQuery.paddingOf(context) + const EdgeInsets.all(10);
          return Padding(
            padding: safe,
            child: _FootnoteBubbleFrame(
              anchor: anchor - safe.topLeft,
              text: text,
              theme: theme,
            ),
          );
        },
      ) ??
      false;
}

class _FootnoteBubbleFrame extends StatefulWidget {
  const _FootnoteBubbleFrame({
    required this.anchor,
    required this.text,
    required this.theme,
  });

  final Offset anchor;
  final String text;
  final ReadingTheme theme;

  @override
  State<_FootnoteBubbleFrame> createState() => _FootnoteBubbleFrameState();
}

class _FootnoteBubbleFrameState extends State<_FootnoteBubbleFrame> {
  bool _copied = false;

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return LayoutBuilder(
      builder: (context, constraints) {
        const pointerH = 7.0;
        const gap = 12.0;
        final placeAbove =
            widget.anchor.dy >= constraints.maxHeight - widget.anchor.dy;
        final childWidth = math.min(340.0, constraints.maxWidth);
        final cardLeft = (widget.anchor.dx - childWidth / 2)
            .clamp(0.0, math.max(0.0, constraints.maxWidth - childWidth))
            .toDouble();
        final pointerOffsetX = (widget.anchor.dx - cardLeft)
            .clamp(20.0, math.max(20.0, childWidth - 20.0))
            .toDouble();

        final bubbleCard = Material(
          key: const ValueKey('footnote-bubble'),
          color: theme.chromeSurface,
          elevation: 8,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
                  child: SelectableText(
                    widget.text,
                    style: TextStyle(
                      color: theme.chromeForeground,
                      fontSize: 16,
                      height: 1.55,
                    ),
                  ),
                ),
              ),
              Divider(
                height: 1,
                color: theme.chromeForeground.withValues(alpha: .12),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '关闭',
                        color: theme.chromeForeground,
                        onPressed: () => Navigator.pop(context, false),
                        icon: const Icon(Icons.close_rounded, size: 20),
                      ),
                      IconButton(
                        key: const ValueKey('footnote-copy'),
                        tooltip: _copied ? '已复制' : '复制',
                        color: _copied ? theme.accent : theme.chromeForeground,
                        onPressed: _copy,
                        icon: Icon(
                          _copied ? Icons.check_rounded : Icons.copy_rounded,
                          size: 18,
                        ),
                      ),
                    ],
                  ),
                  Flexible(
                    child: TextButton.icon(
                      onPressed: () => Navigator.pop(context, true),
                      style: TextButton.styleFrom(
                        foregroundColor: theme.accent,
                      ),
                      icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                      label: const Text('跳转'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );

        final pointer = SizedBox(
          width: childWidth,
          height: pointerH,
          child: CustomPaint(
            key: const ValueKey('footnote-bubble-pointer'),
            painter: _BubblePointerPainter(
              x: pointerOffsetX,
              color: theme.chromeSurface,
              pointDown: placeAbove,
            ),
          ),
        );

        return CustomSingleChildLayout(
          delegate: _BubblePosition(
            widget.anchor,
            placeAbove: placeAbove,
            gap: gap,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!placeAbove) pointer,
              Flexible(child: bubbleCard),
              if (placeAbove) pointer,
            ],
          ),
        );
      },
    );
  }
}

class _BubblePointerPainter extends CustomPainter {
  const _BubblePointerPainter({
    required this.x,
    required this.color,
    required this.pointDown,
  });

  final double x;
  final Color color;
  final bool pointDown;

  @override
  void paint(Canvas canvas, Size size) {
    const halfBase = 8.0;
    final path = Path();
    if (pointDown) {
      path
        ..moveTo(x - halfBase, 0)
        ..lineTo(x + halfBase, 0)
        ..lineTo(x, size.height)
        ..close();
    } else {
      path
        ..moveTo(x - halfBase, size.height)
        ..lineTo(x + halfBase, size.height)
        ..lineTo(x, 0)
        ..close();
    }
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _BubblePointerPainter oldDelegate) =>
      oldDelegate.x != x ||
      oldDelegate.color != color ||
      oldDelegate.pointDown != pointDown;
}

class _BubblePosition extends SingleChildLayoutDelegate {
  const _BubblePosition(
    this.point, {
    required this.placeAbove,
    required this.gap,
  });

  final Offset point;
  final bool placeAbove;
  final double gap;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final h = constraints.maxHeight;
    final room = math.max(point.dy, h - point.dy) - 18;
    return BoxConstraints.tightFor(
      width: math.min(340, constraints.maxWidth),
    ).copyWith(maxHeight: math.min(h, math.max(144, math.min(room, h * .58))));
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final above = point.dy - gap - childSize.height;
    final y = placeAbove && above >= 0 ? above : point.dy + gap;
    return Offset(
      (point.dx - childSize.width / 2).clamp(0, size.width - childSize.width),
      y.clamp(0, size.height - childSize.height),
    );
  }

  @override
  bool shouldRelayout(_BubblePosition oldDelegate) =>
      oldDelegate.point != point ||
      oldDelegate.placeAbove != placeAbove ||
      oldDelegate.gap != gap;
}

class FootnoteActions extends StatelessWidget {
  const FootnoteActions({
    super.key,
    required this.theme,
    required this.onFinish,
  });
  final ReadingTheme theme;
  final ValueChanged<bool> onFinish;

  @override
  Widget build(BuildContext context) => Material(
    color: theme.chromeSurface,
    elevation: 6,
    borderRadius: BorderRadius.circular(18),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        children: [
          TextButton.icon(
            onPressed: () => onFinish(false),
            style: TextButton.styleFrom(foregroundColor: theme.chromeForeground),
            icon: const Icon(Icons.undo_rounded, size: 18),
            label: const Text('返回'),
          ),
          FilledButton(
            onPressed: () => onFinish(true),
            style: FilledButton.styleFrom(
              backgroundColor: theme.accent,
              foregroundColor: theme.background,
            ),
            child: const Text('留在此处'),
          ),
        ],
      ),
    ),
  );
}

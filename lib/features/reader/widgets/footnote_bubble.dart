import '../../../app/theme/motion.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';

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
            child: CustomSingleChildLayout(
              delegate: _BubblePosition(anchor - safe.topLeft),
              child: Material(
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
                        child: Text(
                          text,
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
                        IconButton(
                          tooltip: '关闭',
                          color: theme.chromeForeground,
                          onPressed: () => Navigator.pop(context, false),
                          icon: const Icon(Icons.close_rounded, size: 20),
                        ),
                        Flexible(
                          child: TextButton.icon(
                            onPressed: () => Navigator.pop(context, true),
                            style: TextButton.styleFrom(
                              foregroundColor: theme.accent,
                            ),
                            icon: const Icon(
                              Icons.arrow_forward_rounded,
                              size: 18,
                            ),
                            label: const Text('跳转'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ) ??
      false;
}

class _BubblePosition extends SingleChildLayoutDelegate {
  const _BubblePosition(this.point);
  final Offset point;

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
    final above = point.dy - 18 - childSize.height;
    final y = above >= 0 ? above : point.dy + 18;
    return Offset(
      (point.dx - childSize.width / 2).clamp(0, size.width - childSize.width),
      y.clamp(0, size.height - childSize.height),
    );
  }

  @override
  bool shouldRelayout(_BubblePosition oldDelegate) =>
      oldDelegate.point != point;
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
            style: TextButton.styleFrom(
              foregroundColor: theme.chromeForeground,
            ),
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

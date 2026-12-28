import 'package:flutter/material.dart';

import '../../app/theme/motion.dart';

/// 弹层统一从主题取背景、圆角、遮罩及拖动条。阅读面板可以覆盖纸色。
Future<T?> showAppSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  BoxConstraints? constraints,
  Color? backgroundColor,
}) {
  final media = MediaQuery.of(context);
  final short = media.size.height - media.viewInsets.bottom < 480;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled || short,
    scrollControlDisabledMaxHeightRatio: .85,
    useSafeArea: useSafeArea,
    constraints: constraints,
    backgroundColor: backgroundColor,
    showDragHandle: !short,
    sheetAnimationStyle: media.disableAnimations
        ? AnimationStyle.noAnimation
        : kSmoothSheetAnimation,
    builder: builder,
  );
}

/// 标题与操作位共用基线，长标题在窄屏下省略。
class SheetHeader extends StatelessWidget {
  const SheetHeader(
    this.title, {
    super.key,
    this.icon,
    this.foreground,
    this.accent,
    this.trailing,
    this.leading,
  });

  final String title;
  final IconData? icon;
  final Color? foreground;
  final Color? accent;
  final Widget? trailing;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tint = accent ?? colors.primary;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        children: [
          if (leading != null)
            leading!
          else if (icon != null) ...[
            DecoratedBox(
              decoration: BoxDecoration(
                color: tint.withValues(alpha: .11),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Padding(
                padding: const EdgeInsets.all(7),
                child: Icon(icon, size: 20, color: tint),
              ),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  height: 1.4,
                  color: foreground ?? colors.onSurface,
                ),
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: (MediaQuery.sizeOf(context).width * .38).clamp(
                  100,
                  210,
                ),
              ),
              child: trailing!,
            ),
          ],
        ],
      ),
    );
  }
}

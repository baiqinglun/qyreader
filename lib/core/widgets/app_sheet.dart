import 'package:flutter/material.dart';

import '../../app/theme/motion.dart';
import '../../app/theme/reading_theme.dart';

/// 弹层统一从主题取背景、圆角、遮罩及拖动条。阅读面板可以覆盖纸色。
Future<T?> showAppSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
}) {
  final media = MediaQuery.of(context);
  final short = media.size.height - media.viewInsets.bottom < 480;
  // 统一由 SheetLayout 控制最大高度与键盘避让，统一开启 scrollControlled，
  // 避免各面板在是否受限、SafeArea、constraints 上各自为政。
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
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

/// 筛选面板里的分组标题（如「最低星级」「阅读状态」）。
class SheetSectionHeader extends StatelessWidget {
  const SheetSectionHeader(
    this.title, {
    super.key,
    this.trailing,
    this.padding = EdgeInsets.zero,
  });

  final String title;
  final Widget? trailing;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w600,
                color: scheme.onSurface.withValues(alpha: 0.86),
              ),
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );
  }
}

/// 筛选 / 多选 / 模板 / 快捷选项统一胶囊。
///
/// 应用主题使用主色；传入 [readingTheme] 时跟随阅读器纸面主题前景与强调色。
/// 选中态带勾选标记（提供了 [icon] 时显示图标）。
class AppFilterChip extends StatelessWidget {
  const AppFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.readingTheme,
    this.enabled = true,
    this.labelStyle,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? icon;

  /// 阅读器纸面主题；非空时跟随其前景 / 强调色。
  final ReadingTheme? readingTheme;
  final bool enabled;
  final TextStyle? labelStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final reading = readingTheme;
    final dark = reading != null
        ? reading.background.computeLuminance() < 0.35
        : theme.brightness == Brightness.dark;
    final active = reading?.accent ?? scheme.primary;
    final normalFg = reading?.chromeForeground ?? scheme.onSurface;
    final mutedFg = reading != null
        ? reading.chromeForeground.withValues(alpha: .72)
        : scheme.onSurfaceVariant;
    final fg = !enabled
        ? normalFg.withValues(alpha: .38)
        : selected
        ? active
        : mutedFg;
    final bg = selected
        ? active.withValues(alpha: dark ? .24 : .11)
        : reading != null
        ? normalFg.withValues(alpha: dark ? .07 : .055)
        : scheme.surfaceContainerHighest.withValues(alpha: dark ? .36 : .55);
    final border = selected
        ? active.withValues(alpha: dark ? .62 : .55)
        : reading != null
        ? normalFg.withValues(alpha: dark ? .20 : .16)
        : scheme.outlineVariant.withValues(alpha: dark ? .48 : .70);
    final radius = BorderRadius.circular(12);
    final interactive = enabled && onTap != null;
    return Semantics(
      button: onTap != null,
      selected: selected,
      enabled: enabled,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: border, width: selected ? 1.1 : .8),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: interactive ? onTap : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 38),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null)
                    Icon(icon, size: 16, color: fg)
                  else if (selected)
                    Icon(Icons.check_rounded, size: 16, color: fg),
                  if (icon != null || selected) const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fg,
                        fontSize: 13.5,
                        height: 1.25,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ).merge(labelStyle),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 弹层底部操作栏：可选顶部分隔线，leading 左置，其余按钮右对齐。
class SheetFooter extends StatelessWidget {
  const SheetFooter({
    super.key,
    this.leading,
    required this.children,
    this.showDivider = true,
    this.padding = const EdgeInsets.fromLTRB(20, 12, 20, 12),
  });

  final Widget? leading;
  final List<Widget> children;
  final bool showDivider;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: showDivider
            ? Border(
                top: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: .45),
                  width: .8,
                ),
              )
            : null,
      ),
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            if (leading != null) leading!,
            if (leading != null && children.isNotEmpty) const Spacer(),
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// 标准底部面板骨架：固定标题 / 可滚动内容 / 底部操作栏，统一最大高度与键盘避让。
class SheetLayout extends StatelessWidget {
  const SheetLayout({
    super.key,
    this.header,
    required this.body,
    this.footer,
    this.maxHeightFactor = .78,
    this.height,
    this.headerPadding = const EdgeInsets.fromLTRB(20, 0, 12, 4),
    this.bodyPadding = const EdgeInsets.fromLTRB(20, 4, 20, 16),
    this.scrollable = true,
    this.avoidKeyboard = true,
  });

  /// 顶部固定标题（可为空：分享/预览类面板不需要标题行）。
  final Widget? header;
  final Widget body;
  final Widget? footer;
  final double maxHeightFactor;

  /// 固定内容高度（如标签选择/书架设置）；与 `maxHeightFactor` 取较小值。
  final double? height;
  final EdgeInsetsGeometry headerPadding;
  final EdgeInsetsGeometry bodyPadding;
  final bool scrollable;
  final bool avoidKeyboard;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    Widget column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (header != null) Padding(padding: headerPadding, child: header!),
        Flexible(
          child: scrollable
              ? SingleChildScrollView(padding: bodyPadding, child: body)
              : Padding(padding: bodyPadding, child: body),
        ),
        if (footer != null) footer!,
      ],
    );
    if (height != null) {
      column = SizedBox(height: height, child: column);
    }
    Widget content = ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: media.size.height * maxHeightFactor,
      ),
      child: column,
    );
    if (avoidKeyboard && media.viewInsets.bottom > 0) {
      content = Padding(
        padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
        child: content,
      );
    }
    return SafeArea(top: false, child: content);
  }
}

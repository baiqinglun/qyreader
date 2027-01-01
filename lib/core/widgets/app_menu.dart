/// 全应用统一的下拉选项与弹出菜单样式令牌与共享组件。
///
/// 复用 [AppTheme] 已建立的弹窗表面色（`panel`）、阴影与遮罩层次，
/// 并支持在阅读器内覆盖为 [ReadingTheme] 的 chrome 色板（纸/纯白/羊皮/夜间/纯黑）。
library;

import 'package:flutter/material.dart';

import '../../app/theme/motion.dart';
import '../../app/theme/reading_theme.dart';

/// 下拉选项与弹出菜单共享尺寸/圆角/描边令牌。
class AppMenuTokens {
  AppMenuTokens._();

  /// 菜单浮层容器圆角（介于按钮 14 与卡片 20 / 弹窗 24 之间）。
  static const double radius = 16;

  /// 菜单项选中底纹圆角。
  static const double itemRadius = 10;

  /// 下拉触发器容器圆角。
  static const double triggerRadius = 12;

  /// 菜单与触发器极细描边宽度。
  static const double borderWidth = 0.8;

  /// 菜单浮层柔和投影高度。
  static const double elevation = 4;

  /// 弹出菜单最小宽度。
  static const double minWidth = 168;

  /// 弹出菜单最大宽度。
  static const double maxWidth = 280;

  /// 菜单浮层最大高度（超出后可滚动，避免超屏溢出）。
  static const double maxHeight = 320;

  /// 弹出菜单单项高度。
  static const double itemHeight = 44;

  /// DropdownButton 单项高度（满足 Flutter >= kMinInteractiveDimension 约束）。
  static const double dropdownItemHeight = kMinInteractiveDimension;

  /// 菜单项图标尺寸。
  static const double iconSize = 18;

  /// 选中勾选图标尺寸。
  static const double checkIconSize = 17;

  /// 图标与文案间距。
  static const double iconGap = 10;

  /// 菜单容器上下内边距。
  static const EdgeInsets menuPadding = EdgeInsets.symmetric(vertical: 6);

  /// 菜单项外边距（让选中底纹与浮层边缘保留留白）。
  static const EdgeInsets itemOuterPadding = EdgeInsets.symmetric(
    horizontal: 6,
  );

  /// 菜单项内边距。
  static const EdgeInsets itemInnerPadding = EdgeInsets.symmetric(
    horizontal: 10,
    vertical: 8,
  );

  /// 标准主题下的极细描边色。
  static Color borderColorFor(ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    return scheme.outlineVariant.withValues(alpha: dark ? 0.52 : 0.72);
  }

  /// 统一菜单容器形状（圆角 + 极细描边）。
  static RoundedRectangleBorder menuShape(Color borderColor) {
    return RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
      side: BorderSide(color: borderColor, width: borderWidth),
    );
  }

  /// 计算自适应屏幕尺寸的弹出菜单约束，防止超屏溢出。
  static BoxConstraints menuConstraints(
    BuildContext context, {
    double? minWidth,
    double? maxWidth,
    double? maxHeight,
  }) {
    final size = MediaQuery.sizeOf(context);
    final effectiveMaxW = (size.width - 32).clamp(
      140.0,
      maxWidth ?? AppMenuTokens.maxWidth,
    );
    final effectiveMinW = (minWidth ?? AppMenuTokens.minWidth).clamp(
      0.0,
      effectiveMaxW,
    );
    final effectiveMaxH = (size.height * 0.55).clamp(
      120.0,
      maxHeight ?? AppMenuTokens.maxHeight,
    );
    return BoxConstraints(
      minWidth: effectiveMinW,
      maxWidth: effectiveMaxW,
      maxHeight: effectiveMaxH,
    );
  }

  /// 计算下拉列表最大高度（按屏幕高度自适应夹紧）。
  static double dropdownMaxHeight(BuildContext context, {double? maxHeight}) {
    final size = MediaQuery.sizeOf(context);
    return (size.height * 0.55).clamp(
      140.0,
      maxHeight ?? AppMenuTokens.maxHeight,
    );
  }
}

/// 解析后的菜单色板，自动适配浅色、深色以及阅读器内 5 套主题背景。
class AppMenuPalette {
  const AppMenuPalette({
    required this.surface,
    required this.foreground,
    required this.mutedForeground,
    required this.accent,
    required this.border,
    required this.selectedFill,
    required this.disabledForeground,
    required this.danger,
    required this.shadow,
    required this.triggerFill,
  });

  /// 从当前主题解析，允许按局部面板（如阅读器 chrome）覆盖底色/前景色/强调色。
  factory AppMenuPalette.of(
    BuildContext context, {
    Color? surface,
    Color? foreground,
    Color? accent,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final customSurface = surface != null;
    final resolvedSurface =
        surface ?? theme.popupMenuTheme.color ?? theme.cardColor;
    final isDark = resolvedSurface.computeLuminance() < 0.35;
    final resolvedFg =
        foreground ??
        (customSurface
            ? (isDark ? const Color(0xFFE5E5E7) : const Color(0xFF2B2B2B))
            : scheme.onSurface);
    final resolvedAccent = accent ?? scheme.primary;
    final border = customSurface
        ? resolvedFg.withValues(alpha: isDark ? 0.16 : 0.12)
        : AppMenuTokens.borderColorFor(scheme);
    final shadow = customSurface
        ? Colors.black.withValues(alpha: isDark ? 0.36 : 0.15)
        : (theme.popupMenuTheme.shadowColor ??
              scheme.shadow.withValues(alpha: isDark ? 0.36 : 0.15));
    final danger = customSurface
        ? (isDark ? const Color(0xFFFF8A80) : const Color(0xFFC62828))
        : scheme.error;
    return AppMenuPalette(
      surface: resolvedSurface,
      foreground: resolvedFg,
      mutedForeground: resolvedFg.withValues(alpha: 0.65),
      accent: resolvedAccent,
      border: border,
      selectedFill: resolvedAccent.withValues(alpha: isDark ? 0.20 : 0.11),
      disabledForeground: resolvedFg.withValues(alpha: 0.38),
      danger: danger,
      shadow: shadow,
      triggerFill: resolvedFg.withValues(alpha: isDark ? 0.07 : 0.045),
    );
  }

  /// 从阅读主题构建色板（纸/纯白/羊皮/夜间/纯黑）。
  factory AppMenuPalette.fromReadingTheme(
    BuildContext context,
    ReadingTheme readingTheme,
  ) {
    return AppMenuPalette.of(
      context,
      surface: readingTheme.chromeSurface,
      foreground: readingTheme.chromeForeground,
      accent: readingTheme.accent,
    );
  }

  final Color surface;
  final Color foreground;
  final Color mutedForeground;
  final Color accent;
  final Color border;
  final Color selectedFill;
  final Color disabledForeground;
  final Color danger;
  final Color shadow;
  final Color triggerFill;
}

/// 供 [AppTheme] 注册的全局 [PopupMenuThemeData]。
PopupMenuThemeData appPopupMenuTheme(
  ColorScheme scheme, {
  required Color panel,
  required Color shadow,
}) {
  final border = AppMenuTokens.borderColorFor(scheme);
  return PopupMenuThemeData(
    surfaceTintColor: Colors.transparent,
    shape: AppMenuTokens.menuShape(border),
    color: panel,
    elevation: AppMenuTokens.elevation,
    shadowColor: shadow,
    position: PopupMenuPosition.under,
    menuPadding: AppMenuTokens.menuPadding,
    iconColor: scheme.onSurface,
    textStyle: TextStyle(
      color: scheme.onSurface,
      fontSize: 14.5,
      fontWeight: FontWeight.w500,
      height: 1.3,
    ),
    labelTextStyle: WidgetStateProperty.resolveWith((states) {
      final disabled = states.contains(WidgetState.disabled);
      return TextStyle(
        color: disabled
            ? scheme.onSurface.withValues(alpha: 0.38)
            : scheme.onSurface,
        fontSize: 14.5,
        fontWeight: FontWeight.w500,
        height: 1.3,
      );
    }),
  );
}

/// 供 [AppTheme] 注册的全局 [MenuThemeData]（作用于 [MenuAnchor]）。
MenuThemeData appMenuTheme(
  ColorScheme scheme, {
  required Color panel,
  required Color shadow,
}) {
  final border = AppMenuTokens.borderColorFor(scheme);
  return MenuThemeData(
    style: MenuStyle(
      backgroundColor: WidgetStatePropertyAll(panel),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      elevation: const WidgetStatePropertyAll(AppMenuTokens.elevation),
      shadowColor: WidgetStatePropertyAll(shadow),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      ),
      shape: WidgetStatePropertyAll(AppMenuTokens.menuShape(border)),
      minimumSize: const WidgetStatePropertyAll(
        Size(AppMenuTokens.minWidth, 0),
      ),
      maximumSize: const WidgetStatePropertyAll(
        Size(AppMenuTokens.maxWidth, AppMenuTokens.maxHeight),
      ),
    ),
  );
}

/// 供 [AppTheme] 注册的全局 [MenuButtonThemeData]（作用于 [MenuItemButton]）。
MenuButtonThemeData appMenuButtonTheme(ColorScheme scheme) {
  return MenuButtonThemeData(
    style: ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(
        Size(0, AppMenuTokens.itemHeight),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppMenuTokens.itemRadius),
        ),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500, height: 1.3),
      ),
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return scheme.onSurface.withValues(alpha: 0.38);
        }
        return scheme.onSurface;
      }),
      iconColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          return scheme.onSurface.withValues(alpha: 0.38);
        }
        return scheme.onSurfaceVariant;
      }),
      iconSize: const WidgetStatePropertyAll(AppMenuTokens.iconSize),
    ),
  );
}

/// 供 [AppTheme] 注册的全局 [DropdownMenuThemeData]（作用于 Material 3 [DropdownMenu]）。
DropdownMenuThemeData appDropdownMenuTheme(
  ColorScheme scheme, {
  required Color panel,
  required Color shadow,
}) {
  final border = AppMenuTokens.borderColorFor(scheme);
  return DropdownMenuThemeData(
    textStyle: TextStyle(
      color: scheme.onSurface,
      fontSize: 14.5,
      fontWeight: FontWeight.w500,
      height: 1.3,
    ),
    menuStyle: MenuStyle(
      backgroundColor: WidgetStatePropertyAll(panel),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      elevation: const WidgetStatePropertyAll(AppMenuTokens.elevation),
      shadowColor: WidgetStatePropertyAll(shadow),
      padding: const WidgetStatePropertyAll(AppMenuTokens.menuPadding),
      shape: WidgetStatePropertyAll(AppMenuTokens.menuShape(border)),
      maximumSize: const WidgetStatePropertyAll(
        Size(AppMenuTokens.maxWidth, AppMenuTokens.maxHeight),
      ),
    ),
  );
}

/// 菜单/下拉选项数据描述。
class AppMenuOption<T> {
  const AppMenuOption({
    required this.value,
    required this.label,
    this.key,
    this.subtitle,
    this.icon,
    this.trailing,
    this.selected = false,
    this.enabled = true,
    this.destructive = false,
    this.dividerBefore = false,
  });

  final T value;
  final String label;
  final Key? key;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final bool selected;
  final bool enabled;
  final bool destructive;
  final bool dividerBefore;
}

/// 统一菜单项渲染行：支持图标、副标题、选中底纹与勾选标记、禁用态与危险操作语义色。
class AppMenuItemTile extends StatelessWidget {
  const AppMenuItemTile({
    super.key,
    required this.label,
    required this.palette,
    this.subtitle,
    this.icon,
    this.leading,
    this.trailing,
    this.selected = false,
    this.enabled = true,
    this.destructive = false,
    this.expandLabel = true,
    this.labelMaxLines = 1,
    this.subtitleMaxLines = 2,
  });

  final String label;
  final AppMenuPalette palette;
  final String? subtitle;
  final IconData? icon;

  /// 自定义前置组件（如标注颜色条）；优先于 [icon]。
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final bool enabled;
  final bool destructive;
  final bool expandLabel;
  final int labelMaxLines;
  final int subtitleMaxLines;

  @override
  Widget build(BuildContext context) {
    final textColor = !enabled
        ? palette.disabledForeground
        : destructive
        ? palette.danger
        : selected
        ? palette.accent
        : palette.foreground;
    final iconColor = !enabled
        ? palette.disabledForeground
        : destructive
        ? palette.danger
        : selected
        ? palette.accent
        : palette.mutedForeground;
    final subtitleColor = !enabled
        ? palette.disabledForeground
        : destructive
        ? palette.danger.withValues(alpha: 0.78)
        : palette.mutedForeground;

    final labelWidget = subtitle == null
        ? Text(
            label,
            maxLines: labelMaxLines,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: textColor,
              fontSize: 14.5,
              height: 1.3,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                maxLines: labelMaxLines,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: textColor,
                  fontSize: 14.5,
                  height: 1.3,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle!,
                maxLines: subtitleMaxLines,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: subtitleColor,
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
            ],
          );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: selected && enabled ? palette.selectedFill : Colors.transparent,
        borderRadius: BorderRadius.circular(AppMenuTokens.itemRadius),
      ),
      child: Padding(
        padding: AppMenuTokens.itemInnerPadding,
        child: Row(
          mainAxisSize: expandLabel ? MainAxisSize.max : MainAxisSize.min,
          children: [
            if (leading != null) ...[
              leading!,
              const SizedBox(width: AppMenuTokens.iconGap),
            ] else if (icon != null) ...[
              Icon(icon, size: AppMenuTokens.iconSize, color: iconColor),
              const SizedBox(width: AppMenuTokens.iconGap),
            ],
            if (expandLabel)
              Expanded(child: labelWidget)
            else
              Flexible(fit: FlexFit.loose, child: labelWidget),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              trailing!,
            ] else if (selected) ...[
              const SizedBox(width: 8),
              Icon(
                Icons.check_rounded,
                size: AppMenuTokens.checkIconSize,
                color: !enabled
                    ? palette.disabledForeground
                    : destructive
                    ? palette.danger
                    : palette.accent,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 统一菜单项按钮：菜单项 + 点击水波纹，供底部面板选项复用同一套样式。
class AppMenuItemButton extends StatelessWidget {
  const AppMenuItemButton({
    super.key,
    required this.label,
    this.onTap,
    this.subtitle,
    this.icon,
    this.leading,
    this.trailing,
    this.selected = false,
    this.enabled = true,
    this.destructive = false,
    this.palette,
    this.labelMaxLines = 1,
    this.subtitleMaxLines = 2,
  });

  final String label;
  final VoidCallback? onTap;
  final String? subtitle;
  final IconData? icon;

  /// 自定义前置组件（如颜色条）；优先于 [icon]。
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final bool enabled;
  final bool destructive;
  final AppMenuPalette? palette;
  final int labelMaxLines;
  final int subtitleMaxLines;

  @override
  Widget build(BuildContext context) {
    final resolved = palette ?? AppMenuPalette.of(context);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppMenuTokens.itemRadius),
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: AppMenuItemTile(
            label: label,
            subtitle: subtitle,
            icon: icon,
            leading: leading,
            trailing: trailing,
            selected: selected,
            enabled: enabled,
            destructive: destructive,
            palette: resolved,
            labelMaxLines: labelMaxLines,
            subtitleMaxLines: subtitleMaxLines,
          ),
        ),
      ),
    );
  }
}

/// 统一弹出菜单分割线（极细描边色，高度紧凑）。
class AppPopupMenuDivider extends PopupMenuEntry<Never> {
  const AppPopupMenuDivider({super.key, this.color, this.height = 9});

  final Color? color;

  @override
  final double height;

  @override
  bool represents(void value) => false;

  @override
  State<AppPopupMenuDivider> createState() => _AppPopupMenuDividerState();
}

class _AppPopupMenuDividerState extends State<AppPopupMenuDivider> {
  @override
  Widget build(BuildContext context) {
    final border = widget.color ?? AppMenuPalette.of(context).border;
    return Divider(
      height: widget.height,
      thickness: AppMenuTokens.borderWidth,
      indent: 12,
      endIndent: 12,
      color: border,
    );
  }
}

/// 统一弹出菜单按钮：封装 [PopupMenuButton]，对齐圆角、极细描边、阴影、约束、选中态与语义色。
class AppPopupMenuButton<T> extends StatelessWidget {
  const AppPopupMenuButton({
    super.key,
    required this.items,
    required this.onSelected,
    this.tooltip,
    this.icon,
    this.child,
    this.initialValue,
    this.padding = const EdgeInsets.all(8),
    this.enabled = true,
    this.readingTheme,
    this.palette,
    this.constraints,
    this.offset = const Offset(0, 4),
    this.position = PopupMenuPosition.under,
  }) : assert(icon == null || child == null, 'icon 与 child 不能同时指定');

  final List<AppMenuOption<T>> items;
  final PopupMenuItemSelected<T> onSelected;
  final String? tooltip;
  final Widget? icon;
  final Widget? child;
  final T? initialValue;
  final EdgeInsetsGeometry padding;
  final bool enabled;
  final ReadingTheme? readingTheme;
  final AppMenuPalette? palette;
  final BoxConstraints? constraints;
  final Offset offset;
  final PopupMenuPosition position;

  @override
  Widget build(BuildContext context) {
    final resolved =
        palette ??
        (readingTheme != null
            ? AppMenuPalette.fromReadingTheme(context, readingTheme!)
            : AppMenuPalette.of(context));

    return PopupMenuButton<T>(
      tooltip: tooltip,
      enabled: enabled,
      initialValue: initialValue,
      padding: padding,
      offset: offset,
      position: position,
      color: resolved.surface,
      surfaceTintColor: Colors.transparent,
      elevation: AppMenuTokens.elevation,
      shadowColor: resolved.shadow,
      shape: AppMenuTokens.menuShape(resolved.border),
      menuPadding: AppMenuTokens.menuPadding,
      constraints: constraints ?? AppMenuTokens.menuConstraints(context),
      icon: child == null
          ? (icon ?? Icon(Icons.more_horiz, color: resolved.foreground))
          : null,
      onSelected: onSelected,
      itemBuilder: (_) {
        final entries = <PopupMenuEntry<T>>[];
        for (var i = 0; i < items.length; i++) {
          final opt = items[i];
          if (opt.dividerBefore && entries.isNotEmpty) {
            entries.add(AppPopupMenuDivider(color: resolved.border));
          }
          entries.add(
            PopupMenuItem<T>(
              key: opt.key,
              value: opt.value,
              enabled: opt.enabled,
              height: opt.subtitle != null ? 58 : AppMenuTokens.itemHeight,
              padding: AppMenuTokens.itemOuterPadding,
              child: AppMenuItemTile(
                label: opt.label,
                subtitle: opt.subtitle,
                icon: opt.icon,
                trailing: opt.trailing,
                selected: opt.selected,
                enabled: opt.enabled,
                destructive: opt.destructive,
                palette: resolved,
              ),
            ),
          );
        }
        return entries;
      },
      child: child,
    );
  }
}

/// 下拉触发器样式。
enum AppDropdownTriggerStyle {
  /// 带极细描边与淡底填充的圆角下拉框（适用于面板表单/常规行）。
  filled,

  /// 无外框的紧凑行内下拉（适用于右对齐设置行或紧凑悬浮工具条）。
  inline,
}

/// 统一下拉选择控件：内部保留 [DropdownButton] 交互语义，统一菜单底色、圆角、阴影、最大高度与选中态。
class AppDropdown<T> extends StatelessWidget {
  const AppDropdown({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.dropdownKey,
    this.hint,
    this.isExpanded = true,
    this.isDense = false,
    this.alignment = AlignmentDirectional.centerStart,
    this.triggerStyle = AppDropdownTriggerStyle.filled,
    this.readingTheme,
    this.surfaceColor,
    this.foregroundColor,
    this.accentColor,
    this.menuMaxHeight,
    this.textStyle,
    this.semanticLabel,
  });

  final T? value;
  final List<AppMenuOption<T>> options;
  final ValueChanged<T?>? onChanged;
  final Key? dropdownKey;
  final String? hint;
  final bool isExpanded;
  final bool isDense;
  final AlignmentGeometry alignment;
  final AppDropdownTriggerStyle triggerStyle;
  final ReadingTheme? readingTheme;
  final Color? surfaceColor;
  final Color? foregroundColor;
  final Color? accentColor;
  final double? menuMaxHeight;
  final TextStyle? textStyle;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final palette = readingTheme != null
        ? AppMenuPalette.fromReadingTheme(context, readingTheme!)
        : AppMenuPalette.of(
            context,
            surface: surfaceColor,
            foreground: foregroundColor,
            accent: accentColor,
          );
    final disabled = onChanged == null;
    final resolvedTextStyle =
        (textStyle ??
                const TextStyle(
                  fontSize: 14,
                  height: 1.3,
                  fontWeight: FontWeight.w500,
                ))
            .copyWith(
              color: disabled ? palette.disabledForeground : palette.foreground,
            );
    final hasValidValue =
        value != null && options.any((opt) => opt.value == value);

    final dropdown = DropdownButtonHideUnderline(
      child: DropdownButton<T>(
        key: dropdownKey,
        value: hasValidValue ? value : null,
        isExpanded: isExpanded,
        isDense: isDense,
        alignment: alignment,
        borderRadius: BorderRadius.circular(AppMenuTokens.radius),
        dropdownColor: palette.surface,
        elevation: AppMenuTokens.elevation.toInt(),
        menuMaxHeight: AppMenuTokens.dropdownMaxHeight(
          context,
          maxHeight: menuMaxHeight,
        ),
        itemHeight: AppMenuTokens.dropdownItemHeight,
        focusColor: Colors.transparent,
        style: resolvedTextStyle,
        hint: hint == null
            ? null
            : Align(
                alignment: alignment,
                child: Text(
                  hint!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: resolvedTextStyle.copyWith(
                    color: palette.mutedForeground,
                    fontWeight: FontWeight.w400,
                  ),
                ),
              ),
        icon: Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 18,
            color: disabled
                ? palette.disabledForeground
                : palette.mutedForeground,
          ),
        ),
        selectedItemBuilder: (_) => [
          for (final opt in options)
            Align(
              alignment: alignment,
              child: Row(
                mainAxisSize: isExpanded ? MainAxisSize.max : MainAxisSize.min,
                children: [
                  if (opt.icon != null) ...[
                    Icon(
                      opt.icon,
                      size: 16,
                      color: disabled
                          ? palette.disabledForeground
                          : opt.destructive
                          ? palette.danger
                          : palette.mutedForeground,
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (isExpanded)
                    Expanded(
                      child: Align(
                        alignment: alignment,
                        child: Text(
                          opt.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: resolvedTextStyle.copyWith(
                            color: disabled
                                ? palette.disabledForeground
                                : opt.destructive
                                ? palette.danger
                                : palette.foreground,
                          ),
                        ),
                      ),
                    )
                  else
                    Flexible(
                      fit: FlexFit.loose,
                      child: Text(
                        opt.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: resolvedTextStyle.copyWith(
                          color: disabled
                              ? palette.disabledForeground
                              : opt.destructive
                              ? palette.danger
                              : palette.foreground,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
        items: [
          for (final opt in options)
            DropdownMenuItem<T>(
              key: opt.key,
              value: opt.value,
              enabled: opt.enabled,
              child: AppMenuItemTile(
                label: opt.label,
                icon: opt.icon,
                trailing: opt.trailing,
                selected: hasValidValue && opt.value == value,
                enabled: opt.enabled,
                destructive: opt.destructive,
                expandLabel: isExpanded,
                palette: palette,
              ),
            ),
        ],
        onChanged: onChanged,
      ),
    );

    Widget result;
    if (triggerStyle == AppDropdownTriggerStyle.filled) {
      result = DecoratedBox(
        decoration: BoxDecoration(
          color: palette.triggerFill,
          borderRadius: BorderRadius.circular(AppMenuTokens.triggerRadius),
          border: Border.all(
            color: palette.border,
            width: AppMenuTokens.borderWidth,
          ),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: isDense ? 36 : 42),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: dropdown,
          ),
        ),
      );
    } else {
      result = dropdown;
    }

    if (semanticLabel != null) {
      result = Semantics(label: semanticLabel, child: result);
    }
    return result;
  }
}

/// 统一表单下拉字段：封装 [DropdownButtonFormField]，对齐圆角、极细描边、菜单表面色、限高滚动与选中态。
class AppDropdownFormField<T> extends StatelessWidget {
  const AppDropdownFormField({
    super.key,
    required this.options,
    required this.onChanged,
    this.value,
    this.labelText,
    this.hintText,
    this.readingTheme,
    this.menuMaxHeight,
  });

  final T? value;
  final List<AppMenuOption<T>> options;
  final ValueChanged<T?>? onChanged;
  final String? labelText;
  final String? hintText;
  final ReadingTheme? readingTheme;
  final double? menuMaxHeight;

  @override
  Widget build(BuildContext context) {
    final palette = readingTheme != null
        ? AppMenuPalette.fromReadingTheme(context, readingTheme!)
        : AppMenuPalette.of(context);
    final disabled = onChanged == null;
    final hasValidValue =
        value != null && options.any((opt) => opt.value == value);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppMenuTokens.triggerRadius),
      borderSide: BorderSide(
        color: palette.border,
        width: AppMenuTokens.borderWidth,
      ),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppMenuTokens.triggerRadius),
      borderSide: BorderSide(color: palette.accent, width: 1.2),
    );

    return DropdownButtonFormField<T>(
      value: hasValidValue ? value : null,
      isExpanded: true,
      dropdownColor: palette.surface,
      borderRadius: BorderRadius.circular(AppMenuTokens.radius),
      elevation: AppMenuTokens.elevation.toInt(),
      menuMaxHeight: AppMenuTokens.dropdownMaxHeight(
        context,
        maxHeight: menuMaxHeight,
      ),
      itemHeight: AppMenuTokens.dropdownItemHeight,
      icon: Icon(
        Icons.keyboard_arrow_down_rounded,
        size: 20,
        color: disabled ? palette.disabledForeground : palette.mutedForeground,
      ),
      style: TextStyle(
        color: disabled ? palette.disabledForeground : palette.foreground,
        fontSize: 14.5,
        fontWeight: FontWeight.w500,
      ),
      decoration: InputDecoration(
        labelText: labelText,
        hintText: hintText,
        filled: true,
        fillColor: palette.triggerFill,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
        border: border,
        enabledBorder: border,
        disabledBorder: border,
        focusedBorder: focusedBorder,
      ),
      selectedItemBuilder: (_) => [
        for (final opt in options)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              opt.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: disabled
                    ? palette.disabledForeground
                    : opt.destructive
                    ? palette.danger
                    : palette.foreground,
                fontSize: 14.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
      ],
      items: [
        for (final opt in options)
          DropdownMenuItem<T>(
            key: opt.key,
            value: opt.value,
            enabled: opt.enabled,
            child: AppMenuItemTile(
              label: opt.label,
              icon: opt.icon,
              trailing: opt.trailing,
              selected: hasValidValue && opt.value == value,
              enabled: opt.enabled,
              destructive: opt.destructive,
              palette: palette,
            ),
          ),
      ],
      onChanged: onChanged,
    );
  }
}

/// 统一浮层菜单容器（用于行内命令联想菜单等自定义浮层，复用同一套圆角/描边/阴影/背景色）。
class AppMenuContainer extends StatelessWidget {
  const AppMenuContainer({
    super.key,
    required this.child,
    this.padding = AppMenuTokens.menuPadding,
    this.readingTheme,
    this.palette,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final ReadingTheme? readingTheme;
  final AppMenuPalette? palette;

  @override
  Widget build(BuildContext context) {
    final resolved =
        palette ??
        (readingTheme != null
            ? AppMenuPalette.fromReadingTheme(context, readingTheme!)
            : AppMenuPalette.of(context));
    return Material(
      color: resolved.surface,
      surfaceTintColor: Colors.transparent,
      elevation: AppMenuTokens.elevation,
      shadowColor: resolved.shadow,
      shape: AppMenuTokens.menuShape(resolved.border),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    );
  }
}

/// 统一选项对话框（替代样式分散的 [SimpleDialog] 选项选择）。
Future<T?> showAppOptionDialog<T>({
  required BuildContext context,
  required String title,
  required List<AppMenuOption<T>> options,
  String? description,
  T? selectedValue,
}) {
  return showDialog<T>(
    context: context,
    animationStyle: kSmoothSheetAnimation,
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final palette = AppMenuPalette.of(ctx);
      final maxListHeight = (MediaQuery.sizeOf(ctx).height * 0.5).clamp(
        140.0,
        360.0,
      );
      return Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 260, maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 20, 14, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    title,
                    style:
                        theme.dialogTheme.titleTextStyle ??
                        theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
                if (description != null) ...[
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      description,
                      style:
                          theme.dialogTheme.contentTextStyle?.copyWith(
                            fontSize: 13,
                          ) ??
                          TextStyle(
                            color: palette.mutedForeground,
                            fontSize: 13,
                            height: 1.4,
                          ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxListHeight),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0; i < options.length; i++) ...[
                          if (options[i].dividerBefore && i > 0)
                            Divider(
                              height: 9,
                              thickness: AppMenuTokens.borderWidth,
                              indent: 10,
                              endIndent: 10,
                              color: palette.border,
                            ),
                          Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              key: options[i].key,
                              borderRadius: BorderRadius.circular(
                                AppMenuTokens.itemRadius,
                              ),
                              onTap: options[i].enabled
                                  ? () =>
                                        Navigator.of(ctx).pop(options[i].value)
                                  : null,
                              child: AppMenuItemTile(
                                label: options[i].label,
                                subtitle: options[i].subtitle,
                                icon: options[i].icon,
                                trailing: options[i].trailing,
                                selected:
                                    options[i].selected ||
                                    (selectedValue != null &&
                                        options[i].value == selectedValue),
                                enabled: options[i].enabled,
                                destructive: options[i].destructive,
                                palette: palette,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

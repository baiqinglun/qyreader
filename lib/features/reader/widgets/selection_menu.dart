/// 选区标注菜单：复制 / 划线 / 高亮 / 笔记 /（定位未定位笔记）/ 从此听 / 跨页。
library;

import 'package:flutter/material.dart';

import '../../../domain/entities/annotation.dart';
import '../../../app/theme/reading_theme.dart';
import '../reader_bridge_events.dart' show SelectionRect;

/// 划线语义色的 UI 色值。
const Map<AnnotationColor, Color> kAnnotationColors = {
  AnnotationColor.yellow: Color(0xFFF7D774),
  AnnotationColor.green: Color(0xFFA9D98B),
  AnnotationColor.blue: Color(0xFF9CC3F5),
  AnnotationColor.rose: Color(0xFFF2A9B8),
  AnnotationColor.orange: Color(0xFFF6B77B),
  AnnotationColor.purple: Color(0xFFC3A7E8),
  AnnotationColor.teal: Color(0xFF81D4CA),
};

/// 标注颜色的中文名称。
const Map<AnnotationColor, String> kAnnotationColorNames = {
  AnnotationColor.yellow: '黄色',
  AnnotationColor.green: '绿色',
  AnnotationColor.blue: '蓝色',
  AnnotationColor.rose: '玫红',
  AnnotationColor.orange: '橙色',
  AnnotationColor.purple: '紫色',
  AnnotationColor.teal: '青色',
};

/// 选区标注菜单。
class SelectionMenu extends StatefulWidget {
  const SelectionMenu({
    required this.rect,
    required this.theme,
    required this.onCopy,
    required this.onUnderline,
    required this.onHighlight,
    required this.onNote,
    required this.onListen,
    this.onAskAi,
    this.onLookup,
    this.selectedColor = AnnotationColor.yellow,
    this.onColorSelected,
    this.onLocateNote,
    super.key,
  });

  /// 选区视口矩形。
  final SelectionRect rect;

  /// 阅读主题（面板跟随纸面配色）。
  final ReadingTheme theme;

  /// 当前选中的标注颜色。
  final AnnotationColor selectedColor;

  /// 选中颜色回调。
  final ValueChanged<AnnotationColor>? onColorSelected;

  /// 复制选区。
  final VoidCallback onCopy;

  /// 划线（下划线）。
  final VoidCallback onUnderline;

  /// 高亮。
  final VoidCallback onHighlight;

  /// 写笔记。
  final VoidCallback onNote;

  /// 从此处开始朗读。
  final VoidCallback onListen;

  /// 针对选区向 AI 提问。
  final VoidCallback? onAskAi;

  /// 离线查词。
  final VoidCallback? onLookup;

  /// 把当前选区设成某条未定位笔记的位置（有未定位笔记时才显示）。
  final VoidCallback? onLocateNote;

  @override
  State<SelectionMenu> createState() => _SelectionMenuState();
}

class _SelectionMenuState extends State<SelectionMenu> {
  late AnnotationColor _color = widget.selectedColor;

  @override
  void didUpdateWidget(covariant SelectionMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedColor != widget.selectedColor) {
      _color = widget.selectedColor;
    }
  }

  void _pickColor(AnnotationColor c) {
    setState(() => _color = c);
    widget.onColorSelected?.call(c);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    const menuHeight = 114.0;
    const margin = 10.0;
    // 有「定位」或「问AI」时适当加宽；窄屏夹到左右各留 10。
    final baseWidth =
        270.0 +
        (widget.onLocateNote != null ? 40.0 : 0.0) +
        (widget.onAskAi != null ? 42.0 : 0.0) +
        (widget.onLookup != null ? 42.0 : 0.0);
    final menuWidth = baseWidth.clamp(0.0, size.width - margin * 2).toDouble();
    // 优先放选区上方，放不下放下方；水平方向钳制在屏内。
    final placeAbove = widget.rect.top > menuHeight + margin + 8;
    final top = placeAbove
        ? (widget.rect.top - menuHeight - 10).clamp(
            0.0,
            size.height - menuHeight,
          )
        : (widget.rect.top + widget.rect.height + 10).clamp(
            0.0,
            size.height - menuHeight,
          );
    final left = widget.rect.left.clamp(
      margin,
      (size.width - margin - menuWidth).clamp(margin, double.infinity),
    );

    final fg = widget.theme.chromeForeground;
    return Positioned(
      left: left,
      top: top,
      child: Material(
        key: const ValueKey('selection-menu'),
        elevation: 10,
        shadowColor: Colors.black.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(16),
        color: widget.theme.chromeSurface,
        child: Container(
          width: menuWidth,
          height: menuHeight,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: fg.withValues(alpha: 0.08)),
          ),
          child: Column(
            children: [
              // 颜色选择行：先选颜色，再点「划线」或「高亮」直接落库
              SizedBox(
                height: 30,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final c in AnnotationColor.values)
                      GestureDetector(
                        key: ValueKey('selection-color-${c.name}'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _pickColor(c),
                        child: SizedBox(
                          width: 28,
                          height: 28,
                          child: Center(
                            child: Container(
                              width: _color == c ? 22 : 18,
                              height: _color == c ? 22 : 18,
                              decoration: BoxDecoration(
                                color: kAnnotationColors[c]!,
                                shape: BoxShape.circle,
                                border: _color == c
                                    ? Border.all(color: fg, width: 2)
                                    : Border.all(
                                        color: fg.withValues(alpha: 0.18),
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Divider(
                height: 6,
                thickness: 0.5,
                color: fg.withValues(alpha: 0.08),
              ),
              Expanded(
                child: Row(
                  children: [
                    _MenuAction(
                      icon: Icons.copy_rounded,
                      label: '复制',
                      color: fg,
                      onTap: widget.onCopy,
                    ),
                    if (widget.onLookup != null)
                      _MenuAction(
                        icon: Icons.menu_book_rounded,
                        label: '查词',
                        color: fg,
                        onTap: widget.onLookup!,
                      ),
                    _MenuAction(
                      icon: Icons.format_underlined,
                      label: '划线',
                      color: fg,
                      onTap: widget.onUnderline,
                    ),
                    _MenuAction(
                      icon: Icons.border_color_outlined,
                      label: '高亮',
                      color: fg,
                      onTap: widget.onHighlight,
                    ),
                    _MenuAction(
                      icon: Icons.edit_note_rounded,
                      label: '笔记',
                      color: fg,
                      onTap: widget.onNote,
                    ),
                    if (widget.onLocateNote != null)
                      _MenuAction(
                        icon: Icons.bookmark_added_outlined,
                        label: '定位',
                        color: fg,
                        onTap: widget.onLocateNote!,
                      ),
                    _MenuAction(
                      icon: Icons.headphones_rounded,
                      label: '从此听',
                      color: fg,
                      onTap: widget.onListen,
                    ),
                    if (widget.onAskAi != null)
                      _MenuAction(
                        icon: Icons.auto_awesome_outlined,
                        label: '问AI',
                        color: fg,
                        onTap: widget.onAskAi!,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuAction extends StatelessWidget {
  const _MenuAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 22, color: color),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color, fontSize: 11, height: 1.1),
            ),
          ],
        ),
      ),
    );
  }
}

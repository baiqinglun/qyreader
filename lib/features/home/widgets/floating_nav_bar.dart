/// 悬浮导航使用主题色标识当前页，底部避开系统手势区。
library;

import 'package:flutter/material.dart';

import '../../../app/theme/motion.dart';
import '../home_tabs.dart';

/// 悬浮胶囊底栏。
class FloatingNavBar extends StatelessWidget {
  const FloatingNavBar({
    required this.index,
    required this.onSelect,
    super.key,
  });

  /// 当前 Tab 下标。
  final int index;

  /// 切换 Tab。
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final height =
        66.0 +
        (MediaQuery.textScalerOf(context).scale(12) - 12).clamp(
              0,
              double.infinity,
            ) *
            1.2;
    // 宽屏（桌面 / 横屏平板）上底栏不跟着拉满整屏，保持手机上的胶囊比例。
    // heightFactor: 1 让它在 bottomNavigationBar 插槽里只占自身高度；不写的话
    // Center 会被撑满整屏，把 body 高度挤成 0（底栏浮在屏幕中间、页面空白）。
    return SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
            child: Container(
              key: const ValueKey('nav-bar'),
              height: height,
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(33),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: dark ? 0.30 : 0.07),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final itemWidth = constraints.maxWidth / kHomeTabs.length;
                  // 胶囊在轨道内滑动：左右各留 10px，高度 52（条高 66，上下各 7）。
                  final pillInset = itemWidth < 80 ? 5.0 : 10.0;
                  return Stack(
                    children: [
                      AnimatedPositioned(
                        key: const ValueKey('nav-pill'),
                        duration: context.motion.standard,
                        curve: kSmoothCurve,
                        left: pillInset + itemWidth * index,
                        top: 7,
                        width: itemWidth - pillInset * 2,
                        height: height - 14,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: scheme.primaryContainer,
                            borderRadius: BorderRadius.circular(26),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          for (var i = 0; i < kHomeTabs.length; i++)
                            Expanded(
                              child: _NavItem(
                                item: kHomeTabs[i],
                                selected: i == index,
                                onTap: () => onSelect(i),
                              ),
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 底栏单项：图标在上、文字在下；选中态由底层的滑动胶囊负责。
class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final ({IconData icon, IconData selected, String label}) item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = selected
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(28),
          onTap: onTap,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  selected ? item.selected : item.icon,
                  size: 22,
                  color: color,
                ),
                const SizedBox(height: 2),
                AnimatedDefaultTextStyle(
                  duration: context.motion.quick,
                  curve: kSmoothCurve,
                  style: Theme.of(context).textTheme.labelMedium!.copyWith(
                    fontSize: 12,
                    height: 1.2,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: color,
                  ),
                  child: Text(item.label, maxLines: 1),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

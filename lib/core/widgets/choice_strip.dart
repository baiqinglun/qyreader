import 'package:flutter/material.dart';

import '../../app/theme/motion.dart';

/// 同层级、互斥的短选项。文字放大时保持选项单行显示，点击范围覆盖整格。
class ChoiceStrip<T> extends StatelessWidget {
  const ChoiceStrip({
    required this.choices,
    required this.selected,
    required this.onChanged,
    super.key,
  });

  final Map<T, String> choices;
  final T selected;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          children: [
            for (final entry in choices.entries)
              Expanded(
                child: Semantics(
                  selected: entry.key == selected,
                  button: true,
                  child: AnimatedContainer(
                    duration: context.motion.quick,
                    curve: kSmoothCurve,
                    decoration: BoxDecoration(
                      color: entry.key == selected
                          ? scheme.primary
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => onChanged(entry.key),
                        child: Container(
                          alignment: Alignment.center,
                          constraints: const BoxConstraints(minHeight: 44),
                          padding: const EdgeInsets.all(6),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              entry.value,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: entry.key == selected
                                    ? scheme.onPrimary
                                    : scheme.onSurfaceVariant,
                                fontSize: 14,
                                fontWeight: entry.key == selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

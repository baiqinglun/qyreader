/// 统一输入框装饰：应用主题与阅读器主题。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/app_theme.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/core/widgets/app_input.dart';

void main() {
  testWidgets('应用输入框统一为浅填充底 + 圆角 14 + 聚焦主题色描边', (tester) async {
    late BuildContext ctx;
    final theme = AppTheme.light();
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final decoration = appInputDecoration(
      ctx,
      labelText: '名称',
      hintText: '输入名称',
    );
    expect(decoration.filled, isTrue);
    expect(
      decoration.fillColor,
      theme.colorScheme.surfaceContainerHighest.withValues(alpha: .45),
    );
    final border = decoration.border! as OutlineInputBorder;
    expect(border.borderRadius, BorderRadius.circular(14));
    expect(border.borderSide, BorderSide.none);
    final focused = decoration.focusedBorder! as OutlineInputBorder;
    expect(focused.borderRadius, BorderRadius.circular(14));
    expect(focused.borderSide.color, theme.colorScheme.primary);
    expect(focused.borderSide.width, 1.5);
    final error = decoration.errorBorder! as OutlineInputBorder;
    expect(error.borderSide.color, theme.colorScheme.error);
  });

  test('阅读器主题输入框跟随纸面强调色', () {
    final theme = ReadingTheme.night;
    final decoration = appReadingInputDecoration(theme, hintText: '写点笔记');
    expect(decoration.filled, isTrue);
    expect(decoration.fillColor, theme.chromeForeground.withValues(alpha: .05));
    final border = decoration.border! as OutlineInputBorder;
    expect(border.borderRadius, BorderRadius.circular(14));
    final focused = decoration.focusedBorder! as OutlineInputBorder;
    expect(focused.borderSide.color, theme.accent);
    expect(focused.borderSide.width, 1.5);
    expect(
      decoration.hintStyle?.color,
      theme.chromeForeground.withValues(alpha: .4),
    );
  });
}

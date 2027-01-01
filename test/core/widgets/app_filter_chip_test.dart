/// 统一筛选胶囊：应用 / 阅读主题配色、字体样式与禁用态。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/app_theme.dart';
import 'package:qy_reader/app/theme/reading_theme.dart';
import 'package:qy_reader/core/widgets/app_sheet.dart';

void main() {
  testWidgets('AppFilterChip 支持阅读主题配色、字体样式与禁用态', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Wrap(
            children: [
              AppFilterChip(
                label: '选中',
                selected: true,
                readingTheme: ReadingTheme.night,
                onTap: () => taps++,
              ),
              AppFilterChip(
                label: '未选',
                selected: false,
                readingTheme: ReadingTheme.night,
                onTap: () => taps++,
              ),
              AppFilterChip(
                label: '禁用',
                selected: false,
                readingTheme: ReadingTheme.night,
                enabled: false,
                onTap: () => taps++,
              ),
              AppFilterChip(
                label: '字体',
                selected: false,
                labelStyle: const TextStyle(fontFamily: 'serif'),
                onTap: () => taps++,
              ),
              const AppFilterChip(label: '静态', selected: false, onTap: null),
            ],
          ),
        ),
      ),
    );

    expect(
      tester.widget<Text>(find.text('选中')).style?.color,
      ReadingTheme.night.accent,
    );
    expect(
      tester.widget<Text>(find.text('未选')).style?.color,
      ReadingTheme.night.chromeForeground.withValues(alpha: .72),
    );
    expect(
      tester.widget<Text>(find.text('禁用')).style?.color,
      ReadingTheme.night.chromeForeground.withValues(alpha: .38),
    );
    expect(tester.widget<Text>(find.text('字体')).style?.fontFamily, 'serif');
    expect(
      tester.widget<Text>(find.text('静态')).style?.color,
      isNot(ReadingTheme.night.chromeForeground.withValues(alpha: .38)),
    );

    await tester.tap(find.text('禁用'));
    await tester.pump();
    expect(taps, 0);
    await tester.tap(find.text('选中'));
    await tester.pump();
    expect(taps, 1);
  });
}

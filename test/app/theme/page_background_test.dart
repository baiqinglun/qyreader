import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/app/theme/app_theme.dart';
import 'package:qy_reader/domain/entities/book.dart';
import 'package:qy_reader/features/home/home_shell.dart';
import 'package:qy_reader/features/shelf/shelf_controller.dart';
import 'package:qy_reader/features/shelf/shelf_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('主题色同时影响亮暗页面，卡片和弹层保持独立层次', () {
    for (final build in [AppTheme.light, AppTheme.dark]) {
      final theme = build(Colors.orange);
      final page = theme.scaffoldBackgroundColor;
      expect(page, isNot(build(Colors.blue).scaffoldBackgroundColor));
      expect(theme.canvasColor, page);
      expect(
        theme.cardColor.computeLuminance(),
        greaterThan(page.computeLuminance()),
      );
      expect(theme.cardTheme.color, theme.cardColor);
      expect(theme.dialogTheme.backgroundColor, theme.cardColor);
      expect(theme.bottomSheetTheme.modalBackgroundColor, theme.cardColor);
      expect(theme.popupMenuTheme.color, theme.cardColor);
    }
  });

  for (final theme in [AppTheme.light(Colors.teal), AppTheme.dark(Colors.red)]) {
    testWidgets('书架、顶栏与主框架同底色 ${theme.brightness}', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            shelfItemsProvider.overrideWith(
              (ref) => Stream.value(<ShelfItem>[]),
            ),
          ],
          child: MaterialApp(
            theme: theme,
            home: AdaptiveHomeNavigation(
              index: 1,
              onSelect: (_) {},
              child: const ShelfPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final page = theme.scaffoldBackgroundColor;
      final scaffolds = tester.widgetList<Scaffold>(find.byType(Scaffold));
      expect(scaffolds, hasLength(2));
      for (final scaffold in scaffolds) {
        expect(scaffold.backgroundColor ?? page, page);
      }
      final bar = tester.widget<AppBar>(find.byType(AppBar));
      expect(bar.backgroundColor ?? theme.appBarTheme.backgroundColor, page);
      final icons = theme.brightness == Brightness.light
          ? Brightness.dark
          : Brightness.light;
      final status =
          bar.systemOverlayStyle ?? theme.appBarTheme.systemOverlayStyle!;
      expect(status.statusBarIconBrightness, icons);
      expect(status.statusBarColor, Colors.transparent);
      final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.descendant(
          of: find.byType(AdaptiveHomeNavigation),
          matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        ).first,
      );
      expect(region.value.systemNavigationBarIconBrightness, icons);
    });
  }
}

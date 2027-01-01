/// 设置页分组：外观 / 资源 / 管理 / 数据 / 关于。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/settings/appearance_provider.dart';
import 'package:qy_reader/features/settings/settings_page.dart';
import 'package:qy_reader/features/shelf/shelf_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  Future<void> pumpSettings(WidgetTester tester) async {
    // 高一点的窗口：设置页五组一次全渲染，不用滚动断言。
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          // 书架为空：设置页只用到分类数，避免测试里打开数据库。
          shelfItemsProvider.overrideWith((ref) => Stream.value(const [])),
        ],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('设置页分成外观 / 资源 / 管理 / 数据 / 实验性功能 / 关于六组', (tester) async {
    await pumpSettings(tester);

    for (final section in ['外观', '资源', '管理', '数据', '实验性功能', '关于']) {
      expect(find.text(section), findsOneWidget, reason: '缺少「$section」分组');
    }

    // 外观：亮暗模式 + 主题色
    expect(find.text('显示模式'), findsOneWidget);
    expect(find.text('主题色'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-theme-mode')), findsOneWidget);

    // 资源：字体 / 背景 / 听书音频
    expect(find.text('字体'), findsOneWidget);
    expect(find.text('背景'), findsOneWidget);
    expect(find.text('听书音频'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-audio')), findsOneWidget);
    expect(find.text('离线词典'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-dictionary')), findsOneWidget);

    // 管理：我的阅读 / 笔记回顾 / 标签 / 分类 / 作者管理 / 重复书籍整理
    expect(find.text('我的阅读'), findsOneWidget);
    expect(find.text('笔记回顾'), findsOneWidget);
    expect(find.text('标签'), findsOneWidget);
    expect(find.text('分类'), findsOneWidget);
    expect(find.text('作者管理'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-authors')), findsOneWidget);
    expect(find.text('重复书籍整理'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings-duplicate-books')),
      findsOneWidget,
    );

    // 数据：同步 / 缓存 / 导出阅读数据
    expect(find.text('同步'), findsOneWidget);
    expect(find.text('缓存'), findsOneWidget);
    expect(find.text('导出阅读数据'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings-export-reading-data')),
      findsOneWidget,
    );

    // 实验性功能：微信读书
    expect(find.text('微信读书'), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-weread')), findsOneWidget);

    // 关于：关于 + 开源协议
    expect(find.text('关于 QYReader'), findsOneWidget);
    expect(find.text('开源协议'), findsOneWidget);
  });

  testWidgets('关于弹窗显示安装包版本', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'QYReader',
      packageName: 'com.qyreader.qy_reader',
      version: '3.16.1',
      buildNumber: '269',
      buildSignature: '',
    );
    await pumpSettings(tester);
    await tester.tap(find.text('关于 QYReader'));
    await tester.pumpAndSettle();
    expect(find.text('3.16.1+269'), findsOneWidget);
  });

  testWidgets('开源协议弹窗使用统一对话框', (tester) async {
    await pumpSettings(tester);
    await tester.tap(find.text('开源协议'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('已移除：阅读主题 / 书架设置 / 每日目标 / 临时文件 / 数据存储', (tester) async {
    await pumpSettings(tester);

    expect(find.text('阅读主题'), findsNothing);
    expect(find.text('书架设置'), findsNothing);
    expect(find.text('每日阅读目标'), findsNothing);
    expect(find.text('临时文件与图片'), findsNothing);
    expect(find.text('数据存储'), findsNothing);
  });

  testWidgets('显示模式可切换暗色、亮色并恢复跟随系统', (tester) async {
    await pumpSettings(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SettingsPage)),
    );

    expect(find.byKey(const ValueKey('settings-theme-mode')), findsOneWidget);
    for (final mode in [
      AppThemeMode.dark,
      AppThemeMode.light,
      AppThemeMode.system,
    ]) {
      await tester.tap(find.text(mode.label));
      await tester.pumpAndSettle();
      expect(container.read(appThemeModeControllerProvider), mode);
    }
  });

  testWidgets('搜索设置支持分组、忽略大小写、清空和无结果', (tester) async {
    await pumpSettings(tester);
    final input = find.byKey(const ValueKey('settings-search'));
    await tester.enterText(input, 'ai书架');
    await tester.pump();
    expect(find.text('AI 书架助手'), findsOneWidget);
    expect(find.text('字体'), findsNothing);
    await tester.enterText(input, '资源');
    await tester.pump();
    expect(find.text('字体'), findsOneWidget);
    await tester.enterText(input, '无效关键词');
    await tester.pump();
    expect(find.textContaining('没有匹配的设置'), findsOneWidget);
    await tester.tap(find.byTooltip('清空搜索'));
    await tester.pumpAndSettle();
    expect(find.text('显示模式'), findsOneWidget);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
  });
}

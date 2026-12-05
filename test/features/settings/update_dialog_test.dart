import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/settings/update_check.dart';

void main() {
  testWidgets('新清单显示四类更新、日期和网盘名称', (tester) async {
    final manifest = UpdateManifest.parse(
      jsonEncode({
        'versionName': '3.6.0',
        'versionCode': 243,
        'updateTime': 20261121,
        'notes': {
          'add': ['新增AI功能', '新增回顾功能'],
          'optimization': ['优化1'],
          'repair': ['修复1'],
          'other': ['其他1'],
        },
        'updateUrl': [
          {
            'drive': '百度',
            'apkUrl': 'https://pan.baidu.com/s/a',
            'password': '9f6k',
          },
          {
            'drive': '夸克',
            'apkUrl': 'https://pan.quark.cn/s/b',
            'password': 'T7ZR',
          },
        ],
      }),
    );
    expect(manifest.links.last.password, 'T7ZR');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UpdateDialog(update: manifest)),
      ),
    );
    expect(find.text('更新时间：2026-11-21'), findsOneWidget);
    for (final title in ['新增', '优化', '修复', '其他']) {
      final text = tester.widget<Text>(find.text(title));
      expect(text.style!.fontWeight, FontWeight.bold);
      expect(text.style!.decoration, TextDecoration.underline);
    }
    expect(find.text('• 新增AI功能'), findsOneWidget);
    expect(find.text('百度下载'), findsOneWidget);
    expect(find.text('夸克下载'), findsOneWidget);
  });
  testWidgets('Windows 更新弹窗隐藏 APK 并显示 Windows 链接', (tester) async {
    final manifest = UpdateManifest.parse(
      jsonEncode({
        'versionName': '3.16.2',
        'versionCode': 270,
        'updates': [
          {'apkUrl': 'https://example.com/app.apk'},
        ],
        'windowsUpdates': [
          {'url': 'https://example.com/windows.zip', 'drive': 'Windows'},
        ],
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UpdateDialog(update: manifest, windows: true)),
      ),
    );
    expect(find.text('Windows下载'), findsOneWidget);
    expect(find.text('下载 APK'), findsNothing);
  });

  testWidgets('没有 Windows 地址时给出提示', (tester) async {
    final manifest = UpdateManifest.parse(
      jsonEncode({
        'versionName': '3.16.2',
        'versionCode': 270,
        'updates': [
          {'apkUrl': 'https://example.com/app.apk'},
        ],
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UpdateDialog(update: manifest, windows: true)),
      ),
    );
    expect(find.text('暂无 Windows 下载入口'), findsOneWidget);
  });
}

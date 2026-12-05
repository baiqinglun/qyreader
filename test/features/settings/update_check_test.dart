import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/settings/update_check.dart';

void main() {
  test('解析版本和多个下载链接', () {
    final result = UpdateManifest.parse(
      jsonEncode({
        'versionName': '3.0.0',
        'versionCode': 225,
        'notes': '更新说明',
        'updates': [
          {'apkUrl': 'https://example.com/app.apk'},
          {'apkUrl': 'https://example.com/share', 'password': '49vg'},
        ],
      }),
    );
    expect(result.versionCode, 225);
    expect(result.notes, '更新说明');
    expect(result.links.first.isApk, isTrue);
    expect(result.links.last.password, '49vg');
  });
  test('notes 分类列表可解析，错误元素会被拒绝', () {
    final data = {
      'versionName': '3.16.0',
      'versionCode': 268,
      'notes': {
        'add': ['新增功能'],
        'repair': ['修复问题'],
      },
      'updates': [
        {'apkUrl': 'https://example.com/app.apk'},
      ],
    };
    final result = UpdateManifest.parse(jsonEncode(data));
    expect(result.updateNote!['add'], ['新增功能']);
    expect(result.updateNote!['repair'], ['修复问题']);
    expect(result.updateNote!['other'], isEmpty);
    data['notes'] = {
      'add': ['有效', 12],
    };
    expect(() => UpdateManifest.parse(jsonEncode(data)), throwsFormatException);
  });

  test('按平台筛选下载入口并兼容旧网盘链接', () {
    final result = UpdateManifest.parse(
      jsonEncode({
        'versionName': '3.16.2',
        'versionCode': 270,
        'updates': [
          {'apkUrl': 'https://example.com/app.apk'},
          {'apkUrl': 'https://example.com/share', 'drive': '网盘'},
        ],
        'windowsUpdates': [
          {'url': 'https://example.com/windows.zip', 'drive': 'Windows'},
          {'url': 'http://example.com/unsafe.zip'},
        ],
      }),
    );
    final android = result.linksForPlatform(windows: false);
    final windows = result.linksForPlatform(windows: true);
    expect(android.map((e) => e.url.path), ['/app.apk', '/share']);
    expect(windows.map((e) => e.url.path), ['/share', '/windows.zip']);
  });

  test('拒绝格式错误的更新分类', () {
    expect(
      () => UpdateManifest.parse(
        jsonEncode({
          'versionName': '3.6',
          'versionCode': 243,
          'updateNote': {
            'add': ['有效', 12],
          },
          'updateUrl': [
            {'apkUrl': 'https://example.com/a.apk'},
          ],
        }),
      ),
      throwsFormatException,
    );
  });

  test('拒绝错误版本和不安全链接', () {
    expect(
      () => UpdateManifest.parse('{"versionCode":23}'),
      throwsFormatException,
    );
    expect(
      () => UpdateManifest.parse(
        jsonEncode({
          'versionName': '3',
          'versionCode': 225,
          'updates': [
            {'apkUrl': 'http://example.com/a.apk'},
          ],
        }),
      ),
      throwsFormatException,
    );
  });
  test('清单请求成功与 404 错误', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      if (request.uri.path == '/missing') {
        request.response.statusCode = 404;
      } else {
        request.response.write(
          jsonEncode({
            'versionName': '3',
            'versionCode': 225,
            'apkUrl': 'https://example.com/a.apk',
          }),
        );
      }
      request.response.close();
    });
    addTearDown(() => server.close(force: true));
    final uri = Uri.parse('http://127.0.0.1:${server.port}');
    expect((await fetchUpdateManifest(url: uri)).versionCode, 225);
    await expectLater(
      fetchUpdateManifest(url: uri.replace(path: '/missing')),
      throwsA(isA<HttpException>()),
    );
  });
}

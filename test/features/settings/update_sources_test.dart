import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/settings/update_check.dart';

Map<String, dynamic> asset(String suffix, {int code = 303}) {
  final name = 'QYReader-v3.28.2-$code-20270102-$suffix';
  return {
    'name': name,
    'browser_download_url':
        'https://github.com/baiqinglun/qyreader/releases/download/v3.28.2/$name',
    'digest': 'sha256:${"a" * 64}',
    'state': 'uploaded',
  };
}

String release(List<Map<String, dynamic>> assets, {bool prerelease = false}) =>
    jsonEncode({
      'tag_name': 'v3.28.2',
      'draft': false,
      'prerelease': prerelease,
      'assets': assets,
      'body': '## 新增\n测试\n## 说明\n校验值',
    });

void main() {
  test('只接受 HTTPS 镜像，去重并保留原 OSS 和 Release', () {
    expect(
      updateSources(
        mirrors:
            'https://a.test/v, http://bad,https://u:p@a.test,https://a.test/v',
      ).map((u) => u.toString()),
      ['https://a.test/v', updateManifestUrl, releaseApiUrl],
    );
  });

  test('正式版按标签、构建号和平台匹配，跳过分架构附件', () {
    final m = UpdateManifest.parse(
      jsonEncode(
        releaseToManifest(
          release([
            asset('x86_64.apk'),
            asset('universal.apk'),
            asset('windows-x64.zip'),
          ]),
        ),
      ),
    );
    expect(m.versionCode, 303);
    expect(m.versionName, '3.28.2');
    expect(m.notes, '新增\n测试');
    expect(m.linksForPlatform(windows: false).single.sha256, 'a' * 64);
    expect(
      m.linksForPlatform(windows: true).single.url.path,
      endsWith('windows-x64.zip'),
    );
  });

  test('拒绝预发布、不同构建号、伪造链接或缺少校验值的 Release', () {
    for (final text in [
      release([asset('universal.apk')], prerelease: true),
      release([asset('universal.apk'), asset('windows-x64.zip', code: 304)]),
      release([
        asset('universal.apk')
          ..['browser_download_url'] = 'https://other.test/a.apk',
      ]),
      release([asset('universal.apk')..remove('digest')]),
    ]) {
      expect(() => releaseToManifest(text), throwsFormatException);
    }
  });

  test('摘要不匹配时拒绝安装，旧清单可缺省摘要', () async {
    final dir = await Directory.systemTemp.createTemp('qy-update-');
    addTearDown(() => dir.delete(recursive: true));
    final f = await File('${dir.path}/test.apk').writeAsString('abc');
    await verifyApkDigest(f, null);
    await verifyApkDigest(
      f,
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    await expectLater(verifyApkDigest(f, '0' * 64), throwsFormatException);
    expect(
      () => UpdateManifest.parse(
        '{"versionName":"3","versionCode":1,"apkUrl":"https://a.test/a.apk","sha256":"xyz"}',
      ),
      throwsFormatException,
    );
  });

  test('过期清单、坏 JSON 和 404 不遮住新源，同版优先主源，Windows 忽略 APK', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) {
      final path = req.uri.path;
      final response = req.response;
      if (path == '/404') {
        response.statusCode = 404;
      } else if (path == '/bad') {
        response.write('<html>');
      } else {
        response.write(
          jsonEncode({
            'versionName': '3',
            'versionCode': path == '/old' ? 269 : 303,
            'apkUrl': 'https://example.com$path${path == "/old" ? "" : ".apk"}',
          }),
        );
      }
      unawaited(response.close());
    });
    final sources = ['old', '404', 'bad', 'primary', 'second']
        .map((path) => Uri.parse('http://127.0.0.1:${server.port}/$path'))
        .toList();
    await expectLater(
      latestUpdate(
        windows: false,
        currentVersion: 300,
        sources: sources.take(3).toList(),
      ),
      throwsA(isA<HttpException>()),
    );
    final android = await latestUpdate(windows: false, sources: sources);
    expect(android.links.single.url.path, '/primary.apk');
    expect(
      (await latestUpdate(windows: true, sources: sources)).versionCode,
      269,
    );
    await expectLater(
      latestUpdate(windows: false, sources: sources.sublist(1, 3)),
      throwsA(isA<HttpException>()),
    );
  });

  test('响应一直不结束时触发单源总超时', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) => req.response.write('partial'));
    final uri = Uri.parse('http://127.0.0.1:${server.port}/');
    await expectLater(
      readUpdateSource(uri, timeout: const Duration(milliseconds: 100)),
      throwsA(isA<TimeoutException>()),
    );
  });
}

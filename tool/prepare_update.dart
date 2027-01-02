/// 从最新正式 Release 生成本地待发布清单。只读取公开数据，不写入任何远端。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:qy_reader/features/settings/update_manifest.dart';

Future<void> main() async {
  final data = releaseToManifest(
    await readUpdateSource(
      Uri.parse(releaseApiUrl),
      timeout: const Duration(seconds: 20),
    ),
  );
  final json = const JsonEncoder.withIndent('  ').convert(data);
  final release = UpdateManifest.parse(json);
  if (release.links.length != 2) {
    throw StateError('需要通用 APK 和 Windows x64 ZIP 两个正式附件');
  }
  for (final link in release.links) {
    final file = File('qyreader/${link.url.pathSegments.last}');
    final digest = await sha256.bind(file.openRead()).first;
    if (digest.toString() != link.sha256) {
      throw StateError('本地附件与 GitHub 不符：$file');
    }
    stdout.writeln('SHA-256 OK  ${file.path}');
  }
  final dir = Directory(
    'qyreader/staging/v${release.versionName}-${release.versionCode}',
  );
  await dir.create(recursive: true);
  final target = File('${dir.path}/qyreader_latest.json');
  if (await target.exists() && (await target.readAsString()).trim() != json) {
    throw StateError('待发布目录已有不同内容，请先核对：$target');
  }
  await target.writeAsString('$json\n');
  stdout.writeln('仅在本地生成：${target.path}');
}

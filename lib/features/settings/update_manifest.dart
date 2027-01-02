/// Android、Windows 与发布工具共用的更新清单。
library;

import 'dart:convert';
import 'dart:io';

const updateManifestUrl =
    'https://mtl-updates.oss-cn-beijing.aliyuncs.com/qyreader_latest.json';

class UpdateLink {
  const UpdateLink(
    this.url,
    this.password, {
    this.drive = '',
    this.windowsOnly = false,
    this.sha256,
  });
  final Uri url;
  final String password;
  final String drive;
  final bool windowsOnly;
  final String? sha256;
  bool get isApk => url.path.toLowerCase().endsWith('.apk');
}

class UpdateManifest {
  const UpdateManifest(
    this.versionName,
    this.versionCode,
    this.notes,
    this.links, {
    this.updateTime,
    this.updateNote,
  });
  final String versionName;
  final int versionCode;
  final String notes;
  final List<UpdateLink> links;
  final String? updateTime;
  final Map<String, List<String>>? updateNote;

  List<UpdateLink> linksForPlatform({required bool windows}) =>
      links.where((link) => windows ? !link.isApk : !link.windowsOnly).toList();

  factory UpdateManifest.parse(String body) {
    final json = jsonDecode(body);
    if (json is! Map<String, dynamic> ||
        json['versionName'] is! String ||
        (json['versionName'] as String).trim().isEmpty ||
        json['versionCode'] is! int ||
        (json['versionCode'] as int) <= 0 ||
        (json['notes'] != null &&
            json['notes'] is! String &&
            json['notes'] is! Map) ||
        (json['updates'] != null && json['updates'] is! List) ||
        (json['windowsUpdates'] != null && json['windowsUpdates'] is! List) ||
        (json['updateUrl'] != null && json['updateUrl'] is! List) ||
        (json['updateNote'] != null && json['updateNote'] is! Map) ||
        (json['updateTime'] != null &&
            json['updateTime'] is! int &&
            json['updateTime'] is! String)) {
      throw const FormatException('更新清单格式错误');
    }
    Map<String, List<String>>? updateNote;
    final structuredNotes = json['notes'] is Map
        ? json['notes']
        : json['updateNote'];
    if (structuredNotes case final Map raw) {
      updateNote = {};
      for (final key in ['add', 'optimization', 'repair', 'other']) {
        final value = raw[key];
        if (value != null &&
            (value is! List || value.any((item) => item is! String))) {
          throw const FormatException('更新内容格式错误');
        }
        updateNote[key] =
            (value as List?)
                ?.cast<String>()
                .where((item) => item.trim().isNotEmpty)
                .toList() ??
            [];
      }
    }
    final items = <dynamic>[
      if (json['apkUrl'] != null)
        {
          'apkUrl': json['apkUrl'],
          'password': json['password'],
          'sha256': json['sha256'],
        },
      ...?json['updates'] as List?,
      ...?json['updateUrl'] as List?,
    ];
    final links = <UpdateLink>[];
    final windowsItems = json['windowsUpdates'] as List? ?? [];
    for (final (item, windowsOnly) in [
      ...items.map((item) => (item, false)),
      ...windowsItems.map((item) => (item, true)),
    ]) {
      if (item is! Map) continue;
      final url = windowsOnly
          ? (item['url'] ?? item['apkUrl'])
          : item['apkUrl'];
      if (url is! String) continue;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        continue;
      }
      final hash = item['sha256'];
      if (hash != null &&
          (hash is! String || !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(hash))) {
        throw const FormatException('安装包校验值格式错误');
      }
      final password = item['password'];
      final drive = item['drive'];
      links.add(
        UpdateLink(
          uri,
          password is String ? password : '',
          drive: drive is String ? drive.trim() : '',
          windowsOnly: windowsOnly,
          sha256: (hash as String?)?.toLowerCase(),
        ),
      );
    }
    if (links.isEmpty) throw const FormatException('更新清单没有有效的 HTTPS 下载地址');
    return UpdateManifest(
      json['versionName'] as String,
      json['versionCode'] as int,
      json['notes'] is String ? json['notes'] as String : '',
      links,
      updateTime: json['updateTime']?.toString(),
      updateNote: updateNote,
    );
  }
}

const releaseApiUrl =
    'https://api.github.com/repos/baiqinglun/qyreader/releases/latest';
const _releaseBase =
    'https://github.com/baiqinglun/qyreader/releases/download/';

/// 只接受正式版的带构建号附件。不能从语义版本猜测 Android versionCode。
Map<String, dynamic> releaseToManifest(String body) {
  final release = jsonDecode(body);
  if (release is! Map ||
      release['draft'] != false ||
      release['prerelease'] != false ||
      release['assets'] is! List) {
    throw const FormatException('未找到正式发布的附件');
  }
  final tag = release['tag_name'];
  if (tag is! String || !RegExp(r'^v\d+\.\d+\.\d+$').hasMatch(tag)) {
    throw const FormatException('发布标签无效');
  }
  final file = RegExp(
    '^QYReader-${RegExp.escape(tag)}-'
    r'([1-9]\d*)-(\d{8})-(universal\.apk|windows-x64\.zip)$',
  );
  final android = <Map<String, String>>[];
  final windows = <Map<String, String>>[];
  int? code;
  String? date;
  for (final asset in release['assets'] as List) {
    if (asset is! Map || asset['state'] != 'uploaded') continue;
    final name = asset['name'];
    final match = name is String ? file.firstMatch(name) : null;
    if (match == null) continue;
    final url = '$_releaseBase$tag/$name';
    final digest = asset['digest'];
    if (asset['browser_download_url'] != url ||
        digest is! String ||
        !RegExp(r'^sha256:[\da-fA-F]{64}$').hasMatch(digest)) {
      continue;
    }
    code ??= int.parse(match[1]!);
    date ??= match[2]!;
    final apk = match[3] == 'universal.apk';
    final entries = apk ? android : windows;
    if (entries.isNotEmpty || code.toString() != match[1] || date != match[2]) {
      throw const FormatException('发布附件重复或版本不一致');
    }
    entries.add({
      'drive': apk ? 'GitHub 通用 APK' : 'GitHub Windows x64',
      (apk ? 'apkUrl' : 'url'): url,
      'sha256': digest.substring(7),
    });
  }
  if (code == null) throw const FormatException('未找到匹配的正式安装包');
  final notes = release['body'];
  return {
    'versionName': tag.substring(1),
    'versionCode': code,
    'updateTime': date,
    'notes': notes is String
        ? notes
              .split(RegExp(r'^## 说明', multiLine: true))
              .first
              .replaceAll('**', '')
              .replaceAll('## ', '')
              .trim()
        : '',
    'updates': android,
    'windowsUpdates': windows,
  };
}

List<Uri> updateSources({
  String mirrors = const String.fromEnvironment('QYREADER_UPDATE_URLS'),
}) => <Uri>{
  for (final text in mirrors.split(','))
    if (Uri.tryParse(text.trim()) case final Uri uri
        when uri.scheme == 'https' &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty)
      uri,
  Uri.parse(updateManifestUrl),
  Uri.parse(releaseApiUrl),
}.toList();

Future<String> readUpdateSource(
  Uri url, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final client = HttpClient()..userAgent = 'QYReader-update';
  Future<String> read() async {
    final request = await client.getUrl(url);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    final response = await request.close();
    if (response.statusCode != 200) {
      throw HttpException('更新清单请求失败（${response.statusCode}）');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
      if (bytes.length > 1024 * 1024) throw const FormatException('更新清单过大');
    }
    return utf8.decode(bytes);
  }

  try {
    // DNS、连接和下载共用一个期限，慢速分块也不能一直占用连接。
    return await read().timeout(timeout);
  } finally {
    client.close(force: true);
  }
}

Future<UpdateManifest> fetchUpdateManifest({Uri? url}) async {
  final source = url ?? Uri.parse(updateManifestUrl);
  final body = await readUpdateSource(source);
  return UpdateManifest.parse(
    source.toString() == releaseApiUrl
        ? jsonEncode(releaseToManifest(body))
        : body,
  );
}

/// 同时查询，避免旧镜像返回 200 就遮住已发布的新版本。同版按配置顺序优先。
Future<UpdateManifest> latestUpdate({
  required bool windows,
  List<Uri>? sources,
  int? currentVersion,
}) async {
  final results = await Future.wait(
    (sources ?? updateSources()).map((url) async {
      try {
        final item = await fetchUpdateManifest(url: url);
        return item.linksForPlatform(windows: windows).isEmpty ? null : item;
      } on Exception {
        return null;
      }
    }),
  );
  UpdateManifest? best;
  for (final item in results.whereType<UpdateManifest>()) {
    if (best == null || item.versionCode > best.versionCode) best = item;
  }
  // 其余来源失联且仅有旧清单时，不能断言用户已是最新版。
  if (best == null ||
      (currentVersion != null &&
          best.versionCode < currentVersion &&
          results.contains(null))) {
    throw const HttpException('暂时无法获取更新，请检查网络后重试。');
  }
  return best;
}

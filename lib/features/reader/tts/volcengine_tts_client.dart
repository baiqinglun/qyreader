/// 火山引擎（豆包语音）云端语音合成客户端。
///
/// 走火山引擎 TTS HTTP v1 非流式接口（`https://openspeech.bytedance.com/api/v1/tts`）：
/// - 鉴权：`Authorization: Bearer;<token>` + 请求体 `app: {appid, token, cluster}`；
/// - 响应：`code == 3000` 时 `data` 为 base64 编码音频（本客户端请求 `mp3`，
///   体积小、移动端播放与缓存更省流量）；
/// - 凭据（AppID / Access Token / Cluster）存 `flutter_secure_storage`，
///   不进明文 prefs。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:uuid/uuid.dart';

/// 火山引擎云端 TTS 的伪引擎 id（存进 `TtsSettings.engine`）。
const String kVolcengineTtsEngine = 'cloud.volcengine.tts';

/// 火山引擎语音合成 HTTP v1 接口地址。
const String kVolcengineTtsUrl = 'https://openspeech.bytedance.com/api/v1/tts';

/// 默认集群标识（豆包大模型 / 标准音色通用）。
const String kVolcengineDefaultCluster = 'volcano_tts';

/// secure storage key：AppID / Access Token / Cluster。
const String kVolcengineAppIdSecureKey = 'tts.volcengine.appId';
const String kVolcengineTokenSecureKey = 'tts.volcengine.token';
const String kVolcengineClusterSecureKey = 'tts.volcengine.cluster';

/// 当前设置是否选中了火山引擎。
bool isVolcengineEngine(String? engine) => engine == kVolcengineTtsEngine;

/// 火山引擎请求/响应异常（消息可直接展示）。
class VolcengineTtsException implements Exception {
  /// 构造。
  const VolcengineTtsException(this.message);

  /// 用户可读原因。
  final String message;

  @override
  String toString() => message;
}

/// 火山引擎凭据配置。
class VolcengineTtsConfig {
  /// 构造。
  const VolcengineTtsConfig({
    required this.appId,
    required this.token,
    this.cluster = kVolcengineDefaultCluster,
  });

  final String appId;
  final String token;
  final String cluster;

  @override
  bool operator ==(Object other) =>
      other is VolcengineTtsConfig &&
      other.appId == appId &&
      other.token == token &&
      other.cluster == cluster;

  @override
  int get hashCode => Object.hash(appId, token, cluster);
}

/// 火山引擎凭据存储（flutter_secure_storage）。
class VolcengineTtsCredentials {
  /// 构造。[secure] 供测试注入。
  VolcengineTtsCredentials({FlutterSecureStorage? secure})
    : _secure = secure ?? const FlutterSecureStorage();

  final FlutterSecureStorage _secure;

  /// 读取完整凭据（AppID 或 Token 缺失时返回 null）。
  Future<VolcengineTtsConfig?> read() async {
    try {
      final appId = await _secure.read(key: kVolcengineAppIdSecureKey);
      final token = await _secure.read(key: kVolcengineTokenSecureKey);
      if (appId == null ||
          appId.isEmpty ||
          token == null ||
          token.isEmpty) {
        return null;
      }
      final cluster = await _secure.read(key: kVolcengineClusterSecureKey);
      return VolcengineTtsConfig(
        appId: appId,
        token: token,
        cluster: (cluster == null || cluster.isEmpty)
            ? kVolcengineDefaultCluster
            : cluster,
      );
    } catch (_) {
      return null;
    }
  }

  /// 保存凭据。
  Future<void> save(VolcengineTtsConfig config) async {
    await _secure.write(key: kVolcengineAppIdSecureKey, value: config.appId);
    await _secure.write(key: kVolcengineTokenSecureKey, value: config.token);
    final cluster = config.cluster.trim().isEmpty
        ? kVolcengineDefaultCluster
        : config.cluster.trim();
    await _secure.write(key: kVolcengineClusterSecureKey, value: cluster);
  }

  /// 清除凭据。
  Future<void> clear() async {
    try {
      await _secure.delete(key: kVolcengineAppIdSecureKey);
      await _secure.delete(key: kVolcengineTokenSecureKey);
      await _secure.delete(key: kVolcengineClusterSecureKey);
    } catch (_) {}
  }
}

/// 发送 POST 并解析 JSON 响应（测试可注入替身）。
typedef VolcenginePostFn =
    Future<Map<String, dynamic>> Function(
      Uri url,
      Map<String, String> headers,
      Map<String, dynamic> body,
    );

/// 火山引擎语音合成客户端：一句话 → 一段 MP3 字节。
class VolcengineTtsClient {
  /// 构造。[post] 与 [reqIdGenerator] 供测试注入。
  VolcengineTtsClient({
    required this.config,
    this.endpoint = kVolcengineTtsUrl,
    VolcenginePostFn? post,
    String Function()? reqIdGenerator,
  }) : _post = post ?? _postJson,
       _reqIdGenerator = reqIdGenerator ?? const Uuid().v4;

  final VolcengineTtsConfig config;
  final String endpoint;
  final VolcenginePostFn _post;
  final String Function() _reqIdGenerator;

  /// 合成 [text]（应为单句/短段），返回 MP3 字节。
  ///
  /// 倍速同样不在合成侧固定，由播放器变速即时实现，保证句级缓存可复用。
  Future<Uint8List> synthesize(String text, {required String voice}) async {
    final Uri url;
    try {
      url = Uri.parse(endpoint);
    } catch (e) {
      throw VolcengineTtsException('服务地址无效：$e');
    }
    final Map<String, dynamic> map;
    try {
      map = await _post(
        url,
        <String, String>{
          'Authorization': 'Bearer;${config.token}',
          'Content-Type': 'application/json',
        },
        <String, dynamic>{
          'app': <String, dynamic>{
            'appid': config.appId,
            'token': config.token,
            'cluster': config.cluster,
          },
          'user': const <String, dynamic>{'uid': 'qy_reader'},
          'audio': <String, dynamic>{
            'voice_type': voice,
            'encoding': 'mp3',
            'speed_ratio': 1.0,
            'volume_ratio': 1.0,
            'pitch_ratio': 1.0,
          },
          'request': <String, dynamic>{
            'reqid': _reqIdGenerator(),
            'text': text,
            'text_type': 'plain',
            'operation': 'query',
          },
        },
      );
    } on VolcengineTtsException {
      rethrow;
    } catch (e) {
      throw VolcengineTtsException('网络请求失败：$e');
    }
    return extractVolcengineAudio(map);
  }

  /// 从火山引擎 TTS 响应里解出音频（`code == 3000` 时 `data` 为 base64）。
  static Uint8List extractVolcengineAudio(Map<String, dynamic> map) {
    final code = map['code'];
    if (code is int && code != 3000 && code != 0) {
      final msg = map['message'];
      throw VolcengineTtsException(
        msg is String && msg.isNotEmpty ? '$msg（$code）' : '合成失败（错误码 $code）',
      );
    }
    final data = map['data'];
    if (data is! String || data.isEmpty) {
      final msg = map['message'];
      if (msg is String && msg.isNotEmpty) {
        throw VolcengineTtsException(msg);
      }
      throw const VolcengineTtsException('响应音频数据为空');
    }
    try {
      return base64Decode(data);
    } catch (_) {
      throw const VolcengineTtsException('音频数据解码失败');
    }
  }

  /// 从错误响应里提取可读信息。
  static String describeErrorBody(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        if (decoded['message'] is String &&
            (decoded['message'] as String).isNotEmpty) {
          return decoded['message'] as String;
        }
        final error = decoded['error'];
        if (error is Map && error['message'] is String) {
          return error['message'] as String;
        }
      }
    } catch (_) {}
    final trimmed = raw.trim();
    return trimmed.isEmpty
        ? '（无响应体）'
        : trimmed.substring(0, trimmed.length.clamp(0, 200));
  }

  /// 复用长连接池，避免每句重新走 TCP/TLS 握手。
  static final HttpClient _sharedHttp = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 30);

  /// 默认传输：dart:io HttpClient（不加 http 依赖）。
  static Future<Map<String, dynamic>> _postJson(
    Uri url,
    Map<String, String> headers,
    Map<String, dynamic> body,
  ) async {
    final client = _sharedHttp;
    try {
      final request = await client
          .postUrl(url)
          .timeout(const Duration(seconds: 20));
      headers.forEach(request.headers.set);
      request.add(utf8.encode(jsonEncode(body)));
      final response = await request.close().timeout(
        const Duration(seconds: 90),
      );
      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode != HttpStatus.ok) {
        throw VolcengineTtsException(
          'HTTP ${response.statusCode}：${describeErrorBody(text)}',
        );
      }
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw const VolcengineTtsException('响应不是 JSON 对象');
      }
      return decoded;
    } on VolcengineTtsException {
      rethrow;
    } on TimeoutException {
      throw const VolcengineTtsException('请求超时，请检查网络后重试');
    }
  }
}

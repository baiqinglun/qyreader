/// 兼容 Chat Completions 的模型服务接口。
library;

import 'dart:convert';
import 'dart:io';

/// 模型服务客户端。
class AiModelClient {
  AiModelClient({required this.baseUrl, required this.apiKey});

  final String baseUrl;
  final String apiKey;

  Uri _endpoint(String path) {
    final base = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse('$base/$path');
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('请输入有效的 HTTPS 服务地址');
    }
    if (apiKey.trim().isEmpty) throw const FormatException('请填写 API 密钥');
    return uri;
  }

  Future<dynamic> _request(String path, {Map<String, Object>? body}) async {
    final uri = _endpoint(path);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request =
          await (body == null ? client.getUrl(uri) : client.postUrl(uri))
              .timeout(const Duration(seconds: 20));
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${apiKey.trim()}',
      );
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(
        const Duration(seconds: 45),
      );
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 45));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('服务返回 HTTP ${response.statusCode}');
      }
      return jsonDecode(text);
    } finally {
      client.close(force: true);
    }
  }

  /// 获取服务提供的模型 ID。
  Future<List<String>> fetchModels() async {
    final result = await _request('models');
    if (result is! Map || result['data'] is! List) {
      throw const FormatException('模型列表格式不正确');
    }
    final ids = <String>{};
    for (final entry in result['data'] as List) {
      if (entry is Map &&
          entry['id'] is String &&
          (entry['id'] as String).trim().isNotEmpty) {
        ids.add((entry['id'] as String).trim());
      }
    }
    return ids.toList()..sort();
  }

  /// 发送一条简短消息，验证所选模型可用。
  Future<void> testConnection(String model) async {
    if (model.trim().isEmpty) throw const FormatException('请填写模型名称');
    final result = await _request(
      'chat/completions',
      body: {
        'model': model.trim(),
        'messages': [
          {'role': 'user', 'content': '你好'},
        ],
        'max_tokens': 16,
      },
    );
    if (result is! Map ||
        result['choices'] is! List ||
        (result['choices'] as List).isEmpty) {
      throw const FormatException('服务未返回有效回复');
    }
  }

  /// 发送多轮对话消息，返回助手纯文本回复。
  Future<String> chat(
    String model,
    List<Map<String, String>> messages,
  ) async {
    if (model.trim().isEmpty) throw const FormatException('请填写模型名称');
    final result = await _request(
      'chat/completions',
      body: {'model': model.trim(), 'messages': messages},
    );
    if (result is! Map ||
        result['choices'] is! List ||
        (result['choices'] as List).isEmpty) {
      throw const FormatException('服务未返回有效回复');
    }
    final first = (result['choices'] as List).first;
    final message = first is Map ? first['message'] : null;
    final content = message is Map ? message['content'] : null;
    if (content is! String || content.trim().isEmpty) {
      throw const FormatException('服务未返回有效回复');
    }
    return content.trim();
  }
}

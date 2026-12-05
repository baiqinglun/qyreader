import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/settings/ai/ai_model_client.dart';

void main() {
  test('拒绝不安全服务地址和空密钥', () async {
    await expectLater(
      AiModelClient(
        baseUrl: 'http://example.com/v1',
        apiKey: 'key',
      ).fetchModels(),
      throwsFormatException,
    );
    await expectLater(
      AiModelClient(
        baseUrl: 'https://example.com/v1',
        apiKey: '',
      ).fetchModels(),
      throwsFormatException,
    );
  });
  test('测试连接需要模型名称', () async {
    await expectLater(
      AiModelClient(
        baseUrl: 'https://example.com/v1',
        apiKey: 'key',
      ).testConnection(' '),
      throwsFormatException,
    );
  });
}

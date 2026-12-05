import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:qy_reader/features/reader/tts/volcengine_tts_client.dart';

void main() {
  test('VolcengineTtsClient 请求头/体格式正确且能解出 base64 音频', () async {
    Uri? capturedUrl;
    Map<String, String>? capturedHeaders;
    Map<String, dynamic>? capturedBody;

    final expectedBytes = Uint8List.fromList(<int>[0x49, 0x44, 0x33, 1, 2, 3]);
    final client = VolcengineTtsClient(
      config: const VolcengineTtsConfig(
        appId: 'app-123',
        token: 'tok-456',
        cluster: 'volcano_tts',
      ),
      reqIdGenerator: () => 'req-1',
      post: (url, headers, body) async {
        capturedUrl = url;
        capturedHeaders = headers;
        capturedBody = body;
        return <String, dynamic>{
          'reqid': 'req-1',
          'code': 3000,
          'message': 'Success',
          'data': base64Encode(expectedBytes),
        };
      },
    );

    final bytes = await client.synthesize(
      '你好世界',
      voice: 'zh_female_qingxinnvsheng_mars_bigtts',
    );
    expect(bytes, expectedBytes);
    expect(capturedUrl.toString(), kVolcengineTtsUrl);
    expect(capturedHeaders?['Authorization'], 'Bearer;tok-456');
    expect(capturedBody?['app'], <String, dynamic>{
      'appid': 'app-123',
      'token': 'tok-456',
      'cluster': 'volcano_tts',
    });
    expect(capturedBody?['audio'], <String, dynamic>{
      'voice_type': 'zh_female_qingxinnvsheng_mars_bigtts',
      'encoding': 'mp3',
      'speed_ratio': 1.0,
      'volume_ratio': 1.0,
      'pitch_ratio': 1.0,
    });
    expect(capturedBody?['request'], <String, dynamic>{
      'reqid': 'req-1',
      'text': '你好世界',
      'text_type': 'plain',
      'operation': 'query',
    });
  });

  test('VolcengineTtsClient 服务端返回非 3000 错误码时抛出可读异常', () async {
    final client = VolcengineTtsClient(
      config: const VolcengineTtsConfig(appId: 'a', token: 't'),
      post: (_, __, ___) async => <String, dynamic>{
        'code': 3001,
        'message': 'invalid token',
      },
    );

    await expectLater(
      () => client.synthesize('测试', voice: 'BV001_streaming'),
      throwsA(
        isA<VolcengineTtsException>().having(
          (e) => e.message,
          'message',
          'invalid token（3001）',
        ),
      ),
    );
  });
}

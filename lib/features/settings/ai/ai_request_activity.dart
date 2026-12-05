import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 同时有书架整理和阅读选区提问时，共用一个 Android 前台服务。
class AiRequestActivity {
  static const _channel = MethodChannel('qyreader/ai_activity');
  static int _active = 0;
  static Future<void>? _starting;

  static Future<T> run<T>(Future<T> Function() request) async {
    if (!Platform.isAndroid) return request();
    if (_active++ == 0) _starting = _setActive(true);
    try {
      await _starting;
      return await request();
    } finally {
      if (--_active == 0) {
        _starting = null;
        await _setActive(false);
      }
    }
  }

  static Future<void> _setActive(bool active) async {
    try {
      await _channel.invokeMethod<void>(active ? 'start' : 'stop');
    } on PlatformException catch (error) {
      debugPrint('AI 后台服务：${error.code}');
    } on MissingPluginException {
      // 未注册原生服务的宿主仍可在前台发起请求。
    }
  }
}

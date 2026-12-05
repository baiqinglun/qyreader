/// 听书后台保活（Android）：朗读期间挂前台服务 + 局部唤醒锁。
///
/// 通道 `qyreader/tts_playback`（原生实现在 `TtsPlaybackService.kt`）：
/// - Dart → 原生：`sync {playing, title}` 起 / 更新前台服务与通知；`stop` 撤服务。
/// - 原生 → Dart：`action`（`toggle` / `stop`），通知栏的「暂停 / 继续」「停止」。
///
/// 没有保活时，熄屏 / 切后台后进程会被系统降级成可冻结的缓存进程：当前句
/// 读完，完成回调回到 Dart 时进程已被冻住，下一句永远发不出去——听书就
/// 「断开」了。前台服务让进程保持前台服务优先级，唤醒锁保证句间空窗里 CPU
/// 不休眠。
///
/// 其它平台与测试环境没有原生实现：通道调用失败按「没有保活」处理，听书照常。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// 听书保活通道。
class TtsKeepAlive {
  TtsKeepAlive._();

  static const MethodChannel _channel = MethodChannel('qyreader/tts_playback');

  static void Function(String action)? _onAction;

  /// 注册通知栏动作回调（`toggle` / `stop`）；控制器创建时调一次。
  static void bind(void Function(String action) onAction) {
    _onAction = onAction;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'action') return;
      final action = call.arguments;
      _onAction?.call(action is String ? action : '');
    });
  }

  /// 同步当前状态：[active] 为 false 时撤服务，否则起 / 更新前台服务。
  ///
  /// [playing] 为 false（暂停）时服务保留、通知改成「朗读已暂停」，唤醒锁
  /// 释放；[title] 是通知里显示的书名。
  static Future<void> sync({
    required bool active,
    required bool playing,
    required String title,
  }) async {
    // 只有 Android 有原生实现；先判平台，免得白跑一次会失败的通道调用
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>(
        active ? 'sync' : 'stop',
        <String, Object?>{'playing': playing, 'title': title},
      );
    } catch (_) {
      // 系统不允许起前台服务 / 原生缺实现：退回「没有保活」，听书照常
    }
  }
}

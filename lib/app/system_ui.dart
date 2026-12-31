/// 系统栏（状态栏 / 导航栏）模式协调器。
///
/// 统一管理阅读器沉浸式与非阅读页面常规系统栏之间的切换：
/// 1. 维护沉浸式持有者集合，避免快速进退或退场动画（900ms）重叠时，
///    旧阅读器 `dispose()` 误把新阅读器的沉浸模式冲掉，或漏恢复。
/// 2. 退出沉浸式时先调用 `SystemUiMode.manual(SystemUiOverlay.values)` 清除
///    Android 的 `FULLSCREEN` / `IMMERSIVE_STICKY` 标志（兼容 API < 29：
///    Flutter 在 API < 29 上会忽略 `SystemUiMode.edgeToEdge`），再切回
///    `edgeToEdge`，并同步下发透明状态栏与当前主题匹配的图标前景色。
/// 3. 对同一持有者重复释放幂等，支持顶栏返回、系统返回、侧滑返回、
///    异常退出（dispose）与跳转全屏子页等多路径同时调用。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 应用级系统栏状态协调器。
class AppSystemUi {
  AppSystemUi._();

  /// 当前请求沉浸式隐藏系统栏的页面令牌。
  static final Set<Object> _immersiveOwners = <Object>{};

  /// 最近一次已知的应用亮暗模式，供无 `BuildContext` 的 `dispose()` 使用。
  static Brightness _lastAppBrightness = Brightness.light;

  /// 记录应用当前亮暗模式。
  static void updateAppBrightness(Brightness brightness) {
    _lastAppBrightness = brightness;
  }

  /// 当前是否仍有页面处于沉浸式模式。
  static bool get isImmersive => _immersiveOwners.isNotEmpty;

  /// 生成与页面亮度一致的非阅读页面系统栏样式（同时包含状态栏与导航栏）。
  static SystemUiOverlayStyle normalOverlayStyle(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final iconBrightness = dark ? Brightness.light : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarBrightness: brightness,
      statusBarIconBrightness: iconBrightness,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
      systemNavigationBarIconBrightness: iconBrightness,
    );
  }

  /// 进入沉浸式模式（阅读页）。对同一持有者重复调用幂等。
  static void enterImmersive(Object owner) {
    _immersiveOwners.add(owner);
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
  }

  /// 释放沉浸式持有并在无其他持有者时恢复常规系统栏。
  static void exitImmersive(Object owner, {Brightness? brightness}) {
    final removed = _immersiveOwners.remove(owner);
    if (!removed || _immersiveOwners.isNotEmpty) return;
    restoreNormal(brightness: brightness);
  }

  /// 显式恢复常规系统栏（顶部状态栏、底部导航栏及图标亮度）。
  static void restoreNormal({Brightness? brightness}) {
    final targetBrightness = brightness ?? _lastAppBrightness;
    if (brightness != null) {
      _lastAppBrightness = brightness;
    }
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        SystemUiMode.manual,
        overlays: SystemUiOverlay.values,
      ),
    );
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    SystemChrome.setSystemUIOverlayStyle(normalOverlayStyle(targetBrightness));
  }

  /// 仅用于测试重置内部状态。
  @visibleForTesting
  static void resetForTest() {
    _immersiveOwners.clear();
    _lastAppBrightness = Brightness.light;
  }
}

/// 阅读显示舒适度偏好：日/夜独立亮度、护眼暖光滤镜、上次使用的日/夜主题。
///
/// 独立于 [ReadingSettings]（不参与主题快照覆盖），持久化到 shared_preferences。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 阅读亮度与护眼上限（遮罩透明度，0 = 最亮无遮罩）。
const double kMaxReaderDim = 0.65;

/// 护眼暖光滤镜最大透明度。
const double kMaxEyecareWarmth = 0.30;

/// 阅读显示舒适度状态。
@immutable
class ReaderDisplayPrefs {
  const ReaderDisplayPrefs({
    this.dayDim = 0.0,
    this.nightDim = 0.12,
    this.eyecare = false,
    this.eyecareWarmth = 0.12,
    this.nightImageDim = true,
    this.tocPinned = false,
    this.lastLightThemeId = 'builtin:paper',
    this.lastDarkThemeId = 'builtin:night',
  });

  /// 日间模式遮罩亮度（0..[kMaxReaderDim]）。
  final double dayDim;

  /// 夜间模式独立遮罩亮度（0..[kMaxReaderDim]）。
  final double nightDim;

  /// 护眼暖光滤镜开关。
  final bool eyecare;

  /// 护眼暖光强度（0..[kMaxEyecareWarmth]）。
  final double eyecareWarmth;

  /// 夜间/暗色主题下柔和压暗插图（默认开启）。
  final bool nightImageDim;

  /// 宽屏（≥ 900px）是否将目录固定为左侧常驻栏。
  final bool tocPinned;

  /// 上次使用的亮色主题 id（用于一键日夜切回）。
  final String lastLightThemeId;

  /// 上次使用的暗色主题 id（用于一键日夜切回）。
  final String lastDarkThemeId;

  /// 当前主题对应的遮罩透明度。
  double dimFor({required bool isDark}) => isDark ? nightDim : dayDim;

  /// 当前主题对应的显示亮度（0..1，1 = 最亮）。
  double brightnessFor({required bool isDark}) =>
      (1 - dimFor(isDark: isDark) / kMaxReaderDim).clamp(0.0, 1.0);

  ReaderDisplayPrefs copyWith({
    double? dayDim,
    double? nightDim,
    bool? eyecare,
    double? eyecareWarmth,
    bool? nightImageDim,
    bool? tocPinned,
    String? lastLightThemeId,
    String? lastDarkThemeId,
  }) => ReaderDisplayPrefs(
    dayDim: (dayDim ?? this.dayDim).clamp(0.0, kMaxReaderDim),
    nightDim: (nightDim ?? this.nightDim).clamp(0.0, kMaxReaderDim),
    eyecare: eyecare ?? this.eyecare,
    eyecareWarmth: (eyecareWarmth ?? this.eyecareWarmth).clamp(
      0.0,
      kMaxEyecareWarmth,
    ),
    nightImageDim: nightImageDim ?? this.nightImageDim,
    tocPinned: tocPinned ?? this.tocPinned,
    lastLightThemeId: lastLightThemeId ?? this.lastLightThemeId,
    lastDarkThemeId: lastDarkThemeId ?? this.lastDarkThemeId,
  );
}

/// 读写 shared_preferences 的显示舒适度控制器。
class ReaderDisplayPrefsController extends StateNotifier<ReaderDisplayPrefs> {
  ReaderDisplayPrefsController() : super(const ReaderDisplayPrefs()) {
    unawaited(_restore());
  }

  static const _kDayDim = 'reader.display.dayDim';
  static const _kNightDim = 'reader.display.nightDim';
  static const _kEyecare = 'reader.display.eyecare';
  static const _kEyecareWarmth = 'reader.display.eyecareWarmth';
  static const _kNightImageDim = 'reader.display.nightImageDim';
  static const _kTocPinned = 'reader.display.tocPinned';
  static const _kLastLight = 'reader.display.lastLightThemeId';
  static const _kLastDark = 'reader.display.lastDarkThemeId';

  bool _restored = false;

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_restored) return;
      _restored = true;
      state = ReaderDisplayPrefs(
        dayDim: (prefs.getDouble(_kDayDim) ?? 0.0).clamp(0.0, kMaxReaderDim),
        nightDim: (prefs.getDouble(_kNightDim) ?? 0.12).clamp(
          0.0,
          kMaxReaderDim,
        ),
        eyecare: prefs.getBool(_kEyecare) ?? false,
        eyecareWarmth: (prefs.getDouble(_kEyecareWarmth) ?? 0.12).clamp(
          0.0,
          kMaxEyecareWarmth,
        ),
        nightImageDim: prefs.getBool(_kNightImageDim) ?? true,
        tocPinned: prefs.getBool(_kTocPinned) ?? false,
        lastLightThemeId: prefs.getString(_kLastLight) ?? 'builtin:paper',
        lastDarkThemeId: prefs.getString(_kLastDark) ?? 'builtin:night',
      );
    } catch (_) {
      // 忽略异常，保留默认值。
    }
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kDayDim, state.dayDim);
    await prefs.setDouble(_kNightDim, state.nightDim);
    await prefs.setBool(_kEyecare, state.eyecare);
    await prefs.setDouble(_kEyecareWarmth, state.eyecareWarmth);
    await prefs.setBool(_kNightImageDim, state.nightImageDim);
    await prefs.setBool(_kTocPinned, state.tocPinned);
    await prefs.setString(_kLastLight, state.lastLightThemeId);
    await prefs.setString(_kLastDark, state.lastDarkThemeId);
  }

  /// 更新当前日/夜模式的亮度遮罩（0..[kMaxReaderDim]）。
  void setDim(double dim, {required bool isDark, bool persist = true}) {
    final clamped = dim.clamp(0.0, kMaxReaderDim);
    final next = isDark
        ? state.copyWith(nightDim: clamped)
        : state.copyWith(dayDim: clamped);
    if (next == state && !persist) return;
    state = next;
    if (persist) unawaited(_persist());
  }

  /// 开关护眼模式。
  void setEyecare(bool enabled) {
    if (state.eyecare == enabled) return;
    state = state.copyWith(eyecare: enabled);
    unawaited(_persist());
  }

  /// 开关夜间图片压暗。
  void setNightImageDim(bool enabled) {
    if (state.nightImageDim == enabled) return;
    state = state.copyWith(nightImageDim: enabled);
    unawaited(_persist());
  }

  /// 开关宽屏左侧目录常驻固定。
  void setTocPinned(bool pinned) {
    if (state.tocPinned == pinned) return;
    state = state.copyWith(tocPinned: pinned);
    unawaited(_persist());
  }

  /// 调整护眼暖光强度（0..[kMaxEyecareWarmth]）。
  void setEyecareWarmth(double warmth, {bool persist = true}) {
    final clamped = warmth.clamp(0.0, kMaxEyecareWarmth);
    state = state.copyWith(eyecareWarmth: clamped);
    if (persist) unawaited(_persist());
  }

  /// 记录最近一次手动或切换使用的主题 id（按明暗分槽）。
  void rememberTheme({required String id, required bool isDark}) {
    final next = isDark
        ? state.copyWith(lastDarkThemeId: id)
        : state.copyWith(lastLightThemeId: id);
    if (next.lastDarkThemeId == state.lastDarkThemeId &&
        next.lastLightThemeId == state.lastLightThemeId) {
      return;
    }
    state = next;
    unawaited(_persist());
  }
}

/// 阅读显示舒适度 provider。
final readerDisplayPrefsProvider =
    StateNotifierProvider<ReaderDisplayPrefsController, ReaderDisplayPrefs>(
      (ref) => ReaderDisplayPrefsController(),
    );

/// 应用亮/暗主题。Material 3，跟随用户选择的主题色。
library;

import 'package:flutter/material.dart';

import 'motion.dart';

/// 主题工厂。
class AppTheme {
  AppTheme._();

  /// 默认主色：亮蓝。
  static const Color defaultSeed = Color(0xFF1E7BFF);

  /// 亮色页面底色：带一点紫的浅灰，白卡片浮在上面。
  static const Color lightBackground = Color(0xFFF3F4F9);

  /// 亮色主题。
  static ThemeData light([Color seed = defaultSeed]) =>
      _base(Brightness.light, seed);

  /// 暗色主题。
  static ThemeData dark([Color seed = defaultSeed]) =>
      _base(Brightness.dark, seed);

  static ThemeData _base(Brightness brightness, Color seed) {
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );
    final panel = dark ? scheme.surfaceContainerLow : Colors.white;
    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
    );
    final popupShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
    );
    return ThemeData(
      cardColor: panel,
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: 0.55),
        thickness: 1,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(shape: buttonShape),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(shape: buttonShape),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: panel,
        shape: popupShape,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: PopupMenuThemeData(
        shape: buttonShape,
        color: panel,
        elevation: 4,
        shadowColor: scheme.shadow.withValues(alpha: 0.24),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: panel,
        modalBackgroundColor: panel,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        dragHandleColor: scheme.outlineVariant,
      ),
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: dark ? scheme.surface : lightBackground,
      // 参考稿的顶栏和页面同底色、无阴影，靠留白分组。
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
      ),
      // Android 不用 Predictive/Zoom 转场：两者动画期间用 SnapshotWidget 把整页
      // 快照成图片绘制，而平台视图（WebView）内容无法被快照捕获——快照挂起时
      // PlatformViewLayer 不进合成树，WebView 视图不创建、页面只剩背景色（实测
      // Android 17 模拟器整页空白）。这里用纯 Fade/Slide 转场（无快照），
      // 缓动统一走「慢快慢」贝塞尔 [kSmoothCurve]。
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: SmoothPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.windows: SmoothPageTransitionsBuilder(),
        },
      ),
      cardTheme: CardThemeData(elevation: 0, color: panel, shape: popupShape),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: buttonShape,
        elevation: 2,
      ),
    );
  }
}

/// 页面转场：淡入 + 2% 上移，缓动统一用「慢快慢」贝塞尔。
///
/// 不用 `SnapshotWidget` 类转场（会让平台视图整页空白，原因见上面的注释）。
class SmoothPageTransitionsBuilder extends PageTransitionsBuilder {
  const SmoothPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: kSmoothCurve,
      reverseCurve: kSmoothCurve,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.02),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}

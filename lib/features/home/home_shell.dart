/// 应用主框架：底部四个 Tab（首页 / 书架 / 统计 / 设置）。
///
/// 用 `IndexedStack` 而不是按路由重建：切 Tab 时书架滚动位置、统计的周期
/// 选择都能保留，不会每次回来都跳回顶部。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/open_with.dart';
import '../../app/providers.dart';
import '../../app/router.dart' show kShelfPath, readerPath, pageRouteObserver;
import '../../app/system_ui.dart';
import 'home_page.dart';
import 'home_tabs.dart';
import 'widgets/floating_nav_bar.dart';
import 'widgets/global_tts_bar.dart';
import '../reader/reader_active_marker.dart';
import '../shelf/auto_sync.dart';
import '../shelf/shelf_controller.dart';
import '../shelf/shelf_page.dart';
import '../settings/settings_page.dart';
import '../settings/update_check.dart';
import '../stats/stats_page.dart';

/// 主框架。
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({this.initialTab = HomeTab.home, super.key});

  /// 起始 Tab（深链 /stats 直接进统计）。
  final HomeTab initialTab;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> with RouteAware {
  late int _index = widget.initialTab.index;
  StreamSubscription<String>? _openSub;

  /// 从盖住主框架的路由（阅读器 / 书籍详情等）回到最上层的次数：
  /// 作为 key 让首页 / 统计页重建并重拉数据（每次显示就刷新）。
  int _shownTick = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AppSystemUi.updateAppBrightness(Theme.of(context).brightness);
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic>) pageRouteObserver.subscribe(this, route);
  }

  @override
  void didPopNext() {
    setState(() => _shownTick++);
    if (!AppSystemUi.isImmersive) {
      AppSystemUi.restoreNormal(brightness: Theme.of(context).brightness);
    }
  }

  @override
  void initState() {
    super.initState();
    // 从文件管理器「打开方式」进来的文件：导入并直接打开
    _openSub = OpenWithService.files.listen(_onOpenFile);
    // 自动同步：按「同步设置 → 自动同步」的间隔定时跑（keepAlive 单例，
    // 这里 read 一次把控制器启动起来）
    ref.read(autoSyncProvider);
    final queued = OpenWithService.drainQueue();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(checkForAppUpdate(context, automatic: true));
      if (queued.isNotEmpty) {
        for (final path in queued) {
          _onOpenFile(path);
        }
        return;
      }
      // 冷启动（进程在后台被杀后回来）：之前在读的书直接回到阅读页，
      // 不让用户重新从书架点一遍。主动退出过阅读器时标记已清除，不会
      // 误恢复。
      _maybeResumeReading();
    });
  }

  /// 上次退出时阅读器还开着 → 冷启动直接回到那本书。
  Future<void> _maybeResumeReading() async {
    final bookId = await activeReaderBook();
    if (bookId == null || bookId.isEmpty || !mounted) return;
    try {
      final repo = await ref.read(bookRepositoryProvider.future);
      final book = await repo.getById(bookId);
      if (!mounted) return;
      if (book == null) {
        // 书已删除：清掉失效标记。
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('reader.activeBook');
        return;
      }
      // 桌面组件 / 深链 / 打开方式可能已经导航到别的页面：不要再把上次
      // 阅读的书叠一层上来（只在仍停留在书架首屏时恢复）。
      if (GoRouter.of(context).routerDelegate.currentConfiguration.uri.path !=
          kShelfPath) {
        return;
      }
      unawaited(context.push(readerPath(book.id)));
    } catch (_) {
      // 恢复失败不阻塞应用启动
    }
  }

  Future<void> _onOpenFile(String path) async {
    if (!mounted) return;
    setState(() => _index = HomeTab.shelf.index);
    final book = await ref
        .read(importControllerProvider.notifier)
        .importFromPath(path);
    if (!mounted || book == null) return;
    unawaited(context.push(readerPath(book.id)));
  }

  @override
  void dispose() {
    pageRouteObserver.unsubscribe(this);
    _openSub?.cancel();
    super.dispose();
  }

  void _select(int index) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (index != _index) setState(() => _index = index);
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveHomeNavigation(
      index: _index,
      onSelect: _select,
      child: Stack(
        children: [
          IndexedStack(
            index: _index,
            children: [
              HomePage(
                key: ValueKey('home-$_shownTick'),
                active: _index == HomeTab.home.index,
                onSelectTab: (tab) => _select(tab.index),
              ),
              ShelfPage(active: _index == HomeTab.shelf.index),
              StatsPage(
                key: ValueKey('stats-$_shownTick'),
                active: _index == HomeTab.stats.index,
              ),
              const SettingsPage(),
            ],
          ),
          const Positioned(right: 16, bottom: 12, child: GlobalTtsBar()),
        ],
      ),
    );
  }
}

/// 两种布局共用同一个内容节点，窗口跨过分界时保留阅读列表和输入状态。
class AdaptiveHomeNavigation extends StatelessWidget {
  const AdaptiveHomeNavigation({
    required this.index,
    required this.onSelect,
    required this.child,
    super.key,
  });

  final int index;
  final ValueChanged<int> onSelect;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 900 && size.height >= 520;
    final scheme = Theme.of(context).colorScheme;
    final scaffold = Scaffold(
      body: Row(
        children: [
          if (wide)
            NavigationRail(
              backgroundColor: Theme.of(context).cardColor,
              indicatorColor: scheme.primaryContainer,
              labelType: NavigationRailLabelType.all,
              selectedIndex: index,
              onDestinationSelected: onSelect,
              destinations: [
                for (final item in kHomeTabs)
                  NavigationRailDestination(
                    icon: Icon(item.icon),
                    selectedIcon: Icon(item.selected),
                    label: Text(item.label),
                  ),
              ],
            ),
          Expanded(key: const ValueKey('home-content'), child: child),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : RepaintBoundary(
              child: FloatingNavBar(index: index, onSelect: onSelect),
            ),
    );
    // 主框架显式声明完整系统栏样式（状态栏 + 导航栏），
    // 防止从沉浸式阅读页返回时顶部状态栏样式或亮度未恢复。
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: AppSystemUi.normalOverlayStyle(scheme.brightness),
      child: scaffold,
    );
  }
}

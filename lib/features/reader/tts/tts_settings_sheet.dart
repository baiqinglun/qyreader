/// 朗读设置与快捷面板：引擎 / 定时停止 / 背景音乐。
///
/// 听书页的三个入口分别打开不同的面板：
/// - ⏰「定时」→ [showTtsTimerSheet]：只有定时，选时长、看倒计时、取消；
/// - 「音乐」→ [showTtsBgmSheet]：只有背景音乐，选曲目、调音量、去管理；
/// - 「设置」→ [showTtsSettingsSheet]：顶部分段胶囊页签，引擎 / 定时 / 音乐
///   三页可切换（引擎页含中英混排开关与云端引擎凭据卡）。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router.dart' show kAudioPath;
import '../../../app/theme/reading_theme.dart';
import '../../../core/widgets/app_menu.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_switch.dart';
import '../reader_settings.dart';
import 'audio_library.dart';
import 'bgm_player.dart';
import 'mimo_key_card.dart';
import 'tts_playback.dart';
import 'tts_prompt_card.dart';
import 'tts_settings.dart';
import 'volcengine_key_card.dart';

/// 朗读设置面板的页签。
enum TtsSettingsTab {
  /// 引擎 / 中英混排 / 云端凭据。
  engine,

  /// 定时停止。
  timer,

  /// 背景音乐与音量。
  bgm,
}

/// 弹出朗读设置面板（分段页签：引擎 / 定时 / 音乐）。
Future<void> showTtsSettingsSheet(
  BuildContext context,
  ReadingTheme theme, {
  TtsSettingsTab initialTab = TtsSettingsTab.engine,
}) {
  return showAppSheet<void>(
    context: context,
    backgroundColor: theme.chromeSurface,
    builder: (_) => TtsSettingsSheet(initialTab: initialTab),
  );
}

/// 弹出独立「定时停止」面板（听书页 ⏰ 入口）。
Future<void> showTtsTimerSheet(BuildContext context, ReadingTheme theme) {
  return showAppSheet<void>(
    context: context,
    backgroundColor: theme.chromeSurface,
    builder: (_) => SheetLayout(
      maxHeightFactor: .5,
      header: SheetHeader(
        '定时停止',
        icon: Icons.alarm_rounded,
        foreground: theme.chromeForeground,
        accent: theme.accent,
      ),
      bodyPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      body: _TimerSection(theme: theme),
    ),
  );
}

/// 弹出独立「背景音乐」面板（听书页「音乐」入口）。
Future<void> showTtsBgmSheet(BuildContext context, ReadingTheme theme) {
  return showAppSheet<void>(
    context: context,
    backgroundColor: theme.chromeSurface,
    builder: (_) => SheetLayout(
      maxHeightFactor: .72,
      header: SheetHeader(
        '背景音乐',
        icon: Icons.music_note_outlined,
        foreground: theme.chromeForeground,
        accent: theme.accent,
      ),
      bodyPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      body: _BgmSection(theme: theme),
    ),
  );
}

/// 三个面板共用的写入逻辑：设置落盘 + 朗读中的即时生效。
class _TtsActions {
  _TtsActions(this.ref);

  final WidgetRef ref;

  TtsPlayback get _tts => ref.read(ttsPlaybackProvider.notifier);

  /// 切引擎（null = 系统默认）；朗读中从当前句用新引擎重读。
  Future<void> setEngine(String? engine) async {
    final s = ref.read(ttsSettingsControllerProvider);
    if (s.engine == engine) return;
    await ref
        .read(ttsSettingsControllerProvider.notifier)
        .update(s.copyWith(engine: engine));
    await _tts.changeEngine(engine);
  }

  /// 定时（分钟，0 = 关）；朗读中立即从现在起倒计时 / 取消。
  Future<void> setTimer(int minutes) async {
    final s = ref.read(ttsSettingsControllerProvider);
    await ref
        .read(ttsSettingsControllerProvider.notifier)
        .update(s.copyWith(timerMinutes: minutes));
    _tts.applySleepTimer(minutes);
  }

  /// 选 / 换 / 取消背景音乐；朗读中立即换曲。
  Future<void> setBgm(String? bgmId) async {
    final s = ref.read(ttsSettingsControllerProvider);
    if (s.bgmId == bgmId) return;
    await _applyBgm(s.copyWith(bgmId: bgmId), bgmChanged: true);
  }

  /// 调背景音乐音量；朗读中立即生效。
  Future<void> setBgmVolume(double volume) async {
    final s = ref.read(ttsSettingsControllerProvider);
    final v = volume.clamp(0.0, 1.0);
    await ref
        .read(ttsSettingsControllerProvider.notifier)
        .update(s.copyWith(bgmVolume: v));
    final bgm = ref.read(bgmPlayerProvider);
    if (bgm.isPlaying || bgm.isPaused) {
      await bgm.setVolume(v);
    }
  }

  /// 中英混排自动切换。
  Future<void> setMixedLanguage(bool value) async {
    final s = ref.read(ttsSettingsControllerProvider);
    await ref
        .read(ttsSettingsControllerProvider.notifier)
        .update(s.copyWith(mixedLanguage: value));
  }

  Future<void> _applyBgm(TtsSettings next, {required bool bgmChanged}) async {
    await ref.read(ttsSettingsControllerProvider.notifier).update(next);
    // 背景音乐流已存在（朗读中）就立即换曲；没在播就只落盘，下次开始朗读联动。
    if (!bgmChanged) return;
    final bgm = ref.read(bgmPlayerProvider);
    if (!bgm.isPlaying && !bgm.isPaused) return;
    final id = next.bgmId;
    if (id == null) {
      await bgm.stop();
      return;
    }
    // 内置 + 导入都要查（只查导入会把内置曲目查成 null 而静音）
    final track = findAudioTrack(
      allAudioTracks(ref.read(audioLibraryControllerProvider)),
      id,
    );
    if (track == null) {
      await bgm.stop();
    } else {
      await bgm.play(track, volume: next.bgmVolume);
    }
  }
}

/// 朗读设置面板：顶部分段胶囊页签（引擎 / 定时 / 音乐）。
class TtsSettingsSheet extends ConsumerStatefulWidget {
  /// 构造。
  const TtsSettingsSheet({super.key, this.initialTab = TtsSettingsTab.engine});

  /// 打开时停在的页签。
  final TtsSettingsTab initialTab;

  @override
  ConsumerState<TtsSettingsSheet> createState() => _TtsSettingsSheetState();
}

class _TtsSettingsSheetState extends ConsumerState<TtsSettingsSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 3,
      vsync: this,
      initialIndex: switch (widget.initialTab) {
        TtsSettingsTab.engine => 0,
        TtsSettingsTab.timer => 1,
        TtsSettingsTab.bgm => 2,
      },
    );
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = ref.watch(readingSettingsControllerProvider).theme;
    final fg = theme.chromeForeground;

    return SheetLayout(
      height: 500,
      maxHeightFactor: .82,
      headerPadding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
      header: SheetHeader(
        '朗读设置',
        icon: Icons.tune,
        foreground: fg,
        accent: theme.accent,
      ),
      bodyPadding: EdgeInsets.zero,
      scrollable: false,
      body: Column(
        children: [
          const SizedBox(height: 6),
          // 分段胶囊：选中项是浮在浅色轨道上的实心药丸（与书架设置同款）。
          Container(
            margin: const EdgeInsets.fromLTRB(20, 2, 20, 4),
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: fg.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(22),
            ),
            child: TabBar(
              controller: _tabs,
              labelColor: fg,
              unselectedLabelColor: fg.withValues(alpha: 0.55),
              indicator: BoxDecoration(
                color: theme.chromeSurface,
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              indicatorSize: TabBarIndicatorSize.tab,
              dividerColor: Colors.transparent,
              labelStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
              unselectedLabelStyle: const TextStyle(fontSize: 12.5),
              labelPadding: EdgeInsets.zero,
              tabs: const [
                KeyedSubtree(
                  key: ValueKey('tts-settings-tab-engine'),
                  child: Tab(text: '引擎'),
                ),
                KeyedSubtree(
                  key: ValueKey('tts-settings-tab-timer'),
                  child: Tab(text: '定时'),
                ),
                KeyedSubtree(
                  key: ValueKey('tts-settings-tab-bgm'),
                  child: Tab(text: '音乐'),
                ),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              // 只靠点页签切换：横向滑页会跟页面里的滑杆抢手势。
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _tabBody(_EngineSection(theme: theme)),
                _tabBody(_TimerSection(theme: theme)),
                _tabBody(_BgmSection(theme: theme)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabBody(Widget child) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
    child: child,
  );
}

/// 引擎页：引擎下拉 + 中英混排开关 + 云端引擎凭据卡。
class _EngineSection extends ConsumerStatefulWidget {
  const _EngineSection({required this.theme});

  final ReadingTheme theme;

  @override
  ConsumerState<_EngineSection> createState() => _EngineSectionState();
}

class _EngineSectionState extends ConsumerState<_EngineSection> {
  static const String _systemEngine = '__system__';

  List<TtsEngine> _engines = const [];
  bool _loadingEngines = true;

  TtsPlayback get _tts => ref.read(ttsPlaybackProvider.notifier);

  @override
  void initState() {
    super.initState();
    _loadEngines();
  }

  Future<void> _loadEngines() async {
    await ref.read(ttsSettingsControllerProvider.notifier).waitRestored();
    List<TtsEngine> engines = const [];
    try {
      engines = await _tts.availableEngines();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _engines = engines;
      _loadingEngines = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final settings = ref.watch(ttsSettingsControllerProvider);
    final settingsRestored = ref
        .watch(ttsSettingsControllerProvider.notifier)
        .restored;
    final fg = theme.chromeForeground;
    final hasMiMo = _engines.any((e) => e.label.contains('MiMo'));
    final selectedEngineMissing =
        settings.engine != null &&
        !_engines.any((e) => e.name == settings.engine);
    final actions = _TtsActions(ref);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 引擎
        Row(
          children: [
            SizedBox(width: 56, child: Text('引擎', style: TextStyle(color: fg))),
            Expanded(
              child: (_loadingEngines || !settingsRestored)
                  ? Text(
                      '读取中…',
                      style: TextStyle(color: fg.withValues(alpha: 0.5)),
                    )
                  : AppDropdown<String>(
                      key: const ValueKey('tts-settings-engine'),
                      value: settings.engine ?? _systemEngine,
                      readingTheme: theme,
                      isDense: true,
                      semanticLabel: '朗读引擎',
                      options: [
                        const AppMenuOption<String>(
                          value: _systemEngine,
                          label: '系统默认',
                        ),
                        for (final e in _engines)
                          AppMenuOption<String>(value: e.name, label: e.label),
                        if (selectedEngineMissing)
                          AppMenuOption<String>(
                            value: settings.engine!,
                            label: '${settings.engine}（未安装）',
                          ),
                      ],
                      onChanged: (value) {
                        if (value == null) return;
                        unawaited(
                          value == _systemEngine
                              ? actions.setEngine(null)
                              : actions.setEngine(value),
                        );
                      },
                    ),
            ),
          ],
        ),
        if (_engines.isNotEmpty && !hasMiMo) ...[
          const SizedBox(height: 8),
          Text(
            '未检测到「小米 MiMo」。在系统设置 → 文字转语音里安装后，重新打开本面板即可选择。',
            style: TextStyle(
              color: fg.withValues(alpha: 0.45),
              fontSize: 11,
              height: 1.35,
            ),
          ),
        ],
        const SizedBox(height: 14),
        // 中英混排自动切换语言 / 音色
        Row(
          children: [
            SizedBox(width: 56, child: Text('混读', style: TextStyle(color: fg))),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('中英混排自动切换', style: TextStyle(color: fg, fontSize: 14)),
                  const SizedBox(height: 2),
                  Text(
                    '按句识别中文 / 英文，自动切换语言与音色',
                    style: TextStyle(
                      color: fg.withValues(alpha: 0.5),
                      fontSize: 11,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            AppSwitch(
              key: const ValueKey('tts-settings-mixed-language'),
              value: settings.mixedLanguage,
              semanticLabel: '中英混排自动切换',
              activeTrackColor: theme.accent,
              onChanged: (v) => unawaited(actions.setMixedLanguage(v)),
            ),
          ],
        ),
        if (isMimoEngine(settings.engine)) ...[
          const SizedBox(height: 12),
          MimoKeyCard(theme: theme),
          const SizedBox(height: 12),
          TtsPromptCard(theme: theme),
        ],
        if (isVolcengineEngine(settings.engine)) ...[
          const SizedBox(height: 12),
          VolcengineKeyCard(theme: theme),
        ],
        const SizedBox(height: 8),
        Text(
          '倍速用底栏的「语速」，音色用「音色」入口调整；切换音色/引擎会从当前句重新读。',
          style: TextStyle(
            color: fg.withValues(alpha: 0.45),
            fontSize: 11,
            height: 1.35,
          ),
        ),
      ],
    );
  }
}

/// 定时页：时长胶囊 + 倒计时（独立定时面板与设置页签共用）。
class _TimerSection extends ConsumerWidget {
  const _TimerSection({required this.theme});

  final ReadingTheme theme;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = this.theme;
    final settings = ref.watch(ttsSettingsControllerProvider);
    final tts = ref.watch(ttsPlaybackProvider);
    final fg = theme.chromeForeground;
    final actions = _TtsActions(ref);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in const [0, 5, 15, 30, 60, 90])
              AppFilterChip(
                key: ValueKey('tts-settings-timer-$m'),
                label: m == 0 ? '关' : '$m 分',
                selected: settings.timerMinutes == m,
                readingTheme: theme,
                onTap: () => unawaited(actions.setTimer(m)),
              ),
          ],
        ),
        // 倒计时：朗读中（含暂停）选了定时就一直显示
        ValueListenableBuilder<Duration?>(
          valueListenable: ref.read(ttsPlaybackProvider.notifier).remaining,
          builder: (context, left, _) => left == null
              ? const SizedBox.shrink()
              : Padding(
                  key: const ValueKey('tts-settings-timer-remaining'),
                  padding: const EdgeInsets.only(top: 12),
                  child: Row(
                    children: [
                      Icon(Icons.alarm_rounded, size: 16, color: theme.accent),
                      const SizedBox(width: 4),
                      Text(
                        tts.status == TtsPlaybackStatus.paused
                            ? '剩余 ${formatSleepRemaining(left)}（暂停中不走）'
                            : '剩余 ${formatSleepRemaining(left)} 后停止',
                        style: TextStyle(
                          color: theme.accent,
                          fontSize: 13,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
        const SizedBox(height: 8),
        Text(
          '倒计时结束自动停止朗读；暂停时计时不走。',
          style: TextStyle(
            color: fg.withValues(alpha: 0.45),
            fontSize: 11,
            height: 1.35,
          ),
        ),
      ],
    );
  }
}

/// 音乐页：曲目胶囊 + 音量（独立音乐面板与设置页签共用）。
class _BgmSection extends ConsumerWidget {
  const _BgmSection({required this.theme});

  final ReadingTheme theme;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = this.theme;
    final settings = ref.watch(ttsSettingsControllerProvider);
    final tracks = allAudioTracks(ref.watch(audioLibraryControllerProvider));
    final fg = theme.chromeForeground;
    final actions = _TtsActions(ref);
    final bgmValue =
        settings.bgmId != null && tracks.any((t) => t.id == settings.bgmId)
        ? settings.bgmId
        : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            AppFilterChip(
              key: const ValueKey('tts-settings-bgm-none'),
              label: '无',
              selected: settings.bgmId == null,
              readingTheme: theme,
              onTap: () => unawaited(actions.setBgm(null)),
            ),
            for (final t in tracks)
              AppFilterChip(
                key: ValueKey('tts-settings-bgm-${t.id}'),
                label: t.isBuiltin ? '${t.name} · 内置' : t.name,
                selected: settings.bgmId == t.id,
                readingTheme: theme,
                onTap: () => unawaited(actions.setBgm(t.id)),
              ),
            // 设置里存的曲目已被删除：仍显示选中态，点一下等于重新选（无效）
            if (settings.bgmId != null && bgmValue == null)
              AppFilterChip(
                key: const ValueKey('tts-settings-bgm-deleted'),
                label: '曲目已删除',
                selected: true,
                readingTheme: theme,
                onTap: () {},
              ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            SizedBox(width: 56, child: Text('音量', style: TextStyle(color: fg))),
            Expanded(
              child: Slider(
                key: const ValueKey('tts-settings-bgm-volume'),
                value: settings.bgmVolume,
                min: 0.0,
                max: 1.0,
                label: '${(settings.bgmVolume * 100).round()}%',
                activeColor: theme.accent,
                inactiveColor: theme.accent.withValues(alpha: .19),
                onChanged: (v) => unawaited(actions.setBgmVolume(v)),
              ),
            ),
            SizedBox(
              width: 48,
              child: Text(
                '${(settings.bgmVolume * 100).round()}%',
                textAlign: TextAlign.right,
                style: TextStyle(color: fg),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('tts-settings-bgm-manage'),
            onPressed: () {
              Navigator.of(context).pop();
              context.push(kAudioPath);
            },
            style: TextButton.styleFrom(
              foregroundColor: theme.accent,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            icon: const Icon(Icons.library_music_outlined, size: 18),
            label: const Text('管理听书音频', style: TextStyle(fontSize: 13)),
          ),
        ),
        Text(
          '朗读开始后背景音乐自动响起，停止朗读一起停；音量只影响音乐，不压过朗读声。',
          style: TextStyle(
            color: fg.withValues(alpha: 0.45),
            fontSize: 11,
            height: 1.35,
          ),
        ),
      ],
    );
  }
}

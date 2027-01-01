/// 设置页：外观（亮暗 / 主题色）、资源（字体 / 背景）、管理（标签 / 分类）、
/// 数据（同步 / 缓存）、关于（关于 / 开源协议）。
///
/// 只放「应用级」配置；阅读器内的排版（字号/行距/边距/翻页）在阅读页的
/// 「排版」面板里，避免同一项配置出现在两个地方。
library;

import '../../core/widgets/app_dialog.dart';
import 'package:flutter/foundation.dart';
import '../../core/widgets/app_menu.dart';
import '../../app/theme/motion.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/router.dart'
    show
        kAudioPath,
        kAuthorsPath,
        kBackgroundsPath,
        kBookReviewsPath,
        kCachePath,
        kDictionaryPath,
        kCategoriesPath,
        kDuplicatesPath,
        kMyReadingPath,
        kNotesPath,
        kOpdsPath,
        kReedenImportPath,
        kTagsPath,
        kWeReadPath;
import '../../app/theme/layout.dart';
import '../../core/widgets/app_search_field.dart';
import '../../core/widgets/choice_strip.dart';
import '../reader/widgets/font_picker_sheet.dart';
import '../shelf/widgets/sync_sheet.dart';
import 'ai/ai_shelf_page.dart';
import 'appearance_provider.dart';
import 'update_check.dart';
import 'reading_data_export.dart';
import 'reeden_import.dart';

/// 设置页。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final query = _search.text.trim().toLowerCase().replaceAll(' ', '');
    bool matches(String text) =>
        text.toLowerCase().replaceAll(' ', '').contains(query);
    final groups = <String, List<_Setting>>{
      '资源': [
        _Setting(
          '字体',
          Icons.font_download_outlined,
          () => showFontPickerSheet(context),
        ),
        _Setting(
          '背景',
          Icons.image_outlined,
          () => context.push(kBackgroundsPath),
        ),
        _Setting(
          '听书音频',
          Icons.library_music_outlined,
          () => context.push(kAudioPath),
          key: const ValueKey('settings-audio'),
        ),
        _Setting(
          '离线词典',
          Icons.menu_book_outlined,
          () => context.push(kDictionaryPath),
          key: const ValueKey('settings-dictionary'),
        ),
      ],
      '管理': [
        _Setting(
          '我的阅读',
          Icons.auto_stories_outlined,
          () => context.push(kMyReadingPath),
        ),
        _Setting(
          '笔记回顾',
          Icons.edit_note_outlined,
          () => context.push(kNotesPath),
        ),
        _Setting(
          '我的书评',
          Icons.rate_review_outlined,
          () => context.push(kBookReviewsPath),
          key: const ValueKey('settings-book-reviews'),
        ),
        _Setting('标签', Icons.sell_outlined, () => context.push(kTagsPath)),
        _Setting(
          '分类',
          Icons.folder_outlined,
          () => context.push(kCategoriesPath),
        ),
        _Setting(
          '作者管理',
          Icons.people_outline,
          () => context.push(kAuthorsPath),
          key: const ValueKey('settings-authors'),
        ),
        _Setting(
          '重复书籍整理',
          Icons.content_copy_outlined,
          () => context.push(kDuplicatesPath),
          key: const ValueKey('settings-duplicate-books'),
        ),
      ],
      '数据': [
        _Setting('同步', Icons.cloud_sync_outlined, () => showSyncSheet(context)),
        _Setting(
          'OPDS 书源',
          Icons.public_outlined,
          () => context.push(kOpdsPath),
          key: const ValueKey('settings-opds'),
        ),
        _Setting(
          '缓存',
          Icons.cleaning_services_outlined,
          () => context.push(kCachePath),
        ),
        _Setting(
          '导出阅读数据',
          Icons.file_upload_outlined,
          () => unawaited(exportReadingDataJson(context, ref)),
          key: const ValueKey('settings-export-reading-data'),
        ),
      ],
      '实验性功能': [
        _Setting(
          'AI 书架助手',
          Icons.auto_awesome,
          () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => const AiShelfPage())),
        ),
        _Setting(
          '微信读书',
          Icons.science_outlined,
          () => context.push(kWeReadPath),
          key: const ValueKey('settings-weread'),
        ),
        _Setting(
          '导入 Reeden 数据',
          Icons.file_download_outlined,
          () => unawaited(_pickReedenExport(context)),
          key: const ValueKey('settings-reeden-import'),
        ),
      ],
      '关于': [
        _Setting(
          '检查更新',
          Icons.system_update_outlined,
          () => unawaited(checkForAppUpdate(context)),
        ),
        _Setting(
          '交流',
          Icons.forum_outlined,
          () => _showCommunityDialog(context),
        ),
        _Setting('关于 QYReader', Icons.info_outline, () => _showAbout(context)),
        _Setting(
          '开源协议',
          Icons.description_outlined,
          () => unawaited(_showLicenses(context)),
        ),
      ],
    };
    final showAppearance = matches('外观 显示模式 跟随系统 亮色 暗色 夜间 深色 主题色 颜色');
    final visible = <String, List<_Setting>>{};
    for (final group in groups.entries) {
      final rows = matches(group.key)
          ? group.value
          : group.value.where((row) => matches(row.title)).toList();
      if (rows.isNotEmpty) visible[group.key] = rows;
    }
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kContentMaxWidth),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: AppSearchField(
                  fieldKey: const ValueKey('settings-search'),
                  controller: _search,
                  hint: '搜索设置',
                  onChanged: (_) => setState(() {}),
                ),
              ),
              Expanded(
                child: ListView(
                  key: query.isEmpty
                      ? const PageStorageKey('settings-scroll')
                      : const ValueKey('settings-results'),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
                  children: [
                    if (showAppearance) ...[
                      _SectionLabel(text: '外观', theme: theme),
                      const _AppearanceCard(),
                    ],
                    for (final group in visible.entries) ...[
                      _SectionLabel(text: group.key, theme: theme),
                      Card(
                        margin: EdgeInsets.zero,
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          children: [
                            for (final row in group.value) ...[
                              if (row != group.value.first)
                                const Divider(
                                  height: 1,
                                  indent: 60,
                                  endIndent: 16,
                                ),
                              ListTile(
                                key: row.key,
                                leading: Icon(
                                  row.icon,
                                  size: 22,
                                  color: scheme.primary,
                                ),
                                title: Text(row.title),
                                trailing: Icon(
                                  Icons.chevron_right_rounded,
                                  size: 20,
                                  color: scheme.outline,
                                ),
                                onTap: () {
                                  FocusScope.of(context).unfocus();
                                  row.open();
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                    if (!showAppearance && visible.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 40),
                        child: Text(
                          '没有匹配的设置，试试其他关键词',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Setting {
  const _Setting(this.title, this.icon, this.open, {this.key});
  final String title;
  final IconData icon;
  final VoidCallback open;
  final Key? key;
}

class _AppearanceCard extends ConsumerWidget {
  const _AppearanceCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(appThemeModeControllerProvider);
    final accent = ref.watch(appAccentControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('显示模式'),
            const SizedBox(height: 10),
            ChoiceStrip<AppThemeMode>(
              key: const ValueKey('settings-theme-mode'),
              choices: {
                for (final mode in AppThemeMode.values) mode: mode.label,
              },
              selected: mode,
              onChanged: ref.read(appThemeModeControllerProvider.notifier).set,
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                const Expanded(child: Text('主题色')),
                Text(
                  accent.label,
                  style: TextStyle(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, constraints) => Wrap(
                spacing: 2,
                runSpacing: 4,
                children: [
                  for (final option in AppAccent.values)
                    _AccentDot(
                      size: ((constraints.maxWidth - 10) / 6)
                          .floorToDouble()
                          .clamp(40, 48),
                      accent: option,
                      selected: option == accent,
                      onTap: () => ref
                          .read(appAccentControllerProvider.notifier)
                          .set(option),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

const String _kGithubRepoUrl = 'https://github.com/baiqinglun/qyreader';
const String _kXiaohongshuId = '1808494375';

void _showCommunityDialog(BuildContext context) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  void copy(String label, String value) {
    unawaited(Clipboard.setData(ClipboardData(text: value)));
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('已复制$label：$value')));
  }

  Future<void> openGithub() async {
    final uri = Uri.parse(_kGithubRepoUrl);
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      copy('GitHub 地址', _kGithubRepoUrl);
    }
  }

  showDialog<void>(
    context: context,
    animationStyle: kSmoothSheetAnimation,
    builder: (ctx) => AlertDialog(
      title: const Text('交流'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppMenuItemButton(
            icon: Icons.code_outlined,
            label: 'GitHub 项目主页',
            subtitle: _kGithubRepoUrl,
            trailing: IconButton(
              tooltip: '复制链接',
              icon: const Icon(Icons.copy_outlined, size: 18),
              onPressed: () => copy('GitHub 地址', _kGithubRepoUrl),
            ),
            onTap: () => unawaited(openGithub()),
          ),
          const SizedBox(height: 2),
          AppMenuItemButton(
            icon: Icons.person_outline,
            label: '小红书账号',
            subtitle: _kXiaohongshuId,
            trailing: IconButton(
              tooltip: '复制账号',
              icon: const Icon(Icons.copy_outlined, size: 18),
              onPressed: () => copy('小红书账号', _kXiaohongshuId),
            ),
            onTap: () => copy('小红书账号', _kXiaohongshuId),
          ),
          const SizedBox(height: 2),
          AppMenuItemButton(
            icon: Icons.groups_outlined,
            label: '小红书交流群',
            subtitle: '在小红书搜索账号 $_kXiaohongshuId 进入主页加群',
            trailing: IconButton(
              tooltip: '复制账号',
              icon: const Icon(Icons.copy_outlined, size: 18),
              onPressed: () => copy('小红书账号', _kXiaohongshuId),
            ),
            onTap: () => copy('小红书账号', _kXiaohongshuId),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

Future<void> _showAbout(BuildContext context) async {
  String? version;
  try {
    final info = await PackageInfo.fromPlatform();
    version = info.buildNumber.isEmpty
        ? info.version
        : '${info.version}+${info.buildNumber}';
  } catch (_) {
    version = null;
  }
  if (!context.mounted) return;
  final theme = Theme.of(context);
  await showAppConfirmDialog(
    context: context,
    title: '关于 QYReader',
    icon: Icons.menu_book_outlined,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'QYReader',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (version != null) ...[
          const SizedBox(height: 4),
          Text(
            version,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          '本地优先的 EPUB 阅读器\n'
          '书籍、进度、标注保存在本机，可选同步到自建对象存储。',
          style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
        ),
      ],
    ),
    confirmLabel: '关闭',
    showCancel: false,
  );
}

Future<List<({String name, String text})>> _loadLicenses() async {
  final items = <({String name, String text})>[];
  try {
    await for (final license in LicenseRegistry.licenses) {
      final packages = license.packages.toList()..sort();
      items.add((
        name: packages.isEmpty ? '其他组件' : packages.join('、'),
        text: license.paragraphs.map((p) => p.text).join('\n\n'),
      ));
    }
  } catch (_) {
    // 读取协议失败时显示空态，不影响弹窗关闭
  }
  items.sort((a, b) => a.name.compareTo(b.name));
  return items;
}

Future<void> _showLicenses(BuildContext context) async {
  final future = _loadLicenses();
  await showAppConfirmDialog(
    context: context,
    title: '开源协议',
    icon: Icons.description_outlined,
    content: SizedBox(
      width: double.maxFinite,
      height: 360,
      child: FutureBuilder<List<({String name, String text})>>(
        future: future,
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final items = snapshot.data!;
          if (items.isEmpty) {
            return const Center(child: Text('暂无协议信息'));
          }
          final theme = Theme.of(context);
          return ListView.separated(
            padding: EdgeInsets.zero,
            itemCount: items.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, index) {
              final item = items[index];
              return ExpansionTile(
                tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                title: Text(
                  item.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                children: [
                  SelectableText(
                    item.text,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
                  ),
                ],
              );
            },
          );
        },
      ),
    ),
    confirmLabel: '关闭',
    showCancel: false,
  );
}

/// 主题色圆点。
class _AccentDot extends StatelessWidget {
  const _AccentDot({
    required this.accent,
    required this.size,
    required this.selected,
    required this.onTap,
  });

  final AppAccent accent;
  final double size;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      button: true,
      label: accent.label,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: size,
          height: 48,
          alignment: Alignment.center,
          child: SizedBox.square(
            dimension: size - 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: accent.color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? scheme.onSurface : Colors.transparent,
                  width: 2,
                ),
              ),
              child: selected
                  ? const Icon(Icons.check, size: 18, color: Colors.white)
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.text, required this.theme});

  final String text;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 选 Reeden 导出的 JSON，解析后进对比页（逐本勾选要更新的书）。
Future<void> _pickReedenExport(BuildContext context) async {
  final picked = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['json'],
    withData: true,
  );
  final bytes = picked?.files.single.bytes;
  if (bytes == null || bytes.isEmpty) return;
  final List<ReedenBookData> books;
  try {
    books = parseReedenExport(utf8.decode(bytes, allowMalformed: true));
  } on FormatException catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('文件格式不对：${e.message}')));
    return;
  }
  if (books.isEmpty) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('文件里没有可导入的书籍')));
    return;
  }
  if (!context.mounted) return;
  unawaited(context.push(kReedenImportPath, extra: books));
}

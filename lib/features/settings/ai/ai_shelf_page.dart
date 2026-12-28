/// AI 书架助手页面：会话、思考状态与批次建议卡片。
///
/// 流程状态都在 [AiShelfController]（keepAlive）上，页面只是视图——
/// 退出页面后请求继续，重新进入能看到进行中的状态与卡片。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/widgets/app_menu.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/app_progress.dart';
import '../../../domain/entities/book.dart' show ShelfItem;
import '../../shelf/shelf_controller.dart';
import 'ai_markdown_body.dart';
import 'ai_model_client.dart';
import 'ai_shelf_controller.dart';

/// 实验性的 AI 书架助手。
class AiShelfPage extends ConsumerStatefulWidget {
  const AiShelfPage({super.key});

  @override
  ConsumerState<AiShelfPage> createState() => _AiShelfPageState();
}

class _AiShelfPageState extends ConsumerState<AiShelfPage> {
  final _url = TextEditingController(text: 'https://api.openai.com/v1');
  final _model = TextEditingController();
  final _key = TextEditingController();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final ValueNotifier<bool> _showBackToBottom = ValueNotifier<bool>(false);
  final _storage = const FlutterSecureStorage();
  Timer? _typingTimer;
  int? _typingIndex;
  int _typingCount = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScrollChanged);
    _loadConfig();
    if (ref.read(aiShelfControllerProvider).messages.isNotEmpty) {
      _jumpToBottom();
    }
  }

  Future<void> _loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    final key = await _storage.read(key: 'ai.shelf.key');
    if (!mounted) return;
    setState(() {
      _url.text = prefs.getString('ai.shelf.url') ?? _url.text;
      _model.text = prefs.getString('ai.shelf.model') ?? '';
      _key.text = key ?? '';
    });
  }

  @override
  void dispose() {
    _typingTimer?.cancel();
    _scroll.removeListener(_onScrollChanged);
    _scroll.dispose();
    _showBackToBottom.dispose();
    _url.dispose();
    _model.dispose();
    _key.dispose();
    _input.dispose();
    super.dispose();
  }

  /// 有新的纯文本助手回复时播放打字效果（卡片消息直接完整显示）。
  void _onStateChanged(AiShelfState? prev, AiShelfState next) {
    final prevCount = prev?.messages.length ?? 0;
    final justRestored = prev != null && !prev.restored && next.restored;
    if (justRestored) {
      // 首次从本地历史恢复完成：直接定位到最后一条问答，不重播打字动画
      if (next.messages.isNotEmpty) _jumpToBottom();
      return;
    }
    if (next.messages.length > prevCount) {
      final last = next.messages.last;
      if (last.role == 'assistant' && last.card == null && mounted) {
        _startTyping(next.messages.length - 1, last.content);
      }
    }
    if (next.messages.length != prevCount) _scheduleScrollToBottom();
  }

  void _startTyping(int index, String text) {
    _typingTimer?.cancel();
    final chars = text.runes.length;
    setState(() {
      _typingIndex = index;
      _typingCount = 0;
    });
    if (chars == 0) {
      setState(() => _typingIndex = null);
      return;
    }
    final step = (chars / 100).ceil().clamp(1, chars);
    _typingTimer = Timer.periodic(const Duration(milliseconds: 40), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _typingCount = (_typingCount + step).clamp(0, chars);
        if (_typingCount >= chars) {
          timer.cancel();
          _typingIndex = null;
        }
      });
    });
  }

  void _showFullReply() {
    _typingTimer?.cancel();
    setState(() => _typingIndex = null);
  }

  void _onScrollChanged() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    if (!pos.hasContentDimensions) return;
    final show = (pos.maxScrollExtent - pos.pixels) > 160;
    if (show != _showBackToBottom.value) {
      _showBackToBottom.value = show;
    }
  }

  /// 点击「回到底部」：平滑滚到底后再校准一次估算高度。
  Future<void> _scrollToBottomNow() async {
    if (!_scroll.hasClients) return;
    await _scroll.animateTo(
      _scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
    if (mounted) _jumpToBottom(remainingPasses: 2);
  }

  /// 进入页面或恢复历史后直接定位到底部（多轮校准 ListView.builder 估算高度）。
  void _jumpToBottom({int remainingPasses = 3}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final max = _scroll.position.maxScrollExtent;
      if ((_scroll.offset - max).abs() > 0.5) {
        _scroll.jumpTo(max);
      }
      if (remainingPasses > 1) {
        _jumpToBottom(remainingPasses: remainingPasses - 1);
      }
    });
  }

  void _scheduleScrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  AiModelConfig? _modelConfig() {
    final url = _url.text.trim();
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        _model.text.trim().isEmpty ||
        _key.text.trim().isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请填写 HTTPS 服务地址、模型和密钥')));
      return null;
    }
    return AiModelConfig(
      url: url,
      model: _model.text.trim(),
      key: _key.text.trim(),
    );
  }

  Future<List<ShelfItem>?> _shelfItems() async {
    try {
      return await ref.read(shelfItemsProvider.future);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('读取书架失败，请稍后重试')));
      }
      return null;
    }
  }

  Future<void> _send() async {
    final raw = _input.text.trim();
    if (raw.isEmpty) return;
    const prefixes = <(String, AiPlanKind)>[
      ('/方案', AiPlanKind.comprehensive),
      ('/分类', AiPlanKind.category),
      ('/标签', AiPlanKind.tags),
      ('/信息', AiPlanKind.metadata),
    ];
    for (final (prefix, kind) in prefixes) {
      if (raw.startsWith(prefix)) {
        await _startClassify(
          kind: kind,
          prompt: raw.substring(prefix.length).trim(),
        );
        return;
      }
    }
    final items = await _shelfItems();
    if (items == null || !mounted) return;
    final config = _modelConfig();
    if (config == null) return;
    _input.clear();
    await ref
        .read(aiShelfControllerProvider.notifier)
        .sendChat(raw, config: config, items: items);
  }

  Future<void> _startClassify({
    AiPlanKind kind = AiPlanKind.category,
    String prompt = '',
    bool resume = false,
  }) async {
    final items = await _shelfItems();
    if (items == null || !mounted) return;
    if (items.isEmpty && !resume) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('书架里还没有书')));
      return;
    }
    final config = _modelConfig();
    if (config == null) return;
    final controller = ref.read(aiShelfControllerProvider.notifier);
    if (resume) {
      await controller.continueClassify(config: config, items: items);
    } else {
      _input.clear();
      await controller.startClassify(
        config: config,
        items: items,
        kind: kind,
        prompt: prompt.isEmpty ? null : '请生成${kind.title}：$prompt',
      );
    }
  }

  Future<void> _undoChanges() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('撤销分类'),
        content: Text(
          '将尝试恢复 ${ref.read(aiShelfControllerProvider).undo.length} 本书的原分类；'
          '已被其他操作修改的书会跳过。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认撤销'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(aiShelfControllerProvider.notifier).undoChanges();
  }

  Future<void> _showHistory() async {
    final controller = ref.read(aiShelfControllerProvider.notifier);
    final state = ref.read(aiShelfControllerProvider);
    await showAppSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              leading: const Icon(Icons.add_comment_outlined),
              title: const Text('新建问答'),
              enabled: !state.occupied,
              onTap: () async {
                await controller.newConversation();
                if (sheetContext.mounted) Navigator.pop(sheetContext);
              },
            ),
            for (var i = state.history.length - 1; i >= 0; i--)
              ListTile(
                leading: const Icon(Icons.chat_bubble_outline),
                title: Text(
                  state.history[i].isEmpty
                      ? '问答'
                      : state.history[i].first.content,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                enabled: !state.occupied,
                onTap: () async {
                  await controller.openHistory(i);
                  if (sheetContext.mounted) Navigator.pop(sheetContext);
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showApprovals() async {
    FocusManager.instance.primaryFocus?.unfocus();
    await showAppSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => Consumer(
        builder: (context, ref, _) {
          final state = ref.watch(aiShelfControllerProvider);
          final cards = state.pendingCards;
          return SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.65,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '待审批（${cards.length} 张）',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                  ),
                  if (cards.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('暂无待审批卡'),
                    )
                  else
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: cards.length,
                        itemBuilder: (_, i) {
                          final card = cards[i];
                          final changed = card.changedItems;
                          return ListTile(
                            leading: const Icon(Icons.fact_check_outlined),
                            title: Text(
                              '${card.planTitle} · 第 ${card.batchIndex}/${card.batchCount} 批',
                            ),
                            subtitle: Text(
                              '${changed.length} 本待修改 · ${changed.take(2).map((item) => item.title).join('、')}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            enabled:
                                !state.applying &&
                                (!state.busy || state.thinking),
                            onTap: () => _reviewCard(card),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// 关闭预览保留待审批卡，只有明确选择跳过或确认才提交。
  Future<void> _reviewCard(AiBatchCard card) async {
    final changed = card.changedItems;
    final selected = changed.map((e) => e.bookId).toSet();
    final books = card.rangeEnd - card.rangeStart + 1;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(
            '${card.planTitle} · 第 ${card.batchIndex}/${card.batchCount} 批'
            '（第 ${card.rangeStart}–${card.rangeEnd} 本）',
          ),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                Text('未获建议：${books - card.items.length} 本'),
                for (final item in changed)
                  CheckboxListTile(
                    value: selected.contains(item.bookId),
                    title: Text(item.title),
                    subtitle: Text(item.changeDescriptions.join('；')),
                    onChanged: (v) => update(() {
                      if (v == true) {
                        selected.add(item.bookId);
                      } else {
                        selected.remove(item.bookId);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('返回'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('跳过本卡'),
            ),
            FilledButton(
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(context, true),
              child: Text('确认修改（${selected.length}）'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || approved == null) return;
    final result = await ref
        .read(aiShelfControllerProvider.notifier)
        .decideCard(card, apply: approved, selectedIds: selected);
    if (!mounted || !approved) return;
    final feedback = result == null
        ? '审批未完成，请重新打开审批卡查看。'
        : '已修改 ${result.appliedCount} 本'
              '${result.skippedCount == 0 ? '' : '，${result.skippedCount} 本因数据变动或写入失败已跳过'}。';
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(feedback)));
  }

  Future<void> _showConfiguration() async {
    var checking = false;
    String? feedback;
    var models = <String>[];
    await showAppSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              0,
              20,
              MediaQuery.viewInsetsOf(context).bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('模型配置', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text(
                    '支持兼容 Chat Completions 的服务，密钥保存在本机。',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: _url,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: '服务地址（HTTPS）',
                      prefixIcon: Icon(Icons.link),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _model,
                    decoration: const InputDecoration(
                      labelText: '模型名称',
                      prefixIcon: Icon(Icons.smart_toy_outlined),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _key,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'API 密钥',
                      prefixIcon: Icon(Icons.key_outlined),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: checking
                            ? null
                            : () async {
                                update(() {
                                  checking = true;
                                  feedback = null;
                                  models = [];
                                });
                                try {
                                  final result = await AiModelClient(
                                    baseUrl: _url.text,
                                    apiKey: _key.text,
                                  ).fetchModels();
                                  if (!context.mounted) return;
                                  update(() {
                                    models = result;
                                    feedback = result.isEmpty
                                        ? '服务未返回模型，请手动填写。'
                                        : '找到 ${result.length} 个模型，请选择。';
                                  });
                                } catch (e) {
                                  if (!context.mounted) return;
                                  update(() => feedback = '获取模型失败：$e');
                                } finally {
                                  if (context.mounted) {
                                    update(() => checking = false);
                                  }
                                }
                              },
                        icon: const Icon(Icons.list_alt),
                        label: const Text('获取模型列表'),
                      ),
                      OutlinedButton.icon(
                        onPressed: checking
                            ? null
                            : () async {
                                update(() {
                                  checking = true;
                                  feedback = null;
                                });
                                try {
                                  await AiModelClient(
                                    baseUrl: _url.text,
                                    apiKey: _key.text,
                                  ).testConnection(_model.text);
                                  if (context.mounted) {
                                    update(() => feedback = '连接成功，模型已响应。');
                                  }
                                } catch (e) {
                                  if (context.mounted) {
                                    update(() => feedback = '连接失败：$e');
                                  }
                                } finally {
                                  if (context.mounted) {
                                    update(() => checking = false);
                                  }
                                }
                              },
                        icon: const Icon(Icons.network_check),
                        label: const Text('测试连接'),
                      ),
                    ],
                  ),
                  if (checking)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: AppProgressBar(),
                    ),
                  if (feedback != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(feedback!),
                    ),
                  if (models.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: AppDropdownFormField<String>(
                        value: models.contains(_model.text.trim())
                            ? _model.text.trim()
                            : null,
                        labelText: '选择模型',
                        options: [
                          for (final id in models)
                            AppMenuOption<String>(value: id, label: id),
                        ],
                        onChanged: checking
                            ? null
                            : (value) {
                                if (value != null) {
                                  update(() => _model.text = value);
                                }
                              },
                      ),
                    ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: checking
                          ? null
                          : () async {
                              final prefs =
                                  await SharedPreferences.getInstance();
                              await prefs.setString(
                                'ai.shelf.url',
                                _url.text.trim(),
                              );
                              await prefs.setString(
                                'ai.shelf.model',
                                _model.text.trim(),
                              );
                              await _storage.write(
                                key: 'ai.shelf.key',
                                value: _key.text.trim(),
                              );
                              if (context.mounted) Navigator.pop(context);
                            },
                      child: const Text('完成'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = ref.watch(aiShelfControllerProvider);
    ref.listen(aiShelfControllerProvider, _onStateChanged);
    ref.watch(shelfItemsProvider);
    final pendingCount = state.pendingCards.length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 书架助手'),
        actions: [
          IconButton(
            onPressed: state.occupied ? null : _showHistory,
            tooltip: '历史问答',
            icon: const Icon(Icons.history),
          ),
          if (state.failedWrites.isNotEmpty || state.undo.isNotEmpty)
            AppPopupMenuButton<String>(
              tooltip: '书架操作',
              onSelected: (value) {
                final controller = ref.read(aiShelfControllerProvider.notifier);
                if (value == 'retry') {
                  controller.retryFailedWrites();
                } else {
                  _undoChanges();
                }
              },
              items: [
                if (state.failedWrites.isNotEmpty)
                  AppMenuOption<String>(
                    value: 'retry',
                    label: '重试失败项（${state.failedWrites.length}）',
                    icon: Icons.refresh_rounded,
                    enabled: !state.occupied,
                  ),
                if (state.undo.isNotEmpty)
                  AppMenuOption<String>(
                    value: 'undo',
                    label: '撤销分类（${state.undo.length}）',
                    icon: Icons.undo_rounded,
                    enabled: !state.occupied,
                    destructive: true,
                    dividerBefore: state.failedWrites.isNotEmpty,
                  ),
              ],
            ),
          IconButton(
            onPressed: state.occupied ? null : _showConfiguration,
            tooltip: '模型配置',
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Material(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: state.occupied ? null : _showConfiguration,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.auto_awesome_outlined,
                              color: scheme.primary,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '书架助手',
                                    style: theme.textTheme.titleSmall,
                                  ),
                                  Text(
                                    _model.text.trim().isEmpty
                                        ? '设置模型后开始对话'
                                        : _model.text.trim(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                            const Icon(Icons.chevron_right),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: state.messages.isEmpty && !state.thinking
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.menu_book_outlined,
                                  size: 48,
                                  color: scheme.primary,
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  '从书架开始聊聊',
                                  style: theme.textTheme.titleLarge,
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  '可以直接说「帮我按题材打标签」，也可以点「批量整理」。点右下角审批卡查看建议。',
                                  style: theme.textTheme.bodyMedium,
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 20),
                                OutlinedButton.icon(
                                  onPressed: state.busy
                                      ? null
                                      : () {
                                          _input.text = '分析我的书架和阅读兴趣';
                                        },
                                  icon: const Icon(Icons.insights_outlined),
                                  label: const Text('分析我的书架'),
                                ),
                              ],
                            ),
                          ),
                        )
                      : Stack(
                          children: [
                            ListView.builder(
                              controller: _scroll,
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                              itemCount:
                                  state.messages.length +
                                  (state.thinking ? 1 : 0),
                              itemBuilder: (context, index) {
                                if (index == state.messages.length) {
                                  return Align(
                                    alignment: Alignment.centerLeft,
                                    child: Card(
                                      child: Padding(
                                        padding: const EdgeInsets.all(16),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const SizedBox(
                                              width: 16,
                                              height: 16,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            Flexible(
                                              child: Text(
                                                state.statusText.isEmpty
                                                    ? '正在思考…'
                                                    : state.statusText,
                                                style:
                                                    theme.textTheme.bodyMedium,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                final message = state.messages[index];
                                final typing = _typingIndex == index;
                                final isUser = message.role == 'user';
                                if (!isUser && message.card != null) {
                                  return _BatchCardView(
                                    message: message,
                                    interactive:
                                        !state.applying &&
                                        (!state.busy || state.thinking),
                                    onOpen: () => _reviewCard(message.card!),
                                    onDismiss: () => unawaited(
                                      ref
                                          .read(
                                            aiShelfControllerProvider.notifier,
                                          )
                                          .decideCard(
                                            message.card!,
                                            apply: false,
                                          ),
                                    ),
                                  );
                                }
                                return Align(
                                  alignment: isUser
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 600,
                                    ),
                                    child: Card(
                                      color: isUser
                                          ? scheme.primaryContainer
                                          : scheme.surfaceContainerHighest,
                                      margin: const EdgeInsets.only(bottom: 12),
                                      child: Padding(
                                        padding: const EdgeInsets.all(16),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              isUser ? '我' : '书架助手',
                                              style: theme.textTheme.labelLarge,
                                            ),
                                            const SizedBox(height: 8),
                                            if (isUser)
                                              SelectableText(
                                                message.content,
                                                style: theme
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.copyWith(height: 1.5),
                                              )
                                            else
                                              AiMarkdownBody(
                                                data: typing
                                                    ? String.fromCharCodes(
                                                        message.content.runes
                                                            .take(_typingCount),
                                                      )
                                                    : message.content,
                                                textStyle: theme
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.copyWith(height: 1.5),
                                              ),
                                            if (typing)
                                              TextButton(
                                                onPressed: _showFullReply,
                                                child: const Text('显示全文'),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                            Positioned(
                              right: 16,
                              bottom: 12,
                              child: ValueListenableBuilder<bool>(
                                valueListenable: _showBackToBottom,
                                builder: (context, visible, _) {
                                  if (!visible) return const SizedBox.shrink();
                                  return FloatingActionButton.small(
                                    key: const ValueKey(
                                      'ai-shelf-scroll-bottom',
                                    ),
                                    tooltip: '回到底部',
                                    onPressed: _scrollToBottomNow,
                                    child: const Icon(
                                      Icons.arrow_downward_rounded,
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                ),
                if (state.occupied) const AppProgressBar(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          if (state.classifyRemaining > 0 && !state.busy)
                            OutlinedButton.icon(
                              onPressed: state.applying
                                  ? null
                                  : () => _startClassify(resume: true),
                              icon: const Icon(Icons.play_arrow),
                              label: const Text('继续生成'),
                            )
                          else
                            MenuAnchor(
                              builder: (context, menu, _) =>
                                  OutlinedButton.icon(
                                    onPressed: state.occupied
                                        ? null
                                        : () => menu.isOpen
                                              ? menu.close()
                                              : menu.open(),
                                    icon: const Icon(
                                      Icons.auto_awesome_outlined,
                                    ),
                                    label: const Text('批量整理'),
                                  ),
                              menuChildren: [
                                for (final kind in AiPlanKind.values)
                                  MenuItemButton(
                                    leadingIcon: Icon(switch (kind) {
                                      AiPlanKind.comprehensive =>
                                        Icons.auto_awesome_outlined,
                                      AiPlanKind.category =>
                                        Icons.category_outlined,
                                      AiPlanKind.tags => Icons.label_outline,
                                      AiPlanKind.metadata =>
                                        Icons.edit_note_outlined,
                                    }),
                                    onPressed: () => _startClassify(
                                      kind: kind,
                                      prompt: _input.text.trim(),
                                    ),
                                    child: Text(
                                      kind.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                            ),
                          const Spacer(),
                          FloatingActionButton.extended(
                            key: const ValueKey('ai-shelf-approvals'),
                            heroTag: null,
                            tooltip: '查看待审批卡',
                            onPressed: _showApprovals,
                            extendedPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                            ),
                            icon: Badge.count(
                              count: pendingCount,
                              isLabelVisible: pendingCount > 0,
                              child: const Icon(Icons.fact_check_outlined),
                            ),
                            label: const Text('审批卡'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _input,
                        builder: (context, value, _) {
                          final text = value.text.trimLeft();
                          if (!text.startsWith('/') ||
                              text.contains('\n') ||
                              state.occupied ||
                              state.classifyRemaining > 0) {
                            return const SizedBox.shrink();
                          }
                          final query = text.substring(1).trim();
                          final commands =
                              <(String, String, String, AiPlanKind, IconData)>[
                                (
                                  'ai-slash-plan',
                                  '/方案',
                                  '综合整理方案（可同时改分类、标签、信息、状态等）',
                                  AiPlanKind.comprehensive,
                                  Icons.auto_awesome_outlined,
                                ),
                                (
                                  'ai-slash-category',
                                  '/分类',
                                  '分批生成书籍分类方案',
                                  AiPlanKind.category,
                                  Icons.category_outlined,
                                ),
                                (
                                  'ai-slash-tags',
                                  '/标签',
                                  '分批生成书籍标签方案',
                                  AiPlanKind.tags,
                                  Icons.label_outline,
                                ),
                                (
                                  'ai-slash-meta',
                                  '/信息',
                                  '规范化书名与作者信息',
                                  AiPlanKind.metadata,
                                  Icons.edit_note_outlined,
                                ),
                              ];
                          final matched = [
                            for (final cmd in commands)
                              if (query.isEmpty ||
                                  cmd.$2.substring(1).contains(query))
                                cmd,
                          ];
                          if (matched.isEmpty) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: AppMenuContainer(
                              key: const ValueKey('ai-slash-menu'),
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight:
                                      ((MediaQuery.sizeOf(context).height -
                                                  MediaQuery.viewInsetsOf(
                                                    context,
                                                  ).bottom) *
                                              0.28)
                                          .clamp(64, 300),
                                ),
                                child: ListView(
                                  shrinkWrap: true,
                                  padding: EdgeInsets.zero,
                                  children: [
                                    for (final (
                                          keyName,
                                          title,
                                          desc,
                                          kind,
                                          icon,
                                        )
                                        in matched)
                                      Padding(
                                        padding: AppMenuTokens.itemOuterPadding,
                                        child: Material(
                                          type: MaterialType.transparency,
                                          child: InkWell(
                                            key: ValueKey(keyName),
                                            borderRadius: BorderRadius.circular(
                                              AppMenuTokens.itemRadius,
                                            ),
                                            onTap: () {
                                              unawaited(
                                                _startClassify(kind: kind),
                                              );
                                            },
                                            child: AppMenuItemTile(
                                              label: title,
                                              subtitle: desc,
                                              icon: icon,
                                              palette: AppMenuPalette.of(
                                                context,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('ai-shelf-input'),
                              controller: _input,
                              enabled: !state.occupied,
                              minLines: 1,
                              maxLines: 4,
                              textInputAction: TextInputAction.newline,
                              decoration: const InputDecoration(
                                labelText: '输入消息',
                                hintText: '询问书架或输入 / 使用「方案」指令',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filled(
                            onPressed: state.occupied ? null : _send,
                            tooltip: '发送消息',
                            icon: const Icon(Icons.arrow_upward),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 对话中的建议预览与审批列表共用同一张卡。
class _BatchCardView extends StatelessWidget {
  const _BatchCardView({
    required this.message,
    required this.interactive,
    required this.onOpen,
    required this.onDismiss,
  });

  final AiShelfMessage message;
  final bool interactive;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final card = message.card!;
    final (statusLabel, statusColor) = switch (card.status) {
      AiCardStatus.pending => (
        card.needsApproval ? '待审批' : '无需修改',
        scheme.primary,
      ),
      AiCardStatus.applied => ('已应用', Colors.green),
      AiCardStatus.dismissed => ('已跳过', scheme.outline),
    };
    final changed = card.changedItems;
    final preview = changed.take(3).toList();
    final missing = card.rangeEnd - card.rangeStart + 1 - card.items.length;
    final summary = card.status == AiCardStatus.applied
        ? '已应用 ${card.appliedCount} 本'
              '${card.skippedCount > 0 ? '，跳过或失败 ${card.skippedCount} 本' : ''}'
              '；建议修改 ${changed.length} 本'
        : changed.isEmpty
        ? '本批无需修改'
        : '建议修改 ${changed.length} 本'
              '${missing > 0 ? '，$missing 本未获建议' : ''}';
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: interactive && card.needsApproval ? onOpen : null,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.category_outlined,
                    size: 18,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${card.planTitle} · 第 ${card.batchIndex}/${card.batchCount} 批'
                      '（第 ${card.rangeStart}–${card.rangeEnd} 本）',
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      statusLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: statusColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(summary, style: theme.textTheme.bodySmall),
              if (preview.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final item in preview)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '《${item.title}》 ${item.changeDescriptions.join('；')}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                if (changed.length > preview.length)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '… 还有 ${changed.length - preview.length} 本',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
              ],
              if (interactive && card.needsApproval) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const ValueKey('ai-card-dismiss'),
                        onPressed: onDismiss,
                        child: const Text('暂不应用'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('ai-card-apply'),
                        onPressed: onOpen,
                        child: const Text('查看并应用'),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

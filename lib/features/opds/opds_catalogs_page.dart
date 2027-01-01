/// OPDS 书源管理页：列表展示 + 新增 / 编辑 / 删除 + 进入浏览。
library;

import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_dialog.dart';
import '../../app/theme/motion.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme/layout.dart';
import '../../core/widgets/app_menu.dart';
import '../../core/widgets/empty_state.dart';
import 'opds_browser_page.dart';
import 'opds_client.dart';
import 'opds_models.dart';
import 'opds_store.dart';

/// OPDS 书源管理页（从书架「⋯ → OPDS 书源」或设置「数据 → OPDS 书源」进入）。
class OpdsCatalogsPage extends ConsumerWidget {
  const OpdsCatalogsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncServers = ref.watch(opdsServersProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('OPDS 书源'),
        actions: [
          IconButton(
            key: const ValueKey('opds-add-server'),
            tooltip: '添加书源',
            icon: const Icon(Icons.add_rounded),
            onPressed: () => unawaited(_showEditor(context, ref)),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kContentMaxWidth),
          child: asyncServers.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => EmptyState(
              icon: Icons.error_outline,
              title: '读取书源失败',
              message: '$e',
              actionLabel: '重试',
              onAction: () => ref.invalidate(opdsServersProvider),
            ),
            data: (servers) {
              if (servers.isEmpty) {
                return EmptyState(
                  icon: Icons.public_outlined,
                  title: '还没有 OPDS 书源',
                  message:
                      '添加兼容 OPDS 1.2 / 2.0 的书源（如 Calibre、Komga、Kavita 或 Z-Library OPDS 代理），即可搜索并下载书籍到书架。',
                  actionLabel: '添加书源',
                  onAction: () => unawaited(_showEditor(context, ref)),
                );
              }
              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                itemCount: servers.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final server = servers[index];
                  return _OpdsServerCard(
                    server: server,
                    onTap: () => _openBrowser(context, server),
                    onEdit: () =>
                        unawaited(_showEditor(context, ref, initial: server)),
                    onDelete: () =>
                        unawaited(_confirmDelete(context, ref, server)),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  void _openBrowser(BuildContext context, OpdsServer server) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => OpdsBrowserPage(server: server)),
    );
  }

  Future<void> _showEditor(
    BuildContext context,
    WidgetRef ref, {
    OpdsServer? initial,
  }) async {
    final result = await showDialog<_OpdsServerDraft>(
      context: context,
      animationStyle: kSmoothSheetAnimation,
      builder: (_) => _OpdsServerDialog(initial: initial),
    );
    if (result == null) return;
    try {
      await ref
          .read(opdsServersProvider.notifier)
          .upsert(
            id: initial?.id,
            name: result.name,
            url: result.url,
            username: result.username,
            password: result.password,
          );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              initial == null
                  ? '已添加书源「${result.name}」'
                  : '已更新书源「${result.name}」',
            ),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    OpdsServer server,
  ) async {
    final confirmed = await showAppConfirmDialog(
      context: context,
      title: '删除书源',
      message: '确定删除「${server.name}」吗？已下载到书架的书籍不会受影响。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed) return;
    await ref.read(opdsServersProvider.notifier).remove(server.id);
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已删除书源「${server.name}」')));
    }
  }
}

class _OpdsServerCard extends StatelessWidget {
  const _OpdsServerCard({
    required this.server,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  final OpdsServer server;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
          child: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Icon(
                    Icons.library_books_outlined,
                    color: scheme.primary,
                    size: 22,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            server.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (server.hasAuth) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.lock_outline,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      server.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              AppPopupMenuButton<String>(
                tooltip: '更多',
                icon: const Icon(Icons.more_vert),
                onSelected: (value) {
                  if (value == 'edit') {
                    onEdit();
                  } else if (value == 'delete') {
                    onDelete();
                  }
                },
                items: const [
                  AppMenuOption<String>(
                    value: 'edit',
                    label: '编辑',
                    icon: Icons.edit_outlined,
                  ),
                  AppMenuOption<String>(
                    value: 'delete',
                    label: '删除',
                    icon: Icons.delete_outline,
                    destructive: true,
                    dividerBefore: true,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OpdsServerDraft {
  const _OpdsServerDraft({
    required this.name,
    required this.url,
    this.username,
    this.password,
  });

  final String name;
  final String url;
  final String? username;

  /// null = 保持原密码；'' = 清除密码；非空 = 写入新密码。
  final String? password;
}

class _OpdsServerDialog extends StatefulWidget {
  const _OpdsServerDialog({this.initial});

  final OpdsServer? initial;

  @override
  State<_OpdsServerDialog> createState() => _OpdsServerDialogState();
}

class _OpdsServerDialogState extends State<_OpdsServerDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _url;
  late final TextEditingController _username;
  late final TextEditingController _password;
  bool _obscure = true;
  bool _clearPassword = false;

  @override
  void initState() {
    super.initState();
    final init = widget.initial;
    _name = TextEditingController(text: init?.name ?? '');
    _url = TextEditingController(text: init?.url ?? '');
    _username = TextEditingController(text: init?.username ?? '');
    _password = TextEditingController();
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final rawUrl = _url.text.trim();
    final name = _name.text.trim().isEmpty
        ? (Uri.tryParse(rawUrl)?.host ?? rawUrl)
        : _name.text.trim();
    final user = _username.text.trim();

    String? password;
    if (_clearPassword) {
      password = '';
    } else if (_password.text.isNotEmpty) {
      password = _password.text;
    } else if (widget.initial == null) {
      password = '';
    }

    Navigator.of(context).pop(
      _OpdsServerDraft(
        name: name,
        url: rawUrl,
        username: user.isEmpty ? null : user,
        password: password,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.initial != null;
    final hasSavedPassword =
        (widget.initial?.hasPassword ?? false) && !_clearPassword;
    final scheme = Theme.of(context).colorScheme;

    return AlertDialog(
      title: Text(isEdit ? '编辑 OPDS 书源' : '添加 OPDS 书源'),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '支持 OPDS 1.2 (Atom XML) 与 OPDS 2.0 (JSON)，可连接自建 Calibre、Komga、Kavita 或 Z-Library OPDS 代理。',
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _name,
                decoration: appInputDecoration(
                  context,
                  labelText: '名称',
                  hintText: '例如：我的书库 / Z-Lib',
                ),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _url,
                decoration: appInputDecoration(
                  context,
                  labelText: 'OPDS 地址',
                  hintText: 'http://192.168.1.2:8080/opds',
                ),
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                validator: (value) => validateOpdsUrl(value ?? ''),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _username,
                decoration: appInputDecoration(
                  context,
                  labelText: '用户名（可选）',
                  hintText: '不需要认证可留空',
                ),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _password,
                obscureText: _obscure,
                onChanged: (v) {
                  if (v.isNotEmpty && _clearPassword) {
                    setState(() => _clearPassword = false);
                  }
                },
                decoration: appInputDecoration(
                  context,
                  labelText: '密码 / Token（可选）',
                  hintText: hasSavedPassword ? '已保存密码，留空保持不变' : '不需要认证可留空',
                  suffixIcon: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (hasSavedPassword)
                        IconButton(
                          tooltip: '清除已保存密码',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () => setState(() {
                            _clearPassword = true;
                            _password.clear();
                          }),
                        ),
                      IconButton(
                        tooltip: _obscure ? '显示密码' : '隐藏密码',
                        icon: Icon(
                          _obscure
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 18,
                        ),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ],
                  ),
                ),
                onFieldSubmitted: (_) => _submit(),
              ),
              if (_clearPassword)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '保存后将清除原有密码',
                    style: TextStyle(fontSize: 12, color: scheme.error),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: Text(isEdit ? '保存' : '添加')),
      ],
    );
  }
}

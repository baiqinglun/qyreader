/// 火山引擎云端凭据配置卡（AppID / Access Token / Cluster）。
///
/// 凭据存 flutter_secure_storage（`VolcengineTtsCredentials`，不进明文 prefs）；
/// 保存后下一次「开始朗读」生效（控制器每次 start 重新读凭据）。
library;

import 'package:flutter/material.dart';

import '../../../app/theme/reading_theme.dart';
import 'volcengine_tts_client.dart';

/// 火山引擎云端凭据配置卡。
class VolcengineKeyCard extends StatefulWidget {
  /// 构造。
  const VolcengineKeyCard({required this.theme, super.key});

  /// 阅读主题（配色跟随）。
  final ReadingTheme theme;

  @override
  State<VolcengineKeyCard> createState() => _VolcengineKeyCardState();
}

class _VolcengineKeyCardState extends State<VolcengineKeyCard> {
  final TextEditingController _appIdController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();
  final TextEditingController _clusterController = TextEditingController(
    text: kVolcengineDefaultCluster,
  );
  final VolcengineTtsCredentials _credentials = VolcengineTtsCredentials();
  bool _configured = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final config = await _credentials.read();
    if (!mounted) return;
    setState(() {
      _configured = config != null;
      if (config != null) {
        _appIdController.text = config.appId;
        _clusterController.text = config.cluster;
      }
    });
  }

  Future<void> _save() async {
    final appId = _appIdController.text.trim();
    final token = _tokenController.text.trim();
    final cluster = _clusterController.text.trim();
    if (appId.isEmpty || token.isEmpty || _busy) {
      if (mounted && (appId.isEmpty || token.isEmpty)) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(content: Text('请填写 AppID 和 Access Token')),
          );
      }
      return;
    }
    setState(() => _busy = true);
    await _credentials.save(
      VolcengineTtsConfig(
        appId: appId,
        token: token,
        cluster: cluster.isEmpty ? kVolcengineDefaultCluster : cluster,
      ),
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _configured = true;
      _tokenController.clear();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已保存火山引擎凭据，下次开始朗读生效')),
    );
  }

  Future<void> _clear() async {
    if (_busy) return;
    setState(() => _busy = true);
    await _credentials.clear();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _configured = false;
      _appIdController.clear();
      _tokenController.clear();
      _clusterController.text = kVolcengineDefaultCluster;
    });
  }

  @override
  void dispose() {
    _appIdController.dispose();
    _tokenController.dispose();
    _clusterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fg = widget.theme.chromeForeground;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.vpn_key_rounded,
                size: 16,
                color: _configured
                    ? widget.theme.accent
                    : fg.withValues(alpha: 0.5),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _configured
                      ? '火山引擎凭据已配置'
                      : '还没有配置凭据（火山引擎豆包语音控制台获取）',
                  style: TextStyle(
                    color: fg.withValues(alpha: 0.75),
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('volcengine-appid-field'),
            controller: _appIdController,
            autocorrect: false,
            enableSuggestions: false,
            style: TextStyle(color: fg, fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'AppID',
              hintStyle: TextStyle(
                color: fg.withValues(alpha: 0.35),
                fontSize: 13,
              ),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('volcengine-token-field'),
            controller: _tokenController,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            style: TextStyle(color: fg, fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              hintText: _configured ? '粘贴新 Access Token（留空不改则无需重填）' : '粘贴 Access Token',
              hintStyle: TextStyle(
                color: fg.withValues(alpha: 0.35),
                fontSize: 13,
              ),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('volcengine-cluster-field'),
            controller: _clusterController,
            autocorrect: false,
            enableSuggestions: false,
            style: TextStyle(color: fg, fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Cluster（默认 volcano_tts）',
              hintStyle: TextStyle(
                color: fg.withValues(alpha: 0.35),
                fontSize: 13,
              ),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              FilledButton.tonal(
                key: const ValueKey('volcengine-key-save'),
                onPressed: _busy ? null : _save,
                child: const Text('保存'),
              ),
              const SizedBox(width: 8),
              if (_configured)
                TextButton(
                  key: const ValueKey('volcengine-key-clear'),
                  onPressed: _busy ? null : _clear,
                  child: const Text('清除'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

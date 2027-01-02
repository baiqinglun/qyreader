import '../../app/theme/motion.dart';
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/widgets/app_menu.dart';
import '../../core/widgets/app_switch.dart';

/// 阅读器键盘、鼠标滚轮和 Android 音量键翻页；设置保存在本机。
class ReaderInput extends StatefulWidget {
  const ReaderInput({
    required this.child,
    required this.previous,
    required this.next,
    this.wheelEnabled = true,
    super.key,
  });
  final Widget child;
  final VoidCallback previous;
  final VoidCallback next;
  final bool wheelEnabled;
  @override
  State<ReaderInput> createState() => ReaderInputState();
}

class ReaderInputState extends State<ReaderInput> {
  static const MethodChannel _volumeChannel = MethodChannel(
    'qyreader/volume_keys',
  );

  int _previous = LogicalKeyboardKey.arrowLeft.keyId;
  int _next = LogicalKeyboardKey.arrowRight.keyId;
  bool _wheel = true;
  bool _volumeKeys = false;
  DateTime _lastWheel = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _volumeChannel.setMethodCallHandler(_handleVolumeCall);
    _load();
  }

  @override
  void dispose() {
    _volumeChannel.setMethodCallHandler(null);
    unawaited(_syncVolumeEnabled(false));
    super.dispose();
  }

  Future<void> _handleVolumeCall(MethodCall call) async {
    if (call.method != 'volumeKey' || !_volumeKeys || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (call.arguments == 'up') {
      widget.previous();
    } else if (call.arguments == 'down') {
      widget.next();
    }
  }

  Future<void> _syncVolumeEnabled(bool enabled) async {
    try {
      await _volumeChannel.invokeMethod<void>('setEnabled', enabled);
    } on MissingPluginException {
      // 非 Android / 测试环境无此通道。
    } catch (_) {}
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final volume = prefs.getBool('reader.key.volume') ?? false;
    setState(() {
      _previous =
          prefs.getInt('reader.key.previous') ??
          LogicalKeyboardKey.arrowLeft.keyId;
      _next =
          prefs.getInt('reader.key.next') ??
          LogicalKeyboardKey.arrowRight.keyId;
      _wheel = prefs.getBool('reader.mouse.wheel') ?? true;
      _volumeKeys = volume;
    });
    unawaited(_syncVolumeEnabled(volume));
  }

  Future<void> configure() async {
    var previous = _previous;
    var next = _next;
    var wheel = _wheel;
    var volumeKeys = _volumeKeys;
    if (!mounted) return;
    final result = await showDialog<bool>(
      context: context,
      animationStyle: kSmoothSheetAnimation,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          Future<void> record(bool isPrevious) async {
            final key = await showDialog<LogicalKeyboardKey>(
              context: context,
              animationStyle: kSmoothSheetAnimation,
              builder: (ctx) => AlertDialog(
                title: Text(isPrevious ? '设置上一页按键' : '设置下一页按键'),
                content: Focus(
                  autofocus: true,
                  onKeyEvent: (node, event) {
                    if (event is KeyDownEvent) {
                      Navigator.pop(ctx, event.logicalKey);
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: const Text('请按下一个按键'),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消'),
                  ),
                ],
              ),
            );
            if (key == null || !context.mounted) return;
            if (key.keyId == (isPrevious ? next : previous)) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('上一页和下一页不能使用同一个按键')));
              return;
            }
            setDialogState(() {
              if (isPrevious) {
                previous = key.keyId;
              } else {
                next = key.keyId;
              }
            });
          }

          String label(int id) =>
              LogicalKeyboardKey.findKeyByKeyId(id)?.keyLabel ?? '按键 $id';
          return AlertDialog(
            title: const Text('翻页按键设置'),
            content: SizedBox(
              width: 300,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AppMenuItemButton(
                    label: '上一页',
                    subtitle: label(previous),
                    trailing: const Icon(Icons.edit_outlined, size: 18),
                    onTap: () => record(true),
                  ),
                  const SizedBox(height: 2),
                  AppMenuItemButton(
                    label: '下一页',
                    subtitle: label(next),
                    trailing: const Icon(Icons.edit_outlined, size: 18),
                    onTap: () => record(false),
                  ),
                  const SizedBox(height: 6),
                  AppSwitchListTile(
                    key: const ValueKey('reader-input-volume-switch'),
                    title: const Text('音量键翻页'),
                    subtitle: const Text('仅在阅读页生效（Android）'),
                    value: volumeKeys,
                    onChanged: (v) => setDialogState(() => volumeKeys = v),
                  ),
                  AppSwitchListTile(
                    title: const Text('鼠标滚轮翻页'),
                    value: wheel,
                    onChanged: (v) => setDialogState(() => wheel = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    if (result != true) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('reader.key.previous', previous);
    await prefs.setInt('reader.key.next', next);
    await prefs.setBool('reader.mouse.wheel', wheel);
    await prefs.setBool('reader.key.volume', volumeKeys);
    await _load();
  }

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: true,
    onKeyEvent: (node, event) {
      if (event is! KeyDownEvent || ModalRoute.of(context)?.isCurrent != true) {
        return KeyEventResult.ignored;
      }
      if (event.logicalKey.keyId == _previous) {
        widget.previous();
        return KeyEventResult.handled;
      }
      if (event.logicalKey.keyId == _next) {
        widget.next();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: Listener(
      onPointerSignal: (event) {
        if (!widget.wheelEnabled ||
            !_wheel ||
            event is! PointerScrollEvent ||
            ModalRoute.of(context)?.isCurrent != true ||
            event.scrollDelta.dy == 0) {
          return;
        }
        final now = DateTime.now();
        if (now.difference(_lastWheel).inMilliseconds < 350) return;
        _lastWheel = now;
        if (event.scrollDelta.dy > 0) {
          widget.next();
        } else {
          widget.previous();
        }
      },
      child: widget.child,
    ),
  );
}

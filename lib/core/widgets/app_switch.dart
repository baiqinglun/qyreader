import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 受控二态开关。拖动仅预览，松手后由父组件确认新值。
class AppSwitch extends StatefulWidget {
  const AppSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.activeTrackColor,
    this.activeColor,
    this.semanticLabel,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? activeTrackColor;
  final Color? activeColor;
  final String? semanticLabel;

  @override
  State<AppSwitch> createState() => _AppSwitchState();
}

const _width = 42.0;
const _height = 24.0;
const _travel = _width - _height;

class _AppSwitchState extends State<AppSwitch>
    with SingleTickerProviderStateMixin {
  late final _position = AnimationController(
    vsync: this,
    value: widget.value ? 1 : 0,
    duration: const Duration(milliseconds: 190),
  );
  bool _dragging = false;
  bool _focus = false;
  bool _hover = false;

  void _settle() {
    _dragging = false;
    _position.animateTo(widget.value ? 1 : 0, curve: Curves.easeOutCubic);
  }

  @override
  void didUpdateWidget(AppSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value || widget.onChanged == null) {
      _settle();
    }
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  void _toggle() => widget.onChanged?.call(!widget.value);

  void _endDrag(DragEndDetails details) {
    if (!_dragging) return;
    final next = _position.value >= .5;
    _settle();
    if (next != widget.value) widget.onChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final enabled = widget.onChanged != null;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final active = widget.activeTrackColor ?? colors.primary;
    return Semantics(
      label: widget.semanticLabel,
      toggled: widget.value,
      enabled: enabled,
      onTap: enabled ? _toggle : null,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              if (enabled) _toggle();
              return null;
            },
          ),
        },
        child: Listener(
          // 已获胜的拖动手势在指针被取消时也可能收到 onEnd。
          onPointerCancel: (_) {
            if (_dragging) _settle();
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTap: enabled ? _toggle : null,
            dragStartBehavior: DragStartBehavior.down,
            onHorizontalDragStart: !enabled
                ? null
                : (_) {
                    _position.stop();
                    _dragging = true;
                  },
            onHorizontalDragUpdate: !enabled
                ? null
                : (details) {
                    if (_dragging) {
                      _position.value +=
                          details.delta.dx / (rtl ? -_travel : _travel);
                    }
                  },
            onHorizontalDragCancel: enabled ? _settle : null,
            onHorizontalDragEnd: enabled ? _endDrag : null,
            child: Opacity(
              opacity: enabled ? 1 : .38,
              child: CustomPaint(
                size: const Size(54, 48),
                painter: _SwitchPainter(_position, (
                  rtl: rtl,
                  active: active,
                  thumb: widget.activeColor ?? colors.onPrimary,
                  inactive: Color.alphaBlend(
                    colors.onSurface.withValues(
                      alpha: colors.brightness == Brightness.dark ? .32 : .27,
                    ),
                    colors.surface,
                  ),
                  ring: enabled && (_focus || _hover)
                      ? active.withValues(alpha: _focus ? .9 : .28)
                      : null,
                )),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SwitchPainter extends CustomPainter {
  _SwitchPainter(this.position, this.style) : super(repaint: position);

  final Animation<double> position;
  final ({bool rtl, Color active, Color inactive, Color thumb, Color? ring})
  style;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final track = RRect.fromRectAndRadius(
      Rect.fromCenter(center: center, width: _width, height: _height),
      const Radius.circular(_height / 2),
    );
    final t = position.value;
    if (style.ring case final ring?) {
      canvas.drawRRect(
        track.inflate(3),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = ring,
      );
    }
    canvas.drawRRect(
      track,
      Paint()..color = Color.lerp(style.inactive, style.active, t)!,
    );
    final thumb = center.translate((style.rtl ? .5 - t : t - .5) * _travel, 0);
    canvas.drawCircle(
      thumb.translate(0, 1),
      9,
      Paint()
        ..color = Colors.black26
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2),
    );
    canvas.drawCircle(
      thumb,
      9,
      Paint()..color = Color.lerp(Colors.white, style.thumb, t)!,
    );
  }

  @override
  bool shouldRepaint(_SwitchPainter oldDelegate) =>
      oldDelegate.position != position || oldDelegate.style != style;
}

/// 整行可切换，保留滑块拖动，键盘和读屏只聚焦一次。
class AppSwitchListTile extends StatelessWidget {
  const AppSwitchListTile({
    super.key,
    required this.value,
    required this.onChanged,
    required this.title,
    this.subtitle,
    this.contentPadding,
    this.activeTrackColor,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget title;
  final Widget? subtitle;
  final EdgeInsetsGeometry? contentPadding;
  final Color? activeTrackColor;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: ListTile(
        title: title,
        subtitle: subtitle,
        contentPadding: contentPadding,
        enabled: onChanged != null,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        trailing: ExcludeFocus(
          child: AppSwitch(
            value: value,
            onChanged: onChanged,
            activeTrackColor: activeTrackColor,
          ),
        ),
      ),
    );
  }
}

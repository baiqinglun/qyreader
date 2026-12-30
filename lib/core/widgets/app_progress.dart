import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A null value indicates ongoing work with no known completion fraction.
class AppProgressBar extends StatelessWidget {
  const AppProgressBar({
    super.key,
    this.value,
    this.minHeight,
    this.color,
    this.backgroundColor,
    this.borderRadius,
    this.semanticsLabel,
    this.semanticsValue,
  }) : assert(minHeight == null || minHeight > 0);

  final double? value;
  final double? minHeight;
  final Color? color;
  final Color? backgroundColor;
  final BorderRadiusGeometry? borderRadius;
  final String? semanticsLabel;
  final String? semanticsValue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final defaults = ProgressIndicatorTheme.of(context);
    final direction = Directionality.of(context);
    final reduced = MediaQuery.disableAnimationsOf(context);
    final fraction = value?.clamp(0.0, 1.0);
    final active = color ?? defaults.color ?? theme.colorScheme.primary;
    final track =
        backgroundColor ??
        defaults.linearTrackColor ??
        theme.colorScheme.surfaceContainerHighest;
    final height = minHeight ?? defaults.linearMinHeight ?? 4;
    final radius = borderRadius?.resolve(direction);

    Widget bar(double? progress, [Animation<double>? phase]) => CustomPaint(
      painter: _ProgressPainter(
        active,
        track,
        radius,
        direction,
        progress,
        phase,
      ),
    );

    return Semantics(
      label: semanticsLabel,
      value:
          semanticsValue ??
          (fraction == null ? null : '${(fraction * 100).round()}%'),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: height,
          minWidth: double.infinity,
        ),
        child: fraction == null
            ? reduced
                  ? bar(null)
                  : _Sweep(builder: (phase) => bar(null, phase))
            : TweenAnimationBuilder<double>(
                tween: Tween(begin: fraction, end: fraction),
                duration: reduced
                    ? Duration.zero
                    : const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                builder: (_, current, _) => bar(reduced ? fraction : current),
              ),
      ),
    );
  }
}

class _Sweep extends StatefulWidget {
  const _Sweep({required this.builder});
  final Widget Function(Animation<double>) builder;

  @override
  State<_Sweep> createState() => _SweepState();
}

class _SweepState extends State<_Sweep> with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  )..repeat();

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: widget.builder(_phase));
}

class _ProgressPainter extends CustomPainter {
  _ProgressPainter(
    this.active,
    this.track,
    this.radius,
    this.direction,
    this.value,
    this.phase,
  ) : super(repaint: phase);

  final Color active;
  final Color track;
  final BorderRadius? radius;
  final TextDirection direction;
  final double? value;
  final Animation<double>? phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final corners = radius ?? BorderRadius.circular(size.height / 2);
    canvas.drawRRect(
      corners.toRRect(Offset.zero & size),
      Paint()..color = track,
    );
    double start = 0;
    double end = value ?? 0;
    if (value == null) {
      final t = phase?.value ?? 0.5;
      final center = 1.2 * t - 0.1;
      final half = 0.1 + 0.12 * math.sin(math.pi * t);
      start = math.max(0, center - half);
      end = math.min(1, center + half);
    }
    if (end <= start) return;
    if (direction == TextDirection.rtl) {
      (start, end) = (1 - end, 1 - start);
    }
    final fill = Rect.fromLTRB(
      start * size.width,
      0,
      end * size.width,
      size.height,
    );
    canvas.drawRRect(corners.toRRect(fill), Paint()..color = active);
  }

  @override
  bool shouldRepaint(_ProgressPainter old) =>
      old.value != value ||
      old.phase != phase ||
      old.direction != direction ||
      old.radius != radius ||
      old.active != active ||
      old.track != track;
}

/// Install on ThemeData.sliderTheme. Slider retains gestures, focus and semantics.
SliderThemeData appSliderTheme(ColorScheme scheme) => SliderThemeData(
  trackHeight: 5,
  activeTrackColor: scheme.primary,
  inactiveTrackColor: scheme.onSurface.withValues(
    alpha: scheme.brightness == Brightness.dark ? 0.22 : 0.13,
  ),
  trackShape: const _AppTrack(),
  thumbShape: _AppThumb(scheme.surface),
  overlayShape: const RoundSliderOverlayShape(overlayRadius: 24),
  tickMarkShape: SliderTickMarkShape.noTickMark,
);

class _AppTrack extends SliderTrackShape with BaseSliderTrackShape {
  const _AppTrack();

  @override
  bool get isRounded => true;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (rect.isEmpty) return;
    final rtl = textDirection == TextDirection.rtl;
    final origin = rtl ? rect.right : rect.left;
    final edge = rtl ? rect.left : rect.right;
    final thumb = thumbCenter.dx.clamp(rect.left, rect.right);
    final radius = Radius.circular(rect.height / 2);
    void segment(double from, double to, Color? disabled, Color? enabled) {
      final color = Color.lerp(disabled, enabled, enableAnimation.value);
      if (color == null || from == to) return;
      final bounds = Rect.fromPoints(
        Offset(from, rect.top),
        Offset(to, rect.bottom),
      );
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(bounds, radius),
        Paint()..color = color,
      );
    }

    segment(
      thumb,
      edge,
      sliderTheme.disabledInactiveTrackColor,
      sliderTheme.inactiveTrackColor,
    );
    if (secondaryOffset != null) {
      final x = secondaryOffset.dx.clamp(rect.left, rect.right);
      if (rtl ? x < thumb : x > thumb) {
        segment(
          thumb,
          x,
          sliderTheme.disabledSecondaryActiveTrackColor,
          sliderTheme.secondaryActiveTrackColor,
        );
      }
    }
    segment(
      origin,
      thumb,
      sliderTheme.disabledActiveTrackColor,
      sliderTheme.activeTrackColor,
    );
  }
}

class _AppThumb extends SliderComponentShape {
  const _AppThumb(this.surface);
  final Color surface;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      const Size.square(20);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final radius = 9 + 1.5 * activationAnimation.value;
    final color = Color.lerp(
      sliderTheme.disabledThumbColor,
      sliderTheme.thumbColor,
      enableAnimation.value,
    )!;
    final canvas = context.canvas;
    if (enableAnimation.value > 0) {
      canvas.drawShadow(
        Path()..addOval(Rect.fromCircle(center: center, radius: radius)),
        Colors.black.withValues(alpha: 0.28 * enableAnimation.value),
        2,
        false,
      );
    }
    canvas.drawCircle(center, radius, Paint()..color = surface);
    canvas.drawCircle(center, radius - 2, Paint()..color = color);
  }
}

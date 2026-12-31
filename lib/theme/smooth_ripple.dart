import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Material's Android wave ([InkSparkle]) without its sparkle: the same soft circle, size and timing,
/// but no noise along its edge, which reads as pixels over our dark pages. The app's theme uses it for
/// every ink splash.
class SmoothRipple extends InteractiveInkFeature {
  SmoothRipple({
    required super.controller,
    required super.referenceBox,
    required super.color,
    required this._position,
    required this._textDirection,
    bool containedInkWell = false,
    RectCallback? rectCallback,
    BorderRadius? borderRadius,
    super.customBorder,
    double? radius,
    super.onRemoved,
  }) : _borderRadius = borderRadius ?? BorderRadius.zero,
       _clip = rectCallback ?? (containedInkWell ? (() => Offset.zero & referenceBox.size) : null),
       _targetRadius =
           (radius ?? (rectCallback?.call().size ?? referenceBox.size).bottomRight(Offset.zero).distance / 2) * 2.3 {
    controller.addInkFeature(this);
    _animation = AnimationController(duration: duration, vsync: controller.vsync)
      ..addListener(controller.markNeedsPaint)
      ..addStatusListener((status) {
        if (status.isCompleted) dispose();
      })
      ..forward();
  }

  static const InteractiveInkFeatureFactory splashFactory = _SmoothRippleFactory();

  /// [InkSparkle]'s: it plays to its end whatever the finger does.
  static const duration = Duration(milliseconds: 617);

  final Offset _position;
  final BorderRadius _borderRadius;
  final TextDirection _textDirection;
  final RectCallback? _clip;
  final double _targetRadius;
  late final AnimationController _animation;

  /// The circle grows over the first three quarters...
  static double _growth(double t) => Curves.fastOutSlowIn.transform((t / .75).clamp(0.0, 1.0));

  /// ...while it fades in at once and out over the last three fifths.
  static double _alpha(double t) => t < .13 ? t / .13 : (t <= .4 ? 1 : 1 - (t - .4) / .6);

  /// The edge: full at half the radius, gone at one and a half, eased at both ends (GLSL's smoothstep).
  static const _steps = 16;
  static final _stops = [0.0, for (var i = 0; i <= _steps; i++) (.5 + i / _steps) / 1.5];
  static final _fade = [1.0, for (var i = 0; i <= _steps; i++) 1 - (i / _steps) * (i / _steps) * (3 - 2 * i / _steps)];

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  void paintFeature(Canvas canvas, Matrix4 transform) {
    final growth = _growth(_animation.value);
    final radius = _targetRadius * growth * 1.5;
    if (radius <= 0) return;
    canvas.save();
    canvas.transform(transform.storage);
    if (_clip?.call() case final rect?) {
      if (customBorder case final border?) {
        canvas.clipPath(border.getOuterPath(rect, textDirection: _textDirection));
      } else if (_borderRadius != BorderRadius.zero) {
        canvas.clipRRect(_borderRadius.toRRect(rect));
      } else {
        canvas.clipRect(rect);
      }
    }
    // It drifts to the middle over the first half of its growth.
    final center = Offset.lerp(_position, referenceBox.size.center(Offset.zero), math.min(growth * 2, 1))!;
    final alpha = color.a * _alpha(_animation.value);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = ui.Gradient.radial(center, radius, [
          for (final f in _fade) color.withValues(alpha: alpha * f),
        ], _stops),
    );
    canvas.restore();
  }
}

class _SmoothRippleFactory extends InteractiveInkFeatureFactory {
  const _SmoothRippleFactory();

  @override
  InteractiveInkFeature create({
    required MaterialInkController controller,
    required RenderBox referenceBox,
    required Offset position,
    required Color color,
    required TextDirection textDirection,
    bool containedInkWell = false,
    RectCallback? rectCallback,
    BorderRadius? borderRadius,
    ShapeBorder? customBorder,
    double? radius,
    VoidCallback? onRemoved,
  }) => SmoothRipple(
    controller: controller,
    referenceBox: referenceBox,
    position: position,
    color: color,
    textDirection: textDirection,
    containedInkWell: containedInkWell,
    rectCallback: rectCallback,
    borderRadius: borderRadius,
    customBorder: customBorder,
    radius: radius,
    onRemoved: onRemoved,
  );
}

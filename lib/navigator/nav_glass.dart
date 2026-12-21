import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Apple's Liquid Glass, as Navigator draws it: what's behind is blurred and
/// made a little brighter and more colourful, a faint white tint sits on top,
/// and a thin rim catches light on the top-left and bottom-right edges.
///
/// [shape] is a circle when [radius] is null, else a rounded rectangle.
class NavGlass extends StatelessWidget {
  final Widget child;
  final double? radius;
  final double blur;

  /// White over the glass. Higher for something that must read over video.
  final double tint;

  /// Solid white instead of glass: an "on" button (subtitles showing).
  final bool filled;
  final bool shadow;

  /// Fades the blur with the pop-up it belongs to, so closing never leaves a
  /// blurred square behind.
  final Animation<double>? fade;

  const NavGlass({
    super.key,
    required this.child,
    this.radius,
    this.blur = 14,
    this.tint = 0.12,
    this.filled = false,
    this.shadow = true,
    this.fade,
  });

  static final _vivid = ColorFilter.matrix(_saturate(1.5, 1.06));

  static List<double> _saturate(double s, double b) {
    const r = 0.2126, g = 0.7152, bl = 0.0722;
    final i = 1 - s;
    return [
      (r * i + s) * b, g * i * b, bl * i * b, 0, 0, //
      r * i * b, (g * i + s) * b, bl * i * b, 0, 0, //
      r * i * b, g * i * b, (bl * i + s) * b, 0, 0, //
      0, 0, 0, 1, 0,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final circle = radius == null;
    final border = circle ? null : BorderRadius.circular(radius!);
    Widget glass(double strength) {
      final s = blur * strength;
      return Stack(
        fit: StackFit.passthrough,
        children: [
          if (!filled)
            Positioned.fill(
              child: BackdropFilter(
                enabled: s > 0.5,
                filter: ui.ImageFilter.compose(
                  outer: ui.ImageFilter.blur(sigmaX: s, sigmaY: s, tileMode: TileMode.mirror),
                  inner: _vivid,
                ),
                child: const SizedBox.expand(),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              shape: circle ? BoxShape.circle : BoxShape.rectangle,
              borderRadius: border,
              color: filled ? Colors.white : null,
              gradient: filled
                  ? null
                  : LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Colors.white.withValues(alpha: tint + 0.07),
                        Colors.white.withValues(alpha: tint * 0.55),
                        Colors.white.withValues(alpha: tint + 0.02),
                      ],
                      stops: const [0, 0.55, 1],
                    ),
            ),
            child: CustomPaint(
              foregroundPainter: filled ? null : _Rim(circle: circle, radius: radius ?? 0),
              child: child,
            ),
          ),
        ],
      );
    }

    final body = fade == null
        ? glass(1)
        : AnimatedBuilder(animation: fade!, builder: (_, _) => glass(fade!.value.clamp(0.0, 1.0)));

    return DecoratedBox(
      decoration: BoxDecoration(
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: border,
        boxShadow: shadow
            ? const [BoxShadow(color: Color(0x38000000), blurRadius: 24, offset: Offset(0, 8))]
            : null,
      ),
      child: circle
          ? ClipOval(child: body)
          : ClipRRect(borderRadius: border!, child: body),
    );
  }
}

/// The light-catching edge: bright where light would hit (top-left), a
/// second glint bottom-right, nearly clear at the sides.
class _Rim extends CustomPainter {
  final bool circle;
  final double radius;
  const _Rim({required this.circle, required this.radius});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..shader = SweepGradient(
        center: Alignment.center,
        startAngle: 0,
        endAngle: math.pi * 2,
        transform: const GradientRotation(-math.pi / 4),
        colors: const [
          Color(0x26FFFFFF),
          Color(0x59FFFFFF),
          Color(0x1AFFFFFF),
          Color(0x8CFFFFFF),
          Color(0x26FFFFFF),
        ],
        stops: const [0, 0.25, 0.5, 0.75, 1],
      ).createShader(rect);
    final inset = rect.deflate(0.55);
    if (circle) {
      canvas.drawOval(inset, paint);
    } else {
      canvas.drawRRect(RRect.fromRectAndRadius(inset, Radius.circular(radius)), paint);
    }
  }

  @override
  bool shouldRepaint(_Rim old) => old.circle != circle || old.radius != radius;
}

/// A round glass button that sinks under the finger and springs back.
class NavGlassButton extends StatefulWidget {
  final IconData? icon;
  final Widget? child;
  final double size;
  final double? iconSize;
  final bool filled;
  final double tint;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final String? tooltip;
  final Color? iconColor;

  const NavGlassButton({
    super.key,
    this.icon,
    this.child,
    this.size = 44,
    this.iconSize,
    this.filled = false,
    this.tint = 0.12,
    this.onPressed,
    this.onLongPress,
    this.tooltip,
    this.iconColor,
  });

  @override
  State<NavGlassButton> createState() => _NavGlassButtonState();
}

class _NavGlassButtonState extends State<NavGlassButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final glyph = widget.child ??
        Icon(
          widget.icon,
          size: widget.iconSize ?? widget.size * 0.46,
          color: widget.iconColor ?? (widget.filled ? const Color(0xFF111114) : Colors.white),
        );
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onPressed == null
            ? null
            : () {
                HapticFeedback.selectionClick();
                widget.onPressed!();
              },
        onLongPress: widget.onLongPress,
        child: AnimatedScale(
          scale: _down ? 0.9 : 1,
          duration: Duration(milliseconds: _down ? 90 : 320),
          curve: _down ? Curves.easeOut : Curves.elasticOut,
          child: SizedBox.square(
            dimension: widget.size,
            child: NavGlass(
              filled: widget.filled,
              tint: widget.tint,
              child: Center(child: glyph),
            ),
          ),
        ),
      ),
    );
  }
}

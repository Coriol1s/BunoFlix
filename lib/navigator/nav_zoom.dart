import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';

/// A title page that grows out of the poster that was tapped and shrinks
/// back into it, as Navigator's do. Pull down from the top of the page to
/// close it; the iPhone's swipe from the left edge still goes back too.
class NavZoom {
  const NavZoom._();

  static Rect? _rect;
  static DateTime _at = DateTime.fromMillisecondsSinceEpoch(0);

  /// Notes where the card the finger is on sits on screen.
  static void mark(BuildContext context) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return;
    _rect = box.localToGlobal(Offset.zero) & box.size;
    _at = DateTime.now();
  }

  /// The card a page is opening from, if one was just tapped.
  static Rect? take() {
    final r = _rect;
    _rect = null;
    if (r == null || DateTime.now().difference(_at) > const Duration(milliseconds: 900)) {
      return null;
    }
    return r;
  }
}

class NavZoomPage<T> extends Page<T> {
  final Widget child;
  final Rect? origin;

  const NavZoomPage({
    required this.child,
    this.origin,
    super.key,
    super.name,
    super.arguments,
    super.restorationId,
  });

  @override
  Route<T> createRoute(BuildContext context) => _NavZoomRoute<T>(this);
}

class _NavZoomRoute<T> extends PageRoute<T> {
  _NavZoomRoute(NavZoomPage<T> page) : super(settings: page);

  NavZoomPage<T> get _page => settings as NavZoomPage<T>;

  /// While a finger drives the route from the left edge, it slides instead
  /// of zooming, like any iPhone page.
  bool _sliding = false;

  /// 0…1 while the page is pulled down from its top.
  final pull = ValueNotifier<double>(0);

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 430);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 340);

  @override
  bool canTransitionTo(TransitionRoute<dynamic> nextRoute) => false;

  @override
  void dispose() {
    pull.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    return _PullToClose(
      route: this,
      child: Stack(
        children: [
          Positioned.fill(child: _page.child),
          if (!isFirst)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 22,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: (_) => _edgeStart(),
                onHorizontalDragUpdate: (d) => _edgeUpdate(d, MediaQuery.sizeOf(context).width),
                onHorizontalDragEnd: (d) => _edgeEnd(d, MediaQuery.sizeOf(context).width),
                onHorizontalDragCancel: () => _edgeEnd(DragEndDetails(), 1),
              ),
            ),
        ],
      ),
    );
  }

  void _edgeStart() {
    if (!isCurrent || controller!.isAnimating) return;
    _sliding = true;
    navigator?.didStartUserGesture();
  }

  void _edgeUpdate(DragUpdateDetails d, double width) {
    if (!_sliding) return;
    controller!.value -= d.delta.dx / width;
  }

  void _edgeEnd(DragEndDetails d, double width) {
    if (!_sliding) return;
    final v = d.velocity.pixelsPerSecond.dx;
    final close = v > 600 || (v > -600 && controller!.value < 0.6);
    if (close) {
      navigator?.pop();
    } else {
      controller!.forward().whenComplete(() => _sliding = false);
    }
    navigator?.didStopUserGesture();
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return AnimatedBuilder(
      animation: Listenable.merge([animation, pull]),
      child: child,
      builder: (context, child) {
        final size = MediaQuery.sizeOf(context);
        final full = Offset.zero & size;
        final forward = animation.status != AnimationStatus.reverse;
        final t = (forward ? Curves.easeOutQuart : Curves.easeInOutCubic)
            .transform(animation.value.clamp(0.0, 1.0));
        final origin = _page.origin;
        final p = pull.value;

        Rect rect;
        double radius;
        if (_sliding) {
          // The iPhone's own back swipe: the page slides off to the right.
          rect = full.shift(Offset((1 - animation.value) * size.width, 0));
          radius = 0;
        } else if (origin != null) {
          rect = Rect.lerp(origin, full, t)!;
          radius = lerpDouble(14, 0, t)!;
        } else {
          final s = lerpDouble(0.92, 1, t)!;
          rect = Rect.fromCenter(center: full.center, width: size.width * s, height: size.height * s);
          radius = lerpDouble(22, 0, t)!;
        }
        if (p > 0) {
          // Pulling down shrinks the page toward the finger, like a card.
          final s = 1 - 0.18 * p;
          rect = Rect.fromCenter(
            center: rect.center + Offset(0, 120 * p),
            width: rect.width * s,
            height: rect.height * s,
          );
          radius = math.max(radius, 28 * math.min(1, p * 3));
        }

        final scale = rect.width / size.width;
        final m = Matrix4.identity()
          ..translateByDouble(rect.left, rect.top, 0, 1)
          ..scaleByDouble(scale, scale, 1, 1);
        final fade = _sliding
            ? 1.0
            : origin == null
                ? t
                : (animation.value * 4).clamp(0.0, 1.0);
        final idle = rect == full && radius == 0;

        // One shape for every state, so the page underneath is never
        // rebuilt as the animation starts or ends.
        return Opacity(
          opacity: fade,
          child: ClipRRect(
            clipper: _RectClip(rect),
            clipBehavior: idle ? Clip.none : Clip.antiAlias,
            borderRadius: BorderRadius.circular(radius),
            child: Transform(
              transform: m,
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: size.width,
                maxWidth: size.width,
                minHeight: size.height,
                maxHeight: size.height,
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RectClip extends CustomClipper<RRect> {
  final Rect rect;
  const _RectClip(this.rect);

  @override
  RRect getClip(Size size) => RRect.fromRectAndRadius(rect, Radius.zero);

  @override
  bool shouldReclip(_RectClip old) => old.rect != rect;
}

/// Watches the page's own scrolling: dragging past its top pulls the page
/// down, and letting go far enough closes it. Let go early and the page's
/// bounce springs it back.
class _PullToClose extends StatefulWidget {
  final _NavZoomRoute route;
  final Widget child;
  const _PullToClose({required this.route, required this.child});

  @override
  State<_PullToClose> createState() => _PullToCloseState();
}

class _PullToCloseState extends State<_PullToClose> {
  static const _distance = 260.0;
  double _overscroll = 0;
  bool _armed = false;

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    final route = widget.route;
    if (!route.isCurrent || route._sliding) return false;
    final dragging = switch (n) {
      ScrollUpdateNotification u => u.dragDetails != null,
      OverscrollNotification o => o.dragDetails != null,
      _ => false,
    };
    if (n is OverscrollNotification && n.overscroll < 0 && dragging) {
      // Clamping physics: the list can't go past its top, so count it here.
      _overscroll += -n.overscroll;
    } else if (n is ScrollUpdateNotification) {
      final past = -(n.metrics.pixels - n.metrics.minScrollExtent);
      if (past > 0) {
        if (dragging) _overscroll = past;
      } else if (dragging || !_armed) {
        _overscroll = 0;
      }
    } else if (n is ScrollEndNotification || (n is UserScrollNotification && n.direction == ScrollDirection.idle)) {
      if (_overscroll / _distance > 0.42) {
        _close();
        return false;
      }
      _overscroll = 0;
    }
    final p = (_overscroll / _distance).clamp(0.0, 1.0);
    if (p > 0.42 && !_armed) {
      _armed = true;
      HapticFeedback.lightImpact();
    } else if (p <= 0.42 && _armed && dragging) {
      _armed = false;
    }
    if (dragging || p == 0) route.pull.value = p;
    // Bouncing physics: letting go past the line closes; the bounce back
    // would otherwise undo it.
    if (n is ScrollUpdateNotification && !dragging && _armed) _close();
    return false;
  }

  void _close() {
    if (!mounted || !widget.route.isCurrent) return;
    _armed = false;
    _overscroll = 0;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: widget.child,
    );
  }
}

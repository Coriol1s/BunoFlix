import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Pieces of BunoFlix's own look that Home cards borrow.

/// A big outlined rank number over the bottom-left of a poster, like the
/// "Top 10" rows on the big streaming apps. Empty for a card with no rank.
List<Widget> bunoRankOverlay(Map<String, dynamic> rawData) {
  final rank = rawData['BunoRank'];
  if (rank is! int) return const [];
  final style = TextStyle(
    fontSize: 56,
    height: 1,
    fontWeight: FontWeight.w900,
    letterSpacing: -2,
    shadows: const [Shadow(blurRadius: 12, color: Color(0xCC000000))],
  );
  return [
    Positioned(
      left: 6,
      bottom: 2,
      child: IgnorePointer(
        child: Stack(
          children: [
            Text(
              '$rank',
              style: style.copyWith(
                foreground: Paint()
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 3
                  ..color = Colors.white,
              ),
            ),
            Text('$rank', style: style.copyWith(color: const Color(0xFF111111))),
          ],
        ),
      ),
    ),
  ];
}

/// A soft wash of the artwork's own colour over the top of a screen, so a
/// detail page takes on the mood of its poster the way the big streaming
/// apps do. It never takes touches and fades from one title to the next.
class BunoTintOverlay extends StatefulWidget {
  const BunoTintOverlay({super.key, required this.url});

  final ValueListenable<String?> url;

  @override
  State<BunoTintOverlay> createState() => _BunoTintOverlayState();
}

class _BunoTintOverlayState extends State<BunoTintOverlay> {
  static final _cache = <String, Color>{};
  Color? _color;
  String? _loading;

  @override
  void initState() {
    super.initState();
    widget.url.addListener(_onUrl);
    _onUrl();
  }

  @override
  void dispose() {
    widget.url.removeListener(_onUrl);
    super.dispose();
  }

  void _onUrl() {
    final url = widget.url.value;
    if (url == null || url.isEmpty) return;
    final hit = _cache[url];
    if (hit != null) {
      if (mounted) setState(() => _color = hit);
      return;
    }
    if (_loading == url) return;
    _loading = url;
    try {
      final stream = ResizeImage(NetworkImage(url), width: 24)
          .resolve(ImageConfiguration.empty);
      late final ImageStreamListener listener;
      listener = ImageStreamListener((info, _) async {
        stream.removeListener(listener);
        try {
          final data =
              await info.image.toByteData(format: ui.ImageByteFormat.rawRgba);
          if (data == null) return;
          final c = _dominant(data);
          if (c == null) return;
          _cache[url] = c;
          if (mounted && widget.url.value == url) setState(() => _color = c);
        } catch (_) {}
      }, onError: (_, __) => stream.removeListener(listener));
      stream.addListener(listener);
    } catch (_) {}
  }

  /// The average of the pixels, weighted towards the colourful ones so a dark
  /// poster still gives a hue, then lifted to a readable brightness.
  static Color? _dominant(ByteData d) {
    var r = 0.0, g = 0.0, b = 0.0, wsum = 0.0;
    for (var i = 0; i + 3 < d.lengthInBytes; i += 4) {
      final pr = d.getUint8(i) / 255, pg = d.getUint8(i + 1) / 255;
      final pb = d.getUint8(i + 2) / 255;
      final mx = math.max(pr, math.max(pg, pb));
      final mn = math.min(pr, math.min(pg, pb));
      final sat = mx == 0 ? 0.0 : (mx - mn) / mx;
      final w = 0.05 + sat * sat * mx;
      r += pr * w;
      g += pg * w;
      b += pb * w;
      wsum += w;
    }
    if (wsum == 0) return null;
    final hsl = HSLColor.fromColor(Color.fromARGB(
        255, (r / wsum * 255).round(), (g / wsum * 255).round(),
        (b / wsum * 255).round()));
    return hsl
        .withSaturation(math.min(1.0, math.max(0.45, hsl.saturation)))
        .withLightness(0.38)
        .toColor();
  }

  @override
  Widget build(BuildContext context) {
    final c = _color;
    if (c == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: TweenAnimationBuilder<Color?>(
        tween: ColorTween(end: c),
        duration: const Duration(milliseconds: 600),
        builder: (context, v, _) => DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                (v ?? c).withValues(alpha: 0.34),
                (v ?? c).withValues(alpha: 0.0),
              ],
              stops: const [0.0, 0.6],
            ),
          ),
        ),
      ),
    );
  }
}

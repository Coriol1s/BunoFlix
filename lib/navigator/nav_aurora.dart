import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../ui/widgets/image_source.dart';
import '../util/image_fetch_priority.dart';

/// The colour behind Home, taken from the hero's artwork, after Navigator's
/// aurora. Decoded at 24 px wide, so it costs a few hundred bytes and well
/// under a millisecond.
class NavAurora {
  NavAurora._();

  static final _cache = <String, Color>{};

  static Future<Color?> colorOf(String? url) async {
    if (url == null || url.isEmpty) return null;
    final hit = _cache[url];
    if (hit != null) return hit;
    final provider = ResizeImage(
      offlineAwareImageProvider(
        url,
        headers: artworkFetchHeaders(url, ImageFetchPriority.low),
      ),
      width: 24,
      policy: ResizeImagePolicy.fit,
    );
    final done = Completer<ui.Image?>();
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        if (!done.isCompleted) done.complete(info.image.clone());
        stream.removeListener(listener);
      },
      onError: (_, _) {
        if (!done.isCompleted) done.complete(null);
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
    final image = await done.future.timeout(
      const Duration(seconds: 6),
      onTimeout: () => null,
    );
    if (image == null) return null;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;
      final color = _pick(data, image.width, image.height);
      if (color != null) _cache[url] = color;
      return color;
    } finally {
      image.dispose();
    }
  }

  /// A colourful, not-too-dark average: each pixel counts by its saturation,
  /// so a sky or a costume wins over black bars and grey walls.
  static Color? _pick(ByteData data, int w, int h) {
    double r = 0, g = 0, b = 0, weight = 0;
    for (var i = 0; i + 3 < data.lengthInBytes; i += 4) {
      final pr = data.getUint8(i) / 255;
      final pg = data.getUint8(i + 1) / 255;
      final pb = data.getUint8(i + 2) / 255;
      final mx = pr > pg ? (pr > pb ? pr : pb) : (pg > pb ? pg : pb);
      final mn = pr < pg ? (pr < pb ? pr : pb) : (pg < pb ? pg : pb);
      final sat = mx == 0 ? 0.0 : (mx - mn) / mx;
      final wgt = 0.08 + sat * mx;
      r += pr * wgt;
      g += pg * wgt;
      b += pb * wgt;
      weight += wgt;
    }
    if (weight == 0) return null;
    final hsl = HSLColor.fromColor(
      Color.fromARGB(255, (r / weight * 255).round(), (g / weight * 255).round(), (b / weight * 255).round()),
    );
    // Kept deep, so white text always reads over it.
    return hsl
        .withLightness(hsl.lightness.clamp(0.16, 0.26))
        .withSaturation((hsl.saturation * 1.1).clamp(0.0, 0.62))
        .toColor();
  }
}

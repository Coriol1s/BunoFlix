import 'dart:ui' as ui;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/widgets/offline_aware_image.dart';
import 'nav_prefs.dart';
import 'nav_zoom.dart';

/// Navigator's tokens: a near-black page, neutral greys, one accent and
/// Sunghyun Sans. Values follow Navigator's DESIGN.md.
class Nav {
  const Nav._();

  static const font = 'SunghyunSans';
  static const page = Color(0xFF0A0A0A);
  static const card = Color(0xFF171717);
  static const muted = Color(0xFF262626);
  static const text = Color(0xFFFAFAFA);
  static const textMuted = Color(0xFFA1A1A1);
  static const hairline = Color(0x1AFFFFFF);
  static const resumeText = Color(0xFFDEDEDE);
  static const skeleton = Color(0xFF242424);

  static Color get accent => NavPrefs.accentColor;

  static double gutter(double width) =>
      width >= 1000 ? 32 : (width >= 600 ? 24 : 16);

  static bool roomy(double width) => width >= 720;

  static TextStyle style(
    double size, {
    FontWeight weight = FontWeight.w400,
    Color color = text,
    double? height,
    double letterSpacing = 0,
  }) => TextStyle(
    fontFamily: font,
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
    fontFeatures: const [ui.FontFeature.tabularFigures()],
  );

  static TextStyle sectionTitle(double width) => style(
    roomy(width) ? 24 : 20,
    weight: FontWeight.w600,
    letterSpacing: roomy(width) ? -0.6 : -0.5,
    height: 1.35,
  );

  static const reveal = Duration(milliseconds: 300);
  static const press = Duration(milliseconds: 110);
}

/// Artwork that fades in once decoded and holds a flat surface until then.
/// Decodes at the size it draws, which keeps memory and frame time down.
class NavArtwork extends StatelessWidget {
  final String? url;
  final double width;
  final double height;
  final BoxFit fit;
  final Alignment alignment;
  final Widget? fallback;

  const NavArtwork({
    super.key,
    required this.url,
    required this.width,
    required this.height,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    final u = url;
    final surface = fallback ?? const ColoredBox(color: Nav.card);
    if (u == null || u.isEmpty) {
      return SizedBox(width: width, height: height, child: surface);
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return SizedBox(
      width: width,
      height: height,
      child: OfflineAwareImage(
        imageUrl: u,
        width: width,
        height: height,
        fit: fit,
        alignment: alignment,
        memCacheWidth: width.isFinite ? (width * dpr).round() : null,
        fadeInDuration: Nav.reveal,
        placeholder: (_, _) => surface,
        errorWidget: (_, _, _) => surface,
      ),
    );
  }
}

/// A frosted blur that fades with the pop-up it sits in. A plain
/// BackdropFilter ignores the fade around it on iOS, so a closing pop-up
/// would leave a blurred square behind for a moment.
class NavRouteBlur extends StatelessWidget {
  final double sigma;
  final Widget child;
  const NavRouteBlur({super.key, required this.sigma, required this.child});

  @override
  Widget build(BuildContext context) {
    final anim = ModalRoute.of(context)?.animation;
    if (anim == null) {
      return BackdropFilter(filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma), child: child);
    }
    return AnimatedBuilder(
      animation: anim,
      child: child,
      builder: (context, child) {
        final v = anim.value.clamp(0.0, 1.0);
        final s = sigma * v;
        // Stays in the tree at zero so the pop-up's own state isn't rebuilt.
        return BackdropFilter(
          enabled: s > 0.5,
          filter: ImageFilter.blur(sigmaX: s, sigmaY: s),
          child: child,
        );
      },
    );
  }
}

/// A card that dips to 97% under the finger, as Navigator's do.
class NavPressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticLabel;

  const NavPressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.semanticLabel,
  });

  @override
  State<NavPressable> createState() => _NavPressableState();
}

class _NavPressableState extends State<NavPressable> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _set(true),
        onTapCancel: () => _set(false),
        onTapUp: (_) => _set(false),
        onTap: widget.onTap == null
            ? null
            : () {
                NavZoom.mark(context);
                widget.onTap!();
              },
        onLongPress: widget.onLongPress == null
            ? null
            : () {
                _set(false);
                HapticFeedback.mediumImpact();
                widget.onLongPress!();
              },
        child: AnimatedScale(
          scale: _down ? 0.97 : 1,
          duration: Nav.press,
          curve: Curves.easeOut,
          child: widget.child,
        ),
      ),
    );
  }
}

/// The inverted white pill: the one prominent action on a screen.
class NavPrimaryPill extends StatelessWidget {
  final IconData? icon;
  final String label;
  final String? detail;
  final VoidCallback? onPressed;
  final double height;
  final double? progress;

  const NavPrimaryPill({
    super.key,
    this.icon = Icons.play_arrow_rounded,
    required this.label,
    this.detail,
    this.onPressed,
    this.height = 48,
    this.progress,
  });

  @override
  Widget build(BuildContext context) {
    return NavPressable(
      onTap: onPressed == null
          ? null
          : () {
              HapticFeedback.lightImpact();
              onPressed!();
            },
      semanticLabel: detail == null ? label : '$label $detail',
      child: Container(
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        decoration: BoxDecoration(
          color: Nav.text,
          borderRadius: BorderRadius.circular(height / 2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, color: Nav.page, size: 24),
              const SizedBox(width: 6),
            ],
            Text(label, style: Nav.style(17, weight: FontWeight.w600, color: Nav.page)),
            if (detail != null) ...[
              const SizedBox(width: 6),
              Text(detail!, style: Nav.style(17, weight: FontWeight.w500, color: const Color(0xFF555555))),
            ],
            if (progress != null) ...[
              const SizedBox(width: 10),
              _ProgressTrack(value: progress!, dark: true),
            ],
          ],
        ),
      ),
    );
  }
}

/// The quieter translucent pill beside the primary one.
class NavGlassPill extends StatelessWidget {
  final IconData? icon;
  final String? label;
  final VoidCallback? onPressed;
  final double height;
  final String? semanticLabel;
  final bool trailingIcon;

  const NavGlassPill({
    super.key,
    this.icon,
    this.label,
    this.onPressed,
    this.height = 48,
    this.semanticLabel,
    this.trailingIcon = false,
  });

  @override
  Widget build(BuildContext context) {
    final iconOnly = label == null;
    final children = <Widget>[
      if (icon != null && !trailingIcon) Icon(icon, color: Nav.text, size: 20),
      if (icon != null && !iconOnly && !trailingIcon) const SizedBox(width: 8),
      if (label != null)
        Flexible(
          child: Text(
            label!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Nav.style(16, weight: FontWeight.w500),
          ),
        ),
      if (icon != null && trailingIcon) ...[
        const SizedBox(width: 6),
        Icon(icon, color: Nav.text, size: 20),
      ],
    ];
    return NavPressable(
      onTap: onPressed == null
          ? null
          : () {
              HapticFeedback.selectionClick();
              onPressed!();
            },
      semanticLabel: semanticLabel ?? label,
      child: Container(
        height: height,
        width: iconOnly ? height : null,
        padding: iconOnly ? null : const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: const Color(0x24FFFFFF),
          borderRadius: BorderRadius.circular(height / 2),
          border: Border.all(color: const Color(0x29FFFFFF)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: children,
        ),
      ),
    );
  }
}

/// A small fact chip: year, seasons, a score, the age rating.
class NavChip extends StatelessWidget {
  final Widget? leading;
  final String text;

  const NavChip({super.key, this.leading, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: const Color(0x1AFFFFFF),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Nav.hairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 5)],
          Text(text, style: Nav.style(13, weight: FontWeight.w500)),
        ],
      ),
    );
  }
}

/// IMDb's yellow wordmark, drawn as a chip lead.
class NavImdbMark extends StatelessWidget {
  const NavImdbMark({super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
    decoration: BoxDecoration(
      color: const Color(0xFFF5C518),
      borderRadius: BorderRadius.circular(2),
    ),
    child: Text(
      'IMDb',
      style: Nav.style(10, weight: FontWeight.w700, color: Colors.black, height: 1.1),
    ),
  );
}

/// The double-D mark ahead of "Vision" and "Atmos" chips.
class NavDolbyMark extends StatelessWidget {
  final double height;
  const NavDolbyMark({super.key, this.height = 11});

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size(height * 1.5, height), painter: _DolbyPainter());
}

class _DolbyPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = Nav.text;
    final h = size.height;
    final w = size.width;
    final r = h / 2;
    final left = Path()
      ..moveTo(0, 0)
      ..lineTo(w * 0.3, 0)
      ..arcToPoint(Offset(w * 0.3, h), radius: Radius.circular(r))
      ..lineTo(0, h)
      ..close();
    final right = Path()
      ..moveTo(w, 0)
      ..lineTo(w * 0.7, 0)
      ..arcToPoint(Offset(w * 0.7, h), radius: Radius.circular(r), clockwise: false)
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(left, p);
    canvas.drawPath(right, p);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _ProgressTrack extends StatelessWidget {
  final double value;
  final bool dark;
  const _ProgressTrack({required this.value, this.dark = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 36,
      height: 4,
      decoration: BoxDecoration(
        color: dark ? const Color(0xFFD4D4D4) : const Color(0x40FFFFFF),
        borderRadius: BorderRadius.circular(2),
      ),
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: value.clamp(0.0, 1.0),
        child: Container(
          decoration: BoxDecoration(
            color: dark ? Nav.page : Nav.resumeText,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }
}

/// The 36 × 4 progress bar Continue Watching cards carry.
class NavProgressTrack extends StatelessWidget {
  final double value;
  const NavProgressTrack({super.key, required this.value});

  @override
  Widget build(BuildContext context) => _ProgressTrack(value: value);
}

/// A pulsing grey block for loading placeholders.
class NavSkeleton extends StatefulWidget {
  final double width;
  final double height;
  final double radius;
  const NavSkeleton({
    super.key,
    required this.width,
    required this.height,
    this.radius = 10,
  });

  @override
  State<NavSkeleton> createState() => _NavSkeletonState();
}

class _NavSkeletonState extends State<NavSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (MediaQuery.disableAnimationsOf(context)) return;
      _c.repeat(reverse: true);
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween(begin: 0.55, end: 1.0).animate(_c),
      child: Container(
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: Nav.skeleton,
          borderRadius: BorderRadius.circular(widget.radius),
        ),
      ),
    );
  }
}

/// Ask Buno's pug, in frosted white.
class NavAskGlyph extends StatelessWidget {
  final double size;
  final Color color;
  const NavAskGlyph({super.key, this.size = 24, this.color = const Color(0xEBFFFFFF)});

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/images/ask_buno.png',
    width: size,
    height: size,
    color: color,
    colorBlendMode: BlendMode.srcIn,
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
  );
}

/// The round frosted-glass button Ask Buno lives in, after Navigator's.
class NavAskButton extends StatelessWidget {
  final double size;
  final VoidCallback? onPressed;
  const NavAskButton({super.key, this.size = 48, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return NavPressable(
      semanticLabel: 'Ask Buno',
      onTap: onPressed == null
          ? null
          : () {
              HapticFeedback.lightImpact();
              onPressed!();
            },
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x57FFFFFF)),
          gradient: const RadialGradient(
            center: Alignment(-0.1, 0.25),
            radius: 0.85,
            colors: [Color(0xC0687292), Color(0xD6323A4E)],
          ),
          boxShadow: const [
            BoxShadow(color: Color(0x59000000), blurRadius: 18, offset: Offset(0, 6)),
          ],
        ),
        foregroundDecoration: const BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            center: Alignment(-0.36, -0.52),
            radius: 0.6,
            colors: [Color(0x4DFFFFFF), Color(0x00FFFFFF)],
          ),
        ),
        alignment: Alignment.center,
        child: NavAskGlyph(size: size * 0.62),
      ),
    );
  }
}

/// The TV app's pop-up menu: a frosted panel of rows.
class NavGlassMenu extends StatelessWidget {
  final List<Widget> children;
  final double width;
  final String? title;
  const NavGlassMenu({super.key, required this.children, this.width = 248, this.title});

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: NavRouteBlur(
          sigma: 28,
          child: Container(
            width: width,
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.8,
            ),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: const Color(0xB8343438),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: const Color(0x29FFFFFF)),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (title != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                      child: Text(
                        title!,
                        style: Nav.style(13, weight: FontWeight.w600, color: Nav.textMuted),
                      ),
                    ),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class NavGlassMenuItem extends StatelessWidget {
  final IconData? icon;
  final Color iconColor;
  final String label;
  final String? detail;
  final bool selected;
  final VoidCallback onTap;

  const NavGlassMenuItem({
    super.key,
    this.icon,
    this.iconColor = Colors.white,
    required this.label,
    this.detail,
    this.selected = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      splashColor: const Color(0x1FFFFFFF),
      highlightColor: const Color(0x14FFFFFF),
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              SizedBox(
                width: 22,
                child: selected
                    ? const Icon(Icons.check_rounded, size: 18, color: Colors.white)
                    : (icon != null ? Icon(icon, size: 19, color: iconColor) : null),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(label, style: Nav.style(15, weight: selected ? FontWeight.w600 : FontWeight.w500)),
                    if (detail != null && detail!.isNotEmpty)
                      Text(detail!, style: Nav.style(12, color: Nav.textMuted)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

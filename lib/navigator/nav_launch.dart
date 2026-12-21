import 'package:flutter/material.dart';

import 'nav_ui.dart';

/// Navigator's launch: the mark breathing on black with a thin sweep under
/// it, shown only while BunoFlix is already starting, so it adds no wait.
class NavLaunchMark extends StatefulWidget {
  final bool large;
  const NavLaunchMark({super.key, this.large = false});

  @override
  State<NavLaunchMark> createState() => _NavLaunchMarkState();
}

class _NavLaunchMarkState extends State<NavLaunchMark>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !MediaQuery.disableAnimationsOf(context)) _c.repeat();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.large ? 80.0 : 56.0;
    const barW = 120.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedBuilder(
          animation: _c,
          builder: (_, child) {
            final t = Curves.easeInOut.transform(
              (_c.value < 0.5 ? _c.value : 1 - _c.value) * 2,
            );
            return Transform.scale(scale: 0.97 + 0.03 * t, child: child);
          },
          child: Image.asset('assets/images/logo_and_text.png', height: h),
        ),
        const SizedBox(height: 28),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: SizedBox(
            width: barW,
            height: 3,
            child: Stack(
              children: [
                const Positioned.fill(child: ColoredBox(color: Color(0x1FFFFFFF))),
                AnimatedBuilder(
                  animation: _c,
                  builder: (_, _) => Positioned(
                    left: -48 + (barW + 48) * Curves.easeInOut.transform(_c.value),
                    top: 0,
                    bottom: 0,
                    width: 48,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            Nav.accent.withValues(alpha: 0),
                            Nav.accent,
                            Nav.accent.withValues(alpha: 0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

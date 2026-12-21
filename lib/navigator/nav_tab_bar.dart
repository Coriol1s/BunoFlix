import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../ui/widgets/bottom_nav/bottom_nav_indicator.dart';
import '../ui/widgets/bottom_nav/bottom_nav_metrics.dart';
import '../ui/widgets/bottom_nav/bottom_nav_tab.dart';
import 'nav_ask.dart';
import 'nav_ui.dart';

/// Navigator's tab bar: one floating frosted capsule with the same tabs the
/// bar always has, and Ask Buno in its own glass circle beside it.
class NavCapsuleBarView extends StatelessWidget {
  final List<BottomNavItemView> items;
  final int? activeIndex;
  final ValueChanged<int>? onTap;
  final Widget? miniPlayer;
  final double bottomInset;
  final double horizontalInset;
  final bool tabsVisible;

  const NavCapsuleBarView({
    super.key,
    required this.items,
    required this.activeIndex,
    required this.bottomInset,
    required this.horizontalInset,
    this.onTap,
    this.miniPlayer,
    this.tabsVisible = true,
  });

  static const _height = BottomNavMetrics.dockHeight;

  @override
  Widget build(BuildContext context) {
    final side = BottomNavMetrics.floatingInset + horizontalInset;
    final ask = NavAsk.available;

    final capsule = ClipRRect(
      borderRadius: BorderRadius.circular(_height / 2),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
        child: Container(
          height: _height,
          decoration: BoxDecoration(
            color: const Color(0x9E262628),
            borderRadius: BorderRadius.circular(_height / 2),
            border: Border.all(color: const Color(0x24FFFFFF)),
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x1AFFFFFF), Color(0x00FFFFFF)],
              stops: [0, 0.5],
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 5),
          child: Stack(
            children: [
              Positioned.fill(
                child: BottomNavSlidingMarker(
                  index: activeIndex,
                  count: items.length,
                  width: BottomNavMetrics.indicatorWidth,
                  height: _height - 10,
                  top: 5,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0x29FFFFFF),
                      borderRadius: BorderRadius.circular((_height - 10) / 2),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  for (var i = 0; i < items.length; i++)
                    Expanded(child: _cell(i)),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    final row = Row(
      children: [
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(_height / 2),
              boxShadow: const [
                BoxShadow(color: Color(0x66000000), blurRadius: 28, offset: Offset(0, 10)),
              ],
            ),
            child: capsule,
          ),
        ),
        if (ask) ...[
          const SizedBox(width: 10),
          NavAskButton(size: _height, onPressed: () => NavAsk.open(context)),
        ],
      ],
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(
        side,
        0,
        side,
        BottomNavMetrics.floatingBottomGap(bottomInset),
      ),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: BottomNavMetrics.dockMaxWidth + 80,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (miniPlayer != null) ...[
                miniPlayer!,
                const SizedBox(height: BottomNavMetrics.capsulePlayerGap),
              ],
              AnimatedOpacity(
                opacity: tabsVisible ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: IgnorePointer(ignoring: !tabsVisible, child: row),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _cell(int i) {
    final item = items[i];
    final active = i == activeIndex;
    final color = active ? Colors.white : const Color(0xFFD0D0D0);
    return BottomNavTabCell(
      item: item,
      active: active,
      color: color,
      labelStyle: Nav.style(10, weight: FontWeight.w600, color: color),
      onTap: onTap == null ? null : () => onTap!(i),
    );
  }
}

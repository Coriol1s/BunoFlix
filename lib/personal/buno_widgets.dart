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

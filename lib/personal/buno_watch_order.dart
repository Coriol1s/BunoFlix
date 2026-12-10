import 'package:flutter/material.dart';

import '../data/models/aggregated_item.dart';

/// Where to watch a series from: the first season you have not finished, with
/// a pill per season showing how far you are in it. Specials are left out,
/// since they have no place in the order.
class BunoWatchOrderCard extends StatelessWidget {
  const BunoWatchOrderCard({super.key, required this.seasons});

  final List<AggregatedItem> seasons;

  static List<_SeasonState> _states(List<AggregatedItem> seasons) {
    final regular = [
      for (final s in seasons)
        if ((s.indexNumber ?? 1) > 0) s,
    ]..sort((a, b) => (a.indexNumber ?? 0).compareTo(b.indexNumber ?? 0));
    return [
      for (final s in regular)
        _SeasonState(
          number: s.indexNumber ?? 0,
          total: s.childCount ?? 0,
          unplayed: s.unplayedItemCount ?? s.childCount ?? 0,
        ),
    ];
  }

  /// False when there is nothing worth showing, such as a single season.
  static bool worthShowing(List<AggregatedItem> seasons) =>
      _states(seasons).where((s) => s.total > 0).length > 1;

  @override
  Widget build(BuildContext context) {
    final states = [
      for (final s in _states(seasons))
        if (s.total > 0) s,
    ];
    if (states.length < 2) return const SizedBox.shrink();

    final anyWatched = states.any((s) => s.watched > 0);
    final next = states.where((s) => !s.done).firstOrNull;
    final String headline;
    if (next == null) {
      headline = 'All caught up';
    } else if (!anyWatched) {
      headline = 'Start here: Season ${next.number}';
    } else if (next.watched > 0) {
      headline = 'Continue: Season ${next.number}';
    } else {
      headline = 'Up next: Season ${next.number}';
    }

    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                next == null
                    ? Icons.check_circle_rounded
                    : Icons.play_circle_fill_rounded,
                size: 20,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Text(
                headline,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in states)
                _Pill(state: s, isNext: identical(s, next)),
            ],
          ),
        ],
      ),
    );
  }
}

class _SeasonState {
  const _SeasonState({
    required this.number,
    required this.total,
    required this.unplayed,
  });

  final int number;
  final int total;
  final int unplayed;

  int get watched => (total - unplayed).clamp(0, total);
  bool get done => total > 0 && unplayed <= 0;
}

class _Pill extends StatelessWidget {
  const _Pill({required this.state, required this.isNext});

  final _SeasonState state;
  final bool isNext;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = state.done
        ? 'S${state.number}  ✓'
        : 'S${state.number}  ${state.watched}/${state.total}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: isNext
            ? scheme.primary.withValues(alpha: 0.28)
            : Colors.white.withValues(alpha: state.done ? 0.04 : 0.09),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isNext
              ? scheme.primary
              : Colors.white.withValues(alpha: 0.12),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 13,
          fontWeight: isNext ? FontWeight.w700 : FontWeight.w500,
          color: Colors.white.withValues(alpha: state.done ? 0.55 : 0.95),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';

/// One row of the episode picker, whatever it came from (Jellyfin or Sonarr).
class BunoEpisodeEntry {
  const BunoEpisodeEntry({
    required this.id,
    required this.title,
    this.season,
    this.number,
    this.info,
    this.disabled = false,
  });

  final String id;
  final String title;
  final int? season;
  final int? number;
  final String? info;

  /// Shown but not tickable, such as an episode that is already downloaded.
  final bool disabled;
}

/// Lets the viewer tick the exact episodes they want, grouped by season,
/// instead of taking a whole season or everything unwatched.
///
/// Returns the chosen episode ids in their original order, or null when the
/// sheet is dismissed.
Future<List<String>?> showBunoEpisodePicker(
  BuildContext context,
  List<BunoEpisodeEntry> episodes,
) {
  return showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF1E1E1E),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (sheetContext) => _EpisodePickerSheet(episodes: episodes),
  );
}

class _EpisodePickerSheet extends StatefulWidget {
  const _EpisodePickerSheet({required this.episodes});

  final List<BunoEpisodeEntry> episodes;

  @override
  State<_EpisodePickerSheet> createState() => _EpisodePickerSheetState();
}

class _EpisodePickerSheetState extends State<_EpisodePickerSheet> {
  final Set<String> _picked = <String>{};

  /// Season number to its episodes, seasons in ascending order. Specials
  /// (season 0) and untagged episodes land under their own headings.
  late final Map<int?, List<BunoEpisodeEntry>> _bySeason = () {
    final grouped = <int?, List<BunoEpisodeEntry>>{};
    for (final e in widget.episodes) {
      grouped.putIfAbsent(e.season, () => []).add(e);
    }
    final keys = grouped.keys.toList()
      ..sort((a, b) => (a ?? 1 << 20).compareTo(b ?? 1 << 20));
    return {for (final k in keys) k: grouped[k]!};
  }();

  String _seasonLabel(int? season) => season == null
      ? 'Other'
      : season == 0
          ? 'Specials'
          : 'Season $season';

  void _setAll(Iterable<BunoEpisodeEntry> items, bool on) {
    setState(() {
      for (final e in items) {
        if (e.disabled) continue;
        on ? _picked.add(e.id) : _picked.remove(e.id);
      }
    });
  }

  String _episodeTitle(BunoEpisodeEntry e) =>
      e.number == null ? e.title : '${e.number}. ${e.title}';

  @override
  Widget build(BuildContext context) {
    final tickable = widget.episodes.where((e) => !e.disabled).toList();
    final total = tickable.length;
    final count = _picked.length;
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.85,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Choose episodes',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _setAll(tickable, count != total),
                    child: Text(count == total ? 'Clear all' : 'Select all'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  for (final entry in _bySeason.entries) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 12, 0),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              _seasonLabel(entry.key),
                              style: const TextStyle(
                                color: Colors.white70,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => _setAll(
                              entry.value,
                              !entry.value
                                  .where((e) => !e.disabled)
                                  .every((e) => _picked.contains(e.id)),
                            ),
                            child: Text(
                              entry.value
                                      .where((e) => !e.disabled)
                                      .every((e) => _picked.contains(e.id))
                                  ? 'Clear season'
                                  : 'Select season',
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (final e in entry.value)
                      CheckboxListTile(
                        value: e.disabled || _picked.contains(e.id),
                        onChanged:
                            e.disabled ? null : (on) => _setAll([e], on ?? false),
                        controlAffinity: ListTileControlAffinity.leading,
                        dense: true,
                        title: Text(
                          _episodeTitle(e),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white),
                        ),
                        subtitle: (e.info ?? '').isEmpty
                            ? null
                            : Text(
                                e.info!,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.5),
                                ),
                              ),
                      ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: count == 0
                      ? null
                      : () => Navigator.pop(context, [
                            for (final e in widget.episodes)
                              if (_picked.contains(e.id)) e.id,
                          ]),
                  icon: const Icon(Icons.download_for_offline),
                  label: Text(
                    count == 0
                        ? 'Pick episodes'
                        : 'Download $count episode${count == 1 ? '' : 's'}',
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

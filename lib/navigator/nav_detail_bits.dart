import 'package:flutter/material.dart';

import '../data/models/aggregated_item.dart';
import '../data/viewmodels/item_detail_view_model.dart';
import 'nav_ui.dart';

/// What a title's own file can do: Dolby Vision, HDR10, Atmos, 4K.
class NavVideoBadges {
  final bool dolbyVision;
  final bool hdr;
  final bool atmos;
  final bool uhd;
  const NavVideoBadges({
    this.dolbyVision = false,
    this.hdr = false,
    this.atmos = false,
    this.uhd = false,
  });

  static NavVideoBadges of(AggregatedItem item) {
    final streams = <Map>[];
    void add(Object? list) {
      if (list is List) {
        for (final s in list) {
          if (s is Map) streams.add(s);
        }
      }
    }

    add(item.rawData['MediaStreams']);
    final sources = item.rawData['MediaSources'];
    if (sources is List && sources.isNotEmpty && sources.first is Map) {
      add((sources.first as Map)['MediaStreams']);
    }
    var dv = false, hdr = false, atmos = false, uhd = false;
    for (final s in streams) {
      final type = s['Type'];
      if (type == 'Video') {
        final range = '${s['VideoRangeType'] ?? ''} ${s['VideoRange'] ?? ''}'.toUpperCase();
        if (range.contains('DOVI') || s['DvProfile'] != null) dv = true;
        if (range.contains('HDR')) hdr = true;
        final w = (s['Width'] as num?)?.toInt() ?? 0;
        if (w >= 3200) uhd = true;
      } else if (type == 'Audio') {
        final t = '${s['Profile'] ?? ''} ${s['DisplayTitle'] ?? ''} ${s['Title'] ?? ''}'
            .toLowerCase();
        if (t.contains('atmos')) atmos = true;
      }
    }
    return NavVideoBadges(dolbyVision: dv, hdr: hdr && !dv, atmos: atmos, uhd: uhd);
  }
}

/// The line of genres and the fact chips under a title's logo.
class NavTitleFacts extends StatelessWidget {
  final AggregatedItem item;
  final Map<String, double> ratings;
  final List<AggregatedItem> episodes;

  /// Left-aligned, for Ask Buno's title card.
  final bool compact;

  const NavTitleFacts({
    super.key,
    required this.item,
    required this.ratings,
    required this.episodes,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final isShow = item.type == 'Series' || item.type == 'Season';
    final kind = switch (item.type) {
      'Series' || 'Season' => 'TV show',
      'Episode' => 'Episode',
      'Movie' => 'Film',
      _ => null,
    };
    final line = [?kind, ...item.genres.take(2)].join(' · ');
    final seasons = (item.rawData['ChildCount'] as num?)?.toInt();
    final imdb = ratings['imdb'] ?? item.communityRating;
    final tomato = ratings['tomatoes'] ?? item.criticRating?.toDouble();
    final badges = NavVideoBadges.of(item);
    final runtime = item.runtime;

    final chips = <Widget>[
      if (item.productionYear != null) NavChip(text: '${item.productionYear}'),
      if (isShow && seasons != null && seasons > 0)
        NavChip(text: '$seasons Season${seasons == 1 ? '' : 's'}')
      else if (!isShow && runtime != null && runtime.inMinutes > 0)
        NavChip(
          text: runtime.inHours > 0
              ? '${runtime.inHours}h ${runtime.inMinutes % 60}m'
              : '${runtime.inMinutes}m',
        ),
      if (imdb != null && imdb > 0)
        NavChip(leading: const NavImdbMark(), text: imdb.toStringAsFixed(1)),
      if (tomato != null && tomato > 0)
        NavChip(
          leading: Container(
            width: 11,
            height: 11,
            decoration: BoxDecoration(
              color: tomato >= 60 ? const Color(0xFFFA320A) : const Color(0xFF0AC855),
              shape: BoxShape.circle,
            ),
          ),
          text: '${tomato.round()}%',
        ),
      if ((item.officialRating ?? '').isNotEmpty) NavChip(text: item.officialRating!),
      if (badges.uhd) const NavChip(text: '4K'),
      if (badges.dolbyVision)
        const NavChip(leading: NavDolbyMark(), text: 'Vision')
      else if (badges.hdr)
        const NavChip(text: 'HDR'),
      if (badges.atmos) const NavChip(leading: NavDolbyMark(), text: 'Atmos'),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment:
          compact ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      children: [
        if (line.isNotEmpty)
          Text(
            line,
            textAlign: compact ? TextAlign.start : TextAlign.center,
            style: Nav.style(14, weight: FontWeight.w500, color: const Color(0xD9FFFFFF)),
          ),
        if (chips.isNotEmpty) ...[
          SizedBox(height: compact ? 6 : 12),
          Wrap(
            alignment: compact ? WrapAlignment.start : WrapAlignment.center,
            spacing: 6,
            runSpacing: 6,
            children: chips,
          ),
        ],
      ],
    );
  }
}

/// Three lines of synopsis with a More that opens the rest in place.
class NavSynopsis extends StatefulWidget {
  final String text;
  const NavSynopsis({super.key, required this.text});

  @override
  State<NavSynopsis> createState() => _NavSynopsisState();
}

class _NavSynopsisState extends State<NavSynopsis> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final style = Nav.style(15, color: const Color(0xE0FFFFFF), height: 1.53);
    return LayoutBuilder(
      builder: (context, c) {
        final tp = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: 3,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: c.maxWidth);
        final overflows = tp.didExceedMaxLines;
        return GestureDetector(
          onTap: overflows ? () => setState(() => _open = !_open) : null,
          child: AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.text,
                  maxLines: _open ? null : 3,
                  overflow: _open ? TextOverflow.visible : TextOverflow.ellipsis,
                  style: style,
                ),
                if (overflows)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      _open ? 'Less' : 'More',
                      style: Nav.style(15, weight: FontWeight.w600),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// "Creator", "Director" and "Starring" under the synopsis.
List<Widget> navCreditLines(ItemDetailViewModel vm) {
  final item = vm.item;
  if (item == null) return const [];
  final people = item.people;
  String names(bool Function(Map<String, dynamic>) test, {int max = 2}) => people
      .where(test)
      .map((p) => p['Name'] as String? ?? '')
      .where((n) => n.isNotEmpty)
      .take(max)
      .join(', ');
  final directors = names((p) => p['Type'] == 'Director');
  final creators = item.type == 'Series'
      ? names((p) => p['Type'] == 'Writer' || p['Type'] == 'Producer', max: 1)
      : '';
  final stars = names((p) => p['Type'] == 'Actor', max: 3);
  Widget line(String label, String value) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(text: '$label  ', style: Nav.style(14, color: Nav.textMuted)),
          TextSpan(text: value, style: Nav.style(14)),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),
  );
  return [
    if (directors.isNotEmpty) line('Director', directors),
    if (creators.isNotEmpty && directors.isEmpty) line('Creator', creators),
    if (stars.isNotEmpty) line('Starring', stars),
  ];
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:server_core/server_core.dart' show ImageApi;

import '../data/models/aggregated_item.dart';
import '../data/models/home_row.dart';
import '../data/models/media_bar_slide_item.dart';
import '../personal/buno_widgets.dart';
import '../preference/preference_constants.dart' show ImageType;
import '../ui/screens/home/home_row_card_image.dart';
import '../ui/screens/home/home_row_look.dart' show isSeerrFilterRow;
import 'nav_aurora.dart';
import 'nav_ui.dart';

/// One hero slide, from the media bar or, when it has none, from the rows.
class NavHeroSlide {
  final String id;
  final String serverId;
  final String title;
  final String? backdropUrl;
  final String? logoUrl;
  final List<String> facts;
  final String? reason;
  final bool external;
  final MediaBarSlideItem? slide;
  final HomeRow? row;
  final AggregatedItem? item;

  const NavHeroSlide({
    required this.id,
    required this.serverId,
    required this.title,
    this.backdropUrl,
    this.logoUrl,
    this.facts = const [],
    this.reason,
    this.external = false,
    this.slide,
    this.row,
    this.item,
  });
}

/// What Home hands Navigator's Home: the rows as the view model has them and
/// the same handlers the classic rows use, so a tap, a hold, paging and the
/// mood tiles all behave exactly as before.
class NavHomeHost {
  final List<HomeRow> rows;
  final List<MediaBarSlideItem> slides;
  final bool loading;
  final ImageApi Function(String serverId) imageApiFor;
  final void Function(HomeRow row, AggregatedItem item) onTap;
  final void Function(HomeRow row, AggregatedItem item) onLongPress;
  final void Function(NavHeroSlide slide, {required bool play}) onOpenSlide;
  final void Function(int rowIndex) onNearRowEnd;
  final void Function(HomeRow row) onRowShown;
  final Future<void> Function() onRefresh;
  final VoidCallback? onAsk;
  final VoidCallback? onSeeAll;

  const NavHomeHost({
    required this.rows,
    required this.slides,
    required this.loading,
    required this.imageApiFor,
    required this.onTap,
    required this.onLongPress,
    required this.onOpenSlide,
    required this.onNearRowEnd,
    required this.onRowShown,
    required this.onRefresh,
    this.onAsk,
    this.onSeeAll,
  });
}

class NavigatorHome extends StatefulWidget {
  final NavHomeHost host;
  final ScrollController controller;
  final double bottomInset;

  const NavigatorHome({
    super.key,
    required this.host,
    required this.controller,
    required this.bottomInset,
  });

  @override
  State<NavigatorHome> createState() => _NavigatorHomeState();
}

class _NavigatorHomeState extends State<NavigatorHome> {
  final _shown = <String>{};
  Color _tint = Nav.page;
  String? _tintFor;

  void _heroShows(NavHeroSlide slide) {
    final url = slide.backdropUrl;
    if (url == _tintFor) return;
    _tintFor = url;
    NavAurora.colorOf(url).then((c) {
      if (!mounted || _tintFor != url || c == null) return;
      setState(() => _tint = c);
    });
  }

  NavHomeHost get _host => widget.host;

  static bool _isResume(HomeRow row) =>
      row.rowType == HomeRowType.resume || row.rowType == HomeRowType.nextUp;

  List<HomeRow> get _rows => [
    for (final r in _host.rows)
      if (r.rowType != HomeRowType.mediaBar &&
          (r.isLoading || r.items.isNotEmpty))
        r,
  ];

  List<NavHeroSlide> _slides() {
    final out = <NavHeroSlide>[];
    for (final s in _host.slides.take(8)) {
      out.add(
        NavHeroSlide(
          id: s.itemId,
          serverId: s.serverId,
          title: s.title,
          backdropUrl: s.backdropUrl,
          logoUrl: s.logoUrl,
          external: s.isExternal,
          slide: s,
          facts: [
            s.itemType == 'Series' ? 'TV show' : 'Film',
            ...s.genres.take(2),
            if (s.itemType == 'Series' && (s.childCount ?? 0) > 0)
              '${s.childCount} Season${s.childCount == 1 ? '' : 's'}'
            else if (s.runtime != null)
              _runtime(s.runtime!),
          ],
        ),
      );
    }
    if (out.isNotEmpty) return out;
    // No media bar: the first picks of the rows stand in, BunoFlix's own first.
    final rows =
        _rows.where((r) => !_isResume(r) && r.items.isNotEmpty).toList()
          ..sort((a, b) {
            final ab = a.items.first.rawData['BunoRow'] == true ? 0 : 1;
            final bb = b.items.first.rawData['BunoRow'] == true ? 0 : 1;
            return ab.compareTo(bb);
          });
    for (final row in rows) {
      for (final item in row.items) {
        if (out.length >= 6) break;
        if (item.rawData['BunoMood'] != null) continue;
        final backdrop = _backdropFor(item, 1280);
        if (backdrop == null) continue;
        if (out.any((s) => s.id == item.id)) continue;
        out.add(
          NavHeroSlide(
            id: item.id,
            serverId: item.serverId,
            title: item.name,
            backdropUrl: backdrop,
            logoUrl: _logoFor(item),
            external: item.serverId == 'seerr',
            reason: item.rawData['BunoReason'] as String?,
            row: row,
            item: item,
            facts: [
              item.type == 'Series' || item.type == 'tv' ? 'TV show' : 'Film',
              ...item.genres.take(2),
              if (item.productionYear != null) '${item.productionYear}',
            ],
          ),
        );
      }
      if (out.length >= 6) break;
    }
    return out;
  }

  String? _backdropFor(AggregatedItem item, int width) {
    if (item.serverId == 'seerr') {
      return seerrTmdbImageUrl(item.rawData['BackdropPath'] as String?, 1280);
    }
    final api = _host.imageApiFor(item.serverId);
    if (item.backdropImageTags.isNotEmpty) {
      return api.getBackdropImageUrl(
        item.id,
        maxWidth: width,
        tag: item.backdropImageTags.first,
      );
    }
    final pid = item.parentBackdropItemId;
    if (pid != null && item.parentBackdropImageTags.isNotEmpty) {
      return api.getBackdropImageUrl(
        pid,
        maxWidth: width,
        tag: item.parentBackdropImageTags.first,
      );
    }
    return null;
  }

  String? _logoFor(AggregatedItem item) {
    if (item.serverId == 'seerr') return null;
    final api = _host.imageApiFor(item.serverId);
    if (item.logoImageTag != null) {
      return api.getLogoImageUrl(
        item.id,
        maxWidth: 600,
        tag: item.logoImageTag,
      );
    }
    final pid = item.parentLogoItemId;
    if (pid != null && item.seriesLogoImageTag != null) {
      return api.getLogoImageUrl(
        pid,
        maxWidth: 600,
        tag: item.seriesLogoImageTag,
      );
    }
    return null;
  }

  static String _runtime(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    return h > 0 ? '${h}h ${m}m' : '${m}m';
  }

  void _rowShown(HomeRow row) {
    if (!_shown.add(row.id)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _host.onRowShown(row);
    });
  }

  @override
  void didUpdateWidget(covariant NavigatorHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A refresh can bring placeholder rows back, so they may ask again.
    final ids = {for (final r in _host.rows) r.id};
    _shown.removeWhere((id) => !ids.contains(id));
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final rows = _rows;
    final slides = _slides();
    final gutter = Nav.gutter(width);
    final railGap = Nav.roomy(width) ? 32.0 : 22.0;

    return Stack(
      children: [
        const Positioned.fill(child: ColoredBox(color: Nav.page)),
        // The aurora: the hero's colour, washing down behind the rows.
        Positioned.fill(
          child: IgnorePointer(
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: _tint),
              duration: const Duration(milliseconds: 900),
              curve: Curves.easeOut,
              builder: (_, c, _) => DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0, -0.35),
                    radius: 1.25,
                    colors: [
                      (c ?? Nav.page).withValues(alpha: 0.75),
                      (c ?? Nav.page).withValues(alpha: 0.28),
                      Nav.page.withValues(alpha: 0),
                    ],
                    stops: const [0, 0.5, 1],
                  ),
                ),
              ),
            ),
          ),
        ),
        RefreshIndicator(
          color: Nav.page,
          backgroundColor: Nav.text,
          onRefresh: _host.onRefresh,
          edgeOffset: MediaQuery.paddingOf(context).top,
          child: CustomScrollView(
            controller: widget.controller,
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            scrollCacheExtent: ScrollCacheExtent.pixels(900),
            slivers: [
              SliverToBoxAdapter(
                child: slides.isEmpty
                    ? (_host.loading
                          ? _HeroSkeleton(width: width)
                          : SizedBox(
                              height: MediaQuery.paddingOf(context).top + 72,
                            ))
                    : _NavHero(
                        slides: slides,
                        onShow: _heroShows,
                      blend: Color.alphaBlend(_tint.withValues(alpha: 0.75), Nav.page),
                        onOpen: _host.onOpenSlide,
                        onAsk: _host.onAsk,
                      ),
              ),
              if (rows.isEmpty && _host.loading)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Column(
                      children: [
                        _RailSkeleton(gutter: gutter, width: width),
                        SizedBox(height: railGap),
                        _RailSkeleton(gutter: gutter, width: width),
                      ],
                    ),
                  ),
                ),
              SliverPadding(
                padding: EdgeInsets.only(
                  top: 12,
                  bottom: widget.bottomInset + 24,
                ),
                sliver: SliverList.separated(
                  itemCount: rows.length,
                  separatorBuilder: (_, _) => SizedBox(height: railGap),
                  itemBuilder: (context, i) {
                    final row = rows[i];
                    _rowShown(row);
                    final index = _host.rows.indexOf(row);
                    if (row.items.isEmpty) {
                      return _RailSkeleton(
                        gutter: gutter,
                        width: width,
                        title: row.title,
                      );
                    }
                    return _NavRail(
                      key: ValueKey('nav-rail-${row.id}'),
                      row: row,
                      gutter: gutter,
                      width: width,
                      host: _host,
                      logoFor: _logoFor,
                      backdropFor: _backdropFor,
                      onNearEnd: () => _host.onNearRowEnd(index),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ── Hero ──────────────────────────────────────────────────────────────────

class _NavHero extends StatefulWidget {
  final List<NavHeroSlide> slides;
  final ValueChanged<NavHeroSlide> onShow;
  final Color blend;
  final void Function(NavHeroSlide, {required bool play}) onOpen;
  final VoidCallback? onAsk;

  const _NavHero({
    required this.slides,
    required this.onShow,
    required this.blend,
    required this.onOpen,
    this.onAsk,
  });

  @override
  State<_NavHero> createState() => _NavHeroState();
}

class _NavHeroState extends State<_NavHero> {
  final _page = PageController();
  int _index = 0;
  Timer? _auto;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  void _schedule() {
    _auto?.cancel();
    if (widget.slides.length < 2) return;
    _auto = Timer(const Duration(seconds: 8), () {
      if (!mounted || !_page.hasClients) return;
      // Holds still while Home is scrolled away from the hero.
      final scroll = Scrollable.maybeOf(context)?.position;
      if (scroll != null && scroll.pixels > 120) return _schedule();
      final next = (_index + 1) % widget.slides.length;
      _page.animateToPage(
        next,
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _auto?.cancel();
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final top = MediaQuery.paddingOf(context).top;
    final wide = size.width >= 768;
    final height = wide
        ? (size.height * 0.7).clamp(496.0, 704.0)
        : math.min(size.width * 1.42, size.height * 0.74);
    final slides = widget.slides;
    final current = slides[_index.clamp(0, slides.length - 1)];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onShow(current);
    });
    final gutter = Nav.gutter(size.width);

    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            controller: _page,
            itemCount: slides.length,
            onPageChanged: (i) {
              setState(() => _index = i);
              HapticFeedback.selectionClick();
              _schedule();
            },
            itemBuilder: (context, i) {
              final s = slides[i];
              return GestureDetector(
                onTap: () => widget.onOpen(s, play: false),
                child: NavArtwork(
                  url: s.backdropUrl,
                  width: size.width,
                  height: height,
                  alignment: const Alignment(0, -0.4),
                  fallback: const ColoredBox(color: Nav.page),
                ),
              );
            },
          ),
          // The light fade and the blend into the page stay with the hero.
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    const Color(0x8C000000),
                    const Color(0x00000000),
                    const Color(0x00000000),
                    widget.blend.withValues(alpha: 0.7),
                    widget.blend,
                  ],
                  stops: const [0, 0.2, 0.42, 0.78, 1],
                ),
              ),
            ),
          ),
          if (wide)
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [Color(0xCC0A0A0A), Color(0x000A0A0A)],
                    stops: [0, 0.6],
                  ),
                ),
              ),
            ),
          Positioned(
            top: top + 8,
            left: gutter,
            right: gutter,
            child: _TopBar(onAsk: widget.onAsk),
          ),
          Positioned(
            left: gutter,
            right: gutter,
            bottom: 20,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              child: _HeroCopy(
                key: ValueKey(current.id),
                slide: current,
                wide: wide,
                onOpen: widget.onOpen,
              ),
            ),
          ),
          if (slides.length > 1)
            Positioned(
              left: 0,
              right: wide ? null : 0,
              bottom: 0,
              child: Padding(
                padding: EdgeInsets.only(left: wide ? gutter : 0),
                child: Center(
                  widthFactor: wide ? 1 : null,
                  child: _Dots(count: slides.length, index: _index),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  final VoidCallback? onAsk;
  const _TopBar({this.onAsk});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: Nav.accent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: const Icon(
            Icons.play_arrow_rounded,
            color: Colors.white,
            size: 22,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          'BunoFlix',
          style: Nav.style(20, weight: FontWeight.w700, letterSpacing: -0.4)
              .copyWith(
                shadows: const [
                  Shadow(blurRadius: 12, color: Color(0x66000000)),
                ],
              ),
        ),
        const Spacer(),
        if (onAsk != null) NavAskButton(size: 46, onPressed: onAsk),
      ],
    );
  }
}

class _HeroCopy extends StatelessWidget {
  final NavHeroSlide slide;
  final bool wide;
  final void Function(NavHeroSlide, {required bool play}) onOpen;

  const _HeroCopy({
    super.key,
    required this.slide,
    required this.wide,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final align = wide ? CrossAxisAlignment.start : CrossAxisAlignment.center;
    final textAlign = wide ? TextAlign.start : TextAlign.center;
    final logoW = wide ? 360.0 : 260.0;
    final logoH = wide ? 120.0 : 92.0;
    final overview = slide.slide?.overview;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: align,
      children: [
        SizedBox(
          height: logoH,
          width: logoW,
          child: Align(
            alignment: wide ? Alignment.bottomLeft : Alignment.bottomCenter,
            child: slide.logoUrl != null
                ? NavArtwork(
                    url: slide.logoUrl,
                    width: logoW,
                    height: logoH,
                    fit: BoxFit.contain,
                    alignment: wide
                        ? Alignment.bottomLeft
                        : Alignment.bottomCenter,
                    fallback: _Wordmark(title: slide.title, align: textAlign),
                  )
                : _Wordmark(title: slide.title, align: textAlign),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          slide.facts.where((f) => f.isNotEmpty).join(' · '),
          textAlign: textAlign,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Nav.style(
            wide ? 15 : 14,
            weight: FontWeight.w500,
            color: const Color(0xD9FFFFFF),
          ),
        ),
        if (slide.reason != null && slide.reason!.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            slide.reason!,
            textAlign: textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Nav.style(12, weight: FontWeight.w500, color: Nav.accent),
          ),
        ],
        if (wide && overview != null && overview.isNotEmpty) ...[
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Text(
              overview,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: Nav.style(16, color: const Color(0xE0FFFFFF), height: 1.4),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!slide.external) ...[
              NavPrimaryPill(
                label: 'Play',
                onPressed: () => onOpen(slide, play: true),
              ),
              const SizedBox(width: 10),
            ],
            NavGlassPill(
              label: slide.external ? 'Details' : 'View',
              icon: Icons.arrow_forward_rounded,
              trailingIcon: true,
              onPressed: () => onOpen(slide, play: false),
            ),
          ],
        ),
        const SizedBox(height: 22),
      ],
    );
  }
}

class _Wordmark extends StatelessWidget {
  final String title;
  final TextAlign align;
  const _Wordmark({required this.title, required this.align});

  @override
  Widget build(BuildContext context) => Text(
    title,
    textAlign: align,
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style:
        Nav.style(
          32,
          weight: FontWeight.w700,
          letterSpacing: -0.8,
          height: 1.1,
        ).copyWith(
          shadows: const [Shadow(blurRadius: 18, color: Color(0x80000000))],
        ),
  );
}

class _Dots extends StatelessWidget {
  final int count;
  final int index;
  const _Dots({required this.count, required this.index});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0x14FFFFFF),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == index ? 18 : 6,
              height: 6,
              decoration: BoxDecoration(
                color: i == index ? Colors.white : const Color(0x70FFFFFF),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
        ],
      ),
    );
  }
}

class _HeroSkeleton extends StatelessWidget {
  final double width;
  const _HeroSkeleton({required this.width});

  @override
  Widget build(BuildContext context) {
    final h = math.min(width * 1.42, MediaQuery.sizeOf(context).height * 0.74);
    return SizedBox(
      height: h,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: const [
          NavSkeleton(width: 220, height: 64, radius: 12),
          SizedBox(height: 16),
          NavSkeleton(width: 180, height: 14, radius: 7),
          SizedBox(height: 18),
          NavSkeleton(width: 260, height: 48, radius: 24),
          SizedBox(height: 40),
        ],
      ),
    );
  }
}

// ── Rails ─────────────────────────────────────────────────────────────────

enum _CardKind { resume, poster, landscape, square }

class _NavRail extends StatefulWidget {
  final HomeRow row;
  final double gutter;
  final double width;
  final NavHomeHost host;
  final String? Function(AggregatedItem) logoFor;
  final String? Function(AggregatedItem, int) backdropFor;
  final VoidCallback onNearEnd;

  const _NavRail({
    super.key,
    required this.row,
    required this.gutter,
    required this.width,
    required this.host,
    required this.logoFor,
    required this.backdropFor,
    required this.onNearEnd,
  });

  @override
  State<_NavRail> createState() => _NavRailState();
}

class _NavRailState extends State<_NavRail> {
  int _askedAt = -1;

  _CardKind get _kind {
    final row = widget.row;
    if (row.rowType == HomeRowType.resume ||
        row.rowType == HomeRowType.nextUp) {
      return _CardKind.resume;
    }
    if (row.isAudio) return _CardKind.square;
    if (row.rowType == HomeRowType.libraryTiles ||
        row.rowType == HomeRowType.libraryTilesSmall ||
        row.rowType == HomeRowType.liveTv ||
        row.rowType == HomeRowType.liveTvOnNow ||
        row.rowType == HomeRowType.watchParties ||
        isSeerrFilterRow(row)) {
      return _CardKind.landscape;
    }
    return _CardKind.poster;
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final roomy = Nav.roomy(widget.width);
    final kind = _kind;
    final double cardW = switch (kind) {
      _CardKind.resume =>
        roomy ? math.min(360, (widget.width - widget.gutter * 2) / 2.4) : 236,
      _CardKind.poster => roomy ? 144 : 124,
      _CardKind.square => roomy ? 160 : 132,
      _CardKind.landscape => roomy ? 260 : 220,
    };
    final double imageH = switch (kind) {
      _CardKind.resume || _CardKind.landscape => cardW * 9 / 16,
      _CardKind.poster => cardW * 1.5,
      _CardKind.square => cardW,
    };
    final captions = kind == _CardKind.poster || kind == _CardKind.square;
    final railH = imageH + (captions ? 46 : 0) + 6;
    final why = row.subtitle;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(widget.gutter, 0, widget.gutter, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  row.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Nav.sectionTitle(widget.width),
                ),
              ),
              if (why != null && why.isNotEmpty) ...[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    why,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Nav.style(
                      12,
                      weight: FontWeight.w500,
                      color: Nav.textMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        SizedBox(
          height: railH,
          child: NotificationListener<ScrollNotification>(
            onNotification: (n) {
              final m = n.metrics;
              if (m.axis == Axis.horizontal &&
                  m.pixels > m.maxScrollExtent - cardW * 4 &&
                  _askedAt != row.items.length &&
                  row.items.length < row.totalCount) {
                _askedAt = row.items.length;
                widget.onNearEnd();
              }
              return false;
            },
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: widget.gutter),
              itemExtent: cardW + 12,
              itemCount: row.items.length,
              itemBuilder: (context, i) {
                final item = row.items[i];
                return Padding(
                  padding: const EdgeInsets.only(right: 12, top: 2),
                  child: NavPressable(
                    semanticLabel: item.name,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      widget.host.onTap(row, item);
                    },
                    onLongPress: () => widget.host.onLongPress(row, item),
                    child: switch (kind) {
                      _CardKind.resume => _ResumeCard(
                        item: item,
                        width: cardW,
                        height: imageH,
                        backdrop: widget.backdropFor(item, 780),
                        logo: widget.logoFor(item),
                        fallbackImage: _posterUrl(
                          item,
                          imageH,
                          ImageType.thumb,
                        ),
                      ),
                      _CardKind.landscape => _LandscapeCard(
                        item: item,
                        width: cardW,
                        height: imageH,
                        url:
                            _posterUrl(item, imageH, ImageType.thumb) ??
                            widget.backdropFor(item, 780),
                      ),
                      _ => _PosterCard(
                        item: item,
                        width: cardW,
                        height: imageH,
                        url: _posterUrl(item, imageH, ImageType.poster),
                      ),
                    },
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  String? _posterUrl(AggregatedItem item, double height, ImageType type) {
    if (item.serverId == 'seerr') {
      return seerrTmdbImageUrl(
            (type == ImageType.thumb
                    ? item.rawData['BackdropPath']
                    : item.rawData['PosterPath'])
                as String?,
            type == ImageType.thumb ? 780 : 342,
          ) ??
          item.rawData['ImageUrl'] as String? ??
          seerrItemThumbUrl(item);
    }
    final api = widget.host.imageApiFor(item.serverId);
    final scale = MediaQuery.devicePixelRatioOf(context);
    return resolveRowImageUrl(
      item,
      api,
      height,
      type,
      item.type == 'Episode' && type == ImageType.poster,
      scale,
      isMyMediaRow: widget.row.rowType == HomeRowType.libraryTiles,
    );
  }
}

class _PosterCard extends StatelessWidget {
  final AggregatedItem item;
  final double width;
  final double height;
  final String? url;

  const _PosterCard({
    required this.item,
    required this.width,
    required this.height,
    required this.url,
  });

  @override
  Widget build(BuildContext context) {
    final reason = item.rawData['BunoReason'] as String?;
    final sub = reason != null && reason.isNotEmpty
        ? reason
        : [
            if (item.type == 'Episode' && item.parentIndexNumber != null)
              'S${item.parentIndexNumber} E${item.indexNumber ?? ''}'
            else if (item.productionYear != null)
              '${item.productionYear}',
            if (item.genres.isNotEmpty) item.genres.first,
          ].join(' · ');
    final played = item.playedPercentage;
    final title = item.type == 'Episode'
        ? (item.seriesName ?? item.name)
        : item.name;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: width,
            height: height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                NavArtwork(
                  url: url,
                  width: width,
                  height: height,
                  fallback: _TitleFallback(title: title),
                ),
                ...bunoRankOverlay(item.rawData),
                if (played != null && played > 0 && played < 100)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 3,
                    child: FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: played / 100,
                      child: ColoredBox(color: Nav.accent),
                    ),
                  ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.fromBorderSide(
                      BorderSide(color: Nav.hairline),
                    ),
                    borderRadius: BorderRadius.all(Radius.circular(10)),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Nav.style(14, weight: FontWeight.w500, height: 1.3),
        ),
        if (sub.isNotEmpty)
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Nav.style(12, color: Nav.textMuted, height: 1.3),
          ),
      ],
    );
  }
}

class _TitleFallback extends StatelessWidget {
  final String title;
  const _TitleFallback({required this.title});

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Nav.card,
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Text(
          title,
          textAlign: TextAlign.center,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: Nav.style(14, weight: FontWeight.w600, color: Nav.textMuted),
        ),
      ),
    ),
  );
}

class _LandscapeCard extends StatelessWidget {
  final AggregatedItem item;
  final double width;
  final double height;
  final String? url;

  const _LandscapeCard({
    required this.item,
    required this.width,
    required this.height,
    required this.url,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            NavArtwork(url: url, width: width, height: height),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x00000000), Color(0xB3000000)],
                  stops: [0.45, 1],
                ),
              ),
            ),
            Positioned(
              left: 12,
              right: 12,
              bottom: 10,
              child: Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Nav.style(15, weight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Continue Watching: a dark 16:9 card with the logo centred on the art, and
/// a lower strip with play, progress, the episode and time left.
class _ResumeCard extends StatelessWidget {
  final AggregatedItem item;
  final double width;
  final double height;
  final String? backdrop;
  final String? logo;
  final String? fallbackImage;

  const _ResumeCard({
    required this.item,
    required this.width,
    required this.height,
    required this.backdrop,
    required this.logo,
    required this.fallbackImage,
  });

  @override
  Widget build(BuildContext context) {
    final position = item.playbackPosition;
    final runtime = item.runtime;
    final pct = item.playedPercentage != null
        ? item.playedPercentage! / 100
        : (position != null && runtime != null && runtime.inSeconds > 0
              ? position.inSeconds / runtime.inSeconds
              : 0.0);
    String? left;
    if (position != null && runtime != null && runtime > position) {
      final m = (runtime - position).inMinutes;
      left = m >= 60
          ? '${m ~/ 60}h ${m % 60}m left'
          : '${math.max(1, m)}m left';
    }
    final ep = item.type == 'Episode'
        ? 'S${item.parentIndexNumber ?? '?'} E${item.indexNumber ?? '?'}'
        : null;
    final title = item.type == 'Episode'
        ? (item.seriesName ?? item.name)
        : item.name;

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            NavArtwork(
              url: backdrop ?? fallbackImage,
              width: width,
              height: height,
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x14000000),
                    Color(0x33000000),
                    Color(0xE6171717),
                  ],
                  stops: [0, 0.55, 1],
                ),
              ),
            ),
            Positioned(
              left: width * 0.11,
              right: width * 0.11,
              top: height * 0.12,
              bottom: 40,
              child: Center(
                child: logo != null
                    ? NavArtwork(
                        url: logo,
                        width: width * 0.78,
                        height: height * 0.36,
                        fit: BoxFit.contain,
                        fallback: _ResumeTitle(title: title),
                      )
                    : _ResumeTitle(title: title),
              ),
            ),
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: Row(
                children: [
                  const Icon(
                    Icons.play_arrow_rounded,
                    size: 16,
                    color: Nav.resumeText,
                  ),
                  const SizedBox(width: 6),
                  NavProgressTrack(value: pct),
                  if (ep != null) ...[
                    const SizedBox(width: 8),
                    Text(ep, style: Nav.style(13, color: Nav.resumeText)),
                  ],
                  const Spacer(),
                  if (left != null)
                    Text(left, style: Nav.style(13, color: Nav.resumeText)),
                ],
              ),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                border: Border.fromBorderSide(
                  BorderSide(color: Color(0x1FFFFFFF)),
                ),
                borderRadius: BorderRadius.all(Radius.circular(12)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ResumeTitle extends StatelessWidget {
  final String title;
  const _ResumeTitle({required this.title});

  @override
  Widget build(BuildContext context) => Text(
    title,
    textAlign: TextAlign.center,
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: Nav.style(20, weight: FontWeight.w600, height: 1.2).copyWith(
      shadows: const [Shadow(blurRadius: 10, color: Color(0x99000000))],
    ),
  );
}

class _RailSkeleton extends StatelessWidget {
  final double gutter;
  final double width;
  final String? title;
  const _RailSkeleton({required this.gutter, required this.width, this.title});

  @override
  Widget build(BuildContext context) {
    final cardW = Nav.roomy(width) ? 144.0 : 124.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 12),
          child: title != null
              ? Text(title!, style: Nav.sectionTitle(width))
              : const NavSkeleton(width: 160, height: 20, radius: 6),
        ),
        SizedBox(
          height: cardW * 1.5,
          child: ListView.separated(
            physics: const NeverScrollableScrollPhysics(),
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: gutter),
            itemCount: 6,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (_, _) =>
                NavSkeleton(width: cardW, height: cardW * 1.5),
          ),
        ),
      ],
    );
  }
}

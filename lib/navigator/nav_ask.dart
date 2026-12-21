import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';

import '../data/models/aggregated_item.dart';
import '../preference/user_preferences.dart';
import '../util/platform_detection.dart';
import 'nav_prefs.dart';
import 'nav_ui.dart';

/// One title Ask may suggest, with what it knows of where it came from.
class NavAskCandidate {
  final AggregatedItem item;
  final String? imageUrl;

  /// Lower is better: the title's place in BunoFlix's own rows.
  final int rank;

  const NavAskCandidate({required this.item, this.imageUrl, this.rank = 999});
}

/// Ask BunoFlix: describe what you feel like watching, and Apple's on-device
/// model picks from BunoFlix's own recommendations, the library and Seerr.
class NavAsk {
  const NavAsk._();

  static const _channel = MethodChannel('bunoflix/ask');

  /// "available", "needsAppleIntelligence", "preparing" or "unsupported".
  static final status = ValueNotifier<String>('unsupported');

  /// Home fills these in: what Ask can choose from, and how a pick opens.
  static List<NavAskCandidate> Function()? candidates;
  static void Function(AggregatedItem item, {required bool play})? openItem;

  static bool get _supportedPlatform =>
      !kIsWeb && PlatformDetection.isIOS && !PlatformDetection.isAppleTV;

  static Future<void> init() async {
    if (!_supportedPlatform) return;
    try {
      final s = await _channel.invokeMethod<String>('availability');
      status.value = s ?? 'unsupported';
    } catch (_) {
      status.value = 'unsupported';
    }
  }

  static bool get available =>
      _supportedPlatform &&
      NavPrefs.enabled &&
      GetIt.instance<UserPreferences>().get(NavPrefs.ask) &&
      status.value != 'unsupported';

  static Future<void> open(BuildContext context) async {
    HapticFeedback.lightImpact();
    unawaited(init());
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close Ask BunoFlix',
      barrierColor: const Color(0x99000000),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (_, _, _) => const _AskOverlay(),
      transitionBuilder: (_, anim, _, child) => FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
        child: SlideTransition(
          position: Tween(begin: const Offset(0, 0.04), end: Offset.zero)
              .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
          child: child,
        ),
      ),
    );
  }

  // ── Steps ───────────────────────────────────────────────────────────────

  static Future<_AskResult> _ask(String question) async {
    if (status.value != 'available') {
      await init();
    }
    switch (status.value) {
      case 'needsAppleIntelligence':
        return const _AskResult.message(
          'Turn on Apple Intelligence in Settings › Apple Intelligence & Siri, then ask again.',
        );
      case 'preparing':
        return const _AskResult.message(
          'Apple Intelligence is still downloading its model. Try again in a little while.',
        );
      case 'unsupported':
        return const _AskResult.message("This device can't run Apple's on-device model.");
    }

    final pool = candidates?.call() ?? const <NavAskCandidate>[];
    if (pool.isEmpty) {
      return const _AskResult.message('Home is still loading. Ask again in a moment.');
    }

    Map<String, dynamic> filters = const {};
    try {
      final raw = await _channel.invokeMethod<Map>('parse', {'question': question});
      filters = Map<String, dynamic>.from(raw ?? const {});
    } on PlatformException catch (e) {
      return _AskResult.message(e.message ?? 'Something went wrong.');
    }

    final shortlist = _shortlist(pool, filters);
    if (shortlist.isEmpty) {
      return const _AskResult.message(
        "Nothing in your rows or library fits that. Try a broader request.",
      );
    }
    try {
      final raw = await _channel.invokeMethod<Map>('pick', {
        'question': question,
        'candidates': [
          for (final c in shortlist) {'id': c.item.id, 'line': _line(c)},
        ],
      });
      final reply = (raw?['reply'] as String?)?.trim() ?? '';
      final byId = {for (final c in shortlist) c.item.id: c};
      final picks = <_AskPick>[];
      for (final p in (raw?['picks'] as List? ?? const [])) {
        final m = Map<String, dynamic>.from(p as Map);
        final c = byId[m['id']];
        if (c != null && picks.every((x) => x.candidate.item.id != c.item.id)) {
          picks.add(_AskPick(c, (m['why'] as String?) ?? ''));
        }
      }
      if (picks.isEmpty) {
        // The model came back empty-handed: the shortlist's top still helps.
        for (final c in shortlist.take(3)) {
          picks.add(_AskPick(c, c.item.rawData['BunoReason'] as String? ?? ''));
        }
      }
      return _AskResult(reply.isEmpty ? 'Here are a few picks.' : reply, picks);
    } on PlatformException catch (e) {
      return _AskResult.message(e.message ?? 'Something went wrong.');
    }
  }

  static const _languageCodes = {
    'hindi': 'hi', 'english': 'en', 'japanese': 'ja', 'korean': 'ko',
    'tamil': 'ta', 'telugu': 'te', 'malayalam': 'ml', 'kannada': 'kn',
    'marathi': 'mr', 'bengali': 'bn', 'punjabi': 'pa', 'spanish': 'es',
    'french': 'fr', 'german': 'de', 'italian': 'it', 'chinese': 'zh',
    'mandarin': 'zh', 'cantonese': 'zh', 'turkish': 'tr', 'thai': 'th',
  };

  static const _moodGenres = {
    'light': ['comedy', 'family', 'romance', 'animation'],
    'fun': ['comedy', 'adventure', 'animation'],
    'funny': ['comedy'],
    'cozy': ['family', 'romance', 'comedy'],
    'feel': ['romance', 'comedy', 'drama', 'family'],
    'dark': ['thriller', 'crime', 'horror', 'mystery'],
    'scary': ['horror', 'thriller'],
    'intense': ['thriller', 'action', 'crime'],
    'tense': ['thriller', 'mystery'],
    'sad': ['drama'],
    'romantic': ['romance'],
    'epic': ['adventure', 'fantasy', 'action', 'science fiction'],
    'mind': ['mystery', 'science fiction', 'thriller'],
  };

  static List<NavAskCandidate> _shortlist(
    List<NavAskCandidate> pool,
    Map<String, dynamic> f,
  ) {
    final langs = [
      for (final l in (f['languages'] as List? ?? const []))
        _languageCodes[l.toString().toLowerCase()] ?? l.toString().toLowerCase(),
    ];
    final genres = [
      for (final g in (f['genres'] as List? ?? const [])) g.toString().toLowerCase(),
    ];
    final mood = (f['mood'] as String? ?? '').toLowerCase();
    final moodGenres = <String>{
      for (final e in _moodGenres.entries)
        if (mood.contains(e.key)) ...e.value,
    };
    final maxMin = (f['maxMinutes'] as num?)?.toInt() ?? 0;
    final kind = (f['kind'] as String? ?? 'any').toLowerCase();
    final unwatched = f['unwatchedOnly'] == true;
    final query = (f['titleQuery'] as String? ?? '').toLowerCase().trim();

    final seen = <String>{};
    final scored = <(NavAskCandidate, double)>[];
    for (final c in pool) {
      final item = c.item;
      if (item.rawData['BunoMood'] != null) continue;
      final key = '${item.name.toLowerCase()}|${item.productionYear}';
      if (!seen.add(key)) continue;
      final isShow = item.type == 'Series' || item.type == 'tv' || item.type == 'Episode';
      if (kind == 'movie' && isShow) continue;
      if (kind == 'show' && !isShow) continue;
      if (unwatched && item.isPlayed) continue;
      final minutes = item.runtime?.inMinutes;
      if (maxMin > 0 && minutes != null && minutes > maxMin && !isShow) continue;

      var score = 0.0;
      final lang = (item.originalLanguage ?? item.rawData['OriginalLanguage'] as String? ?? '')
          .toLowerCase();
      if (langs.isNotEmpty) {
        if (langs.any((l) => lang.startsWith(l))) {
          score += 4;
        } else if (lang.isNotEmpty) {
          continue;
        }
      }
      final g = item.genres.map((e) => e.toLowerCase()).toList();
      final genreHits = genres.where((x) => g.any((y) => y.contains(x))).length;
      if (genres.isNotEmpty && genreHits == 0) score -= 2;
      score += genreHits * 3;
      score += moodGenres.where((x) => g.any((y) => y.contains(x))).length * 1.5;
      if (query.isNotEmpty) {
        final hay = '${item.name} ${item.overview ?? ''}'.toLowerCase();
        if (hay.contains(query)) score += 8;
      }
      if (item.serverId != 'seerr') score += 1.5;
      if (item.isPlayed) score -= 1;
      score += (item.communityRating ?? 6) / 4;
      score -= c.rank / 60;
      scored.add((c, score));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final s in scored.take(24)) s.$1];
  }

  static String _line(NavAskCandidate c) {
    final i = c.item;
    final isShow = i.type == 'Series' || i.type == 'tv';
    final parts = <String>[
      i.name,
      if (i.productionYear != null) '${i.productionYear}',
      isShow ? 'show' : 'movie',
      if (i.genres.isNotEmpty) i.genres.take(3).join('/'),
      if (i.runtime != null && !isShow) '${i.runtime!.inMinutes} min',
      if ((i.originalLanguage ?? '').isNotEmpty) 'lang ${i.originalLanguage}',
      i.serverId == 'seerr' ? 'not in library' : 'in library',
      if (i.isPlayed) 'watched',
    ];
    final overview = i.overview;
    if (overview != null && overview.isNotEmpty) {
      parts.add(overview.length > 110 ? '${overview.substring(0, 110)}…' : overview);
    }
    return parts.join(' · ');
  }
}

class _AskPick {
  final NavAskCandidate candidate;
  final String why;
  const _AskPick(this.candidate, this.why);
}

class _AskResult {
  final String reply;
  final List<_AskPick> picks;
  const _AskResult(this.reply, this.picks);
  const _AskResult.message(this.reply) : picks = const [];
}

class _Turn {
  final String question;
  _AskResult? result;
  _Turn(this.question);
}

class _AskOverlay extends StatefulWidget {
  const _AskOverlay();

  @override
  State<_AskOverlay> createState() => _AskOverlayState();
}

class _AskOverlayState extends State<_AskOverlay> {
  final _field = TextEditingController();
  final _focus = FocusNode();
  final _turns = <_Turn>[];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final q = _field.text.trim();
    if (q.isEmpty || _busy) return;
    HapticFeedback.selectionClick();
    final turn = _Turn(q);
    setState(() {
      _turns
        ..clear()
        ..add(turn);
      _busy = true;
      _field.clear();
    });
    final result = await NavAsk._ask(q);
    if (!mounted) return;
    setState(() {
      turn.result = result;
      _busy = false;
    });
    HapticFeedback.lightImpact();
  }

  void _open(_AskPick pick, {required bool play}) {
    Navigator.of(context).pop();
    NavAsk.openItem?.call(pick.candidate.item, play: play);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final bottom = media.viewInsets.bottom > 0
        ? media.viewInsets.bottom + 10
        : media.padding.bottom + 16;
    final width = media.size.width;
    final panelWidth = width > 640 ? 560.0 : width - 24;

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned(
            top: media.padding.top + 14,
            left: 0,
            right: 0,
            child: Center(
              child: NavChip(
                leading: const Icon(Icons.lock_outline_rounded, size: 12, color: Nav.textMuted),
                text: 'Runs on this device · Apple Intelligence',
              ),
            ),
          ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            left: (width - panelWidth) / 2,
            width: panelWidth,
            bottom: bottom,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_turns.isNotEmpty)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: media.size.height * 0.55),
                    child: _Panel(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: _TurnView(
                          turn: _turns.last,
                          busy: _busy,
                          onOpen: _open,
                        ),
                      ),
                    ),
                  ),
                if (_turns.isNotEmpty) const SizedBox(height: 10),
                _Panel(
                  radius: 26,
                  child: SizedBox(
                    height: 52,
                    child: Row(
                      children: [
                        const SizedBox(width: 16),
                        Icon(Icons.auto_awesome_outlined, size: 18, color: Nav.accent),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _field,
                            focusNode: _focus,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _send(),
                            style: Nav.style(15),
                            cursorColor: Nav.accent,
                            decoration: InputDecoration(
                              isCollapsed: true,
                              border: InputBorder.none,
                              hintText: 'What do you feel like watching?',
                              hintStyle: Nav.style(15, color: Nav.textMuted),
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(7),
                          child: Material(
                            color: Nav.accent,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: _send,
                              child: SizedBox(
                                width: 38,
                                height: 38,
                                child: _busy
                                    ? const Padding(
                                        padding: EdgeInsets.all(11),
                                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                      )
                                    : const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 20),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  final Widget child;
  final double radius;
  const _Panel({required this.child, this.radius = 24});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xF2202020),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: const Color(0x1FFFFFFF)),
        boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 30, offset: Offset(0, 10))],
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class _TurnView extends StatelessWidget {
  final _Turn turn;
  final bool busy;
  final void Function(_AskPick, {required bool play}) onOpen;

  const _TurnView({required this.turn, required this.busy, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final result = turn.result;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 300),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: Nav.accent,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(turn.question, style: Nav.style(15, height: 1.35)),
          ),
        ),
        const SizedBox(height: 12),
        if (result == null)
          Row(
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: Nav.textMuted),
              ),
              const SizedBox(width: 8),
              Text('Checking your rows, library and Seerr…',
                  style: Nav.style(13, color: Nav.textMuted)),
            ],
          )
        else ...[
          for (final p in result.picks) ...[
            _PickRow(pick: p, onOpen: onOpen),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 4),
          Text(result.reply, style: Nav.style(14, color: const Color(0xD9FFFFFF), height: 1.45)),
        ],
      ],
    );
  }
}

class _PickRow extends StatelessWidget {
  final _AskPick pick;
  final void Function(_AskPick, {required bool play}) onOpen;
  const _PickRow({required this.pick, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final item = pick.candidate.item;
    final inLibrary = item.serverId != 'seerr';
    final facts = [
      if (item.productionYear != null) '${item.productionYear}',
      if (item.genres.isNotEmpty) item.genres.first,
      if (item.runtime != null && item.type != 'Series') '${item.runtime!.inMinutes}m',
    ].join(' · ');
    return NavPressable(
      onTap: () => onOpen(pick, play: false),
      semanticLabel: item.name,
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: const Color(0x0FFFFFFF),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: NavArtwork(url: pick.candidate.imageUrl, width: 48, height: 72),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: Nav.style(15, weight: FontWeight.w600)),
                  if (facts.isNotEmpty)
                    Text(facts, style: Nav.style(12, color: Nav.textMuted)),
                  if (pick.why.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(pick.why, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: Nav.style(12, color: Nav.accent)),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            inLibrary
                ? NavPrimaryPill(label: 'Play', height: 34, icon: null, onPressed: () => onOpen(pick, play: true))
                : NavGlassPill(label: 'Request', height: 34, onPressed: () => onOpen(pick, play: false)),
          ],
        ),
      ),
    );
  }
}

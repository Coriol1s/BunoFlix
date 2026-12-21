import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:playback_core/playback_core.dart';

import '../data/models/aggregated_item.dart';
import '../data/repositories/search_repository.dart';
import '../data/services/media_server_client_factory.dart';
import '../preference/user_preferences.dart';
import '../ui/navigation/destinations.dart';
import '../ui/navigation/playback_launcher.dart';
import '../util/platform_detection.dart';
import 'nav_detail_bits.dart';
import 'nav_prefs.dart';
import 'nav_scene.dart';
import 'nav_ui.dart';

/// One title Ask may suggest, with what it knows of where it came from.
class NavAskCandidate {
  final AggregatedItem item;
  final String? imageUrl;

  /// Lower is better: the title's place in BunoFlix's own rows.
  final int rank;

  const NavAskCandidate({required this.item, this.imageUrl, this.rank = 999});
}

/// Ask Buno: say or type what you want, and it finds, plays, opens or
/// answers. Apple's on-device model reads the request and picks; BunoFlix's
/// rows, library, Seerr and a film's subtitles are what it picks from.
class NavAsk {
  const NavAsk._();

  static const _channel = MethodChannel('bunoflix/ask');

  /// "available", "needsAppleIntelligence", "preparing" or "unsupported".
  static final status = ValueNotifier<String>('unsupported');

  /// Home fills these in: what Ask can choose from, and how a Seerr pick
  /// opens.
  static List<NavAskCandidate> Function()? candidates;
  static void Function(AggregatedItem item, {required bool play})? openItem;

  /// The title page on screen, for "who directed this?".
  static AggregatedItem? onScreen;

  static final _partial = StreamController<(int, String)>.broadcast();
  static final _heard = StreamController<(String, bool)>.broadcast();
  static bool _wired = false;

  static bool get _supportedPlatform =>
      !kIsWeb && PlatformDetection.isIOS && !PlatformDetection.isAppleTV;

  static Future<void> init() async {
    if (!_supportedPlatform) return;
    if (!_wired) {
      _wired = true;
      _channel.setMethodCallHandler((call) async {
        final a = Map<String, dynamic>.from(call.arguments as Map? ?? const {});
        if (call.method == 'askPartial') {
          _partial.add(((a['token'] as num?)?.toInt() ?? 0, a['text'] as String? ?? ''));
        } else if (call.method == 'askHeard') {
          _heard.add((a['text'] as String? ?? '', a['final'] == true));
        }
        return null;
      });
    }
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
    if (status.value == 'available') {
      unawaited(_channel.invokeMethod('prewarm').catchError((_) {}));
    }
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close Ask Buno',
      barrierColor: const Color(0x66000000),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (dialogContext, _, _) => _AskOverlay(host: context),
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

  // ── Understanding the request ───────────────────────────────────────────

  static String? _unavailableMessage() => switch (status.value) {
    'needsAppleIntelligence' =>
      'Turn on Apple Intelligence in Settings › Apple Intelligence & Siri, then ask again.',
    'preparing' =>
      'Apple Intelligence is still downloading its model. Try again in a little while.',
    'unsupported' => "This device can't run Apple's on-device model.",
    _ => null,
  };

  static final _quoteRx = RegExp('["\u201C\u201D]([^"\u201C\u201D]{3,})["\u201C\u201D]');

  /// Requests that need no model, answered at once.
  static Map<String, dynamic>? _quickRoute(String q) {
    final t = q.trim().toLowerCase().replaceAll(RegExp(r'[.!?]+$'), '');
    if (RegExp(r'^(play|watch|start)( the)? next( episode)?$').hasMatch(t) ||
        t == 'next episode' ||
        RegExp(r'^(continue|keep) watching$').hasMatch(t)) {
      return {'action': 'next'};
    }
    final m = RegExp(r'^(resume|continue|play|watch|open|show me|request|get)\s+(.+)$').firstMatch(t);
    if (m != null &&
        !t.contains(' where ') &&
        !t.contains('scene') &&
        !t.contains('something') &&
        !t.contains(' like ') &&
        !RegExp(r'\b(movie|film|show|series|anime)s?\b').hasMatch(m.group(2)!)) {
      final action = switch (m.group(1)!) {
        'open' || 'show me' => 'open',
        'request' || 'get' => 'request',
        _ => 'play',
      };
      return {'action': action, 'title': q.trim().substring(m.group(1)!.length).trim()};
    }
    return null;
  }

  static Future<Map<String, dynamic>> _route(String q) async {
    final quick = _quickRoute(q);
    if (quick != null) return quick;
    final raw = await _channel.invokeMethod<Map>('route', {
      'question': q,
      if (onScreen != null) 'onScreen': onScreen!.name,
    });
    final r = Map<String, dynamic>.from(raw ?? const {});
    // "Go to the scene where…", "the part where…": a moment, whatever the
    // model called it.
    final lower = q.toLowerCase();
    if (RegExp(r'\b(scene|moment|part where|bit where|jump to where|skip to where)\b').hasMatch(lower) &&
        r['action'] != 'scene') {
      r['action'] = 'scene';
    }
    if (r['action'] == 'scene' && '${r['scene'] ?? ''}'.trim().isEmpty) r['scene'] = q;
    // A line in quotes is the line, whatever the model made of it.
    final quoted = _quoteRx.firstMatch(q)?.group(1);
    if (quoted != null &&
        (r['action'] == 'scene' || q.toLowerCase().contains('scene') || q.toLowerCase().contains('says'))) {
      r['action'] = 'scene';
      r['quote'] = quoted;
    }
    return r;
  }

  // ── Finding titles ──────────────────────────────────────────────────────

  static String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  /// The library titles [name] could mean, best match first.
  static Future<List<AggregatedItem>> _findInLibrary(String name) async {
    final out = <AggregatedItem>[];
    final wanted = _norm(name);
    for (final c in candidates?.call() ?? const <NavAskCandidate>[]) {
      if (c.item.serverId == 'seerr') continue;
      final n = _norm(c.item.type == 'Episode' ? (c.item.seriesName ?? '') : c.item.name);
      if (n == wanted && c.item.type != 'Episode') out.add(c.item);
    }
    try {
      final found = await GetIt.instance<SearchRepository>().search(
        name,
        includeItemTypes: const ['Movie', 'Series'],
        limit: 8,
      );
      for (final f in found) {
        if (out.every((o) => o.id != f.id)) out.add(f);
      }
    } catch (_) {}
    int rank(AggregatedItem i) {
      final n = _norm(i.name);
      if (n == wanted) return 0;
      if (n.startsWith(wanted) || wanted.startsWith(n)) return 1;
      if (n.contains(wanted) || wanted.contains(n)) return 2;
      return 3;
    }

    out.sort((a, b) => rank(a).compareTo(rank(b)));
    return out;
  }

  static String? posterFor(AggregatedItem item, {int width = 160}) {
    if (item.serverId == 'seerr') return null;
    final api = GetIt.instance<MediaServerClientFactory>()
        .clientForServerOrActive(item.serverId)
        .imageApi;
    final id = item.type == 'Episode' ? (item.seriesId ?? item.id) : item.id;
    return api.getPrimaryImageUrl(id, maxWidth: width);
  }

  static String? backdropFor(AggregatedItem item) {
    if (item.serverId == 'seerr') return null;
    final api = GetIt.instance<MediaServerClientFactory>()
        .clientForServerOrActive(item.serverId)
        .imageApi;
    return api.getBackdropImageUrl(item.id, maxWidth: 780);
  }

  static String _facts(AggregatedItem i) {
    final people = i.people;
    String who(String type, [int n = 3]) => people
        .where((p) => p['Type'] == type)
        .map((p) => p['Name'])
        .whereType<String>()
        .take(n)
        .join(', ');
    final studios = (i.rawData['Studios'] as List? ?? const [])
        .whereType<Map>()
        .map((s) => s['Name'])
        .whereType<String>()
        .take(3)
        .join(', ');
    final taglines = i.rawData['Taglines'];
    return [
      'Title: ${i.name}',
      if (i.productionYear != null) 'Year: ${i.productionYear}',
      'Type: ${i.type}',
      if (i.genres.isNotEmpty) 'Genres: ${i.genres.join(', ')}',
      if (who('Director').isNotEmpty) 'Directed by: ${who('Director')}',
      if (who('Writer').isNotEmpty) 'Written by: ${who('Writer')}',
      if (who('Producer').isNotEmpty) 'Produced by: ${who('Producer')}',
      if (who('Actor', 8).isNotEmpty) 'Starring: ${who('Actor', 8)}',
      if (studios.isNotEmpty) 'Studios: $studios',
      if (i.officialRating != null) 'Rated: ${i.officialRating}',
      if (i.communityRating != null) 'Rating: ${i.communityRating!.toStringAsFixed(1)} of 10',
      if (i.runtime != null) 'Runtime: ${i.runtime!.inMinutes} minutes',
      if (i.rawData['ChildCount'] is num) 'Seasons: ${i.rawData['ChildCount']}',
      if ((i.overview ?? '').isNotEmpty) 'Plot: ${i.overview}',
      if (taglines is List && taglines.isNotEmpty) 'Tagline: ${taglines.first}',
    ].join('\n');
  }

  static Future<AggregatedItem> _full(AggregatedItem item) async {
    if (item.serverId == 'seerr') return item;
    try {
      final client = GetIt.instance<MediaServerClientFactory>()
          .clientForServerOrActive(item.serverId);
      return AggregatedItem(
        id: item.id,
        serverId: item.serverId,
        rawData: Map<String, dynamic>.from(await client.userLibraryApi.getItem(item.id)),
      );
    } catch (_) {
      return item;
    }
  }

  // ── Doing it ────────────────────────────────────────────────────────────

  static Future<void> playAt(BuildContext context, AggregatedItem item, Duration at) async {
    final manager = GetIt.instance<PlaybackManager>();
    await launchPlayerWhilePreparing(
      context,
      manager: manager,
      destination: Destinations.videoPlayer,
      startPlayback: (session) async {
        await runPlaybackStart(session, () => manager.playItems([item], startPosition: at));
        return true;
      },
    );
  }

  static void play(BuildContext context, AggregatedItem item) {
    if (item.serverId == 'seerr') return openItem?.call(item, play: false);
    context.push(
      Destinations.item(item.id, serverId: item.serverId, autoPlay: true, playOnly: true),
    );
  }

  static void openTitle(BuildContext context, AggregatedItem item) {
    if (item.serverId == 'seerr') return openItem?.call(item, play: false);
    context.push(Destinations.item(item.id, serverId: item.serverId));
  }

  static Future<_AskResult> _run(String question, int token) async {
    if (status.value != 'available') await init();
    final unavailable = _unavailableMessage();
    if (unavailable != null) return _AskResult.message(unavailable);

    late Map<String, dynamic> r;
    try {
      r = await _route(question);
    } on PlatformException catch (e) {
      return _AskResult.message(e.message ?? 'Something went wrong.');
    }
    final action = (r['action'] as String? ?? 'recommend').toLowerCase();
    final title = (r['title'] as String? ?? '').trim();

    if (action == 'next') {
      final pool = candidates?.call() ?? const <NavAskCandidate>[];
      final next = pool
          .map((c) => c.item)
          .where((i) =>
              i.serverId != 'seerr' &&
              (i.type == 'Episode' || ((i.playedPercentage ?? 0) > 0 && !i.isPlayed)))
          .firstOrNull;
      if (next == null) {
        return const _AskResult.message("You're not in the middle of anything right now.");
      }
      final label = next.type == 'Episode'
          ? '${next.seriesName ?? next.name} S${next.parentIndexNumber} E${next.indexNumber}'
          : next.name;
      return _AskResult('Playing $label.', const [],
          card: _AskCard(item: next), autoAction: _AutoAction.play);
    }

    if (action == 'recommend' ||
        (title.isEmpty && onScreen == null && action != 'question' && action != 'scene')) {
      return _recommend(question, r);
    }

    AggregatedItem? item;
    if (title.isNotEmpty) {
      item = (await _findInLibrary(title)).firstOrNull;
    } else {
      item = onScreen;
    }

    if (item == null) {
      if (title.isEmpty) return const _AskResult.message('Which title do you mean?');
      return _AskResult("$title isn't in your library.", const [], seerrQuery: title);
    }

    switch (action) {
      case 'scene':
        if (item.type == 'Series') {
          return _AskResult(
            'Finding a scene works for films and single episodes. Open the episode, then ask again.',
            const [],
            card: _AskCard(item: item),
          );
        }
        try {
          final found = await NavSceneFinder.find(
            item,
            quote: r['quote'] as String? ?? '',
            description: r['scene'] as String? ?? '',
            channel: _channel,
            question: question,
          );
          if (found.matches.isEmpty) {
            return _AskResult(
                [found.problem ?? "I couldn't find that scene.", ?found.note].join(' '), const [],
                card: _AskCard(item: found.item));
          }
          return _AskResult(
              found.matches.first.approximate
                  ? found.note ?? ''
                  : ['Found it in ${found.item.name}.', ?found.note].join(' '),
              const [],
              card: _AskCard(item: found.item, scenes: found.matches));
        } catch (_) {
          return _AskResult("I couldn't read ${item.name}'s subtitles.", const [],
              card: _AskCard(item: item));
        }
      case 'question':
        final full = await _full(item);
        try {
          final raw = await _channel.invokeMethod<Map>('answer', {
            'question': question,
            'context': _facts(full),
            'token': token,
          });
          return _AskResult((raw?['reply'] as String? ?? '').trim(), const [],
              card: _AskCard(item: full));
        } on PlatformException catch (e) {
          return _AskResult.message(e.message ?? 'Something went wrong.');
        }
      case 'open':
        return _AskResult('Opening ${item.name}.', const [],
            card: _AskCard(item: item), autoAction: _AutoAction.open);
      case 'request':
      case 'watchlist':
        return _AskResult('${item.name} is already in your library.', const [],
            card: _AskCard(item: item));
      default:
        final resume = (item.playedPercentage ?? 0) > 0 && !item.isPlayed;
        return _AskResult('${resume ? 'Resuming' : 'Playing'} ${item.name}.', const [],
            card: _AskCard(item: item), autoAction: _AutoAction.play);
    }
  }

  static Future<_AskResult> _recommend(String question, Map<String, dynamic> filters) async {
    final pool = candidates?.call() ?? const <NavAskCandidate>[];
    if (pool.isEmpty) {
      return const _AskResult.message('Home is still loading. Ask again in a moment.');
    }
    final shortlist = _shortlist(pool, filters);
    if (shortlist.isEmpty) {
      return const _AskResult.message('Nothing in your rows or library fits that. Try a broader request.');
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

enum _AutoAction { play, open }

class _AskCard {
  final AggregatedItem item;
  final List<NavSceneMatch> scenes;
  const _AskCard({required this.item, this.scenes = const []});
}

class _AskPick {
  final NavAskCandidate candidate;
  final String why;
  const _AskPick(this.candidate, this.why);
}

class _AskResult {
  final String reply;
  final List<_AskPick> picks;
  final _AskCard? card;
  final _AutoAction? autoAction;
  final String? seerrQuery;
  const _AskResult(this.reply, this.picks, {this.card, this.autoAction, this.seerrQuery});
  const _AskResult.message(this.reply)
      : picks = const [],
        card = null,
        autoAction = null,
        seerrQuery = null;
}

// ── The overlay ───────────────────────────────────────────────────────────

class _AskOverlay extends StatefulWidget {
  final BuildContext host;
  const _AskOverlay({required this.host});

  @override
  State<_AskOverlay> createState() => _AskOverlayState();
}

class _AskOverlayState extends State<_AskOverlay> {
  final _field = TextEditingController();
  final _focus = FocusNode();
  String? _question;
  _AskResult? _result;
  String _streamed = '';
  bool _busy = false;
  bool _listening = false;
  int _token = 0;
  int _sceneIndex = 0;
  StreamSubscription<(int, String)>? _partialSub;
  StreamSubscription<(String, bool)>? _heardSub;

  static const _suggestions = [
    'Something light in Hindi',
    'Play the next episode',
    "A short thriller I haven't seen",
  ];

  @override
  void initState() {
    super.initState();
    _partialSub = NavAsk._partial.stream.listen((e) {
      if (e.$1 == _token && mounted) setState(() => _streamed = e.$2);
    });
    _heardSub = NavAsk._heard.stream.listen((e) {
      if (!mounted) return;
      _field.text = e.$1;
      _field.selection = TextSelection.collapsed(offset: e.$1.length);
      if (e.$2) {
        setState(() => _listening = false);
        _send();
      }
    });
    _field.addListener(() {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    if (_listening) {
      unawaited(NavAsk._channel.invokeMethod('listenStop').catchError((_) {}));
    }
    _partialSub?.cancel();
    _heardSub?.cancel();
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _send([String? text]) async {
    final q = (text ?? _field.text).trim();
    if (q.isEmpty || _busy) return;
    if (_listening) {
      unawaited(NavAsk._channel.invokeMethod('listenStop').catchError((_) {}));
      _listening = false;
    }
    HapticFeedback.selectionClick();
    final token = ++_token;
    setState(() {
      _question = q;
      _result = null;
      _streamed = '';
      _busy = true;
      _sceneIndex = 0;
      _field.clear();
    });
    final result = await NavAsk._run(q, token);
    if (!mounted || token != _token) return;
    setState(() {
      _result = result;
      _busy = false;
    });
    HapticFeedback.lightImpact();
    final card = result.card;
    final auto = result.autoAction;
    if (card != null && auto != null) {
      await Future<void>.delayed(const Duration(milliseconds: 650));
      if (!mounted || token != _token) return;
      _leaveThen(
        (h) => auto == _AutoAction.play
            ? NavAsk.play(h, card.item)
            : NavAsk.openTitle(h, card.item),
      );
    }
  }

  Future<void> _toggleMic() async {
    HapticFeedback.selectionClick();
    if (_listening) {
      await NavAsk._channel.invokeMethod('listenStop').catchError((_) {});
      if (!mounted) return;
      setState(() => _listening = false);
      if (_field.text.trim().isNotEmpty) await _send();
      return;
    }
    bool? ok;
    try {
      ok = await NavAsk._channel.invokeMethod<bool>('listenStart');
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _listening = ok == true);
    if (ok != true) {
      ScaffoldMessenger.maybeOf(widget.host)?.showSnackBar(
        const SnackBar(
          content: Text(
            'Allow the microphone and speech recognition for BunoFlix in Settings to talk to Ask Buno.',
          ),
        ),
      );
    }
  }

  void _leaveThen(void Function(BuildContext host) go) {
    Navigator.of(context).pop();
    if (widget.host.mounted) go(widget.host);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final bottom = keyboard > 0 ? keyboard + 10 : media.padding.bottom + 16;
    final width = media.size.width;
    final panelWidth = width > 640 ? 560.0 : width - 24;
    final hasTurn = _question != null;

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).maybePop(),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                child: const SizedBox.expand(),
              ),
            ),
          ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            left: (width - panelWidth) / 2,
            width: panelWidth,
            bottom: bottom,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (hasTurn)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: media.size.height * 0.58),
                    child: _Glass(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: _turnView(),
                      ),
                    ),
                  )
                else
                  SizedBox(
                    height: 36,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _suggestions.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (_, i) => NavPressable(
                        onTap: () => _send(_suggestions[i]),
                        semanticLabel: _suggestions[i],
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: const Color(0x29FFFFFF),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: const Color(0x1FFFFFFF)),
                          ),
                          child: Text(_suggestions[i], style: Nav.style(14)),
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                _composer(),
              ],
            ),
          ),
          if (!hasTurn)
            Positioned(
              top: media.padding.top + 14,
              left: 0,
              right: 0,
              child: const Center(
                child: NavChip(
                  leading: Icon(Icons.lock_outline_rounded, size: 12, color: Nav.textMuted),
                  text: 'Runs on this device · Apple Intelligence',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _composer() {
    final empty = _field.text.trim().isEmpty;
    final mic = empty || _listening;
    return _Glass(
      radius: 27,
      child: SizedBox(
        height: 54,
        child: Row(
          children: [
            const SizedBox(width: 12),
            const NavAskGlyph(size: 28),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _field,
                focusNode: _focus,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                style: Nav.style(16),
                cursorColor: Nav.accent,
                decoration: InputDecoration(
                  isCollapsed: true,
                  border: InputBorder.none,
                  hintText: _listening ? 'Listening…' : 'Ask about a movie or show…',
                  hintStyle: Nav.style(16, color: _listening ? Nav.accent : Nav.textMuted),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Material(
                color: _listening ? Nav.accent : const Color(0x29FFFFFF),
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _busy ? null : (mic ? _toggleMic : _send),
                  child: SizedBox(
                    width: 38,
                    height: 38,
                    child: _busy
                        ? const Padding(
                            padding: EdgeInsets.all(11),
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : Icon(
                            mic ? Icons.mic_none_rounded : Icons.arrow_upward_rounded,
                            color: Colors.white,
                            size: 20,
                            semanticLabel: mic ? 'Talk' : 'Send',
                          ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _turnView() {
    final result = _result;
    final card = result?.card;
    final reply = result?.reply ?? _streamed;
    final seerr = result?.seerrQuery;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 300),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: const Color(0x24FFFFFF),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(_question!, style: Nav.style(15, height: 1.35)),
          ),
        ),
        const SizedBox(height: 14),
        if (result == null && _streamed.isEmpty)
          Row(
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: Nav.textMuted),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder<String?>(
                valueListenable: NavSceneFinder.progress,
                builder: (_, step, _) => Text(
                  step ?? 'Thinking…',
                  style: Nav.style(13, color: Nav.textMuted),
                ),
              ),
            ],
          ),
        if (card != null) ...[
          if (card.scenes.isNotEmpty) _sceneCard(card) else _titleCard(card.item),
          const SizedBox(height: 12),
        ],
        if (result != null)
          for (final p in result.picks) ...[
            _PickRow(
              pick: p,
              onPlay: () => _leaveThen((h) => NavAsk.play(h, p.candidate.item)),
              onOpen: () => _leaveThen((h) => NavAsk.openTitle(h, p.candidate.item)),
            ),
            const SizedBox(height: 8),
          ],
        if (reply.isNotEmpty) Text(reply, style: Nav.style(16, height: 1.45)),
        if (seerr != null) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: NavGlassPill(
              label: 'Find it on Seerr',
              icon: Icons.search_rounded,
              height: 40,
              onPressed: () => _leaveThen(
                (h) => h.push(Destinations.searchRequestsWith(seerr)),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _titleCard(AggregatedItem item) {
    final inLibrary = item.serverId != 'seerr';
    final resume = (item.playedPercentage ?? 0) > 0 && !item.isPlayed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: NavArtwork(url: NavAsk.posterFor(item), width: 58, height: 86),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.type == 'Episode' ? (item.seriesName ?? item.name) : item.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Nav.style(17, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  NavTitleFacts(
                    item: item,
                    ratings: const {},
                    episodes: const [],
                    compact: true,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (inLibrary) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              NavPrimaryPill(
                label: resume ? 'Resume' : 'Play',
                height: 40,
                onPressed: () => _leaveThen((h) => NavAsk.play(h, item)),
              ),
              const SizedBox(width: 8),
              NavGlassPill(
                label: 'Open',
                height: 40,
                onPressed: () => _leaveThen((h) => NavAsk.openTitle(h, item)),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _sceneCard(_AskCard card) {
    final m = card.scenes[_sceneIndex.clamp(0, card.scenes.length - 1)];
    String clock(Duration d) {
      final h = d.inHours;
      final mm = (d.inMinutes % 60).toString().padLeft(2, '0');
      final ss = (d.inSeconds % 60).toString().padLeft(2, '0');
      return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: ColoredBox(
        color: const Color(0x0FFFFFFF),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 170,
              child: LayoutBuilder(
                builder: (context, c) => Stack(
                  fit: StackFit.expand,
                  children: [
                    NavArtwork(url: NavAsk.backdropFor(card.item), width: c.maxWidth, height: 170),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x00000000), Color(0xB3000000)],
                          stops: [0.35, 1],
                        ),
                      ),
                    ),
                    Positioned(left: 10, top: 10, child: NavChip(text: clock(m.at))),
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 12,
                      child: Text(
                        m.approximate ? m.line : '\u201C${m.line}\u201D',
                        textAlign: TextAlign.center,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: Nav.style(16, weight: FontWeight.w600, height: 1.3),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(card.item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: Nav.style(15, weight: FontWeight.w600)),
                        Text(
                            m.approximate
                                ? 'Roughly where the plot puts it'
                                : 'Starts 10 seconds before it',
                            style: Nav.style(12, color: Nav.textMuted)),
                      ],
                    ),
                  ),
                  NavPrimaryPill(
                    label: 'Play scene',
                    height: 40,
                    onPressed: () => _leaveThen((h) => NavAsk.playAt(h, card.item, m.start)),
                  ),
                ],
              ),
            ),
            if (card.scenes.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: NavGlassPill(
                    label: 'Not this one, next match',
                    height: 34,
                    onPressed: () => setState(
                      () => _sceneIndex = (_sceneIndex + 1) % card.scenes.length,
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

class _Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  const _Glass({required this.child, this.radius = 28});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 30, sigmaY: 30),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0x9E303032),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: const Color(0x1FFFFFFF)),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _PickRow extends StatelessWidget {
  final _AskPick pick;
  final VoidCallback onPlay;
  final VoidCallback onOpen;
  const _PickRow({required this.pick, required this.onPlay, required this.onOpen});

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
      onTap: onOpen,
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
                  if (facts.isNotEmpty) Text(facts, style: Nav.style(12, color: Nav.textMuted)),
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
                ? NavPrimaryPill(label: 'Play', height: 34, icon: null, onPressed: onPlay)
                : NavGlassPill(label: 'Request', height: 34, onPressed: onOpen),
          ],
        ),
      ),
    );
  }
}

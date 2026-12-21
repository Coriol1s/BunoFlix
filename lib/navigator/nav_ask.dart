import 'dart:async';
import 'dart:math' as math;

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
import 'nav_glass.dart';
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
      barrierColor: const Color(0x2E000000),
      transitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (dialogContext, _, _) => _AskOverlay(host: context),
      // Rises out of the Ask button at the bottom, like Navigator's.
      transitionBuilder: (_, anim, _, child) {
        final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            alignment: Alignment.bottomCenter,
            scale: Tween(begin: 0.94, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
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

  /// Stops waiting on the answer; a late reply is ignored.
  void _stop() {
    HapticFeedback.selectionClick();
    setState(() {
      _token++;
      _busy = false;
      _result ??= const _AskResult.message('Stopped.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final bottom = keyboard > 0 ? keyboard + 10 : media.padding.bottom + 14;
    final width = media.size.width;
    final panelWidth = math.min(width - 24, 560.0);
    final hasTurn = _question != null;
    final anim = ModalRoute.of(context)?.animation;

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.of(context).maybePop(),
            ),
          ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            left: (width - panelWidth) / 2,
            width: panelWidth,
            bottom: bottom,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AnimatedSize(
                  duration: const Duration(milliseconds: 360),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.bottomCenter,
                  child: !hasTurn
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxHeight: media.size.height * 0.5),
                            child: NavGlass(
                              radius: 30,
                              tint: 0.1,
                              fade: anim,
                              child: SingleChildScrollView(
                                reverse: true,
                                padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                                child: _turnView(),
                              ),
                            ),
                          ),
                        ),
                ),
                _composer(anim),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _composer(Animation<double>? anim) {
    final empty = _field.text.trim().isEmpty;
    final Widget action;
    if (_busy) {
      action = _CircleAction(
        light: true,
        onTap: _stop,
        child: Container(width: 11, height: 11, decoration: BoxDecoration(color: const Color(0xFF111114), borderRadius: BorderRadius.circular(2.5))),
      );
    } else if (!empty) {
      action = _CircleAction(
        light: true,
        onTap: _send,
        child: const Icon(Icons.arrow_upward_rounded, color: Color(0xFF111114), size: 20),
      );
    } else {
      action = _CircleAction(
        light: _listening,
        onTap: _toggleMic,
        child: Icon(
          _listening ? Icons.graphic_eq_rounded : Icons.mic_none_rounded,
          color: _listening ? const Color(0xFF111114) : const Color(0xB3FFFFFF),
          size: 20,
        ),
      );
    }
    return SizedBox(
      height: 54,
      child: NavGlass(
        radius: 27,
        tint: 0.12,
        fade: anim,
        child: Row(
          children: [
            const SizedBox(width: 14),
            const NavAskGlyph(size: 26),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _field,
                focusNode: _focus,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                style: Nav.style(17),
                cursorColor: Colors.white,
                decoration: InputDecoration(
                  isCollapsed: true,
                  border: InputBorder.none,
                  hintText: _listening ? 'Listening…' : 'Ask about a movie or show…',
                  hintStyle: Nav.style(17, color: const Color(0x8CFFFFFF)),
                ),
              ),
            ),
            Padding(padding: const EdgeInsets.all(8), child: action),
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
    final thinking = _busy && _streamed.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 320),
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
            decoration: BoxDecoration(
              color: const Color(0x24FFFFFF),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(_question!, style: Nav.style(16, height: 1.3)),
          ),
        ),
        const SizedBox(height: 14),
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
            const SizedBox(height: 10),
          ],
        if (thinking)
          ValueListenableBuilder<String?>(
            valueListenable: NavSceneFinder.progress,
            builder: (_, step, _) => _Thinking(label: step ?? 'Thinking'),
          )
        else if (reply.isNotEmpty)
          Text(reply, style: Nav.style(17, height: 1.4)),
        if (seerr != null) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: _SmallPill(
              label: 'Find it on Seerr',
              icon: Icons.search_rounded,
              onTap: () => _leaveThen((h) => h.push(Destinations.searchRequestsWith(seerr))),
            ),
          ),
        ],
      ],
    );
  }

  Widget _titleCard(AggregatedItem item) {
    final inLibrary = item.serverId != 'seerr';
    final resume = (item.playedPercentage ?? 0) > 0 && !item.isPlayed;
    final kind = switch (item.type) {
      'Series' => 'TV show',
      'Episode' => 'Episode',
      'Movie' => 'Movie',
      _ => item.type,
    };
    final line = [kind, ...item.genres.take(2)].join(' · ');
    final seasons = item.rawData['ChildCount'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: NavArtwork(url: NavAsk.posterFor(item), width: 58, height: 86),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.type == 'Episode' ? (item.seriesName ?? item.name) : item.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Nav.style(18, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  Text(line, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: Nav.style(14, color: const Color(0xA6FFFFFF))),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (item.productionYear != null) _FactChip(text: '${item.productionYear}'),
                      if (seasons is num && item.type == 'Series')
                        _FactChip(text: '$seasons Season${seasons == 1 ? '' : 's'}'),
                      if (item.runtime != null && item.type != 'Series')
                        _FactChip(text: _runtime(item.runtime!)),
                      if (item.communityRating != null)
                        _FactChip(leading: const NavImdbMark(), text: item.communityRating!.toStringAsFixed(1)),
                      if ((item.officialRating ?? '').isNotEmpty) _FactChip(text: item.officialRating!),
                    ],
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
              _SmallPill(
                label: resume ? 'Resume' : 'Play',
                icon: Icons.play_arrow_rounded,
                light: true,
                onTap: () => _leaveThen((h) => NavAsk.play(h, item)),
              ),
              const SizedBox(width: 8),
              _SmallPill(label: 'Open', onTap: () => _leaveThen((h) => NavAsk.openTitle(h, item))),
            ],
          ),
        ],
      ],
    );
  }

  static String _runtime(Duration d) =>
      d.inHours > 0 ? '${d.inHours}h ${d.inMinutes % 60}m' : '${d.inMinutes}m';

  Widget _sceneCard(_AskCard card) {
    final m = card.scenes[_sceneIndex.clamp(0, card.scenes.length - 1)];
    String clock(Duration d) {
      final h = d.inHours;
      final mm = (d.inMinutes % 60).toString().padLeft(2, '0');
      final ss = (d.inSeconds % 60).toString().padLeft(2, '0');
      return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(
            height: 160,
            child: LayoutBuilder(
              builder: (context, c) => Stack(
                fit: StackFit.expand,
                children: [
                  NavArtwork(url: NavAsk.backdropFor(card.item), width: c.maxWidth, height: 160),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0xC0000000)],
                        stops: [0.3, 1],
                      ),
                    ),
                  ),
                  Positioned(left: 10, top: 10, child: _FactChip(text: clock(m.at))),
                  Positioned(
                    left: 14,
                    right: 14,
                    bottom: 12,
                    child: Text(
                      m.approximate ? m.line : '\u201C${m.line}\u201D',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Nav.style(15, weight: FontWeight.w600, height: 1.3),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(card.item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: Nav.style(16, weight: FontWeight.w600)),
                  Text(
                    m.approximate ? 'Roughly where the plot puts it' : 'Starts 10 seconds before it',
                    style: Nav.style(13, color: const Color(0x99FFFFFF)),
                  ),
                ],
              ),
            ),
            _SmallPill(
              label: 'Play scene',
              icon: Icons.play_arrow_rounded,
              light: true,
              onTap: () => _leaveThen((h) => NavAsk.playAt(h, card.item, m.start)),
            ),
          ],
        ),
        if (card.scenes.length > 1) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: _SmallPill(
              label: 'Not this one',
              icon: Icons.arrow_forward_rounded,
              onTap: () => setState(() => _sceneIndex = (_sceneIndex + 1) % card.scenes.length),
            ),
          ),
        ],
      ],
    );
  }
}

/// "Thinking", with Navigator's little grid of dots pulsing beside it and a
/// light sweep across the word.
class _Thinking extends StatefulWidget {
  final String label;
  const _Thinking({required this.label});

  @override
  State<_Thinking> createState() => _ThinkingState();
}

class _ThinkingState extends State<_Thinking> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) {
        final t = _c.value;
        return Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: GridView.count(
                crossAxisCount: 3,
                mainAxisSpacing: 2.5,
                crossAxisSpacing: 2.5,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                children: [
                  for (var i = 0; i < 9; i++)
                    Builder(builder: (_) {
                      final phase = ((t * 9 - (i % 3 + i ~/ 3)) % 9) / 9;
                      final o = 0.35 + 0.65 * (1 - (phase - 0.15).abs().clamp(0.0, 1.0));
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: o.clamp(0.3, 1.0)),
                          borderRadius: BorderRadius.circular(1),
                        ),
                      );
                    }),
                ],
              ),
            ),
            const SizedBox(width: 10),
            ShaderMask(
              shaderCallback: (r) => LinearGradient(
                colors: const [Color(0x80FFFFFF), Colors.white, Color(0x80FFFFFF)],
                stops: [(t - 0.3).clamp(0.0, 1.0), t, (t + 0.3).clamp(0.0, 1.0)],
              ).createShader(r),
              child: Text(widget.label, style: Nav.style(16, color: Colors.white)),
            ),
          ],
        );
      },
    );
  }
}

class _CircleAction extends StatelessWidget {
  final bool light;
  final VoidCallback onTap;
  final Widget child;
  const _CircleAction({required this.light, required this.onTap, required this.child});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: light ? const Color(0xF2FFFFFF) : const Color(0x00FFFFFF),
        ),
        child: child,
      ),
    );
  }
}

class _FactChip extends StatelessWidget {
  final String text;
  final Widget? leading;
  const _FactChip({required this.text, this.leading});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0x1FFFFFFF),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x1AFFFFFF)),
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

class _SmallPill extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool light;
  final VoidCallback onTap;
  const _SmallPill({required this.label, this.icon, this.light = false, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final fg = light ? const Color(0xFF111114) : Colors.white;
    return NavPressable(
      onTap: onTap,
      semanticLabel: label,
      child: Container(
        height: 38,
        padding: EdgeInsets.fromLTRB(icon == null ? 16 : 12, 0, 16, 0),
        decoration: BoxDecoration(
          color: light ? const Color(0xF2FFFFFF) : const Color(0x24FFFFFF),
          borderRadius: BorderRadius.circular(19),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[Icon(icon, size: 18, color: fg), const SizedBox(width: 6)],
            Text(label, style: Nav.style(15, weight: FontWeight.w600, color: fg)),
          ],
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
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: NavArtwork(url: pick.candidate.imageUrl, width: 46, height: 68),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: Nav.style(16, weight: FontWeight.w600)),
                if (facts.isNotEmpty) Text(facts, style: Nav.style(13, color: const Color(0x99FFFFFF))),
                if (pick.why.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(pick.why, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: Nav.style(13, color: const Color(0xCCFFFFFF))),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _SmallPill(
            label: inLibrary ? 'Play' : 'Request',
            icon: inLibrary ? Icons.play_arrow_rounded : null,
            light: inLibrary,
            onTap: inLibrary ? onPlay : onOpen,
          ),
        ],
      ),
    );
  }
}

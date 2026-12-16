import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:server_core/server_core.dart';

import '../data/services/custom_external_lists_service.dart';
import '../preference/home_section_config.dart';
import '../util/seerr_genre_art.dart';
import 'buno_config.dart';
import 'buno_taste.dart';

/// BunoFlix's own recommendation rows, built from TMDb and the Jellyfin watch
/// history. The key is baked in at build time (`--dart-define=TMDB_API_KEY=`).
class BunoRanker {
  BunoRanker._();

  static BunoConfig get _c => BunoConfig.i;
  static String get _key => _c.tmdbKey.trim();
  static const source = 'bunoflix';
  static const trendingIndia = 'trending_india';
  static const similarWatched = 'similar_watched';
  static const because = 'because';
  static const top10 = 'top10_india';
  static const newHindi = 'new_hindi';
  static const gems = 'hidden_gems';
  static const animeNew = 'anime_new';
  static const animeForYou = 'anime_for_you';
  static const animeAiring = 'anime_airing';
  static const watchlist = 'trakt_watchlist';
  static const moodPicker = 'mood_picker';
  static const moodPicks = 'mood_picks';

  /// The moods on offer: id, label and what each asks TMDb for. Genre ids
  /// differ between movies and shows, so each side has its own.
  static const moodList = <String, (String, Map<String, Map<String, dynamic>>)>{
    'feelgood': ('Feel-Good', {
      'movie': {'with_genres': '35|10751|10749', 'vote_average.gte': 6.5},
      'tv': {'with_genres': '35|10751', 'vote_average.gte': 6.8},
    }),
    'laugh': ('Laugh Out Loud', {
      'movie': {'with_genres': '35', 'vote_average.gte': 6.5},
      'tv': {'with_genres': '35', 'vote_average.gte': 7.0},
    }),
    'romance': ('Romance', {
      'movie': {'with_genres': '10749', 'vote_average.gte': 6.5},
    }),
    'family': ('Family Night', {
      'movie': {'with_genres': '10751|16', 'vote_average.gte': 6.5},
      'tv': {'with_genres': '10751|16', 'vote_average.gte': 7.0},
    }),
    'action': ('Action Packed', {
      'movie': {'with_genres': '28', 'vote_average.gte': 6.5},
      'tv': {'with_genres': '10759', 'vote_average.gte': 7.0},
    }),
    'adventure': ('Epic Adventure', {
      'movie': {'with_genres': '12|14', 'vote_average.gte': 6.8},
      'tv': {'with_genres': '10759|10765', 'vote_average.gte': 7.2},
    }),
    'thrill': ('Edge Of Your Seat', {
      'movie': {'with_genres': '53', 'vote_average.gte': 6.5},
      'tv': {'with_genres': '80|9648', 'vote_average.gte': 7.0},
    }),
    'crime': ('Crime & Mystery', {
      'movie': {'with_genres': '80|9648', 'vote_average.gte': 6.5},
      'tv': {'with_genres': '80|9648', 'vote_average.gte': 7.2},
    }),
    'horror': ('Scary Night', {
      'movie': {'with_genres': '27', 'vote_average.gte': 6.0},
    }),
    'mind': ('Mind-Bending', {
      'movie': {'with_genres': '878|9648', 'vote_average.gte': 7.0},
      'tv': {'with_genres': '10765|9648', 'vote_average.gte': 7.2},
    }),
    'scifi': ('Sci-Fi & Fantasy', {
      'movie': {'with_genres': '878|14', 'vote_average.gte': 6.6},
      'tv': {'with_genres': '10765', 'vote_average.gte': 7.2},
    }),
    'drama': ('Gripping Drama', {
      'movie': {'with_genres': '18', 'vote_average.gte': 7.5},
      'tv': {'with_genres': '18', 'vote_average.gte': 8.0},
    }),
    'true': ('True Stories', {
      'movie': {'with_genres': '99|36', 'vote_average.gte': 7.0},
      'tv': {'with_genres': '99', 'vote_average.gte': 7.5},
    }),
    'binge': ('Binge-Worthy', {
      'tv': {'vote_average.gte': 8.0, 'vote_count.gte': 500},
    }),
    'short': ('Short & Sweet', {
      'movie': {'with_runtime.lte': 100, 'vote_average.gte': 6.8},
      'tv': {'with_runtime.lte': 30, 'vote_average.gte': 7.0},
    }),
    'classic': ('Classics', {
      'movie': {
        'primary_release_date.lte': '2000-01-01',
        'vote_average.gte': 7.5,
        'vote_count.gte': 1000,
      },
      'tv': {
        'first_air_date.lte': '2005-01-01',
        'vote_average.gte': 7.8,
        'vote_count.gte': 500,
      },
    }),
    'hindi': ('Hindi Night', {
      'movie': {'with_original_language': 'hi', 'vote_average.gte': 6.3},
      'tv': {'with_original_language': 'hi', 'vote_average.gte': 6.8},
    }),
    'anime': ('Anime Binge', {
      'tv': {
        'with_original_language': 'ja',
        'with_genres': '16',
        'vote_average.gte': 7.2,
      },
    }),
  };

  /// The genre whose duotone colours each mood tile borrows.
  static const _moodTone = <String, int>{
    'feelgood': 10751,
    'laugh': 35,
    'romance': 10749,
    'family': 16,
    'action': 28,
    'adventure': 12,
    'thrill': 53,
    'crime': 80,
    'horror': 10752,
    'mind': 9648,
    'scifi': 878,
    'drama': 10764,
    'true': 99,
    'binge': 10759,
    'short': 10762,
    'classic': 10763,
    'hindi': 10766,
    'anime': 14,
  };

  static Map<String, String>? _moodArt;
  static const _moodArtKey = 'buno.moodArt';
  static const _moodArtMaxAge = Duration(days: 14);

  /// One backdrop per mood, found on TMDb with the mood's own filters and kept
  /// for two weeks so Home doesn't ask for 18 of them on every load.
  static Future<Map<String, String>> _moodBackdrops() async {
    if (_moodArt != null) return _moodArt!;
    final art = <String, String>{};
    SharedPreferences? sp;
    try {
      sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_moodArtKey);
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        final at = DateTime.fromMillisecondsSinceEpoch((j['at'] as num?)?.toInt() ?? 0);
        if (DateTime.now().difference(at) < _moodArtMaxAge) {
          for (final e in (j['art'] as Map? ?? const {}).entries) {
            art['${e.key}'] = '${e.value}';
          }
        }
      }
    } catch (_) {}
    if (art.length >= moodList.length || !enabled) return _moodArt = art;

    await Future.wait([
      for (final e in moodList.entries)
        if (!art.containsKey(e.key))
          () async {
            final kind = e.value.$2.containsKey('movie') ? 'movie' : 'tv';
            try {
              final found = await _disc(kind, {
                'sort_by': 'popularity.desc',
                'vote_count.gte': 200,
                ...e.value.$2[kind]!,
              });
              final withArt = [
                for (final x in found)
                  if ((x.item.backdropUrl ?? '').isNotEmpty) x.item.backdropUrl!,
              ];
              if (withArt.isEmpty) return;
              // Not the very first, which is the one every mood tends to share.
              art[e.key] = withArt.length > 3 ? withArt[3] : withArt.last;
            } catch (_) {}
          }(),
    ]);
    try {
      await sp?.setString(
        _moodArtKey,
        jsonEncode({'at': DateTime.now().millisecondsSinceEpoch, 'art': art}),
      );
    } catch (_) {}
    return _moodArt = art;
  }

  static String selectedMood = 'feelgood';
  static bool _moodLoaded = false;

  static Future<void> loadMood() async {
    if (_moodLoaded) return;
    _moodLoaded = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final m = sp.getString('buno.mood');
      if (m != null && moodList.containsKey(m)) selectedMood = m;
    } catch (_) {}
  }

  static Future<void> setMood(String id) async {
    if (!moodList.containsKey(id)) return;
    selectedMood = id;
    _memo.remove(moodPicks);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString('buno.mood', id);
    } catch (_) {}
  }

  static bool get _trakt => _c.traktSignedIn && _c.traktClientId.isNotEmpty;

  static bool get enabled => _c.hasTmdb;

  static void clearCache() {
    _memo.clear();
    _histMemo = null;
  }

  static final _dio = Dio(
    BaseOptions(
      baseUrl: 'https://api.themoviedb.org/3',
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );
  static final _traktDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );
  static final _memo = <String, (DateTime, List<ImdbExternalListItem>)>{};

  /// The default rows, added to Home when a TMDb key is present.
  static List<HomeSectionConfig> defaultRows() => [
        if (_c.rowTrending) _row(trendingIndia, 'Trending in India'),
        if (_c.rowMood) ...[
          _row(moodPicker, 'Pick a mood', id: 'mood-picker-v2-$selectedMood'),
          _row(moodPicks, 'In the mood: ${moodList[selectedMood]!.$1}',
              params: {'id': selectedMood}, id: 'mood-$selectedMood'),
        ],
        if (_c.rowTop10) _row(top10, 'Top 10 in India today'),
        if (_c.rowSimilar) _row(similarWatched, 'Similar to what you watched'),
        if (_c.rowBecause) ..._becauseRows(),
        if (_c.rowNewHindi) _row(newHindi, 'New in Hindi'),
        if (_c.rowAnimeAiring) _row(animeAiring, 'Airing this week'),
        if (_c.rowAnimeNew) _row(animeNew, 'Trending new anime'),
        if (_c.rowAnimeForYou) _row(animeForYou, 'Anime for you'),
        if (_c.rowGems) _row(gems, 'Hidden gems'),
        if (_c.rowWatchlist && _trakt) _row(watchlist, 'Your Trakt watchlist'),
      ];

  /// One row per recent watch, named from the seeds the last run remembered.
  static List<HomeSectionConfig> _becauseRows() {
    final t = BunoTaste.i;
    final out = <HomeSectionConfig>[];
    for (final k in t.seedKeys) {
      if (out.length >= 3) break;
      final name = t.titles[k];
      if (name == null || name.isEmpty) continue;
      if (t.anime.contains(k) || t.dismissed.containsKey(k)) continue;
      out.add(_row(because, 'Because you watched $name',
          params: {'key': k, 'name': name}, id: 'because-$k'));
    }
    return out;
  }

  static HomeSectionConfig _row(
    String type,
    String title, {
    Map<String, dynamic> params = const {},
    String? id,
  }) =>
      HomeSectionConfig.pluginDynamic(
        serverId: 'custom',
        pluginSection: 'bunoflix-${id ?? type}',
        pluginAdditionalData:
            jsonEncode({'source': source, 'type': type, 'params': params}),
        pluginDisplayText: title,
        pluginSource: HomeSectionPluginSource.custom,
      );

  static Future<List<ImdbExternalListItem>> rows(
    String type, {
    bool force = false,
    bool record = true,
    Map<String, dynamic> params = const {},
  }) async {
    if (!enabled) return const [];
    await BunoTaste.i.load();
    BunoTaste.i.maintain();
    if (force) _histMemo = null;
    unawaited(_seedFromHistory());
    final mk = type == because
        ? 'because:${params['key']}'
        : type == moodPicks
            ? 'mood:${params['id']}'
            : type;
    final hit = _memo[mk];
    if (!force &&
        hit != null &&
        DateTime.now().difference(hit.$1) < const Duration(hours: 1)) {
      return hit.$2;
    }
    final sw = Stopwatch()..start();
    try {
      final Future<List<ImdbExternalListItem>> run = switch (type) {
        similarWatched => _similar(),
        because => _because('${params['key']}', '${params['name']}'),
        top10 => _top10(),
        newHindi => _newHindi(),
        gems => _gems(),
        animeNew => _animeNew(),
        animeAiring => _animeAiring(),
        animeForYou => _animeForYou(),
        watchlist => _watchlist(),
        moodPicker => _moodTiles(),
        moodPicks => _moodPicks('${params['id']}'),
        _ => _trendingIndia(),
      };
      final items = await run.timeout(const Duration(seconds: 35));
      debugPrint(
          '[BunoRanker] $mk ok: ${items.length} items in ${sw.elapsedMilliseconds}ms');
      if (items.isNotEmpty) {
        _memo[mk] = (DateTime.now(), items);
        if (record &&
            type != top10 &&
            type != watchlist &&
            type != moodPicker) {
          BunoTaste.i.recordShown([
            for (final it in items)
              '${it.type == 'Series' ? 'tv' : 'movie'}:${it.tmdbId}',
          ]);
        }
      }
      return items;
    } catch (e) {
      debugPrint(
          '[BunoRanker] $mk gave up after ${sw.elapsedMilliseconds}ms');
      debugPrint('[BunoRanker] $mk failed: $e');
      return hit?.$2 ?? const [];
    }
  }

  static Future<List<ImdbExternalListItem>> _trendingIndia() async {
    final both = await Future.wait([
      _c.showMovies ? _discover('movie') : Future.value(<_Cand>[]),
      _c.showShows ? _discover('tv') : Future.value(<_Cand>[]),
    ]);
    final movies = both[0];
    final shows = both[1];
    final all = <_Cand>[];
    for (var i = 0; i < 40; i++) {
      if (i < movies.length) all.add(movies[i]);
      if (i < shows.length) all.add(shows[i]);
    }
    final kept = all.where(_passes).toList();
    for (final x in kept) {
      x.score = _score(x);
    }
    if (_c.trendingSort == 0) {
      // Keep TMDb's popularity order, nudged by taste.
      kept.sort((a, b) => b.score.compareTo(a.score));
    } else if (_c.trendingSort == 1) {
      kept.sort((a, b) => b.vote.compareTo(a.vote));
    } else {
      kept.sort((a, b) => b.date.compareTo(a.date));
    }
    return _finish(kept);
  }

  static Future<List<_Cand>> _discover(String kind) async {
    final within = _c.trendingWithinYears;
    final since = DateTime.now().subtract(Duration(days: 365 * within));
    final dateKey = kind == 'tv' ? 'first_air_date.gte' : 'primary_release_date.gte';
    final langs = BunoConfig.csv(_c.trendingLangs).join('|');
    final sort = _c.trendingSort == 1
        ? 'vote_average.desc'
        : _c.trendingSort == 2
            ? (kind == 'tv' ? 'first_air_date.desc' : 'primary_release_date.desc')
            : 'popularity.desc';
    final r = await _dio.get('/discover/$kind', queryParameters: {
      'api_key': _key,
      'with_origin_country': _c.originCountry,
      'sort_by': sort,
      'vote_count.gte': _c.minVotes,
      'include_adult': false,
      if (langs.isNotEmpty) 'with_original_language': langs,
      if (within > 0)
        dateKey: since.toIso8601String().substring(0, 10),
      if (_c.trendingSort == 2)
        (kind == 'tv' ? 'first_air_date.lte' : 'primary_release_date.lte'):
            DateTime.now().toIso8601String().substring(0, 10),
    });
    return _parse(r.data['results'] as List? ?? const [], kind);
  }

  /// Watched titles (newest first) as (kind, tmdbId, lastWatched), from Trakt.
  static Future<List<(String, String, DateTime)>> _traktWatched() async {
    final out = <(String, String, DateTime)>[];
    await _c.traktEnsureFresh().timeout(const Duration(seconds: 12));
    for (final kind in const ['movies', 'shows']) {
      final r = await _traktDio.get(
        'https://api.trakt.tv/users/me/watched/$kind',
        options: Options(headers: _c.traktHeaders()),
      );
      for (final e in (r.data as List? ?? const [])) {
        final node = e[kind == 'movies' ? 'movie' : 'show'] as Map? ?? const {};
        final tmdb = (node['ids'] as Map?)?['tmdb']?.toString();
        if (tmdb == null || tmdb == 'null') continue;
        final at = DateTime.tryParse('${e['last_watched_at']}') ??
            DateTime.fromMillisecondsSinceEpoch(0);
        out.add((kind == 'movies' ? 'movie' : 'tv', tmdb, at));
      }
    }
    out.sort((a, b) => b.$3.compareTo(a.$3));
    return out;
  }

  /// What the last "Similar" run used, so the settings Test button can show
  /// why the row looks the way it does.
  static String lastSimilarReport = '';
  static Map<String, String> get _langCache => BunoTaste.i.langs;

  /// Fills [_langCache] with the original language of each (kind, tmdbId).
  static Future<void> _loadLangs(List<(String, String)> items) async {
    final todo = [
      for (final s in items)
        if (!_langCache.containsKey('${s.$1}:${s.$2}') ||
            !BunoTaste.i.titles.containsKey('${s.$1}:${s.$2}'))
          s,
    ];
    for (var i = 0; i < todo.length; i += 10) {
      await Future.wait([
        for (final s in todo.skip(i).take(10))
          () async {
            try {
              final d = await _dio.get('/${s.$1}/${s.$2}',
                  queryParameters: {'api_key': _key});
              final key = '${s.$1}:${s.$2}';
              final lang =
                  (d.data['original_language'] ?? '?').toString().toLowerCase();
              _langCache[key] = lang;
              BunoTaste.i.titles[key] =
                  (d.data['title'] ?? d.data['name'] ?? '').toString();
              final gids = [
                for (final g in (d.data['genres'] as List? ?? const []))
                  (g as Map)['id']
              ];
              if (lang == 'ja' && gids.contains(16)) BunoTaste.i.anime.add(key);
            } catch (_) {}
          }(),
      ]);
      await BunoTaste.i.saveLangs();
    }
  }

  static const _langNames = {
    'hi': 'Hindi',
    'ta': 'Tamil',
    'te': 'Telugu',
    'ml': 'Malayalam',
    'kn': 'Kannada',
    'bn': 'Bengali',
    'mr': 'Marathi',
    'pa': 'Punjabi',
    'ko': 'Korean',
    'ja': 'Japanese',
  };

  static bool _seeding = false;

  /// Teaches the model from your watch history, 40 titles per Home load, so it
  /// has real examples without waiting for taps on the rows. Finished and
  /// loved titles are positives; dropped and low-rated ones are negatives.
  static Future<void> _seedFromHistory() async {
    if (_seeding || _key.isEmpty) return;
    _seeding = true;
    try {
      final h = await _history();
      final t = BunoTaste.i;
      final todo = <(String, bool)>[];
      for (final k in h.loved) {
        if (!t.learned.contains('i+$k')) todo.add((k, true));
      }
      for (final k in h.avoid) {
        if (!t.learned.contains('i-$k')) todo.add((k, false));
      }
      for (final s in h.trakt) {
        final k = '${s.$1}:${s.$2}';
        if (!t.learned.contains('i+$k') &&
            !h.avoid.contains(k) &&
            !todo.any((e) => e.$1 == k)) {
          todo.add((k, true));
        }
      }
      var taught = 0;
      final batch = todo.take(40).toList();
      for (var i = 0; i < batch.length; i += 10) {
        await Future.wait([
          for (final e in batch.skip(i).take(10))
            () async {
              try {
                final parts = e.$1.split(':');
                if (parts.length != 2) return;
                final d = await _dio.get('/${parts[0]}/${parts[1]}',
                    queryParameters: {'api_key': _key});
                final m = d.data as Map;
                final lang =
                    (m['original_language'] ?? '?').toString().toLowerCase();
                final gids = <int>[
                  for (final g in (m['genres'] as List? ?? const []))
                    ((g as Map)['id'] as num).toInt(),
                ];
                final date =
                    (m['release_date'] ?? m['first_air_date'] ?? '').toString();
                final year = date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null;
                final vote = ((m['vote_average'] as num?) ?? 0).toDouble();
                final pop = ((m['popularity'] as num?) ?? 0).toDouble();
                final p = pop <= 0 ? 0 : math.log(pop + 1).floor();
                final tokens = [
                  'l:$lang',
                  'k:${parts[0]}',
                  for (final g in gids) 'g:$g',
                  for (final g in gids) 'lg:$lang:$g',
                  if (year != null) 'd:${(year ~/ 10) * 10}',
                  'v:${vote.floor()}',
                  'p:$p',
                ];
                if (t.seedLearn(e.$1, tokens, e.$2)) taught++;
              } catch (_) {}
            }(),
        ]);
      }
      if (taught > 0) {
        debugPrint('[BunoRanker] taught the model $taught titles from history');
      }
    } catch (e) {
      debugPrint('[BunoRanker] seeding from history failed: $e');
    } finally {
      _seeding = false;
    }
  }

  static _Hist? _histMemo;
  static DateTime? _histAt;

  /// What you have watched, read from Trakt and Jellyfin. Kept for ten minutes
  /// so every row built in one Home load shares one read.
  static Future<_Hist> _history() async {
    final m = _histMemo;
    final at = _histAt;
    if (m != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 10)) {
      return m;
    }
    final h = await _loadHistory();
    _histMemo = h;
    _histAt = DateTime.now();
    return h;
  }

  static Future<_Hist> _loadHistory() async {
    final played = <String>{};
    final trakt = <(String, String)>[];
    final dated = <(String, String, DateTime)>[];
    var simklInfo = _c.simklSignedIn ? 'signed in' : 'not signed in';
    final jfOnly = <(String, String)>[];
    final loved = <String>{};
    final avoid = <String>{};
    var traktInfo = _trakt ? 'signed in' : 'not signed in';
    var jellyfinCount = 0;
    if (_trakt) {
      try {
        final watched = await _traktWatched();
        traktInfo = '${watched.length} watched titles read';
        for (final w in watched) {
          played.add('${w.$1}:${w.$2}');
          dated.add(w);
        }
      } catch (e) {
        traktInfo = 'FAILED: $e';
        debugPrint('[BunoRanker] Trakt failed: $e');
      }
      try {
        final r = await _traktRatings();
        loved.addAll(r.$1);
        avoid.addAll(r.$2);
      } catch (e) {
        debugPrint('[BunoRanker] Trakt ratings failed: $e');
      }
      try {
        avoid.addAll(await _traktDropped());
      } catch (e) {
        debugPrint('[BunoRanker] Trakt dropped failed: $e');
      }
    }
    // Anime watched on Crunchyroll and elsewhere, through Simkl.
    if (_c.simklSignedIn) {
      try {
        final r = await _simklHistory();
        simklInfo = '${r.$1.length} anime read';
        for (final w in r.$1) {
          if (played.add('${w.$1}:${w.$2}')) dated.add(w);
        }
        avoid.addAll(r.$2);
      } catch (e) {
        simklInfo = 'FAILED: $e';
        debugPrint('[BunoRanker] Simkl failed: $e');
      }
    }
    dated.sort((a, b) => b.$3.compareTo(a.$3));
    trakt.addAll([for (final w in dated) (w.$1, w.$2)]);
    // Jellyfin plays count alongside Trakt, with titles Trakt has not seen
    // first because they are usually the freshest.
    if (_c.useJellyfinHistory &&
        GetIt.instance.isRegistered<MediaServerClient>()) {
      try {
        final client = GetIt.instance<MediaServerClient>();
        final res = await client.itemsApi
            .getItems(
              sortBy: 'DatePlayed',
              sortOrder: 'Descending',
              filters: const ['IsPlayed'],
              includeItemTypes: const ['Movie', 'Series'],
              recursive: true,
              limit: 60,
              fields: 'ProviderIds',
            )
            .timeout(const Duration(seconds: 15));
        for (final raw in (res['Items'] as List? ?? const [])) {
          jellyfinCount++;
          final ids = raw['ProviderIds'] as Map? ?? const {};
          final tmdb = (ids['Tmdb'] ?? ids['tmdb'])?.toString();
          if (tmdb == null || tmdb.isEmpty) continue;
          final kind = raw['Type'] == 'Series' ? 'tv' : 'movie';
          if (played.add('$kind:$tmdb')) jfOnly.add((kind, tmdb));
        }
      } catch (e) {
        debugPrint('[BunoRanker] Jellyfin history failed: $e');
      }
    }
    return _Hist(trakt, jfOnly, played, traktInfo, jellyfinCount, loved, avoid,
        simklInfo);
  }

  /// Anime you watched or are watching on Simkl, newest first, matched to TMDb
  /// ids, plus the ones you dropped. Each title is matched once and the match
  /// is kept, so only new titles cost a lookup.
  static Future<(List<(String, String, DateTime)>, Set<String>)>
      _simklHistory() async {
    await _c.simklEnsureFresh().timeout(const Duration(seconds: 12));
    final r = await BunoConfig.simklDio.get(
      '/sync/all-items/anime',
      queryParameters: {'extended': 'full', ..._c.simklQuery()},
      options: Options(headers: _c.simklHeaders()),
    );
    if (r.statusCode != 200) throw Exception('Simkl said ${r.statusCode}');
    final list = (r.data is Map ? (r.data as Map)['anime'] : null) as List? ??
        const [];
    final xmap = BunoTaste.i.xmap;
    final wanted = <(Map, String, DateTime, bool)>[]; // node, status, when
    for (final e in list) {
      final m = e as Map;
      final node = (m['show'] ?? m['anime'] ?? m['movie']) as Map?;
      if (node == null) continue;
      final status = '${m['status']}';
      final isDropped = status == 'dropped';
      if (!isDropped && status != 'completed' && status != 'watching') continue;
      final at = DateTime.tryParse('${m['last_watched_at']}') ??
          DateTime.tryParse('${m['last_watched']}') ??
          DateTime.fromMillisecondsSinceEpoch(0);
      wanted.add((node, status, at, isDropped));
    }
    // Look up the titles not matched yet, a bounded number per run.
    final todo = [
      for (final w in wanted)
        if (!xmap.containsKey('simkl:${_simklId(w.$1)}')) w,
    ].take(80).toList();
    for (var i = 0; i < todo.length; i += 8) {
      await Future.wait([
        for (final w in todo.skip(i).take(8))
          () async {
            try {
              final key = await _simklToTmdb(w.$1);
              xmap['simkl:${_simklId(w.$1)}'] = key ?? '';
            } catch (_) {}
          }(),
      ]).timeout(const Duration(seconds: 15), onTimeout: () => const []);
    }
    while (xmap.length > 2000) {
      xmap.remove(xmap.keys.first);
    }
    unawaited(BunoTaste.i.saveLangs());
    final out = <(String, String, DateTime)>[];
    final dropped = <String>{};
    for (final w in wanted) {
      final key = xmap['simkl:${_simklId(w.$1)}'];
      if (key == null || key.isEmpty) continue;
      if (w.$4) {
        dropped.add(key);
      } else {
        final p = key.split(':');
        out.add((p[0], p[1], w.$3));
      }
    }
    out.sort((a, b) => b.$3.compareTo(a.$3));
    return (out, dropped);
  }

  static String _simklId(Map node) {
    final ids = node['ids'] as Map? ?? const {};
    return '${ids['simkl'] ?? ids['simkl_id'] ?? node['title']}';
  }

  /// 'tv:123' or 'movie:456' for a Simkl anime entry, null when TMDb has no
  /// match. Tries the IMDb id, then the TMDb id Simkl holds, then the title.
  static Future<String?> _simklToTmdb(Map node) async {
    final ids = node['ids'] as Map? ?? const {};
    final imdb = '${ids['imdb'] ?? ''}';
    final tmdb = '${ids['tmdb'] ?? ''}';
    final isMovie = '${node['anime_type']}'.toLowerCase() == 'movie';
    if (imdb.startsWith('tt')) {
      final r = await _dio.get('/find/$imdb', queryParameters: {
        'api_key': _key,
        'external_source': 'imdb_id',
      });
      final tv = r.data['tv_results'] as List? ?? const [];
      final mv = r.data['movie_results'] as List? ?? const [];
      if (isMovie && mv.isNotEmpty) return 'movie:${mv.first['id']}';
      if (tv.isNotEmpty) return 'tv:${tv.first['id']}';
      if (mv.isNotEmpty) return 'movie:${mv.first['id']}';
    }
    if (tmdb.isNotEmpty && tmdb != 'null' && int.tryParse(tmdb) != null) {
      return '${isMovie ? 'movie' : 'tv'}:$tmdb';
    }
    final title = '${node['title'] ?? ''}';
    if (title.isEmpty) return null;
    final year = int.tryParse('${node['year'] ?? ''}');
    final kind = isMovie ? 'movie' : 'tv';
    final r = await _dio.get('/search/$kind', queryParameters: {
      'api_key': _key,
      'query': title,
      if (year != null)
        (isMovie ? 'primary_release_year' : 'first_air_date_year'): year,
    });
    final res = r.data['results'] as List? ?? const [];
    for (final x in res) {
      if ((x as Map)['original_language'] == 'ja') return '$kind:${x['id']}';
    }
    return res.isEmpty ? null : '$kind:${res.first['id']}';
  }

  /// Titles you rated 9 or 10 (loved) and 4 or less (to avoid) on Trakt.
  static Future<(Set<String>, Set<String>)> _traktRatings() async {
    final loved = <String>{};
    final avoid = <String>{};
    for (final kind in const ['movies', 'shows']) {
      final r = await _traktDio.get(
        'https://api.trakt.tv/users/me/ratings/$kind',
        options: Options(headers: _c.traktHeaders()),
      );
      for (final e in (r.data as List? ?? const [])) {
        final node = e[kind == 'movies' ? 'movie' : 'show'] as Map? ?? const {};
        final tmdb = (node['ids'] as Map?)?['tmdb']?.toString();
        if (tmdb == null || tmdb == 'null') continue;
        final rating = (e['rating'] as num?)?.toInt() ?? 0;
        final k = '${kind == 'movies' ? 'movie' : 'tv'}:$tmdb';
        if (rating >= 9) {
          loved.add(k);
        } else if (rating > 0 && rating <= 4) {
          avoid.add(k);
        }
      }
    }
    return (loved, avoid);
  }

  /// Shows you told Trakt you dropped.
  static Future<Set<String>> _traktDropped() async {
    final r = await _traktDio.get(
      'https://api.trakt.tv/users/hidden/dropped',
      queryParameters: {'type': 'show', 'limit': 100},
      options: Options(headers: _c.traktHeaders()),
    );
    final out = <String>{};
    for (final e in (r.data as List? ?? const [])) {
      final tmdb = ((e['show'] as Map?)?['ids'] as Map?)?['tmdb']?.toString();
      if (tmdb != null && tmdb != 'null') out.add('tv:$tmdb');
    }
    return out;
  }

  static Future<List<ImdbExternalListItem>> _similar() async {
    final h = await _history();
    final played = h.played;
    final recentOrder = <(String, String)>[...h.jfOnly.take(15), ...h.trakt];
    var seeds = [
      for (final s in recentOrder)
        if (!h.avoid.contains('${s.$1}:${s.$2}')) s,
    ];
    final traktInfo = h.traktInfo;
    final jellyfinCount = h.jellyfinCount;
    if (!_c.showMovies) seeds = [for (final s in seeds) if (s.$1 != 'movie') s];
    if (!_c.showShows) seeds = [for (final s in seeds) if (s.$1 != 'tv') s];
    if (_c.seedOrder == 1) seeds.shuffle();
    // Titles you opened from Home lead the seeds: opening one is a stronger
    // signal than anything the watch history says about it. Titles you rated
    // 9 or 10 on Trakt come next, so older favourites still steer the row.
    final openedSeeds = <(String, String)>[
      for (final k in BunoTaste.i.recentlyOpened(6))
        if (k.contains(':')) (k.split(':').first, k.split(':').last),
    ]
        .where((s) =>
            (s.$1 == 'movie' ? _c.showMovies : _c.showShows) &&
            !BunoTaste.i.dismissed.containsKey('${s.$1}:${s.$2}'))
        .toList();
    final lovedSeeds = [
      for (final s in seeds)
        if (h.loved.contains('${s.$1}:${s.$2}') && !openedSeeds.contains(s)) s,
    ].take(4).toList();
    if (openedSeeds.isNotEmpty || lovedSeeds.isNotEmpty) {
      seeds = [
        ...openedSeeds,
        ...lovedSeeds,
        for (final s in seeds)
          if (!openedSeeds.contains(s) && !lovedSeeds.contains(s)) s,
      ];
    }
    final seedsAvailable = seeds.length;
    var effShare = _c.hindiShare;
    // Taking only the newest watches would let a run of English titles hide
    // your Hindi history. Look further back and keep a share of the seeds in
    // the boosted languages.
    final seedBoost = BunoConfig.csv(_c.boostLangs);
    if (seedBoost.isNotEmpty && _c.hindiShare > 0 && seeds.length > _c.seeds) {
      try {
        final window = seeds.take(_c.seeds * 8).toList();
        await _loadLangs(window).timeout(const Duration(seconds: 15));
        bool isBoost((String, String) s) =>
            seedBoost.contains(_langCache['${s.$1}:${s.$2}']);
        // Follow what you actually watch: if half of the history is Hindi,
        // about half of the seeds are, whatever the slider says.
        final known =
            window.where((s) => _langCache.containsKey('${s.$1}:${s.$2}'));
        if (known.isNotEmpty) {
          final hist = known.where(isBoost).length / known.length;
          effShare = math.max(_c.hindiShare, math.min(0.7, hist));
        }
        final want = (_c.seeds * effShare).round();
        final chosen = <(String, String)>{
          ...window.where(isBoost).take(want),
        };
        for (final s in window) {
          if (chosen.length >= _c.seeds) break;
          chosen.add(s);
        }
        seeds = [for (final s in window) if (chosen.contains(s)) s];
      } catch (e) {
        debugPrint('[BunoRanker] seed language mix failed: $e');
      }
    }
    seeds = seeds.take(_c.seeds).toList();
    if (seeds.isEmpty) {
      lastSimilarReport =
          'Trakt: $traktInfo. Jellyfin history: $jellyfinCount. No seeds, so the row is empty.';
      return const [];
    }
    final seedLangs = <String, int>{};
    try {
      await _loadLangs([...seeds, ...recentOrder.take(12)])
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
    BunoTaste.i.seedKeys = [
      for (final s in recentOrder.take(12)) '${s.$1}:${s.$2}',
    ];
    unawaited(BunoTaste.i.saveLangs());
    for (final s in seeds) {
      final lang = _langCache['${s.$1}:${s.$2}'] ?? '?';
      seedLangs[lang] = (seedLangs[lang] ?? 0) + 1;
    }

    final scores = <String, double>{};
    final agree = <String, int>{};
    final byKey = <String, _Cand>{};
    final bestSeed = <String, (double, String)>{};
    final paths = [
      if (_c.recSource != 1) 'recommendations',
      if (_c.recSource != 0) 'similar',
    ];
    // Fetched in parallel batches: one request per seed in a row was slow
    // enough over a VPN for Home to give up on the row.
    Future<List<(int, String, String, List<_Cand>)>> fetchSeed(int s) async {
      final (kind, id) = seeds[s];
      final out = <(int, String, String, List<_Cand>)>[];
      await Future.wait([
        for (final path in paths)
          () async {
            try {
              final r = await _dio.get('/$kind/$id/$path',
                  queryParameters: {'api_key': _key});
              out.add((
                s,
                kind,
                path,
                _parse(r.data['results'] as List? ?? const [], kind)
                    .take(_c.perSeedCap)
                    .toList(),
              ));
            } catch (e) {
              debugPrint('[BunoRanker] seed $kind/$id failed: $e');
            }
          }(),
      ]);
      return out;
    }

    const batch = 8;
    for (var start = 0; start < seeds.length; start += batch) {
      final end = math.min(start + batch, seeds.length);
      final results =
          await Future.wait([for (var s = start; s < end; s++) fetchSeed(s)]);
      for (final seedResults in results) {
        for (final (s, kind, _, parsed) in seedResults) {
          final weight = (1.0 - s * _c.recencyDecay).clamp(0.05, 1.0);
          for (final it in parsed) {
            final k = '$kind:${it.id}';
            if (played.contains(k) || !_passes(it)) continue;
            scores[k] = (scores[k] ?? 0) + weight;
            agree[k] = (agree[k] ?? 0) + 1;
            byKey[k] = it;
            final best = bestSeed[k];
            if (best == null || weight > best.$1) {
              bestSeed[k] = (weight, '${seeds[s].$1}:${seeds[s].$2}');
            }
          }
        }
      }
    }
    // TMDb's recommendations for an English-language seed are almost all in
    // English, so a boost alone has nothing Hindi to lift. Pull candidates in
    // the boosted languages for the genres these recommendations lean towards.
    final boostLangs = BunoConfig.csv(_c.boostLangs);
    if (boostLangs.isNotEmpty && _c.hindiShare > 0) {
      try {
        final genreCount = <int, int>{};
        for (final c in byKey.values) {
          for (final g in c.genreIds) {
            genreCount[g] = (genreCount[g] ?? 0) + 1;
          }
        }
        final topGenres = (genreCount.entries.toList()
              ..sort((a, b) => b.value.compareTo(a.value)))
            .take(4)
            .map((e) => e.key)
            .toList();
        final kinds = [
          if (_c.showMovies) 'movie',
          if (_c.showShows) 'tv',
        ];
        final found = await Future.wait([
          for (final kind in kinds)
            _dio.get('/discover/$kind', queryParameters: {
              'api_key': _key,
              'sort_by': 'popularity.desc',
              'vote_count.gte': _c.minVotes,
              'include_adult': false,
              'with_original_language': boostLangs.join('|'),
              if (topGenres.isNotEmpty) 'with_genres': topGenres.join('|'),
            }).then((r) =>
                (kind, _parse(r.data['results'] as List? ?? const [], kind))),
        ]);
        for (final (kind, items) in found) {
          for (final it in items.take(_c.perSeedCap)) {
            final k = '$kind:${it.id}';
            if (played.contains(k) || !_passes(it) || byKey.containsKey(k)) {
              continue;
            }
            it.reason = 'Popular in ${_langNames[it.lang] ?? 'your languages'}';
            byKey[k] = it;
            scores[k] = 0.5;
            agree[k] = math.max(_c.minSeedsAgree, 1);
          }
        }
      } catch (e) {
        debugPrint('[BunoRanker] language candidates failed: $e');
      }
    }
    // Same creators, cast and themes as the titles you watched.
    var creatorAdded = 0;
    try {
      final found =
          await _creatorCands(seeds).timeout(const Duration(seconds: 12));
      for (final (_, items, why) in found) {
        for (final it in items.take(_c.perSeedCap)) {
          final k = '${it.kind}:${it.id}';
          if (played.contains(k) || !_passes(it) || byKey.containsKey(k)) {
            continue;
          }
          it.reason = why;
          byKey[k] = it;
          scores[k] = 0.45;
          agree[k] = math.max(_c.minSeedsAgree, 1);
          creatorAdded++;
        }
      }
    } catch (e) {
      debugPrint('[BunoRanker] creator candidates failed: $e');
    }
    // "Must be suggested by N seeds" is a preference, not a wall: when it
    // leaves the row short, the best single-seed titles fill it up.
    final strict = <_Cand>[];
    final loose = <_Cand>[];
    for (final e in byKey.entries) {
      final c = e.value;
      final seedKey = bestSeed[e.key]?.$2;
      final seedTitle = seedKey == null ? null : BunoTaste.i.titles[seedKey];
      if (c.reason == null && seedTitle != null && seedTitle.isNotEmpty) {
        c.reason = 'Because you watched $seedTitle';
      }
      c.score = scores[e.key]! + _score(c);
      if ((agree[e.key] ?? 0) >= _c.minSeedsAgree) {
        strict.add(c);
      } else {
        loose.add(c);
      }
    }
    final out = <_Cand>[...strict];
    if (out.length < _c.rowLimit) {
      loose.sort((a, b) => b.score.compareTo(a.score));
      out.addAll(loose.take(_c.rowLimit - out.length));
    }
    await _ml(out);
    out.sort((a, b) => b.score.compareTo(a.score));
    final langMix = seedLangs.entries.map((e) => '${e.key} ${e.value}').join(', ');
    lastSimilarReport =
        'Trakt: $traktInfo. Simkl: ${h.simklInfo}. Jellyfin history: $jellyfinCount (${h.jfOnly.length} not on Trakt). '
        'Rated 9+: ${h.loved.length}, to avoid: ${h.avoid.length}. '
        'Seeds used: ${seeds.length} of $seedsAvailable (languages: ${langMix.isEmpty ? 'unknown' : langMix}). '
        'Candidates: ${out.length} (${strict.length} agreed, $creatorAdded from creators/themes), '
        'of which ${out.where((x) => boostLangs.contains(x.lang)).length} in boosted languages. '
        '${mlStatus.isEmpty ? '' : mlStatus}';
    return _finish(out, reserveLangs: boostLangs, share: effShare);
  }

  /// Candidates that share a creator, an actor or a theme with at least two of
  /// the seeds, each with the reason it was picked.
  static Future<List<(String, List<_Cand>, String)>> _creatorCands(
      List<(String, String)> seeds) async {
    final people = <int, int>{};
    final peopleName = <int, String>{};
    final kws = <int, int>{};
    final kwName = <int, String>{};
    await Future.wait([
      for (final s in seeds.take(12))
        () async {
          try {
            final d = await _dio.get('/${s.$1}/${s.$2}', queryParameters: {
              'api_key': _key,
              'append_to_response': 'credits,keywords',
            });
            final data = d.data as Map;
            final ids = <int>{};
            void addPerson(dynamic c) {
              final m = c as Map;
              final id = m['id'];
              if (id is int) {
                ids.add(id);
                peopleName[id] = '${m['name']}';
              }
            }

            for (final c in (data['created_by'] as List? ?? const [])) {
              addPerson(c);
            }
            final credits = data['credits'] as Map?;
            for (final c in (credits?['crew'] as List? ?? const [])) {
              if ((c as Map)['job'] == 'Director') addPerson(c);
            }
            for (final c in (credits?['cast'] as List? ?? const []).take(3)) {
              addPerson(c);
            }
            for (final id in ids) {
              people[id] = (people[id] ?? 0) + 1;
            }
            final kwNode = data['keywords'] as Map?;
            final kwList =
                (kwNode?['results'] ?? kwNode?['keywords']) as List? ?? const [];
            for (final k in kwList.take(12)) {
              final m = k as Map;
              final id = m['id'];
              if (id is int) {
                kws[id] = (kws[id] ?? 0) + 1;
                kwName[id] = '${m['name']}';
              }
            }
          } catch (_) {}
        }(),
    ]);
    final topPeople = (people.entries.where((e) => e.value >= 2).toList()
          ..sort((a, b) => b.value.compareTo(a.value)))
        .take(2)
        .map((e) => e.key)
        .toList();
    final topKws = (kws.entries.where((e) => e.value >= 3).toList()
          ..sort((a, b) => b.value.compareTo(a.value)))
        .take(2)
        .map((e) => e.key)
        .toList();
    final kinds = [
      if (_c.showMovies) 'movie',
      if (_c.showShows) 'tv',
    ];
    final jobs = <Future<(String, List<_Cand>, String)>>[];
    for (final kind in kinds) {
      for (final id in topPeople) {
        jobs.add(_disc(kind, {
          'with_people': '$id',
          'sort_by': 'popularity.desc',
          'vote_count.gte': 50,
        }).then((l) => (kind, l, 'More from ${peopleName[id]}')).catchError(
            (_) => (kind, <_Cand>[], '')));
      }
      for (final id in topKws) {
        jobs.add(_disc(kind, {
          'with_keywords': '$id',
          'sort_by': 'popularity.desc',
          'vote_count.gte': 100,
        }).then((l) => (kind, l, 'Themes you like: ${kwName[id]}')).catchError(
            (_) => (kind, <_Cand>[], '')));
      }
    }
    return Future.wait(jobs);
  }

  static Future<List<_Cand>> _disc(String kind, Map<String, dynamic> q) async {
    final r = await _dio.get('/discover/$kind', queryParameters: {
      'api_key': _key,
      'include_adult': false,
      ...q,
    });
    return _parse(r.data['results'] as List? ?? const [], kind);
  }

  static String _today() => DateTime.now().toIso8601String().substring(0, 10);
  static String _ago(int days) => DateTime.now()
      .subtract(Duration(days: days))
      .toIso8601String()
      .substring(0, 10);
  static bool _isAnime(_Cand x) => x.lang == 'ja' && x.genreIds.contains(16);

  static Future<List<_Cand>> _recsFor(String kind, String id) async {
    final out = <_Cand>[];
    for (final path in const ['recommendations', 'similar']) {
      try {
        final r = await _dio.get('/$kind/$id/$path',
            queryParameters: {'api_key': _key});
        out.addAll(_parse(r.data['results'] as List? ?? const [], kind)
            .take(_c.perSeedCap));
      } catch (_) {}
    }
    return out;
  }

  /// Recommendations for one title: the "Because you watched X" rows.
  static Future<List<ImdbExternalListItem>> _because(
      String key, String name) async {
    final parts = key.split(':');
    if (parts.length != 2) return const [];
    final h = await _history();
    final recs = await _recsFor(parts[0], parts[1]);
    final seen = <String>{};
    final out = <_Cand>[];
    var pos = 0;
    for (final x in recs) {
      final k = '${x.kind}:${x.id}';
      if (!seen.add(k) || k == key) continue;
      if (h.played.contains(k) || !_passes(x)) continue;
      x.score = 1.0 - pos * 0.015 + _score(x);
      x.reason = 'Because you watched $name';
      out.add(x);
      pos++;
    }
    await _ml(out);
    out.sort((a, b) => b.score.compareTo(a.score));
    return _finish(out);
  }

  /// The ten most popular titles from the country right now, numbered.
  static Future<List<ImdbExternalListItem>> _top10() async {
    final both = await Future.wait([
      _c.showMovies ? _discover('movie') : Future.value(<_Cand>[]),
      _c.showShows ? _discover('tv') : Future.value(<_Cand>[]),
    ]);
    final kept = [...both[0], ...both[1]].where(_passes).toList()
      ..sort((a, b) => b.popularity.compareTo(a.popularity));
    final top = kept.take(10).toList();
    return [
      for (var i = 0; i < top.length; i++) top[i].item..rank = i + 1,
    ];
  }

  /// Recent releases in the boosted languages.
  static Future<List<ImdbExternalListItem>> _newHindi() async {
    final h = await _history();
    final langs = BunoConfig.csv(_c.boostLangs);
    final lang = langs.isEmpty ? 'hi' : langs.join('|');
    final res = await Future.wait([
      if (_c.showMovies)
        _disc('movie', {
          'with_original_language': lang,
          'sort_by': 'popularity.desc',
          'primary_release_date.gte': _ago(150),
          'primary_release_date.lte': _today(),
          'vote_count.gte': 3,
        }),
      if (_c.showShows)
        _disc('tv', {
          'with_original_language': lang,
          'sort_by': 'popularity.desc',
          'first_air_date.gte': _ago(150),
          'first_air_date.lte': _today(),
          'vote_count.gte': 3,
        }),
    ]);
    final all = <_Cand>[
      for (final l in res)
        for (final x in l)
          if (!h.played.contains('${x.kind}:${x.id}') && _passes(x)) x,
    ];
    for (final x in all) {
      x.score = _score(x) + math.log(x.popularity + 1) * 0.1;
    }
    await _ml(all);
    all.sort((a, b) => b.score.compareTo(a.score));
    return _finish(all);
  }

  /// Well rated titles few people have rated.
  static Future<List<ImdbExternalListItem>> _gems() async {
    final h = await _history();
    final langs = {...BunoConfig.csv(_c.boostLangs), 'en'}.join('|');
    final jobs = <Future<List<_Cand>>>[
      for (final kind in [
        if (_c.showMovies) 'movie',
        if (_c.showShows) 'tv',
      ])
        for (final page in const [1, 2])
          _disc(kind, {
            'with_original_language': langs,
            'sort_by': 'vote_average.desc',
            'vote_average.gte': 7.3,
            'vote_count.gte': 150,
            'vote_count.lte': 3000,
            'page': page,
          }).catchError((_) => <_Cand>[]),
    ];
    final seen = <String>{};
    final all = <_Cand>[];
    for (final l in await Future.wait(jobs)) {
      for (final x in l) {
        final k = '${x.kind}:${x.id}';
        if (!seen.add(k) || h.played.contains(k) || !_passes(x)) continue;
        x.score = _score(x) + (x.vote - 7) * 0.3;
        x.reason = 'Rated ${x.vote.toStringAsFixed(1)} · under the radar';
        all.add(x);
      }
    }
    await _ml(all);
    all.sort((a, b) => b.score.compareTo(a.score));
    return _finish(all);
  }

  /// New and currently airing anime.
  static Future<List<ImdbExternalListItem>> _animeNew() async {
    final h = await _history();
    final res = await Future.wait([
      _disc('tv', {
        'with_original_language': 'ja',
        'with_genres': '16',
        'sort_by': 'popularity.desc',
        'first_air_date.gte': _ago(120),
        'first_air_date.lte': _today(),
        'vote_count.gte': 2,
      }),
      _disc('tv', {
        'with_original_language': 'ja',
        'with_genres': '16',
        'sort_by': 'popularity.desc',
        'air_date.gte': _ago(21),
        'air_date.lte': _today(),
        'vote_count.gte': 50,
      }).catchError((_) => <_Cand>[]),
    ]);
    final seen = <String>{};
    final all = <_Cand>[];
    for (var i = 0; i < res.length; i++) {
      for (final x in res[i]) {
        final k = 'tv:${x.id}';
        if (!seen.add(k) || h.played.contains(k)) continue;
        if (BunoTaste.i.dismissed.containsKey(k) || h.avoid.contains(k)) continue;
        x.reason = i == 0 ? 'New this season' : 'Airing now';
        x.score = math.log(x.popularity + 1) + _score(x) * 0.5;
        all.add(x);
      }
    }
    all.sort((a, b) => b.score.compareTo(a.score));
    return _finish(all);
  }

  /// Anime with an episode airing in the next week, soonest first, each with
  /// a countdown such as "Ep 5 · in 2 days". Titles already in the library come
  /// back as the library's own card, so they need no request.
  static Future<List<ImdbExternalListItem>> _animeAiring() async {
    final h = await _history();
    final soon = DateTime.now().add(const Duration(days: 7));
    final cands = await _disc('tv', {
      'with_original_language': 'ja',
      'with_genres': '16',
      'sort_by': 'popularity.desc',
      'air_date.gte': _today(),
      'air_date.lte': soon.toIso8601String().substring(0, 10),
      'vote_count.gte': 5,
    });
    final top = cands.take(24).toList();
    final next = <String, (DateTime, int)>{};
    for (var i = 0; i < top.length; i += 8) {
      await Future.wait([
        for (final x in top.skip(i).take(8))
          () async {
            try {
              final d = await _dio.get('/tv/${x.id}',
                  queryParameters: {'api_key': _key});
              final n = d.data['next_episode_to_air'];
              if (n is Map) {
                final when = DateTime.tryParse('${n['air_date']}');
                final ep = (n['episode_number'] as num?)?.toInt() ?? 0;
                if (when != null) next[x.id] = (when, ep);
              }
            } catch (_) {}
          }(),
      ]);
    }
    final out = <_Cand>[];
    final now = DateTime.now();
    for (final x in top) {
      final k = 'tv:${x.id}';
      final n = next[x.id];
      if (n == null || n.$1.isAfter(soon.add(const Duration(days: 1)))) continue;
      if (BunoTaste.i.dismissed.containsKey(k) || h.avoid.contains(k)) continue;
      final days = DateTime(n.$1.year, n.$1.month, n.$1.day)
          .difference(DateTime(now.year, now.month, now.day))
          .inDays;
      const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      final when = days <= 0
          ? 'today'
          : days == 1
              ? 'tomorrow'
              : 'in $days days (${wd[n.$1.weekday - 1]})';
      x.reason = n.$2 > 0 ? 'Ep ${n.$2} · $when' : 'New episode $when';
      // Soonest first; taste and what you already follow break ties.
      x.score = -days.toDouble() + _score(x) * 0.3 +
          (h.played.contains(k) ? 1.5 : 0);
      out.add(x);
    }
    out.sort((a, b) => b.score.compareTo(a.score));
    return _finish(out);
  }

  /// Anime recommended from the anime you have watched.
  static Future<List<ImdbExternalListItem>> _animeForYou() async {
    final h = await _history();
    final order = [
      for (final s in [...h.jfOnly, ...h.trakt])
        if (!h.avoid.contains('${s.$1}:${s.$2}')) s,
    ];
    final window = order.take(120).toList();
    try {
      await _loadLangs(window).timeout(const Duration(seconds: 15));
    } catch (_) {}
    final animeSeeds = [
      for (final s in window)
        if (BunoTaste.i.anime.contains('${s.$1}:${s.$2}')) s,
    ].take(8).toList();
    unawaited(BunoTaste.i.saveLangs());
    final scores = <String, double>{};
    final byKey = <String, _Cand>{};
    final results =
        await Future.wait([for (final s in animeSeeds) _recsFor(s.$1, s.$2)]);
    for (var i = 0; i < animeSeeds.length; i++) {
      final seedKey = '${animeSeeds[i].$1}:${animeSeeds[i].$2}';
      final seedTitle = BunoTaste.i.titles[seedKey] ?? '';
      final weight = 1.0 - i * 0.08;
      for (final x in results[i]) {
        final k = '${x.kind}:${x.id}';
        if (!_isAnime(x) || h.played.contains(k) || !_passes(x)) continue;
        scores[k] = (scores[k] ?? 0) + weight;
        if (!byKey.containsKey(k)) {
          x.reason =
              seedTitle.isEmpty ? null : 'Because you watched $seedTitle';
          byKey[k] = x;
        }
      }
    }
    // Not enough watched anime to go on: fill with well-loved ones.
    if (byKey.length < _c.rowLimit) {
      try {
        final pop = await _disc('tv', {
          'with_original_language': 'ja',
          'with_genres': '16',
          'sort_by': 'vote_average.desc',
          'vote_count.gte': 300,
        });
        for (final x in pop) {
          final k = 'tv:${x.id}';
          if (byKey.containsKey(k) || h.played.contains(k) || !_passes(x)) {
            continue;
          }
          x.reason = 'Highly rated anime';
          byKey[k] = x;
          scores[k] = 0.3;
        }
      } catch (_) {}
    }
    final out = byKey.values.toList();
    for (final x in out) {
      x.score = scores['${x.kind}:${x.id}']! + _score(x) * 0.3;
    }
    out.sort((a, b) => b.score.compareTo(a.score));
    return _finish(out);
  }

  /// Your Trakt watchlist, newest additions first.
  static Future<List<ImdbExternalListItem>> _watchlist() async {
    await _c.traktEnsureFresh().timeout(const Duration(seconds: 12));
    final entries = <(String, String, DateTime)>[];
    for (final kind in const ['movies', 'shows']) {
      final r = await _traktDio.get(
        'https://api.trakt.tv/users/me/watchlist/$kind',
        options: Options(headers: _c.traktHeaders()),
      );
      for (final e in (r.data as List? ?? const [])) {
        final node = e[kind == 'movies' ? 'movie' : 'show'] as Map? ?? const {};
        final tmdb = (node['ids'] as Map?)?['tmdb']?.toString();
        if (tmdb == null || tmdb == 'null') continue;
        entries.add((
          kind == 'movies' ? 'movie' : 'tv',
          tmdb,
          DateTime.tryParse('${e['listed_at']}') ??
              DateTime.fromMillisecondsSinceEpoch(0),
        ));
      }
    }
    entries.sort((a, b) => b.$3.compareTo(a.$3));
    final picked = entries.take(_c.rowLimit).toList();
    final out = <ImdbExternalListItem?>[];
    for (var i = 0; i < picked.length; i += 10) {
      out.addAll(await Future.wait([
        for (final e in picked.skip(i).take(10))
          () async {
            try {
              final d = await _dio.get('/${e.$1}/${e.$2}',
                  queryParameters: {'api_key': _key});
              final r = d.data as Map;
              final date =
                  '${r['release_date'] ?? r['first_air_date'] ?? ''}';
              return ImdbExternalListItem(
                imdbId: '',
                tmdbId: e.$2,
                title: '${r['title'] ?? r['name'] ?? 'Unknown'}',
                posterUrl: r['poster_path'] as String?,
                backdropUrl: r['backdrop_path'] as String?,
                year: date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null,
                type: e.$1 == 'tv' ? 'Series' : 'Movie',
                popularity: (r['popularity'] as num?)?.toDouble(),
                rating: (r['vote_average'] as num?)?.toDouble(),
                overview: r['overview'] as String?,
                reason: 'On your Trakt watchlist',
              );
            } catch (_) {
              return null;
            }
          }(),
      ]));
    }
    return [for (final x in out) if (x != null) x];
  }

  /// The row of mood tiles. Tapping one picks it and refreshes Home.
  static Future<List<ImdbExternalListItem>> _moodTiles() async {
    await loadMood();
    final art = await _moodBackdrops().timeout(
      const Duration(seconds: 8),
      onTimeout: () => <String, String>{},
    );
    return [
      for (final e in moodList.entries)
        () {
          final path = art[e.key];
          final image = path == null
              ? null
              : bunoDuotoneBackdropUrl(_moodTone[e.key] ?? 0, path);
          return ImdbExternalListItem(
            imdbId: 'buno-mood-${e.key}',
            title: e.value.$1,
            // A genre card, so Home draws it wide with its name over the art.
            type: 'Genre',
            posterUrl: image,
            backdropUrl: image,
            mood: e.key,
            reason: e.key == selectedMood ? 'Showing now' : 'Tap to switch',
          );
        }(),
    ];
  }

  /// Titles that fit [id], from TMDb, with what you have seen left out.
  static Future<List<ImdbExternalListItem>> _moodPicks(String id) async {
    final h = await _history();
    final spec = moodList[id];
    if (spec == null) return const [];
    final jobs = <Future<List<_Cand>>>[
      for (final e in spec.$2.entries)
        if (e.key == 'movie' ? _c.showMovies : _c.showShows)
          _disc(e.key, {
            'sort_by': 'popularity.desc',
            'vote_count.gte': 200,
            ...e.value,
          }).catchError((_) => <_Cand>[]),
    ];
    final seen = <String>{};
    final all = <_Cand>[];
    for (final l in await Future.wait(jobs)) {
      for (final x in l) {
        final k = '${x.kind}:${x.id}';
        if (!seen.add(k) || h.played.contains(k) || !_passes(x)) continue;
        x.score = _score(x) + math.log(x.popularity + 1) * 0.15;
        all.add(x);
      }
    }
    await _ml(all);
    all.sort((a, b) => b.score.compareTo(a.score));
    return _finish(all);
  }

  static String mlStatus = '';

  /// Asks the home-server model how much it likes each candidate and adds that
  /// to the score. Quietly does nothing when the server is off or unreachable,
  /// so the on-device model carries on alone.
  static Future<void> _ml(List<_Cand> xs) async {
    final url = _c.mlUrl.trim();
    if (url.isEmpty || xs.isEmpty) return;
    try {
      final r = await Dio().post(
        '${url.replaceAll(RegExp(r'/+$'), '')}/score',
        data: jsonEncode({
          'user': _c.autoUser.isEmpty ? 'default' : _c.autoUser,
          'items': [
            for (final x in xs)
              {'key': '${x.kind}:${x.id}', 'tokens': _tokens(x)},
          ],
        }),
        options: Options(
          headers: {
            'Content-Type': 'application/json',
            if (_c.mlToken.isNotEmpty) 'Authorization': 'Bearer ${_c.mlToken}',
          },
          sendTimeout: const Duration(seconds: 3),
          receiveTimeout: const Duration(seconds: 5),
          validateStatus: (_) => true,
        ),
      ).timeout(const Duration(seconds: 6));
      if (r.statusCode != 200 || r.data is! Map) {
        mlStatus = 'ML server said ${r.statusCode}.';
        return;
      }
      final scores = (r.data['scores'] as Map? ?? const {});
      if (scores.isEmpty) {
        mlStatus = 'ML server up, no trained model for you yet.';
        return;
      }
      for (final x in xs) {
        final p = scores['${x.kind}:${x.id}'];
        if (p is num) x.score += (p.toDouble() - 0.5) * 0.9;
      }
      mlStatus = 'ML server in use (${scores.length} titles scored).';
    } catch (e) {
      mlStatus = 'ML server unreachable, using the on-device model.';
    }
  }

  static Future<String> mlHealth() async {
    final url = _c.mlUrl.trim();
    if (url.isEmpty) return 'No ML server address set.';
    try {
      final r = await Dio().get(
        '${url.replaceAll(RegExp(r'/+$'), '')}/health',
        options: Options(
          headers: {
            if (_c.mlToken.isNotEmpty) 'Authorization': 'Bearer ${_c.mlToken}',
          },
          receiveTimeout: const Duration(seconds: 6),
          validateStatus: (_) => true,
        ),
      ).timeout(const Duration(seconds: 8));
      if (r.statusCode == 401) return 'ML server reachable, but the token is wrong.';
      if (r.statusCode != 200) return 'ML server said ${r.statusCode}.';
      final d = r.data is Map ? r.data as Map : const {};
      return 'ML server OK. Last training: ${d['last_train'] ?? 'not yet'}. '
          'Users: ${(d['users'] as Map?)?.length ?? 0}.';
    } catch (e) {
      return 'Could not reach the ML server: $e';
    }
  }

  /// Adds a title (key like 'tv:123') to the Trakt watchlist.
  static Future<bool> traktWatchlistAdd(String key) async {
    if (!_trakt) return false;
    final p = key.split(':');
    final id = p.length == 2 ? int.tryParse(p[1]) : null;
    if (id == null) return false;
    try {
      await _c.traktEnsureFresh();
      final r = await _traktDio.post(
        'https://api.trakt.tv/sync/watchlist',
        data: jsonEncode({
          (p[0] == 'tv' ? 'shows' : 'movies'): [
            {
              'ids': {'tmdb': id}
            }
          ],
        }),
        options: Options(
          headers: {..._c.traktHeaders(), 'Content-Type': 'application/json'},
          validateStatus: (_) => true,
        ),
      );
      _memo.remove(watchlist);
      return (r.statusCode ?? 500) < 300;
    } catch (e) {
      debugPrint('[BunoRanker] watchlist add failed: $e');
      return false;
    }
  }

  /// Hard filters shared by every row.
  static bool _passes(_Cand x) {
    final c = _c;
    if (BunoTaste.i.dismissed.containsKey('${x.kind}:${x.id}')) return false;
    if (_histMemo?.avoid.contains('${x.kind}:${x.id}') ?? false) return false;
    if (BunoConfig.csv(c.excludeLangs).contains(x.lang)) return false;
    final ex = BunoConfig.csv(c.excludeGenres);
    if (x.genreIds.any((g) => ex.contains('$g'))) return false;
    if (c.minRating > 0 && x.votes >= 10 && x.vote < c.minRating) return false;
    if (c.oldestYear > 1950 && x.year != null && x.year! < c.oldestYear) {
      return false;
    }
    return true;
  }

  /// What the learned model looks at for a title.
  static List<String> _tokens(_Cand x) {
    final pop = x.popularity <= 0 ? 0 : math.log(x.popularity + 1).floor();
    return [
      'l:${x.lang}',
      'k:${x.kind}',
      for (final g in x.genreIds) 'g:$g',
      for (final g in x.genreIds) 'lg:${x.lang}:$g',
      if (x.year != null) 'd:${(x.year! ~/ 10) * 10}',
      'v:${x.vote.floor()}',
      'p:$pop',
    ];
  }

  /// The sliders' score, plus what the model has learned from your clicks.
  static double _score(_Cand x) =>
      _taste(x) +
      BunoTaste.i.ignoredPenalty('${x.kind}:${x.id}') +
      BunoTaste.i.modelBoost(_tokens(x));

  /// Soft score from language, genre, rating and popularity levers.
  static double _taste(_Cand x) {
    final c = _c;
    var t = 0.0;
    if (BunoConfig.csv(c.boostLangs).contains(x.lang)) t += c.hindiBoost;
    final bg = BunoConfig.csv(c.boostGenres);
    if (bg.isNotEmpty) {
      t += c.genreBoost * x.genreIds.where((g) => bg.contains('$g')).length;
    }
    t += (x.vote / 10.0) * c.ratingWeight;
    // log-scaled popularity, roughly 0..1
    final pop = (x.popularity <= 0 ? 0 : (math.log(x.popularity + 1) / 6.0))
        .clamp(0.0, 1.5);
    t += c.popularityWeight * (pop - 0.5);
    return t;
  }

  static List<ImdbExternalListItem> _finish(
    List<_Cand> xs, {
    Iterable<String> reserveLangs = const [],
    double share = 0,
  }) {
    var items = xs.take(_c.rowLimit).toList();
    if (reserveLangs.isNotEmpty && share > 0) {
      // Keep at least `share` of the row for the boosted languages, taken from
      // the best-scoring of them, and fill the rest with the best of the others.
      final want = (_c.rowLimit * share).round();
      final langs = xs.where((x) => reserveLangs.contains(x.lang)).take(want);
      final chosen = {...langs};
      for (final x in xs) {
        if (chosen.length >= _c.rowLimit) break;
        chosen.add(x);
      }
      items = chosen.toList()..sort((a, b) => b.score.compareTo(a.score));
    }
    if (_c.shuffle) items.shuffle();
    for (final x in items) {
      BunoTaste.i.observe('${x.kind}:${x.id}', _tokens(x));
      x.item.reason = x.reason;
    }
    return [for (final x in items) x.item];
  }

  static List<_Cand> _parse(List raws, String kind) {
    final out = <_Cand>[];
    for (final r in raws) {
      final id = r['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final date = (r['release_date'] ?? r['first_air_date'] ?? '').toString();
      final year = date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null;
      final vote = (r['vote_average'] as num?)?.toDouble() ?? 0;
      final pop = (r['popularity'] as num?)?.toDouble() ?? 0;
      out.add(_Cand(
        kind: kind,
        id: id,
        lang: (r['original_language'] ?? '').toString().toLowerCase(),
        genreIds: [for (final g in (r['genre_ids'] as List? ?? const [])) g as int],
        vote: vote,
        votes: (r['vote_count'] as num?)?.toInt() ?? 0,
        popularity: pop,
        year: year,
        date: date,
        item: ImdbExternalListItem(
          imdbId: '',
          tmdbId: id,
          title: (r['title'] ?? r['name'] ?? 'Unknown').toString(),
          posterUrl: r['poster_path'] as String?,
          backdropUrl: r['backdrop_path'] as String?,
          year: year,
          type: kind == 'tv' ? 'Series' : 'Movie',
          popularity: pop,
          rating: vote,
          overview: r['overview'] as String?,
        ),
      ));
    }
    return out;
  }
}

class _Cand {
  _Cand({
    required this.kind,
    required this.id,
    required this.lang,
    required this.genreIds,
    required this.vote,
    required this.votes,
    required this.popularity,
    required this.year,
    required this.date,
    required this.item,
  });
  final String kind, id, lang, date;
  final List<int> genreIds;
  final double vote, popularity;
  final int votes;
  final int? year;
  final ImdbExternalListItem item;
  double score = 0;
  String? reason;
}

/// What was read of your watch history for this Home load.
class _Hist {
  _Hist(this.trakt, this.jfOnly, this.played, this.traktInfo, this.jellyfinCount,
      this.loved, this.avoid, this.simklInfo);
  final String simklInfo;
  final List<(String, String)> trakt;
  final List<(String, String)> jfOnly;
  final Set<String> played;
  final String traktInfo;
  final int jellyfinCount;
  final Set<String> loved;
  final Set<String> avoid;
}

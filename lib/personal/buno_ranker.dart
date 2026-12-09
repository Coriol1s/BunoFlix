import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:server_core/server_core.dart';

import '../data/services/custom_external_lists_service.dart';
import '../preference/home_section_config.dart';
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

  static bool get _trakt => _c.traktSignedIn && _c.traktClientId.isNotEmpty;

  static bool get enabled => _c.hasTmdb;

  static void clearCache() => _memo.clear();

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
        if (_c.rowSimilar) _row(similarWatched, 'Similar to what you watched'),
      ];

  static HomeSectionConfig _row(String type, String title) =>
      HomeSectionConfig.pluginDynamic(
        serverId: 'custom',
        pluginSection: 'bunoflix-$type',
        pluginAdditionalData: '{"source":"$source","type":"$type","params":{}}',
        pluginDisplayText: title,
        pluginSource: HomeSectionPluginSource.custom,
      );

  static Future<List<ImdbExternalListItem>> rows(
    String type, {
    bool force = false,
    bool record = true,
  }) async {
    if (!enabled) return const [];
    await BunoTaste.i.load();
    final hit = _memo[type];
    if (!force &&
        hit != null &&
        DateTime.now().difference(hit.$1) < const Duration(hours: 1)) {
      return hit.$2;
    }
    final sw = Stopwatch()..start();
    try {
      final items = await (type == similarWatched
              ? _similar()
              : _trendingIndia())
          .timeout(const Duration(seconds: 35));
      debugPrint(
          '[BunoRanker] $type ok: ${items.length} items in ${sw.elapsedMilliseconds}ms');
      if (items.isNotEmpty) {
        _memo[type] = (DateTime.now(), items);
        if (record) {
          BunoTaste.i.recordShown([
            for (final it in items)
              '${it.type == 'Series' ? 'tv' : 'movie'}:${it.tmdbId}',
          ]);
        }
      }
      return items;
    } catch (e) {
      debugPrint(
          '[BunoRanker] $type gave up after ${sw.elapsedMilliseconds}ms');
      debugPrint('[BunoRanker] $type failed: $e');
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
      x.score = _taste(x) + BunoTaste.i.ignoredPenalty('${x.kind}:${x.id}');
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
        if (!_langCache.containsKey('${s.$1}:${s.$2}')) s,
    ];
    for (var i = 0; i < todo.length; i += 10) {
      await Future.wait([
        for (final s in todo.skip(i).take(10))
          () async {
            try {
              final d = await _dio.get('/${s.$1}/${s.$2}',
                  queryParameters: {'api_key': _key});
              _langCache['${s.$1}:${s.$2}'] =
                  (d.data['original_language'] ?? '?').toString().toLowerCase();
            } catch (_) {}
          }(),
      ]);
      await BunoTaste.i.saveLangs();
    }
  }

  static Future<List<ImdbExternalListItem>> _similar() async {
    final played = <String>{};
    var seeds = <(String, String)>[];
    var traktInfo = _trakt ? 'signed in' : 'not signed in';
    var jellyfinCount = 0;
    if (_trakt) {
      try {
        final watched = await _traktWatched();
        traktInfo = '${watched.length} watched titles read';
        for (final w in watched) {
          played.add('${w.$1}:${w.$2}');
          seeds.add((w.$1, w.$2));
        }
      } catch (e) {
        traktInfo = 'FAILED: $e';
        debugPrint('[BunoRanker] Trakt failed: $e');
      }
    }
    // If Trakt gave nothing (failed or empty), Jellyfin history seeds the row.
    final traktSeedCount = seeds.length;
    if (_c.useJellyfinHistory &&
        GetIt.instance.isRegistered<MediaServerClient>()) {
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
        if (played.add('$kind:$tmdb') && traktSeedCount == 0) {
          seeds.add((kind, tmdb));
        }
      }
    }
    if (!_c.showMovies) seeds = [for (final s in seeds) if (s.$1 != 'movie') s];
    if (!_c.showShows) seeds = [for (final s in seeds) if (s.$1 != 'tv') s];
    if (_c.seedOrder == 1) seeds.shuffle();
    // Titles you opened from Home lead the seeds: opening one is a stronger
    // signal than anything the watch history says about it.
    final openedSeeds = <(String, String)>[
      for (final k in BunoTaste.i.recentlyOpened(6))
        if (k.contains(':'))
          (k.split(':').first, k.split(':').last),
    ].where((s) =>
        (s.$1 == 'movie' ? _c.showMovies : _c.showShows) &&
        !BunoTaste.i.dismissed.containsKey('${s.$1}:${s.$2}')).toList();
    if (openedSeeds.isNotEmpty) {
      seeds = [
        ...openedSeeds,
        for (final s in seeds)
          if (!openedSeeds.contains(s)) s,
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
      await _loadLangs(seeds).timeout(const Duration(seconds: 10));
    } catch (_) {}
    for (final s in seeds) {
      final lang = _langCache['${s.$1}:${s.$2}'] ?? '?';
      seedLangs[lang] = (seedLangs[lang] ?? 0) + 1;
    }

    final scores = <String, double>{};
    final agree = <String, int>{};
    final byKey = <String, _Cand>{};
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
            }).then((r) => (kind, _parse(r.data['results'] as List? ?? const [], kind))),
        ]);
        for (final (kind, items) in found) {
          for (final it in items.take(_c.perSeedCap)) {
            final k = '$kind:${it.id}';
            if (played.contains(k) || !_passes(it) || byKey.containsKey(k)) {
              continue;
            }
            byKey[k] = it;
            scores[k] = 0.5;
            agree[k] = math.max(_c.minSeedsAgree, 1);
          }
        }
      } catch (e) {
        debugPrint('[BunoRanker] language candidates failed: $e');
      }
    }
    final out = <_Cand>[];
    for (final e in byKey.entries) {
      if ((agree[e.key] ?? 0) < _c.minSeedsAgree) continue;
      e.value.score = scores[e.key]! +
          _taste(e.value) +
          BunoTaste.i.ignoredPenalty(e.key);
      out.add(e.value);
    }
    out.sort((a, b) => b.score.compareTo(a.score));
    final langMix = seedLangs.entries.map((e) => '${e.key} ${e.value}').join(', ');
    lastSimilarReport =
        'Trakt: $traktInfo. Jellyfin history: $jellyfinCount. '
        'Seeds used: ${seeds.length} of $seedsAvailable (languages: ${langMix.isEmpty ? 'unknown' : langMix}). '
        'Candidates: ${out.length}, of which ${out.where((x) => boostLangs.contains(x.lang)).length} in boosted languages.';
    return _finish(out, reserveLangs: boostLangs, share: effShare);
  }

  /// Hard filters shared by every row.
  static bool _passes(_Cand x) {
    final c = _c;
    if (BunoTaste.i.dismissed.containsKey('${x.kind}:${x.id}')) return false;
    if (BunoConfig.csv(c.excludeLangs).contains(x.lang)) return false;
    final ex = BunoConfig.csv(c.excludeGenres);
    if (x.genreIds.any((g) => ex.contains('$g'))) return false;
    if (c.minRating > 0 && x.votes >= 10 && x.vote < c.minRating) return false;
    if (c.oldestYear > 1950 && x.year != null && x.year! < c.oldestYear) {
      return false;
    }
    return true;
  }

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
}

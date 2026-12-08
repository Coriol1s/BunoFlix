import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:server_core/server_core.dart';

import '../data/services/custom_external_lists_service.dart';
import '../preference/home_section_config.dart';
import 'buno_config.dart';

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

  static Future<List<ImdbExternalListItem>> rows(String type) async {
    if (!enabled) return const [];
    final hit = _memo[type];
    if (hit != null &&
        DateTime.now().difference(hit.$1) < const Duration(hours: 1)) {
      return hit.$2;
    }
    try {
      final items = type == similarWatched
          ? await _similar()
          : await _trendingIndia();
      if (items.isNotEmpty) _memo[type] = (DateTime.now(), items);
      return items;
    } catch (e) {
      debugPrint('[BunoRanker] $type failed: $e');
      return hit?.$2 ?? const [];
    }
  }

  static Future<List<ImdbExternalListItem>> _trendingIndia() async {
    final movies = _c.showMovies ? await _discover('movie') : <ImdbExternalListItem>[];
    final shows = _c.showShows ? await _discover('tv') : <ImdbExternalListItem>[];
    final out = <ImdbExternalListItem>[];
    for (var i = 0; i < 20; i++) {
      if (i < movies.length) out.add(movies[i]);
      if (i < shows.length) out.add(shows[i]);
    }
    return out;
  }

  static Future<List<ImdbExternalListItem>> _discover(String kind) async {
    final r = await _dio.get('/discover/$kind', queryParameters: {
      'api_key': _key,
      'with_origin_country': _c.originCountry,
      'sort_by': 'popularity.desc',
      'vote_count.gte': _c.minVotes,
      'include_adult': false,
    });
    return _parse(r.data['results'] as List? ?? const [], kind);
  }

  /// Watched titles (newest first) as (kind, tmdbId, lastWatched), from Trakt.
  static Future<List<(String, String, DateTime)>> _traktWatched() async {
    final out = <(String, String, DateTime)>[];
    await _c.traktEnsureFresh();
    for (final kind in const ['movies', 'shows']) {
      final r = await Dio().get(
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

  static Future<List<ImdbExternalListItem>> _similar() async {
    final played = <String>{};
    final seeds = <(String, String)>[];
    if (_trakt) {
      try {
        for (final w in await _traktWatched()) {
          played.add('${w.$1}:${w.$2}');
          if (seeds.length < _c.seeds) seeds.add((w.$1, w.$2));
        }
      } catch (e) {
        debugPrint('[BunoRanker] Trakt failed: $e');
      }
    }
    if (_c.useJellyfinHistory &&
        GetIt.instance.isRegistered<MediaServerClient>()) {
      final client = GetIt.instance<MediaServerClient>();
      final res = await client.itemsApi.getItems(
        sortBy: 'DatePlayed',
        sortOrder: 'Descending',
        filters: const ['IsPlayed'],
        includeItemTypes: const ['Movie', 'Series'],
        recursive: true,
        limit: 60,
        fields: 'ProviderIds',
      );
      for (final raw in (res['Items'] as List? ?? const [])) {
        final ids = raw['ProviderIds'] as Map? ?? const {};
        final tmdb = (ids['Tmdb'] ?? ids['tmdb'])?.toString();
        if (tmdb == null || tmdb.isEmpty) continue;
        final kind = raw['Type'] == 'Series' ? 'tv' : 'movie';
        played.add('$kind:$tmdb');
        if (!_trakt && seeds.length < _c.seeds) seeds.add((kind, tmdb));
      }
    }
    if (seeds.isEmpty) return const [];
    final scores = <String, double>{};
    final byKey = <String, ImdbExternalListItem>{};
    for (var s = 0; s < seeds.length; s++) {
      final (kind, id) = seeds[s];
      final weight = (1.0 - s * _c.recencyDecay).clamp(0.05, 1.0); // newer watches count more
      try {
        final r = await _dio.get('/$kind/$id/recommendations',
            queryParameters: {'api_key': _key});
        final raws = (r.data['results'] as List? ?? const []);
        final parsed = _parse(raws, kind);
        for (var i = 0; i < parsed.length; i++) {
          final it = parsed[i];
          final k = '$kind:${it.tmdbId}';
          if (played.contains(k)) continue;
          final lang = (raws[i]['original_language'] ?? '').toString();
          final bonus = lang == 'hi' ? _c.hindiBoost : 0.0;
          scores[k] = (scores[k] ?? 0) +
              weight +
              bonus +
              ((it.rating ?? 0) / 20.0) * _c.ratingWeight;
          byKey[k] = it;
        }
      } catch (e) {
        debugPrint('[BunoRanker] seed $kind/$id failed: $e');
      }
    }
    final keys = scores.keys.toList()
      ..sort((a, b) => scores[b]!.compareTo(scores[a]!));
    return [for (final k in keys.take(40)) byKey[k]!];
  }

  static List<ImdbExternalListItem> _parse(List raws, String kind) {
    final out = <ImdbExternalListItem>[];
    for (final r in raws) {
      final id = r['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final date = (r['release_date'] ?? r['first_air_date'] ?? '').toString();
      out.add(ImdbExternalListItem(
        imdbId: '',
        tmdbId: id,
        title: (r['title'] ?? r['name'] ?? 'Unknown').toString(),
        posterUrl: r['poster_path'] as String?,
        backdropUrl: r['backdrop_path'] as String?,
        year: date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null,
        type: kind == 'tv' ? 'Series' : 'Movie',
        popularity: (r['popularity'] as num?)?.toDouble(),
        rating: (r['vote_average'] as num?)?.toDouble(),
        overview: r['overview'] as String?,
      ));
    }
    return out;
  }
}

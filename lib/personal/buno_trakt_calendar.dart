import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';

import '../data/models/calendar_entry.dart';
import '../data/repositories/seerr_repository.dart';
import 'buno_config.dart';

/// Upcoming episodes and movie releases for what is on your Trakt watchlist
/// and in the shows you follow there, so the calendar covers titles that are
/// not in Sonarr or Radarr yet.
class BunoTraktCalendar {
  BunoTraktCalendar._();

  static final _dio = Dio(BaseOptions(
    baseUrl: 'https://api.trakt.tv',
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 20),
    validateStatus: (_) => true,
  ));

  /// Entries on local days from [start] up to but not including [end]. Empty
  /// when Trakt is not signed in or does not answer.
  static Future<List<CalendarEntry>> load(DateTime start, DateTime end) async {
    final cfg = BunoConfig.i;
    await cfg.load();
    if (!cfg.traktSignedIn || cfg.traktClientId.trim().isEmpty) return const [];
    try {
      await cfg.traktEnsureFresh();
    } catch (_) {}
    final out = <CalendarEntry>[];
    // Trakt answers at most 33 days at a time, from a day it is given in UTC,
    // so start a day early and let the caller's day filter trim the rest.
    var from = DateTime(start.year, start.month, start.day)
        .subtract(const Duration(days: 1));
    final last = DateTime(end.year, end.month, end.day);
    var guard = 0;
    while (from.isBefore(last) && guard++ < 6) {
      final days = last.difference(from).inDays.clamp(1, 31);
      final day = _date(from);
      final results = await Future.wait([
        _get('/calendars/my/shows/$day/$days'),
        _get('/calendars/my/movies/$day/$days'),
      ]);
      for (final raw in results[0]) {
        final e = _episode(raw);
        if (e != null && _inRange(e, start, end)) out.add(e);
      }
      for (final raw in results[1]) {
        final e = _movie(raw);
        if (e != null && _inRange(e, start, end)) out.add(e);
      }
      from = from.add(Duration(days: days));
    }
    return out;
  }

  static bool _inRange(CalendarEntry e, DateTime start, DateTime end) =>
      !e.day.isBefore(start) && e.day.isBefore(end);

  static Future<List<Map<String, dynamic>>> _get(String path) async {
    try {
      final r = await _dio.get<dynamic>(
        path,
        options: Options(headers: BunoConfig.i.traktHeaders()),
      );
      if (r.statusCode != 200 || r.data is! List) return const [];
      return [
        for (final x in r.data as List)
          if (x is Map) Map<String, dynamic>.from(x),
      ];
    } catch (e) {
      debugPrint('[BunoTraktCalendar] $path failed: $e');
      return const [];
    }
  }

  static int? _id(Map? ids, String k) {
    final v = ids?[k];
    return v is num ? v.toInt() : int.tryParse('${v ?? ''}');
  }

  static CalendarEntry? _episode(Map<String, dynamic> raw) {
    final show = raw['show'];
    final ep = raw['episode'];
    final aired = raw['first_aired'];
    if (show is! Map || ep is! Map || aired is! String) return null;
    final when = DateTime.tryParse(aired)?.toLocal();
    if (when == null) return null;
    final season = (ep['season'] as num?)?.toInt();
    final number = (ep['number'] as num?)?.toInt();
    final ids = show['ids'] is Map ? show['ids'] as Map : null;
    final tvdb = _id(ids, 'tvdb');
    final trakt = _id(ids, 'trakt');
    return CalendarEntry(
      key: 'trakt:${trakt ?? show['title']}:$season:$number',
      kind: CalendarEntryKind.episode,
      release: CalendarRelease.airing,
      date: when,
      hasTime: true,
      title: '${show['title'] ?? ''}',
      episodeTitle: ep['title'] as String?,
      seasonNumber: season,
      episodeNumber: number,
      year: (show['year'] as num?)?.toInt(),
      tvdbId: tvdb,
      tmdbId: _id(ids, 'tmdb'),
      imdbId: ids?['imdb'] as String?,
      monitored: false,
    );
  }

  static CalendarEntry? _movie(Map<String, dynamic> raw) {
    final movie = raw['movie'];
    final released = raw['released'];
    if (movie is! Map || released is! String) return null;
    final d = DateTime.tryParse(released);
    if (d == null) return null;
    final ids = movie['ids'] is Map ? movie['ids'] as Map : null;
    final trakt = _id(ids, 'trakt');
    return CalendarEntry(
      key: 'trakt:movie:${trakt ?? movie['title']}',
      kind: CalendarEntryKind.movie,
      release: CalendarRelease.cinema,
      date: DateTime(d.year, d.month, d.day),
      hasTime: false,
      title: '${movie['title'] ?? ''}',
      year: (movie['year'] as num?)?.toInt(),
      tmdbId: _id(ids, 'tmdb'),
      imdbId: ids?['imdb'] as String?,
      monitored: false,
    );
  }

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// What is on the user's Trakt watchlist, by the ids Sonarr, Radarr and the
/// server's library use.
class BunoWatchlist {
  BunoWatchlist(this._keys);
  final Set<String> _keys;

  bool contains(CalendarEntry e) {
    final series = e.isEpisode;
    bool has(String provider, Object? id) =>
        id != null &&
        '$id'.isNotEmpty &&
        _keys.contains('${series ? 's' : 'm'}:$provider:${'$id'.toLowerCase()}');
    return has('tvdb', e.tvdbId) ||
        has('tmdb', e.tmdbId) ||
        has('imdb', e.imdbId);
  }

  /// The Trakt watchlist and the Seerr one, which is the Watchlist button on a
  /// title's page, together. Null when neither answers, so the caller can tell
  /// "no watchlist" from "an empty one".
  static Future<BunoWatchlist?> load() async {
    final parts = await Future.wait<Set<String>?>([_loadTrakt(), _loadSeerr()]);
    final trakt = parts[0];
    final seerr = parts[1];
    if (trakt == null && seerr == null) return null;
    return BunoWatchlist({...?trakt, ...?seerr});
  }

  static Future<Set<String>?> _loadSeerr() async {
    try {
      if (!GetIt.instance.isRegistered<SeerrRepository>()) return null;
      final repo = await GetIt.instance.getAsync<SeerrRepository>();
      final keys = <String>{};
      final shows = <int>[];
      var page = 1;
      var pages = 1;
      while (page <= pages && page <= 10) {
        final result = await repo.getWatchlist(page: page);
        pages = result.totalPages;
        for (final item in result.results) {
          final type = item.mediaType;
          if (type != 'tv' && type != 'movie') continue;
          keys.add('${type == 'tv' ? 's' : 'm'}:tmdb:${item.id}');
          if (type == 'tv') shows.add(item.id);
        }
        page++;
      }
      // Older Sonarr versions don't report a TMDb id, so also learn each
      // watchlisted show's TVDB/IMDb id to match on.
      for (var i = 0; i < shows.length && i < 60; i += 6) {
        final batch = shows.skip(i).take(6);
        await Future.wait(batch.map((id) async {
          try {
            final ext = (await repo.getTvDetails(id)).externalIds;
            if (ext?.tvdbId != null) keys.add('s:tvdb:${ext!.tvdbId}');
            final imdb = ext?.imdbId;
            if (imdb != null && imdb.isNotEmpty) {
              keys.add('s:imdb:${imdb.toLowerCase()}');
            }
          } catch (_) {}
        }));
      }
      return keys;
    } catch (e) {
      debugPrint('[BunoWatchlist] Seerr watchlist failed: $e');
      return null;
    }
  }

  static Future<Set<String>?> _loadTrakt() async {
    final cfg = BunoConfig.i;
    await cfg.load();
    if (!cfg.traktSignedIn || cfg.traktClientId.trim().isEmpty) return null;
    try {
      await cfg.traktEnsureFresh();
    } catch (_) {}
    final keys = <String>{};
    var answered = false;
    for (final kind in const ['shows', 'movies']) {
      try {
        final r = await BunoTraktCalendar._dio.get<dynamic>(
          '/users/me/watchlist/$kind',
          options: Options(headers: cfg.traktHeaders()),
        );
        if (r.statusCode != 200 || r.data is! List) continue;
        answered = true;
        final series = kind == 'shows';
        for (final x in r.data as List) {
          if (x is! Map) continue;
          final node = x[series ? 'show' : 'movie'];
          final ids = node is Map ? node['ids'] : null;
          if (ids is! Map) continue;
          for (final p in const ['tvdb', 'tmdb', 'imdb']) {
            final v = ids[p];
            if (v == null || '$v'.isEmpty) continue;
            keys.add('${series ? 's' : 'm'}:$p:${'$v'.toLowerCase()}');
          }
        }
      } catch (e) {
        debugPrint('[BunoWatchlist] $kind failed: $e');
      }
    }
    return answered ? keys : null;
  }
}


/// Upcoming episodes and releases for what is on the Seerr watchlist (the
/// Watchlist button on a title's page), so a title you saved but have not
/// added to Sonarr or Radarr still shows its next air date.
class BunoSeerrCalendar {
  BunoSeerrCalendar._();

  static const _img = 'https://image.tmdb.org/t/p';

  static Future<List<CalendarEntry>> load(DateTime start, DateTime end) async {
    try {
      if (!GetIt.instance.isRegistered<SeerrRepository>()) return const [];
      final repo = await GetIt.instance.getAsync<SeerrRepository>();
      final shows = <int>[];
      final movies = <int>[];
      var page = 1;
      var pages = 1;
      while (page <= pages && page <= 10) {
        final result = await repo.getWatchlist(page: page);
        pages = result.totalPages;
        for (final item in result.results) {
          if (item.mediaType == 'tv') shows.add(item.id);
          if (item.mediaType == 'movie') movies.add(item.id);
        }
        page++;
      }
      final out = <CalendarEntry>[];
      final jobs = <Future<void> Function()>[
        for (final id in shows.take(60))
          () async {
            try {
              final json = await repo.getTvDetailsRaw(id);
              final tmdbEps = _episodes(json, start, end);
              final anime = json['originalLanguage'] == 'ja'
                  ? await _anilist(json, start, end)
                  : null;
              out.addAll(anime ?? tmdbEps);
            } catch (_) {}
          },
        for (final id in movies.take(60))
          () async {
            try {
              final m = _movie(await repo.getMovieDetailsRaw(id), start, end);
              if (m != null) out.add(m);
            } catch (_) {}
          },
      ];
      for (var i = 0; i < jobs.length; i += 6) {
        await Future.wait(jobs.skip(i).take(6).map((j) => j()));
      }
      return out;
    } catch (e) {
      debugPrint('[BunoSeerrCalendar] failed: $e');
      return const [];
    }
  }

  static DateTime? _day(Object? v) {
    final d = DateTime.tryParse('${v ?? ''}');
    return d == null ? null : DateTime(d.year, d.month, d.day);
  }

  static String? _image(Object? path, String size) =>
      path is String && path.isNotEmpty ? '$_img/$size$path' : null;

  static final _anilistDio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 15),
    validateStatus: (_) => true,
  ));

  static String _norm(String? t) =>
      (t ?? '').toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '');

  /// Airing times for a currently airing anime, from AniList, which carries
  /// the exact broadcast time and whether Crunchyroll streams it. Null when
  /// AniList has no confident match, so the TMDb dates are used instead.
  static Future<List<CalendarEntry>?> _anilist(
    Map<String, dynamic> json,
    DateTime start,
    DateTime end,
  ) async {
    try {
      final name = '${json['name'] ?? json['title'] ?? ''}';
      if (name.isEmpty) return null;
      final r = await _anilistDio.post<dynamic>(
        'https://graphql.anilist.co',
        data: {
          'query': r'query($s:String){Media(search:$s,type:ANIME,'
              r'status_in:[RELEASING,NOT_YET_RELEASED],sort:SEARCH_MATCH){'
              r'title{romaji english native} externalLinks{site type} '
              r'airingSchedule(notYetAired:true,perPage:12){'
              r'nodes{episode airingAt}}}}',
          'variables': {'s': name},
        },
      );
      final media = (r.data is Map ? r.data['data'] : null)?['Media'];
      if (media is! Map) return null;
      final titles = media['title'] is Map ? media['title'] as Map : const {};
      final want = _norm(name);
      final matched = [titles['english'], titles['romaji']]
          .map((t) => _norm(t as String?))
          .any((t) => t.isNotEmpty && (t == want || t.contains(want) || want.contains(t)));
      if (!matched) return null;
      final onCrunchyroll = [
        for (final l in (media['externalLinks'] as List? ?? const []))
          if (l is Map && l['site'] == 'Crunchyroll') l,
      ].isNotEmpty;
      final nodes = (media['airingSchedule']?['nodes'] as List?) ?? const [];
      if (nodes.isEmpty) return null;
      final base = _episodes(json, DateTime(2000), DateTime(2100));
      final season = base.isNotEmpty
          ? base.last.seasonNumber
          : (json['numberOfSeasons'] as num?)?.toInt();
      final ext = json['externalIds'] is Map ? json['externalIds'] as Map : null;
      final tmdb = (json['id'] as num?)?.toInt();
      final first = _day(json['firstAirDate']);
      final out = <CalendarEntry>[];
      for (final n in nodes) {
        if (n is! Map) continue;
        final at = (n['airingAt'] as num?)?.toInt();
        final ep = (n['episode'] as num?)?.toInt();
        if (at == null) continue;
        final when = DateTime.fromMillisecondsSinceEpoch(at * 1000);
        final day = DateTime(when.year, when.month, when.day);
        if (day.isBefore(start) || !day.isBefore(end)) continue;
        out.add(CalendarEntry(
          key: 'seerr:tv:$tmdb:$season:$ep',
          kind: CalendarEntryKind.episode,
          release: CalendarRelease.airing,
          date: when,
          hasTime: true,
          title: name,
          seasonNumber: season,
          episodeNumber: ep,
          overview: json['overview'] as String?,
          posterUrl: _image(json['posterPath'], 'w500'),
          backdropUrl: _image(json['backdropPath'], 'w1280'),
          network: onCrunchyroll ? 'Crunchyroll' : null,
          year: first?.year,
          tvdbId: (ext?['tvdbId'] as num?)?.toInt(),
          tmdbId: tmdb,
          imdbId: ext?['imdbId'] as String?,
          monitored: false,
        ));
      }
      return out.isEmpty ? null : out;
    } catch (e) {
      debugPrint('[BunoSeerrCalendar] AniList failed: $e');
      return null;
    }
  }

  static List<CalendarEntry> _episodes(
    Map<String, dynamic> json,
    DateTime start,
    DateTime end,
  ) {
    final ext = json['externalIds'] is Map ? json['externalIds'] as Map : null;
    final tmdb = (json['id'] as num?)?.toInt();
    final out = <CalendarEntry>[];
    for (final field in const ['nextEpisodeToAir', 'lastEpisodeToAir']) {
      final ep = json[field];
      if (ep is! Map) continue;
      final day = _day(ep['airDate']);
      if (day == null || day.isBefore(start) || !day.isBefore(end)) continue;
      final season = (ep['seasonNumber'] as num?)?.toInt();
      final number = (ep['episodeNumber'] as num?)?.toInt();
      final first = _day(json['firstAirDate']);
      out.add(CalendarEntry(
        key: 'seerr:tv:$tmdb:$season:$number',
        kind: CalendarEntryKind.episode,
        release: CalendarRelease.airing,
        date: day,
        hasTime: false,
        title: '${json['name'] ?? json['title'] ?? ''}',
        episodeTitle: ep['name'] as String?,
        seasonNumber: season,
        episodeNumber: number,
        overview: (ep['overview'] as String?)?.isNotEmpty == true
            ? ep['overview'] as String
            : json['overview'] as String?,
        posterUrl: _image(json['posterPath'], 'w500'),
        backdropUrl: _image(json['backdropPath'], 'w1280'),
        stillUrl: _image(ep['stillPath'], 'w780'),
        year: first?.year,
        tvdbId: (ext?['tvdbId'] as num?)?.toInt(),
        tmdbId: tmdb,
        imdbId: ext?['imdbId'] as String?,
        monitored: false,
      ));
    }
    return out;
  }

  static CalendarEntry? _movie(
    Map<String, dynamic> json,
    DateTime start,
    DateTime end,
  ) {
    final day = _day(json['releaseDate']);
    if (day == null || day.isBefore(start) || !day.isBefore(end)) return null;
    final tmdb = (json['id'] as num?)?.toInt();
    final ext = json['externalIds'] is Map ? json['externalIds'] as Map : null;
    return CalendarEntry(
      key: 'seerr:movie:$tmdb',
      kind: CalendarEntryKind.movie,
      release: CalendarRelease.cinema,
      date: day,
      hasTime: false,
      title: '${json['title'] ?? json['name'] ?? ''}',
      overview: json['overview'] as String?,
      posterUrl: _image(json['posterPath'], 'w500'),
      backdropUrl: _image(json['backdropPath'], 'w1280'),
      runtimeMinutes: (json['runtime'] as num?)?.toInt(),
      year: day.year,
      tmdbId: tmdb,
      imdbId: ext?['imdbId'] as String?,
      monitored: false,
    );
  }
}

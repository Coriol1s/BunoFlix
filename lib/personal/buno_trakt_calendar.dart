import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../data/models/calendar_entry.dart';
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

  /// Null when Trakt isn't signed in or doesn't answer, so the caller can tell
  /// "no watchlist" from "an empty one".
  static Future<BunoWatchlist?> load() async {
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
    return answered ? BunoWatchlist(keys) : null;
  }
}

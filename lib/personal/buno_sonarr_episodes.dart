import 'package:flutter/foundation.dart';

import 'buno_arr.dart';
import 'buno_config.dart';

/// One episode as Sonarr lists it.
class BunoSonarrEpisode {
  const BunoSonarrEpisode({
    required this.id,
    required this.season,
    required this.number,
    required this.title,
    required this.hasFile,
    this.airDate,
  });

  final int id;
  final int season;
  final int number;
  final String title;
  final bool hasFile;
  final String? airDate;
}

/// Requests single episodes straight from Sonarr.
///
/// Seerr can only ask for whole seasons, so for "just these episodes" the
/// series is added to Sonarr with nothing monitored, and only the ticked
/// episodes are monitored and searched. A request made this way does not show
/// up in Seerr.
class BunoSonarrEpisodes {
  BunoSonarrEpisodes._();

  static bool get available => BunoConfig.i.sonarrDirect;

  /// Finds [tvdbId] in Sonarr, adding it with every episode unmonitored when
  /// it isn't there yet, and returns its Sonarr id with the episode list.
  static Future<(int, List<BunoSonarrEpisode>)> load({
    required int tvdbId,
    int? profileId,
    String? rootFolder,
    bool anime = false,
  }) async {
    await BunoConfig.i.load();

    int? seriesId;
    final found = await BunoArr.get('sonarr', '/series', query: {
      'tvdbId': tvdbId,
    });
    if (found is List && found.isNotEmpty && found.first is Map) {
      seriesId = (found.first as Map)['id'] as int?;
    }

    if (seriesId == null) {
      final lookup = await BunoArr.get('sonarr', '/series/lookup', query: {
        'term': 'tvdb:$tvdbId',
      });
      if (lookup is! List || lookup.isEmpty || lookup.first is! Map) {
        throw StateError('Sonarr could not find that series.');
      }
      final series = Map<String, dynamic>.from(lookup.first as Map);

      profileId ??= await _firstId('/qualityprofile');
      rootFolder ??= await _firstPath('/rootfolder');
      if (profileId == null || rootFolder == null) {
        throw StateError('Sonarr has no quality profile or root folder set.');
      }

      series
        ..['qualityProfileId'] = profileId
        ..['rootFolderPath'] = rootFolder
        ..['monitored'] = true
        ..['seasonFolder'] = true
        ..['addOptions'] = {
          'monitor': 'none',
          'searchForMissingEpisodes': false,
          'searchForCutoffUnmetEpisodes': false,
        };
      if (anime) series['seriesType'] = 'anime';

      final added = await BunoArr.request('sonarr', 'POST', '/series', body: series);
      seriesId = added is Map ? added['id'] as int? : null;
      if (seriesId == null) throw StateError('Sonarr did not add the series.');
    }

    // A freshly added series fills in its episode list a moment later.
    var episodes = <BunoSonarrEpisode>[];
    for (var i = 0; i < 15; i++) {
      episodes = await _episodes(seriesId);
      if (episodes.isNotEmpty) break;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (episodes.isEmpty) {
      throw StateError('Sonarr has not listed the episodes yet. Try again in a moment.');
    }
    return (seriesId, episodes);
  }

  /// Monitors just [episodeIds] and tells Sonarr to search for them.
  static Future<void> request(List<int> episodeIds) async {
    await BunoArr.request('sonarr', 'PUT', '/episode/monitor', body: {
      'episodeIds': episodeIds,
      'monitored': true,
    });
    await BunoArr.request('sonarr', 'POST', '/command', body: {
      'name': 'EpisodeSearch',
      'episodeIds': episodeIds,
    });
  }

  static Future<List<BunoSonarrEpisode>> _episodes(int seriesId) async {
    final raw = await BunoArr.get('sonarr', '/episode', query: {
      'seriesId': seriesId,
    });
    if (raw is! List) return const [];
    final out = <BunoSonarrEpisode>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final id = e['id'];
      final season = e['seasonNumber'];
      final number = e['episodeNumber'];
      if (id is! int || season is! int || number is! int) continue;
      out.add(BunoSonarrEpisode(
        id: id,
        season: season,
        number: number,
        title: (e['title'] ?? 'Episode $number').toString(),
        hasFile: e['hasFile'] == true,
        airDate: e['airDate']?.toString(),
      ));
    }
    out.sort((a, b) {
      final s = a.season.compareTo(b.season);
      return s != 0 ? s : a.number.compareTo(b.number);
    });
    return out;
  }

  static Future<int?> _firstId(String path) async {
    final r = await BunoArr.get('sonarr', path);
    if (r is List && r.isNotEmpty && r.first is Map) {
      return (r.first as Map)['id'] as int?;
    }
    debugPrint('[BunoSonarrEpisodes] nothing at $path');
    return null;
  }

  static Future<String?> _firstPath(String path) async {
    final r = await BunoArr.get('sonarr', path);
    if (r is List && r.isNotEmpty && r.first is Map) {
      return (r.first as Map)['path']?.toString();
    }
    return null;
  }
}

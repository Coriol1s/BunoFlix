import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:server_core/server_core.dart';

import '../data/models/aggregated_item.dart';
import '../data/services/media_server_client_factory.dart';
import '../playback/subtitle_cues.dart';
import '../util/subtitle_track_logic.dart';

/// One place in a film Ask Buno could jump to.
class NavSceneMatch {
  final Duration at;
  final String line;
  final double score;
  const NavSceneMatch(this.at, this.line, this.score);

  /// Where playback starts: a little before the line, so the scene leads in.
  Duration get start {
    final s = at - const Duration(seconds: 10);
    return s.isNegative ? Duration.zero : s;
  }
}

class NavSceneResult {
  final AggregatedItem item;
  final List<NavSceneMatch> matches;
  final String? problem;
  const NavSceneResult(this.item, this.matches, {this.problem});
}

/// Finds a moment in a film from a line someone remembers, using the film's
/// own text subtitles from Jellyfin. Wording can be off by a word or two;
/// when several lines are close, Apple's model picks between them.
class NavSceneFinder {
  NavSceneFinder._();

  static final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 40),
      responseType: ResponseType.plain,
    ),
  );

  static const _stop = {
    'the', 'a', 'an', 'and', 'or', 'to', 'of', 'in', 'on', 'at', 'is', 'it',
    'where', 'when', 'scene', 'part', 'says', 'say', 'said', 'that', 'this',
    'with', 'from', 'play', 'for', 'he', 'she', 'they', 'his', 'her', 'their',
    'movie', 'film', 'show', 'episode', 'moment',
  };

  static List<String> _words(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r"[^a-z0-9\s']"), ' ')
      .replaceAll("'", '')
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();

  static Future<NavSceneResult> find(
    AggregatedItem item, {
    String quote = '',
    String description = '',
    required MethodChannel channel,
    required String question,
  }) async {
    final client = GetIt.instance<MediaServerClientFactory>()
        .clientForServerOrActive(item.serverId);
    final full = AggregatedItem(
      id: item.id,
      serverId: item.serverId,
      rawData: Map<String, dynamic>.from(
        await client.userLibraryApi.getItem(item.id),
      ),
    );
    final sources = full.mediaSources;
    if (sources.isEmpty) {
      return NavSceneResult(full, const [], problem: "I couldn't read this title's file.");
    }
    final source = sources.first;
    final streams = [
      for (final s in (source['MediaStreams'] as List? ?? const []))
        if (s is Map) Map<String, dynamic>.from(s),
    ].where((s) => s['Type'] == 'Subtitle' && isTextSubtitleStream(s)).toList();
    if (streams.isEmpty) {
      return NavSceneResult(
        full,
        const [],
        problem:
            "This one has no text subtitles to search. Download a subtitle for it from the player's subtitle menu, then ask again.",
      );
    }
    // English, not forced, first.
    streams.sort((a, b) {
      int rank(Map<String, dynamic> s) {
        final lang = '${s['Language'] ?? ''}'.toLowerCase();
        var r = lang.startsWith('en') ? 0 : 2;
        if (s['IsForced'] == true) r += 4;
        if ('${s['Title'] ?? ''}'.toLowerCase().contains('sdh')) r += 1;
        return r;
      }

      return rank(a).compareTo(rank(b));
    });
    final index = streams.first['Index'];
    final token = client.accessToken;
    final response = await _dio.get<String>(
      '${client.baseUrl}/Videos/${Uri.encodeComponent(full.id)}/'
      '${Uri.encodeComponent('${source['Id']}')}/Subtitles/$index/Stream.js',
      options: Options(headers: {
        'Authorization': buildServerAuthorizationHeader(
          scheme: 'MediaBrowser',
          deviceInfo: client.deviceInfo,
          accessToken: token,
        ),
        if (token != null && token.isNotEmpty) 'X-Emby-Token': token,
      }),
    );
    final cues = cuesFromTrackEvents(jsonDecode(response.data ?? ''))
      ..sort((a, b) => a.start.compareTo(b.start));
    if (cues.isEmpty) {
      return NavSceneResult(full, const [], problem: "I couldn't read this title's subtitles.");
    }

    final wanted = _words(quote.isNotEmpty ? quote : description)
        .where((w) => quote.isNotEmpty || !_stop.contains(w))
        .toList();
    if (wanted.isEmpty) {
      return NavSceneResult(full, const [], problem: 'Tell me a line from the scene, in quotes if you can.');
    }
    final wantedSet = wanted.toSet();
    final phrase = wanted.join(' ');
    final span = quote.isNotEmpty ? 3 : 6;

    final scored = <NavSceneMatch>[];
    for (var i = 0; i < cues.length; i++) {
      final buf = StringBuffer();
      for (var j = i; j < cues.length && j < i + span; j++) {
        buf
          ..write(cues[j].text)
          ..write(' ');
      }
      final text = buf.toString();
      final words = _words(text);
      final have = words.toSet();
      final hit = wantedSet.where(have.contains).length / wantedSet.length;
      var score = hit;
      if (words.join(' ').contains(phrase)) score += 1;
      if (score >= (quote.isNotEmpty ? 0.6 : 0.34)) {
        scored.add(
          NavSceneMatch(
            Duration(milliseconds: (cues[i].start * 1000).round()),
            text.replaceAll(RegExp(r'\s+'), ' ').trim(),
            score,
          ),
        );
      }
    }
    scored.sort((a, b) => b.score.compareTo(a.score));
    // Neighbouring windows find the same line; keep one per 20 seconds.
    final distinct = <NavSceneMatch>[];
    for (final m in scored) {
      if (distinct.every((d) => (d.at - m.at).inSeconds.abs() > 20)) {
        distinct.add(m);
      }
      if (distinct.length >= 6) break;
    }
    if (distinct.isEmpty) {
      return NavSceneResult(full, const [], problem: "I couldn't find that line in this title's subtitles.");
    }
    // A clear winner plays as is; a close call goes to the model.
    final clear = distinct.length == 1 ||
        distinct[0].score - distinct[1].score >= 0.25;
    if (!clear) {
      try {
        final raw = await channel.invokeMethod<Map>('pickScene', {
          'question': question,
          'moments': [
            for (var i = 0; i < distinct.length; i++)
              {'index': i, 'line': distinct[i].line},
          ],
        });
        final pick = (raw?['index'] as num?)?.toInt();
        if (pick != null && pick > 0 && pick < distinct.length) {
          final chosen = distinct.removeAt(pick);
          distinct.insert(0, chosen);
        }
      } catch (_) {}
    }
    return NavSceneResult(full, distinct);
  }
}

import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:server_core/server_core.dart';

import '../data/models/aggregated_item.dart';
import '../data/services/media_server_client_factory.dart';
import '../personal/buno_subdl.dart';
import '../playback/subtitle_cues.dart';
import '../util/remote_subtitle_labels.dart';
import '../util/subtitle_track_logic.dart';

/// One place in a film Ask Buno could jump to.
class NavSceneMatch {
  final Duration at;
  final String line;
  final double score;

  /// True when there was no dialogue to go by and the plot's order alone
  /// placed it.
  final bool approximate;

  const NavSceneMatch(this.at, this.line, this.score, {this.approximate = false});

  /// Where playback starts: a little before the line, so the scene leads in.
  Duration get start {
    final s = at - Duration(seconds: approximate ? 0 : 10);
    return s.isNegative ? Duration.zero : s;
  }
}

class NavSceneResult {
  final AggregatedItem item;
  final List<NavSceneMatch> matches;
  final String? problem;

  /// Where the dialogue came from, when it wasn't the file's own subtitles.
  final String? note;

  const NavSceneResult(this.item, this.matches, {this.problem, this.note});
}

class _Transcript {
  final List<SubtitleCue> cues;
  final String? note;
  const _Transcript(this.cues, [this.note]);
}

/// Finds a moment in a film from a line someone remembers ("where Cap says
/// 'avengers assemble'") or from what happens ("where the main character
/// dies").
///
/// Dialogue comes from the file's own text subtitles, else an English
/// subtitle fetched from SubDL for the same release, else one the Jellyfin
/// subtitle plugin downloads. A described moment is placed with the film's
/// plot from Wikipedia: Apple's model finds the plot sentence, guesses what's
/// said there, and the dialogue around that point in the film is searched.
/// With no subtitles anywhere, the plot's order alone gives a rough spot.
class NavSceneFinder {
  NavSceneFinder._();

  /// What a long search is doing, for Ask Buno to show ("Reading the
  /// script… 4 of 14"). Null when there's nothing to say.
  static final progress = ValueNotifier<String?>(null);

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
    'movie', 'film', 'show', 'episode', 'moment', 'go', 'take', 'me', 'jump',
    'skip', 'bit', 'one', 'gets', 'get', 'main', 'character', 'guy', 'was',
    'are', 'be', 'by', 'who', 'what', 'into', 'up', 'out', 'him', 'them',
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
    var full = await _load(client, item);
    if (full.mediaSources.isEmpty) {
      return NavSceneResult(full, const [], problem: "I couldn't read this title's file.");
    }

    final transcript = await _transcript(client, full, describing: quote.isEmpty);
    if (transcript.cues.isNotEmpty && transcript.note?.contains('library') == true) {
      full = await _load(client, full);
    }
    final cues = transcript.cues;
    final runtime = full.runtime ??
        (cues.isEmpty ? null : Duration(milliseconds: (cues.last.end * 1000).round()));

    // A remembered line: match it in the dialogue.
    if (quote.isNotEmpty && cues.isNotEmpty) {
      final matches = _matchQuote(cues, quote);
      // The line itself, word for word, is as sure as it gets.
      if (matches.isNotEmpty && matches.first.score >= 1) {
        await _choose(matches, channel, question, '');
        return NavSceneResult(full, matches, note: transcript.note);
      }
    }

    // A described moment, or a line that wasn't found word for word.
    progress.value = 'Reading the plot…';
    try {
      final plot = await _plot(full);
      final plan = await _plan(channel, full, plot, question);
      final s = plan.sentence;
      final plotLine = s >= 0 && s < plot.length ? plot[s] : '';
      final keywords = <String>{
        for (final k in plan.keywords) ..._stems(k),
        ..._stems(description.isNotEmpty ? description : quote),
        if (plotLine.isNotEmpty) ..._stems(plotLine),
      }..removeWhere((w) => w.length < 3 || _stop.contains(w));
      final lines = [if (quote.isNotEmpty) quote, ...plan.lines];

      if (cues.isEmpty) {
        final frac = s >= 0 && plot.isNotEmpty
            ? (s + 0.5) / plot.length
            : plan.percent == null
                ? null
                : plan.percent!.clamp(0, 100) / 100;
        if (frac == null || runtime == null) {
          return NavSceneResult(
            full,
            const [],
            problem:
                "There are no subtitles for this one anywhere I can reach, and I couldn't place that moment from the plot.",
          );
        }
        final spot = _snapToChapter(full, runtime * frac);
        return NavSceneResult(
          full,
          [NavSceneMatch(spot, plotLine.isNotEmpty ? plotLine : description, 0.3, approximate: true)],
          note: "There are no subtitles for this one anywhere I can reach, so this is where the plot puts it. It may be a minute or two off.",
        );
      }

      // Sound captions ("[thunder rumbling]") say what's happening when
      // nobody's talking; borrow them from a hearing-impaired subtitle.
      progress.value = 'Listening for sound cues…';
      final all = await _withSounds(full, cues);
      final totalSec = runtime == null ? all.last.end : runtime.inMilliseconds / 1000;

      // Where every plot sentence happens in this film, found by lining the
      // plot up with the dialogue in order. The model only has to say which
      // sentence is meant, which it's good at.
      (double, double)? span;
      if (plot.length >= 3 && s >= 0 && s < plot.length) {
        progress.value = 'Lining the plot up with the film…';
        final timeline = alignPlot(plot, all, totalSec);
        final t0 = timeline[s];
        final t1 = s + 1 < timeline.length ? timeline[s + 1] : t0 + 300;
        final end = math.min(math.max(t0 + 240, t1 + 120), t0 + 720);
        span = (math.max(0, t0 - 150), math.min(totalSec, end));
      } else if (plan.percent != null) {
        final c = plan.percent!.clamp(0, 100) / 100 * totalSec;
        span = (math.max(0, c - 600), math.min(totalSec, c + 600));
      }

      if (span == null) {
        // Nothing to place it by: read the whole script instead.
        final read = await _readScript(all, channel, question, plotLine, null, totalSec * 1000);
        if (read.isEmpty) {
          return NavSceneResult(full, const [], problem: "I couldn't find that scene.", note: transcript.note);
        }
        return NavSceneResult(full, read, note: transcript.note);
      }

      progress.value = 'Finding the moment…';
      final found = await _searchSpan(all, span, keywords, lines, channel, question, plotLine);
      if (found.isEmpty) {
        return NavSceneResult(full, const [], problem: "I couldn't find that scene.", note: transcript.note);
      }
      return NavSceneResult(full, found, note: transcript.note);
    } finally {
      progress.value = null;
    }
  }

  // ── Placing the moment ──────────────────────────────────────────────────

  static const _common = {
    'then', 'after', 'before', 'while', 'with', 'they', 'them', 'there',
    'their', 'that', 'this', 'when', 'where', 'which', 'what', 'into', 'from',
    'about', 'have', 'has', 'had', 'been', 'being', 'were', 'will', 'would',
    'also', 'later', 'during', 'other', 'another', 'himself', 'herself',
    'tells', 'told', 'finds', 'found', 'takes', 'goes', 'went', 'meanwhile',
    'however', 'because', 'only', 'back', 'still', 'eventually', 'soon',
  };

  /// Content words, roughly stemmed, so "storms" meets "storm".
  static Set<String> _stems(String text) {
    final out = <String>{};
    for (var w in _words(text)) {
      if (w.length < 4 || _stop.contains(w) || _common.contains(w)) continue;
      if (w.endsWith('ing') && w.length > 6) w = w.substring(0, w.length - 3);
      if (w.endsWith('ed') && w.length > 5) w = w.substring(0, w.length - 2);
      if (w.endsWith('s') && w.length > 4) w = w.substring(0, w.length - 1);
      out.add(w);
    }
    return out;
  }

  /// The time each plot sentence happens: plot and dialogue are put side
  /// by side in order, each sentence landing on the stretch of film whose
  /// dialogue shares its rarer words (names, places, things).
  @visibleForTesting
  static List<double> alignPlot(List<String> plot, List<SubtitleCue> cues, double total) {
    const bin = 60.0;
    final nb = math.max(1, (total / bin).ceil());
    final binWords = List.generate(nb, (_) => <String>{});
    for (final c in cues) {
      final b = math.min(nb - 1, (c.start / bin).floor());
      binWords[b].addAll(_stems(c.text));
    }
    final df = <String, int>{};
    for (final w in binWords) {
      for (final x in w) {
        df[x] = (df[x] ?? 0) + 1;
      }
    }
    final n = plot.length;
    final score = List.generate(n, (_) => List<double>.filled(nb, 0));
    for (var i = 0; i < n; i++) {
      final words = _stems(plot[i]);
      var top = 0.0;
      for (var b = 0; b < nb; b++) {
        var v = 0.0;
        for (final w in words) {
          final d = df[w];
          if (d == null || d > nb * 0.5) continue;
          final idf = math.log(nb / d);
          if (binWords[b].contains(w)) v += idf;
          if (b > 0 && binWords[b - 1].contains(w)) v += idf * 0.4;
          if (b + 1 < nb && binWords[b + 1].contains(w)) v += idf * 0.4;
        }
        score[i][b] = v;
        top = math.max(top, v);
      }
      for (var b = 0; b < nb; b++) {
        final evenly = math.exp(-math.pow((b + 0.5) / nb - (i + 0.5) / n, 2) / (2 * 0.2 * 0.2));
        score[i][b] = (top > 0 ? score[i][b] / top : 0) + 0.35 * evenly;
      }
    }
    // Best in-order placement: sentence i never lands before sentence i-1.
    final best = List.generate(n, (_) => List<double>.filled(nb, 0));
    final from = List.generate(n, (_) => List<int>.filled(nb, 0));
    for (var b = 0; b < nb; b++) {
      best[0][b] = score[0][b];
    }
    for (var i = 1; i < n; i++) {
      var runMax = -1e9;
      var runArg = 0;
      for (var b = 0; b < nb; b++) {
        if (best[i - 1][b] > runMax) {
          runMax = best[i - 1][b];
          runArg = b;
        }
        best[i][b] = score[i][b] + runMax;
        from[i][b] = runArg;
      }
    }
    var b = 0;
    for (var k = 1; k < nb; k++) {
      if (best[n - 1][k] > best[n - 1][b]) b = k;
    }
    final placed = List<int>.filled(n, 0);
    for (var i = n - 1; i >= 0; i--) {
      placed[i] = b;
      b = from[i][b];
    }
    return [for (final p in placed) p * bin];
  }

  /// Minute-long stretches inside [span], scored by the moment's words and
  /// likely lines; the model picks among the best few, then the line where
  /// it starts.
  static Future<List<NavSceneMatch>> _searchSpan(
    List<SubtitleCue> cues,
    (double, double) span,
    Set<String> keywords,
    List<String> lines,
    MethodChannel channel,
    String question,
    String plotLine,
  ) async {
    final inside = cues.where((c) => c.start >= span.$1 && c.start <= span.$2).toList();
    if (inside.isEmpty) return const [];
    final windows = <List<SubtitleCue>>[];
    for (final c in inside) {
      if (windows.isEmpty || c.start - windows.last.first.start > 45) windows.add([]);
      windows.last.add(c);
    }
    final lineWords = [
      for (final l in lines)
        if (_stems(l).length >= 2) _stems(l),
    ];
    final mid = (span.$1 + span.$2) / 2;
    final half = math.max(60.0, (span.$2 - span.$1) / 2);
    final scored = <(int, double)>[];
    for (var i = 0; i < windows.length; i++) {
      final have = <String>{for (final c in windows[i]) ..._stems(c.text)};
      final kw = keywords.isEmpty ? 0.0 : keywords.where(have.contains).length / math.min(4, keywords.length);
      var ln = 0.0;
      for (final w in lineWords) {
        ln = math.max(ln, w.where(have.contains).length / w.length);
      }
      final sounds = windows[i].where((c) => c.text.startsWith('[')).length;
      final centre = 1 - ((windows[i].first.start - mid).abs() / half).clamp(0.0, 1.0);
      scored.add((i, math.min(1.0, kw) + (ln >= 0.5 ? ln : 0) + 0.25 * centre + (sounds > 0 && kw > 0 ? 0.2 : 0)));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    final top = scored.take(6).map((e) => e.$1).toList()..sort();
    final order = await _rank(channel, question, plotLine, [
      for (final i in top) _cut(windows[i].map((c) => _clean(c.text)).join(' '), 420),
    ]);
    final best = windows[top[order.first]];
    final lineOrder = await _rank(channel, question, plotLine, [
      for (final c in best) _cut(_clean(c.text), 160),
    ]);
    final cue = best[lineOrder.first];
    return [
      NavSceneMatch(_at(cue), _join(best, best.indexOf(cue), 4), 3),
      for (final o in order.skip(1))
        NavSceneMatch(_at(windows[top[o]].first), _join(windows[top[o]], 0, 4), 1),
    ];
  }

  /// Adds the sound captions of a hearing-impaired English subtitle to
  /// [cues], their times matched to [cues] by the lines both share (another
  /// release can run at a different speed or start a little earlier).
  static Future<List<SubtitleCue>> _withSounds(AggregatedItem item, List<SubtitleCue> cues) async {
    bool isSound(String t) => RegExp(r'^\s*[\[(♪]').hasMatch(t);
    if (cues.where((c) => isSound(c.text)).length >= 25) return cues;
    try {
      final source = item.mediaSources.first;
      final release = '${source['Name'] ?? ''} ${source['Path'] ?? ''}'.split('/').last;
      final text = await BunoSubdl.fetchText(item, release: release, requireHearingImpaired: true);
      if (text == null) return cues;
      final hi = parseSubtitleText(text);
      String norm(String t) => t.toLowerCase().replaceAll(RegExp(r'\[[^\]]*\]|\([^)]*\)|[^a-z ]'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
      final mainAt = <String, double>{};
      final seen = <String>{};
      for (final c in cues) {
        final k = norm(c.text);
        if (k.length < 14) continue;
        if (!seen.add(k)) {
          mainAt.remove(k);
        } else {
          mainAt[k] = c.start;
        }
      }
      final pairs = <(double, double)>[];
      for (final c in hi) {
        final t = mainAt[norm(c.text)];
        if (t != null) pairs.add((c.start, t));
      }
      if (pairs.length < 15) return cues;
      var bestScale = 1.0, bestOffset = 0.0, bestIn = -1;
      for (final scale in const [1.0, 25 / 23.976, 23.976 / 25]) {
        final offsets = [for (final p in pairs) p.$2 - p.$1 * scale]..sort();
        final off = offsets[offsets.length ~/ 2];
        final inliers = pairs.where((p) => (p.$2 - (p.$1 * scale + off)).abs() < 1.5).length;
        if (inliers > bestIn) {
          bestIn = inliers;
          bestScale = scale;
          bestOffset = off;
        }
      }
      if (bestIn < pairs.length * 0.5) return cues;
      final sounds = [
        for (final c in hi)
          if (isSound(c.text))
            SubtitleCue(
              c.start * bestScale + bestOffset,
              c.end * bestScale + bestOffset,
              '[${c.text.replaceAll(RegExp(r'[\[\]()♪]'), '').trim()}]',
            ),
      ];
      return [...cues, ...sounds]..sort((a, b) => a.start.compareTo(b.start));
    } catch (e) {
      debugPrint('[NavScene] sounds: $e');
      return cues;
    }
  }

  // ── Loading ─────────────────────────────────────────────────────────────

  static Future<AggregatedItem> _load(MediaServerClient client, AggregatedItem item) async =>
      AggregatedItem(
        id: item.id,
        serverId: item.serverId,
        rawData: Map<String, dynamic>.from(await client.userLibraryApi.getItem(item.id)),
      );

  static List<Map<String, dynamic>> _textTracks(AggregatedItem item) {
    final source = item.mediaSources.first;
    final streams = [
      for (final s in (source['MediaStreams'] as List? ?? const []))
        if (s is Map) Map<String, dynamic>.from(s),
    ].where((s) => s['Type'] == 'Subtitle' && isTextSubtitleStream(s)).toList();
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
    return streams;
  }

  static Future<List<SubtitleCue>> _serverCues(
    MediaServerClient client,
    AggregatedItem item,
    Map<String, dynamic> stream,
  ) async {
    final source = item.mediaSources.first;
    final token = client.accessToken;
    final response = await _dio.get<String>(
      '${client.baseUrl}/Videos/${Uri.encodeComponent(item.id)}/'
      '${Uri.encodeComponent('${source['Id']}')}/Subtitles/${stream['Index']}/Stream.js',
      options: Options(headers: {
        'Authorization': buildServerAuthorizationHeader(
          scheme: 'MediaBrowser',
          deviceInfo: client.deviceInfo,
          accessToken: token,
        ),
        if (token != null && token.isNotEmpty) 'X-Emby-Token': token,
      }),
    );
    return cuesFromTrackEvents(jsonDecode(response.data ?? ''))
      ..sort((a, b) => a.start.compareTo(b.start));
  }

  static Future<_Transcript> _transcript(
    MediaServerClient client,
    AggregatedItem item, {
    required bool describing,
  }) async {
    // 1. The file's own text subtitles, or ones already added to it.
    final tracks = _textTracks(item);
    for (final t in tracks.take(2)) {
      try {
        final cues = await _serverCues(client, item, t);
        if (cues.length > 20) return _Transcript(cues);
      } catch (e) {
        debugPrint('[NavScene] server subtitles: $e');
      }
    }

    // 2. SubDL, for the same release where it has one. Nothing is added to
    // the library.
    try {
      final source = item.mediaSources.first;
      final release = '${source['Name'] ?? ''} ${source['Path'] ?? ''}'.split('/').last;
      final text = await BunoSubdl.fetchText(
        item,
        release: release,
        preferHearingImpaired: describing,
      );
      if (text != null) {
        final cues = parseSubtitleText(text)..sort((a, b) => a.start.compareTo(b.start));
        if (cues.length > 20) {
          return _Transcript(
            cues,
            "Used English subtitles from SubDL, so the timing may be a few seconds off.",
          );
        }
      }
    } catch (e) {
      debugPrint('[NavScene] SubDL: $e');
    }

    // 3. The Jellyfin subtitle plugin. Its download goes into the library,
    // the same as picking it from the subtitle menu.
    try {
      final results = await searchRemoteSubtitlesIn(client.itemsApi, item.id, const ['eng']);
      final first = results.firstOrNull?['Id']?.toString();
      if (first != null && first.isNotEmpty) {
        await client.itemsApi.downloadRemoteSubtitle(item.id, first);
        // Jellyfin writes the file before listing it; give it a moment.
        for (var i = 0; i < 4; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 900));
          final fresh = await _load(client, item);
          final added = _textTracks(fresh);
          if (added.isNotEmpty) {
            final cues = await _serverCues(client, fresh, added.first);
            if (cues.length > 20) {
              return _Transcript(
                cues,
                'Added English subtitles to the library from the subtitle plugin to search them.',
              );
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[NavScene] plugin: $e');
    }
    return const _Transcript([]);
  }

  // ── The plot ────────────────────────────────────────────────────────────

  static Future<List<String>> _plot(AggregatedItem item) async {
    String text = '';
    if (item.type == 'Movie') {
      try {
        text = await _wikipediaPlot(item);
      } catch (e) {
        debugPrint('[NavScene] Wikipedia: $e');
      }
    }
    if (text.trim().isEmpty) text = item.overview ?? '';
    var sentences = text
        .replaceAll(RegExp(r'\s+'), ' ')
        .split(RegExp(r'(?<=[.!?])\s+(?=[A-Z"\u201C])'))
        .map((s) => s.trim())
        .where((s) => s.length > 3)
        .toList();
    // The on-device model reads about 4,000 tokens; 40 sentences fit.
    while (sentences.length > 40) {
      sentences = [
        for (var i = 0; i < sentences.length; i += 2)
          i + 1 < sentences.length ? '${sentences[i]} ${sentences[i + 1]}' : sentences[i],
      ];
    }
    return sentences;
  }

  static Future<String> _wikipediaPlot(AggregatedItem item) async {
    const api = 'https://en.wikipedia.org/w/api.php';
    final headers = {'User-Agent': 'BunoFlix/1.0 (personal Jellyfin client)'};
    final search = await _dio.get<String>(api,
        queryParameters: {
          'action': 'query',
          'list': 'search',
          'srsearch': '${item.name} ${item.productionYear ?? ''} film',
          'srlimit': 5,
          'format': 'json',
          'formatversion': 2,
        },
        options: Options(headers: headers));
    final hits = ((jsonDecode(search.data ?? '{}') as Map)['query']?['search'] as List? ?? const [])
        .map((h) => '${(h as Map)['title']}')
        .toList();
    if (hits.isEmpty) return '';
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'\(.*?\)'), '').replaceAll(RegExp(r'[^a-z0-9]'), '');
    final name = norm(item.name);
    final title = hits.firstWhere(
      (h) => norm(h) == name && h.toLowerCase().contains('film'),
      orElse: () => hits.firstWhere((h) => norm(h) == name, orElse: () => hits.first),
    );
    final page = await _dio.get<String>(api,
        queryParameters: {
          'action': 'query',
          'prop': 'extracts',
          'explaintext': 1,
          'redirects': 1,
          'titles': title,
          'format': 'json',
          'formatversion': 2,
        },
        options: Options(headers: headers));
    final pages = (jsonDecode(page.data ?? '{}') as Map)['query']?['pages'] as List? ?? const [];
    final extract = pages.isEmpty ? '' : '${(pages.first as Map)['extract'] ?? ''}';
    final m = RegExp(r'\n==\s*(Plot|Synopsis|Plot summary|Story)\s*==\n').firstMatch(extract);
    if (m == null) return '';
    final rest = extract.substring(m.end);
    final end = RegExp(r'\n==[^=]').firstMatch(rest);
    return (end == null ? rest : rest.substring(0, end.start)).replaceAll(RegExp(r'\n===.*?===\n'), '\n');
  }

  static Future<({int sentence, int? percent, List<String> keywords, List<String> lines})> _plan(
    MethodChannel channel,
    AggregatedItem item,
    List<String> plot,
    String question,
  ) async {
    final cast = item.people
        .where((p) => p['Type'] == 'Actor')
        .take(8)
        .map((p) => p['Role'] != null && '${p['Role']}'.isNotEmpty ? '${p['Role']} (${p['Name']})' : '${p['Name']}')
        .join(', ');
    try {
      final raw = await channel.invokeMethod<Map>('planScene', {
        'question': question,
        'title': '${item.name}${item.productionYear == null ? '' : ' (${item.productionYear})'}',
        'cast': cast,
        'plot': plot,
      });
      return (
        sentence: (raw?['sentence'] as num?)?.toInt() ?? -1,
        percent: (raw?['percent'] as num?)?.toInt(),
        keywords: [for (final k in (raw?['keywords'] as List? ?? const [])) '$k'],
        lines: [for (final l in (raw?['lines'] as List? ?? const [])) '$l'],
      );
    } catch (e) {
      debugPrint('[NavScene] plan: $e');
      return (sentence: -1, percent: null, keywords: const <String>[], lines: const <String>[]);
    }
  }

  // ── Matching ────────────────────────────────────────────────────────────

  static List<NavSceneMatch> _matchQuote(List<SubtitleCue> cues, String quote) {
    final wanted = _words(quote);
    if (wanted.isEmpty) return [];
    final wantedSet = wanted.toSet();
    final phrase = wanted.join(' ');
    final scored = <NavSceneMatch>[];
    for (var i = 0; i < cues.length; i++) {
      final text = _join(cues, i, 3);
      final words = _words(text);
      final have = words.toSet();
      var score = wantedSet.where(have.contains).length / wantedSet.length;
      if (words.join(' ').contains(phrase)) score += 1;
      if (score >= 0.6) scored.add(NavSceneMatch(_at(cues[i]), text, score));
    }
    return _distinct(scored, 20);
  }

  static String _join(List<SubtitleCue> cues, int from, int span) {
    final buf = StringBuffer();
    final limit = cues[from].start + 40;
    for (var j = from; j < cues.length && j < from + span && cues[j].start <= limit; j++) {
      buf
        ..write(cues[j].text)
        ..write(' ');
    }
    return buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static Duration _at(SubtitleCue c) => Duration(milliseconds: (c.start * 1000).round());

  static List<NavSceneMatch> _distinct(List<NavSceneMatch> scored, int seconds) {
    scored.sort((a, b) => b.score.compareTo(a.score));
    final out = <NavSceneMatch>[];
    for (final m in scored) {
      if (out.every((d) => (d.at - m.at).inSeconds.abs() > seconds)) out.add(m);
      if (out.length >= 6) break;
    }
    return out;
  }

  static List<(double, String)> _chapters(AggregatedItem item) => [
        for (final c in (item.rawData['Chapters'] as List? ?? const []))
          if (c is Map && c['StartPositionTicks'] is num)
            ((c['StartPositionTicks'] as num) / 1e7, '${c['Name'] ?? ''}'),
      ];

  static String? _chapterAt(List<(double, String)> chapters, double seconds) {
    String? name;
    for (final c in chapters) {
      if (c.$1 <= seconds) name = c.$2;
    }
    return name;
  }

  static Duration _snapToChapter(AggregatedItem item, Duration at) {
    final s = at.inMilliseconds / 1000;
    final near = _chapters(item)
        .where((c) => (c.$1 - s).abs() < 120)
        .fold<(double, String)?>(null, (best, c) => best == null || (c.$1 - s).abs() < (best.$1 - s).abs() ? c : best);
    return near == null ? at : Duration(milliseconds: (near.$1 * 1000).round());
  }

  // ── Reading the script ──────────────────────────────────────────────────

  static String _clean(String t) => t.replaceAll(RegExp(r'\s+'), ' ').trim();

  /// The dialogue in stretches of about ten minutes, each short enough for
  /// the on-device model to read in one go.
  static List<List<SubtitleCue>> _chunks(List<SubtitleCue> cues) {
    final out = <List<SubtitleCue>>[];
    var current = <SubtitleCue>[];
    var chars = 0;
    for (final c in cues) {
      final len = _clean(c.text).length + 1;
      if (current.isNotEmpty &&
          (c.start - current.first.start > 600 || chars + len > 4800)) {
        out.add(current);
        current = [];
        chars = 0;
      }
      current.add(c);
      chars += len;
    }
    if (current.isNotEmpty) out.add(current);
    return out;
  }

  static String _clock(double seconds) {
    final s = seconds.round();
    final h = s ~/ 3600, m = (s % 3600) ~/ 60;
    return h > 0 ? '${h}h${m.toString().padLeft(2, '0')}' : '${m}m';
  }

  /// Rates every stretch of dialogue, then narrows the best ones down to a
  /// minute and then to a line. Best first.
  static Future<List<NavSceneMatch>> _readScript(
    List<SubtitleCue> cues,
    MethodChannel channel,
    String question,
    String plotLine,
    double? at,
    double totalMs,
  ) async {
    final chunks = _chunks(cues);
    final rated = <(int, double)>[];
    try {
      for (var i = 0; i < chunks.length; i++) {
        progress.value = 'Reading the script… ${i + 1} of ${chunks.length}';
        final text = chunks[i].map((c) => _clean(c.text)).join('\n');
        try {
          final raw = await channel.invokeMethod<Map>('rateChunk', {
            'question': question,
            'plot': plotLine,
            'text': text,
          });
          var score = ((raw?['score'] as num?) ?? 0).toDouble();
          // Where the plot puts it nudges, but never outweighs, the reading.
          if (at != null) {
            final mid = (chunks[i].first.start + chunks[i].last.end) / 2 * 1000 / totalMs;
            score += 2 * math.exp(-math.pow(mid - at, 2) / (2 * 0.12 * 0.12));
          }
          rated.add((i, score));
        } catch (e) {
          debugPrint('[NavScene] rate $i: $e');
        }
      }
      if (rated.isEmpty) return const [];
      rated.sort((a, b) => b.$2.compareTo(a.$2));
      // The runner-up is read too when it scored close.
      final top = [
        rated.first.$1,
        if (rated.length > 1 && rated.first.$2 - rated[1].$2 < 2.5) rated[1].$1,
      ];

      final out = <NavSceneMatch>[];
      for (final (n, index) in top.indexed) {
        progress.value = n == 0 ? 'Found the part, finding the moment…' : 'Checking one more part…';
        final chunk = chunks[index];
        // About a minute of dialogue each.
        final windows = <List<SubtitleCue>>[];
        for (final c in chunk) {
          if (windows.isEmpty || c.start - windows.last.first.start > 60) windows.add([]);
          windows.last.add(c);
        }
        final order = await _rank(
          channel,
          question,
          plotLine,
          [
            for (final w in windows)
              '(${_clock(w.first.start)}) ${_cut(w.map((c) => _clean(c.text)).join(' '), 420)}',
          ],
        );
        final best = windows[order.first];
        // Then the line inside that minute where it starts.
        final lineOrder = await _rank(
          channel,
          question,
          plotLine,
          [for (final c in best) _cut(_clean(c.text), 160)],
        );
        final cue = best[lineOrder.first];
        out.add(NavSceneMatch(_at(cue), _join(best, best.indexOf(cue), 4), 3 - n.toDouble()));
        // The other likely minutes of the best part follow, for Next match.
        if (n == 0) {
          for (final o in order.skip(1).take(2)) {
            out.add(NavSceneMatch(_at(windows[o].first), _join(windows[o], 0, 4), 1));
          }
        }
      }
      // Best part's pick, the runner-up part's pick, then the near misses.
      out.sort((a, b) => b.score.compareTo(a.score));
      return out;
    } finally {
      progress.value = null;
    }
  }

  static String _cut(String s, int max) => s.length <= max ? s : '${s.substring(0, max)}…';

  /// The model's pick first, then the rest in order.
  static Future<List<int>> _rank(
    MethodChannel channel,
    String question,
    String plotLine,
    List<String> lines,
  ) async {
    final order = List<int>.generate(lines.length, (i) => i);
    if (lines.length < 2) return order;
    try {
      final raw = await channel.invokeMethod<Map>('pickScene', {
        'question': question,
        'plot': plotLine,
        'moments': [
          for (var i = 0; i < lines.length; i++) {'index': i, 'line': lines[i]},
        ],
      });
      final pick = (raw?['index'] as num?)?.toInt();
      if (pick != null && pick > 0 && pick < lines.length) {
        order.remove(pick);
        order.insert(0, pick);
      }
    } catch (e) {
      debugPrint('[NavScene] rank: $e');
    }
    return order;
  }

  /// A clear winner stays first; a close call, or any described moment, goes
  /// to the model.
  static Future<void> _choose(
    List<NavSceneMatch> matches,
    MethodChannel channel,
    String question,
    String plotLine, {
    bool always = false,
  }) async {
    if (matches.length < 2) return;
    if (!always && matches[0].score - matches[1].score >= 0.25) return;
    try {
      final raw = await channel.invokeMethod<Map>('pickScene', {
        'question': question,
        'plot': plotLine,
        'moments': [
          for (var i = 0; i < matches.length; i++)
            {'index': i, 'line': matches[i].line},
        ],
      });
      final pick = (raw?['index'] as num?)?.toInt();
      if (pick != null && pick > 0 && pick < matches.length) {
        matches.insert(0, matches.removeAt(pick));
      }
    } catch (_) {}
  }
}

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
    final plot = await _plot(full);
    final plan = await _plan(channel, full, plot, question);
    final plotLine = plan.sentence >= 0 && plan.sentence < plot.length ? plot[plan.sentence] : '';
    final keywords = <String>{
      for (final k in plan.keywords) ..._words(k),
      ..._words(description.isNotEmpty ? description : quote).where((w) => !_stop.contains(w)),
      if (plotLine.isNotEmpty) ..._names(plotLine),
    }..removeWhere((w) => w.length < 3 || _stop.contains(w));
    final lines = [if (quote.isNotEmpty) quote, ...plan.lines];

    double? at;
    if (plan.sentence >= 0 && plot.isNotEmpty) {
      at = (plan.sentence + 0.5) / plot.length;
    } else if (plan.percent != null) {
      at = plan.percent!.clamp(0, 100) / 100;
    }

    if (cues.isEmpty) {
      if (at == null || runtime == null) {
        return NavSceneResult(
          full,
          const [],
          problem:
              "There are no subtitles for this one anywhere I can reach, and I couldn't place that moment from the plot.",
        );
      }
      final spot = _snapToChapter(full, runtime * at);
      return NavSceneResult(
        full,
        [NavSceneMatch(spot, plotLine.isNotEmpty ? plotLine : description, 0.3, approximate: true)],
        note: "There are no subtitles for this one anywhere I can reach, so this is where the plot puts it. It may be a minute or two off.",
      );
    }

    if (keywords.isEmpty && lines.isEmpty && at == null) {
      return NavSceneResult(full, const [],
          problem: 'Tell me a little more about the scene, or a line from it.');
    }

    final matches = _matchDescription(full, cues, runtime, keywords, lines, at);
    final sure = matches.isNotEmpty &&
        matches.first.score >= 1.5 &&
        (matches.length < 2 || matches[0].score - matches[1].score >= 0.3);
    if (sure) {
      await _choose(matches, channel, question, plotLine, always: true);
      return NavSceneResult(full, matches, note: transcript.note);
    }

    // Not sure: have the model read the whole script, ten minutes at a time.
    final total = runtime?.inMilliseconds.toDouble() ?? cues.last.end * 1000;
    final read = await _readScript(cues, channel, question, plotLine, at, total);
    if (read.isEmpty && matches.isEmpty) {
      return NavSceneResult(full, const [], problem: "I couldn't find that scene.", note: transcript.note);
    }
    final merged = [
      ...read,
      for (final m in matches)
        if (read.every((r) => (r.at - m.at).inSeconds.abs() > 45)) m,
    ].take(6).toList();
    if (read.isEmpty) await _choose(merged, channel, question, plotLine, always: true);
    return NavSceneResult(full, merged, note: transcript.note);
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

  /// Capitalised words in a plot sentence: the characters and places, which
  /// are what's most likely said out loud.
  static Iterable<String> _names(String sentence) => RegExp(r"\b[A-Z][a-z]{2,}\b")
      .allMatches(sentence)
      .map((m) => m.group(0)!.toLowerCase())
      .skip(1);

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

  static List<NavSceneMatch> _matchDescription(
    AggregatedItem item,
    List<SubtitleCue> cues,
    Duration? runtime,
    Set<String> keywords,
    List<String> lines,
    double? at,
  ) {
    final total = runtime?.inMilliseconds.toDouble() ??
        cues.last.end * 1000;
    final lineWords = [
      for (final l in lines)
        if (_words(l).length >= 2) _words(l).toSet(),
    ];
    final chapters = _chapters(item);
    final scored = <NavSceneMatch>[];
    for (var i = 0; i < cues.length; i += 2) {
      final text = _join(cues, i, 8);
      final have = _words(text).toSet();
      final kw = keywords.isEmpty
          ? 0.0
          : keywords.where(have.contains).length / math.min(4, keywords.length);
      var ln = 0.0;
      for (final w in lineWords) {
        ln = math.max(ln, w.where(have.contains).length / w.length);
      }
      if (ln < 0.5) ln = 0;
      final pos = cues[i].start * 1000 / total;
      final prior = at == null ? 0.0 : math.exp(-math.pow(pos - at, 2) / (2 * 0.07 * 0.07));
      final chapter = _chapterAt(chapters, cues[i].start);
      final ch = chapter != null && keywords.any(_words(chapter).contains) ? 0.3 : 0.0;
      final score = 0.9 * math.min(1.0, kw) + 1.2 * ln + 0.8 * prior + ch;
      if (score > 0.35) scored.add(NavSceneMatch(_at(cues[i]), text, score));
    }
    return _distinct(scored, 45);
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

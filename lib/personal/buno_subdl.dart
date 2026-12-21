import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:server_core/server_core.dart';

import '../data/models/aggregated_item.dart';
import '../util/language_codes.dart';
import 'buno_config.dart';

/// SubDL (subdl.com) as one more place to get subtitles from.
///
/// Its results are shaped like the Jellyfin plugin's, so they sit in the same
/// "Download subtitles" list. Picking one downloads the zip from SubDL, takes
/// the subtitle out and uploads it to Jellyfin as an external subtitle, which
/// then shows up beside the item's other tracks.
class BunoSubdl {
  BunoSubdl._();

  static const _api = 'https://api.subdl.com/api/v1/subtitles';
  static const _dl = 'https://dl.subdl.com';
  static const _formats = ['srt', 'ass', 'ssa', 'vtt'];

  static final _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 30),
  ));

  /// 639-2 to 639-1, the codes SubDL wants.
  static final Map<String, String> _to2 = {
    for (final e in kIso6391To6392.entries) e.value.toLowerCase(): e.key,
  };

  static bool isSubdl(Map<String, dynamic> result) =>
      result['BunoSubdlUrl'] is String;

  /// Why the last SubDL search found nothing, for the screen to show even when
  /// the Jellyfin plugin did find something. Null when it worked or was off.
  static String? lastError;

  static String describe(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map && data['error'] != null) return 'SubDL: ${data['error']}';
      final code = e.response?.statusCode;
      if (code == 401 || code == 403) return 'SubDL turned the API key down. Check it in Settings › Integrations.';
      if (code == 429) return "SubDL's daily limit for this key is used up.";
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError) {
        return "Couldn't reach SubDL.";
      }
      return 'SubDL failed${code == null ? '' : ' ($code)'}.';
    }
    final text = '$e'.replaceFirst('Bad state: ', '');
    return text.startsWith('SubDL') ? text : 'SubDL: $text';
  }

  /// What the Download subtitles entry says it searches.
  static String sourcesLabel(String plugin) =>
      BunoConfig.i.subdlKey.trim().isEmpty ? plugin : 'SubDL and the Jellyfin subtitle plugin';

  /// A search for one well-known film, to check the key from Settings.
  static Future<String> test() async {
    await BunoConfig.i.load();
    if (BunoConfig.i.subdlKey.trim().isEmpty) return 'No SubDL key saved yet.';
    try {
      final r = await _query({'tmdb_id': '299534', 'type': 'movie', 'languages': 'EN'});
      final n = (r['subtitles'] as List? ?? const []).length;
      return n > 0
          ? 'SubDL works: $n English subtitles for Avengers: Endgame.'
          : 'SubDL answered but found nothing for a test film.';
    } catch (e) {
      return describe(e);
    }
  }

  /// Runs the Jellyfin plugin search and the SubDL search together and lists
  /// SubDL's results first. Either side may fail or come back empty; the error
  /// only surfaces when nothing was found at all.
  static Future<List<Map<String, dynamic>>> merged(
    AggregatedItem item,
    List<String> languages,
    Future<List<Map<String, dynamic>>> Function() jellyfin,
  ) async {
    await BunoConfig.i.load();
    lastError = null;
    if (BunoConfig.i.subdlKey.trim().isEmpty) return jellyfin();

    Object? jellyfinError;
    Object? subdlError;
    final both = await Future.wait([
      jellyfin().catchError((Object e) {
        jellyfinError = e;
        return const <Map<String, dynamic>>[];
      }),
      search(item, languages).catchError((Object e) {
        subdlError = e;
        lastError = describe(e);
        debugPrint('[BunoSubdl] search failed: $e');
        return const <Map<String, dynamic>>[];
      }),
    ]);
    final all = [...both[1], ...both[0]];
    if (all.isEmpty) {
      final error = subdlError ?? jellyfinError;
      if (subdlError != null) throw StateError(describe(subdlError!));
      if (error != null) throw error;
    }
    return all;
  }

  static Future<List<Map<String, dynamic>>> search(
    AggregatedItem item,
    List<String> languages,
  ) async {
    final isEpisode = item.type == 'Episode';
    if (!isEpisode && item.type != 'Movie') return const [];

    final codes = <String>{
      for (final l in languages)
        (l.length == 2 ? l : _to2[l.toLowerCase()] ?? '').toUpperCase(),
    }..remove('');

    final base = <String, dynamic>{
      if (codes.isNotEmpty) 'languages': codes.join(','),
    };
    // Ways to name the title, best first. SubDL knows some films only by one
    // of their ids, so each is tried until one finds subtitles.
    final attempts = <Map<String, dynamic>>[];
    if (isEpisode) {
      final show = item.seriesName ?? item.name;
      final season = item.parentIndexNumber;
      final episode = item.indexNumber;
      if (show.isEmpty || season == null || episode == null) return const [];
      final ep = {'type': 'tv', 'season_number': season, 'episode_number': episode};
      final seriesTmdb = item.rawData['SeriesProviderIds'] is Map
          ? (item.rawData['SeriesProviderIds'] as Map)['Tmdb']?.toString()
          : null;
      if (seriesTmdb != null && seriesTmdb.isNotEmpty) {
        attempts.add({...ep, 'tmdb_id': seriesTmdb});
      }
      attempts.add({...ep, 'film_name': show});
    } else {
      final tmdb = item.tmdbId;
      final imdb = item.imdbId;
      if (tmdb != null && tmdb.isNotEmpty) attempts.add({'type': 'movie', 'tmdb_id': tmdb});
      if (imdb != null && imdb.isNotEmpty) attempts.add({'type': 'movie', 'imdb_id': imdb});
      attempts.add({
        'type': 'movie',
        'film_name': item.name,
        if (item.productionYear != null) 'year': item.productionYear,
      });
    }

    Map<String, dynamic>? data;
    Object? lastFailure;
    for (final attempt in attempts) {
      try {
        var r = await _query({...attempt, ...base});
        // A language SubDL doesn't list makes the whole search fail; ask
        // again for every language and keep the ones wanted.
        if (r['status'] != true && base.isNotEmpty) r = await _query(attempt);
        if (r['status'] != true) {
          lastFailure = StateError('SubDL: ${r['error'] ?? 'search failed'}');
          continue;
        }
        if ((r['subtitles'] as List? ?? const []).isNotEmpty) {
          data = r;
          break;
        }
        data ??= r;
      } on DioException catch (e) {
        // A bad key or a spent quota fails every attempt the same way.
        final code = e.response?.statusCode;
        if (code == 401 || code == 403 || code == 429) rethrow;
        lastFailure = e;
      }
    }
    if (data == null) throw lastFailure ?? StateError('SubDL: search failed');

    final out = <Map<String, dynamic>>[];
    for (final raw in (data['subtitles'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final url = raw['url']?.toString() ?? '';
      if (url.isEmpty) continue;
      final lang3 = _lang3(raw, codes);
      if (codes.isNotEmpty && !_wanted(raw, codes)) continue;
      final name = (raw['release_name'] ?? raw['name'] ?? 'SubDL').toString();
      out.add({
        'Id': 'subdl:$url',
        'Name': name,
        'Author': raw['author']?.toString(),
        'ProviderName': 'SubDL',
        'ThreeLetterISOLanguageName': lang3,
        'HearingImpaired': raw['hi'] == true,
        'FrameRate': raw['fps'] is num ? raw['fps'] : raw['framerate'],
        'BunoSubdlUrl': url,
        'BunoSubdlLang': lang3,
      });
    }
    return out;
  }

  static Future<Map<String, dynamic>> _query(Map<String, dynamic> params) async {
    final r = await _dio.get(
      _api,
      queryParameters: {
        'api_key': BunoConfig.i.subdlKey.trim(),
        'subs_per_page': 30,
        'client': 'custom_integration',
        ...params,
      },
      options: Options(validateStatus: (c) => c != null && c < 500 && c != 401 && c != 403 && c != 429),
    );
    var data = r.data;
    if (data is String) {
      try {
        data = jsonDecode(data);
      } catch (_) {}
    }
    if (data is! Map) throw StateError('SubDL sent an unreadable answer.');
    return Map<String, dynamic>.from(data);
  }

  /// A result with no language of its own is kept; one in another language
  /// (after a search that had to drop the language filter) isn't.
  static bool _wanted(Map raw, Set<String> codes) {
    final l = (raw['language'] ?? raw['lang'])?.toString().trim().toUpperCase() ?? '';
    if (l.isEmpty) return true;
    if (codes.contains(l)) return true;
    for (final c in codes) {
      final name = kIso6392Languages[kIso6391To6392[c.toLowerCase()]?.toLowerCase()];
      if (name != null && name.toUpperCase() == l) return true;
    }
    return false;
  }

  /// The zip for a result. A free key isn't let in on the download side, so a
  /// refusal is retried as an anonymous download.
  static Future<List<int>> _download(String path) async {
    final url = path.startsWith('http') ? path : '$_dl$path';
    Future<List<int>?> get(bool withKey) async => (await _dio.get<List<int>>(
          url,
          options: Options(
            responseType: ResponseType.bytes,
            headers: withKey ? {'x-api-key': BunoConfig.i.subdlKey.trim()} : null,
          ),
        ))
            .data;
    List<int>? bytes;
    try {
      bytes = await get(true);
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 401 || code == 403) {
        bytes = await get(false);
      } else {
        rethrow;
      }
    }
    if (bytes == null || bytes.isEmpty) throw StateError('SubDL sent an empty file.');
    return bytes;
  }

  /// The subtitle file inside a downloaded result, as (name, bytes).
  static (String, List<int>) _unpack(AggregatedItem item, List<int> bytes) {
    // A few results are the subtitle itself rather than a zip.
    if (bytes.length > 4 && !(bytes[0] == 0x50 && bytes[1] == 0x4B)) {
      return ('subtitle.srt', bytes);
    }
    final archive = ZipDecoder().decodeBytes(bytes);
    final files = [
      for (final f in archive.files)
        if (f.isFile && _formats.contains(_ext(f.name))) f,
    ];
    if (files.isEmpty) {
      throw StateError('That SubDL download had no subtitle file in it.');
    }
    final pick = _pickFor(item, files);
    final data = List<int>.from(pick.content);
    return (pick.name, data);
  }

  static String decodeText(List<int> data) {
    var d = data;
    if (d.length >= 3 && d[0] == 0xEF && d[1] == 0xBB && d[2] == 0xBF) d = d.sublist(3);
    try {
      return utf8.decode(d);
    } catch (_) {
      return latin1.decode(d, allowInvalid: true);
    }
  }

  /// English subtitle text for [item] straight from SubDL, without adding it
  /// to the library. [release] is the file's name, used to pick the subtitle
  /// made for the same cut so the timing lines up. Null when there's no key
  /// or nothing was found.
  static Future<String?> fetchText(
    AggregatedItem item, {
    String release = '',
    bool preferHearingImpaired = false,
    bool requireHearingImpaired = false,
  }) async {
    await BunoConfig.i.load();
    if (BunoConfig.i.subdlKey.trim().isEmpty) return null;
    var results = await search(item, const ['en']);
    if (requireHearingImpaired) {
      results = results.where((r) => r['HearingImpaired'] == true).toList();
    }
    if (results.isEmpty) return null;
    final want = release
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.length > 1)
        .toSet();
    double score(Map<String, dynamic> r) {
      final words = '${r['Name']}'
          .toLowerCase()
          .split(RegExp(r'[^a-z0-9]+'))
          .where((w) => w.length > 1)
          .toSet();
      var s = want.isEmpty ? 0.0 : words.intersection(want).length / want.length;
      if (r['HearingImpaired'] == true && preferHearingImpaired) s += 0.15;
      return s;
    }

    results.sort((a, b) => score(b).compareTo(score(a)));
    for (final r in results.take(3)) {
      try {
        final (_, data) = _unpack(item, await _download(r['BunoSubdlUrl'] as String));
        final text = decodeText(data);
        if (text.trim().isNotEmpty) return text;
      } catch (e) {
        debugPrint('[BunoSubdl] fetchText: $e');
      }
    }
    return null;
  }

  /// SubDL's own language field is a two letter code or an English name,
  /// depending on the endpoint. Falls back to the one language asked for.
  static String _lang3(Map raw, Set<String> asked) {
    final candidates = [raw['language'], raw['lang']]
        .map((v) => v?.toString().trim().toLowerCase() ?? '')
        .where((v) => v.isNotEmpty);
    for (final c in candidates) {
      if (c.length == 2) {
        final three = kIso6391To6392[c];
        if (three != null) return three.toLowerCase();
      }
      for (final e in kIso6392Languages.entries) {
        if (e.value.toLowerCase() == c) return e.key;
      }
    }
    if (asked.length == 1) {
      final three = kIso6391To6392[asked.first.toLowerCase()];
      if (three != null) return three.toLowerCase();
    }
    return 'eng';
  }

  /// Downloads the chosen result and uploads its subtitle to Jellyfin.
  static Future<void> attach(
    MediaServerClient client,
    AggregatedItem item,
    Map<String, dynamic> result,
  ) async {
    final path = result['BunoSubdlUrl'] as String;
    final lang = (result['BunoSubdlLang'] as String?) ?? 'eng';

    final (name, data) = _unpack(item, await _download(path));

    final token = client.accessToken ?? '';
    await _dio.post(
      '${client.baseUrl.replaceAll(RegExp(r'/+$'), '')}/Videos/${item.id}/Subtitles',
      data: jsonEncode({
        'Language': lang,
        'Format': _ext(name) == '' ? 'srt' : _ext(name),
        'IsForced': false,
        'Data': base64Encode(data),
      }),
      options: Options(
        contentType: 'application/json',
        headers: {
          'Authorization': 'MediaBrowser Token="$token"',
          'X-Emby-Token': token,
        },
      ),
    );
  }

  static String _ext(String name) {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }

  /// A season pack holds every episode, so the one for [item] is picked out by
  /// its S01E05 or 1x05 style number. A single-episode zip just gives its file.
  static ArchiveFile _pickFor(AggregatedItem item, List<ArchiveFile> files) {
    if (files.length == 1 || item.type != 'Episode') return files.first;
    final s = item.parentIndexNumber;
    final e = item.indexNumber;
    if (s == null || e == null) return files.first;
    final patterns = [
      RegExp('s0*$s[ ._-]*e0*$e(?!\\d)', caseSensitive: false),
      RegExp('(?<!\\d)0*${s}x0*$e(?!\\d)', caseSensitive: false),
      RegExp('(?<![a-z0-9])e0*$e(?!\\d)', caseSensitive: false),
    ];
    for (final p in patterns) {
      for (final f in files) {
        if (p.hasMatch(f.name)) return f;
      }
    }
    return files.first;
  }
}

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

  /// Runs the Jellyfin plugin search and the SubDL search together and lists
  /// SubDL's results first. Either side may fail or come back empty; the error
  /// only surfaces when nothing was found at all.
  static Future<List<Map<String, dynamic>>> merged(
    AggregatedItem item,
    List<String> languages,
    Future<List<Map<String, dynamic>>> Function() jellyfin,
  ) async {
    await BunoConfig.i.load();
    if (BunoConfig.i.subdlKey.isEmpty) return jellyfin();

    Object? jellyfinError;
    Object? subdlError;
    final both = await Future.wait([
      jellyfin().catchError((Object e) {
        jellyfinError = e;
        return const <Map<String, dynamic>>[];
      }),
      search(item, languages).catchError((Object e) {
        subdlError = e;
        debugPrint('[BunoSubdl] search failed: $e');
        return const <Map<String, dynamic>>[];
      }),
    ]);
    final all = [...both[1], ...both[0]];
    if (all.isEmpty) {
      final error = jellyfinError ?? subdlError;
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

    final query = <String, dynamic>{
      'api_key': BunoConfig.i.subdlKey,
      'subs_per_page': 30,
      if (codes.isNotEmpty) 'languages': codes.join(','),
    };
    if (isEpisode) {
      final show = item.seriesName ?? item.name;
      final season = item.parentIndexNumber;
      final episode = item.indexNumber;
      if (show.isEmpty || season == null || episode == null) return const [];
      query['film_name'] = show;
      query['type'] = 'tv';
      query['season_number'] = season;
      query['episode_number'] = episode;
    } else {
      query['type'] = 'movie';
      final tmdb = item.tmdbId;
      final imdb = item.imdbId;
      if (tmdb != null && tmdb.isNotEmpty) {
        query['tmdb_id'] = tmdb;
      } else if (imdb != null && imdb.isNotEmpty) {
        query['imdb_id'] = imdb;
      } else {
        query['film_name'] = item.name;
        if (item.productionYear != null) query['year'] = item.productionYear;
      }
    }

    final r = await _dio.get(_api, queryParameters: query);
    final data = r.data;
    if (data is! Map) throw StateError('SubDL sent an unreadable answer.');
    if (data['status'] != true) {
      throw StateError('SubDL: ${data['error'] ?? 'search failed'}');
    }

    final out = <Map<String, dynamic>>[];
    for (final raw in (data['subtitles'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final url = raw['url']?.toString() ?? '';
      if (url.isEmpty) continue;
      final lang3 = _lang3(raw, codes);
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

    final zip = await _dio.get<List<int>>(
      path.startsWith('http') ? path : '$_dl$path',
      options: Options(
        responseType: ResponseType.bytes,
        headers: {'x-api-key': BunoConfig.i.subdlKey},
      ),
    );
    final bytes = zip.data;
    if (bytes == null || bytes.isEmpty) {
      throw StateError('SubDL sent an empty file.');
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
    final content = pick.content;
    final data = content is List<int> ? content : List<int>.from(content as List);

    final token = client.accessToken ?? '';
    await _dio.post(
      '${client.baseUrl.replaceAll(RegExp(r'/+$'), '')}/Videos/${item.id}/Subtitles',
      data: jsonEncode({
        'Language': lang,
        'Format': _ext(pick.name),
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

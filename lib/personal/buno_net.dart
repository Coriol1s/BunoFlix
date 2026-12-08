import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'buno_config.dart';

/// Picks whichever address of a service answers, so one setup works over the
/// Tailscale VPN and through Tailscale Funnel alike.
class BunoNet {
  BunoNet._();

  static final _chosen = <String, String>{};
  static final _at = <String, DateTime>{};
  static const _ttl = Duration(seconds: 90);
  static final _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 3),
    receiveTimeout: const Duration(seconds: 3),
    validateStatus: (_) => true,
  ));

  /// The address that last answered for [service], if one was picked.
  static String? cached(String service) => _chosen[service];

  static void forget(String service) {
    _chosen.remove(service);
    _at.remove(service);
  }

  /// Probes all [urls] at once and returns the first, in the order given,
  /// that answers. Any reply below 500 counts: the host is up even when it
  /// wants a key. Null when none answer.
  static Future<String?> pick(
    List<String> urls,
    String path, {
    Map<String, String>? headers,
  }) async {
    if (urls.isEmpty) return null;
    if (urls.length == 1) return urls.first;
    final results = await Future.wait([
      for (final u in urls) _up('$u$path', headers),
    ]);
    for (var i = 0; i < urls.length; i++) {
      if (results[i]) return urls[i];
    }
    return null;
  }

  static Future<bool> _up(String url, Map<String, String>? headers) async {
    try {
      final r = await _dio.get(url, options: Options(headers: headers));
      return (r.statusCode ?? 599) < 500;
    } catch (_) {
      return false;
    }
  }

  /// Resolves and remembers the address for [service]. Within the cache
  /// window, or when nothing answers, the earlier choice stands.
  static Future<String?> resolve(
    String service,
    List<String> urls,
    String path, {
    Map<String, String>? headers,
    bool force = false,
  }) async {
    if (urls.isEmpty) return null;
    final at = _at[service];
    if (!force &&
        at != null &&
        _chosen[service] != null &&
        urls.contains(_chosen[service]) &&
        DateTime.now().difference(at) < _ttl) {
      return _chosen[service];
    }
    final best = await pick(urls, path, headers: headers);
    if (best != null) {
      _chosen[service] = best;
      _at[service] = DateTime.now();
      return best;
    }
    return _chosen[service] ?? urls.first;
  }

  static Future<String?> seerr({bool force = false}) {
    final c = BunoConfig.i;
    return resolve('seerr', c.seerrCandidates, '/api/v1/status', force: force);
  }

  static Future<String?> arr(String service, {bool force = false}) {
    final c = BunoConfig.i;
    final radarr = service == 'radarr';
    return resolve(
      service,
      radarr ? c.radarrCandidates : c.sonarrCandidates,
      '/api/v3/system/status',
      headers: {'X-Api-Key': radarr ? c.radarrKey : c.sonarrKey},
      force: force,
    );
  }

  /// Returns the Jellyfin address to use now. Asked at startup, when the
  /// network changes and when the server stops answering, so the app moves
  /// between the VPN address and the Funnel address on its own.
  static Future<String?> jellyfin({bool force = true}) async {
    await BunoConfig.i.load();
    final urls = BunoConfig.i.jellyfinCandidates;
    if (urls.length < 2) return null;
    final best = await resolve('jellyfin', urls, '/System/Info/Public',
        force: force);
    debugPrint('[BunoNet] jellyfin -> $best');
    return best;
  }
}

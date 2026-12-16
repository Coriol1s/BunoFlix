import 'package:dio/dio.dart';

import 'buno_config.dart';
import 'buno_net.dart';

/// Radarr and Sonarr, called straight from the app on whichever address
/// (Tailscale VPN or Funnel) answers.
class BunoArr {
  BunoArr._();

  static final _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 20),
    validateStatus: (_) => true,
  ));

  static bool has(String service) => service == 'radarr'
      ? BunoConfig.i.radarrDirect
      : BunoConfig.i.sonarrDirect;

  /// The calendar as the arr itself returns it. [start] and [end] are
  /// yyyy-MM-dd. Throws a [BunoArrException] with the status on failure.
  static Future<List<dynamic>> calendar(
    String service, {
    String? start,
    String? end,
    bool unmonitored = false,
  }) async {
    await BunoConfig.i.load();
    final radarr = service == 'radarr';
    final base = await BunoNet.arr(service);
    if (base == null) throw const BunoArrException(404);
    final key = radarr ? BunoConfig.i.radarrKey : BunoConfig.i.sonarrKey;
    Future<Response> go(String b) => _dio.get(
          '$b/api/v3/calendar',
          queryParameters: {
            'start': ?start,
            'end': ?end,
            'unmonitored': unmonitored,
            if (radarr) 'includeMovie': true else 'includeSeries': true,
            if (!radarr) 'includeEpisodeImages': true,
          },
          options: Options(headers: {'X-Api-Key': key}),
        );
    Response r;
    try {
      r = await go(base);
    } on DioException {
      // The chosen address stopped answering; look again and retry once.
      final again = await BunoNet.arr(service, force: true);
      if (again == null || again == base) rethrow;
      r = await go(again);
    }
    final code = r.statusCode ?? 0;
    if (code == 401 || code == 403) throw BunoArrException(403);
    if (code < 200 || code > 299) throw BunoArrException(code);
    return r.data is List ? r.data as List : const [];
  }

  /// Any GET on the arr's v3 API, with the same address failover as
  /// [calendar].
  static Future<dynamic> get(
    String service,
    String path, {
    Map<String, dynamic>? query,
  }) async {
    final r = await _send(service, 'GET', path, query: query);
    return r.data;
  }

  /// A POST on the arr's v3 API, such as a search command.
  static Future<void> post(
    String service,
    String path,
    Map<String, dynamic> body,
  ) async {
    await _send(service, 'POST', path, body: body);
  }

  /// Any call on the arr's v3 API that needs its answer back, such as adding
  /// a series or a PUT. [method] is GET, POST or PUT.
  static Future<dynamic> request(
    String service,
    String method,
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
  }) async {
    final r = await _send(service, method, path, query: query, body: body);
    return r.data;
  }

  static Future<Response> _send(
    String service,
    String method,
    String path, {
    Map<String, dynamic>? query,
    Map<String, dynamic>? body,
  }) async {
    await BunoConfig.i.load();
    final radarr = service == 'radarr';
    final base = await BunoNet.arr(service);
    if (base == null) throw const BunoArrException(404);
    final key = radarr ? BunoConfig.i.radarrKey : BunoConfig.i.sonarrKey;
    Future<Response> go(String b) => _dio.request(
          '$b/api/v3$path',
          data: body,
          queryParameters: query,
          options: Options(method: method, headers: {'X-Api-Key': key}),
        );
    Response r;
    try {
      r = await go(base);
    } on DioException {
      final again = await BunoNet.arr(service, force: true);
      if (again == null || again == base) rethrow;
      r = await go(again);
    }
    final code = r.statusCode ?? 0;
    if (code == 401 || code == 403) throw const BunoArrException(403);
    if (code < 200 || code > 299) throw BunoArrException(code);
    return r;
  }
}

class BunoArrException implements Exception {
  const BunoArrException(this.status);
  final int status;
  @override
  String toString() => 'Arr answered $status';
}

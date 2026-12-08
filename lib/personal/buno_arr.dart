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
}

class BunoArrException implements Exception {
  const BunoArrException(this.status);
  final int status;
  @override
  String toString() => 'Arr answered $status';
}

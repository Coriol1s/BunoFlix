import 'package:dio/dio.dart';
import 'package:server_core/server_core.dart';

import '../../util/signed_in_server_features.dart';

/// Everything the user has rated, item id to score out of 10, from the
/// Moonfin server plugin, or on Silo from Silo's own ratings. Null when the
/// endpoint is unreachable or the plugin is not installed, which callers
/// treat as the sort being unavailable.
Future<Map<String, double>?> fetchMyUserRatings(MediaServerClient client) async {
  final token = client.accessToken;
  if (token == null || token.isEmpty || !serverHasMoonfinPlugin(client)) {
    return null;
  }

  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 20),
      headers: {
        'Authorization': buildServerAuthorizationHeader(
          scheme: 'MediaBrowser',
          deviceInfo: client.deviceInfo,
          accessToken: token,
        ),
        'Accept': 'application/json',
      },
    ),
  );
  configureServerDio(dio);

  try {
    final response = await dio.get<Map<String, dynamic>>(
      '${client.baseUrl}/Moonfin/UserRatings/Mine',
    );
    final items = response.data?['Items'];
    if (items is! List) return null;

    final ratings = <String, double>{};
    for (final entry in items) {
      if (entry is! Map) continue;
      final id = entry['ItemId']?.toString();
      final rating = entry['Rating'];
      if (id == null || id.isEmpty || rating is! num) continue;
      ratings[id] = rating.toDouble();
    }
    return ratings;
  } catch (_) {
    return null;
  } finally {
    dio.close();
  }
}

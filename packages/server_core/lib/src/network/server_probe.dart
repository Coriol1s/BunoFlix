import 'package:dio/dio.dart';

import '../models/server_type.dart';
import 'json_body.dart';
import 'silo_public_info.dart';

/// Result of probing a base URL for a Jellyfin, Emby or Silo server.
class ServerProbeResult {
  /// The public server info in Jellyfin's `System/Info/Public` shape (`Id`,
  /// `ServerName`, `Version`, `ProductName`, ...). For Silo it is assembled
  /// from the native `/api/v2` system and branding endpoints by
  /// [siloPublicInfoToJellyfinShape].
  final Map<String, dynamic> info;
  final ServerType serverType;

  /// The base URL the server actually answered on, including any path prefix
  /// (e.g. `/emby` for reverse-proxied Emby) or a redirect-introduced base.
  /// Not application-normalized; callers should normalize as needed.
  final String resolvedBaseUrl;

  const ServerProbeResult({
    required this.info,
    required this.serverType,
    required this.resolvedBaseUrl,
  });
}

// Emby answers at both `/System/Info/Public` and `/emby/System/Info/Public`;
// reverse proxies often route only the latter, so both must be tried.
const _publicInfoPaths = <String>[
  '/System/Info/Public',
  '/emby/System/Info/Public',
];

/// Failures that concern the host, not the path: every other path on the same
/// address would fail the same way.
const _hostLevelFailures = {
  DioExceptionType.connectionError,
  DioExceptionType.connectionTimeout,
  DioExceptionType.badCertificate,
};

/// Probes [baseUrl] for a media server.
///
/// Silo's native API (`/api/v2/system/info`) is tried first. Silo also runs a
/// Jellyfin-compatible listener, and its native host can answer
/// `/System/Info/Public` with the web app's HTML, so checking for Silo first
/// keeps a native Silo address from being taken for anything else. Then the
/// Jellyfin/Emby public-info endpoint is tried at the root and under `/emby`.
/// Returns null if no server answers. Throws [SiloApiUnsupported] when Silo
/// answers that this build's API is retired.
///
/// When the first attempt fails at the connection level (refused, timed out,
/// certificate rejected) the host is unreachable on every path, so that error
/// is rethrown at once instead of waiting out the same failure per path.
///
/// Relies on [dio]'s configuration (timeouts, cert handling, validateStatus).
/// Rethrows the last [DioException] when every path failed at the network level
/// so callers can report the underlying error.
Future<ServerProbeResult?> probeServerPublicInfo(Dio dio, String baseUrl) async {
  final base = baseUrl.endsWith('/')
      ? baseUrl.substring(0, baseUrl.length - 1)
      : baseUrl;

  DioException? lastError;
  for (final path in _publicInfoPaths) {
    try {
      final result = await _probePath(dio, base, path);
      if (result != null) return result;
    } on DioException catch (e) {
      lastError = e;
    }
  }
  if (lastError != null) throw lastError;
  return null;
}

Future<Map<String, dynamic>?> _tryGetJson(Dio dio, String url) async {
  try {
    final response = await dio.get<dynamic>(url);
    return _isSuccess(response) ? asJsonMap(response.data) : null;
  } catch (_) {
    return null;
  }
}

Future<ServerProbeResult?> _probePath(
  Dio dio,
  String baseUrl,
  String endpointPath,
) async {
  final (response, requestUrl) = await _getFollowingRedirects(
    dio,
    '$baseUrl$endpointPath',
  );
  if (!_isSuccess(response)) return null;

  final data = asJsonMap(response.data);
  if (data == null) return null;

  return ServerProbeResult(
    info: data,
    serverType: ServerType.detect(
      data['ProductName'] as String?,
      data['Version'] as String?,
    ),
    resolvedBaseUrl: _stripSuffix(requestUrl, '/System/Info/Public'),
  );
}

Future<(Response<dynamic>, String)> _getFollowingRedirects(
  Dio dio,
  String url,
) async {
  var requestUrl = url;
  var response = await dio.get<dynamic>(requestUrl);

  var redirects = 0;
  while (response.statusCode != null &&
      const [301, 302, 307, 308].contains(response.statusCode) &&
      redirects < 5) {
    final location = response.headers.value('location');
    if (location == null || location.isEmpty) break;
    requestUrl = Uri.parse(requestUrl).resolve(location).toString();
    response = await dio.get<dynamic>(requestUrl);
    redirects++;
  }
  return (response, requestUrl);
}

bool _isSuccess(Response<dynamic> response) {
  final status = response.statusCode ?? 0;
  return status >= 200 && status < 300;
}

// Strip only the endpoint suffix, keeping any base-path prefix (e.g. the
// `/emby` of a reverse-proxied Emby) so later API calls hit it.
String _stripSuffix(String requestUrl, String suffix) {
  final uri = Uri.parse(requestUrl);
  var basePath = uri.path;
  if (basePath.toLowerCase().endsWith(suffix.toLowerCase())) {
    basePath = basePath.substring(0, basePath.length - suffix.length);
  }
  if (basePath.endsWith('/') && basePath.length > 1) {
    basePath = basePath.substring(0, basePath.length - 1);
  }
  return '${uri.scheme}://${uri.authority}$basePath';
}

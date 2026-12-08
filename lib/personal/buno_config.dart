import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// BunoFlix's own settings: API keys (kept in secure storage) and the tuning
/// knobs for the recommendation rows. Everything is entered in the app.
class BunoConfig {
  BunoConfig._();
  static final BunoConfig i = BunoConfig._();

  static const _secure = FlutterSecureStorage();
  static const _p = 'buno.';
  bool _loaded = false;

  // Secrets
  String tmdbKey = '';
  String traktClientId = '';
  String traktClientSecret = '';
  String traktAccess = '';
  String traktRefresh = '';
  int traktExpiresAt = 0; // epoch seconds
  String traktUser = ''; // only for display

  // Tuning
  double hindiBoost = 0.5;
  double ratingWeight = 1.0;
  double recencyDecay = 0.05;
  int seeds = 12;
  int minVotes = 20;
  String originCountry = 'IN';
  bool showMovies = true;
  bool showShows = true;
  bool rowTrending = true;
  bool rowSimilar = true;
  bool useJellyfinHistory = true;

  bool get hasTmdb => tmdbKey.isNotEmpty;
  bool get traktSignedIn => traktAccess.isNotEmpty;

  Future<void> load() async {
    if (_loaded) return;
    final sp = await SharedPreferences.getInstance();
    Future<String> s(String k) async => await _secure.read(key: '$_p$k') ?? '';
    tmdbKey = await s('tmdbKey');
    traktClientId = await s('traktClientId');
    traktClientSecret = await s('traktClientSecret');
    traktAccess = await s('traktAccess');
    traktRefresh = await s('traktRefresh');
    traktExpiresAt = int.tryParse(await s('traktExpiresAt')) ?? 0;
    traktUser = sp.getString('${_p}traktUser') ?? '';
    hindiBoost = sp.getDouble('${_p}hindiBoost') ?? hindiBoost;
    ratingWeight = sp.getDouble('${_p}ratingWeight') ?? ratingWeight;
    recencyDecay = sp.getDouble('${_p}recencyDecay') ?? recencyDecay;
    seeds = sp.getInt('${_p}seeds') ?? seeds;
    minVotes = sp.getInt('${_p}minVotes') ?? minVotes;
    originCountry = sp.getString('${_p}originCountry') ?? originCountry;
    showMovies = sp.getBool('${_p}showMovies') ?? showMovies;
    showShows = sp.getBool('${_p}showShows') ?? showShows;
    rowTrending = sp.getBool('${_p}rowTrending') ?? rowTrending;
    rowSimilar = sp.getBool('${_p}rowSimilar') ?? rowSimilar;
    useJellyfinHistory =
        sp.getBool('${_p}useJellyfinHistory') ?? useJellyfinHistory;
    _loaded = true;
  }

  Future<void> save() async {
    final sp = await SharedPreferences.getInstance();
    Future<void> w(String k, String v) => v.isEmpty
        ? _secure.delete(key: '$_p$k')
        : _secure.write(key: '$_p$k', value: v);
    await w('tmdbKey', tmdbKey.trim());
    await w('traktClientId', traktClientId.trim());
    await w('traktClientSecret', traktClientSecret.trim());
    await w('traktAccess', traktAccess);
    await w('traktRefresh', traktRefresh);
    await w('traktExpiresAt', traktExpiresAt == 0 ? '' : '$traktExpiresAt');
    await sp.setString('${_p}traktUser', traktUser);
    await sp.setDouble('${_p}hindiBoost', hindiBoost);
    await sp.setDouble('${_p}ratingWeight', ratingWeight);
    await sp.setDouble('${_p}recencyDecay', recencyDecay);
    await sp.setInt('${_p}seeds', seeds);
    await sp.setInt('${_p}minVotes', minVotes);
    await sp.setString('${_p}originCountry', originCountry.trim().toUpperCase());
    await sp.setBool('${_p}showMovies', showMovies);
    await sp.setBool('${_p}showShows', showShows);
    await sp.setBool('${_p}rowTrending', rowTrending);
    await sp.setBool('${_p}rowSimilar', rowSimilar);
    await sp.setBool('${_p}useJellyfinHistory', useJellyfinHistory);
  }

  // ---- Trakt private sign-in (device code flow) ----

  static final _dio = Dio(BaseOptions(
    baseUrl: 'https://api.trakt.tv',
    validateStatus: (_) => true,
    headers: {'trakt-api-version': '2', 'Content-Type': 'application/json'},
  ));

  /// Starts sign-in. Returns the code to show and the page to open.
  Future<Map<String, dynamic>> traktStartDeviceAuth() async {
    final r = await _dio.post('/oauth/device/code',
        data: jsonEncode({'client_id': traktClientId.trim()}));
    if (r.statusCode != 200) {
      throw Exception('Trakt said ${r.statusCode}. Check the client ID.');
    }
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// Polls until the user approves, the code expires or [cancelled] is true.
  Future<bool> traktPollDeviceAuth(
    Map<String, dynamic> start,
    bool Function() cancelled,
  ) async {
    var interval = (start['interval'] as num?)?.toInt() ?? 5;
    final deadline = DateTime.now()
        .add(Duration(seconds: (start['expires_in'] as num?)?.toInt() ?? 600));
    while (DateTime.now().isBefore(deadline) && !cancelled()) {
      await Future<void>.delayed(Duration(seconds: interval));
      final r = await _dio.post('/oauth/device/token',
          data: jsonEncode({
            'code': start['device_code'],
            'client_id': traktClientId.trim(),
            'client_secret': traktClientSecret.trim(),
          }));
      if (r.statusCode == 200) {
        await _storeToken(Map<String, dynamic>.from(r.data as Map));
        await _fetchUser();
        await save();
        return true;
      }
      if (r.statusCode == 429) interval += 1;
      if (const [404, 409, 410, 418].contains(r.statusCode)) return false;
    }
    return false;
  }

  Future<void> traktSignOut() async {
    traktAccess = '';
    traktRefresh = '';
    traktExpiresAt = 0;
    traktUser = '';
    await save();
  }

  Future<void> _storeToken(Map<String, dynamic> t) async {
    traktAccess = '${t['access_token']}';
    traktRefresh = '${t['refresh_token']}';
    traktExpiresAt = ((t['created_at'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch ~/ 1000) +
        ((t['expires_in'] as num?)?.toInt() ?? 7776000);
  }

  Future<void> _fetchUser() async {
    final r = await _dio.get('/users/settings',
        options: Options(headers: traktHeaders()));
    if (r.statusCode == 200) {
      traktUser = '${(r.data as Map)['user']?['username'] ?? ''}';
    }
  }

  Map<String, String> traktHeaders() => {
        'trakt-api-version': '2',
        'trakt-api-key': traktClientId.trim(),
        if (traktAccess.isNotEmpty) 'Authorization': 'Bearer $traktAccess',
      };

  /// Refreshes the token when it is about to expire.
  Future<void> traktEnsureFresh() async {
    if (!traktSignedIn || traktRefresh.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (traktExpiresAt - now > 86400) return;
    final r = await _dio.post('/oauth/token',
        data: jsonEncode({
          'refresh_token': traktRefresh,
          'client_id': traktClientId.trim(),
          'client_secret': traktClientSecret.trim(),
          'redirect_uri': 'urn:ietf:wg:oauth:2.0:oob',
          'grant_type': 'refresh_token',
        }));
    if (r.statusCode == 200) {
      await _storeToken(Map<String, dynamic>.from(r.data as Map));
      await save();
    }
  }
}

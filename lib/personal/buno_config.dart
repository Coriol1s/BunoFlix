import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'buno_net.dart';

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
  String subdlKey = '';
  String traktClientId = '';
  String traktClientSecret = '';
  String traktAccess = '';
  String traktRefresh = '';
  int traktExpiresAt = 0; // epoch seconds
  String traktUser = ''; // only for display
  String simklClientId = '';
  String simklAccess = '';
  String simklRefresh = '';
  int simklExpiresAt = 0;
  String mlUrl = '';
  String mlToken = '';
  String autoUser = '';
  String autoPass = '';
  String seerrUrl = '';
  String seerrApiKey = '';
  String seerrUserId = ''; // optional: act as this Seerr user id
  // Every service can have a Tailscale VPN address and a Funnel address.
  // The app uses the first that answers, in this order.
  String jellyfinVpn = '';
  String jellyfinFunnel = '';
  String seerrFunnel = '';
  String radarrUrl = '';
  String radarrFunnel = '';
  String radarrKey = '';
  String sonarrUrl = '';
  String sonarrFunnel = '';
  String sonarrKey = '';

  // Tuning
  double hindiBoost = 0.5;
  // Share of the "Similar" row reserved for boostLangs titles (0 turns it off).
  double hindiShare = 0.3;
  double ratingWeight = 1.0;
  double recencyDecay = 0.05;
  int seeds = 12;
  int minVotes = 20;
  String originCountry = 'IN';
  bool showMovies = true;
  bool showShows = true;
  bool rowTrending = true;
  bool rowSimilar = true;
  bool rowBecause = true;
  bool rowMood = true;
  bool rowTop10 = true;
  bool rowNewHindi = true;
  bool rowGems = true;
  bool rowAnimeNew = true;
  bool rowAnimeAiring = true;
  bool rowAnimeForYou = true;
  bool rowWatchlist = true;
  bool useJellyfinHistory = true;
  // More levers
  String boostLangs = 'hi'; // csv of ISO 639-1 codes, boosted by hindiBoost
  String excludeLangs = ''; // csv, removed from every row
  String trendingLangs = ''; // csv, Trending only; blank = any language
  String boostGenres = ''; // csv of TMDb genre ids
  String excludeGenres = '';
  double genreBoost = 0.4;
  double popularityWeight = 0; // >0 favours popular, <0 favours niche
  double minRating = 0; // TMDb vote average floor
  int oldestYear = 1950; // 1950 = no limit
  int rowLimit = 30;
  int minSeedsAgree = 1; // recommended by at least this many seeds
  int perSeedCap = 20;
  int recSource = 0; // 0 recommendations, 1 similar, 2 both
  int seedOrder = 0; // 0 most recent first, 1 random
  int trendingSort = 0; // 0 popularity, 1 rating, 2 newest
  int trendingWithinYears = 0; // 0 = any age
  bool shuffle = false;

  // ---- Shared by every device signed in to the same Jellyfin profile ----

  /// When the user last changed the settings (ms since epoch). When devices
  /// compare, the newest copy wins.
  int cfgStamp = 0;

  /// Whether API keys and sign-ins travel with the settings. The Jellyfin
  /// password for automatic sign-in never does.
  bool syncSecrets = true;

  /// Called after every save that came from this device, so the settings can
  /// be copied to the Jellyfin profile.
  void Function()? onLocalChange;

  static String _js(Map<String, dynamic> j, String k, String d) =>
      j[k] is String ? j[k] as String : d;
  static double _jd(Map<String, dynamic> j, String k, double d) =>
      j[k] is num ? (j[k] as num).toDouble() : d;
  static int _ji(Map<String, dynamic> j, String k, int d) =>
      j[k] is num ? (j[k] as num).toInt() : d;
  static bool _jb(Map<String, dynamic> j, String k, bool d) =>
      j[k] is bool ? j[k] as bool : d;

  /// Everything that should be the same on every device of one profile.
  Map<String, dynamic> toSyncJson() => {
        'v': 1,
        'stamp': cfgStamp,
        'seerrUrl': seerrUrl,
        'seerrUserId': seerrUserId,
        'jellyfinVpn': jellyfinVpn,
        'jellyfinFunnel': jellyfinFunnel,
        'seerrFunnel': seerrFunnel,
        'radarrUrl': radarrUrl,
        'radarrFunnel': radarrFunnel,
        'sonarrUrl': sonarrUrl,
        'sonarrFunnel': sonarrFunnel,
        'mlUrl': mlUrl,
        'traktUser': traktUser,
        'hindiBoost': hindiBoost,
        'hindiShare': hindiShare,
        'ratingWeight': ratingWeight,
        'recencyDecay': recencyDecay,
        'seeds': seeds,
        'minVotes': minVotes,
        'originCountry': originCountry,
        'showMovies': showMovies,
        'showShows': showShows,
        'rowTrending': rowTrending,
        'rowSimilar': rowSimilar,
        'rowBecause': rowBecause,
        'rowMood': rowMood,
        'rowTop10': rowTop10,
        'rowNewHindi': rowNewHindi,
        'rowGems': rowGems,
        'rowAnimeNew': rowAnimeNew,
        'rowAnimeAiring': rowAnimeAiring,
        'rowAnimeForYou': rowAnimeForYou,
        'rowWatchlist': rowWatchlist,
        'useJellyfinHistory': useJellyfinHistory,
        'boostLangs': boostLangs,
        'excludeLangs': excludeLangs,
        'trendingLangs': trendingLangs,
        'boostGenres': boostGenres,
        'excludeGenres': excludeGenres,
        'genreBoost': genreBoost,
        'popularityWeight': popularityWeight,
        'minRating': minRating,
        'oldestYear': oldestYear,
        'rowLimit': rowLimit,
        'minSeedsAgree': minSeedsAgree,
        'perSeedCap': perSeedCap,
        'recSource': recSource,
        'seedOrder': seedOrder,
        'trendingSort': trendingSort,
        'trendingWithinYears': trendingWithinYears,
        'shuffle': shuffle,
        if (syncSecrets) ...{
          'tmdbKey': tmdbKey,
          'subdlKey': subdlKey,
          'traktClientId': traktClientId,
          'traktClientSecret': traktClientSecret,
          'traktAccess': traktAccess,
          'traktRefresh': traktRefresh,
          'traktExpiresAt': traktExpiresAt,
          'simklClientId': simklClientId,
          'simklAccess': simklAccess,
          'simklRefresh': simklRefresh,
          'simklExpiresAt': simklExpiresAt,
          'mlToken': mlToken,
          'seerrApiKey': seerrApiKey,
          'radarrKey': radarrKey,
          'sonarrKey': sonarrKey,
        },
      };

  /// Takes a copy saved by another device. A value the copy does not carry
  /// (for example keys, when that device keeps them private) is left alone.
  void applySyncJson(Map<String, dynamic> j) {
    seerrUrl = _js(j, 'seerrUrl', seerrUrl);
    seerrUserId = _js(j, 'seerrUserId', seerrUserId);
    jellyfinVpn = _js(j, 'jellyfinVpn', jellyfinVpn);
    jellyfinFunnel = _js(j, 'jellyfinFunnel', jellyfinFunnel);
    seerrFunnel = _js(j, 'seerrFunnel', seerrFunnel);
    radarrUrl = _js(j, 'radarrUrl', radarrUrl);
    radarrFunnel = _js(j, 'radarrFunnel', radarrFunnel);
    sonarrUrl = _js(j, 'sonarrUrl', sonarrUrl);
    sonarrFunnel = _js(j, 'sonarrFunnel', sonarrFunnel);
    mlUrl = _js(j, 'mlUrl', mlUrl);
    traktUser = _js(j, 'traktUser', traktUser);
    hindiBoost = _jd(j, 'hindiBoost', hindiBoost);
    hindiShare = _jd(j, 'hindiShare', hindiShare);
    ratingWeight = _jd(j, 'ratingWeight', ratingWeight);
    recencyDecay = _jd(j, 'recencyDecay', recencyDecay);
    seeds = _ji(j, 'seeds', seeds);
    minVotes = _ji(j, 'minVotes', minVotes);
    originCountry = _js(j, 'originCountry', originCountry);
    showMovies = _jb(j, 'showMovies', showMovies);
    showShows = _jb(j, 'showShows', showShows);
    rowTrending = _jb(j, 'rowTrending', rowTrending);
    rowSimilar = _jb(j, 'rowSimilar', rowSimilar);
    rowBecause = _jb(j, 'rowBecause', rowBecause);
    rowMood = _jb(j, 'rowMood', rowMood);
    rowTop10 = _jb(j, 'rowTop10', rowTop10);
    rowNewHindi = _jb(j, 'rowNewHindi', rowNewHindi);
    rowGems = _jb(j, 'rowGems', rowGems);
    rowAnimeNew = _jb(j, 'rowAnimeNew', rowAnimeNew);
    rowAnimeAiring = _jb(j, 'rowAnimeAiring', rowAnimeAiring);
    rowAnimeForYou = _jb(j, 'rowAnimeForYou', rowAnimeForYou);
    rowWatchlist = _jb(j, 'rowWatchlist', rowWatchlist);
    useJellyfinHistory = _jb(j, 'useJellyfinHistory', useJellyfinHistory);
    boostLangs = _js(j, 'boostLangs', boostLangs);
    excludeLangs = _js(j, 'excludeLangs', excludeLangs);
    trendingLangs = _js(j, 'trendingLangs', trendingLangs);
    boostGenres = _js(j, 'boostGenres', boostGenres);
    excludeGenres = _js(j, 'excludeGenres', excludeGenres);
    genreBoost = _jd(j, 'genreBoost', genreBoost);
    popularityWeight = _jd(j, 'popularityWeight', popularityWeight);
    minRating = _jd(j, 'minRating', minRating);
    oldestYear = _ji(j, 'oldestYear', oldestYear);
    rowLimit = _ji(j, 'rowLimit', rowLimit);
    minSeedsAgree = _ji(j, 'minSeedsAgree', minSeedsAgree);
    perSeedCap = _ji(j, 'perSeedCap', perSeedCap);
    recSource = _ji(j, 'recSource', recSource);
    seedOrder = _ji(j, 'seedOrder', seedOrder);
    trendingSort = _ji(j, 'trendingSort', trendingSort);
    trendingWithinYears = _ji(j, 'trendingWithinYears', trendingWithinYears);
    shuffle = _jb(j, 'shuffle', shuffle);
    if (syncSecrets) {
      tmdbKey = _js(j, 'tmdbKey', tmdbKey);
      subdlKey = _js(j, 'subdlKey', subdlKey);
      traktClientId = _js(j, 'traktClientId', traktClientId);
      traktClientSecret = _js(j, 'traktClientSecret', traktClientSecret);
      traktAccess = _js(j, 'traktAccess', traktAccess);
      traktRefresh = _js(j, 'traktRefresh', traktRefresh);
      traktExpiresAt = _ji(j, 'traktExpiresAt', traktExpiresAt);
      simklClientId = _js(j, 'simklClientId', simklClientId);
      simklAccess = _js(j, 'simklAccess', simklAccess);
      simklRefresh = _js(j, 'simklRefresh', simklRefresh);
      simklExpiresAt = _ji(j, 'simklExpiresAt', simklExpiresAt);
      mlToken = _js(j, 'mlToken', mlToken);
      seerrApiKey = _js(j, 'seerrApiKey', seerrApiKey);
      radarrKey = _js(j, 'radarrKey', radarrKey);
      sonarrKey = _js(j, 'sonarrKey', sonarrKey);
    }
  }

  /// Seerr is reached straight from the app, with no Moonbase in between.
  bool get seerrDirect =>
      (seerrUrl.trim().isNotEmpty || seerrFunnel.trim().isNotEmpty) &&
      seerrApiKey.trim().isNotEmpty;

  /// The Seerr address that last answered, or the first one set.
  String get seerrBase =>
      BunoNet.cached('seerr') ?? trimUrl(seerrUrl);

  static String trimUrl(String u) => u.trim().replaceFirst(RegExp(r'/+$'), '');

  List<String> get seerrCandidates =>
      _urls([seerrUrl, seerrFunnel]);
  List<String> get jellyfinCandidates =>
      _urls([jellyfinVpn, jellyfinFunnel]);
  List<String> get radarrCandidates => _urls([radarrUrl, radarrFunnel]);
  List<String> get sonarrCandidates => _urls([sonarrUrl, sonarrFunnel]);

  bool get radarrDirect => radarrUrl.trim().isNotEmpty && radarrKey.trim().isNotEmpty;
  bool get sonarrDirect => sonarrUrl.trim().isNotEmpty && sonarrKey.trim().isNotEmpty;
  bool get arrDirect => radarrDirect || sonarrDirect;

  static List<String> _urls(List<String> raw) => [
        for (final u in raw)
          if (u.trim().isNotEmpty) trimUrl(u),
      ];

  bool get hasTmdb => tmdbKey.isNotEmpty;
  bool get traktSignedIn => traktAccess.isNotEmpty;
  bool get simklSignedIn => simklAccess.isNotEmpty && simklClientId.isNotEmpty;

  /// Called after a manual sign-in. Keeps the credentials so the next launch
  /// can sign in without asking, which is what Automatic sign-in does, but
  /// without having to fill it in by hand first. An already saved different
  /// account is left alone.
  Future<void> rememberLogin({
    required String address,
    required String username,
    required String password,
  }) async {
    try {
      if (username.trim().isEmpty || password.isEmpty) return;
      await load();
      if (autoUser.isNotEmpty && autoUser != username.trim()) return;
      autoUser = username.trim();
      autoPass = password;
      if (jellyfinVpn.isEmpty && jellyfinFunnel.isEmpty) {
        jellyfinFunnel = trimUrl(address);
      }
      await save();
    } catch (e) {
      debugPrint('[BunoConfig] could not remember login: $e');
    }
  }

  Future<void> load() async {
    if (_loaded) return;
    final sp = await SharedPreferences.getInstance();
    // The keychain can be empty or unreachable when the app runs inside
    // LiveContainer, which lost the saved password and the Trakt token on
    // every launch. Each secret is also kept in the app's own preferences and
    // read from there when the keychain has nothing.
    Future<String> s(String k) async {
      String? v;
      try {
        v = await _secure.read(key: '$_p$k');
      } catch (e) {
        debugPrint('[BunoConfig] keychain read failed for $k: $e');
      }
      if (v != null && v.isNotEmpty) return v;
      return sp.getString('${_p}sec.$k') ?? '';
    }

    tmdbKey = await s('tmdbKey');
    subdlKey = await s('subdlKey');
    traktClientId = await s('traktClientId');
    traktClientSecret = await s('traktClientSecret');
    autoUser = await s('autoUser');
    autoPass = await s('autoPass');
    traktAccess = await s('traktAccess');
    simklClientId = await s('simklClientId');
    simklAccess = await s('simklAccess');
    simklRefresh = await s('simklRefresh');
    simklExpiresAt = int.tryParse(await s('simklExpiresAt')) ?? 0;
    mlToken = await s('mlToken');
    traktRefresh = await s('traktRefresh');
    traktExpiresAt = int.tryParse(await s('traktExpiresAt')) ?? 0;
    seerrUrl = sp.getString('${_p}seerrUrl') ?? '';
    seerrApiKey = await s('seerrApiKey');
    seerrUserId = sp.getString('${_p}seerrUserId') ?? '';
    jellyfinVpn = sp.getString('${_p}jellyfinVpn') ?? '';
    jellyfinFunnel = sp.getString('${_p}jellyfinFunnel') ?? '';
    seerrFunnel = sp.getString('${_p}seerrFunnel') ?? '';
    radarrUrl = sp.getString('${_p}radarrUrl') ?? '';
    radarrFunnel = sp.getString('${_p}radarrFunnel') ?? '';
    sonarrUrl = sp.getString('${_p}sonarrUrl') ?? '';
    sonarrFunnel = sp.getString('${_p}sonarrFunnel') ?? '';
    radarrKey = await s('radarrKey');
    sonarrKey = await s('sonarrKey');
    traktUser = sp.getString('${_p}traktUser') ?? '';
    mlUrl = sp.getString('${_p}mlUrl') ?? '';
    hindiBoost = sp.getDouble('${_p}hindiBoost') ?? hindiBoost;
    hindiShare = sp.getDouble('${_p}hindiShare') ?? hindiShare;
    ratingWeight = sp.getDouble('${_p}ratingWeight') ?? ratingWeight;
    recencyDecay = sp.getDouble('${_p}recencyDecay') ?? recencyDecay;
    seeds = sp.getInt('${_p}seeds') ?? seeds;
    minVotes = sp.getInt('${_p}minVotes') ?? minVotes;
    originCountry = sp.getString('${_p}originCountry') ?? originCountry;
    showMovies = sp.getBool('${_p}showMovies') ?? showMovies;
    showShows = sp.getBool('${_p}showShows') ?? showShows;
    rowTrending = sp.getBool('${_p}rowTrending') ?? rowTrending;
    rowSimilar = sp.getBool('${_p}rowSimilar') ?? rowSimilar;
    rowBecause = sp.getBool('${_p}rowBecause') ?? rowBecause;
    rowMood = sp.getBool('${_p}rowMood') ?? rowMood;
    rowTop10 = sp.getBool('${_p}rowTop10') ?? rowTop10;
    rowNewHindi = sp.getBool('${_p}rowNewHindi') ?? rowNewHindi;
    rowGems = sp.getBool('${_p}rowGems') ?? rowGems;
    rowAnimeNew = sp.getBool('${_p}rowAnimeNew') ?? rowAnimeNew;
    rowAnimeAiring = sp.getBool('${_p}rowAnimeAiring') ?? rowAnimeAiring;
    rowAnimeForYou = sp.getBool('${_p}rowAnimeForYou') ?? rowAnimeForYou;
    rowWatchlist = sp.getBool('${_p}rowWatchlist') ?? rowWatchlist;
    useJellyfinHistory =
        sp.getBool('${_p}useJellyfinHistory') ?? useJellyfinHistory;
    String? g(String k) => sp.getString('$_p$k');
    boostLangs = g('boostLangs') ?? boostLangs;
    excludeLangs = g('excludeLangs') ?? excludeLangs;
    trendingLangs = g('trendingLangs') ?? trendingLangs;
    boostGenres = g('boostGenres') ?? boostGenres;
    excludeGenres = g('excludeGenres') ?? excludeGenres;
    genreBoost = sp.getDouble('${_p}genreBoost') ?? genreBoost;
    popularityWeight = sp.getDouble('${_p}popularityWeight') ?? popularityWeight;
    minRating = sp.getDouble('${_p}minRating') ?? minRating;
    oldestYear = sp.getInt('${_p}oldestYear') ?? oldestYear;
    rowLimit = sp.getInt('${_p}rowLimit') ?? rowLimit;
    minSeedsAgree = sp.getInt('${_p}minSeedsAgree') ?? minSeedsAgree;
    perSeedCap = sp.getInt('${_p}perSeedCap') ?? perSeedCap;
    recSource = sp.getInt('${_p}recSource') ?? recSource;
    seedOrder = sp.getInt('${_p}seedOrder') ?? seedOrder;
    trendingSort = sp.getInt('${_p}trendingSort') ?? trendingSort;
    trendingWithinYears =
        sp.getInt('${_p}trendingWithinYears') ?? trendingWithinYears;
    shuffle = sp.getBool('${_p}shuffle') ?? shuffle;
    cfgStamp = sp.getInt('${_p}cfgStamp') ?? 0;
    syncSecrets = sp.getBool('${_p}syncSecrets') ?? true;
    _loaded = true;
  }

  /// Saves on this device. A save that came from the user bumps the settings
  /// stamp and is then copied to the Jellyfin profile; [fromSync] marks a save
  /// of values that were just read from there, which must not be copied back.
  Future<void> save({bool fromSync = false}) async {
    final sp = await SharedPreferences.getInstance();
    Future<void> w(String k, String v) async {
      if (v.isEmpty) {
        await sp.remove('${_p}sec.$k');
      } else {
        await sp.setString('${_p}sec.$k', v);
      }
      try {
        if (v.isEmpty) {
          await _secure.delete(key: '$_p$k');
        } else {
          await _secure.write(key: '$_p$k', value: v);
        }
      } catch (e) {
        debugPrint('[BunoConfig] keychain write failed for $k: $e');
      }
    }
    await w('tmdbKey', tmdbKey.trim());
    await w('subdlKey', subdlKey.trim());
    await w('traktClientId', traktClientId.trim());
    await w('traktClientSecret', traktClientSecret.trim());
    await w('autoUser', autoUser.trim());
    await w('autoPass', autoPass);
    await w('traktAccess', traktAccess);
    await w('simklClientId', simklClientId.trim());
    await w('simklAccess', simklAccess);
    await w('simklRefresh', simklRefresh);
    await w('simklExpiresAt', simklExpiresAt == 0 ? '' : '$simklExpiresAt');
    await w('mlToken', mlToken.trim());
    await w('traktRefresh', traktRefresh);
    await w('traktExpiresAt', traktExpiresAt == 0 ? '' : '$traktExpiresAt');
    await sp.setString('${_p}traktUser', traktUser);
    await sp.setString('${_p}mlUrl', mlUrl.trim());
    await sp.setString('${_p}seerrUrl', seerrUrl.trim());
    await w('seerrApiKey', seerrApiKey.trim());
    await sp.setString('${_p}seerrUserId', seerrUserId.trim());
    await sp.setString('${_p}jellyfinVpn', jellyfinVpn.trim());
    await sp.setString('${_p}jellyfinFunnel', jellyfinFunnel.trim());
    await sp.setString('${_p}seerrFunnel', seerrFunnel.trim());
    await sp.setString('${_p}radarrUrl', radarrUrl.trim());
    await sp.setString('${_p}radarrFunnel', radarrFunnel.trim());
    await sp.setString('${_p}sonarrUrl', sonarrUrl.trim());
    await sp.setString('${_p}sonarrFunnel', sonarrFunnel.trim());
    await w('radarrKey', radarrKey.trim());
    await w('sonarrKey', sonarrKey.trim());
    await sp.setDouble('${_p}hindiBoost', hindiBoost);
    await sp.setDouble('${_p}hindiShare', hindiShare);
    await sp.setDouble('${_p}ratingWeight', ratingWeight);
    await sp.setDouble('${_p}recencyDecay', recencyDecay);
    await sp.setInt('${_p}seeds', seeds);
    await sp.setInt('${_p}minVotes', minVotes);
    await sp.setString('${_p}originCountry', originCountry.trim().toUpperCase());
    await sp.setBool('${_p}showMovies', showMovies);
    await sp.setBool('${_p}showShows', showShows);
    await sp.setBool('${_p}rowTrending', rowTrending);
    await sp.setBool('${_p}rowSimilar', rowSimilar);
    await sp.setBool('${_p}rowBecause', rowBecause);
    await sp.setBool('${_p}rowMood', rowMood);
    await sp.setBool('${_p}rowTop10', rowTop10);
    await sp.setBool('${_p}rowNewHindi', rowNewHindi);
    await sp.setBool('${_p}rowGems', rowGems);
    await sp.setBool('${_p}rowAnimeNew', rowAnimeNew);
    await sp.setBool('${_p}rowAnimeAiring', rowAnimeAiring);
    await sp.setBool('${_p}rowAnimeForYou', rowAnimeForYou);
    await sp.setBool('${_p}rowWatchlist', rowWatchlist);
    await sp.setBool('${_p}useJellyfinHistory', useJellyfinHistory);
    await sp.setString('${_p}boostLangs', boostLangs);
    await sp.setString('${_p}excludeLangs', excludeLangs);
    await sp.setString('${_p}trendingLangs', trendingLangs);
    await sp.setString('${_p}boostGenres', boostGenres);
    await sp.setString('${_p}excludeGenres', excludeGenres);
    await sp.setDouble('${_p}genreBoost', genreBoost);
    await sp.setDouble('${_p}popularityWeight', popularityWeight);
    await sp.setDouble('${_p}minRating', minRating);
    await sp.setInt('${_p}oldestYear', oldestYear);
    await sp.setInt('${_p}rowLimit', rowLimit);
    await sp.setInt('${_p}minSeedsAgree', minSeedsAgree);
    await sp.setInt('${_p}perSeedCap', perSeedCap);
    await sp.setInt('${_p}recSource', recSource);
    await sp.setInt('${_p}seedOrder', seedOrder);
    await sp.setInt('${_p}trendingSort', trendingSort);
    await sp.setInt('${_p}trendingWithinYears', trendingWithinYears);
    await sp.setBool('${_p}shuffle', shuffle);
    await sp.setBool('${_p}syncSecrets', syncSecrets);
    if (!fromSync) cfgStamp = DateTime.now().millisecondsSinceEpoch;
    await sp.setInt('${_p}cfgStamp', cfgStamp);
    if (!fromSync) onLocalChange?.call();
  }

  static Set<String> csv(String v) => {
        for (final x in v.split(RegExp(r'[,\s]+')))
          if (x.trim().isNotEmpty) x.trim().toLowerCase()
      };

  // ---- Trakt private sign-in (device code flow) ----

  static final _dio = Dio(BaseOptions(
    baseUrl: 'https://api.trakt.tv',
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 15),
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
            if (traktClientSecret.trim().isNotEmpty)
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

  // ---- Simkl sign-in (PIN flow) ----

  static final simklDio = Dio(BaseOptions(
    baseUrl: 'https://api.simkl.com',
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 30),
    validateStatus: (_) => true,
    headers: {'Content-Type': 'application/json', 'User-Agent': 'BunoFlix/1.0'},
  ));

  Map<String, dynamic> simklQuery() => {
        'client_id': simklClientId.trim(),
        'app-name': 'bunoflix',
        'app-version': '1.0',
      };

  Map<String, String> simklHeaders() => {
        'simkl-api-key': simklClientId.trim(),
        if (simklAccess.isNotEmpty) 'Authorization': 'Bearer $simklAccess',
      };

  static Options get _form => Options(
        contentType: Headers.formUrlEncodedContentType,
        validateStatus: (_) => true,
      );

  /// Starts sign-in with Simkl's OAuth 2.0 device flow. Returns the code to
  /// show and the page to open.
  Future<Map<String, dynamic>> simklStartPin() async {
    final r = await simklDio.post('/oauth2/device',
        data: {'client_id': simklClientId.trim(), 'scope': 'media:read'},
        options: _form);
    if (r.statusCode != 200 || r.data is! Map || r.data['user_code'] == null) {
      throw Exception(
          'Simkl said ${r.statusCode}: ${r.data is Map ? (r.data['message'] ?? r.data['error']) : r.data}');
    }
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// Polls until the user approves, the code expires or [cancelled] is true.
  Future<bool> simklPollPin(
    Map<String, dynamic> start,
    bool Function() cancelled,
  ) async {
    var interval = (start['interval'] as num?)?.toInt() ?? 5;
    final deadline = DateTime.now()
        .add(Duration(seconds: (start['expires_in'] as num?)?.toInt() ?? 900));
    while (DateTime.now().isBefore(deadline) && !cancelled()) {
      await Future<void>.delayed(Duration(seconds: interval));
      final r = await simklDio.post('/oauth2/token',
          data: {
            'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
            'client_id': simklClientId.trim(),
            'device_code': start['device_code'],
          },
          options: _form);
      if (r.statusCode == 200 &&
          r.data is Map &&
          (r.data['access_token'] ?? '').toString().isNotEmpty) {
        _storeSimkl(Map<String, dynamic>.from(r.data as Map));
        await save();
        return true;
      }
      final err = r.data is Map ? '${r.data['error']}' : '';
      if (err == 'slow_down') interval += 5;
      if (err == 'expired_token' || r.statusCode == 401) return false;
    }
    return false;
  }

  void _storeSimkl(Map<String, dynamic> t) {
    simklAccess = '${t['access_token']}';
    if ((t['refresh_token'] ?? '').toString().isNotEmpty) {
      simklRefresh = '${t['refresh_token']}';
    }
    simklExpiresAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 +
        ((t['expires_in'] as num?)?.toInt() ?? 604800);
  }

  /// The access token lasts seven days, so renew it before it lapses.
  Future<void> simklEnsureFresh() async {
    if (!simklSignedIn || simklRefresh.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (simklExpiresAt - now > 3600) return;
    final r = await simklDio.post('/oauth2/token',
        data: {
          'grant_type': 'refresh_token',
          'client_id': simklClientId.trim(),
          'refresh_token': simklRefresh,
        },
        options: _form);
    if (r.statusCode == 200 && r.data is Map) {
      _storeSimkl(Map<String, dynamic>.from(r.data as Map));
      await save();
    }
  }

  Future<void> simklSignOut() async {
    simklAccess = '';
    simklRefresh = '';
    simklExpiresAt = 0;
    await save();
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
          if (traktClientSecret.trim().isNotEmpty)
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

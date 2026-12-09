import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:server_core/server_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/models/aggregated_item.dart';

/// What BunoFlix has learned from how you use it: titles you opened, titles
/// you said you are not interested in, and how often each one was shown.
///
/// It is kept on this device and also saved to your Jellyfin user (as a
/// display-preferences entry), so a fresh install or another LiveContainer
/// copy picks it up again after signing in.
class BunoTaste {
  BunoTaste._();
  static final BunoTaste i = BunoTaste._();

  static const _prefKey = 'buno.taste.v1';
  static const _langKey = 'buno.taste.langs.v1';
  static const _dpId = 'bunoflix-taste';
  static const _dpClient = 'bunoflix';
  static const _maxEntries = 500;

  /// 'tv:123' or 'movie:456' to the time (ms since epoch) it last happened.
  final Map<String, int> opened = {};
  final Map<String, int> dismissed = {};

  /// How many times a title was put in front of you in a BunoFlix row.
  final Map<String, int> shown = {};

  /// Original language of titles, looked up from TMDb once and kept.
  final Map<String, String> langs = {};

  bool _loaded = false;
  Future<void>? _loading;
  DateTime? _lastPull;
  Timer? _pushTimer;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    if (_loaded) return;
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_prefKey);
      if (raw != null && raw.isNotEmpty) {
        _merge(jsonDecode(raw) as Map<String, dynamic>);
      }
      final l = sp.getString(_langKey);
      if (l != null && l.isNotEmpty) {
        (jsonDecode(l) as Map<String, dynamic>)
            .forEach((k, v) => langs[k] = '$v');
      }
    } catch (e) {
      debugPrint('[BunoTaste] load failed: $e');
    }
    _loaded = true;
    unawaited(syncFromServer());
  }

  /// 'tv:123' for an item with a TMDb id, null for anything else.
  static String? keyFor(AggregatedItem item) {
    final type = (item.rawData['Type'] as String? ?? '').toLowerCase();
    final kind = type == 'series'
        ? 'tv'
        : type == 'movie'
            ? 'movie'
            : null;
    if (kind == null) return null;
    final ids = item.rawData['ProviderIds'];
    final tmdb = ids is Map ? (ids['Tmdb'] ?? ids['tmdb'])?.toString() : null;
    if (tmdb == null || tmdb.isEmpty) return null;
    return '$kind:$tmdb';
  }

  void recordOpen(AggregatedItem item) {
    final k = keyFor(item);
    if (k == null) return;
    opened[k] = DateTime.now().millisecondsSinceEpoch;
    _changed();
  }

  void recordDismiss(AggregatedItem item) {
    final k = keyFor(item);
    if (k == null) return;
    dismissed[k] = DateTime.now().millisecondsSinceEpoch;
    _changed();
  }

  void undoDismiss(String key) {
    if (dismissed.remove(key) != null) _changed();
  }

  void recordShown(Iterable<String> keys) {
    var any = false;
    for (final k in keys) {
      shown[k] = (shown[k] ?? 0) + 1;
      any = true;
    }
    if (any) _changed();
  }

  /// Most recently opened titles first.
  List<String> recentlyOpened(int n) {
    final e = opened.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return [for (final x in e.take(n)) x.key];
  }

  /// A small push down for titles shown several times that were never opened.
  double ignoredPenalty(String key) {
    if (opened.containsKey(key)) return 0;
    final n = shown[key] ?? 0;
    if (n < 3) return 0;
    return -0.12 * (n - 2).clamp(1, 5);
  }

  String get summary =>
      'Taste log: ${opened.length} opened, ${dismissed.length} not interested, ${shown.length} shown.';

  Map<String, dynamic> _toJson() => {
        'v': 1,
        'opened': opened,
        'dismissed': dismissed,
        'shown': shown,
      };

  /// Folds [j] into this log. Returns whether anything here changed.
  bool _merge(Map<String, dynamic> j) {
    var changed = false;
    void fold(String field, Map<String, int> into) {
      final from = j[field];
      if (from is! Map) return;
      from.forEach((k, v) {
        final n = v is num ? v.toInt() : int.tryParse('$v');
        if (n == null) return;
        final have = into[k];
        if (have == null || n > have) {
          into[k] = n;
          changed = true;
        }
      });
    }

    fold('opened', opened);
    fold('dismissed', dismissed);
    fold('shown', shown);
    _trim(opened);
    _trim(dismissed);
    _trim(shown);
    return changed;
  }

  void _trim(Map<String, int> m) {
    if (m.length <= _maxEntries) return;
    final keep = m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    m
      ..clear()
      ..addEntries(keep.take(_maxEntries));
  }

  void _changed() {
    unawaited(_saveLocal());
    _pushTimer?.cancel();
    _pushTimer = Timer(const Duration(seconds: 20), () => unawaited(_push()));
  }

  Future<void> _saveLocal() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_prefKey, jsonEncode(_toJson()));
    } catch (_) {}
  }

  Future<void> saveLangs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_langKey, jsonEncode(langs));
    } catch (_) {}
  }

  MediaServerClient? get _client => GetIt.instance.isRegistered<MediaServerClient>()
      ? GetIt.instance<MediaServerClient>()
      : null;

  /// Reads the copy saved on the server and merges it in.
  Future<void> syncFromServer({bool force = false}) async {
    final client = _client;
    if (client == null) return;
    final last = _lastPull;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 10)) {
      return;
    }
    _lastPull = DateTime.now();
    try {
      final dp = await client.displayPreferencesApi
          .getDisplayPreferences(_dpId, client: _dpClient)
          .timeout(const Duration(seconds: 10));
      final raw = dp.customPrefs['taste'];
      if (raw != null && raw.isNotEmpty) {
        if (_merge(jsonDecode(raw) as Map<String, dynamic>)) {
          await _saveLocal();
        }
      }
    } catch (e) {
      debugPrint('[BunoTaste] pull failed: $e');
    }
  }

  Future<void> _push({bool mergeFirst = true}) async {
    final client = _client;
    if (client == null) return;
    try {
      // Merge first, so a copy saved from another device is not overwritten.
      if (mergeFirst) await syncFromServer(force: true);
      final dp = await client.displayPreferencesApi
          .getDisplayPreferences(_dpId, client: _dpClient)
          .timeout(const Duration(seconds: 10));
      await client.displayPreferencesApi
          .saveDisplayPreferences(
            _dpId,
            DisplayPreferences(
              id: dp.id,
              sortBy: dp.sortBy,
              sortOrder: dp.sortOrder,
              viewType: dp.viewType,
              customPrefs: {...dp.customPrefs, 'taste': jsonEncode(_toJson())},
            ),
            client: _dpClient,
          )
          .timeout(const Duration(seconds: 10));
    } catch (e) {
      debugPrint('[BunoTaste] push failed: $e');
    }
  }

  /// Forgets everything learned, here and on the server.
  Future<void> clear() async {
    opened.clear();
    dismissed.clear();
    shown.clear();
    await _saveLocal();
    await _push(mergeFirst: false);
  }
}

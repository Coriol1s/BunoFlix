import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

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
  static const _metaKey = 'buno.taste.meta.v1';
  static const _dpId = 'bunoflix-taste';
  static const _dpClient = 'bunoflix';
  static const _maxEntries = 500;

  /// 'tv:123' or 'movie:456' to the time (ms since epoch) it last happened.
  final Map<String, int> opened = {};
  final Map<String, int> dismissed = {};

  /// How many times a title was put in front of you in a BunoFlix row.
  final Map<String, int> shown = {};

  /// Titles from your watch history the model was taught from at the start:
  /// finished or rated high (ipos), dropped or rated low (ineg).
  final Map<String, int> ipos = {};
  final Map<String, int> ineg = {};

  /// Original language of titles, looked up from TMDb once and kept.
  final Map<String, String> langs = {};

  /// Title of each key, so a row can say "Because you watched X".
  final Map<String, String> titles = {};

  /// Simkl anime id ('simkl:123') to the TMDb key it matched ('tv:456'), kept
  /// so each title is looked up only once.
  final Map<String, String> xmap = {};

  /// Keys known to be anime (animation originally in Japanese).
  final Set<String> anime = {};

  /// The seeds the last "Similar" run used, newest first, for the
  /// "Because you watched" rows.
  List<String> seedKeys = [];

  // --- The learned ranking model -------------------------------------------
  // A small online logistic regression. Each title shown is described by a few
  // tokens (language, genres, decade, rating band ...). Opening a title nudges
  // the weights of its tokens up, "Not interested" nudges them down hard, and a
  // title shown again and again without being opened nudges them down gently.
  // The weights are saved with the taste log, so they sync like it does.
  final Map<String, double> w = {};
  int wn = 0;
  final Map<String, String> feats = {};
  final Set<String> learned = {};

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
      final meta = sp.getString(_metaKey);
      if (meta != null && meta.isNotEmpty) {
        final m = jsonDecode(meta) as Map<String, dynamic>;
        (m['titles'] as Map? ?? const {}).forEach((k, v) => titles['$k'] = '$v');
        anime.addAll([for (final a in m['anime'] as List? ?? const []) '$a']);
        (m['xmap'] as Map? ?? const {}).forEach((k, v) => xmap['$k'] = '$v');
        seedKeys = [for (final a in m['seeds'] as List? ?? const []) '$a'];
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
    if (learned.add('+$k')) _learn(k, 1, 1.0);
    _changed();
  }

  void recordDismiss(AggregatedItem item) {
    final k = keyFor(item);
    if (k == null) return;
    dismissed[k] = DateTime.now().millisecondsSinceEpoch;
    if (learned.add('-$k')) _learn(k, 0, 2.0);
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

  double _z(Iterable<String> tokens) {
    var z = w['_b'] ?? 0;
    for (final t in tokens) {
      z += w[t] ?? 0;
    }
    return z;
  }

  /// Remembers what [key] looked like when it was shown, so a later open or
  /// dismissal can teach the model about it.
  void observe(String key, List<String> tokens) {
    feats[key] = tokens.join(' ');
    while (feats.length > 1200) {
      feats.remove(feats.keys.first);
    }
  }

  /// Teaches the model from a title in your history, once per title, so it has
  /// real examples before you have tapped anything in the rows.
  bool seedLearn(String key, List<String> tokens, bool positive) {
    if (opened.containsKey(key) || dismissed.containsKey(key)) return false;
    if (!learned.add(positive ? 'i+$key' : 'i-$key')) return false;
    observe(key, tokens);
    (positive ? ipos : ineg)[key] = DateTime.now().millisecondsSinceEpoch;
    _learn(key, positive ? 1 : 0, positive ? 0.6 : 1.0);
    _changed();
    return true;
  }

  /// How much the model likes a title with [tokens], about -0.7 to +0.7. It
  /// stays at zero until it has seen a few signals and grows with more.
  double modelBoost(List<String> tokens) {
    if (wn < 5) return 0;
    final p = 1 / (1 + math.exp(-_z(tokens)));
    final conf = math.min(1.0, wn / 40);
    return (p - 0.5) * 1.4 * conf;
  }

  void _learn(String key, double y, double rate) {
    final s = feats[key];
    if (s == null || s.isEmpty) return;
    final tokens = s.split(' ');
    final p = 1 / (1 + math.exp(-_z(tokens)));
    final g = (y - p) * rate * 0.3;
    w['_b'] = (w['_b'] ?? 0) + g * 0.3;
    for (final t in tokens) {
      final cur = w[t] ?? 0;
      w[t] = math.max(-3.0, math.min(3.0, cur + g - 0.002 * cur));
    }
    wn++;
    if (w.length > 900) {
      final keep = w.entries.toList()
        ..sort((a, b) => b.value.abs().compareTo(a.value.abs()));
      final kept = Map<String, double>.fromEntries(keep.take(700));
      w
        ..clear()
        ..addAll(kept);
    }
    while (learned.length > 1500) {
      learned.remove(learned.first);
    }
  }

  /// Titles shown three times or more and never opened count as a mild no.
  void maintain() {
    var any = false;
    shown.forEach((k, n) {
      if (n >= 3 &&
          !opened.containsKey(k) &&
          !dismissed.containsKey(k) &&
          feats.containsKey(k) &&
          learned.add('n$k')) {
        _learn(k, 0, 0.4);
        any = true;
      }
    });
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
      'Taste log: ${opened.length} opened, ${dismissed.length} not interested, ${shown.length} shown, ${ipos.length} liked and ${ineg.length} disliked from history. Model: $wn lessons learned.';

  Map<String, dynamic> _toJson() => {
        'v': 1,
        'opened': opened,
        'dismissed': dismissed,
        'shown': shown,
        'ipos': ipos,
        'ineg': ineg,
        'w': w,
        'wn': wn,
        'feats': feats,
        'learned': learned.toList(),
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

    // The lessons from every device are pooled, and the model is rebuilt from
    // the pooled lessons, so a lesson learned on one device is never lost when
    // another device's copy is read, and devices with the same lessons end up
    // with the same model.
    final lessonsBefore = learned.length;
    if (j['feats'] is Map) {
      (j['feats'] as Map).forEach((k, v) => feats.putIfAbsent('$k', () => '$v'));
    }
    if (j['learned'] is List) {
      learned.addAll([for (final x in j['learned'] as List) '$x']);
    }
    if (learned.length != lessonsBefore) {
      _replay();
      changed = true;
    } else {
      // A copy from an older version has weights but no lesson list: keep the
      // one that learned more.
      final rwn = j['wn'];
      if (rwn is num && rwn.toInt() > wn && j['w'] is Map) {
        w.clear();
        (j['w'] as Map).forEach((k, v) {
          if (v is num) w['$k'] = v.toDouble();
        });
        wn = rwn.toInt();
        changed = true;
      }
    }
    fold('opened', opened);
    fold('dismissed', dismissed);
    fold('shown', shown);
    fold('ipos', ipos);
    fold('ineg', ineg);
    _trim(opened);
    _trim(dismissed);
    _trim(shown);
    _trim(ipos);
    _trim(ineg);
    return changed;
  }

  /// Rebuilds the model from every lesson, always in the same order, so two
  /// devices holding the same lessons hold the same weights.
  void _replay() {
    w.clear();
    wn = 0;
    final entries = learned.toList()..sort();
    for (final e in entries) {
      final double y;
      final double rate;
      final String key;
      if (e.startsWith('i+')) {
        y = 1;
        rate = 0.6;
        key = e.substring(2);
      } else if (e.startsWith('i-')) {
        y = 0;
        rate = 1.0;
        key = e.substring(2);
      } else if (e.startsWith('+')) {
        y = 1;
        rate = 1.0;
        key = e.substring(1);
      } else if (e.startsWith('-')) {
        y = 0;
        rate = 2.0;
        key = e.substring(1);
      } else if (e.startsWith('n')) {
        y = 0;
        rate = 0.4;
        key = e.substring(1);
      } else {
        continue;
      }
      _learn(key, y, rate);
    }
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
      await sp.setString(
          _metaKey,
          jsonEncode({
            'titles': titles,
            'anime': anime.toList(),
            'seeds': seedKeys,
            'xmap': xmap,
          }));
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

  /// Saves now and reads it back; returns a short human-readable result.
  Future<String> syncNow() async {
    if (_client == null) return 'Not signed in to Jellyfin in the app.';
    final err = await _push(mergeFirst: false);
    if (err != null) return 'Save failed: $err';
    try {
      final dp = await _client!.displayPreferencesApi
          .getDisplayPreferences(_dpId, client: _dpClient)
          .timeout(const Duration(seconds: 10));
      final raw = dp.customPrefs['taste'];
      if (raw == null || raw.isEmpty) {
        return 'Saved without error, but Jellyfin returned nothing when read back.';
      }
      return 'Saved to Jellyfin (${raw.length} bytes). Opened ${opened.length}, dismissed ${dismissed.length}, shown ${shown.length}.';
    } catch (e) {
      return 'Saved, but reading back failed: $e';
    }
  }

  Future<String?> _push({bool mergeFirst = true}) async {
    final client = _client;
    if (client == null) return 'no client';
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
      return null;
    } catch (e) {
      debugPrint('[BunoTaste] push failed: $e');
      return '$e';
    }
  }

  /// Forgets everything learned, here and on the server.
  Future<void> clear() async {
    opened.clear();
    dismissed.clear();
    shown.clear();
    ipos.clear();
    ineg.clear();
    w.clear();
    wn = 0;
    feats.clear();
    learned.clear();
    await _saveLocal();
    await _push(mergeFirst: false);
  }
}

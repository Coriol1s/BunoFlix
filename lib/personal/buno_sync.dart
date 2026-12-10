import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:server_core/server_core.dart';

import 'buno_config.dart';

/// Keeps BunoFlix's settings the same on every device signed in to one
/// Jellyfin profile. The copy lives in that profile's display preferences, the
/// same place the learned taste is kept, so a profile behaves the same on the
/// iPhone, the iPad and anything else, and a different profile gets its own.
///
/// The newest copy wins. The Jellyfin password for automatic sign-in is never
/// part of it.
class BunoConfigSync {
  BunoConfigSync._();
  static final BunoConfigSync i = BunoConfigSync._();

  static const _dpId = 'bunoflix-config';
  static const _dpClient = 'bunoflix';
  static const _key = 'config';

  Timer? _timer;
  bool _installed = false;
  DateTime? _lastPull;

  /// Starts copying every local settings change to the profile.
  void install() {
    if (_installed) return;
    _installed = true;
    BunoConfig.i.onLocalChange = () {
      _timer?.cancel();
      _timer = Timer(const Duration(seconds: 5), () => unawaited(push()));
    };
  }

  MediaServerClient? get _client =>
      GetIt.instance.isRegistered<MediaServerClient>()
          ? GetIt.instance<MediaServerClient>()
          : null;

  static Map<String, dynamic>? _parse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final j = jsonDecode(raw);
      return j is Map<String, dynamic> ? j : null;
    } catch (_) {
      return null;
    }
  }

  static int _stampOf(Map<String, dynamic>? j) {
    final s = j?['stamp'];
    return s is num ? s.toInt() : 0;
  }

  bool get _localHasSettings {
    final c = BunoConfig.i;
    return c.tmdbKey.isNotEmpty ||
        c.jellyfinVpn.isNotEmpty ||
        c.jellyfinFunnel.isNotEmpty ||
        c.seerrUrl.isNotEmpty ||
        c.mlUrl.isNotEmpty;
  }

  /// Reads the saved copy. Newer than this device's: it is applied. Older:
  /// this device's copy is saved instead. Returns a short result for the UI.
  Future<String> pull({bool force = false}) async {
    install();
    final client = _client;
    if (client == null) return 'Not signed in to Jellyfin in the app.';
    final last = _lastPull;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 10)) {
      return 'Checked a moment ago.';
    }
    _lastPull = DateTime.now();
    try {
      await BunoConfig.i.load();
      final dp = await client.displayPreferencesApi
          .getDisplayPreferences(_dpId, client: _dpClient)
          .timeout(const Duration(seconds: 10));
      final remote = _parse(dp.customPrefs[_key]);
      final cfg = BunoConfig.i;
      if (remote == null) {
        if (!_localHasSettings) return 'Nothing saved yet.';
        if (cfg.cfgStamp == 0) {
          cfg.cfgStamp = DateTime.now().millisecondsSinceEpoch;
          await cfg.save(fromSync: true);
        }
        final err = await push();
        return err == null
            ? 'Settings saved to your profile.'
            : 'Save failed: $err';
      }
      final rs = _stampOf(remote);
      if (rs > cfg.cfgStamp) {
        cfg.applySyncJson(remote);
        cfg.cfgStamp = rs;
        await cfg.save(fromSync: true);
        return 'Settings updated from your other device.';
      }
      if (rs < cfg.cfgStamp) {
        final err = await push();
        return err == null
            ? 'Settings saved to your profile.'
            : 'Save failed: $err';
      }
      return 'Settings already match.';
    } catch (e) {
      debugPrint('[BunoConfigSync] pull failed: $e');
      return 'Could not sync: $e';
    }
  }

  /// Saves this device's settings to the profile, unless a newer copy from
  /// another device is already there, in which case that one is taken instead.
  /// Returns null on success, otherwise the reason it failed.
  Future<String?> push() async {
    final client = _client;
    if (client == null) return 'no client';
    try {
      await BunoConfig.i.load();
      final dp = await client.displayPreferencesApi
          .getDisplayPreferences(_dpId, client: _dpClient)
          .timeout(const Duration(seconds: 10));
      final cfg = BunoConfig.i;
      final remote = _parse(dp.customPrefs[_key]);
      if (remote != null && _stampOf(remote) > cfg.cfgStamp) {
        cfg.applySyncJson(remote);
        cfg.cfgStamp = _stampOf(remote);
        await cfg.save(fromSync: true);
        return null;
      }
      await client.displayPreferencesApi
          .saveDisplayPreferences(
            _dpId,
            DisplayPreferences(
              id: dp.id,
              sortBy: dp.sortBy,
              sortOrder: dp.sortOrder,
              viewType: dp.viewType,
              customPrefs: {
                ...dp.customPrefs,
                _key: jsonEncode(cfg.toSyncJson()),
              },
            ),
            client: _dpClient,
          )
          .timeout(const Duration(seconds: 10));
      return null;
    } catch (e) {
      debugPrint('[BunoConfigSync] push failed: $e');
      return '$e';
    }
  }
}

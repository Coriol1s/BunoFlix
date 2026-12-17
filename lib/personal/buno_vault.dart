import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// Keeps small secrets (the Jellyfin token, the automatic sign in login) in the
/// iOS keychain AND in a private file inside the app's own sandbox.
///
/// Sideloaded builds, and especially builds run through LiveContainer, are
/// re-signed, which can make keychain writes fail or lose their data between
/// launches. The sandbox file survives, so reads fall back to it.
class BunoVault {
  BunoVault._();
  static final BunoVault instance = BunoVault._();

  static const _keychain = FlutterSecureStorage();
  Map<String, String>? _cache;

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File('${dir.path}/buno_vault.json');
  }

  Future<Map<String, String>> _load() async {
    final cached = _cache;
    if (cached != null) return cached;
    try {
      final f = await _file();
      if (await f.exists()) {
        final raw = jsonDecode(await f.readAsString());
        if (raw is Map) {
          return _cache = raw.map((k, v) => MapEntry('$k', '$v'));
        }
      }
    } on Object catch (_) {}
    return _cache = <String, String>{};
  }

  Future<void> _flush() async {
    try {
      final f = await _file();
      await f.writeAsString(jsonEncode(_cache ?? const {}), flush: true);
    } on Object catch (_) {}
  }

  Future<String?> read(String key) async {
    String? v;
    try {
      v = await _keychain.read(key: key);
    } on Object catch (_) {}
    if (v != null && v.isNotEmpty) return v;
    return (await _load())[key];
  }

  Future<void> write(String key, String value) async {
    final m = await _load();
    m[key] = value;
    await _flush();
    try {
      await _keychain.write(key: key, value: value);
    } on Object catch (_) {}
  }

  Future<void> delete(String key) async {
    final m = await _load();
    m.remove(key);
    await _flush();
    try {
      await _keychain.delete(key: key);
    } on Object catch (_) {}
  }

  Future<void> clear() async {
    (await _load()).clear();
    await _flush();
    try {
      await _keychain.deleteAll();
    } on Object catch (_) {}
  }
}

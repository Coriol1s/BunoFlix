import '../../personal/buno_vault.dart';

import 'credential_store_base.dart';

/// Every call answers rather than throwing. A platform with no plugin
/// registered raises MissingPluginException, which is not a PlatformException,
/// and letting that escape takes sign in down with it even though the token
/// the session needs is already in hand. Losing the stored copy costs a sign
/// in on the next launch and nothing more.
class CredentialStoreImpl implements CredentialStore {
  bool _unavailable = false;

  @override
  bool get secureStorageUnavailable => _unavailable;

  @override
  bool consumeSecureStorageUnavailable() {
    final v = _unavailable;
    _unavailable = false;
    return v;
  }

  void _markUnavailable() => _unavailable = true;

  @override
  Future<void> saveToken(String serverId, String token) async {
    try {
      await BunoVault.instance.write(
        '${CredentialStore.tokenKeyPrefix}$serverId',
        token,
      );
    } on Exception catch (_) {
      _markUnavailable();
    }
  }

  @override
  Future<String?> getToken(String serverId) async {
    try {
      return await BunoVault.instance.read(
        '${CredentialStore.tokenKeyPrefix}$serverId',
      );
    } on Exception catch (_) {
      _markUnavailable();
      return null;
    }
  }

  @override
  Future<void> deleteToken(String serverId) async {
    try {
      await BunoVault.instance.delete(
        '${CredentialStore.tokenKeyPrefix}$serverId',
      );
    } on Exception catch (_) {
      _markUnavailable();
    }
  }

  @override
  Future<void> clear() async {
    try {
      await BunoVault.instance.clear();
    } on Exception catch (_) {
      _markUnavailable();
    }
  }
}

CredentialStore createCredentialStore() => CredentialStoreImpl();

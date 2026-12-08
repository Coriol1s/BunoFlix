import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:server_core/server_core.dart';

import '../auth/models/login_state.dart';
import '../auth/repositories/auth_repository.dart';
import '../data/services/media_server_client_factory.dart';
import '../auth/repositories/server_repository.dart';
import '../auth/repositories/session_repository.dart';
import 'buno_config.dart';
import 'buno_net.dart';

/// Signs in with the username and password saved in BunoFlix settings, so a
/// fresh install (or a wiped container) doesn't stop at the sign-in screen.
class BunoAutoLogin {
  BunoAutoLogin._();

  static Future<bool> run() async {
    try {
      final c = BunoConfig.i;
      await c.load();
      if (c.autoUser.isEmpty) return false;
      final candidates = c.jellyfinCandidates;
      if (candidates.isEmpty) return false;
      final address = (await BunoNet.jellyfin()) ?? candidates.first;

      final serverRepo = GetIt.instance<ServerRepository>();
      final stored = await serverRepo.addServer(address);
      if (stored == null) return false;
      final server = await serverRepo.withCheckedType(stored);
      final client = GetIt.instance<MediaServerClientFactory>().getClient(
        serverId: server.id,
        serverType: server.serverType,
        baseUrl: server.address,
      );
      final result = await GetIt.instance<AuthRepository>().authenticate(
        client: client,
        serverId: server.id,
        username: c.autoUser,
        password: c.autoPass,
      );
      if (result is! Authenticated) return false;
      return GetIt.instance<SessionRepository>().switchCurrentSession(
        serverId: result.serverId,
        userId: result.userId,
        username: c.autoUser,
        password: c.autoPass,
      );
    } catch (e) {
      debugPrint('[BunoAutoLogin] failed: $e');
      return false;
    }
  }
}

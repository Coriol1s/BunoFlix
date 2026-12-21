import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';

import '../auth/repositories/user_repository.dart';
import '../preference/user_preferences.dart';
import '../syncplay/syncplay_manager.dart';
import '../ui/navigation/destinations.dart';
import 'nav_launch.dart';
import 'nav_ui.dart';

/// Watch parties from inside the player, on Jellyfin's SyncPlay: start one
/// with what's playing, invite people, join one that's open on the server,
/// see who's watching, and leave. Everyone in a party plays, pauses and seeks
/// together, in BunoFlix or any Jellyfin app with SyncPlay.
class NavParty {
  const NavParty._();

  static SyncPlayManager? get _manager =>
      GetIt.instance.isRegistered<SyncPlayManager>() ? GetIt.instance<SyncPlayManager>() : null;

  static bool get available => _manager != null;

  static String inviteLink(String groupId) =>
      'moonfin://party?code=${Uri.encodeQueryComponent(groupId)}';

  static Future<void> open(BuildContext context, {String? title}) async {
    final manager = _manager;
    if (manager == null) return;
    HapticFeedback.selectionClick();
    if (manager.syncPlayEnabled && !manager.state.enabled) unawaited(manager.fetchGroups());
    await showGeneralDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: true,
      barrierLabel: 'Close watch party',
      barrierColor: const Color(0x55000000),
      transitionDuration: const Duration(milliseconds: 200),
      transitionBuilder: (_, anim, _, child) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0)
              .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
          child: child,
        ),
      ),
      pageBuilder: (dialogContext, _, _) => Center(
        child: _PartyPanel(manager: manager, title: title),
      ),
    );
  }
}

class _PartyPanel extends StatefulWidget {
  final SyncPlayManager manager;
  final String? title;
  const _PartyPanel({required this.manager, this.title});

  @override
  State<_PartyPanel> createState() => _PartyPanelState();
}

class _PartyPanelState extends State<_PartyPanel> {
  bool _busy = false;
  String? _toast;

  SyncPlayManager get _m => widget.manager;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String get _me => GetIt.instance<UserRepository>().currentUser?.name ?? 'My';

  void _flash(String text) {
    setState(() => _toast = text);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted && _toast == text) setState(() => _toast = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 420, maxHeight: size.height * 0.8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(26),
            child: NavRouteBlur(
              sigma: 30,
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xC22C2C30),
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(color: const Color(0x29FFFFFF)),
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                  child: ListenableBuilder(
                    listenable: _m,
                    builder: (context, _) => Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.groups_rounded, color: Colors.white, size: 24),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                _m.state.enabled
                                    ? (_m.state.groupName ?? 'Watch party')
                                    : 'Watch party',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Nav.style(19, weight: FontWeight.w600),
                              ),
                            ),
                            if (_busy || _m.isLoading)
                              const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        ..._body(),
                        if (_toast != null || _m.errorMessage != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            _toast ?? _m.errorMessage!,
                            style: Nav.style(13, color: _toast != null ? Nav.accent : const Color(0xFFFF8A80)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _body() {
    if (!_m.syncPlayConfigured) {
      return [
        Text(
          "Watch parties keep everyone's playback in step: play, pause and seek together.",
          style: Nav.style(14, color: Nav.textMuted, height: 1.4),
        ),
        const SizedBox(height: 14),
        NavPrimaryPill(
          icon: Icons.groups_rounded,
          label: 'Turn on watch parties',
          height: 44,
          onPressed: () {
            GetIt.instance<UserPreferences>().set(UserPreferences.syncPlayEnabled, true);
            unawaited(_m.fetchGroups());
            setState(() {});
          },
        ),
      ];
    }
    if (!_m.syncPlayServerSupported) {
      return [
        Text(
          "Your Jellyfin server isn't letting this account use SyncPlay. In Jellyfin's dashboard, open Users, pick this account and allow SyncPlay (\"Create and join groups\").",
          style: Nav.style(14, color: Nav.textMuted, height: 1.4),
        ),
      ];
    }
    final s = _m.state;
    if (s.enabled) {
      final groupId = s.groupId;
      return [
        Text(
          s.participants.length <= 1
              ? 'Just you so far. Invite someone and their playback will follow yours.'
              : '${s.participants.length} watching together.',
          style: Nav.style(14, color: Nav.textMuted),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (final p in s.participants) _Person(name: p)],
        ),
        const SizedBox(height: 16),
        if (groupId != null)
          NavPrimaryPill(
            icon: Icons.ios_share_rounded,
            label: 'Copy invite',
            height: 44,
            onPressed: () {
              Clipboard.setData(ClipboardData(
                text: 'Join my watch party "${s.groupName ?? 'Watch party'}"'
                    '${widget.title == null ? '' : ' for ${widget.title}'}.\n'
                    'In BunoFlix: ${NavParty.inviteLink(groupId)}\n'
                    'In any other Jellyfin app: open SyncPlay and join "${s.groupName ?? ''}".',
              ));
              _flash('Invite copied. Send it in any chat.');
            },
          ),
        const SizedBox(height: 10),
        _Toggle(
          label: 'Wait for everyone to load',
          detail: 'Off keeps you playing while slower people catch up.',
          value: !_m.ignoreWaitEnabled,
          onChanged: (v) => _m.requestSetIgnoreWait(!v),
        ),
        const SizedBox(height: 10),
        NavGlassPill(
          icon: Icons.logout_rounded,
          label: 'Leave party',
          height: 44,
          onPressed: () => _run(_m.leaveGroup),
        ),
      ];
    }
    final open = _m.availableGroups;
    return [
      Text(
        'Start a party with what you\'re watching. Anyone you invite plays, pauses and seeks with you, in BunoFlix or any Jellyfin app.',
        style: Nav.style(14, color: Nav.textMuted, height: 1.4),
      ),
      const SizedBox(height: 14),
      NavPrimaryPill(
        icon: Icons.add_rounded,
        label: 'Start a watch party',
        height: 44,
        onPressed: _busy
            ? null
            : () => _run(() async {
                  await _m.createGroup("$_me's watch party");
                  if (mounted && _m.state.enabled) _flash('Party started. Copy the invite to bring people in.');
                }),
      ),
      const SizedBox(height: 18),
      Row(
        children: [
          Expanded(child: Text('Open parties', style: Nav.style(15, weight: FontWeight.w600))),
          IconButton(
            tooltip: 'Refresh',
            onPressed: () => _m.fetchGroups(),
            icon: const Icon(Icons.refresh_rounded, color: Colors.white70, size: 20),
          ),
        ],
      ),
      if (open.isEmpty)
        Text('None on your server right now.', style: Nav.style(13, color: Nav.textMuted))
      else
        for (final g in open)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              decoration: BoxDecoration(
                color: const Color(0x14FFFFFF),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(g.groupName ?? 'Watch party', maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: Nav.style(15, weight: FontWeight.w600)),
                        Text(
                          g.participants.isEmpty ? 'Nobody yet' : g.participants.join(', '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Nav.style(12, color: Nav.textMuted),
                        ),
                      ],
                    ),
                  ),
                  NavGlassPill(
                    label: 'Join',
                    height: 36,
                    onPressed: () => _run(() => _m.joinGroup(g.groupId)),
                  ),
                ],
              ),
            ),
          ),
    ];
  }
}

class _Person extends StatelessWidget {
  final String name;
  const _Person({required this.name});

  @override
  Widget build(BuildContext context) {
    final initial = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
      decoration: BoxDecoration(
        color: const Color(0x1FFFFFFF),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 13,
            backgroundColor: Nav.accent,
            child: Text(initial, style: Nav.style(12, weight: FontWeight.w700)),
          ),
          const SizedBox(width: 8),
          Text(name, style: Nav.style(14)),
        ],
      ),
    );
  }
}

class _Toggle extends StatelessWidget {
  final String label;
  final String detail;
  final bool value;
  final ValueChanged<bool> onChanged;
  const _Toggle({required this.label, required this.detail, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Nav.style(15)),
              Text(detail, style: Nav.style(12, color: Nav.textMuted)),
            ],
          ),
        ),
        Switch.adaptive(value: value, activeTrackColor: Nav.accent, onChanged: onChanged),
      ],
    );
  }
}

/// Opened from an invite link: joins the party, and SyncPlay then starts
/// whatever the party is watching, where it's up to.
class NavPartyJoinScreen extends StatefulWidget {
  final String groupId;
  const NavPartyJoinScreen({super.key, required this.groupId});

  @override
  State<NavPartyJoinScreen> createState() => _NavPartyJoinScreenState();
}

class _NavPartyJoinScreenState extends State<NavPartyJoinScreen> {
  String? _problem;

  @override
  void initState() {
    super.initState();
    unawaited(_join());
  }

  Future<void> _join() async {
    final m = NavParty._manager;
    if (m == null || widget.groupId.isEmpty) {
      setState(() => _problem = "That invite doesn't work.");
      return;
    }
    if (!m.syncPlayConfigured) {
      GetIt.instance<UserPreferences>().set(UserPreferences.syncPlayEnabled, true);
    }
    if (m.state.enabled && m.state.groupId != widget.groupId) await m.leaveGroup();
    await m.joinGroup(widget.groupId);
    if (!mounted) return;
    if (!m.state.enabled) {
      setState(() => _problem = m.errorMessage ?? "Couldn't join that party. It may have ended.");
      return;
    }
    // The party's playback takes over from here.
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(Destinations.home);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: _problem == null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const NavLaunchMark(),
                  const SizedBox(height: 18),
                  Text('Joining the watch party…', style: Nav.style(15, color: Nav.textMuted)),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_problem!, style: Nav.style(16)),
                  const SizedBox(height: 16),
                  NavGlassPill(
                    label: 'Back',
                    height: 40,
                    onPressed: () => context.canPop() ? context.pop() : context.go(Destinations.home),
                  ),
                ],
              ),
      ),
    );
  }
}

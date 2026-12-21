import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'buno_config.dart';
import 'buno_health_screen.dart';
import 'buno_net.dart';
import 'buno_ranker.dart';
import 'buno_subdl.dart';
import 'buno_sync.dart';
import 'buno_taste.dart';

/// Keys, Trakt sign-in and recommendation tuning, all in one place.
class BunoSettingsScreen extends StatefulWidget {
  const BunoSettingsScreen({super.key});

  @override
  State<BunoSettingsScreen> createState() => _BunoSettingsScreenState();
}

class _BunoSettingsScreenState extends State<BunoSettingsScreen> {
  final _c = BunoConfig.i;
  final _tmdb = TextEditingController();
  final _subdl = TextEditingController();
  final _traktId = TextEditingController();
  final _traktSecret = TextEditingController();
  final _simklId = TextEditingController();
  final _mlUrl = TextEditingController();
  final _mlToken = TextEditingController();
  String? _simklCode;
  bool _simklBusy = false;
  bool _cancelSimkl = false;
  final _autoUser = TextEditingController();
  final _autoPass = TextEditingController();
  final _country = TextEditingController();
  final _seerrUrl = TextEditingController();
  final _seerrKey = TextEditingController();
  final _seerrUser = TextEditingController();
  final _jfVpn = TextEditingController();
  final _jfFunnel = TextEditingController();
  final _seerrFunnel = TextEditingController();
  final _radarrUrl = TextEditingController();
  final _radarrFunnel = TextEditingController();
  final _radarrKey = TextEditingController();
  final _sonarrUrl = TextEditingController();
  final _sonarrFunnel = TextEditingController();
  final _sonarrKey = TextEditingController();

  final _boostLangs = TextEditingController();
  final _excludeLangs = TextEditingController();
  final _trendLangs = TextEditingController();
  bool _ready = false;
  bool _signingIn = false;
  bool _cancelSignIn = false;
  String? _code;
  String? _status;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
    await _c.load();
    _tmdb.text = _c.tmdbKey;
    _subdl.text = _c.subdlKey;
    _traktId.text = _c.traktClientId;
    _traktSecret.text = _c.traktClientSecret;
    _simklId.text = _c.simklClientId;
    _mlUrl.text = _c.mlUrl;
    _mlToken.text = _c.mlToken;
    _autoUser.text = _c.autoUser;
    _autoPass.text = _c.autoPass;
    _country.text = _c.originCountry;
    _seerrUrl.text = _c.seerrUrl;
    _seerrKey.text = _c.seerrApiKey;
    _seerrUser.text = _c.seerrUserId;
    _jfVpn.text = _c.jellyfinVpn;
    _jfFunnel.text = _c.jellyfinFunnel;
    _seerrFunnel.text = _c.seerrFunnel;
    _radarrUrl.text = _c.radarrUrl;
    _radarrFunnel.text = _c.radarrFunnel;
    _radarrKey.text = _c.radarrKey;
    _sonarrUrl.text = _c.sonarrUrl;
    _sonarrFunnel.text = _c.sonarrFunnel;
    _sonarrKey.text = _c.sonarrKey;

    _boostLangs.text = _c.boostLangs;
    _excludeLangs.text = _c.excludeLangs;
    _trendLangs.text = _c.trendingLangs;
    if (mounted) setState(() => _ready = true);
  }

  @override
  void dispose() {
    _cancelSignIn = true;
    _tmdb.dispose();
    _subdl.dispose();
    _traktId.dispose();
    _traktSecret.dispose();
    _simklId.dispose();
    _mlUrl.dispose();
    _mlToken.dispose();
    _cancelSimkl = true;
    _autoUser.dispose();
    _autoPass.dispose();
    _country.dispose();
    _seerrUrl.dispose();
    _seerrKey.dispose();
    _seerrUser.dispose();
    _jfVpn.dispose();
    _jfFunnel.dispose();
    _seerrFunnel.dispose();
    _radarrUrl.dispose();
    _radarrFunnel.dispose();
    _radarrKey.dispose();
    _sonarrUrl.dispose();
    _sonarrFunnel.dispose();
    _sonarrKey.dispose();

    _boostLangs.dispose();
    _excludeLangs.dispose();
    _trendLangs.dispose();
    super.dispose();
  }

  Future<void> _save({bool toast = false}) async {
    _c.tmdbKey = _tmdb.text.trim();
    _c.subdlKey = _subdl.text.trim();
    _c.traktClientId = _traktId.text.trim();
    _c.traktClientSecret = _traktSecret.text.trim();
    _c.simklClientId = _simklId.text.trim();
    _c.mlUrl = _mlUrl.text.trim();
    _c.mlToken = _mlToken.text.trim();
    _c.autoUser = _autoUser.text.trim();
    _c.autoPass = _autoPass.text;
    final cc = _country.text.trim().toUpperCase();
    if (cc.length == 2) _c.originCountry = cc;
    _c.seerrUrl = _seerrUrl.text.trim();
    _c.seerrApiKey = _seerrKey.text.trim();
    _c.seerrUserId = _seerrUser.text.trim();
    _c.jellyfinVpn = _jfVpn.text.trim();
    _c.jellyfinFunnel = _jfFunnel.text.trim();
    _c.seerrFunnel = _seerrFunnel.text.trim();
    _c.radarrUrl = _radarrUrl.text.trim();
    _c.radarrFunnel = _radarrFunnel.text.trim();
    _c.radarrKey = _radarrKey.text.trim();
    _c.sonarrUrl = _sonarrUrl.text.trim();
    _c.sonarrFunnel = _sonarrFunnel.text.trim();
    _c.sonarrKey = _sonarrKey.text.trim();

    _c.boostLangs = _boostLangs.text.trim();
    _c.excludeLangs = _excludeLangs.text.trim();
    _c.trendingLangs = _trendLangs.text.trim();
    await _c.save();
    BunoRanker.clearCache();
    if (toast && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Saved. Pull to refresh Home to see the changes.'),
      ));
    }
  }

  Future<void> _signIn() async {
    await _save();
    if (_c.traktClientId.isEmpty) {
      setState(() => _status = 'Enter the Trakt client ID first (the secret is optional).');
      return;
    }
    setState(() {
      _signingIn = true;
      _cancelSignIn = false;
      _status = null;
    });
    try {
      final start = await _c.traktStartDeviceAuth();
      setState(() => _code = '${start['user_code']}');
      final url = '${start['verification_url'] ?? 'https://trakt.tv/activate'}';
      unawaited(launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication));
      final ok = await _c.traktPollDeviceAuth(start, () => _cancelSignIn);
      if (!mounted) return;
      setState(() {
        _status = ok ? 'Signed in to Trakt.' : 'Sign-in was not completed.';
      });
      BunoRanker.clearCache();
    } catch (e) {
      if (mounted) setState(() => _status = '$e');
    } finally {
      if (mounted) {
        setState(() {
          _signingIn = false;
          _code = null;
        });
      }
    }
  }

  Future<void> _simklSignIn() async {
    await _save();
    if (_c.simklClientId.isEmpty) {
      setState(() => _status = 'Enter the Simkl client ID first.');
      return;
    }
    setState(() {
      _simklBusy = true;
      _cancelSimkl = false;
      _status = null;
    });
    try {
      final start = await _c.simklStartPin();
      setState(() => _simklCode = '${start['user_code']}');
      final url =
          '${start['verification_uri_complete'] ?? start['verification_uri'] ?? 'https://simkl.com/pin'}';
      unawaited(launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication));
      final ok = await _c.simklPollPin(start, () => _cancelSimkl);
      if (!mounted) return;
      setState(() {
        _status = ok ? 'Signed in to Simkl.' : 'Simkl sign-in was not completed.';
      });
      BunoRanker.clearCache();
    } catch (e) {
      if (mounted) setState(() => _status = '$e');
    } finally {
      if (mounted) {
        setState(() {
          _simklBusy = false;
          _simklCode = null;
        });
      }
    }
  }

  Future<void> _testAddresses() async {
    await _save();
    setState(() => _status = 'Testing...');
    final c = _c;
    final out = <String>[];
    Future<void> t(String name, List<String> urls, String path,
        {Map<String, String>? h}) async {
      for (final u in urls) {
        final ok = await BunoNet.pick([u], path, headers: h) != null &&
            await _reach('$u$path', h);
        out.add('$name $u: ${ok ? 'answers' : 'no answer'}');
      }
    }

    await t('Jellyfin', c.jellyfinCandidates, '/System/Info/Public');
    await t('Seerr', c.seerrCandidates, '/api/v1/status');
    await t('Radarr', c.radarrCandidates, '/api/v3/system/status',
        h: {'X-Api-Key': c.radarrKey});
    await t('Sonarr', c.sonarrCandidates, '/api/v3/system/status',
        h: {'X-Api-Key': c.sonarrKey});
    if (mounted) setState(() => _status = out.isEmpty ? 'Nothing set yet.' : out.join('\n'));
  }

  Future<bool> _reach(String url, Map<String, String>? h) async {
    try {
      final r = await Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 4),
        receiveTimeout: const Duration(seconds: 4),
        validateStatus: (_) => true,
      )).get(url, options: Options(headers: h));
      return (r.statusCode ?? 599) < 500;
    } catch (_) {
      return false;
    }
  }

  Future<void> _testSeerr() async {
    await _save();
    setState(() => _status = 'Testing Seerr...');
    try {
      final r = await Dio().get(
        '${await BunoNet.seerr(force: true) ?? _c.seerrBase}/api/v1/auth/me',
        options: Options(headers: {
          'X-Api-Key': _c.seerrApiKey,
          if (_c.seerrUserId.isNotEmpty) 'X-Api-User': _c.seerrUserId,
        }, validateStatus: (_) => true),
      );
      final d = r.data;
      if (mounted) {
        setState(() => _status = r.statusCode == 200 && d is Map
            ? 'Seerr OK. Connected as ${d['displayName'] ?? d['username'] ?? d['email']}. Restart the app once.'
            : 'Seerr answered ${r.statusCode}. Check the URL and API key.');
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Could not reach Seerr: $e');
    }
  }

  Future<void> _test() async {
    await _save();
    setState(() => _status = 'Testing...');
    try {
      final a = await BunoRanker.rows(BunoRanker.trendingIndia, force: true, record: false);
      final b = await BunoRanker.rows(BunoRanker.similarWatched, force: true, record: false);
      if (mounted) {
        setState(() => _status =
            'Trending in India: ${a.length} titles. Similar to what you watched: ${b.length} titles.\n${BunoRanker.lastSimilarReport}\n${BunoTaste.i.summary}');
      }
    } catch (e) {
      if (mounted) setState(() => _status = '$e');
    }
  }

  Widget _field(String label, TextEditingController c,
          {bool secret = false, String? help}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: TextField(
          controller: c,
          obscureText: secret,
          autocorrect: false,
          enableSuggestions: false,
          onEditingComplete: _save,
          decoration: InputDecoration(
            labelText: label,
            helperText: help,
            border: const OutlineInputBorder(),
          ),
        ),
      );

  Widget _slider(String label, String hint, double v, double min, double max,
          int div, void Function(double) set) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$label: ${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2)}'),
            Slider(
              value: v.clamp(min, max),
              min: min,
              max: max,
              divisions: div,
              onChanged: (x) => setState(() => set(x)),
              onChangeEnd: (_) => _save(),
            ),
            Text(hint, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
          ],
        ),
      );

  Widget _switch(String t, bool v, void Function(bool) set, {String? sub}) =>
      SwitchListTile(
        title: Text(t),
        subtitle: sub == null ? null : Text(sub),
        value: v,
        onChanged: (x) {
          setState(() => set(x));
          _save();
        },
      );

  Widget _h(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(t,
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(fontWeight: FontWeight.w600)),
      );

  static const _genres = <int, String>{
    28: 'Action', 12: 'Adventure', 16: 'Animation', 35: 'Comedy',
    80: 'Crime', 99: 'Documentary', 18: 'Drama', 10751: 'Family',
    14: 'Fantasy', 36: 'History', 27: 'Horror', 10402: 'Music',
    9648: 'Mystery', 10749: 'Romance', 878: 'Sci-Fi', 53: 'Thriller',
    10752: 'War', 37: 'Western', 10764: 'Reality', 10766: 'Soap',
    10767: 'Talk', 10762: 'Kids',
  };

  Widget _genreChips() {
    final boost = BunoConfig.csv(_c.boostGenres);
    final ex = BunoConfig.csv(_c.excludeGenres);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Wrap(spacing: 8, runSpacing: 4, children: [
        for (final e in _genres.entries)
          FilterChip(
            avatar: ex.contains('${e.key}')
                ? const Icon(Icons.block, size: 16)
                : boost.contains('${e.key}')
                    ? const Icon(Icons.arrow_upward, size: 16)
                    : null,
            label: Text(e.value),
            selected: boost.contains('${e.key}') || ex.contains('${e.key}'),
            onSelected: (_) {
              final k = '${e.key}';
              final b = {...boost}, x = {...ex};
              // neutral -> boost -> exclude -> neutral
              if (b.contains(k)) {
                b.remove(k);
                x.add(k);
              } else if (x.contains(k)) {
                x.remove(k);
              } else {
                b.add(k);
              }
              setState(() {
                _c.boostGenres = b.join(',');
                _c.excludeGenres = x.join(',');
              });
              _save();
            },
          ),
      ]),
    );
  }

  Widget _choice(String label, int value, List<String> names,
          void Function(int) set) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label),
          const SizedBox(height: 4),
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [
              for (var i = 0; i < names.length; i++)
                ButtonSegment(value: i, label: Text(names[i])),
            ],
            selected: {value},
            onSelectionChanged: (v) {
              setState(() => set(v.first));
              _save();
            },
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('BunoFlix recommendations')),
      body: !_ready
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(bottom: 48),
              children: [
                _h('TMDb'),
                _field('TMDb API key (v3)', _tmdb,
                    secret: true,
                    help: 'themoviedb.org → Settings → API'),
                _h('SubDL subtitles'),
                _field('SubDL API key', _subdl,
                    secret: true,
                    help:
                        'subdl.com → Panel → API. Adds SubDL to Download subtitles.'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.network_check, size: 18),
                      label: const Text('Test SubDL'),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        await _save();
                        final text = await BunoSubdl.test();
                        messenger.showSnackBar(SnackBar(content: Text(text)));
                      },
                    ),
                  ),
                ),
                _h('Server addresses'),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                      'Give each service a Tailscale VPN address and a Funnel address. The app uses whichever answers, VPN first, and switches on its own when you change networks.'),
                ),
                _h('Automatic sign-in'),
                _field('Jellyfin username', _autoUser),
                _field('Jellyfin password', _autoPass, secret: true,
                    help: 'Used to sign in on launch when the app has no session. Stored in the device keychain.'),
                _field('Jellyfin: Tailscale VPN address', _jfVpn,
                    help: 'e.g. http://100.x.y.z:8096 or http://bhopalka-home:8096'),
                _field('Jellyfin: Funnel address', _jfFunnel,
                    help: 'e.g. https://bhopalka-home.tailnet.ts.net'),
                _h('Seerr (direct, no plugin needed)'),
                _field('Seerr: Tailscale VPN address', _seerrUrl,
                    help: 'e.g. http://bhopalka-home:5055'),
                _field('Seerr: Funnel address', _seerrFunnel),
                _field('Seerr API key', _seerrKey,
                    secret: true, help: 'Seerr → Settings → General → API Key'),
                _field('Request as Seerr user ID (optional)', _seerrUser,
                    help: 'Blank = the API key owner (admin, auto-approved)'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton(
                        onPressed: _testAddresses,
                        child: const Text('Test all addresses')),
                  ),
                ),
                _h('Radarr (calendar)'),
                _field('Radarr: Tailscale VPN address', _radarrUrl,
                    help: 'e.g. http://bhopalka-home:7878'),
                _field('Radarr: Funnel address', _radarrFunnel,
                    help: 'Optional. Think before exposing Radarr publicly.'),
                _field('Radarr API key', _radarrKey, secret: true),
                _h('Sonarr (calendar)'),
                _field('Sonarr: Tailscale VPN address', _sonarrUrl,
                    help: 'e.g. http://bhopalka-home:8989'),
                _field('Sonarr: Funnel address', _sonarrFunnel,
                    help: 'Optional. Think before exposing Sonarr publicly.'),
                _field('Sonarr API key', _sonarrKey, secret: true),
                _h('Trakt'),
                _field('Client ID', _traktId, secret: true),
                _field('Client secret', _traktSecret,
                    secret: true,
                    help: 'Optional. Leave empty if your Trakt app has no secret (PKCE app).'),
                ListTile(
                  leading: Icon(_c.traktSignedIn
                      ? Icons.check_circle
                      : Icons.account_circle_outlined),
                  title: Text(_c.traktSignedIn
                      ? 'Signed in${_c.traktUser.isEmpty ? '' : ' as ${_c.traktUser}'}'
                      : 'Not signed in (works with a private profile)'),
                  trailing: _c.traktSignedIn
                      ? TextButton(
                          onPressed: () async {
                            await _c.traktSignOut();
                            BunoRanker.clearCache();
                            if (mounted) setState(() {});
                          },
                          child: const Text('Sign out'))
                      : FilledButton(
                          onPressed: _signingIn ? null : _signIn,
                          child: const Text('Sign in')),
                ),
                if (_code != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(children: [
                      SelectableText(_code!,
                          style: Theme.of(context).textTheme.headlineMedium),
                      IconButton(
                          icon: const Icon(Icons.copy),
                          onPressed: () =>
                              Clipboard.setData(ClipboardData(text: _code!))),
                      const Expanded(
                          child: Text(
                              'Enter this code on trakt.tv/activate, then approve.')),
                    ]),
                  ),
                _h('Simkl (Crunchyroll and anime history)'),
                _field('Client ID', _simklId,
                    secret: true,
                    help: 'From simkl.com/settings/developer. Free.'),
                ListTile(
                  leading: Icon(_c.simklSignedIn
                      ? Icons.check_circle
                      : Icons.account_circle_outlined),
                  title: Text(_c.simklSignedIn ? 'Signed in' : 'Not signed in'),
                  trailing: _c.simklSignedIn
                      ? TextButton(
                          onPressed: () async {
                            await _c.simklSignOut();
                            BunoRanker.clearCache();
                            if (mounted) setState(() {});
                          },
                          child: const Text('Sign out'))
                      : FilledButton(
                          onPressed: _simklBusy ? null : _simklSignIn,
                          child: const Text('Sign in')),
                ),
                if (_simklCode != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(children: [
                      SelectableText(_simklCode!,
                          style: Theme.of(context).textTheme.headlineMedium),
                      IconButton(
                          icon: const Icon(Icons.copy),
                          onPressed: () => Clipboard.setData(
                              ClipboardData(text: _simklCode!))),
                      const Expanded(
                          child: Text(
                              'Enter this code on simkl.com/pin, then approve.')),
                    ]),
                  ),
                _h('ML server (optional)'),
                _field('Server address', _mlUrl,
                    help: 'For example http://bhopalka-home:8099. Leave empty to use only the on-device model.'),
                _field('Token', _mlToken, secret: true),
                ListTile(
                  leading: const Icon(Icons.psychology_outlined),
                  title: const Text('Test the ML server'),
                  onTap: () async {
                    await _save();
                    setState(() => _status = 'Testing the ML server...');
                    final r = await BunoRanker.mlHealth();
                    if (mounted) setState(() => _status = r);
                  },
                ),
                _h('Rows'),
                _switch('Trending in India', _c.rowTrending,
                    (x) => _c.rowTrending = x),
                _switch('Similar to what you watched', _c.rowSimilar,
                    (x) => _c.rowSimilar = x),
                _switch('Because you watched (3 rows)', _c.rowBecause,
                    (x) => _c.rowBecause = x),
                _switch('Mood picker', _c.rowMood, (x) => _c.rowMood = x),
                _switch('Top 10 in India', _c.rowTop10,
                    (x) => _c.rowTop10 = x),
                _switch('New in Hindi', _c.rowNewHindi,
                    (x) => _c.rowNewHindi = x),
                _switch('Hidden gems', _c.rowGems,
                    (x) => _c.rowGems = x),
                _switch('Trending new anime', _c.rowAnimeNew,
                    (x) => _c.rowAnimeNew = x),
                _switch('Airing this week (with countdowns)', _c.rowAnimeAiring,
                    (x) => _c.rowAnimeAiring = x),
                _switch('Anime for you', _c.rowAnimeForYou,
                    (x) => _c.rowAnimeForYou = x),
                _switch('Trakt watchlist', _c.rowWatchlist,
                    (x) => _c.rowWatchlist = x),
                _switch('Include movies', _c.showMovies,
                    (x) => _c.showMovies = x),
                _switch('Include shows', _c.showShows, (x) => _c.showShows = x),
                _h('Tuning'),
                _field('Country for "Trending" (2-letter code)', _country),
                _switch('Also use Jellyfin watch history', _c.useJellyfinHistory,
                    (x) => _c.useJellyfinHistory = x,
                    sub: 'Used alongside Trakt, and to hide what you have seen.'),
                _slider('Language boost', 'How far boosted languages (above) move up.',
                    _c.hindiBoost, 0, 3, 30, (x) => _c.hindiBoost = x),
                _slider(
                    'Language share in "Similar"',
                    'Share of the row kept for boosted-language titles that match your tastes. 0 turns it off.',
                    _c.hindiShare, 0, 0.6, 12, (x) => _c.hindiShare = x),
                _slider('Rating weight', 'Higher favours well-rated titles.',
                    _c.ratingWeight, 0, 3, 30, (x) => _c.ratingWeight = x),
                _slider(
                    'Recent-watch emphasis',
                    'Higher makes newer watches count more than older ones.',
                    _c.recencyDecay, 0, 0.09, 18, (x) => _c.recencyDecay = x),
                _slider('Titles used as seeds', 'More = broader, slower.',
                    _c.seeds.toDouble(), 3, 30, 27,
                    (x) => _c.seeds = x.round()),
                _slider('Minimum votes (Trending)',
                    'Higher hides obscure titles.', _c.minVotes.toDouble(), 0,
                    500, 50, (x) => _c.minVotes = x.round()),
                _h('Languages'),
                _field('Boost these languages (codes)', _boostLangs,
                    help: 'e.g. hi, ta, te, ml. Boost strength is the "Hindi boost" slider.'),
                _field('Never show these languages (codes)', _excludeLangs,
                    help: 'e.g. ko, ja. Leave blank for none.'),
                _field('Trending: only these languages', _trendLangs,
                    help: 'Blank = any language.'),
                _h('Genres (tap: boost, again: exclude, again: neutral)'),
                _genreChips(),
                _slider('Genre boost', 'Per matching boosted genre.',
                    _c.genreBoost, 0, 2, 20, (x) => _c.genreBoost = x),
                _h('Quality and age'),
                _slider('Minimum TMDb rating', '0 = no floor.', _c.minRating,
                    0, 9, 18, (x) => _c.minRating = x),
                _slider('Oldest release year', '1950 = no limit.',
                    _c.oldestYear.toDouble(), 1950, 2025, 75,
                    (x) => _c.oldestYear = x.round()),
                _slider('Popular vs niche',
                    'Right favours well-known titles, left favours hidden gems.',
                    _c.popularityWeight, -2, 2, 40,
                    (x) => _c.popularityWeight = x),
                _h('Trending in India'),
                _choice('Sort by', _c.trendingSort,
                    const ['Popular', 'Top rated', 'Newest'],
                    (v) => _c.trendingSort = v),
                _slider('Only released in the last N years', '0 = any age.',
                    _c.trendingWithinYears.toDouble(), 0, 30, 30,
                    (x) => _c.trendingWithinYears = x.round()),
                _h('Similar to what you watched'),
                _choice('Source', _c.recSource,
                    const ['Recommended', 'Similar', 'Both'],
                    (v) => _c.recSource = v),
                _choice('Seed titles', _c.seedOrder,
                    const ['Most recent', 'Random'], (v) => _c.seedOrder = v),
                _slider('Max titles taken per seed', 'Lower = more variety.',
                    _c.perSeedCap.toDouble(), 3, 20, 17,
                    (x) => _c.perSeedCap = x.round()),
                _slider('Must be suggested by at least N seeds',
                    '1 = anything; higher = safer, fewer results.',
                    _c.minSeedsAgree.toDouble(), 1, 5, 4,
                    (x) => _c.minSeedsAgree = x.round()),
                _h('Output'),
                _slider('Titles per row', '', _c.rowLimit.toDouble(), 10, 60,
                    10, (x) => _c.rowLimit = x.round()),
                _switch('Shuffle each refresh', _c.shuffle,
                    (x) => _c.shuffle = x),
                _h('Your devices'),
                _switch('Share settings, keys and sign-ins between my devices',
                    _c.syncSecrets, (x) => _c.syncSecrets = x,
                    sub:
                        'Settings always follow this Jellyfin profile. Turn this off to keep API keys and sign-ins on this device only.'),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Wrap(spacing: 12, children: [
                    FilledButton(
                        onPressed: () => _save(toast: true),
                        child: const Text('Save')),
                    OutlinedButton(
                        onPressed: _test, child: const Text('Save and test')),
                    OutlinedButton(
                        onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => const BunoHealthScreen())),
                        child: const Text('Server health')),
                    OutlinedButton(
                        onPressed: () async {
                          setState(() => _status = 'Syncing taste...');
                          final r = await BunoTaste.i.syncNow();
                          if (mounted) setState(() => _status = r);
                        },
                        child: const Text('Sync taste now')),
                    OutlinedButton(
                        onPressed: () async {
                          setState(() => _status = 'Syncing settings...');
                          final r = await BunoConfigSync.i.pull(force: true);
                          if (mounted) {
                            setState(() => _status = r.startsWith('Settings updated')
                                ? '$r Close and reopen this screen to see them.'
                                : r);
                          }
                        },
                        child: const Text('Sync settings now')),
                    OutlinedButton(
                        onPressed: () async {
                          await BunoTaste.i.clear();
                          if (mounted) {
                            setState(() => _status =
                                'Learned taste cleared on this device and on the server.');
                          }
                        },
                        child: const Text('Reset learned taste')),
                  ]),
                ),
                if (_status != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(_status!),
                  ),
              ],
            ),
    );
  }
}

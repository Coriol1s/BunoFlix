import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'buno_config.dart';
import 'buno_ranker.dart';

/// Keys, Trakt sign-in and recommendation tuning, all in one place.
class BunoSettingsScreen extends StatefulWidget {
  const BunoSettingsScreen({super.key});

  @override
  State<BunoSettingsScreen> createState() => _BunoSettingsScreenState();
}

class _BunoSettingsScreenState extends State<BunoSettingsScreen> {
  final _c = BunoConfig.i;
  final _tmdb = TextEditingController();
  final _traktId = TextEditingController();
  final _traktSecret = TextEditingController();
  final _country = TextEditingController();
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
    _traktId.text = _c.traktClientId;
    _traktSecret.text = _c.traktClientSecret;
    _country.text = _c.originCountry;
    if (mounted) setState(() => _ready = true);
  }

  @override
  void dispose() {
    _cancelSignIn = true;
    _tmdb.dispose();
    _traktId.dispose();
    _traktSecret.dispose();
    _country.dispose();
    super.dispose();
  }

  Future<void> _save({bool toast = false}) async {
    _c.tmdbKey = _tmdb.text.trim();
    _c.traktClientId = _traktId.text.trim();
    _c.traktClientSecret = _traktSecret.text.trim();
    final cc = _country.text.trim().toUpperCase();
    if (cc.length == 2) _c.originCountry = cc;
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
    if (_c.traktClientId.isEmpty || _c.traktClientSecret.isEmpty) {
      setState(() => _status = 'Enter the Trakt client ID and secret first.');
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

  Future<void> _test() async {
    await _save();
    setState(() => _status = 'Testing...');
    try {
      final a = await BunoRanker.rows(BunoRanker.trendingIndia);
      final b = await BunoRanker.rows(BunoRanker.similarWatched);
      if (mounted) {
        setState(() => _status =
            'Trending in India: ${a.length} titles. Similar to what you watched: ${b.length} titles.');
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
                _h('Trakt'),
                _field('Client ID', _traktId, secret: true),
                _field('Client secret', _traktSecret,
                    secret: true,
                    help: 'From your app at trakt.tv/oauth/applications'),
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
                _h('Rows'),
                _switch('Trending in India', _c.rowTrending,
                    (x) => _c.rowTrending = x),
                _switch('Similar to what you watched', _c.rowSimilar,
                    (x) => _c.rowSimilar = x),
                _switch('Include movies', _c.showMovies,
                    (x) => _c.showMovies = x),
                _switch('Include shows', _c.showShows, (x) => _c.showShows = x),
                _h('Tuning'),
                _field('Country for "Trending" (2-letter code)', _country),
                _switch('Also use Jellyfin watch history', _c.useJellyfinHistory,
                    (x) => _c.useJellyfinHistory = x,
                    sub: 'Used alongside Trakt, and to hide what you have seen.'),
                _slider('Hindi boost', 'Higher puts more Hindi titles first.',
                    _c.hindiBoost, 0, 3, 30, (x) => _c.hindiBoost = x),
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
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Wrap(spacing: 12, children: [
                    FilledButton(
                        onPressed: () => _save(toast: true),
                        child: const Text('Save')),
                    OutlinedButton(
                        onPressed: _test, child: const Text('Save and test')),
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

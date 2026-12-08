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
    _traktId.text = _c.traktClientId;
    _traktSecret.text = _c.traktClientSecret;
    _country.text = _c.originCountry;
    _boostLangs.text = _c.boostLangs;
    _excludeLangs.text = _c.excludeLangs;
    _trendLangs.text = _c.trendingLangs;
    if (mounted) setState(() => _ready = true);
  }

  @override
  void dispose() {
    _cancelSignIn = true;
    _tmdb.dispose();
    _traktId.dispose();
    _traktSecret.dispose();
    _country.dispose();
    _boostLangs.dispose();
    _excludeLangs.dispose();
    _trendLangs.dispose();
    super.dispose();
  }

  Future<void> _save({bool toast = false}) async {
    _c.tmdbKey = _tmdb.text.trim();
    _c.traktClientId = _traktId.text.trim();
    _c.traktClientSecret = _traktSecret.text.trim();
    final cc = _country.text.trim().toUpperCase();
    if (cc.length == 2) _c.originCountry = cc;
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
                _slider('Language boost', 'How far boosted languages (above) move up.',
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

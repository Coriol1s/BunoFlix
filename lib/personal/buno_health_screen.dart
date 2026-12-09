import 'package:flutter/material.dart';

import 'buno_arr.dart';

/// Disk space, the download queue, missing items and upgradable files, read
/// from Radarr and Sonarr, with a one-tap search for each.
class BunoHealthScreen extends StatefulWidget {
  const BunoHealthScreen({super.key});

  @override
  State<BunoHealthScreen> createState() => _BunoHealthScreenState();
}

class _BunoHealthScreenState extends State<BunoHealthScreen> {
  late Future<_Snapshot> _future = _load();

  Future<_Snapshot> _load() async {
    final snap = _Snapshot();
    for (final svc in const ['radarr', 'sonarr']) {
      if (!BunoArr.has(svc)) {
        snap.notes.add('${_name(svc)} is not set up.');
        continue;
      }
      try {
        final disks = await BunoArr.get(svc, '/diskspace');
        for (final d in (disks as List? ?? const [])) {
          final m = d as Map;
          final path = '${m['path']}';
          if (snap.disks.any((e) => e.path == path)) continue;
          snap.disks.add(_Disk(
            path,
            '${m['label'] ?? path}',
            (m['freeSpace'] as num?)?.toInt() ?? 0,
            (m['totalSpace'] as num?)?.toInt() ?? 0,
          ));
        }
        final q = await BunoArr.get(svc, '/queue', query: {
          'pageSize': 50,
          if (svc == 'radarr') 'includeMovie': true else ...{
            'includeSeries': true,
            'includeEpisode': true,
          },
        });
        for (final r in ((q as Map?)?['records'] as List? ?? const [])) {
          final m = r as Map;
          final size = (m['size'] as num?)?.toDouble() ?? 0;
          final left = (m['sizeleft'] as num?)?.toDouble() ?? 0;
          snap.queue.add(_Row(
            svc,
            _title(svc, m),
            '${m['status'] ?? ''}${m['timeleft'] != null ? ' · ${m['timeleft']} left' : ''}',
            progress: size > 0 ? ((size - left) / size).clamp(0.0, 1.0) : null,
          ));
        }
        for (final kind in const ['missing', 'cutoff']) {
          final w = await BunoArr.get(svc, '/wanted/$kind', query: {
            'pageSize': 40,
            'monitored': true,
            if (svc == 'sonarr') 'includeSeries': true,
          });
          for (final r in ((w as Map?)?['records'] as List? ?? const [])) {
            final m = r as Map;
            final row = _Row(svc, _title(svc, m), kind == 'missing'
                ? 'Missing'
                : 'Better quality available', id: (m['id'] as num?)?.toInt());
            (kind == 'missing' ? snap.missing : snap.upgrades).add(row);
          }
        }
      } catch (e) {
        snap.notes.add('${_name(svc)}: $e');
      }
    }
    return snap;
  }

  static String _name(String svc) => svc == 'radarr' ? 'Radarr' : 'Sonarr';

  static String _title(String svc, Map m) {
    if (svc == 'radarr') {
      final mv = m['movie'] is Map ? m['movie'] as Map : m;
      final y = mv['year'];
      return '${mv['title'] ?? m['title'] ?? 'Unknown'}${y != null ? ' ($y)' : ''}';
    }
    final epMap = m['episode'];
    final inner = epMap is Map ? epMap['series'] : null;
    final show = (m['series'] is Map ? (m['series'] as Map)['title'] : null) ??
        (inner is Map ? inner['title'] : null) ??
        m['seriesTitle'];
    final ep = epMap is Map ? epMap : m;
    final s = ep['seasonNumber'];
    final e = ep['episodeNumber'];
    final tag = s != null && e != null
        ? ' S${s.toString().padLeft(2, '0')}E${e.toString().padLeft(2, '0')}'
        : '';
    return '${show ?? m['title'] ?? 'Unknown'}$tag';
  }

  Future<void> _search(_Row r) async {
    if (r.id == null) return;
    try {
      await BunoArr.post(
        r.service,
        '/command',
        r.service == 'radarr'
            ? {'name': 'MoviesSearch', 'movieIds': [r.id]}
            : {'name': 'EpisodeSearch', 'episodeIds': [r.id]},
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Searching for ${r.title}...')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Search failed: $e')));
      }
    }
  }

  static String _gb(int b) => '${(b / 1073741824).toStringAsFixed(b > 1073741824 * 100 ? 0 : 1)} GB';

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Server health'),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: () => setState(() => _future = _load()),
            ),
          ],
          bottom: const TabBar(tabs: [
            Tab(text: 'Storage'),
            Tab(text: 'Downloads'),
            Tab(text: 'Missing'),
            Tab(text: 'Upgrades'),
          ]),
        ),
        body: FutureBuilder<_Snapshot>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final d = snap.data;
            if (d == null) {
              return Center(child: Text('${snap.error}'));
            }
            return Column(children: [
              if (d.notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(d.notes.join('\n')),
                ),
              Expanded(
                child: TabBarView(children: [
                  _list(d.disks.map((x) {
                    final used = x.total - x.free;
                    return ListTile(
                      title: Text(x.label),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            LinearProgressIndicator(
                              value: x.total > 0 ? used / x.total : 0,
                              minHeight: 8,
                            ),
                            const SizedBox(height: 4),
                            Text('${_gb(x.free)} free of ${_gb(x.total)}'),
                          ],
                        ),
                      ),
                    );
                  }).toList(), 'No disk information.'),
                  _list(d.queue.map(_tile).toList(), 'Nothing downloading.'),
                  _list(d.missing.map((r) => _tile(r, search: true)).toList(),
                      'Nothing missing.'),
                  _list(d.upgrades.map((r) => _tile(r, search: true)).toList(),
                      'No upgrades waiting.'),
                ]),
              ),
            ]);
          },
        ),
      ),
    );
  }

  Widget _list(List<Widget> items, String empty) => items.isEmpty
      ? Center(child: Text(empty))
      : ListView(children: items);

  Widget _tile(_Row r, {bool search = false}) => ListTile(
        title: Text(r.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${_name(r.service)} · ${r.detail}'),
            if (r.progress != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: LinearProgressIndicator(value: r.progress, minHeight: 6),
              ),
          ],
        ),
        trailing: search && r.id != null
            ? IconButton(
                tooltip: 'Search now',
                icon: const Icon(Icons.search),
                onPressed: () => _search(r),
              )
            : null,
      );
}

class _Snapshot {
  final disks = <_Disk>[];
  final queue = <_Row>[];
  final missing = <_Row>[];
  final upgrades = <_Row>[];
  final notes = <String>[];
}

class _Disk {
  _Disk(this.path, this.label, this.free, this.total);
  final String path, label;
  final int free, total;
}

class _Row {
  _Row(this.service, this.title, this.detail, {this.progress, this.id});
  final String service, title, detail;
  final double? progress;
  final int? id;
}

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart';
import 'machines_screen.dart';

// ---------------------------------------------------------------------------
// Shared DNS helpers
// ---------------------------------------------------------------------------

/// Zone name for display; the root zone is shown as "(root)" (webui `unroot`).
String _unroot(Object? name) {
  final s = '${name ?? ''}'.trim();
  return s.isEmpty || s == '.' ? '(root)' : s;
}

/// Maps legacy BIND zone types to current names (webui `zoneTypeAlias`).
String _zoneType(Object? t) => switch (t) {
      'master' => 'primary',
      'slave' => 'secondary',
      _ => '${t ?? '–'}',
    };

const _zoneTypes = [
  'builtin', 'consumer', 'delegation-only', 'forward', 'hint', 'mirror', 'native', //
  'primary', 'producer', 'redirect', 'secondary', 'static-stub', 'stub',
];
const _zoneClasses = ['IN', 'CH', 'HS', 'ANY'];
const _zoneSortFields = {'rname': 'Zone name', 'serial': 'Serial', 'type': 'Zone type'};

const _rrTypes = [
  'A', 'AAAA', 'AFSDB', 'CAA', 'CDNSKEY', 'CDS', 'CERT', 'CNAME', 'CSYNC', 'DHCID', 'DLV', 'DNAME', //
  'DNSKEY', 'DS', 'EUI48', 'EUI64', 'HINFO', 'HIP', 'HTTPS', 'IPSECKEY', 'KEY', 'KX', 'LOC', 'MX',
  'NAPTR', 'NS', 'NSEC', 'NSEC3', 'NSEC3PARAM', 'OPENPGPKEY', 'PTR', 'RP', 'RRSIG', 'SIG', 'SMIMEA',
  'SOA', 'SRV', 'SSHFP', 'SVCB', 'TA', 'TKEY', 'TLSA', 'TSIG', 'TXT', 'URI', 'ZONEMD',
];

/// Serial shared by all local zones, and whether the servers disagree.
(String, bool) _serialInfo(Json zone) {
  final serials = storkItems(zone['localZones']).map((lz) => '${lz['serial'] ?? 0}').toSet();
  if (serials.isEmpty) return ('N/A', false);
  return (serials.first, serials.length > 1);
}

Widget _serialWidget(BuildContext context, Json zone) {
  final (serial, mismatch) = _serialInfo(zone);
  if (!mismatch) return Text(serial, style: monoStyle);
  return Tooltip(
    message: 'Serial numbers mismatch across servers',
    child: StatusChip(serial, color: StatusColors.of(context).error, icon: Icons.warning_amber_rounded),
  );
}

/// Go duration string ("2h3m10.451s", "351ms") → readable text.
String _goDuration(Object? v) {
  final s = '${v ?? ''}';
  if (s.isEmpty) return 'N/A';
  var secs = 0.0;
  var matched = false;
  for (final m in RegExp(r'(\d+(?:\.\d+)?)(h|ms|us|µs|ns|m|s|d)').allMatches(s)) {
    matched = true;
    final n = double.parse(m[1]!);
    secs += switch (m[2]) {
      'd' => n * 86400,
      'h' => n * 3600,
      'm' => n * 60,
      's' => n,
      'ms' => n / 1e3,
      'us' || 'µs' => n / 1e6,
      _ => n / 1e9,
    };
  }
  if (!matched) return s;
  if (secs < 1) return '${(secs * 1000).round()} ms';
  if (secs < 60) return '${secs.toStringAsFixed(secs < 10 ? 2 : 1)} s';
  return Fmt.duration(secs);
}

// ---------------------------------------------------------------------------
// Zones list
// ---------------------------------------------------------------------------

class _ZoneFilter {
  Set<String> types = {};
  bool showBuiltin = false;
  String? zoneClass;
  String? daemonName;
  String serial = '';
  bool? rpz;
  String? sortField;
  String sortDir = 'asc';

  _ZoneFilter copy() => _ZoneFilter()
    ..types = {...types}
    ..showBuiltin = showBuiltin
    ..zoneClass = zoneClass
    ..daemonName = daemonName
    ..serial = serial
    ..rpz = rpz
    ..sortField = sortField
    ..sortDir = sortDir;

  int get activeCount => [
        types.isNotEmpty,
        showBuiltin,
        zoneClass != null,
        daemonName != null,
        serial.isNotEmpty,
        rpz != null,
        sortField != null,
      ].where((e) => e).length;

  /// Explicit types win; otherwise builtin zones are hidden by default,
  /// like the web UI.
  List<String>? get queryTypes {
    if (types.isNotEmpty) return types.toList();
    return showBuiltin ? null : _zoneTypes.where((t) => t != 'builtin').toList();
  }

  String get key => '${types.join(',')}|$showBuiltin|$zoneClass|$daemonName|$serial|$rpz|$sortField|$sortDir';
}

/// DNS zones known to Stork (webui `zones-page`).
class ZonesScreen extends StatefulWidget {
  const ZonesScreen({super.key});

  @override
  State<ZonesScreen> createState() => _ZonesScreenState();
}

class _ZonesScreenState extends State<ZonesScreen> {
  final _listKey = GlobalKey<PagedListState>();
  String _text = '';
  final _filter = _ZoneFilter();
  int? _total;

  /// Monitored BIND 9 / PowerDNS daemons; null until known.
  int? _dnsDaemons;

  /// GET /dns-management/zones-fetch state: null body (204) means zones were
  /// never fetched; `daemonsCount` (202) means a fetch is running; `items`
  /// (200) holds the per-daemon results of the last fetch.
  bool _neverFetched = false;
  bool _fetching = false;
  int _completed = 0;
  int _daemonsCount = 0;
  List<Json> _fetchStates = const [];
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _loadDnsDaemons();
    _checkFetch().catchError((Object _) => false);
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _loadDnsDaemons() async {
    try {
      final p = ApiPage.from(await context.api.get('/daemons', {
        'start': 0,
        'limit': 1,
        'daemons': ['named', 'pdns'],
      }));
      if (mounted) setState(() => _dnsDaemons = p.items.isEmpty ? 0 : p.total);
    } catch (_) {
      // Unknown; fall back to the regular list.
    }
  }

  /// Reads the fetch status; returns true when a fetch is in progress.
  Future<bool> _checkFetch() async {
    final r = await context.api.get('/dns-management/zones-fetch');
    if (!mounted) return false;
    final j = r is Json ? r : null;
    final running = j != null && j.containsKey('daemonsCount');
    setState(() {
      _neverFetched = j == null;
      if (running) {
        _completed = storkInt(j['completedDaemonsCount']);
        _daemonsCount = storkInt(j['daemonsCount']);
      } else if (j != null) {
        _fetchStates = storkItems(j['items']);
      }
    });
    if (running && !_fetching) _startPolling();
    return running;
  }

  /// Polls the fetch status every 2 s (one request at a time) until the
  /// fetch completes, then refreshes the zone list.
  void _startPolling() {
    setState(() => _fetching = true);
    _poll?.cancel();
    void schedule() {
      _poll = Timer(const Duration(seconds: 2), () async {
        try {
          final running = await _checkFetch();
          if (!mounted) return;
          if (running) return schedule();
          setState(() => _fetching = false);
          showInfo(context, 'Zones fetched successfully.');
          _reload();
          _loadDnsDaemons();
        } catch (e) {
          if (!mounted) return;
          setState(() => _fetching = false);
          showError(context, e);
        }
      });
    }

    schedule();
  }

  Future<void> _fetchZones() async {
    var force = _neverFetched;
    if (!_neverFetched) {
      final r = await showDialog<bool>(
        context: context,
        builder: (_) => _FetchConfirmDialog(),
      );
      if (r == null) return;
      force = r;
    }
    if (!mounted) return;
    final ok = await runBusy(context, () async {
      await context.api.put('/dns-management/zones-fetch', query: {'forcePopulate': force});
      return true;
    }, success: 'Fetching zones started.');
    if (ok != true || !mounted) return;
    setState(() {
      _completed = 0;
      _daemonsCount = 0;
      _neverFetched = false;
    });
    _startPolling();
  }

  void _reload() {
    setState(() => _total = null);
    _listKey.currentState?.refresh();
  }

  Future<void> _openFilters() async {
    final f = await showModalBottomSheet<_ZoneFilter>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ZoneFilterSheet(initial: _filter.copy()),
    );
    if (f == null) return;
    setState(() {
      _filter
        ..types = f.types
        ..showBuiltin = f.showBuiltin
        ..zoneClass = f.zoneClass
        ..daemonName = f.daemonName
        ..serial = f.serial
        ..rpz = f.rpz
        ..sortField = f.sortField
        ..sortDir = f.sortDir;
    });
    _reload();
  }

  void _showFetchStatus() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => FractionallySizedBox(heightFactor: 0.7, child: _FetchStatusSheet(states: _fetchStates)),
      );

  @override
  Widget build(BuildContext context) {
    final canWrite = context.session.canWrite;
    final active = _filter.activeCount;
    final noDns = _dnsDaemons == 0 && !_fetching;
    return Scaffold(
      appBar: AppBar(
        title: const Text('DNS zones'),
        actions: [
          if (!noDns)
            IconButton(
              tooltip: 'Filter and sort',
              onPressed: _openFilters,
              icon: Badge(isLabelVisible: active > 0, label: Text('$active'), child: const Icon(Icons.filter_list)),
            ),
          PopupMenuButton<String>(
            onSelected: (v) => switch (v) {
              'fetch' => _fetchZones(),
              'status' => _showFetchStatus(),
              _ => null,
            },
            itemBuilder: (_) => [
              if (canWrite)
                PopupMenuItem(
                  value: 'fetch',
                  enabled: !_fetching,
                  child: const ListTile(leading: Icon(Icons.download), title: Text('Fetch zones')),
                ),
              const PopupMenuItem(
                value: 'status',
                child: ListTile(leading: Icon(Icons.info_outline), title: Text('Zones fetch status')),
              ),
            ],
          ),
        ],
      ),
      body: ContentWidth(
        child: Column(children: [
          if (_fetching) _FetchProgress(completed: _completed, total: _daemonsCount),
          Expanded(child: noDns ? _noDnsView() : _list(canWrite)),
        ]),
      ),
    );
  }

  Widget _noDnsView() {
    final t = Theme.of(context);
    return RefreshIndicator(
      onRefresh: () async {
        await _loadDnsDaemons();
        await _checkFetch().catchError((Object _) => false);
      },
      child: ListView(padding: const EdgeInsets.all(32), children: [
        const SizedBox(height: 40),
        Icon(Icons.language, size: 48, color: t.colorScheme.onSurfaceVariant),
        const SizedBox(height: 12),
        Text('No DNS servers are monitored by Stork',
            textAlign: TextAlign.center, style: t.textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(
          'Zones appear here once Stork monitors a BIND 9 or PowerDNS server. Install the Stork agent '
          'on the DNS server machine and authorize it on the Services tab; then fetch the zones.',
          textAlign: TextAlign.center,
          style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant),
        ),
      ]),
    );
  }

  Widget _list(bool canWrite) {
    final api = context.api;
    final filtered = _text.isNotEmpty || _filter.activeCount > 0;
    final empty = _neverFetched
        ? 'Zones were not fetched yet from the DNS servers.${canWrite ? ' Use "Fetch zones" in the menu to fetch them.' : ''}'
        : 'No zones were found in the Stork server database${filtered ? ' for the applied filter' : ''}.';
    return PagedList(
      key: _listKey,
      emptyText: empty,
      header: Column(mainAxisSize: MainAxisSize.min, children: [
        SearchField(
          hint: 'Zone name or view',
          initial: _text,
          onChanged: (q) {
            setState(() => _text = q);
            _reload();
          },
        ),
        if (_total != null || _filter.activeCount > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Row(children: [
              Expanded(
                child: Text(_total == null ? '' : '${Fmt.count(_total)} zone${_total == 1 ? '' : 's'}',
                    style: Theme.of(context).textTheme.bodySmall),
              ),
              if (_filter.activeCount > 0)
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      _filter
                        ..types = {}
                        ..showBuiltin = false
                        ..zoneClass = null
                        ..daemonName = null
                        ..serial = ''
                        ..rpz = null
                        ..sortField = null
                        ..sortDir = 'asc';
                    });
                    _reload();
                  },
                  icon: const Icon(Icons.filter_alt_off, size: 18),
                  label: const Text('Clear filters'),
                ),
            ]),
          ),
      ]),
      fetch: (start, limit) async {
        final p = ApiPage.from(await api.get('/zones', {
          'start': start,
          'limit': limit,
          'text': _text.isEmpty ? null : _text,
          'zoneType': _filter.queryTypes,
          'class': _filter.zoneClass,
          'daemonName': _filter.daemonName,
          'serial': _filter.serial.isEmpty ? null : _filter.serial,
          'rpz': _filter.rpz,
          'sortField': _filter.sortField,
          'sortDir': _filter.sortField == null ? null : _filter.sortDir,
        }));
        if (mounted && _total != p.total) setState(() => _total = p.total);
        return p;
      },
      itemBuilder: (context, z) => _ZoneTile(zone: z),
    );
  }
}

class _FetchProgress extends StatelessWidget {
  const _FetchProgress({required this.completed, required this.total});
  final int completed;
  final int total;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Fetching zones from the agents…', style: t.textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(
            'This may take some time, depending on the number of DNS servers and zones. '
            'Completed $completed of $total DNS daemons.',
            style: t.textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: total > 0 ? completed / total : null),
        ]),
      ),
    );
  }
}

class _FetchConfirmDialog extends StatefulWidget {
  @override
  State<_FetchConfirmDialog> createState() => _FetchConfirmDialogState();
}

class _FetchConfirmDialogState extends State<_FetchConfirmDialog> {
  bool _force = false;

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Fetch zones?'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
              'The Stork server fetches the zones from all Stork agents and updates them in its database. '
              'Agents cache zones from their local DNS servers; by default the cached zones are fetched. '
              'This may take up to several minutes. The zone list will be replaced with a new list.',
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _force,
              onChanged: (v) => setState(() => _force = v ?? false),
              title: const Text('Refresh cached zones from DNS servers'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, _force), child: const Text('Fetch')),
        ],
      );
}

class _FetchStatusSheet extends StatelessWidget {
  const _FetchStatusSheet({required this.states});
  final List<Json> states;

  @override
  Widget build(BuildContext context) {
    final c = StatusColors.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text('Zones fetch status', style: Theme.of(context).textTheme.titleMedium),
      ),
      Expanded(
        child: states.isEmpty
            ? const EmptyView(text: 'There is no zones fetch status information available in the Stork server database.')
            : ListView.separated(
                itemCount: states.length,
                separatorBuilder: (_, _) => const Divider(indent: 16),
                itemBuilder: (context, i) {
                  final s = states[i];
                  final status = '${s['status'] ?? 'unknown'}';
                  final color = switch (status) { 'ok' => c.ok, 'erred' => c.error, 'busy' => c.warn, _ => c.muted };
                  return ListTile(
                    title: Text('${s['daemonLabel'] ?? 'Daemon ${s['daemonId']}'}'),
                    subtitle: Text([
                      'Zone configs: ${s['zoneConfigsCount'] ?? 'n/a'}',
                      'distinct: ${s['distinctZonesCount'] ?? 'n/a'}',
                      'builtin: ${s['builtinZonesCount'] ?? 'n/a'}',
                      Fmt.dateTime(s['createdAt']),
                      if (s['error'] != null) '${s['error']}',
                    ].join(' · ')),
                    trailing: StatusChip(status, color: color),
                    onTap: s['daemonId'] == null
                        ? null
                        : () => context.push(DaemonDetailScreen(id: storkInt(s['daemonId']))),
                  );
                },
              ),
      ),
    ]);
  }
}

class _ZoneTile extends StatelessWidget {
  const _ZoneTile({required this.zone});
  final Json zone;

  @override
  Widget build(BuildContext context) {
    final lz = storkItems(zone['localZones']);
    final types = lz.map((l) => _zoneType(l['zoneType'])).toSet().join(', ');
    final rpz = lz.any((l) => l['rpz'] == true);
    final t = Theme.of(context);
    return ListTile(
      leading: const Icon(Icons.language),
      title: Text(_unroot(zone['name']), style: monoStyle.copyWith(fontWeight: FontWeight.w600)),
      subtitle: Wrap(spacing: 8, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text(types.isEmpty ? 'no views' : types),
        Text('${lz.length} view${lz.length == 1 ? '' : 's'}', style: t.textTheme.bodySmall),
        _serialWidget(context, zone),
      ]),
      trailing: rpz ? StatusChip('RPZ', color: StatusColors.of(context).ok) : const Icon(Icons.chevron_right),
      onTap: () => context.push(ZoneDetailScreen(id: storkInt(zone['id']))),
    );
  }
}

class _ZoneFilterSheet extends StatefulWidget {
  const _ZoneFilterSheet({required this.initial});
  final _ZoneFilter initial;

  @override
  State<_ZoneFilterSheet> createState() => _ZoneFilterSheetState();
}

class _ZoneFilterSheetState extends State<_ZoneFilterSheet> {
  late final _f = widget.initial;
  late final _serial = TextEditingController(text: _f.serial);

  @override
  void dispose() {
    _serial.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Filter zones', style: t.textTheme.titleMedium),
          const SizedBox(height: 12),
          Text('Zone type', style: t.textTheme.labelLarge),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final z in _zoneTypes)
              FilterChip(
                label: Text(z),
                selected: _f.types.contains(z),
                onSelected: (v) => setState(() => v ? _f.types.add(z) : _f.types.remove(z)),
              ),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Show builtin zones'),
            subtitle: const Text('Applies when no zone type is selected'),
            value: _f.showBuiltin,
            onChanged: _f.types.isNotEmpty ? null : (v) => setState(() => _f.showBuiltin = v),
          ),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<String?>(
                initialValue: _f.zoneClass,
                decoration: const InputDecoration(labelText: 'Class'),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Any')),
                  for (final c in _zoneClasses) DropdownMenuItem(value: c, child: Text(c)),
                ],
                onChanged: (v) => setState(() => _f.zoneClass = v),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButtonFormField<String?>(
                initialValue: _f.daemonName,
                decoration: const InputDecoration(labelText: 'DNS server'),
                items: const [
                  DropdownMenuItem(value: null, child: Text('Any')),
                  DropdownMenuItem(value: 'named', child: Text('BIND 9')),
                  DropdownMenuItem(value: 'pdns', child: Text('PowerDNS')),
                ],
                onChanged: (v) => setState(() => _f.daemonName = v),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          TextField(
            controller: _serial,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Serial'),
            onChanged: (v) => _f.serial = v.trim(),
          ),
          const SizedBox(height: 12),
          Text('Response policy zones', style: t.textTheme.labelLarge),
          const SizedBox(height: 6),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('All')),
              ButtonSegment(value: 1, label: Text('RPZ only')),
              ButtonSegment(value: 2, label: Text('Exclude RPZ')),
            ],
            selected: {_f.rpz == null ? 0 : (_f.rpz! ? 1 : 2)},
            onSelectionChanged: (s) => setState(() => _f.rpz = switch (s.first) { 1 => true, 2 => false, _ => null }),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<String?>(
                initialValue: _f.sortField,
                decoration: const InputDecoration(labelText: 'Sort by'),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Default')),
                  for (final e in _zoneSortFields.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
                ],
                onChanged: (v) => setState(() => _f.sortField = v),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.outlined(
              tooltip: _f.sortDir == 'asc' ? 'Ascending' : 'Descending',
              onPressed: _f.sortField == null
                  ? null
                  : () => setState(() => _f.sortDir = _f.sortDir == 'asc' ? 'desc' : 'asc'),
              icon: Icon(_f.sortDir == 'asc' ? Icons.arrow_upward : Icons.arrow_downward),
            ),
          ]),
          const SizedBox(height: 20),
          Row(children: [
            TextButton(onPressed: () => Navigator.pop(context, _ZoneFilter()), child: const Text('Reset')),
            const Spacer(),
            FilledButton(onPressed: () => Navigator.pop(context, _f), child: const Text('Apply')),
          ]),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Zone detail
// ---------------------------------------------------------------------------

/// A zone and its instances (local zones) per DNS server and view.
class ZoneDetailScreen extends StatelessWidget {
  const ZoneDetailScreen({super.key, required this.id});
  final int id;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Zone')),
        body: AsyncView<Json>(
          loader: () => context.api.getObj('/zone/$id'),
          builder: (context, z, reload) {
            final lz = storkItems(z['localZones']);
            return RefreshIndicator(
              onRefresh: reload,
              child: ListView(padding: const EdgeInsets.all(12), children: [
                ContentWidth(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    SectionCard(
                      title: _unroot(z['name']),
                      trailing: lz.any((l) => l['rpz'] == true)
                          ? StatusChip('RPZ', color: StatusColors.of(context).ok)
                          : null,
                      children: [
                        KV('Name', _unroot(z['name']), mono: true),
                        KV('Reverse name', z['rname'] as String?, mono: true),
                        KV('Serial', null, child: Align(alignment: Alignment.centerLeft, child: _serialWidget(context, z))),
                        KV('DNS views', '${lz.length}'),
                      ],
                    ),
                    SectionHeader('Instances on DNS servers'),
                    if (lz.isEmpty) const EmptyView(text: 'There are no DNS views associated with this zone.'),
                    for (final l in lz) ...[
                      _LocalZoneCard(zone: z, local: l),
                      const SizedBox(height: 8),
                    ],
                  ]),
                ),
              ]),
            );
          },
        ),
      );
}

class _LocalZoneCard extends StatelessWidget {
  const _LocalZoneCard({required this.zone, required this.local});
  final Json zone;
  final Json local;

  @override
  Widget build(BuildContext context) {
    final daemonId = local['daemonId'] == null ? null : storkInt(local['daemonId']);
    final view = '${local['view'] ?? ''}';
    return SectionCard(
      title: '${local['daemonLabel'] ?? 'Daemon $daemonId'} · ${view.isEmpty ? 'no view' : view}',
      trailing: local['rpz'] == true ? StatusChip('RPZ', color: StatusColors.of(context).ok) : null,
      children: [
        KV('Server', null,
            child: Align(
              alignment: Alignment.centerLeft,
              child: daemonId == null
                  ? Text('${local['daemonLabel'] ?? '–'}')
                  : InkWell(
                      onTap: () => context.push(DaemonDetailScreen(id: daemonId)),
                      child: Text('${local['daemonLabel'] ?? 'Daemon $daemonId'}',
                          style: TextStyle(color: Theme.of(context).colorScheme.primary)),
                    ),
            )),
        KV('View', view),
        KV('Serial', '${local['serial'] ?? 0}', mono: true),
        KV('Class', local['zoneClass'] as String?),
        KV('Type', _zoneType(local['zoneType'])),
        KV('Loaded at', Fmt.parseDate(local['loadedAt']) == null ? 'never' : Fmt.dateTime(local['loadedAt'])),
        KV('RPZ', local['rpz'] == true ? 'Yes' : 'No'),
        if (daemonId != null && view.isNotEmpty) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              onPressed: () => context.push(_ZoneRecordsScreen(
                daemonId: daemonId,
                viewName: view,
                zoneId: storkInt(zone['id']),
                title: '${_unroot(zone['name'])} · ${local['daemonLabel'] ?? ''}',
              )),
              icon: const Icon(Icons.list_alt),
              label: const Text('Resource records'),
            ),
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Zone resource records (webui `zone-viewer`)
// ---------------------------------------------------------------------------

class _ZoneRecordsScreen extends StatefulWidget {
  const _ZoneRecordsScreen({required this.daemonId, required this.viewName, required this.zoneId, required this.title});
  final int daemonId;
  final String viewName;
  final int zoneId;
  final String title;

  @override
  State<_ZoneRecordsScreen> createState() => _ZoneRecordsScreenState();
}

class _ZoneRecordsScreenState extends State<_ZoneRecordsScreen> {
  final _listKey = GlobalKey<PagedListState>();
  String _text = '';
  Set<String> _types = {};
  Object? _transferAt;
  int? _total;

  String get _path =>
      '/daemons/${widget.daemonId}/${Uri.encodeComponent(widget.viewName)}/zones/${widget.zoneId}/rrs';

  Map<String, Object?> _query(int start, int limit) => {
        'start': start,
        'limit': limit,
        'rrType': _types.isEmpty ? null : _types.toList(),
        'text': _text.isEmpty ? null : _text,
      };

  void _reload() => _listKey.currentState?.refresh();

  void _apply(Json j) {
    final total = (j['total'] as num?)?.toInt();
    if (mounted && (_transferAt != j['zoneTransferAt'] || _total != total)) {
      setState(() {
        _transferAt = j['zoneTransferAt'];
        _total = total;
      });
    }
  }

  Future<void> _refreshFromServer() async {
    final api = context.api;
    final ok = await runBusy(context, () async {
      final r = await api.put('$_path/cache', query: _query(0, 1));
      if (r is Json) _apply(r);
      return true;
    }, success: 'Zone contents refreshed from the DNS server.');
    if (ok == true) _reload();
  }

  Future<void> _pickTypes() async {
    final r = await showModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _RRTypeSheet(initial: {..._types}),
    );
    if (r == null) return;
    setState(() => _types = r);
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final api = context.api;
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Filter by type',
            onPressed: _pickTypes,
            icon: Badge(isLabelVisible: _types.isNotEmpty, label: Text('${_types.length}'), child: const Icon(Icons.filter_list)),
          ),
          IconButton(
            tooltip: 'Refresh from server (zone transfer)',
            onPressed: _refreshFromServer,
            icon: const Icon(Icons.cloud_sync_outlined),
          ),
        ],
      ),
      body: ContentWidth(
        child: PagedList(
          key: _listKey,
          separated: false,
          pageSize: 100,
          emptyText: _text.isEmpty && _types.isEmpty ? 'No resource records cached for this zone.' : 'No records match the filter.',
          header: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            SearchField(
              hint: 'Record name or data',
              initial: _text,
              onChanged: (q) {
                setState(() => _text = q);
                _reload();
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
              child: Row(children: [
                Expanded(
                  child: Text(
                    [
                      'Cached from DNS server: ${Fmt.parseDate(_transferAt) == null ? 'never' : Fmt.dateTime(_transferAt)}',
                      if (_total != null) '${Fmt.count(_total)} record${_total == 1 ? '' : 's'}',
                      if (_types.isNotEmpty) 'types: ${_types.join(', ')}',
                    ].join(' · '),
                    style: t.textTheme.bodySmall,
                  ),
                ),
                TextButton.icon(
                  onPressed: _refreshFromServer,
                  icon: const Icon(Icons.sync, size: 18),
                  label: const Text('Refresh from server'),
                ),
              ]),
            ),
            const Divider(),
          ]),
          fetch: (start, limit) async {
            final j = await api.get(_path, _query(start, limit));
            if (j is Json) _apply(j);
            return ApiPage.from(j);
          },
          itemBuilder: (context, rr) => _RRRow(rr: rr),
        ),
      ),
    );
  }
}

class _RRRow extends StatelessWidget {
  const _RRRow({required this.rr});
  final Json rr;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final muted = monoStyle.copyWith(color: t.colorScheme.onSurfaceVariant, fontSize: 12.5);
    final line = '${rr['name'] ?? ''}\t${rr['ttl'] ?? ''}\t${rr['rrClass'] ?? ''}\t${rr['rrType'] ?? ''}\t${rr['data'] ?? ''}';
    return InkWell(
      onLongPress: () => copyToClipboard(context, line),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        child: Text.rich(
          TextSpan(style: monoStyle.copyWith(fontSize: 12.5, color: t.colorScheme.onSurface), children: [
            TextSpan(text: '${rr['name'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600)),
            TextSpan(text: '  ${rr['ttl'] ?? ''}  ${rr['rrClass'] ?? ''}  ', style: muted),
            TextSpan(text: '${rr['rrType'] ?? ''}', style: TextStyle(color: t.colorScheme.primary, fontWeight: FontWeight.w600)),
            TextSpan(text: '  ${rr['data'] ?? ''}'),
          ]),
        ),
      ),
    );
  }
}

class _RRTypeSheet extends StatefulWidget {
  const _RRTypeSheet({required this.initial});
  final Set<String> initial;

  @override
  State<_RRTypeSheet> createState() => _RRTypeSheetState();
}

class _RRTypeSheetState extends State<_RRTypeSheet> {
  late final _sel = widget.initial;

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Record types', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final ty in _rrTypes)
                FilterChip(
                  label: Text(ty),
                  selected: _sel.contains(ty),
                  onSelected: (v) => setState(() => v ? _sel.add(ty) : _sel.remove(ty)),
                ),
            ]),
            const SizedBox(height: 20),
            Row(children: [
              TextButton(onPressed: () => Navigator.pop(context, <String>{}), child: const Text('Clear')),
              const Spacer(),
              FilledButton(onPressed: () => Navigator.pop(context, _sel), child: const Text('Apply')),
            ]),
          ]),
        ),
      );
}

// ---------------------------------------------------------------------------
// Zone transfers (webui `zone-transfers-page`)
// ---------------------------------------------------------------------------

const _transferStatuses = ['started', 'completed', 'up-to-date', 'failed', 'message'];
const _transferSortFields = {
  'started_at': 'Started at',
  'duration': 'Duration',
  'bytes_per_second': 'Bytes per second',
  'status': 'Status',
};

class _TransferFilter {
  Set<String> statuses = {};
  bool includeLocal = false;
  String serial = '';
  String? sortField;
  String sortDir = 'desc';

  _TransferFilter copy() => _TransferFilter()
    ..statuses = {...statuses}
    ..includeLocal = includeLocal
    ..serial = serial
    ..sortField = sortField
    ..sortDir = sortDir;

  int get activeCount =>
      [statuses.isNotEmpty, includeLocal, serial.isNotEmpty, sortField != null].where((e) => e).length;
}

(Color, IconData) _transferStatusLook(BuildContext context, Object? status) {
  final c = StatusColors.of(context);
  return switch (status) {
    'completed' => (c.ok, Icons.check_circle),
    'up-to-date' => (c.ok, Icons.check_circle_outline),
    'failed' => (c.error, Icons.error),
    'started' => (Theme.of(context).colorScheme.primary, Icons.sync),
    _ => (c.muted, Icons.info_outline),
  };
}

String _bytesPerSecond(Object? v) => v == null ? 'N/A' : '${Fmt.bytes(v as num)}/s';

/// History of zone transfers observed by the Stork agents.
class ZoneTransfersScreen extends StatefulWidget {
  const ZoneTransfersScreen({super.key});

  @override
  State<ZoneTransfersScreen> createState() => _ZoneTransfersScreenState();
}

class _ZoneTransfersScreenState extends State<ZoneTransfersScreen> {
  final _listKey = GlobalKey<PagedListState>();
  String _text = '';
  final _filter = _TransferFilter();
  int? _total;

  void _reload() {
    setState(() => _total = null);
    _listKey.currentState?.refresh();
  }

  Future<void> _openFilters() async {
    final f = await showModalBottomSheet<_TransferFilter>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _TransferFilterSheet(initial: _filter.copy()),
    );
    if (f == null) return;
    setState(() {
      _filter
        ..statuses = f.statuses
        ..includeLocal = f.includeLocal
        ..serial = f.serial
        ..sortField = f.sortField
        ..sortDir = f.sortDir;
    });
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final api = context.api;
    final active = _filter.activeCount;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Zone transfers'),
        actions: [
          IconButton(
            tooltip: 'Filter and sort',
            onPressed: _openFilters,
            icon: Badge(isLabelVisible: active > 0, label: Text('$active'), child: const Icon(Icons.filter_list)),
          ),
        ],
      ),
      body: ContentWidth(
        child: PagedList(
          key: _listKey,
          emptyText: _text.isEmpty && active == 0
              ? 'No zone transfers were recorded by the Stork server.'
              : 'No zone transfers match the filter.',
          header: Column(mainAxisSize: MainAxisSize.min, children: [
            SearchField(
              hint: 'Zone, view, primary or secondary',
              initial: _text,
              onChanged: (q) {
                setState(() => _text = q);
                _reload();
              },
            ),
            if (_total != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('${Fmt.count(_total)} zone transfer${_total == 1 ? '' : 's'}',
                      style: Theme.of(context).textTheme.bodySmall),
                ),
              ),
          ]),
          fetch: (start, limit) async {
            final p = ApiPage.from(await api.get('/zone-transfer-states', {
              'start': start,
              'limit': limit,
              'text': _text.isEmpty ? null : _text,
              'status': _filter.statuses.isEmpty ? null : _filter.statuses.toList(),
              'serial': _filter.serial.isEmpty ? null : _filter.serial,
              'includeLocal': _filter.includeLocal ? true : null,
              'sortField': _filter.sortField,
              'sortDir': _filter.sortField == null ? null : _filter.sortDir,
            }));
            if (mounted && _total != p.total) setState(() => _total = p.total);
            return p;
          },
          itemBuilder: (context, x) => _TransferTile(transfer: x),
        ),
      ),
    );
  }
}

class _TransferTile extends StatelessWidget {
  const _TransferTile({required this.transfer});
  final Json transfer;

  @override
  Widget build(BuildContext context) {
    final x = transfer;
    final (color, icon) = _transferStatusLook(context, x['status']);
    final view = '${x['viewName'] ?? ''}';
    return ListTile(
      leading: Icon(icon, color: color),
      title: Text('${_unroot(x['zoneName'])}${view.isEmpty ? '' : ' · $view'}', overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          '${x['server'] ?? '?'} → ${x['client'] ?? '?'}',
          [
            Fmt.dateTime(x['startedAt']),
            _goDuration(x['duration']),
            _bytesPerSecond(x['bytesPerSecond']),
          ].join(' · '),
          if (x['status'] == 'failed' && '${x['message'] ?? ''}'.isNotEmpty) '${x['message']}',
        ].join('\n'),
      ),
      isThreeLine: true,
      trailing: StatusChip('${x['status'] ?? 'unknown'}', color: color),
      onTap: () => context.push(_TransferDetailScreen(transfer: x)),
    );
  }
}

class _TransferDetailScreen extends StatelessWidget {
  const _TransferDetailScreen({required this.transfer});
  final Json transfer;

  Widget _machine(BuildContext context, String label, Object? address, Object? id, bool local) {
    final mid = id == null ? null : storkInt(id);
    final text = '${address ?? '(unknown)'}';
    return KV(label, text,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            mid == null || mid == 0
                ? Text(text, style: monoStyle)
                : InkWell(
                    onTap: () => context.push(MachineDetailScreen(id: mid)),
                    child: Text(text, style: monoStyle.copyWith(color: Theme.of(context).colorScheme.primary)),
                  ),
            if (local) StatusChip('local', color: StatusColors.of(context).ok),
          ]),
        ));
  }

  @override
  Widget build(BuildContext context) {
    final x = transfer;
    final (color, icon) = _transferStatusLook(context, x['status']);
    final local = x['local'] == true;
    return Scaffold(
      appBar: AppBar(title: const Text('Zone transfer')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        ContentWidth(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SectionCard(
              title: _unroot(x['zoneName']),
              trailing: StatusChip('${x['status'] ?? 'unknown'}', color: color, icon: icon),
              children: [
                KV('Zone', _unroot(x['zoneName']), mono: true),
                KV('View', '${x['viewName'] ?? ''}'.isEmpty ? 'N/A' : '${x['viewName']}'),
                KV('Serial', x['serial'] == null ? 'N/A' : '${x['serial']}', mono: true),
                _machine(context, 'Primary', x['server'], x['serverMachineID'], false),
                _machine(context, 'Secondary', x['client'], x['clientMachineID'], local),
              ],
            ),
            const SizedBox(height: 8),
            SectionCard(title: 'Transfer', children: [
              KV('Created at', Fmt.dateTime(x['createdAt'])),
              KV('Started at', Fmt.dateTime(x['startedAt'])),
              KV('Completed at', Fmt.dateTime(x['completedAt'])),
              KV('Duration', _goDuration(x['duration'])),
              KV('Throughput', _bytesPerSecond(x['bytesPerSecond'])),
              KV('Messages', '${x['messagesCount'] ?? 0}'),
              KV('Records', '${x['recordsCount'] ?? 0}'),
              KV('Bytes', '${x['bytesCount'] ?? 0}'),
              KV('Message', '${x['message'] ?? ''}'.isEmpty ? 'N/A' : '${x['message']}'),
            ]),
          ]),
        ),
      ]),
    );
  }
}

class _TransferFilterSheet extends StatefulWidget {
  const _TransferFilterSheet({required this.initial});
  final _TransferFilter initial;

  @override
  State<_TransferFilterSheet> createState() => _TransferFilterSheetState();
}

class _TransferFilterSheetState extends State<_TransferFilterSheet> {
  late final _f = widget.initial;
  late final _serial = TextEditingController(text: _f.serial);

  @override
  void dispose() {
    _serial.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Filter zone transfers', style: t.textTheme.titleMedium),
          const SizedBox(height: 12),
          Text('Status', style: t.textTheme.labelLarge),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final s in _transferStatuses)
              FilterChip(
                label: Text(s),
                selected: _f.statuses.contains(s),
                onSelected: (v) => setState(() => v ? _f.statuses.add(s) : _f.statuses.remove(s)),
              ),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Include local transfers'),
            subtitle: const Text('Transfers between servers on the same machine'),
            value: _f.includeLocal,
            onChanged: (v) => setState(() => _f.includeLocal = v),
          ),
          TextField(
            controller: _serial,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Serial'),
            onChanged: (v) => _f.serial = v.trim(),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<String?>(
                initialValue: _f.sortField,
                decoration: const InputDecoration(labelText: 'Sort by'),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Default')),
                  for (final e in _transferSortFields.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
                ],
                onChanged: (v) => setState(() => _f.sortField = v),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.outlined(
              tooltip: _f.sortDir == 'asc' ? 'Ascending' : 'Descending',
              onPressed: _f.sortField == null
                  ? null
                  : () => setState(() => _f.sortDir = _f.sortDir == 'asc' ? 'desc' : 'asc'),
              icon: Icon(_f.sortDir == 'asc' ? Icons.arrow_upward : Icons.arrow_downward),
            ),
          ]),
          const SizedBox(height: 20),
          Row(children: [
            TextButton(onPressed: () => Navigator.pop(context, _TransferFilter()), child: const Text('Reset')),
            const Spacer(),
            FilledButton(onPressed: () => Navigator.pop(context, _f), child: const Text('Apply')),
          ]),
        ]),
      ),
    );
  }
}

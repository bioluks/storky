import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show storkInt, storkItems;
import 'hosts_screen.dart' show HostDetailScreen;

// ---------------------------------------------------------------------------
// Migration status helpers (mirror `config-migration-tab`)
// ---------------------------------------------------------------------------

enum _MState { running, canceling, completed, failed }

_MState _state(Json m) {
  final ended = Fmt.parseDate(m['endDate']) != null;
  if (!ended) return m['canceling'] == true ? _MState.canceling : _MState.running;
  return '${m['generalError'] ?? ''}'.isNotEmpty ? _MState.failed : _MState.completed;
}

bool _isRunning(Json m) => Fmt.parseDate(m['endDate']) == null;

Widget _stateChip(BuildContext context, _MState s) => switch (s) {
      _MState.running => StatusChip('Running', color: Theme.of(context).colorScheme.primary, icon: Icons.sync),
      _MState.canceling => StatusChip.warn(context, 'Canceling'),
      _MState.completed => StatusChip.ok(context, 'Completed'),
      _MState.failed => StatusChip.error(context, 'Failed'),
    };

double _progress(Json m) {
  final total = storkInt(m['totalItemsCount']);
  if (total <= 0) return 0;
  return (storkInt(m['processedItemsCount']) / total).clamp(0, 1).toDouble();
}

int _errorCount(Json m) => storkInt((m['errors'] as Json?)?['total']);

/// Go `time.Duration` string ("1h2m3.5s", "250ms") → seconds.
num? _goDuration(Object? v) {
  if (v is num) return v / 1e9;
  if (v is! String || v.isEmpty) return null;
  var total = 0.0;
  var matched = false;
  for (final m in RegExp(r'([\d.]+)(h|ms|us|µs|ns|m|s)').allMatches(v)) {
    final n = double.tryParse(m.group(1)!) ?? 0;
    matched = true;
    total += switch (m.group(2)) {
      'h' => n * 3600,
      'm' => n * 60,
      's' => n,
      'ms' => n / 1e3,
      'us' || 'µs' => n / 1e6,
      _ => n / 1e9,
    };
  }
  return matched ? total : null;
}

String _durationText(Object? v) {
  final s = _goDuration(v);
  if (s == null) return '–';
  if (s < 1) return '< 1 s';
  return Fmt.duration(s);
}

Future<bool> _cancelMigration(BuildContext context, Json m) async {
  final ok = await confirm(context,
      title: 'Cancel migration ${m['id']}?',
      message: 'The migration is stopped in the background. Hosts already migrated stay in the host database.',
      action: 'Cancel migration');
  if (!ok || !context.mounted) return false;
  final api = context.api;
  final r = await runBusy(context, () async {
    await api.put('/migrations/${m['id']}');
    return true;
  }, success: 'Migration cancel requested');
  return r == true;
}

// ---------------------------------------------------------------------------
// Migrations list
// ---------------------------------------------------------------------------

/// Config migrations (mirrors the web `config-migration-table`): status,
/// progress, cancel, clear finished, and starting a host reservation
/// migration.
class MigrationsScreen extends StatefulWidget {
  const MigrationsScreen({super.key});

  @override
  State<MigrationsScreen> createState() => _MigrationsScreenState();
}

class _MigrationsScreenState extends State<MigrationsScreen> {
  final _view = GlobalKey<AsyncViewState<List<Json>>>();
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _reload() async => _view.currentState?.reload();

  /// Polls every 3 s while any migration is running.
  void _schedule(List<Json> items) {
    final running = items.any(_isRunning);
    if (running && _timer == null) {
      _timer = Timer.periodic(const Duration(seconds: 3), (_) => _view.currentState?.reload(silent: true));
    } else if (!running && _timer != null) {
      _timer!.cancel();
      _timer = null;
    }
  }

  Future<List<Json>> _load() async {
    final r = await context.api.getObj('/migrations', {'start': 0, 'limit': 1000});
    final items = storkItems(r['items'])..sort((a, b) => storkInt(b['id']).compareTo(storkInt(a['id'])));
    _schedule(items);
    return items;
  }

  Future<void> _clearFinished() async {
    final ok = await confirm(context,
        title: 'Clear finished migrations?',
        message: 'Removes all finished migrations from the list. Running migrations are kept.',
        action: 'Clear');
    if (!ok || !mounted) return;
    final api = context.api;
    final r = await runBusy(context, () async {
      await api.delete('/migrations/finished');
      return true;
    }, success: 'Finished migrations cleared');
    if (r == true) _reload();
  }

  Future<void> _start() async {
    final m = await showAdaptivePanel<Json>(context, const _HostsMigrationSheet());
    if (m == null || !mounted) return;
    await _reload();
    if (mounted) _openDetail(m);
  }

  void _openDetail(Json m) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => FractionallySizedBox(heightFactor: 0.85, child: _MigrationSheet(initial: m, onChanged: _reload)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Migrations'),
        actions: [
          if (s.canWrite)
            IconButton(tooltip: 'Clear finished migrations', icon: const Icon(Icons.delete_sweep_outlined), onPressed: _clearFinished),
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _reload),
          if (isDesktop(context) && s.canWrite)
            DesktopToolbarAction(onPressed: _start, icon: Icons.move_up, label: 'Migrate hosts'),
        ],
      ),
      floatingActionButton: s.canWrite && !isDesktop(context)
          ? FloatingActionButton.extended(
              onPressed: _start,
              icon: const Icon(Icons.move_up),
              label: const Text('Migrate host reservations'),
            )
          : null,
      body: AsyncView<List<Json>>(
        key: _view,
        loader: _load,
        builder: (context, items, reload) => RefreshIndicator(
          onRefresh: reload,
          child: ContentWidth(
            child: items.isEmpty
                ? ListView(children: const [
                    SizedBox(
                      height: 360,
                      child: EmptyView(
                        icon: Icons.move_up,
                        text: 'No migrations found.\n\nA migration moves host reservations from Kea configuration files '
                            'into the host database.',
                      ),
                    ),
                  ])
                : ListView.separated(
                    padding: const EdgeInsets.only(bottom: 88),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const Divider(indent: 16),
                    itemBuilder: (context, i) => _MigrationTile(
                      m: items[i],
                      canWrite: s.canWrite,
                      onTap: () => _openDetail(items[i]),
                      onCancel: () async {
                        if (await _cancelMigration(context, items[i])) _reload();
                      },
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _MigrationTile extends StatelessWidget {
  const _MigrationTile({required this.m, required this.canWrite, required this.onTap, required this.onCancel});
  final Json m;
  final bool canWrite;
  final VoidCallback onTap;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final st = _state(m);
    final errors = _errorCount(m);
    final p = _progress(m);
    return ListTile(
      onTap: onTap,
      title: Row(children: [
        Text('Migration ${m['id']}', style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(width: 8),
        _stateChip(context, st),
        if (errors > 0) ...[const SizedBox(width: 6), StatusChip.error(context, '$errors error${errors == 1 ? '' : 's'}')],
      ]),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: p,
                minHeight: 6,
                color: st == _MState.failed ? StatusColors.of(context).error : null,
                backgroundColor: t.colorScheme.surfaceContainerHigh,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text('${(p * 100).round()}%  ${storkInt(m['processedItemsCount'])}/${storkInt(m['totalItemsCount'])}',
              style: t.textTheme.bodySmall),
        ]),
        const SizedBox(height: 4),
        Text(
          [
            'Started ${Fmt.dateTime(m['startDate'])}',
            'elapsed ${_durationText(m['elapsedTime'])}',
            if (st == _MState.running) 'left ${_durationText(m['estimatedLeftTime'])}',
          ].join(' · '),
          style: t.textTheme.bodySmall,
        ),
        if ('${m['generalError'] ?? ''}'.isNotEmpty)
          Text('${m['generalError']}', style: t.textTheme.bodySmall?.copyWith(color: StatusColors.of(context).error)),
      ]),
      trailing: canWrite && st == _MState.running
          ? IconButton(tooltip: 'Cancel migration', icon: const Icon(Icons.cancel_outlined), onPressed: onCancel)
          : const Icon(Icons.chevron_right),
    );
  }
}

// ---------------------------------------------------------------------------
// Migration detail sheet (mirrors `config-migration-tab`)
// ---------------------------------------------------------------------------

class _MigrationSheet extends StatefulWidget {
  const _MigrationSheet({required this.initial, required this.onChanged});
  final Json initial;
  final Future<void> Function() onChanged;

  @override
  State<_MigrationSheet> createState() => _MigrationSheetState();
}

class _MigrationSheetState extends State<_MigrationSheet> {
  late Json _m = widget.initial;
  Timer? _timer;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (_isRunning(_m)) _refresh();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final m = await context.api.getObj('/migrations/${_m['id']}');
      if (!mounted) return;
      setState(() {
        _m = m;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _cancel() async {
    if (await _cancelMigration(context, _m)) {
      await _refresh();
      widget.onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = context.session;
    final m = _m;
    final st = _state(m);
    final errors = storkItems((m['errors'] as Json?)?['items']);
    final errTotal = _errorCount(m);
    final general = '${m['generalError'] ?? ''}';
    final errColor = StatusColors.of(context).error;
    return ListView(padding: const EdgeInsets.fromLTRB(8, 0, 8, 24), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        child: Row(children: [
          Expanded(child: Text('Migration ${m['id']}', style: t.textTheme.titleLarge)),
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _refresh),
        ]),
      ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text('Refresh failed: $_error', style: TextStyle(color: errColor)),
        ),
      SectionCard(title: 'Status', children: [
        KV('Status', null, child: Align(alignment: Alignment.centerLeft, child: _stateChip(context, st))),
        if (general.isNotEmpty) KV('General error', general),
        if (errTotal > 0)
          KV('Errors', null, child: Align(alignment: Alignment.centerLeft, child: StatusChip.error(context, '$errTotal errors'))),
        KV('Progress', null,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: UtilizationBar(_progress(m) * 100, compact: false),
            )),
        KV('Entities', '${storkInt(m['processedItemsCount'])} / ${storkInt(m['totalItemsCount'])}'),
        KV('Start date', Fmt.dateTime(m['startDate'])),
        if (Fmt.parseDate(m['endDate']) != null) KV('End date', Fmt.dateTime(m['endDate'])),
        KV('Duration', _durationText(m['elapsedTime'])),
        if (st == _MState.running) KV('Estimated left', _durationText(m['estimatedLeftTime'])),
        KV('Started by', '${m['authorLogin'] ?? ''}${m['authorId'] != null ? ' [${m['authorId']}]' : ''}'),
        if (s.canWrite && st == _MState.running)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: t.colorScheme.error),
                onPressed: _cancel,
                icon: const Icon(Icons.cancel_outlined),
                label: const Text('Cancel migration'),
              ),
            ),
          ),
      ]),
      if (errTotal > 0)
        SectionCard(
          title: 'Errors',
          padding: false,
          children: [
            if (errors.isEmpty) const ListTile(dense: true, title: Text('No error details available')),
            for (final e in errors)
              ListTile(
                dense: true,
                leading: Icon(e['causeEntity'] == 'host' ? Icons.badge_outlined : Icons.error_outline, color: errColor),
                title: Text(
                  e['causeEntity'] == 'host'
                      ? 'Host ${e['label'] ?? ''} [${e['id']}]'
                      : '${e['causeEntity'] ?? 'entity'} [${e['id']}] ${e['label'] ?? ''}',
                ),
                subtitle: Text('${e['error'] ?? ''}', style: TextStyle(color: errColor)),
                trailing: e['causeEntity'] == 'host' && e['id'] != null ? const Icon(Icons.chevron_right) : null,
                onTap: e['causeEntity'] == 'host' && e['id'] != null
                    ? () => context.push(HostDetailScreen(id: storkInt(e['id'])))
                    : null,
                onLongPress: () => copyToClipboard(context, '${e['error'] ?? ''}'),
              ),
            if (errTotal > errors.length)
              ListTile(dense: true, title: Text('${errTotal - errors.length} more error(s) not shown')),
          ],
        ),
    ]);
  }
}

// ---------------------------------------------------------------------------
// Start a host reservations migration
// ---------------------------------------------------------------------------

class _HostsMigrationSheet extends StatefulWidget {
  const _HostsMigrationSheet();

  @override
  State<_HostsMigrationSheet> createState() => _HostsMigrationSheetState();
}

class _HostsMigrationSheetState extends State<_HostsMigrationSheet> {
  List<Json>? _daemons;
  List<Json>? _subnets;
  Object? _loadError;
  int? _daemonId;
  int? _subnetId;
  bool? _global;
  final _text = TextEditingController();
  Timer? _debounce;
  int? _count;
  bool _counting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = context.api;
    try {
      final r = await Future.wait([
        api.getObj('/daemons', {'start': 0, 'limit': 1000}),
        api.getObj('/subnets', {'start': 0, 'limit': 1000}),
      ]);
      if (!mounted) return;
      setState(() {
        _daemons = storkItems(r[0]['items']).where((d) => d['name'] == 'dhcp4' || d['name'] == 'dhcp6').toList();
        _subnets = storkItems(r[1]['items']);
      });
      _recount();
    } catch (e) {
      if (mounted) setState(() => _loadError = e);
    }
  }

  Map<String, Object?> get _query => {
        'daemonId': _daemonId,
        'subnetId': _subnetId,
        'text': _text.text.trim().isEmpty ? null : _text.text.trim(),
        'global': _global,
      };

  /// Number of hosts matched by the filter (non-conflicted, like the web UI).
  Future<void> _recount() async {
    setState(() => _counting = true);
    try {
      final r = await context.api.getObj('/hosts', {..._query, 'conflict': false, 'start': 0, 'limit': 1});
      if (mounted) {
        setState(() {
          _count = storkInt(r['total']);
          _counting = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _count = null;
          _counting = false;
        });
      }
    }
  }

  List<(String, String)> get _filterEntries => [
        if (_daemonId != null)
          ('Daemon', '${_daemons?.firstWhere((d) => storkInt(d['id']) == _daemonId, orElse: () => const {})['label'] ?? _daemonId}'),
        if (_subnetId != null)
          ('Subnet', '${_subnets?.firstWhere((s) => storkInt(s['id']) == _subnetId, orElse: () => const {})['subnet'] ?? _subnetId}'),
        if (_text.text.trim().isNotEmpty) ('Text', _text.text.trim()),
        if (_global != null) ('Global', _global! ? 'global reservations only' : 'subnet reservations only'),
        ('Conflict', 'false'),
      ];

  Future<void> _submit() async {
    final count = _count;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded),
        title: const Text('Migrate host reservations to database'),
        content: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            const Text('Are you sure you want to migrate host reservations to the database?'),
            const SizedBox(height: 10),
            const Text(
              'You are about to migrate host reservations defined in a configuration file to a database ("host backend"). '
              'After the migration, hosts will be deleted from your configuration file and will be kept in the database only. '
              'All the hosts selected by the filter will be considered. Those that can\'t be migrated (e.g. because they\'re '
              'already in a database or are in a conflicted state) will be skipped. The migration is not instantaneous and '
              'will take some time.',
            ),
            const SizedBox(height: 10),
            Text(count == null
                ? 'The hosts are selected by the following filter:'
                : 'The number of hosts to be migrated is $count. They are selected by the following filter:'),
            const SizedBox(height: 6),
            for (final (k, v) in _filterEntries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 1),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 80, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w700))),
                  Expanded(child: Text(v)),
                ]),
              ),
            const SizedBox(height: 10),
            const Text(
              'This operation will lock the related daemons for modifications. During the migration, the Stork server will '
              'not synchronize the Kea data (i.e., the Kea configuration, subnets, shared networks, host reservations).',
            ),
            const SizedBox(height: 10),
            const Text('The migration can be canceled at any time.'),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Migrate')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final api = context.api;
    final q = _query;
    final r = await runBusy(context, () async => await api.post('/migrations/hosts', query: q), success: 'Migration started');
    if (r is Json && mounted) Navigator.pop(context, r);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    if (_loadError != null) {
      return SizedBox(height: 280, child: ErrorView(error: _loadError, onRetry: () {
        setState(() => _loadError = null);
        _load();
      }));
    }
    if (_daemons == null) {
      return const SizedBox(height: 240, child: Center(child: CircularProgressIndicator()));
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + bottom),
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text('Migrate host reservations', style: t.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text('Moves host reservations from the Kea configuration files into the host database. '
              'Choose which reservations to migrate; leave a filter empty to include everything.',
              style: t.textTheme.bodySmall),
          const SizedBox(height: 16),
          DropdownButtonFormField<int?>(
            initialValue: _daemonId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Daemon'),
            items: [
              const DropdownMenuItem(value: null, child: Text('All daemons')),
              for (final d in _daemons!)
                DropdownMenuItem(value: storkInt(d['id']), child: Text('${d['label'] ?? d['id']}', overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) {
              setState(() => _daemonId = v);
              _recount();
            },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int?>(
            initialValue: _subnetId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Subnet'),
            items: [
              const DropdownMenuItem(value: null, child: Text('All subnets')),
              for (final s in _subnets!)
                DropdownMenuItem(value: storkInt(s['id']), child: Text('${s['subnet']}', style: monoStyle)),
            ],
            onChanged: (v) {
              setState(() => _subnetId = v);
              _recount();
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _text,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Text', hintText: 'Hostname, address or identifier'),
            onChanged: (_) {
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 400), _recount);
              setState(() {});
            },
          ),
          const SizedBox(height: 12),
          Text('Scope', style: t.textTheme.labelLarge),
          const SizedBox(height: 6),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('Both')),
              ButtonSegment(value: 1, label: Text('Global')),
              ButtonSegment(value: 2, label: Text('In subnets')),
            ],
            selected: {_global == null ? 0 : (_global! ? 1 : 2)},
            onSelectionChanged: (s) {
              setState(() => _global = switch (s.first) { 1 => true, 2 => false, _ => null });
              _recount();
            },
          ),
          const SizedBox(height: 16),
          Row(children: [
            Icon(Icons.info_outline, size: 18, color: t.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _counting
                    ? 'Counting matching hosts…'
                    : _count == null
                        ? 'Could not count the matching hosts.'
                        : '$_count host reservation${_count == 1 ? '' : 's'} match the filter (conflicted hosts are skipped).',
                style: t.textTheme.bodySmall,
              ),
            ),
          ]),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _count == 0 ? null : _submit,
              icon: const Icon(Icons.move_up),
              label: const Text('Migrate…'),
            ),
          ]),
        ]),
      ),
    );
  }
}

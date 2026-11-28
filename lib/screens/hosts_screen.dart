import 'dart:convert';
import 'dart:io' show InternetAddress, InternetAddressType;

import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart';
import 'leases_screen.dart';
import 'scan_mac.dart';
import 'shell.dart';
import 'subnets_screen.dart';

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

List<Json> _list(Object? v) => ((v as List?) ?? const []).cast<Json>();

int? _int(Object? v) => (v as num?)?.toInt();

bool _filled(Object? v) => v != null && '$v'.isNotEmpty;

/// Identifier types shown as hex by default (others as text when printable),
/// like the web UI's `app-identifier`.
const _hexIdTypes = {'hw-address', 'duid', 'client-id'};

/// Printable ASCII text of a colon-separated hex identifier, or null.
String? _hexToText(String hex) {
  final parts = hex.split(RegExp(r'[:\s]'));
  final codes = <int>[];
  for (final p in parts) {
    if (p.isEmpty) continue;
    final c = int.tryParse(p, radix: 16);
    if (c == null || c < 0x20 || c > 0x7e) return null;
    codes.add(c);
  }
  return codes.isEmpty ? null : String.fromCharCodes(codes);
}

String _textToHex(String s) => s.codeUnits.map((c) => c.toRadixString(16).padLeft(2, '0')).join(':');

String _idDisplay(Json id) {
  final hex = '${id['idHexValue'] ?? ''}';
  if (_hexIdTypes.contains(id['idType'])) return hex;
  final text = _hexToText(hex);
  return text != null ? "'$text'" : hex;
}

List<String> _reservations(Json h) => [
      for (final r in _list(h['addressReservations'])) '${r['address']}',
      for (final r in _list(h['prefixReservations'])) '${r['address']}',
    ];

/// Data source label as the web UI shows it ("config" / "host_cmds").
Widget _dataSourceChip(BuildContext context, Object? ds) => switch (ds) {
      'config' => StatusChip('config', color: StatusColors.of(context).muted, icon: Icons.description_outlined),
      'api' => StatusChip('host_cmds', color: Theme.of(context).colorScheme.primary, icon: Icons.storage_outlined),
      _ => StatusChip.muted(context, '${ds ?? '?'}'),
    };

List<String> _sortedStrings(Object? v) => [for (final e in (v as List?) ?? const []) '$e']..sort();

bool _differentLocalHostData(List<Json> lhs) {
  if (lhs.length <= 1) return false;
  final ref = lhs.first;
  final refClasses = _sortedStrings(ref['clientClasses']).join('\n');
  final refIps = [for (final r in _list(ref['ipReservations'])) '${r['address']}']..sort();
  for (final lh in lhs.skip(1)) {
    if (lh['optionsHash'] != ref['optionsHash']) return true;
    if (_sortedStrings(lh['clientClasses']).join('\n') != refClasses) return true;
    if (lh['nextServer'] != ref['nextServer'] ||
        lh['serverHostname'] != ref['serverHostname'] ||
        lh['bootFileName'] != ref['bootFileName']) {
      return true;
    }
    if (lh['hostname'] != ref['hostname']) return true;
    final ips = [for (final r in _list(lh['ipReservations'])) '${r['address']}']..sort();
    if (ips.join(',') != refIps.join(',')) return true;
  }
  return false;
}

/// Local hosts grouped by daemon (one daemon may hold the same host in both
/// its config file and its host database).
Map<int, List<Json>> _byDaemon(List<Json> lhs) {
  final m = <int, List<Json>>{};
  for (final lh in lhs) {
    m.putIfAbsent(_int(lh['daemonId']) ?? 0, () => []).add(lh);
  }
  return m;
}

/// 'conflict' | 'duplicate' | null for the local hosts of one daemon.
String? _localHostsState(List<Json> lhs) {
  if (lhs.length <= 1) return null;
  return _differentLocalHostData(lhs) ? 'conflict' : 'duplicate';
}

Widget? _stateChip(BuildContext context, String? state) => switch (state) {
      'conflict' => StatusChip.error(context, 'conflict'),
      'duplicate' => StatusChip.warn(context, 'duplicate'),
      _ => null,
    };

// ---------------------------------------------------------------------------
// DHCP option definitions (subset of Kea's standard options)
// ---------------------------------------------------------------------------

class _OptDef {
  const _OptDef(this.name, this.type, {this.array = false});
  final String name;
  final String type;
  final bool array;
}

const _v4Opts = <int, _OptDef>{
  1: _OptDef('subnet-mask', 'ipv4-address'),
  2: _OptDef('time-offset', 'int32'),
  3: _OptDef('routers', 'ipv4-address', array: true),
  4: _OptDef('time-servers', 'ipv4-address', array: true),
  6: _OptDef('domain-name-servers', 'ipv4-address', array: true),
  12: _OptDef('host-name', 'string'),
  15: _OptDef('domain-name', 'string'),
  26: _OptDef('interface-mtu', 'uint16'),
  28: _OptDef('broadcast-address', 'ipv4-address'),
  42: _OptDef('ntp-servers', 'ipv4-address', array: true),
  44: _OptDef('netbios-name-servers', 'ipv4-address', array: true),
  66: _OptDef('tftp-server-name', 'string'),
  67: _OptDef('boot-file-name', 'string'),
  69: _OptDef('smtp-server', 'ipv4-address', array: true),
  119: _OptDef('domain-search', 'fqdn', array: true),
};

const _v6Opts = <int, _OptDef>{
  21: _OptDef('sip-server-dns', 'fqdn', array: true),
  22: _OptDef('sip-server-addr', 'ipv6-address', array: true),
  23: _OptDef('dns-servers', 'ipv6-address', array: true),
  24: _OptDef('domain-search', 'fqdn', array: true),
  31: _OptDef('sntp-servers', 'ipv6-address', array: true),
  59: _OptDef('bootfile-url', 'string'),
};

const _fieldTypes = [
  'ipv4-address',
  'ipv6-address',
  'ipv6-prefix',
  'string',
  'fqdn',
  'bool',
  'uint8',
  'uint16',
  'uint32',
  'int8',
  'int16',
  'int32',
  'binary',
];

String _optionLabel(Json o) {
  final code = _int(o['code']);
  final defs = o['universe'] == 6 ? _v6Opts : _v4Opts;
  final name = defs[code]?.name;
  return name == null ? 'Option $code' : '$name ($code)';
}

String _optionValues(Json o) {
  final fields = _list(o['fields']);
  if (fields.isEmpty) return '(empty)';
  return fields.map((f) {
    final v = [for (final x in (f['values'] as List?) ?? const []) '$x'];
    return f['fieldType'] == 'ipv6-prefix' && v.length == 2 ? '${v[0]}/${v[1]}' : v.join(' ');
  }).join(', ');
}

/// Readable rendering of a DHCP option list (with suboptions).
class _OptionsView extends StatelessWidget {
  const _OptionsView(this.options, {this.depth = 0});
  final List<Json> options;
  final int depth;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    if (options.isEmpty) {
      return Text('No options', style: TextStyle(color: t.colorScheme.onSurfaceVariant));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final o in options)
        Padding(
          padding: EdgeInsets.only(left: depth * 16.0, top: 4, bottom: 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(_optionLabel(o), style: const TextStyle(fontWeight: FontWeight.w600))),
              if (o['alwaysSend'] == true) StatusChip.muted(context, 'always sent'),
              if (o['neverSend'] == true) StatusChip.muted(context, 'never sent'),
            ]),
            SelectableText(_optionValues(o), style: monoStyle.copyWith(color: t.colorScheme.onSurface)),
            if (_filled(o['encapsulate'])) Text('encapsulates ${o['encapsulate']}', style: t.textTheme.bodySmall),
            if (_list(o['options']).isNotEmpty) _OptionsView(_list(o['options']), depth: depth + 1),
          ]),
        ),
    ]);
  }
}

// ---------------------------------------------------------------------------
// Hosts list
// ---------------------------------------------------------------------------

class _HostFilter {
  int? subnetId;
  bool? global;
  bool? conflict;
  String? sortField;
  String sortDir = 'asc';

  _HostFilter copy() => _HostFilter()
    ..subnetId = subnetId
    ..global = global
    ..conflict = conflict
    ..sortField = sortField
    ..sortDir = sortDir;

  int get activeCount => [subnetId, global, conflict, sortField].where((e) => e != null).length;
  String get key => '$subnetId|$global|$conflict|$sortField|$sortDir';
}

const _hostSortFields = <String, String>{
  'hostname': 'Hostname',
  'identifier': 'Identifier',
  'reservation_address': 'Reserved address',
  'reservation_ipv6_prefix': 'Reserved prefix',
  'subnet': 'Subnet',
};

/// Hosts tab: the host reservations list (`/hosts`), like the web UI's
/// "Host Reservations" page.
class HostsScreen extends StatefulWidget {
  const HostsScreen({super.key});

  @override
  State<HostsScreen> createState() => _HostsScreenState();
}

class _HostsScreenState extends State<HostsScreen> {
  String _text = '';
  final _filter = _HostFilter();
  int _generation = 0;
  int? _total;
  List<Json>? _subnets;

  void _reload() => setState(() {
        _generation++;
        _total = null;
      });

  Future<void> _openFilters() async {
    _subnets ??= await runBusy(
        context, () async => ApiPage.from(await context.api.get('/subnets', {'start': 0, 'limit': 1000})).items);
    if (!mounted) return;
    final f = await showAdaptivePanel<_HostFilter>(context,
      _HostFilterSheet(initial: _filter.copy(), subnets: _subnets ?? const []),
    );
    if (f == null) return;
    setState(() {
      _filter
        ..subnetId = f.subnetId
        ..global = f.global
        ..conflict = f.conflict
        ..sortField = f.sortField
        ..sortDir = f.sortDir;
      _total = null;
    });
  }

  Future<void> _create() async {
    final r = await context.push<bool>(const HostFormScreen());
    if (r == true) _reload();
  }

  Future<void> _open(Json h) async {
    final r = await context.push<bool>(HostDetailScreen(id: _int(h['id'])!));
    if (r == true) _reload();
  }

  @override
  Widget build(BuildContext context) {
    final api = context.api;
    final canWrite = context.session.canWrite;
    final active = _filter.activeCount;
    final desktop = isDesktop(context);
    return Scaffold(
      appBar: TabAppBar(title: 'Host reservations', actions: [
        if (desktop) IconButton(tooltip: 'Refresh reservations', icon: const Icon(Icons.refresh), onPressed: _reload),
        IconButton(
          tooltip: 'Filter and sort',
          onPressed: _openFilters,
          icon: Badge(isLabelVisible: active > 0, label: Text('$active'), child: const Icon(Icons.filter_list)),
        ),
        if (desktop && canWrite)
          DesktopToolbarAction(onPressed: _create, icon: Icons.add, label: 'New reservation'),
      ]),
      floatingActionButton: canWrite && !desktop
          ? FloatingActionButton(tooltip: 'New host reservation', onPressed: _create, child: const Icon(Icons.add))
          : null,
      body: ContentWidth(
        max: desktop ? 1400 : 900,
        child: LayoutBuilder(builder: (context, constraints) {
          final table = useDesktopColumns(context, constraints);
          return Column(children: [
          SearchField(
            hint: 'Identifier, IP address or hostname',
            initial: _text,
            onChanged: (q) => setState(() {
              _text = q;
              _total = null;
            }),
          ),
          if (_total != null || active > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Row(children: [
                Expanded(
                  child: Text(_total == null ? '' : '${Fmt.count(_total)} host${_total == 1 ? '' : 's'}',
                      style: Theme.of(context).textTheme.bodySmall),
                ),
                if (active > 0)
                  TextButton.icon(
                    onPressed: () => setState(() {
                      _filter
                        ..subnetId = null
                        ..global = null
                        ..conflict = null
                        ..sortField = null
                        ..sortDir = 'asc';
                      _total = null;
                    }),
                    icon: const Icon(Icons.filter_alt_off, size: 18),
                    label: const Text('Clear filters'),
                  ),
              ]),
            ),
          if (table) DesktopColumns.header(_hostWidths, const ['Hostname', 'Reserved addresses', 'Identifier', 'Subnet', 'Status']),
          Expanded(
            child: PagedList(
              key: ValueKey('$_text|${_filter.key}|$_generation'),
              emptyText: 'No host reservations found',
              fetch: (start, limit) async {
                final p = ApiPage.from(await api.get('/hosts', {
                  'start': start,
                  'limit': limit,
                  'text': _text.isEmpty ? null : _text,
                  'subnetId': _filter.subnetId,
                  'global': _filter.global,
                  'conflict': _filter.conflict,
                  'sortField': _filter.sortField,
                  'sortDir': _filter.sortField == null ? null : _filter.sortDir,
                }));
                if (mounted && _total != p.total) setState(() => _total = p.total);
                return p;
              },
              itemBuilder: (ctx, h) => table ? _desktopHost(h, () => _open(h)) : _HostTile(h, onTap: () => _open(h)),
            ),
          ),
          ]);
        }),
      ),
    );
  }
}

const _hostWidths = [4, 5, 5, 4, 3];

Widget _desktopHost(Json host, VoidCallback onOpen) {
  final ids = _list(host['hostIdentifiers']);
  final locals = _list(host['localHosts']);
  final states = _byDaemon(locals).values.map(_localHostsState).toSet();
  final status = states.contains('conflict') ? 'Conflict' : states.contains('duplicate') ? 'Duplicate' : null;
  return DesktopColumns(widths: _hostWidths, onOpen: onOpen, cells: [
    desktopCell(host['hostname']),
    desktopCell(_reservations(host).join(', '), mono: true),
    desktopCell(ids.map(_idDisplay).join(', '), mono: true),
    desktopCell(host['subnetPrefix'], mono: true, empty: 'Global'),
    desktopCell(status ?? locals.map((l) => l['dataSource']).whereType<String>().toSet().join(', ')),
  ]);
}

class _HostTile extends StatelessWidget {
  const _HostTile(this.host, {required this.onTap});
  final Json host;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final h = host;
    final ids = _list(h['hostIdentifiers']);
    final ips = _reservations(h);
    final lhs = _list(h['localHosts']);
    final groups = _byDaemon(lhs);
    final states = groups.values.map(_localHostsState).whereType<String>().toSet();
    final sources = lhs.map((l) => l['dataSource']).toSet();
    final hostname = '${h['hostname'] ?? ''}';
    final subnet = _int(h['subnetId']) == null || _int(h['subnetId']) == 0 ? 'global' : '${h['subnetPrefix'] ?? 'subnet ${h['subnetId']}'}';
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    return ListTile(
      onTap: onTap,
      title: Text(
        hostname.isNotEmpty ? hostname : (ids.isNotEmpty ? _idDisplay(ids.first) : 'Host ${h['id']}'),
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (ips.isNotEmpty)
          Text(ips.join(', '),
              style: monoStyle.copyWith(fontWeight: FontWeight.w600, color: t.colorScheme.onSurface), overflow: TextOverflow.ellipsis),
        for (final id in ids)
          Text('${id['idType']}  ${_idDisplay(id)}',
              style: monoStyle.copyWith(fontSize: 12, color: t.colorScheme.onSurfaceVariant), overflow: TextOverflow.ellipsis),
        Text('$subnet · ${groups.length} server${groups.length == 1 ? '' : 's'}', style: muted),
      ]),
      trailing: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (final s in sources) Padding(padding: const EdgeInsets.only(bottom: 3), child: _dataSourceChip(context, s)),
        if (states.contains('conflict'))
          StatusChip.error(context, 'conflict')
        else if (states.contains('duplicate'))
          StatusChip.warn(context, 'duplicate'),
      ]),
    );
  }
}

class _HostFilterSheet extends StatefulWidget {
  const _HostFilterSheet({required this.initial, required this.subnets});
  final _HostFilter initial;
  final List<Json> subnets;

  @override
  State<_HostFilterSheet> createState() => _HostFilterSheetState();
}

class _HostFilterSheetState extends State<_HostFilterSheet> {
  late final _f = widget.initial;

  Widget _tri(String label, bool? value, String yes, String no, ValueChanged<bool?> onChanged) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                const ButtonSegment(value: 0, label: Text('Any')),
                ButtonSegment(value: 1, label: Text(yes)),
                ButtonSegment(value: 2, label: Text(no)),
              ],
              selected: {value == null ? 0 : (value ? 1 : 2)},
              onSelectionChanged: (s) => onChanged(switch (s.first) { 1 => true, 2 => false, _ => null }),
            ),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final subnetIds = widget.subnets.map((s) => _int(s['id'])).toSet();
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Filter host reservations', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 16),
          DropdownButtonFormField<int?>(
            initialValue: subnetIds.contains(_f.subnetId) ? _f.subnetId : null,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Subnet'),
            items: [
              const DropdownMenuItem(value: null, child: Text('Any')),
              for (final s in widget.subnets)
                DropdownMenuItem(value: _int(s['id']), child: Text('${s['subnet']}  [${s['id']}]', style: monoStyle)),
            ],
            onChanged: (v) => setState(() => _f.subnetId = v),
          ),
          _tri('Scope', _f.global, 'Global', 'In subnet', (v) => setState(() => _f.global = v)),
          _tri('Config conflicts', _f.conflict, 'Conflicts', 'No conflicts', (v) => setState(() => _f.conflict = v)),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<String?>(
                initialValue: _f.sortField,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Sort by'),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Default')),
                  for (final e in _hostSortFields.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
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
            TextButton(onPressed: () => Navigator.pop(context, _HostFilter()), child: const Text('Reset')),
            const Spacer(),
            FilledButton(onPressed: () => Navigator.pop(context, _f), child: const Text('Apply')),
          ]),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Host detail
// ---------------------------------------------------------------------------

enum _Usage { conflicted, declined, expired, used }

class _LeaseInfo {
  final List<Json> leases = [];
  _Usage? usage;
}

/// Host reservation details (web `host-tab`): identifiers, reservations with
/// lease usage, per-server local hosts, boot fields, client classes, options.
class HostDetailScreen extends StatefulWidget {
  const HostDetailScreen({super.key, required this.id});
  final int id;

  @override
  State<HostDetailScreen> createState() => _HostDetailScreenState();
}

class _HostDetailScreenState extends State<HostDetailScreen> {
  final _view = GlobalKey<AsyncViewState<Json>>();
  bool _changed = false;

  // Leases for the host (GET /leases?hostId=).
  Map<String, _LeaseInfo>? _leases;
  List<Json> _leaseList = const [];
  List<Json> _erred = const [];
  bool _leasesLoading = false;
  Object? _leasesError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadLeases());
  }

  Future<void> _loadLeases() async {
    setState(() {
      _leasesLoading = true;
      _leasesError = null;
    });
    try {
      final r = await context.api.getObj('/leases', {'hostId': widget.id});
      final conflicts = ((r['conflicts'] as List?) ?? const []).map((e) => _int(e)).toSet();
      final map = <String, _LeaseInfo>{};
      final items = _list(r['items']);
      for (final l in items) {
        final conflict = conflicts.contains(_int(l['id']));
        final key = l['leaseType'] == 'IA_PD' ? '${l['ipAddress']}/${l['prefixLength']}' : '${l['ipAddress']}';
        final info = map.putIfAbsent(key, _LeaseInfo.new);
        info.leases.add({...l, 'conflict': conflict});
        final u = conflict
            ? _Usage.conflicted
            : switch (l['state']) { 1 => _Usage.declined, 2 => _Usage.expired, _ => _Usage.used };
        if (info.usage == null || u.index < info.usage!.index) info.usage = u;
      }
      if (!mounted) return;
      setState(() {
        _leases = map;
        _leaseList = items;
        _erred = _list(r['erredDaemons']);
        _leasesLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _leasesError = e;
        _leasesLoading = false;
      });
    }
  }

  _LeaseInfo? _leaseFor(String reservation) {
    final m = _leases;
    if (m == null) return null;
    return m[reservation] ?? m[reservation.replaceFirst(RegExp(r'/(32|128)$'), '')];
  }

  Future<void> _edit() async {
    final r = await context.push<bool>(HostFormScreen(hostId: widget.id));
    if (r == true) {
      _changed = true;
      await _view.currentState?.reload();
      _loadLeases();
    }
  }

  Future<void> _delete(Json h) async {
    final ok = await confirm(context,
        title: 'Delete host reservation?',
        message:
            'Delete the reservation ${h['hostname'] ?? ''} [${h['id']}] from the host database of all its DHCP servers? Reservations in configuration files are not affected.');
    if (!ok || !mounted) return;
    final api = context.api;
    final r = await runBusy(context, () async {
      await api.delete('/hosts/${widget.id}');
      return true;
    }, success: 'Host reservation deleted');
    if (r == true && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: AsyncView<Json>(
        key: _view,
        loader: () => context.api.getObj('/hosts/${widget.id}'),
        builder: (ctx, h, reload) => _build(ctx, h, reload),
      ),
    );
  }

  Widget _build(BuildContext context, Json h, Future<void> Function() reload) {
    final canWrite = context.session.canWrite;
    final lhs = _list(h['localHosts']);
    final fromDb = lhs.any((l) => l['dataSource'] == 'api');
    final fromConfig = lhs.any((l) => l['dataSource'] == 'config');
    final byDaemon = _byDaemon(lhs);
    final subnetId = _int(h['subnetId']) ?? 0;
    final ids = _list(h['hostIdentifiers']);
    final t = Theme.of(context);
    final title = _filled(h['hostname']) ? '${h['hostname']}' : 'Host ${h['id']}';

    return Scaffold(
      appBar: AppBar(title: Text(title), actions: [
        IconButton(
          tooltip: 'Refresh leases',
          onPressed: _leasesLoading ? null : _loadLeases,
          icon: const Icon(Icons.refresh),
        ),
        if (canWrite && fromDb) IconButton(tooltip: 'Edit', onPressed: _edit, icon: const Icon(Icons.edit_outlined)),
        PopupMenuButton<String>(
          onSelected: (v) {
            switch (v) {
              case 'copy':
                copyToClipboard(context, const JsonEncoder.withIndent('  ').convert(h));
              case 'delete':
                _delete(h);
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'copy', child: ListTile(leading: Icon(Icons.copy_all), title: Text('Copy as JSON'))),
            if (canWrite && fromDb)
              PopupMenuItem(
                value: 'delete',
                child: ListTile(
                  leading: Icon(Icons.delete_outline, color: t.colorScheme.error),
                  title: Text('Delete', style: TextStyle(color: t.colorScheme.error)),
                ),
              ),
          ],
        ),
      ]),
      body: RefreshIndicator(
        onRefresh: () async {
          await reload();
          await _loadLeases();
        },
        child: ListView(padding: const EdgeInsets.all(8), children: [
          ContentWidth(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                child: Row(children: [
                  Icon(Icons.laptop, color: t.colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: subnetId > 0
                        ? Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
                            Text('[${h['id']}] Host in ', style: t.textTheme.titleMedium),
                            InkWell(
                              onTap: () => context.push(SubnetDetailScreen(id: subnetId)),
                              child: Text('${h['subnetPrefix'] ?? 'subnet $subnetId'}',
                                  style: monoStyle.copyWith(
                                      fontSize: 15, color: t.colorScheme.primary, decoration: TextDecoration.underline,
                                      decorationColor: t.colorScheme.primary)),
                            ),
                          ])
                        : Text('[${h['id']}] Global host', style: t.textTheme.titleMedium),
                  ),
                ]),
              ),
              if (fromConfig && fromDb && canWrite)
                _Notice(
                  color: StatusColors.of(context).warn,
                  text: 'Edit and Delete affect only the reservations stored in the host database (host_cmds), not the configuration files.',
                ),
              if (_erred.isNotEmpty)
                _Notice(
                  color: StatusColors.of(context).warn,
                  text:
                      'Some Kea servers failed to respond to the lease search, so the reservation usage may be incomplete: ${_erred.map((d) => d['label'] ?? d['id']).join(', ')}.',
                ),
              SectionCard(title: 'DHCP servers using the host', padding: false, children: [
                for (final e in byDaemon.entries)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.dns_outlined),
                    title: Text('${e.value.first['daemonLabel'] ?? 'Daemon ${e.key}'}'),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Wrap(spacing: 6, runSpacing: 4, children: [
                        for (final lh in e.value) _dataSourceChip(context, lh['dataSource']),
                        ?_stateChip(context, _localHostsState(e.value)),
                      ]),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push(DaemonDetailScreen(id: e.key)),
                  ),
              ]),
              SectionCard(title: 'DHCP identifiers', children: [
                for (final id in ids) _CopyRow('${id['idType']}', _idDisplay(id), copy: '${id['idHexValue']}'),
                if (ids.isEmpty) const Text('–'),
              ]),
              ..._hostnameCards(lhs),
              SectionCard(title: 'Reservations', padding: false, children: [
                for (final r in _reservations(h)) _reservationTile(r),
                if (_reservations(h).isEmpty)
                  const ListTile(dense: true, title: Text('No IP address or prefix reservations')),
              ]),
              ..._groupedCards(lhs, 'Boot fields', (lh) => '${lh['nextServer']}|${lh['serverHostname']}|${lh['bootFileName']}',
                  (lh) => [
                        _CopyRow('Next server', _filled(lh['nextServer']) ? '${lh['nextServer']}' : '–'),
                        _CopyRow('Server hostname', _filled(lh['serverHostname']) ? '${lh['serverHostname']}' : '–'),
                        _CopyRow('Boot file name', _filled(lh['bootFileName']) ? '${lh['bootFileName']}' : '–'),
                      ]),
              ..._groupedCards(lhs, 'Client classes', (lh) => _sortedStrings(lh['clientClasses']).join(','), (lh) {
                final c = _sortedStrings(lh['clientClasses']);
                return [
                  c.isEmpty
                      ? Text('No client classes', style: TextStyle(color: t.colorScheme.onSurfaceVariant))
                      : Wrap(spacing: 6, runSpacing: 6, children: [for (final x in c) Chip(label: Text(x))]),
                ];
              }),
              ..._groupedCards(lhs, 'DHCP options', (lh) => '${lh['optionsHash'] ?? jsonEncode(lh['options'])}',
                  (lh) => [_OptionsView(_list(lh['options']))]),
              SectionCard(
                title: 'Leases',
                padding: false,
                trailing: _leasesLoading
                    ? const Padding(
                        padding: EdgeInsets.all(8),
                        child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                    : null,
                children: [
                  if (_leasesError != null)
                    ListTile(leading: const Icon(Icons.error_outline), title: Text('$_leasesError'))
                  else if (!_leasesLoading && _leaseList.isEmpty)
                    const ListTile(dense: true, title: Text('No leases found for this host'))
                  else
                    for (final l in _leaseList) LeaseTile(l, conflict: _leases?.values.any((i) => i.leases.any((x) => x['id'] == l['id'] && x['conflict'] == true)) ?? false),
                ],
              ),
              const SizedBox(height: 24),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _reservationTile(String r) {
    final info = _leaseFor(r);
    final c = StatusColors.of(context);
    final (IconData icon, Color color, String text) = switch (info?.usage) {
      _Usage.used => (Icons.signal_cellular_alt, c.ok, 'in use'),
      _Usage.expired => (Icons.lock_clock, c.muted, 'expired'),
      _Usage.declined => (Icons.block, c.error, 'declined'),
      _Usage.conflicted => (Icons.warning_amber_rounded, c.error, 'in conflict'),
      null => (Icons.power_settings_new, c.muted, _leasesLoading ? 'checking…' : 'unused'),
    };
    String? summary;
    if (info != null && info.leases.isNotEmpty) {
      final l = info.leases.first;
      final exp = (l['cltt'] is num && l['validLifetime'] is num) ? (l['cltt'] as num) + (l['validLifetime'] as num) : null;
      summary = switch (info.usage) {
        _Usage.conflicted =>
          'Leased to a different client${_filled(l['hwAddress']) ? ' (${l['hwAddress']})' : _filled(l['duid']) ? ' (${l['duid']})' : ''}',
        _ => '${info.leases.length} lease${info.leases.length > 1 ? 's' : ''}'
            '${exp != null ? ', expires ${Fmt.relative(exp)}' : ''}',
      };
    }
    return ListTile(
      dense: true,
      leading: Icon(icon, color: color),
      title: SelectableText(r, style: monoStyle.copyWith(fontSize: 14, fontWeight: FontWeight.w600)),
      subtitle: Text(summary == null ? text : '$text · $summary'),
      trailing: IconButton(
        tooltip: 'Copy',
        icon: const Icon(Icons.copy, size: 18),
        onPressed: () => copyToClipboard(context, r.replaceFirst(RegExp(r'/(32|128)$'), '')),
      ),
      onTap: info == null || info.leases.isEmpty ? null : () => context.push(LeaseDetailScreen(lease: info.leases.first)),
    );
  }

  List<Widget> _hostnameCards(List<Json> lhs) {
    final names = lhs.map((l) => '${l['hostname'] ?? ''}').where((n) => n.isNotEmpty).toSet();
    if (names.isEmpty) return const [];
    return _groupedCards(lhs, 'Hostname', (lh) => '${lh['hostname'] ?? ''}',
        (lh) => [_CopyRow('Hostname', _filled(lh['hostname']) ? '${lh['hostname']}' : '–')]);
  }

  /// One card if all servers agree on [key]; otherwise one card per daemon,
  /// like the web UI's "All Servers" vs per-server sections.
  List<Widget> _groupedCards(List<Json> lhs, String title, String Function(Json) key, List<Widget> Function(Json) body) {
    if (lhs.isEmpty) return const [];
    final groups = <String, List<Json>>{};
    for (final lh in lhs) {
      groups.putIfAbsent(key(lh), () => []).add(lh);
    }
    if (groups.length == 1) {
      return [SectionCard(title: '$title / All servers', children: body(lhs.first))];
    }
    return [
      for (final g in groups.values)
        SectionCard(
          title: '$title / ${g.map((l) => '${l['daemonLabel']} (${l['dataSource'] == 'api' ? 'host_cmds' : l['dataSource']})').join(', ')}',
          children: body(g.first),
        ),
    ];
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.color, required this.text});
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Card(
        color: color.withValues(alpha: 0.12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.info_outline, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(text)),
          ]),
        ),
      );
}

class _CopyRow extends StatelessWidget {
  const _CopyRow(this.label, this.value, {this.copy});
  final String label;
  final String value;
  final String? copy;

  @override
  Widget build(BuildContext context) => KV(
        label,
        value,
        mono: true,
        child: Row(children: [
          Expanded(child: SelectableText(value, style: monoStyle.copyWith(color: Theme.of(context).colorScheme.onSurface))),
          if (value != '–')
            IconButton(
              tooltip: 'Copy',
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 28),
              onPressed: () => copyToClipboard(context, copy ?? value),
              icon: const Icon(Icons.copy),
            ),
        ]),
      );
}

// ---------------------------------------------------------------------------
// Host form (create / edit through the Stork config transaction API)
// ---------------------------------------------------------------------------

class _IpEntry {
  _IpEntry(this.type, [String text = '', int pdLen = 64])
      : ctl = TextEditingController(text: text),
        pdLen = TextEditingController(text: '$pdLen');
  String type; // ipv4 | ia_na | ia_pd
  final TextEditingController ctl;
  final TextEditingController pdLen;

  void dispose() {
    ctl.dispose();
    pdLen.dispose();
  }
}

class _OptField {
  _OptField(this.type, [String value = '']) : ctl = TextEditingController(text: value);
  String type;
  final TextEditingController ctl;
}

class _OptEntry {
  _OptEntry({int? code, this.alwaysSend = false}) : code = TextEditingController(text: code == null ? '' : '$code');
  final TextEditingController code;
  bool alwaysSend;
  final List<_OptField> fields = [];

  void dispose() {
    code.dispose();
    for (final f in fields) {
      f.ctl.dispose();
    }
  }
}

final _ipv4Re = RegExp(r'^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$');

bool _isIPv4(String s) => _ipv4Re.hasMatch(s);

bool _isIPv6(String s) => s.contains(':') && InternetAddress.tryParse(s)?.type == InternetAddressType.IPv6;

int _ipv4ToInt(String s) => s.split('.').fold(0, (a, b) => (a << 8) | int.parse(b));

/// True if IPv4 [ip] lies in [prefix] ("a.b.c.d/n"); true when unknown.
bool _inIPv4Prefix(String ip, String? prefix) {
  if (prefix == null) return true;
  final parts = prefix.split('/');
  if (parts.length != 2 || !_isIPv4(parts[0])) return true;
  final len = int.tryParse(parts[1]) ?? 32;
  final mask = len == 0 ? 0 : (0xffffffff << (32 - len)) & 0xffffffff;
  return (_ipv4ToInt(ip) & mask) == (_ipv4ToInt(parts[0]) & mask);
}

final _fqdnRe = RegExp(r'^(?=.{1,253}\.?$)([a-zA-Z0-9_]([a-zA-Z0-9_-]{0,61}[a-zA-Z0-9])?\.)*[a-zA-Z0-9_]([a-zA-Z0-9_-]{0,61}[a-zA-Z0-9])?\.?$');

/// Creates or edits a host reservation, mirroring web `host-form`: begins a
/// transaction, submits a Host body and cancels the transaction on leave.
class HostFormScreen extends StatefulWidget {
  const HostFormScreen({super.key, this.hostId, this.presetMac, this.presetIp, this.presetSubnetId});
  final int? hostId;
  final String? presetMac;
  final String? presetIp;
  final int? presetSubnetId;

  @override
  State<HostFormScreen> createState() => _HostFormScreenState();
}

class _HostFormScreenState extends State<HostFormScreen> {
  final _form = GlobalKey<FormState>();
  StorkApi? _api;
  int? _txId;
  bool _saved = false;
  bool _loading = true;
  Object? _beginError;
  bool _splitWarning = false;

  List<Json> _daemons = const [];
  List<Json> _subnets = const [];
  List<String> _knownClasses = const [];

  final Set<int> _selectedDaemons = {};
  bool _global = false;
  int? _subnetId;
  String _idType = 'hw-address';
  bool _idHex = true;
  final _idCtl = TextEditingController();
  final _hostnameCtl = TextEditingController();
  final List<_IpEntry> _ips = [];
  final List<String> _classes = [];
  final _classCtl = TextEditingController();
  final _nextServer = TextEditingController();
  final _serverHostname = TextEditingController();
  final _bootFile = TextEditingController();
  final List<_OptEntry> _options = [];

  String get _base => widget.hostId == null ? '/hosts/new/transaction' : '/hosts/${widget.hostId}/transaction';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _begin());
  }

  @override
  void dispose() {
    // Leaving without saving: cancel the transaction like the web UI does.
    final tx = _txId;
    if (!_saved && tx != null) {
      _api?.delete('$_base/$tx').catchError((_) => null);
    }
    _idCtl.dispose();
    _hostnameCtl.dispose();
    _classCtl.dispose();
    _nextServer.dispose();
    _serverHostname.dispose();
    _bootFile.dispose();
    for (final e in _ips) {
      e.dispose();
    }
    for (final o in _options) {
      o.dispose();
    }
    super.dispose();
  }

  Future<void> _begin() async {
    _api = context.api;
    setState(() {
      _loading = true;
      _beginError = null;
    });
    try {
      final r = await _api!.post(_base) as Json;
      if (!mounted) {
        // Navigated away during begin: release the transaction.
        _api!.delete('$_base/${r['id']}').catchError((_) => null);
        return;
      }
      setState(() {
        _txId = _int(r['id']);
        _daemons = _list(r['daemons']);
        _subnets = _list(r['subnets']);
        _knownClasses = [for (final c in (r['clientClasses'] as List?) ?? const []) '$c'];
        if (r['host'] is Json) {
          _initFromHost(r['host'] as Json);
        } else {
          _initNew();
        }
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _beginError = e;
          _loading = false;
        });
      }
    }
  }

  bool get _v6 => _daemons.any((d) => _selectedDaemons.contains(_int(d['id'])) && d['name'] == 'dhcp6');

  String _defaultIpType() => _v6 ? 'ia_na' : 'ipv4';

  void _initNew() {
    final hasV4 = _daemons.any((d) => d['name'] == 'dhcp4');
    _selectedDaemons.addAll(_daemons.where((d) => d['name'] == (hasV4 ? 'dhcp4' : 'dhcp6')).map((d) => _int(d['id'])!));
    if (widget.presetMac != null) {
      _idType = 'hw-address';
      _idHex = true;
      _idCtl.text = Fmt.mac(widget.presetMac!) ?? widget.presetMac!;
    }
    if (widget.presetSubnetId != null && _filteredSubnets.any((s) => _int(s['id']) == widget.presetSubnetId)) {
      _subnetId = widget.presetSubnetId;
    }
    if (widget.presetIp != null && widget.presetIp!.isNotEmpty) {
      _ips.add(_IpEntry(widget.presetIp!.contains(':') ? 'ia_na' : 'ipv4', widget.presetIp!));
    }
    if (_ips.isEmpty) _ips.add(_IpEntry(_defaultIpType()));
  }

  void _initFromHost(Json h) {
    final lhs = _list(h['localHosts']).where((l) => l['dataSource'] == 'api').toList();
    _selectedDaemons.addAll(lhs.map((l) => _int(l['daemonId'])!));
    final sid = _int(h['subnetId']) ?? 0;
    _global = sid == 0;
    _subnetId = sid == 0 ? null : sid;
    final ids = _list(h['hostIdentifiers']);
    if (ids.isNotEmpty) {
      _idType = '${ids.first['idType']}';
      _idHex = true;
      _idCtl.text = '${ids.first['idHexValue'] ?? ''}';
    }
    _hostnameCtl.text = '${h['hostname'] ?? ''}';
    for (final r in _list(h['addressReservations'])) {
      final a = '${r['address']}'.split('/').first;
      _ips.add(_IpEntry(a.contains(':') ? 'ia_na' : 'ipv4', a));
    }
    for (final r in _list(h['prefixReservations'])) {
      final p = '${r['address']}'.split('/');
      _ips.add(_IpEntry('ia_pd', p.first, p.length > 1 ? int.tryParse(p[1]) ?? 64 : 64));
    }
    if (_ips.isEmpty) _ips.add(_IpEntry(_defaultIpType()));
    _splitWarning = _differentLocalHostData(lhs);
    if (lhs.isNotEmpty) {
      final lh = lhs.first;
      _classes.addAll(_sortedStrings(lh['clientClasses']));
      _nextServer.text = _filled(lh['nextServer']) && lh['nextServer'] != '0.0.0.0' ? '${lh['nextServer']}' : '';
      _serverHostname.text = '${lh['serverHostname'] ?? ''}';
      _bootFile.text = '${lh['bootFileName'] ?? ''}';
      for (final o in _list(lh['options'])) {
        final e = _OptEntry(code: _int(o['code']), alwaysSend: o['alwaysSend'] == true);
        for (final f in _list(o['fields'])) {
          final v = [for (final x in (f['values'] as List?) ?? const []) '$x'];
          final type = '${f['fieldType']}';
          e.fields.add(_OptField(type, type == 'ipv6-prefix' && v.length == 2 ? '${v[0]}/${v[1]}' : v.join(' ')));
        }
        _options.add(e);
      }
    }
  }

  /// Subnets served by every selected daemon (all subnets if none selected).
  List<Json> get _filteredSubnets {
    if (_selectedDaemons.isEmpty) return _subnets;
    return _subnets.where((s) {
      final ds = _list(s['localSubnets']).map((l) => _int(l['daemonId'])).toSet();
      return _selectedDaemons.every(ds.contains);
    }).toList();
  }

  String? get _selectedPrefix =>
      _subnets.where((s) => _int(s['id']) == _subnetId).map((s) => '${s['subnet']}').firstOrNull;

  List<String> get _idTypes =>
      _v6 ? const ['hw-address', 'duid', 'flex-id'] : const ['hw-address', 'client-id', 'circuit-id', 'duid', 'flex-id'];

  void _toggleDaemon(Json d, bool on) {
    final wasV6 = _v6;
    setState(() {
      final id = _int(d['id'])!;
      if (on) {
        // A host is either DHCPv4 or DHCPv6: drop servers of the other kind.
        _selectedDaemons.removeWhere((x) => _daemons.any((dd) => _int(dd['id']) == x && dd['name'] != d['name']));
        _selectedDaemons.add(id);
      } else {
        _selectedDaemons.remove(id);
      }
      if (_subnetId != null && !_filteredSubnets.any((s) => _int(s['id']) == _subnetId)) _subnetId = null;
      if (!_idTypes.contains(_idType)) _idType = 'hw-address';
      if (wasV6 != _v6) {
        for (final e in _ips) {
          e.dispose();
        }
        _ips
          ..clear()
          ..add(_IpEntry(_defaultIpType()));
        for (final o in _options) {
          o.dispose();
        }
        _options.clear();
      }
    });
  }

  String? _validateId(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'Identifier is required';
    if (_idHex) {
      if (_idType == 'hw-address' && Fmt.mac(s) == null) return 'Enter a MAC address, e.g. 02:00:00:00:00:01';
      final hex = Fmt.hexId(s);
      if (hex == null) return 'Enter hex bytes, e.g. 01:0a:0b';
      if (hex.split(':').length > (_idType == 'hw-address' ? 20 : 128)) return 'Identifier too long';
    } else if (s.length > (_idType == 'hw-address' ? 20 : 128)) {
      return 'Identifier too long';
    }
    return null;
  }

  String? _validateIp(_IpEntry e) {
    final s = e.ctl.text.trim();
    if (s.isEmpty) return null;
    switch (e.type) {
      case 'ipv4':
        if (!_isIPv4(s)) return 'Invalid IPv4 address';
        if (!_global && !_inIPv4Prefix(s, _selectedPrefix)) return 'Not in subnet ${_selectedPrefix ?? ''}';
      case 'ia_na':
        if (!_isIPv6(s)) return 'Invalid IPv6 address';
      case 'ia_pd':
        if (!_isIPv6(s)) return 'Invalid IPv6 prefix';
    }
    return null;
  }

  String? _validateField(_OptField f) {
    final s = f.ctl.text.trim();
    if (s.isEmpty) return 'Required';
    switch (f.type) {
      case 'ipv4-address':
        if (!_isIPv4(s)) return 'Invalid IPv4 address';
      case 'ipv6-address':
        if (!_isIPv6(s)) return 'Invalid IPv6 address';
      case 'ipv6-prefix':
        final p = s.split('/');
        final len = p.length == 2 ? int.tryParse(p[1]) : null;
        if (p.length != 2 || !_isIPv6(p[0]) || len == null || len < 1 || len > 128) return 'Use prefix/length';
      case 'fqdn':
        if (!_fqdnRe.hasMatch(s)) return 'Invalid domain name';
      case 'bool':
        if (!const ['true', 'false'].contains(s.toLowerCase())) return 'true or false';
      case 'binary':
        if (Fmt.hexId(s) == null) return 'Hex bytes';
      case 'uint8' || 'uint16' || 'uint32' || 'int8' || 'int16' || 'int32':
        final n = int.tryParse(s);
        final (lo, hi) = switch (f.type) {
          'uint8' => (0, 255),
          'uint16' => (0, 65535),
          'uint32' => (0, 4294967295),
          'int8' => (-128, 127),
          'int16' => (-32768, 32767),
          _ => (-2147483648, 2147483647),
        };
        if (n == null || n < lo || n > hi) return 'Integer $lo..$hi';
    }
    return null;
  }

  /// Builds the Host body exactly like web `host-form.component.ts` onSubmit.
  Json _buildHost() {
    final v6 = _v6;
    final options = [
      for (final o in _options)
        {
          'alwaysSend': o.alwaysSend,
          'neverSend': false,
          'code': int.parse(o.code.text.trim()),
          'encapsulate': '',
          'fields': [
            for (final f in o.fields)
              {
                'fieldType': f.type,
                'values': switch (f.type) {
                  'ipv6-prefix' => f.ctl.text.trim().split('/'),
                  'bool' => [f.ctl.text.trim().toLowerCase()],
                  _ => [f.ctl.text.trim()],
                },
              },
          ],
          'universe': v6 ? 6 : 4,
          'options': <Json>[],
        },
    ];
    final localHosts = [
      for (final d in _daemons.where((d) => _selectedDaemons.contains(_int(d['id']))))
        {
          'daemonId': _int(d['id']),
          'dataSource': 'api',
          'clientClasses': [..._classes],
          'options': options,
          if (!v6 && _nextServer.text.trim().isNotEmpty) 'nextServer': _nextServer.text.trim(),
          if (!v6 && _serverHostname.text.trim().isNotEmpty) 'serverHostname': _serverHostname.text.trim(),
          if (!v6 && _bootFile.text.trim().isNotEmpty) 'bootFileName': _bootFile.text.trim(),
        },
    ];
    final idRaw = _idCtl.text.trim();
    final idHex = _idHex ? (Fmt.hexId(idRaw) ?? idRaw) : _textToHex(idRaw);
    final addr = <Json>[], pd = <Json>[];
    for (final e in _ips) {
      final s = e.ctl.text.trim();
      if (s.isEmpty) continue;
      switch (e.type) {
        case 'ipv4':
          addr.add({'address': '$s/32'});
        case 'ia_na':
          addr.add({'address': '$s/128'});
        case 'ia_pd':
          pd.add({'address': '$s/${int.tryParse(e.pdLen.text.trim()) ?? 64}'});
      }
    }
    return {
      if (widget.hostId != null) 'id': widget.hostId,
      'subnetId': _global ? 0 : _subnetId,
      'hostIdentifiers': [
        {'idType': _idType, 'idHexValue': idHex},
      ],
      'addressReservations': addr,
      'prefixReservations': pd,
      'hostname': _hostnameCtl.text.trim(),
      'localHosts': localHosts,
    };
  }

  Future<void> _submit() async {
    if (_selectedDaemons.isEmpty) {
      showError(context, 'Select at least one DHCP server');
      return;
    }
    if (!_global && _subnetId == null) {
      showError(context, 'Select a subnet or make it a global reservation');
      return;
    }
    if (!(_form.currentState?.validate() ?? false)) return;
    final host = _buildHost();
    final api = context.api;
    final ok = await runBusy(context, () async {
      await api.post('$_base/$_txId/submit', body: host);
      return true;
    }, success: widget.hostId == null ? 'Host reservation added' : 'Host reservation updated');
    if (ok == true && mounted) {
      _saved = true;
      Navigator.pop(context, true);
    }
  }

  Future<void> _scan() async {
    final mac = await scanMac(context);
    if (mac == null || !mounted) return;
    setState(() {
      _idType = 'hw-address';
      _idHex = true;
      _idCtl.text = mac;
    });
  }

  void _addClass(String c) {
    final v = c.trim();
    if (v.isEmpty || _classes.contains(v)) return;
    setState(() => _classes.add(v));
    _classCtl.clear();
  }

  void _setOptionCode(_OptEntry o, String v) {
    final code = int.tryParse(v.trim());
    final def = (_v6 ? _v6Opts : _v4Opts)[code];
    if (def == null) return;
    // Known option: prefill fields of the right type.
    if (o.fields.isEmpty || o.fields.any((f) => f.type != def.type)) {
      setState(() {
        for (final f in o.fields) {
          f.ctl.dispose();
        }
        o.fields
          ..clear()
          ..add(_OptField(def.type));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.hostId == null ? 'New host reservation' : 'Edit host reservation';
    if (_loading) {
      return Scaffold(appBar: AppBar(title: Text(title)), body: const Center(child: CircularProgressIndicator()));
    }
    if (_beginError != null) {
      return Scaffold(appBar: AppBar(title: Text(title)), body: ErrorView(error: _beginError, onRetry: _begin));
    }
    final t = Theme.of(context);
    final v6 = _v6;
    final subnets = _filteredSubnets;
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: [
        TextButton(onPressed: _submit, child: const Text('Save')),
      ]),
      body: Form(
        key: _form,
        child: ListView(padding: const EdgeInsets.fromLTRB(8, 8, 8, 32), children: [
          ContentWidth(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_splitWarning)
                _Notice(
                  color: StatusColors.of(context).warn,
                  text:
                      'The servers hold different client classes, boot fields or options for this host. Saving applies the values below to all selected servers.',
                ),
              SectionCard(title: 'DHCP servers', children: [
                Wrap(spacing: 8, runSpacing: 4, children: [
                  for (final d in _daemons)
                    FilterChip(
                      label: Text('${d['label'] ?? d['name']}'),
                      selected: _selectedDaemons.contains(_int(d['id'])),
                      onSelected: (on) => _toggleDaemon(d, on),
                    ),
                ]),
                if (_daemons.isEmpty) const Text('No DHCP servers available'),
                if (_selectedDaemons.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('Select at least one server', style: TextStyle(color: t.colorScheme.error)),
                  ),
              ]),
              SectionCard(title: 'Scope', children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Global reservation'),
                  subtitle: const Text('Valid in all subnets'),
                  value: _global,
                  onChanged: (v) => setState(() => _global = v),
                ),
                if (!_global)
                  DropdownButtonFormField<int>(
                    key: ValueKey('subnet-${_selectedDaemons.join(',')}'),
                    initialValue: subnets.any((s) => _int(s['id']) == _subnetId) ? _subnetId : null,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Subnet'),
                    items: [
                      for (final s in subnets)
                        DropdownMenuItem(value: _int(s['id']), child: Text('${s['subnet']}', style: monoStyle)),
                    ],
                    validator: (v) => !_global && v == null ? 'Subnet is required for non-global reservations' : null,
                    onChanged: (v) => setState(() => _subnetId = v),
                  ),
              ]),
              SectionCard(title: 'DHCP identifier', children: [
                Row(children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('idtype-$v6-$_idType'),
                      initialValue: _idTypes.contains(_idType) ? _idType : _idTypes.first,
                      decoration: const InputDecoration(labelText: 'Type'),
                      items: [for (final x in _idTypes) DropdownMenuItem(value: x, child: Text(x))],
                      onChanged: (v) => setState(() {
                        _idType = v!;
                        if (_idType == 'hw-address') _idHex = true;
                      }),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: true, label: Text('hex')),
                      ButtonSegment(value: false, label: Text('text')),
                    ],
                    selected: {_idHex},
                    onSelectionChanged: (s) => setState(() => _idHex = s.first),
                  ),
                ]),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _idCtl,
                  autocorrect: false,
                  style: monoStyle,
                  decoration: InputDecoration(
                    labelText: _idType == 'hw-address' ? 'MAC address' : 'Identifier',
                    hintText: _idHex ? (_idType == 'hw-address' ? '02:00:00:00:00:01' : '01:02:03') : 'text value',
                    suffixIcon: _idType == 'hw-address' && canScanMac
                        ? IconButton(tooltip: 'Scan barcode', icon: const Icon(Icons.qr_code_scanner), onPressed: _scan)
                        : null,
                  ),
                  validator: _validateId,
                ),
              ]),
              SectionCard(title: 'Host', children: [
                TextFormField(
                  controller: _hostnameCtl,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Hostname', hintText: 'optional'),
                  validator: (v) {
                    final s = (v ?? '').trim();
                    return s.isEmpty || _fqdnRe.hasMatch(s) ? null : 'Invalid hostname';
                  },
                ),
              ]),
              SectionCard(
                title: 'IP reservations',
                trailing: IconButton(
                  tooltip: 'Add reservation',
                  icon: const Icon(Icons.add),
                  onPressed: () => setState(() => _ips.add(_IpEntry(_ips.isEmpty ? _defaultIpType() : _ips.last.type))),
                ),
                children: [
                  for (final (i, e) in _ips.indexed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (v6) ...[
                          SizedBox(
                            width: 110,
                            child: DropdownButtonFormField<String>(
                              initialValue: e.type,
                              decoration: const InputDecoration(labelText: 'Type'),
                              items: const [
                                DropdownMenuItem(value: 'ia_na', child: Text('address')),
                                DropdownMenuItem(value: 'ia_pd', child: Text('prefix')),
                              ],
                              onChanged: (v) => setState(() => e.type = v!),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          child: TextFormField(
                            controller: e.ctl,
                            autocorrect: false,
                            style: monoStyle,
                            keyboardType: v6 ? TextInputType.text : const TextInputType.numberWithOptions(decimal: true),
                            decoration: InputDecoration(
                              labelText: e.type == 'ia_pd' ? 'Delegated prefix' : (v6 ? 'IPv6 address' : 'IPv4 address'),
                              hintText: e.type == 'ipv4' && !_global && _selectedPrefix != null ? 'in $_selectedPrefix' : null,
                            ),
                            validator: (_) => _validateIp(e),
                          ),
                        ),
                        if (e.type == 'ia_pd') ...[
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 70,
                            child: TextFormField(
                              controller: e.pdLen,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Len'),
                              validator: (v) {
                                final n = int.tryParse((v ?? '').trim());
                                return n == null || n < 1 || n > 128 ? '1-128' : null;
                              },
                            ),
                          ),
                        ],
                        IconButton(
                          tooltip: 'Remove',
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: () => setState(() => _ips.removeAt(i).dispose()),
                        ),
                      ]),
                    ),
                  if (_ips.isEmpty) Text('No IP reservations (identifier-only host)', style: t.textTheme.bodySmall),
                ],
              ),
              SectionCard(title: 'Client classes', children: [
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final c in _classes) InputChip(label: Text(c), onDeleted: () => setState(() => _classes.remove(c))),
                ]),
                TextField(
                  controller: _classCtl,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: 'Add client class',
                    suffixIcon: IconButton(icon: const Icon(Icons.add), onPressed: () => _addClass(_classCtl.text)),
                  ),
                  onSubmitted: _addClass,
                ),
                if (_knownClasses.any((c) => !_classes.contains(c)))
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final c in _knownClasses.where((c) => !_classes.contains(c)))
                        ActionChip(avatar: const Icon(Icons.add, size: 16), label: Text(c), onPressed: () => _addClass(c)),
                    ]),
                  ),
              ]),
              if (!v6)
                SectionCard(title: 'Boot fields', children: [
                  TextFormField(
                    controller: _nextServer,
                    style: monoStyle,
                    decoration: const InputDecoration(labelText: 'Next server (siaddr)', hintText: 'IPv4 address'),
                    validator: (v) {
                      final s = (v ?? '').trim();
                      return s.isEmpty || _isIPv4(s) ? null : 'Invalid IPv4 address';
                    },
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _serverHostname,
                    decoration: const InputDecoration(labelText: 'Server hostname (sname)'),
                    validator: (v) {
                      final s = (v ?? '').trim();
                      return s.isEmpty || _fqdnRe.hasMatch(s) ? null : 'Invalid hostname';
                    },
                  ),
                  const SizedBox(height: 8),
                  TextFormField(controller: _bootFile, decoration: const InputDecoration(labelText: 'Boot file name (file)')),
                ]),
              SectionCard(
                title: 'DHCP options',
                trailing: IconButton(
                  tooltip: 'Add option',
                  icon: const Icon(Icons.add),
                  onPressed: () => setState(() => _options.add(_OptEntry())),
                ),
                children: [
                  for (final (i, o) in _options.indexed) _optionEditor(i, o, v6),
                  if (_options.isEmpty) Text('No options', style: t.textTheme.bodySmall),
                ],
              ),
              const SizedBox(height: 12),
              Row(children: [
                OutlinedButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
                const Spacer(),
                FilledButton.icon(onPressed: _submit, icon: const Icon(Icons.save_outlined), label: const Text('Save')),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _optionEditor(int index, _OptEntry o, bool v6) {
    final defs = v6 ? _v6Opts : _v4Opts;
    final code = int.tryParse(o.code.text.trim());
    final def = defs[code];
    final t = Theme.of(context);
    return Card(
      color: t.colorScheme.surfaceContainerLow,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 96,
              child: TextFormField(
                controller: o.code,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Code'),
                onChanged: (v) {
                  setState(() {});
                  _setOptionCode(o, v);
                },
                validator: (v) {
                  final n = int.tryParse((v ?? '').trim());
                  return n == null || n < 1 || n > (v6 ? 65535 : 254) ? 'Invalid' : null;
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: PopupMenuButton<int>(
                tooltip: 'Pick a standard option',
                onSelected: (c) {
                  o.code.text = '$c';
                  setState(() {});
                  _setOptionCode(o, '$c');
                },
                itemBuilder: (_) => [
                  for (final e in defs.entries) PopupMenuItem(value: e.key, child: Text('${e.key}  ${e.value.name}')),
                ],
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Option'),
                  child: Text(def?.name ?? (code == null ? 'Pick…' : 'custom'), overflow: TextOverflow.ellipsis),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Remove option',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => setState(() => _options.removeAt(index).dispose()),
            ),
          ]),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Always send'),
            value: o.alwaysSend,
            onChanged: (v) => setState(() => o.alwaysSend = v ?? false),
          ),
          for (final (fi, f) in o.fields.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: 130,
                  child: DropdownButtonFormField<String>(
                    initialValue: f.type,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Field type'),
                    items: [for (final ft in _fieldTypes) DropdownMenuItem(value: ft, child: Text(ft))],
                    onChanged: (v) => setState(() => f.type = v!),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    controller: f.ctl,
                    autocorrect: false,
                    style: monoStyle,
                    decoration: InputDecoration(
                      labelText: 'Value',
                      hintText: switch (f.type) {
                        'ipv4-address' => '192.0.2.1',
                        'ipv6-address' => '2001:db8::1',
                        'ipv6-prefix' => '2001:db8::/48',
                        'fqdn' => 'example.org',
                        'bool' => 'true',
                        'binary' => '01:02:03',
                        _ => null,
                      },
                    ),
                    validator: (_) => _validateField(f),
                  ),
                ),
                IconButton(
                  tooltip: 'Remove field',
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: () => setState(() => o.fields.removeAt(fi).ctl.dispose()),
                ),
              ]),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => o.fields.add(_OptField(def?.type ?? (o.fields.isEmpty ? 'string' : o.fields.last.type)))),
              icon: const Icon(Icons.add, size: 18),
              label: Text(def?.array == true ? 'Add value' : 'Add field'),
            ),
          ),
        ]),
      ),
    );
  }
}

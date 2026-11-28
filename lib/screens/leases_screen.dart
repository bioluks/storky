import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart';
import 'hosts_screen.dart';
import 'shell.dart';
import 'subnets_screen.dart';

/// Leases tab: the Stork lease database (`/lease-list`, paged, filterable)
/// and the Kea live lease lookup (`/leases?text=`), like the web UI's
/// "Leases" and "Lease Search" pages.
class LeasesScreen extends StatefulWidget {
  const LeasesScreen({super.key});

  @override
  State<LeasesScreen> createState() => _LeasesScreenState();
}

class _LeaseFilter {
  int? state;
  int? subnetId;
  int? daemonId;
  String? sortField;
  String sortDir = 'asc';

  _LeaseFilter copy() => _LeaseFilter()
    ..state = state
    ..subnetId = subnetId
    ..daemonId = daemonId
    ..sortField = sortField
    ..sortDir = sortDir;

  int get activeCount => [state, subnetId, daemonId, sortField].where((e) => e != null).length;

  String get key => '$state|$subnetId|$daemonId|$sortField|$sortDir';
}

const _leaseSortFields = <String, String>{
  'ipAddress': 'IP address',
  'hostname': 'Hostname',
  'hwAddress': 'MAC address',
  'clientID': 'Client ID',
  'duid': 'DUID',
  'state': 'State',
  'cltt': 'Allocation time',
  'validLifetime': 'Valid lifetime',
  'prefixLength': 'Prefix length',
};

class _LeasesScreenState extends State<LeasesScreen> {
  bool _lookup = false;
  String _text = '';
  final _filter = _LeaseFilter();
  int? _total;
  int _generation = 0;

  // Filter sheet choices, loaded on first use.
  List<Json>? _subnets;
  List<Json>? _daemons;

  Future<void> _loadChoices() async {
    if (_subnets != null && _daemons != null) return;
    final api = context.api;
    final r = await Future.wait([
      api.get('/subnets', {'start': 0, 'limit': 1000}),
      api.get('/daemons', {'daemons': 'dhcp4,dhcp6'}),
    ]);
    _subnets = ApiPage.from(r[0]).items;
    _daemons = ApiPage.from(r[1]).items.where((d) => d['name'] == 'dhcp4' || d['name'] == 'dhcp6').toList();
  }

  Future<void> _openFilters() async {
    await runBusy(context, _loadChoices);
    if (!mounted) return;
    final f = await showAdaptivePanel<_LeaseFilter>(context,
      _LeaseFilterSheet(initial: _filter.copy(), subnets: _subnets ?? const [], daemons: _daemons ?? const []),
    );
    if (f == null) return;
    setState(() {
      _filter
        ..state = f.state
        ..subnetId = f.subnetId
        ..daemonId = f.daemonId
        ..sortField = f.sortField
        ..sortDir = f.sortDir;
      _total = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final active = _filter.activeCount;
    return Scaffold(
      appBar: TabAppBar(
        title: 'Leases',
        actions: [
          if (isDesktop(context) && !_lookup)
            IconButton(
              tooltip: 'Refresh leases',
              icon: const Icon(Icons.refresh),
              onPressed: () => setState(() => _generation++),
            ),
          if (!_lookup)
            IconButton(
              tooltip: 'Filter and sort',
              onPressed: _openFilters,
              icon: Badge(isLabelVisible: active > 0, label: Text('$active'), child: const Icon(Icons.filter_list)),
            ),
        ],
      ),
      body: ContentWidth(
        max: isDesktop(context) ? 1400 : 900,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                width: isDesktop(context) ? null : double.infinity,
                child: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Lease database'), icon: Icon(Icons.list_alt)),
                    ButtonSegment(value: true, label: Text('Kea lookup'), icon: Icon(Icons.manage_search)),
                  ],
                  selected: {_lookup},
                  onSelectionChanged: (s) => setState(() => _lookup = s.first),
                ),
              ),
            ),
          ),
          Expanded(child: _lookup ? const _LeaseLookup() : _buildList()),
        ]),
      ),
    );
  }

  Widget _buildList() {
    final api = context.api;
    return LayoutBuilder(builder: (context, constraints) {
      final table = useDesktopColumns(context, constraints);
      return Column(children: [
      SearchField(
        hint: 'IP, MAC, client ID, DUID or hostname',
        initial: _text,
        onChanged: (q) => setState(() {
          _text = q;
          _total = null;
        }),
      ),
      if (_total != null || _filter.activeCount > 0)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Row(children: [
            Expanded(
              child: Text(
                _total == null ? '' : '${Fmt.count(_total)} lease${_total == 1 ? '' : 's'}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            if (_filter.activeCount > 0)
              TextButton.icon(
                onPressed: () => setState(() {
                  _filter
                    ..state = null
                    ..subnetId = null
                    ..daemonId = null
                    ..sortField = null
                    ..sortDir = 'asc';
                  _total = null;
                }),
                icon: const Icon(Icons.filter_alt_off, size: 18),
                label: const Text('Clear filters'),
              ),
          ]),
        ),
      if (table) DesktopColumns.header(_leaseWidths, const ['IP address', 'Hostname', 'Client identifier', 'Expires', 'State']),
      Expanded(
        child: PagedList(
          key: ValueKey('$_text|${_filter.key}|$_generation'),
          emptyText: 'No leases found',
          fetch: (start, limit) async {
            final p = ApiPage.from(await api.get('/lease-list', {
              'start': start,
              'limit': limit,
              'text': _text.isEmpty ? null : _text,
              'state': _filter.state,
              'subnetId': _filter.subnetId,
              'daemonId': _filter.daemonId,
              'sortField': _filter.sortField,
              'sortDir': _filter.sortField == null ? null : _filter.sortDir,
            }));
            if (mounted && _total != p.total) setState(() => _total = p.total);
            return p;
          },
          itemBuilder: (ctx, l) => table ? _desktopLease(ctx, l) : LeaseTile(l),
        ),
      ),
    ]);
    });
  }
}

class _LeaseFilterSheet extends StatefulWidget {
  const _LeaseFilterSheet({required this.initial, required this.subnets, required this.daemons});
  final _LeaseFilter initial;
  final List<Json> subnets;
  final List<Json> daemons;

  @override
  State<_LeaseFilterSheet> createState() => _LeaseFilterSheetState();
}

class _LeaseFilterSheetState extends State<_LeaseFilterSheet> {
  late final _f = widget.initial;

  @override
  Widget build(BuildContext context) {
    final subnetIds = widget.subnets.map((s) => (s['id'] as num).toInt()).toSet();
    final daemonIds = widget.daemons.map((d) => (d['id'] as num).toInt()).toSet();
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Filter leases', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 16),
          DropdownButtonFormField<int?>(
            initialValue: _f.state,
            decoration: const InputDecoration(labelText: 'Lease state'),
            items: [
              const DropdownMenuItem(value: null, child: Text('Any')),
              for (var s = 0; s <= 4; s++) DropdownMenuItem(value: s, child: Text(Fmt.leaseState(s))),
            ],
            onChanged: (v) => setState(() => _f.state = v),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int?>(
            initialValue: subnetIds.contains(_f.subnetId) ? _f.subnetId : null,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Subnet'),
            items: [
              const DropdownMenuItem(value: null, child: Text('Any')),
              for (final s in widget.subnets)
                DropdownMenuItem(
                  value: (s['id'] as num).toInt(),
                  child: Text('${s['subnet']}  [${s['id']}]', style: monoStyle),
                ),
            ],
            onChanged: (v) => setState(() => _f.subnetId = v),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<int?>(
            initialValue: daemonIds.contains(_f.daemonId) ? _f.daemonId : null,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Daemon'),
            items: [
              const DropdownMenuItem(value: null, child: Text('Any')),
              for (final d in widget.daemons)
                DropdownMenuItem(value: (d['id'] as num).toInt(), child: Text('${d['label'] ?? d['name']}')),
            ],
            onChanged: (v) => setState(() => _f.daemonId = v),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<String?>(
                initialValue: _f.sortField,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Sort by'),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Default')),
                  for (final e in _leaseSortFields.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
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
            TextButton(onPressed: () => Navigator.pop(context, _LeaseFilter()), child: const Text('Reset')),
            const Spacer(),
            FilledButton(onPressed: () => Navigator.pop(context, _f), child: const Text('Apply')),
          ]),
        ]),
      ),
    );
  }
}

/// Validates lease lookup text like the web UI's lease search page.
String? _validateLookup(String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  final st = RegExp(r'^state:\s*(\S*)\s*$').firstMatch(t);
  if (st != null) {
    final s = st[1]!.trim();
    if (s.isEmpty) return 'Specify lease state.';
    if (s != 'declined') {
      return 'declined'.startsWith(s)
          ? 'Use state:declined to search declined leases.'
          : 'Searching leases in the $s state is unsupported.';
    }
    return null;
  }
  if (RegExp(r'^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){1,2}((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.?)?$').hasMatch(t)) {
    return 'Please enter the complete IPv4 address.';
  }
  if (t == ':') return 'Invalid single colon.';
  if (t.length >= 2 && t.endsWith(':') && t[t.length - 2] != ':') return 'Invalid trailing colon.';
  if (t.startsWith(':') && (t.length < 2 || t[1] != ':')) return 'Invalid leading colon.';
  if (RegExp(r'(?:\s+:|:\s+)').hasMatch(t)) return 'Invalid whitespace near a colon.';
  if (RegExp(r':{3,}').hasMatch(t)) return 'Invalid multiple consecutive colons.';
  if (RegExp('::').allMatches(t).length > 1) return 'Invalid IPv6 address.';
  return null;
}

class _LeaseLookup extends StatefulWidget {
  const _LeaseLookup();

  @override
  State<_LeaseLookup> createState() => _LeaseLookupState();
}

class _LeaseLookupState extends State<_LeaseLookup> {
  final _ctl = TextEditingController();
  String? _invalid;
  bool _searching = false;
  String? _last;
  List<Json> _leases = const [];
  List<Json> _erred = const [];
  Set<int> _conflicts = const {};

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final text = _ctl.text.trim();
    setState(() => _invalid = _validateLookup(text));
    if (text.isEmpty || _invalid != null) return;
    setState(() {
      _searching = true;
      _last = text;
      _leases = const [];
      _erred = const [];
    });
    try {
      final r = await context.api.getObj('/leases', {'text': text});
      if (!mounted) return;
      setState(() {
        _leases = ((r['items'] as List?) ?? const []).cast<Json>();
        _erred = ((r['erredDaemons'] as List?) ?? const []).cast<Json>();
        _conflicts = ((r['conflicts'] as List?) ?? const []).map((e) => (e as num).toInt()).toSet();
        _searching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _searching = false);
      showError(context, 'Error searching leases for $text: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return RefreshIndicator(
      onRefresh: _search,
      child: ListView(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: TextField(
            controller: _ctl,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            onChanged: (v) => setState(() => _invalid = _validateLookup(v)),
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              hintText: 'IP, MAC, client ID, DUID or hostname',
              helperText: 'Exact match on the Kea servers (lease_cmds). Type state:declined for declined leases.',
              helperMaxLines: 2,
              errorText: _invalid,
              prefixIcon: const Icon(Icons.manage_search),
              suffixIcon: IconButton(tooltip: 'Search', icon: const Icon(Icons.arrow_forward), onPressed: _search),
            ),
          ),
        ),
        if (_erred.isNotEmpty)
          Card(
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            color: StatusColors.of(context).warn.withValues(alpha: 0.12),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(Icons.warning_amber_rounded, color: StatusColors.of(context).warn),
                  const SizedBox(width: 8),
                  const Expanded(child: Text('Some Kea servers failed to respond', style: TextStyle(fontWeight: FontWeight.w600))),
                ]),
                const SizedBox(height: 6),
                const Text('The results may be incomplete: matching leases may reside on a server that returned an error.'),
                for (final d in _erred)
                  TextButton.icon(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                    onPressed: () => context.push(DaemonDetailScreen(id: (d['id'] as num).toInt())),
                    icon: const Icon(Icons.dns_outlined, size: 18),
                    label: Text('${d['label'] ?? 'daemon ${d['id']}'}'),
                  ),
              ]),
            ),
          ),
        if (_searching)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Column(children: [CircularProgressIndicator(), SizedBox(height: 12), Text('Searching for leases on Kea servers…')]),
          )
        else if (_last == null)
          const SizedBox(
            height: 260,
            child: EmptyView(
              icon: Icons.manage_search,
              text: 'Search for leases on the Kea DHCP servers by IP address, delegated prefix, MAC address, client identifier, DHCPv6 DUID, or hostname.',
            ),
          )
        else if (_leases.isEmpty)
          SizedBox(height: 220, child: EmptyView(text: 'No leases found matching $_last.'))
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('Found ${_leases.length} lease${_leases.length > 1 ? 's' : ''} matching $_last',
                style: t.textTheme.bodySmall),
          ),
          for (final (i, l) in _leases.indexed) ...[
            if (i > 0) const Divider(indent: 16),
            LeaseTile(l, conflict: _conflicts.contains((l['id'] as num?)?.toInt())),
          ],
        ],
      ]),
    );
  }
}

String _leaseType(Object? t) => switch (t) {
      null || '' || 'V4' => 'IPv4 address',
      'IA_NA' => 'IPv6 address (IA_NA)',
      'IA_PD' => 'IPv6 prefix (IA_PD)',
      _ => '$t',
    };

String _leaseAddress(Json l) {
  final pl = l['prefixLength'];
  return '${l['ipAddress'] ?? ''}${pl is num && pl > 0 && l['leaseType'] == 'IA_PD' ? '/$pl' : ''}';
}

int? _leaseExpiry(Json l) {
  final c = l['cltt'], v = l['validLifetime'];
  if (c is! num || v is! num) return null;
  return (c + v).toInt();
}

Color _leaseStateColor(BuildContext context, Object? s) {
  final c = StatusColors.of(context);
  return switch (s) {
    null || 0 => c.ok,
    1 => c.error,
    4 => c.warn,
    _ => c.muted,
  };
}

const _leaseWidths = [5, 4, 5, 3, 4];

Widget _desktopLease(BuildContext context, Json lease) {
  final expiry = _leaseExpiry(lease);
  return DesktopColumns(widths: _leaseWidths, cells: [
    desktopCell(_leaseAddress(lease), mono: true),
    desktopCell(lease['hostname']),
    desktopCell(lease['hwAddress'] ?? lease['duid'] ?? lease['clientId'], mono: true),
    desktopCell(expiry == null ? null : Fmt.relative(expiry)),
    Text(Fmt.leaseState(lease['state']), style: TextStyle(color: _leaseStateColor(context, lease['state']))),
  ], onOpen: () => context.push(LeaseDetailScreen(lease: lease)));
}

/// List row for a lease; tapping opens [LeaseDetailScreen].
class LeaseTile extends StatelessWidget {
  const LeaseTile(this.lease, {super.key, this.conflict = false});
  final Json lease;
  final bool conflict;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l = lease;
    final ident = (l['hwAddress'] ?? l['duid'] ?? l['clientId'])?.toString();
    final hostname = l['hostname']?.toString();
    final expiry = _leaseExpiry(l);
    final meta = [
      l['subnetPrefix'] ?? 'Kea subnet ${l['localSubnetId']}',
      l['daemonLabel'],
      if (expiry != null) 'expires ${Fmt.relative(expiry)}',
    ].whereType<Object>().join(' · ');
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    return ListTile(
      title: Text(_leaseAddress(l),
          style: monoStyle.copyWith(fontSize: 15, fontWeight: FontWeight.w600, color: t.colorScheme.onSurface)),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (hostname != null && hostname.isNotEmpty) Text(hostname, overflow: TextOverflow.ellipsis),
        if (ident != null && ident.isNotEmpty)
          Text(ident, style: monoStyle.copyWith(fontSize: 12, color: t.colorScheme.onSurfaceVariant), overflow: TextOverflow.ellipsis),
        Text(meta, style: muted, overflow: TextOverflow.ellipsis),
      ]),
      trailing: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
        StatusChip(Fmt.leaseState(l['state']), color: _leaseStateColor(context, l['state'])),
        if (conflict) ...[const SizedBox(height: 4), StatusChip.error(context, 'conflict')],
      ]),
      onTap: () => context.push(LeaseDetailScreen(lease: l)),
    );
  }
}

/// All fields of a lease, with links to its subnet, daemon and the host
/// reservations of the same client.
class LeaseDetailScreen extends StatefulWidget {
  const LeaseDetailScreen({super.key, required this.lease});
  final Json lease;

  @override
  State<LeaseDetailScreen> createState() => _LeaseDetailScreenState();
}

class _LeaseDetailScreenState extends State<LeaseDetailScreen> {
  Json get l => widget.lease;
  int? _subnetId;
  String? _subnetPrefix;
  List<Json>? _hosts;
  Object? _hostsError;

  String? get _clientKey {
    for (final k in ['hwAddress', 'clientId', 'duid']) {
      final v = l[k]?.toString();
      if (v != null && v.isNotEmpty) return v;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _subnetId = (l['subnetId'] as num?)?.toInt();
    _subnetPrefix = l['subnetPrefix']?.toString();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_subnetId == null) _resolveSubnet();
      _loadHosts();
    });
  }

  /// Kea lookup results carry only the Kea subnet ID; map it to the Stork subnet.
  Future<void> _resolveSubnet() async {
    final local = l['localSubnetId'], daemon = l['daemonId'];
    if (local == null || local == 0) return;
    try {
      final p = ApiPage.from(await context.api.get('/subnets', {'localSubnetId': local, 'daemonId': daemon, 'limit': 1}));
      if (!mounted || p.items.isEmpty) return;
      setState(() {
        _subnetId = (p.items.first['id'] as num?)?.toInt();
        _subnetPrefix = p.items.first['subnet']?.toString();
      });
    } catch (_) {}
  }

  Future<void> _loadHosts() async {
    final key = _clientKey;
    if (key == null) {
      setState(() => _hosts = const []);
      return;
    }
    try {
      final p = ApiPage.from(await context.api.get('/hosts', {'text': key, 'start': 0, 'limit': 20}));
      if (mounted) setState(() => _hosts = p.items);
    } catch (e) {
      if (mounted) setState(() => _hostsError = e);
    }
  }

  Future<void> _createReservation() async {
    final mac = l['hwAddress']?.toString();
    final r = await context.push<bool>(HostFormScreen(
      presetMac: (mac == null || mac.isEmpty) ? null : mac,
      presetIp: l['leaseType'] == 'IA_PD' ? null : l['ipAddress']?.toString(),
      presetSubnetId: _subnetId,
    ));
    if (r == true && mounted) {
      setState(() => _hosts = null);
      _loadHosts();
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = context.session.canWrite;
    final expiry = _leaseExpiry(l);
    final cltt = l['cltt'];
    final hasClient = [l['hwAddress'], l['clientId'], l['duid']].any((v) => v != null && '$v'.isNotEmpty);
    final uc = l['userContext'];
    final hasUserContext = uc != null && !(uc is String && uc.isEmpty) && !(uc is Map && uc.isEmpty);
    return Scaffold(
      appBar: AppBar(
        title: Text(_leaseAddress(l)),
        actions: [
          IconButton(
            tooltip: 'Copy as JSON',
            icon: const Icon(Icons.copy_all),
            onPressed: () => copyToClipboard(context, const JsonEncoder.withIndent('  ').convert(l)),
          ),
          if (isDesktop(context) && canWrite)
            DesktopToolbarAction(onPressed: _createReservation, icon: Icons.bookmark_add_outlined, label: 'Create reservation'),
        ],
      ),
      floatingActionButton: canWrite && !isDesktop(context)
          ? FloatingActionButton.extended(
              onPressed: _createReservation,
              icon: const Icon(Icons.bookmark_add_outlined),
              label: const Text('Create reservation'),
            )
          : null,
      body: ListView(padding: const EdgeInsets.fromLTRB(8, 8, 8, 96), children: [
        ContentWidth(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SectionCard(
              title: 'Lease',
              trailing: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: StatusChip(Fmt.leaseState(l['state']), color: _leaseStateColor(context, l['state'])),
              ),
              children: [
                _CopyKV('Address', _leaseAddress(l), mono: true),
                KV('Type', _leaseType(l['leaseType'])),
                KV('State', Fmt.leaseState(l['state'])),
                KV(
                  'Subnet',
                  _subnetPrefix,
                  child: _subnetId == null
                      ? Text(_subnetPrefix ?? '–', style: monoStyle)
                      : _LinkText(_subnetPrefix ?? 'Subnet $_subnetId', mono: true,
                          onTap: () => context.push(SubnetDetailScreen(id: _subnetId!))),
                ),
                KV('Kea subnet ID', '${l['localSubnetId'] ?? '–'}'),
                KV(
                  'Daemon',
                  l['daemonLabel']?.toString(),
                  child: l['daemonId'] == null
                      ? null
                      : _LinkText('${l['daemonLabel'] ?? 'Daemon ${l['daemonId']}'}',
                          onTap: () => context.push(DaemonDetailScreen(id: (l['daemonId'] as num).toInt()))),
                ),
              ],
            ),
            if (hasClient)
              SectionCard(title: 'Client', children: [
                if (_nonEmpty(l['hwAddress'])) _CopyKV('HW address', '${l['hwAddress']}', mono: true),
                if (_nonEmpty(l['hwAddressSource'])) KV('HW address source', '${l['hwAddressSource']}'),
                if (_nonEmpty(l['clientId'])) _CopyKV('Client ID', '${l['clientId']}', mono: true),
                if (_nonEmpty(l['duid'])) _CopyKV('DUID', '${l['duid']}', mono: true),
                if (l['iaid'] != null && l['iaid'] != 0) KV('IAID', '${l['iaid']}'),
                if (l.containsKey('hwType') && l['hwType'] != null) KV('HW type', '${l['hwType']}'),
              ]),
            SectionCard(title: 'Timing', children: [
              if (l['preferredLifetime'] != null && l['preferredLifetime'] != 0)
                KV('Preferred lifetime', '${Fmt.duration(l['preferredLifetime'] as num)} (${l['preferredLifetime']} s)'),
              KV('Valid lifetime', l['validLifetime'] is num ? '${Fmt.duration(l['validLifetime'] as num)} (${l['validLifetime']} s)' : null),
              KV('Allocated at', cltt == null ? null : '${Fmt.dateTime(cltt)}  (${Fmt.relative(cltt)})'),
              KV('Expires at', expiry == null ? null : '${Fmt.dateTime(expiry)}  (${Fmt.relative(expiry)})'),
            ]),
            if (_nonEmpty(l['hostname']))
              SectionCard(title: 'DDNS', children: [
                _CopyKV('Hostname', '${l['hostname']}'),
                KV('Forward DDNS', l['fqdnFwd'] == true ? 'yes' : 'no'),
                KV('Reverse DDNS', l['fqdnRev'] == true ? 'yes' : 'no'),
              ]),
            if (hasUserContext)
              SectionCard(title: 'User context', children: [
                CodeBlock(l['userContext'] is String
                    ? l['userContext'] as String
                    : const JsonEncoder.withIndent('  ').convert(l['userContext'])),
              ]),
            SectionCard(
              title: 'Host reservations for this client',
              padding: false,
              children: [
                if (_hostsError != null)
                  ListTile(leading: const Icon(Icons.error_outline), title: Text('$_hostsError'))
                else if (_hosts == null)
                  const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
                else if (_hosts!.isEmpty)
                  ListTile(
                    leading: const Icon(Icons.bookmark_border),
                    title: const Text('No reservation for this client'),
                    trailing: canWrite ? TextButton(onPressed: _createReservation, child: const Text('Create')) : null,
                  )
                else
                  for (final h in _hosts!)
                    ListTile(
                      leading: const Icon(Icons.bookmark_outline),
                      title: Text('${h['hostname'] ?? 'Host ${h['id']}'}'),
                      subtitle: Text(
                        [
                          for (final r in (h['addressReservations'] as List?) ?? const []) (r as Json)['address'],
                          for (final r in (h['prefixReservations'] as List?) ?? const []) (r as Json)['address'],
                        ].join(', '),
                        style: monoStyle,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => context.push(HostDetailScreen(id: (h['id'] as num).toInt())),
                    ),
              ],
            ),
          ]),
        ),
      ]),
    );
  }
}

bool _nonEmpty(Object? v) => v != null && '$v'.isNotEmpty;

/// KV row with an explicit copy button.
class _CopyKV extends StatelessWidget {
  const _CopyKV(this.label, this.value, {this.mono = false});
  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return KV(
      label,
      value,
      mono: mono,
      child: Row(children: [
        Expanded(
          child: SelectableText(value,
              style: mono ? monoStyle.copyWith(color: t.colorScheme.onSurface) : t.textTheme.bodyMedium),
        ),
        IconButton(
          tooltip: 'Copy',
          visualDensity: VisualDensity.compact,
          iconSize: 18,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 28),
          padding: EdgeInsets.zero,
          onPressed: () => copyToClipboard(context, value),
          icon: const Icon(Icons.copy),
        ),
      ]),
    );
  }
}

class _LinkText extends StatelessWidget {
  const _LinkText(this.text, {required this.onTap, this.mono = false});
  final String text;
  final VoidCallback onTap;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme.primary;
    final style = (mono ? monoStyle : Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
        .copyWith(color: c, decoration: TextDecoration.underline, decorationColor: c);
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(onTap: onTap, child: Text(text, style: style)),
    );
  }
}

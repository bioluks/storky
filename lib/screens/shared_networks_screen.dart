import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show storkInt, storkItems;
import 'subnets_screen.dart';

bool _filled(Object? v) => v != null && '$v'.isNotEmpty;

num? _num(Object? v) => v is num ? v : null;

/// Unique address / prefix pools of the member subnets (web
/// `SharedNetworkWithUniquePools`).
(List<Json>, List<Json>) _uniquePools(Json network) {
  final pools = <String, Json>{}, pds = <String, Json>{};
  for (final s in storkItems(network['subnets'])) {
    for (final ls in storkItems(s['localSubnets'])) {
      for (final p in storkItems(ls['pools'])) {
        pools.putIfAbsent('${p['pool']}', () => p);
      }
      for (final p in storkItems(ls['prefixDelegationPools'])) {
        pds.putIfAbsent('${p['prefix']}|${p['delegatedLength']}|${p['excludedPrefix'] ?? ''}', () => p);
      }
    }
  }
  return (pools.values.toList(), pds.values.toList());
}

// ---------------------------------------------------------------------------
// Shared networks list
// ---------------------------------------------------------------------------

const _networkSortFields = <String, String>{
  'name': 'Name',
  'addr_utilization': 'Address utilization',
  'total_addresses': 'Total addresses',
  'assigned_addresses': 'Assigned addresses',
  'pd_utilization': 'Prefix utilization',
  'total_pds': 'Total prefixes',
  'assigned_pds': 'Assigned prefixes',
};

/// Shared networks list (web `shared-networks-page`): paged
/// `/shared-networks` with text, DHCP version filter and sorting.
class SharedNetworksScreen extends StatefulWidget {
  const SharedNetworksScreen({super.key});

  @override
  State<SharedNetworksScreen> createState() => _SharedNetworksScreenState();
}

class _SharedNetworksScreenState extends State<SharedNetworksScreen> {
  String _text = '';
  int? _version;
  String? _sortField;
  String _sortDir = 'asc';
  int _generation = 0;
  int? _total;

  void _reload() => setState(() {
        _generation++;
        _total = null;
      });

  Future<void> _open(int id) async {
    final r = await context.push<bool>(SharedNetworkDetailScreen(id: id));
    if (r == true) _reload();
  }

  Future<void> _create() async {
    final r = await context.push<Object?>(const SharedNetworkFormScreen());
    if (r == null || !mounted) return;
    _reload();
    if (r is int && r > 0) _open(r);
  }

  @override
  Widget build(BuildContext context) {
    final api = context.api;
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Shared networks'), actions: [
        NetworkSortButton(
          fields: _networkSortFields,
          field: _sortField,
          dir: _sortDir,
          onChanged: (f, d) => setState(() {
            _sortField = f;
            _sortDir = d;
            _total = null;
          }),
        ),
        if (isDesktop(context) && context.session.canWrite)
          DesktopToolbarAction(onPressed: _create, icon: Icons.add, label: 'Add shared network'),
      ]),
      floatingActionButton: context.session.canWrite && !isDesktop(context)
          ? FloatingActionButton.extended(
              onPressed: _create, icon: const Icon(Icons.add), label: const Text('Add shared network'))
          : null,
      body: ContentWidth(
        child: Column(children: [
          SearchField(
            hint: 'Shared network name',
            initial: _text,
            onChanged: (q) => setState(() {
              _text = q;
              _total = null;
            }),
          ),
          DhcpVersionChips(
            value: _version,
            onChanged: (v) => setState(() {
              _version = v;
              _total = null;
            }),
            trailing: _total == null
                ? null
                : Text('${Fmt.count(_total)} shared network${_total == 1 ? '' : 's'}', style: t.textTheme.bodySmall),
          ),
          Expanded(
            child: PagedList(
              key: ValueKey('$_text|$_version|$_sortField|$_sortDir|$_generation'),
              emptyText: 'No shared networks found',
              fetch: (start, limit) async {
                final p = ApiPage.from(await api.get('/shared-networks', {
                  'start': start,
                  'limit': limit,
                  'text': _text.isEmpty ? null : _text,
                  'dhcpVersion': _version,
                  'sortField': _sortField,
                  'sortDir': _sortField == null ? null : _sortDir,
                }));
                if (mounted && _total != p.total) setState(() => _total = p.total);
                return p;
              },
              itemBuilder: (ctx, n) => _NetworkTile(n, onTap: () => _open(storkInt(n['id']))),
            ),
          ),
        ]),
      ),
    );
  }
}

class _NetworkTile extends StatelessWidget {
  const _NetworkTile(this.network, {required this.onTap});
  final Json network;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final n = network;
    final v6 = n['universe'] == 6;
    final subnets = storkItems(n['subnets']);
    final stats = n['stats'] as Json?;
    final servers = storkItems(n['localSharedNetworks']).map((l) => '${l['daemonLabel'] ?? 'daemon ${l['daemonId']}'}').toList();
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final hasPd = v6 && Fmt.big(stats?['total-pds']) > BigInt.zero;
    return ListTile(
      onTap: onTap,
      title: Row(children: [
        Expanded(child: Text('${n['name'] ?? ''}', overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
        StatusChip.muted(context, v6 ? 'DHCPv6' : 'DHCPv4'),
      ]),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(
          '${subnets.length} subnet${subnets.length == 1 ? '' : 's'}'
          '${subnets.isEmpty ? '' : ': ${subnets.take(4).map((s) => s['subnet']).join(', ')}${subnets.length > 4 ? ', …' : ''}'}',
          style: muted,
          overflow: TextOverflow.ellipsis,
        ),
        if (servers.isNotEmpty) Text(servers.join(', '), style: muted, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 4),
        UtilizationBar(_num(n['addrUtilization']) ?? 0, label: statsCaption(stats, v6: v6) ?? 'addresses'),
        if (hasPd) UtilizationBar(_num(n['pdUtilization']) ?? 0, label: statsCaption(stats, v6: true, pd: true) ?? 'prefixes'),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared network detail
// ---------------------------------------------------------------------------

/// Shared network details (web `shared-network-tab`): servers, member subnets
/// with utilization, pools, statistics, cascaded parameters and options.
class SharedNetworkDetailScreen extends StatefulWidget {
  const SharedNetworkDetailScreen({super.key, required this.id});
  final int id;

  @override
  State<SharedNetworkDetailScreen> createState() => _SharedNetworkDetailScreenState();
}

class _SharedNetworkDetailScreenState extends State<SharedNetworkDetailScreen> {
  final _view = GlobalKey<AsyncViewState<Json>>();
  bool _changed = false;

  Future<void> _edit() async {
    final r = await context.push<Object?>(SharedNetworkFormScreen(id: widget.id));
    if (r != null && mounted) {
      _changed = true;
      _view.currentState?.reload();
    }
  }

  Future<void> _addSubnet() async {
    final r = await context.push<Object?>(const SubnetFormScreen());
    if (r != null && mounted) {
      _changed = true;
      _view.currentState?.reload();
    }
  }

  Future<void> _openSubnet(int id) async {
    final r = await context.push<bool>(SubnetDetailScreen(id: id));
    if (r == true && mounted) {
      _changed = true;
      _view.currentState?.reload();
    }
  }

  Future<void> _delete(Json n) async {
    final subnets = storkItems(n['subnets']).length;
    final ok = await confirm(context,
        title: 'Delete shared network',
        message: 'Are you sure that you want to permanently delete shared network ${n['name']}'
            '${subnets > 0 ? ' and its $subnets subnet${subnets == 1 ? '' : 's'}' : ''}?');
    if (!ok || !mounted) return;
    final api = context.api;
    final r = await runBusy(context, () async {
      await api.delete('/shared-networks/${widget.id}');
      return true;
    }, success: 'Shared network ${n['name']} deleted');
    if (r == true && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) Navigator.pop(context, _changed);
        },
        child: AsyncView<Json>(
          key: _view,
          loader: () => context.api.getObj('/shared-networks/${widget.id}'),
          builder: (ctx, n, reload) => _build(ctx, n, reload),
        ),
      );

  Widget _build(BuildContext context, Json n, Future<void> Function() reload) {
    final canWrite = context.session.canWrite;
    final t = Theme.of(context);
    final v6 = n['universe'] == 6;
    final locals = storkItems(n['localSharedNetworks']);
    final subnets = storkItems(n['subnets']);
    final (pools, pds) = _uniquePools(n);
    const levels = ['Shared network', 'Global'];
    List<Json?> paramLevels(Json l) {
      final k = l['keaConfigSharedNetworkParameters'] as Json?;
      return [k?['sharedNetworkLevelParameters'] as Json?, k?['globalParameters'] as Json?];
    }

    List<List<Json>> optionLevels(Json l) => [for (final p in paramLevels(l)) storkItems(p?['options'])];
    final equalOptions = sameJson(locals.map(optionLevels));

    return Scaffold(
      appBar: AppBar(title: Text('${n['name'] ?? 'Shared network'}'), actions: [
        if (canWrite && locals.isNotEmpty) IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined), onPressed: _edit),
        if (canWrite)
          PopupMenuButton<String>(
            onSelected: (v) => switch (v) {
              'subnet' => _addSubnet(),
              'delete' => _delete(n),
              _ => null,
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'subnet', child: ListTile(leading: Icon(Icons.add), title: Text('Add subnet'))),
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
        onRefresh: reload,
        child: ListView(padding: const EdgeInsets.fromLTRB(8, 8, 8, 32), children: [
          ContentWidth(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SectionCard(title: 'Shared network', children: [
                KV('Name', '${n['name'] ?? ''}'),
                KV('Family', v6 ? 'DHCPv6' : 'DHCPv4'),
                KV('Subnets', '${subnets.length}'),
              ]),
              DhcpServersCard(title: 'DHCP servers using the shared network', locals: locals),
              SectionCard(title: 'Subnets', padding: false, children: [
                if (subnets.isEmpty)
                  ListTile(title: Text('No subnets configured.', style: TextStyle(color: t.colorScheme.onSurfaceVariant))),
                for (final (i, s) in subnets.indexed) ...[
                  if (i > 0) const Divider(indent: 16),
                  SubnetTile(s, showSharedNetwork: false, onTap: () => _openSubnet(storkInt(s['id']))),
                ],
              ]),
              SectionCard(title: 'Pools', children: [
                if (pools.isEmpty && pds.isEmpty) Text('No pools configured.', style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
                for (final p in pools) AddressPoolBar(p),
                for (final p in pds) DelegatedPrefixBar(p),
              ]),
              if (n['addrUtilization'] != null || n['pdUtilization'] != null || n['stats'] != null)
                NetworkStatsCard(network: n, v6: v6),
              if (locals.isNotEmpty) ...[
                SectionCard(title: 'DHCP parameters', padding: false, children: [
                  CascadedParametersBoard(
                    levels: levels,
                    data: [for (final l in locals) NamedParameters('${l['daemonLabel'] ?? 'daemon ${l['daemonId']}'}', paramLevels(l))],
                  ),
                ]),
                for (final (i, l) in locals.indexed)
                  if (i == 0 || !equalOptions)
                    SectionCard(
                      title: 'DHCP options · ${equalOptions ? 'all servers' : '${l['daemonLabel'] ?? 'daemon ${l['daemonId']}'}'}',
                      children: [DhcpOptionSetView(levels: const ['shared network', 'global'], options: optionLevels(l))],
                    ),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Shared network form (create / edit through the Stork config transaction API)
// ---------------------------------------------------------------------------

/// Creates or edits a shared network, mirroring web `shared-network-form`:
/// begins a config transaction, submits a SharedNetwork body (the begin
/// network deep-copied with the edits applied, subnets kept in sync with the
/// selected servers) and cancels the transaction when leaving without saving.
/// Pops with the new shared network ID after a create, `true` after an update.
class SharedNetworkFormScreen extends StatefulWidget {
  const SharedNetworkFormScreen({super.key, this.id});
  final int? id;

  @override
  State<SharedNetworkFormScreen> createState() => _SharedNetworkFormScreenState();
}

class _SharedNetworkFormScreenState extends State<SharedNetworkFormScreen> {
  final _form = GlobalKey<FormState>();
  StorkApi? _api;
  int? _txId;
  bool _saved = false;
  bool _loading = true;
  bool _dirty = false;
  Object? _beginError;

  List<Json> _daemons = const [];
  List<String> _names4 = const [];
  List<String> _names6 = const [];
  Json? _orig;

  final _name = TextEditingController();
  int _universe = 4;
  final Set<int> _selected = {};
  final _timers = KeaTimersDraft();
  final List<DhcpOptionDraft> _options = [];
  bool _optionsDirty = false;
  bool _splitWarning = false;

  bool get _isUpdate => widget.id != null;
  String get _base => _isUpdate ? '/shared-networks/${widget.id}/transaction' : '/shared-networks/new/transaction';
  bool get _v6 => _universe == 6;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _begin());
  }

  @override
  void dispose() {
    final tx = _txId;
    if (!_saved && tx != null) {
      _api?.delete('$_base/$tx').catchError((_) => null);
    }
    _name.dispose();
    _timers.dispose();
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
        _api!.delete('$_base/${r['id']}').catchError((_) => null);
        return;
      }
      setState(() {
        _txId = storkInt(r['id']);
        _daemons = storkItems(r['daemons']).where((d) => d['name'] == 'dhcp4' || d['name'] == 'dhcp6').toList();
        _names4 = [for (final s in (r['sharedNetworks4'] as List?) ?? const []) '$s'];
        _names6 = [for (final s in (r['sharedNetworks6'] as List?) ?? const []) '$s'];
        if (r['sharedNetwork'] is Json) {
          _initFrom(jsonCopy(r['sharedNetwork'] as Json));
        } else {
          _universe = _daemons.any((d) => d['name'] == 'dhcp4') || _daemons.isEmpty ? 4 : 6;
          _selected.addAll(_familyDaemons().map((d) => storkInt(d['id'])));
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

  void _initFrom(Json n) {
    _orig = n;
    _name.text = '${n['name'] ?? ''}';
    _universe = n['universe'] == 6 ? 6 : 4;
    final locals = storkItems(n['localSharedNetworks']);
    _selected.addAll(locals.map((l) => storkInt(l['daemonId'])));
    Json? params(Json l) => (l['keaConfigSharedNetworkParameters'] as Json?)?['sharedNetworkLevelParameters'] as Json?;
    final p = locals.isEmpty ? null : params(locals.first);
    _timers.load(p);
    for (final o in storkItems(p?['options'])) {
      _options.add(DhcpOptionDraft.fromJson(o));
    }
    _splitWarning = !sameJson(locals.map((l) {
      final pp = params(l);
      return [pp?['validLifetime'], pp?['renewTimer'], pp?['rebindTimer'], pp?['options']];
    }));
  }

  List<Json> _familyDaemons() => _daemons.where((d) => d['name'] == (_v6 ? 'dhcp6' : 'dhcp4')).toList();

  void _touch() {
    if (_dirty) return;
    _dirty = true;
    if (mounted) setState(() {});
  }

  String? _validateName(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'Required';
    if (s == '${_orig?['name'] ?? ''}'.trim()) return null;
    if ([..._names4, ..._names6].contains(s)) return 'A shared network with this name already exists';
    return null;
  }

  /// Builds the SharedNetwork body like web `shared-network-form` onSubmit.
  Json _buildNetwork() {
    final orig = _orig;
    final net = orig == null ? <String, dynamic>{} : jsonCopy(orig);
    final origLocals = storkItems(orig?['localSharedNetworks']);
    net
      ..['name'] = _name.text.trim()
      ..['universe'] = _universe;
    if (_isUpdate) net['id'] = widget.id;
    final locals = <Json>[];
    for (final d in _daemons) {
      final id = storkInt(d['id']);
      if (!_selected.contains(id)) continue;
      final own = origLocals.where((l) => storkInt(l['daemonId']) == id).firstOrNull;
      final base = own ?? origLocals.firstOrNull;
      final l = base == null ? <String, dynamic>{} : jsonCopy(base);
      l
        ..['daemonId'] = id
        ..remove('daemonLabel');
      final params = ((l['keaConfigSharedNetworkParameters'] as Json?)?['sharedNetworkLevelParameters'] as Json?) ??
          <String, dynamic>{};
      params.remove('optionsHash');
      l['keaConfigSharedNetworkParameters'] = {'sharedNetworkLevelParameters': params};
      _timers.apply(params, force: base == null);
      if (_optionsDirty || base == null) {
        params['options'] = [for (final o in _options) o.toJson(_universe)];
      }
      locals.add(l);
    }
    net['localSharedNetworks'] = locals;
    // Keep the member subnets on exactly the shared network's servers.
    final subnets = storkItems(net['subnets']);
    for (final s in subnets) {
      final ls = storkItems(s['localSubnets']).where((x) => _selected.contains(storkInt(x['daemonId']))).toList();
      final template = storkItems(s['localSubnets']).firstOrNull;
      if (template != null) {
        for (final l in locals) {
          final id = storkInt(l['daemonId']);
          if (!ls.any((x) => storkInt(x['daemonId']) == id)) ls.add(jsonCopy(template)..['daemonId'] = id);
        }
      }
      for (final x in ls) {
        x.remove('daemonLabel');
      }
      s['localSubnets'] = ls;
    }
    net['subnets'] = subnets;
    return net;
  }

  Future<void> _submit() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    if (_selected.isEmpty) {
      showError(context, 'Select at least one DHCP server');
      return;
    }
    for (final o in _options) {
      if (o.fields.isEmpty) {
        showError(context, 'Option ${o.code.text} has no values');
        return;
      }
    }
    final body = _buildNetwork();
    final origCount = storkItems(_orig?['localSharedNetworks']).length;
    if (_isUpdate && storkItems(body['subnets']).isNotEmpty && _selected.length != origCount) {
      final ok = await confirm(context,
          title: 'Change servers?',
          message: 'The member subnets will be moved to the selected servers as well.',
          action: 'Continue',
          destructive: false);
      if (!ok || !mounted) return;
    }
    final api = context.api;
    final r = await runBusy(context, () async => await api.post('$_base/$_txId/submit', body: body) ?? true,
        success: _isUpdate ? 'Shared network updated' : 'Shared network ${body['name']} created');
    if (r == null || !mounted) return;
    _saved = true;
    final newId = r is Json ? storkInt(r['sharedNetworkId']) : 0;
    Navigator.pop(context, _isUpdate || newId == 0 ? true : newId);
  }

  @override
  Widget build(BuildContext context) {
    final title = _isUpdate ? 'Edit shared network' : 'New shared network';
    if (_loading) {
      return Scaffold(appBar: AppBar(title: Text(title)), body: const Center(child: CircularProgressIndicator()));
    }
    if (_beginError != null) {
      return Scaffold(appBar: AppBar(title: Text(title)), body: ErrorView(error: _beginError, onRetry: _begin));
    }
    final t = Theme.of(context);
    final hasV4 = _daemons.any((d) => d['name'] == 'dhcp4');
    final hasV6 = _daemons.any((d) => d['name'] == 'dhcp6');
    final subnetCount = storkItems(_orig?['subnets']).length;
    return PopScope(
      canPop: !_dirty || _saved,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await confirmDiscard(context) && context.mounted) {
          _dirty = false;
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(title: Text(title), actions: [TextButton(onPressed: _submit, child: const Text('Save'))]),
        body: Form(
          key: _form,
          onChanged: _touch,
          child: ListView(padding: const EdgeInsets.fromLTRB(8, 8, 8, 32), children: [
            ContentWidth(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (_daemons.isEmpty)
                  FormNotice(
                    color: StatusColors.of(context).warn,
                    text: 'No DHCP servers can be edited. Shared networks can only be managed on Kea servers with the '
                        'libdhcp_subnet_cmds or libdhcp_cb_cmds hook loaded.',
                  ),
                if (_splitWarning)
                  FormNotice(
                    color: StatusColors.of(context).warn,
                    text: 'The servers use different lifetimes or options for this shared network. The values of the first '
                        'server are shown; a field you change is applied to all selected servers.',
                  ),
                SectionCard(title: 'Shared network', children: [
                  TextFormField(
                    controller: _name,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: 'Name'),
                    validator: _validateName,
                  ),
                  if (!_isUpdate && hasV4 && hasV6) ...[
                    const SizedBox(height: 12),
                    SegmentedButton<int>(
                      segments: const [
                        ButtonSegment(value: 4, label: Text('DHCPv4')),
                        ButtonSegment(value: 6, label: Text('DHCPv6')),
                      ],
                      selected: {_universe},
                      onSelectionChanged: (s) => setState(() {
                        _touch();
                        _universe = s.first;
                        _selected
                          ..clear()
                          ..addAll(_familyDaemons().map((d) => storkInt(d['id'])));
                        for (final o in _options) {
                          o.dispose();
                        }
                        _options.clear();
                      }),
                    ),
                  ],
                ]),
                SectionCard(title: 'DHCP servers', children: [
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    for (final d in _familyDaemons())
                      FilterChip(
                        label: Text('${d['label'] ?? '${Fmt.daemonName(d['name'])} ${d['id']}'}'),
                        selected: _selected.contains(storkInt(d['id'])),
                        onSelected: (on) => setState(() {
                          _touch();
                          final id = storkInt(d['id']);
                          on ? _selected.add(id) : _selected.remove(id);
                        }),
                      ),
                  ]),
                  if (_familyDaemons().isEmpty) Text('No ${_v6 ? 'DHCPv6' : 'DHCPv4'} servers available.', style: t.textTheme.bodySmall),
                  if (subnetCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('Changing servers also changes them for the $subnetCount member subnet${subnetCount == 1 ? '' : 's'}.',
                          style: t.textTheme.bodySmall),
                    ),
                ]),
                SectionCard(title: 'Lease lifetimes', children: [
                  _timers.fields(context, inheritedHint: 'Empty: inherited from the global level'),
                ]),
                SectionCard(
                  title: 'DHCP options',
                  trailing: TextButton.icon(
                    onPressed: () => setState(() {
                      _touch();
                      _optionsDirty = true;
                      _options.add(DhcpOptionDraft());
                    }),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add option'),
                  ),
                  children: [
                    if (_options.isEmpty)
                      Text('No shared-network-level options.', style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
                    for (final (i, o) in _options.indexed)
                      DhcpOptionDraftEditor(
                        key: ObjectKey(o),
                        draft: o,
                        v6: _v6,
                        onChanged: () {
                          _touch();
                          _optionsDirty = true;
                        },
                        onRemove: () => setState(() {
                          _touch();
                          _optionsDirty = true;
                          _options.removeAt(i).dispose();
                        }),
                      ),
                  ],
                ),
                if (_isUpdate && _filled(_orig?['name']))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text('Member subnets are kept unchanged; edit them from their own pages.', style: t.textTheme.bodySmall),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                    onPressed: _submit, icon: const Icon(Icons.check), label: Text(_isUpdate ? 'Save shared network' : 'Create shared network')),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

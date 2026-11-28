import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show DaemonDetailScreen, storkInt, storkItems;

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

const _secretKeys = {'password', 'secret'};

/// Inner DHCP configuration (`Dhcp4` / `Dhcp6`) of a `KeaDaemonConfig`.
Json _dhcpConfig(Json daemonConfig) {
  final c = daemonConfig['config'];
  if (c is! Json) return const {};
  final inner = c['Dhcp4'] ?? c['Dhcp6'];
  return inner is Json ? inner : const {};
}

/// Copy of [v] with secret values replaced by a placeholder.
Object? _masked(Object? v) {
  if (v is Map) {
    return {
      for (final e in v.entries) '${e.key}': _secretKeys.contains(e.key) && e.value != null ? '******' : _masked(e.value),
    };
  }
  if (v is List) return [for (final x in v) _masked(x)];
  return v;
}

/// Kea parameters holding a number of seconds.
bool _isSeconds(String key) =>
    key.endsWith('-lifetime') ||
    key == 'renew-timer' ||
    key == 'rebind-timer' ||
    key == 'decline-probation-period' ||
    key == 'hold-reclaimed-time' ||
    key == 'cache-max-age';

String _fmtValue(String key, Object? v) {
  if (v == null) return 'null';
  if (_secretKeys.contains(key)) return '******';
  if (v is num && _isSeconds(key) && v > 0) return '$v (${Fmt.duration(v)})';
  if (v is List) {
    if (v.isEmpty) return '(none)';
    if (v.every((e) => e is! Map && e is! List)) return v.join(', ');
  }
  if (v is Map || v is List) return jsonEncode(_masked(v));
  if (v is String && v.isEmpty) return '""';
  return '$v';
}

bool _versionAtLeast(String? version, int major, int minor) {
  final m = RegExp(r'^(\d+)\.(\d+)').firstMatch(version ?? '');
  if (m == null) return true;
  final a = int.parse(m.group(1)!), b = int.parse(m.group(2)!);
  return a > major || (a == major && b >= minor);
}

// ---------------------------------------------------------------------------
// DHCP options (REST `DHCPOption` format)
// ---------------------------------------------------------------------------

const _v4OptNames = {
  1: 'subnet-mask',
  2: 'time-offset',
  3: 'routers',
  4: 'time-servers',
  6: 'domain-name-servers',
  12: 'host-name',
  15: 'domain-name',
  26: 'interface-mtu',
  28: 'broadcast-address',
  42: 'ntp-servers',
  44: 'netbios-name-servers',
  66: 'tftp-server-name',
  67: 'boot-file-name',
  69: 'smtp-server',
  119: 'domain-search',
};

const _v6OptNames = {
  21: 'sip-server-dns',
  22: 'sip-server-addr',
  23: 'dns-servers',
  24: 'domain-search',
  31: 'sntp-servers',
  59: 'bootfile-url',
};

/// Default field type of the standard options above.
const _optFieldType = {
  1: 'ipv4-address',
  2: 'int32',
  3: 'ipv4-address',
  4: 'ipv4-address',
  6: 'ipv4-address',
  12: 'string',
  15: 'fqdn',
  26: 'uint16',
  28: 'ipv4-address',
  42: 'ipv4-address',
  44: 'ipv4-address',
  66: 'string',
  67: 'string',
  69: 'ipv4-address',
  119: 'fqdn',
};

const _v6OptFieldType = {
  21: 'fqdn',
  22: 'ipv6-address',
  23: 'ipv6-address',
  24: 'fqdn',
  31: 'ipv6-address',
  59: 'string',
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
  'psid',
];

String _optionLabel(Json o, bool v6) {
  final code = storkInt(o['code']);
  final name = (v6 ? _v6OptNames : _v4OptNames)[code];
  return name == null ? 'Option $code' : '$name ($code)';
}

String _fieldText(Json f) {
  final v = [for (final x in (f['values'] as List?) ?? const []) '$x'];
  return (f['fieldType'] == 'ipv6-prefix' || f['fieldType'] == 'psid') && v.length == 2 ? '${v[0]}/${v[1]}' : v.join(' ');
}

String _optionValues(Json o) {
  final fields = storkItems(o['fields']);
  if (fields.isEmpty) return '(empty)';
  return fields.map(_fieldText).join(', ');
}

class _OptionsView extends StatelessWidget {
  const _OptionsView(this.options, {required this.v6, this.depth = 0});
  final List<Json> options;
  final bool v6;
  final int depth;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    if (options.isEmpty) {
      return Text('No global options', style: TextStyle(color: t.colorScheme.onSurfaceVariant));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final o in options)
        Padding(
          padding: EdgeInsets.only(left: depth * 16.0, top: 4, bottom: 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(_optionLabel(o, v6), style: const TextStyle(fontWeight: FontWeight.w600))),
              if (o['alwaysSend'] == true) StatusChip.muted(context, 'always sent'),
              if (o['neverSend'] == true) StatusChip.muted(context, 'never sent'),
            ]),
            SelectableText(_optionValues(o), style: monoStyle.copyWith(color: t.colorScheme.onSurface)),
            if ('${o['encapsulate'] ?? ''}'.isNotEmpty) Text('encapsulates ${o['encapsulate']}', style: t.textTheme.bodySmall),
            if ((o['clientClasses'] as List?)?.isNotEmpty == true)
              Text('classes: ${(o['clientClasses'] as List).join(', ')}', style: t.textTheme.bodySmall),
            if (storkItems(o['options']).isNotEmpty) _OptionsView(storkItems(o['options']), v6: v6, depth: depth + 1),
          ]),
        ),
    ]);
  }
}

// ---------------------------------------------------------------------------
// Global configuration: daemon list
// ---------------------------------------------------------------------------

/// Kea DHCP daemons whose global configuration can be viewed and edited
/// (mirrors the web `kea-global-configuration-page`).
class GlobalConfigScreen extends StatelessWidget {
  const GlobalConfigScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Global configuration')),
        body: AsyncView<List<Json>>(
          loader: () async {
            final r = await context.api.getObj('/daemons', {'start': 0, 'limit': 1000});
            return storkItems(r['items']).where((d) => d['name'] == 'dhcp4' || d['name'] == 'dhcp6').toList()
              ..sort((a, b) => '${a['name']}${a['label']}'.compareTo('${b['name']}${b['label']}'));
          },
          builder: (context, daemons, reload) => RefreshIndicator(
            onRefresh: reload,
            child: ContentWidth(
              child: daemons.isEmpty
                  ? ListView(children: const [SizedBox(height: 320, child: EmptyView(text: 'No Kea DHCP servers found.'))])
                  : ListView.separated(
                      itemCount: daemons.length + 1,
                      separatorBuilder: (_, i) => i == 0 ? const SizedBox.shrink() : const Divider(indent: 16),
                      itemBuilder: (context, i) {
                        if (i == 0) {
                          return const SectionHeader('Kea DHCP servers');
                        }
                        final d = daemons[i - 1];
                        final id = storkInt(d['id']);
                        final c = StatusColors.of(context);
                        final ok = d['active'] == true && d['monitored'] != false;
                        return ListTile(
                          leading: Icon(Icons.dns_outlined, color: ok ? c.ok : c.muted),
                          title: Text('${d['label'] ?? Fmt.daemonName(d['name'])}'),
                          subtitle: Text([
                            Fmt.daemonName(d['name']),
                            if ('${d['version'] ?? ''}'.isNotEmpty) 'Kea ${d['version']}',
                            if ('${d['machineLabel'] ?? ''}'.isNotEmpty) '${d['machineLabel']}',
                          ].join(' · ')),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => context.push(_DaemonGlobalConfigScreen(daemonId: id, title: '${d['label'] ?? 'Daemon $id'}')),
                        );
                      },
                    ),
            ),
          ),
        ),
      );
}

// ---------------------------------------------------------------------------
// Global configuration of a single daemon (view)
// ---------------------------------------------------------------------------

const _excludedKeys = {
  'client-classes',
  'config-control',
  'hooks-libraries',
  'loggers',
  'option-data',
  'option-def',
  'reservations',
  'subnet4',
  'subnet6',
  'shared-networks',
};

const _lifetimeKeys = {
  'valid-lifetime',
  'min-valid-lifetime',
  'max-valid-lifetime',
  'preferred-lifetime',
  'min-preferred-lifetime',
  'max-preferred-lifetime',
  'renew-timer',
  'rebind-timer',
  'calculate-tee-times',
  't1-percent',
  't2-percent',
  'decline-probation-period',
};

const _groupOrder = [
  'Lifetimes and timers',
  'DDNS',
  'Cache',
  'Expired leases processing',
  'Allocator',
  'Reservations',
  'Other',
];

String _groupOf(String key) {
  if (_lifetimeKeys.contains(key)) return 'Lifetimes and timers';
  if (key.startsWith('ddns-') || key == 'dhcp-ddns' || key.startsWith('hostname-char-')) return 'DDNS';
  if (key.startsWith('cache-')) return 'Cache';
  if (key == 'expired-leases-processing') return 'Expired leases processing';
  if (key == 'allocator' || key == 'pd-allocator') return 'Allocator';
  if (key.startsWith('reservation') ||
      key == 'host-reservation-identifiers' ||
      key == 'early-global-reservations-lookup' ||
      key == 'ip-reservations-unique' ||
      key == 'reservations-lookup-first') {
    return 'Reservations';
  }
  return 'Other';
}

class _DaemonGlobalConfigScreen extends StatefulWidget {
  const _DaemonGlobalConfigScreen({required this.daemonId, required this.title});
  final int daemonId;
  final String title;

  @override
  State<_DaemonGlobalConfigScreen> createState() => _DaemonGlobalConfigScreenState();
}

class _DaemonGlobalConfigScreenState extends State<_DaemonGlobalConfigScreen> {
  final _view = GlobalKey<AsyncViewState<Json>>();
  Json? _data;

  Future<void> _edit() async {
    final r = await context.push<bool>(_GlobalParamsFormScreen(daemonId: widget.daemonId, title: widget.title));
    if (r == true) await _view.currentState?.reload();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    final canEdit = s.canWrite && _data?['editable'] == true;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Raw configuration',
            icon: const Icon(Icons.data_object),
            onPressed: () => context.push(DaemonConfigScreen(daemonId: widget.daemonId)),
          ),
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => _view.currentState?.reload()),
          if (isDesktop(context) && canEdit)
            DesktopToolbarAction(onPressed: _edit, icon: Icons.edit, label: 'Edit'),
        ],
      ),
      floatingActionButton: canEdit && !isDesktop(context)
          ? FloatingActionButton.extended(onPressed: _edit, icon: const Icon(Icons.edit), label: const Text('Edit'))
          : null,
      body: AsyncView<Json>(
        key: _view,
        loader: () async {
          final d = await context.api.getObj('/daemons/${widget.daemonId}/config');
          if (mounted) setState(() => _data = d);
          return d;
        },
        builder: (context, d, reload) => RefreshIndicator(
          onRefresh: reload,
          child: ListView(padding: const EdgeInsets.fromLTRB(8, 8, 8, 88), children: [
            ContentWidth(child: _GlobalConfigView(data: d, daemonId: widget.daemonId)),
          ]),
        ),
      ),
    );
  }
}

class _GlobalConfigView extends StatelessWidget {
  const _GlobalConfigView({required this.data, required this.daemonId});
  final Json data;
  final int daemonId;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final g = _dhcpConfig(data);
    final v6 = data['daemonName'] == 'dhcp6' || (data['config'] as Json?)?.containsKey('Dhcp6') == true;
    final groups = <String, List<Widget>>{for (final n in _groupOrder) n: []};
    final keys = g.keys.toList()..sort();
    for (final k in keys) {
      if (_excludedKeys.contains(k)) continue;
      final v = g[k];
      final group = groups[_groupOf(k)]!;
      if (v is Map && v.isNotEmpty) {
        final sub = v.keys.map((e) => '$e').toList()..sort();
        for (final sk in sub) {
          group.add(KV('$k › $sk', _fmtValue(sk, v[sk]), mono: true));
        }
      } else {
        group.add(KV(k, _fmtValue(k, v), mono: true));
      }
    }
    final globalRes = (g['reservations'] as List?)?.length ?? 0;
    groups['Reservations']!.add(KV('global reservations', '$globalRes in the configuration file'));

    final restOptions = storkItems((data['options'] as Json?)?['options']);
    final rawOptions = storkItems(g['option-data']);
    final hooks = storkItems(g['hooks-libraries']);
    final editable = data['editable'] == true;

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionCard(title: 'Server', children: [
        KV('Server', '${data['daemonLabel'] ?? ''}'),
        KV('Type', Fmt.daemonName(data['daemonName'])),
        KV('Version', '${data['daemonVersion'] ?? ''}'),
        if (!editable)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Editing is disabled because the daemon is inactive or not monitored.',
                style: t.textTheme.bodySmall?.copyWith(color: StatusColors.of(context).warn)),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.memory, size: 18),
              label: const Text('Daemon'),
              onPressed: () => context.push(DaemonDetailScreen(id: daemonId)),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.data_object, size: 18),
              label: const Text('Raw configuration'),
              onPressed: () => context.push(DaemonConfigScreen(daemonId: daemonId)),
            ),
          ]),
        ),
      ]),
      for (final n in _groupOrder)
        if (groups[n]!.isNotEmpty) SectionCard(title: n, children: groups[n]!),
      SectionCard(title: 'Global DHCP options', children: [
        if (restOptions.isNotEmpty || rawOptions.isEmpty)
          _OptionsView(restOptions, v6: v6)
        else
          for (final o in rawOptions)
            KV('${o['name'] ?? 'code ${o['code']}'}${o['code'] != null ? ' (${o['code']})' : ''}', '${o['data'] ?? ''}', mono: true),
      ]),
      SectionCard(
        title: 'Hooks libraries',
        padding: false,
        children: [
          if (hooks.isEmpty)
            const ListTile(dense: true, title: Text('No hooks libraries configured'))
          else
            for (final h in hooks) _HookTile(hook: h),
        ],
      ),
    ]);
  }
}

class _HookTile extends StatelessWidget {
  const _HookTile({required this.hook});
  final Json hook;

  @override
  Widget build(BuildContext context) {
    final lib = '${hook['library'] ?? ''}';
    final name = lib.split('/').last;
    final params = hook['parameters'];
    final hasParams = params is Map && params.isNotEmpty;
    if (!hasParams) {
      return ListTile(
        dense: true,
        leading: const Icon(Icons.extension_outlined),
        title: Text(name),
        subtitle: name == lib ? null : Text(lib, style: monoStyle),
        onLongPress: () => copyToClipboard(context, lib),
      );
    }
    return ExpansionTile(
      leading: const Icon(Icons.extension_outlined),
      title: Text(name),
      subtitle: Text('Parameters: ${params.keys.join(', ')}', overflow: TextOverflow.ellipsis),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        if (name != lib) Align(alignment: Alignment.centerLeft, child: SelectableText(lib, style: monoStyle)),
        const SizedBox(height: 8),
        CodeBlock(const JsonEncoder.withIndent('  ').convert(_masked(params))),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Global parameters form (config transaction)
// ---------------------------------------------------------------------------

enum _Kind { integer, decimal, boolean, text, choice, identifiers }

class _Param {
  const _Param(this.key, this.path, this.kind, {this.choices = const [], this.only, this.hint});

  /// camelCase field of `KeaConfigurableGlobalParameters`.
  final String key;

  /// Location in the Kea configuration.
  final List<String> path;
  final _Kind kind;
  final List<String> choices;

  /// 'dhcp4' or 'dhcp6' when the parameter applies to one server type only.
  final String? only;
  final String? hint;

  String get label => path.join(' › ');
}

const _allocators = ['iterative', 'random', 'flq'];

const _formSections = <(String, List<_Param>)>[
  ('Lifetimes', [
    _Param('validLifetime', ['valid-lifetime'], _Kind.integer, hint: 'seconds'),
  ]),
  ('Allocation and cache', [
    _Param('allocator', ['allocator'], _Kind.choice, choices: _allocators),
    _Param('pdAllocator', ['pd-allocator'], _Kind.choice, choices: _allocators, only: 'dhcp6'),
    _Param('authoritative', ['authoritative'], _Kind.boolean, only: 'dhcp4'),
    _Param('echoClientId', ['echo-client-id'], _Kind.boolean, only: 'dhcp4'),
    _Param('cacheThreshold', ['cache-threshold'], _Kind.decimal, hint: '0 – 1'),
  ]),
  ('Reservations', [
    _Param('hostReservationIdentifiers', ['host-reservation-identifiers'], _Kind.identifiers),
    _Param('earlyGlobalReservationsLookup', ['early-global-reservations-lookup'], _Kind.boolean),
    _Param('reservationsGlobal', ['reservations-global'], _Kind.boolean),
    _Param('reservationsInSubnet', ['reservations-in-subnet'], _Kind.boolean),
    _Param('reservationsOutOfPool', ['reservations-out-of-pool'], _Kind.boolean),
  ]),
  ('DDNS', [
    _Param('ddnsSendUpdates', ['ddns-send-updates'], _Kind.boolean),
    _Param('ddnsOverrideClientUpdate', ['ddns-override-client-update'], _Kind.boolean),
    _Param('ddnsOverrideNoUpdate', ['ddns-override-no-update'], _Kind.boolean),
    _Param('ddnsReplaceClientName', ['ddns-replace-client-name'], _Kind.choice, choices: ['never', 'always', 'when-not-present']),
    _Param('ddnsGeneratedPrefix', ['ddns-generated-prefix'], _Kind.text),
    _Param('ddnsQualifyingSuffix', ['ddns-qualifying-suffix'], _Kind.text),
    _Param('ddnsUpdateOnRenew', ['ddns-update-on-renew'], _Kind.boolean),
    _Param('ddnsUseConflictResolution', ['ddns-use-conflict-resolution'], _Kind.boolean),
    _Param('ddnsConflictResolutionMode', ['ddns-conflict-resolution-mode'], _Kind.choice,
        choices: ['check-with-dhcid', 'no-check-with-dhcid', 'check-exists-with-dhcid', 'no-check-without-dhcid']),
    _Param('ddnsTTLPercent', ['ddns-ttl-percent'], _Kind.decimal, hint: '0 – 1'),
  ]),
  ('DHCP-DDNS connectivity', [
    _Param('dhcpDdnsEnableUpdates', ['dhcp-ddns', 'enable-updates'], _Kind.boolean),
    _Param('dhcpDdnsServerIP', ['dhcp-ddns', 'server-ip'], _Kind.text),
    _Param('dhcpDdnsServerPort', ['dhcp-ddns', 'server-port'], _Kind.integer),
    _Param('dhcpDdnsSenderIP', ['dhcp-ddns', 'sender-ip'], _Kind.text),
    _Param('dhcpDdnsSenderPort', ['dhcp-ddns', 'sender-port'], _Kind.integer),
    _Param('dhcpDdnsMaxQueueSize', ['dhcp-ddns', 'max-queue-size'], _Kind.integer),
    _Param('dhcpDdnsNcrProtocol', ['dhcp-ddns', 'ncr-protocol'], _Kind.choice, choices: ['UDP']),
    _Param('dhcpDdnsNcrFormat', ['dhcp-ddns', 'ncr-format'], _Kind.choice, choices: ['JSON']),
  ]),
  ('Expired leases processing', [
    _Param('expiredReclaimTimerWaitTime', ['expired-leases-processing', 'reclaim-timer-wait-time'], _Kind.integer, hint: 'seconds'),
    _Param('expiredFlushReclaimedTimerWaitTime', ['expired-leases-processing', 'flush-reclaimed-timer-wait-time'], _Kind.integer,
        hint: 'seconds'),
    _Param('expiredHoldReclaimedTime', ['expired-leases-processing', 'hold-reclaimed-time'], _Kind.integer, hint: 'seconds'),
    _Param('expiredMaxReclaimLeases', ['expired-leases-processing', 'max-reclaim-leases'], _Kind.integer),
    _Param('expiredMaxReclaimTime', ['expired-leases-processing', 'max-reclaim-time'], _Kind.integer, hint: 'milliseconds'),
    _Param('expiredUnwarnedReclaimCycles', ['expired-leases-processing', 'unwarned-reclaim-cycles'], _Kind.integer),
  ]),
];

/// Timer parameters shown read-only: the Stork API does not accept them in
/// a global parameters update.
const _readOnlyTimers = ['renew-timer', 'rebind-timer', 'calculate-tee-times', 't1-percent', 't2-percent'];

Object? _at(Json g, List<String> path) {
  Object? v = g;
  for (final p in path) {
    if (v is! Map) return null;
    v = v[p];
  }
  return v;
}

class _OptField {
  _OptField(this.type, [String value = '']) : ctl = TextEditingController(text: value);
  String type;
  final TextEditingController ctl;
}

class _OptEntry {
  _OptEntry({int? code, this.alwaysSend = false, this.neverSend = false, Json? original})
      : code = TextEditingController(text: code == null ? '' : '$code'),
        original = original ?? const {};
  final TextEditingController code;
  bool alwaysSend;
  bool neverSend;
  final List<_OptField> fields = [];

  /// Option as received from the server; unedited attributes (suboptions,
  /// client classes, encapsulated space) are submitted unchanged.
  final Json original;

  void dispose() {
    code.dispose();
    for (final f in fields) {
      f.ctl.dispose();
    }
  }
}

class _GlobalParamsFormScreen extends StatefulWidget {
  const _GlobalParamsFormScreen({required this.daemonId, required this.title});
  final int daemonId;
  final String title;

  @override
  State<_GlobalParamsFormScreen> createState() => _GlobalParamsFormScreenState();
}

class _GlobalParamsFormScreenState extends State<_GlobalParamsFormScreen> {
  final _form = GlobalKey<FormState>();
  StorkApi? _api;
  int? _txId;
  bool _loading = true;
  Object? _beginError;
  bool _saved = false;

  Json _config = const {};
  Json _g = const {};
  String _daemonName = 'dhcp4';
  String? _version;

  final Map<String, TextEditingController> _text = {};
  final Map<String, Object?> _values = {};
  List<String> _identifiers = [];
  final List<_OptEntry> _options = [];

  bool get _v6 => _daemonName == 'dhcp6';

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
      _api?.delete('/kea-global-parameters/transaction/$tx').catchError((_) => null);
    }
    for (final c in _text.values) {
      c.dispose();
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
      final r = await _api!.post('/kea-global-parameters/transaction', body: {
        'daemonIds': [widget.daemonId],
      }) as Json;
      if (!mounted) {
        _api!.delete('/kea-global-parameters/transaction/${r['id']}').catchError((_) => null);
        return;
      }
      final configs = storkItems(r['configs']);
      final c = configs.firstWhere((c) => storkInt(c['daemonId']) == widget.daemonId,
          orElse: () => configs.isEmpty ? const <String, dynamic>{} : configs.first);
      setState(() {
        _txId = storkInt(r['id']);
        _init(c);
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

  bool _applies(_Param p) {
    if (p.only != null && p.only != _daemonName) return false;
    final present = _at(_g, p.path) != null;
    // Kea 2.5 replaced ddns-use-conflict-resolution with the mode parameter.
    if (p.key == 'ddnsUseConflictResolution') return present || !_versionAtLeast(_version, 2, 5);
    if (p.key == 'ddnsConflictResolutionMode') return present || _versionAtLeast(_version, 2, 5);
    return true;
  }

  Iterable<_Param> get _params => _formSections.expand((s) => s.$2).where(_applies);

  void _init(Json c) {
    _config = c;
    _g = _dhcpConfig(c);
    _daemonName = '${c['daemonName'] ?? ((c['config'] as Json?)?.containsKey('Dhcp6') == true ? 'dhcp6' : 'dhcp4')}';
    _version = c['daemonVersion'] as String?;
    for (final p in _params) {
      final v = _at(_g, p.path);
      switch (p.kind) {
        case _Kind.integer || _Kind.decimal || _Kind.text:
          _text[p.key] = TextEditingController(text: v == null ? '' : '$v');
        case _Kind.boolean:
          _values[p.key] = v is bool ? v : null;
        case _Kind.choice:
          _values[p.key] = v?.toString();
        case _Kind.identifiers:
          _identifiers = [for (final x in (v as List?) ?? const []) '$x'];
      }
    }
    for (final o in storkItems((c['options'] as Json?)?['options'])) {
      final e = _OptEntry(
        code: storkInt(o['code']),
        alwaysSend: o['alwaysSend'] == true,
        neverSend: o['neverSend'] == true,
        original: o,
      );
      for (final f in storkItems(o['fields'])) {
        e.fields.add(_OptField('${f['fieldType']}', _fieldText(f)));
      }
      _options.add(e);
    }
  }

  // -- validation ------------------------------------------------------------

  String? _validateNumber(_Param p, String? s) {
    final v = (s ?? '').trim();
    if (v.isEmpty) return null;
    if (p.kind == _Kind.integer) {
      final n = int.tryParse(v);
      if (n == null || n < 0) return 'Enter a non-negative integer';
      if (p.path.last.endsWith('-port') && n > 65535) return 'Port must be 0 – 65535';
      return null;
    }
    final d = double.tryParse(v);
    if (d == null) return 'Enter a number';
    if (d < 0 || d > 1) return 'Must be between 0 and 1';
    return null;
  }

  String? _validateField(_OptField f) {
    final s = f.ctl.text.trim();
    if (s.isEmpty) return 'Required';
    switch (f.type) {
      case 'ipv4-address':
        if (!RegExp(r'^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$').hasMatch(s)) {
          return 'Invalid IPv4 address';
        }
      case 'ipv6-address':
        if (!s.contains(':')) return 'Invalid IPv6 address';
      case 'ipv6-prefix' || 'psid':
        final p = s.split('/');
        if (p.length != 2 || int.tryParse(p[1]) == null) return 'Use value/length';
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
        if (n == null || n < lo || n > hi) return 'Integer $lo – $hi';
    }
    return null;
  }

  // -- submit ------------------------------------------------------------------

  Json _partialConfig() {
    final out = <String, dynamic>{};
    // Every settable parameter is submitted with its current value: the
    // server removes parameters that are omitted from the update.
    for (final p in _params) {
      switch (p.kind) {
        case _Kind.integer:
          final s = _text[p.key]!.text.trim();
          if (s.isNotEmpty) out[p.key] = int.parse(s);
        case _Kind.decimal:
          final s = _text[p.key]!.text.trim();
          if (s.isNotEmpty) out[p.key] = double.parse(s);
        case _Kind.text:
          // Keep empty strings that exist in the configuration (e.g. an
          // empty qualifying suffix); drop the parameter when it was unset.
          final s = _text[p.key]!.text.trim();
          if (s.isNotEmpty || _at(_g, p.path) != null) out[p.key] = s;
        case _Kind.boolean || _Kind.choice:
          final v = _values[p.key];
          if (v != null) out[p.key] = v;
        case _Kind.identifiers:
          if (_identifiers.isNotEmpty || _at(_g, p.path) != null) out[p.key] = _identifiers;
      }
    }
    final universe = _v6 ? 6 : 4;
    out['options'] = [
      for (final o in _options)
        {
          ...o.original,
          'alwaysSend': o.alwaysSend,
          'neverSend': o.neverSend,
          'code': int.parse(o.code.text.trim()),
          'encapsulate': o.original['encapsulate'] ?? '',
          'universe': universe,
          'options': o.original['options'] ?? const [],
          'fields': [
            for (final f in o.fields)
              {
                'fieldType': f.type,
                'values': switch (f.type) {
                  'ipv6-prefix' || 'psid' => f.ctl.text.trim().split('/'),
                  'bool' => [f.ctl.text.trim().toLowerCase()],
                  _ => [f.ctl.text.trim()],
                },
              },
          ],
        },
    ];
    return out;
  }

  Future<void> _submit() async {
    if (!(_form.currentState?.validate() ?? false)) {
      showError(context, 'Please correct the highlighted fields.');
      return;
    }
    final tx = _txId;
    if (tx == null) return;
    final body = {
      'configs': [
        {'daemonId': widget.daemonId, 'partialConfig': _partialConfig()},
      ],
    };
    final api = _api!;
    final ok = await runBusy(context, () async {
      await api.post('/kea-global-parameters/transaction/$tx/submit', body: body);
      return true;
    }, success: 'Kea configuration successfully updated');
    if (ok == true && mounted) {
      _saved = true;
      Navigator.pop(context, true);
    }
  }

  // -- UI ------------------------------------------------------------------------

  Widget _paramField(_Param p) {
    final label = p.label;
    switch (p.kind) {
      case _Kind.integer || _Kind.decimal:
        return TextFormField(
          controller: _text[p.key],
          keyboardType: TextInputType.numberWithOptions(decimal: p.kind == _Kind.decimal),
          style: monoStyle,
          decoration: InputDecoration(labelText: label, helperText: p.hint, hintText: 'not set'),
          validator: (s) => _validateNumber(p, s),
        );
      case _Kind.text:
        return TextFormField(
          controller: _text[p.key],
          autocorrect: false,
          style: monoStyle,
          decoration: InputDecoration(labelText: label, hintText: 'not set'),
        );
      case _Kind.boolean:
        return DropdownButtonFormField<bool?>(
          initialValue: _values[p.key] as bool?,
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          items: const [
            DropdownMenuItem(value: null, child: Text('not set (Kea default)')),
            DropdownMenuItem(value: true, child: Text('true')),
            DropdownMenuItem(value: false, child: Text('false')),
          ],
          onChanged: (v) => setState(() => _values[p.key] = v),
        );
      case _Kind.choice:
        final cur = _values[p.key] as String?;
        final choices = [...p.choices, if (cur != null && !p.choices.contains(cur)) cur];
        return DropdownButtonFormField<String?>(
          initialValue: cur,
          isExpanded: true,
          decoration: InputDecoration(labelText: label),
          items: [
            const DropdownMenuItem(value: null, child: Text('not set (Kea default)')),
            for (final c in choices) DropdownMenuItem(value: c, child: Text(c, style: monoStyle)),
          ],
          onChanged: (v) => setState(() => _values[p.key] = v),
        );
      case _Kind.identifiers:
        return _identifiersField(label);
    }
  }

  Widget _identifiersField(String label) {
    final t = Theme.of(context);
    final all = _v6 ? const ['hw-address', 'duid', 'flex-id'] : const ['hw-address', 'duid', 'circuit-id', 'client-id', 'flex-id'];
    final available = [...all, ..._identifiers.where((i) => !all.contains(i))];
    return InputDecorator(
      decoration: InputDecoration(labelText: label, helperText: 'Tap to toggle; the order of selection is the lookup order.'),
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        for (final id in available)
          FilterChip(
            label: Text(_identifiers.contains(id) ? '${_identifiers.indexOf(id) + 1}. $id' : id, style: monoStyle),
            selected: _identifiers.contains(id),
            onSelected: (sel) => setState(() {
              if (sel) {
                _identifiers.add(id);
              } else {
                _identifiers.remove(id);
              }
            }),
          ),
        if (_identifiers.isEmpty) Text('none', style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
      ]),
    );
  }

  void _setOptionCode(_OptEntry o, String v) {
    final code = int.tryParse(v.trim());
    final type = (_v6 ? _v6OptFieldType : _optFieldType)[code];
    if (type == null) return;
    if (o.fields.isEmpty || o.fields.any((f) => f.type != type)) {
      setState(() {
        for (final f in o.fields) {
          f.ctl.dispose();
        }
        o.fields
          ..clear()
          ..add(_OptField(type));
      });
    }
  }

  Widget _optionEditor(int index, _OptEntry o) {
    final t = Theme.of(context);
    final names = _v6 ? _v6OptNames : _v4OptNames;
    final code = int.tryParse(o.code.text.trim());
    final name = names[code];
    final subs = storkItems(o.original['options']).length;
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
                  return n == null || n < 1 || n > (_v6 ? 65535 : 254) ? 'Invalid' : null;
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
                  for (final e in names.entries) PopupMenuItem(value: e.key, child: Text('${e.key}  ${e.value}')),
                ],
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Option'),
                  child: Text(name ?? (code == null ? 'Pick…' : 'custom'), overflow: TextOverflow.ellipsis),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Remove option',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => setState(() => _options.removeAt(index).dispose()),
            ),
          ]),
          Wrap(children: [
            SizedBox(
              width: 170,
              child: CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Always send'),
                value: o.alwaysSend,
                onChanged: (v) => setState(() => o.alwaysSend = v ?? false),
              ),
            ),
            SizedBox(
              width: 170,
              child: CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Never send'),
                value: o.neverSend,
                onChanged: (v) => setState(() => o.neverSend = v ?? false),
              ),
            ),
          ]),
          if (subs > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text('$subs suboption(s) are kept unchanged.', style: t.textTheme.bodySmall),
            ),
          for (final (fi, f) in o.fields.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: 130,
                  child: DropdownButtonFormField<String>(
                    initialValue: _fieldTypes.contains(f.type) ? f.type : null,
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
              onPressed: () => setState(() => o.fields.add(_OptField(o.fields.isEmpty ? 'string' : o.fields.last.type))),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Add field'),
            ),
          ),
        ]),
      ),
    );
  }

  Future<void> _cancel() async {
    Navigator.pop(context, false);
  }

  @override
  Widget build(BuildContext context) {
    final title = 'Edit ${widget.title}';
    if (_loading) {
      return Scaffold(appBar: AppBar(title: Text(title)), body: const Center(child: CircularProgressIndicator()));
    }
    if (_beginError != null) {
      return Scaffold(appBar: AppBar(title: Text(title)), body: ErrorView(error: _beginError, onRetry: _begin));
    }
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(title, overflow: TextOverflow.ellipsis),
        actions: [TextButton(onPressed: _submit, child: const Text('Submit'))],
      ),
      body: Form(
        key: _form,
        child: ListView(padding: const EdgeInsets.fromLTRB(8, 8, 8, 32), children: [
          ContentWidth(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SectionCard(title: 'Server', children: [
                KV('Server', '${_config['daemonLabel'] ?? ''}'),
                KV('Version', '${_config['daemonVersion'] ?? ''}'),
                Text('Empty fields are removed from the configuration (Kea then uses its default).', style: t.textTheme.bodySmall),
              ]),
              for (final (name, params) in _formSections)
                if (params.any(_applies))
                  SectionCard(title: name, children: [
                    for (final p in params.where(_applies))
                      Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: _paramField(p)),
                    if (name == 'Lifetimes') ...[
                      for (final k in _readOnlyTimers)
                        if (_g.containsKey(k)) KV(k, _fmtValue(k, _g[k]), mono: true),
                      Text('Renew/rebind timers and T1/T2 settings cannot be changed through the Stork API.',
                          style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                    ],
                  ]),
              SectionCard(title: 'Global DHCP options', children: [
                if (_options.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text('No global options', style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
                  ),
                for (final (i, o) in _options.indexed) _optionEditor(i, o),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () => setState(() => _options.add(_OptEntry())),
                    icon: const Icon(Icons.add),
                    label: const Text('Add option'),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(onPressed: _cancel, child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton.icon(onPressed: _submit, icon: const Icon(Icons.check), label: const Text('Submit')),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Raw configuration viewer (collapsible JSON tree)
// ---------------------------------------------------------------------------

const _sep = '\u001f';

class _TreeRow {
  const _TreeRow(this.depth, this.label, this.value, this.path, {this.isIndex = false});
  final int depth;
  final String? label;
  final Object? value;
  final String path;
  final bool isIndex;

  bool get container => (value is Map && (value as Map).isNotEmpty) || (value is List && (value as List).isNotEmpty);
}

/// Full Kea daemon configuration as a collapsible JSON tree (mirrors the web
/// `kea-daemon-configuration-page` and `json-tree`).
class DaemonConfigScreen extends StatefulWidget {
  const DaemonConfigScreen({super.key, required this.daemonId});
  final int daemonId;

  @override
  State<DaemonConfigScreen> createState() => _DaemonConfigScreenState();
}

class _DaemonConfigScreenState extends State<DaemonConfigScreen> {
  final _view = GlobalKey<AsyncViewState<Json>>();
  Object? _root;
  String? _label;
  final Set<String> _expanded = {};
  final Set<String> _revealed = {};
  String _filter = '';
  bool _text = false;
  List<_TreeRow>? _rows;
  Object? _rowsFor;
  String? _pretty;

  void _invalidate() {
    _rows = null;
  }

  void _setRoot(Object? root) {
    final first = _root == null;
    _root = root;
    _pretty = null;
    _invalidate();
    if (first && root is Map) {
      // Initially open the top-level objects (e.g. `Dhcp4`).
      for (final k in root.keys) {
        _expanded.add('$k');
      }
    }
  }

  void _expandAll() {
    void walk(Object? v, String path) {
      if (v is Map) {
        for (final e in v.entries) {
          final p = path.isEmpty ? '${e.key}' : '$path$_sep${e.key}';
          if (e.value is Map || e.value is List) {
            _expanded.add(p);
            walk(e.value, p);
          }
        }
      } else if (v is List) {
        for (var i = 0; i < v.length; i++) {
          final p = '$path$_sep$i';
          if (v[i] is Map || v[i] is List) {
            _expanded.add(p);
            walk(v[i], p);
          }
        }
      }
    }

    setState(() {
      walk(_root, '');
      _invalidate();
    });
  }

  void _collapseAll() => setState(() {
        _expanded.clear();
        _invalidate();
      });

  List<_TreeRow> _buildRows() {
    final rows = <_TreeRow>[];
    final f = _filter.toLowerCase();

    void walk(Object? v, int depth, String path, {bool filterChildren = false}) {
      if (v is Map) {
        for (final e in v.entries) {
          final k = '${e.key}';
          if (filterChildren && !k.toLowerCase().contains(f)) continue;
          final p = path.isEmpty ? k : '$path$_sep$k';
          final row = _TreeRow(depth, k, e.value, p);
          rows.add(row);
          if (row.container && _expanded.contains(p)) walk(e.value, depth + 1, p);
        }
      } else if (v is List) {
        for (var i = 0; i < v.length; i++) {
          final p = '$path$_sep$i';
          final row = _TreeRow(depth, '$i', v[i], p, isIndex: true);
          rows.add(row);
          if (row.container && _expanded.contains(p)) walk(v[i], depth + 1, p);
        }
      }
    }

    final root = _root;
    if (f.isEmpty || root is! Map) {
      walk(root, 0, '');
      return rows;
    }
    // Top-level key filter: matches the root keys and the keys directly below
    // them (e.g. `Dhcp4` › `valid-lifetime`).
    for (final e in root.entries) {
      final k = '${e.key}';
      final v = e.value;
      final selfMatch = k.toLowerCase().contains(f);
      final childMatch = v is Map && v.keys.any((c) => '$c'.toLowerCase().contains(f));
      if (!selfMatch && !childMatch) continue;
      final row = _TreeRow(0, k, v, k);
      rows.add(row);
      if (!row.container) continue;
      if (selfMatch) {
        if (_expanded.contains(k)) walk(v, 1, k);
      } else {
        walk(v, 1, k, filterChildren: true);
      }
    }
    return rows;
  }

  List<_TreeRow> get _visibleRows {
    if (_rows == null || !identical(_rowsFor, _root)) {
      _rows = _buildRows();
      _rowsFor = _root;
    }
    return _rows!;
  }

  String get _json => const JsonEncoder.withIndent('  ').convert(_root);

  String _summary(Object? v) => v is Map
      ? (v.isEmpty ? '{}' : '{ ${v.length} ${v.length == 1 ? 'key' : 'keys'} }')
      : v is List
          ? (v.isEmpty ? '[]' : '[ ${v.length} ${v.length == 1 ? 'item' : 'items'} ]')
          : '';

  Widget _row(BuildContext context, _TreeRow r) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    final c = StatusColors.of(context);
    final secret = !r.isIndex && _secretKeys.contains(r.label) && r.value != null && !r.container;
    final open = _expanded.contains(r.path);
    final v = r.value;

    final TextSpan valueSpan;
    if (r.container || v is Map || v is List) {
      valueSpan = TextSpan(text: _summary(v), style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12));
    } else if (secret && !_revealed.contains(r.path)) {
      valueSpan = TextSpan(text: '••••••  (tap to reveal)', style: monoStyle.copyWith(color: cs.onSurfaceVariant));
    } else if (v is String) {
      valueSpan = TextSpan(text: '"$v"', style: monoStyle.copyWith(color: c.ok));
    } else if (v is num) {
      valueSpan = TextSpan(text: '$v', style: monoStyle.copyWith(color: cs.primary));
    } else if (v is bool) {
      valueSpan = TextSpan(text: '$v', style: monoStyle.copyWith(color: c.warn));
    } else {
      valueSpan = TextSpan(text: 'null', style: monoStyle.copyWith(color: c.muted));
    }

    return InkWell(
      onTap: r.container
          ? () => setState(() {
                if (open) {
                  _expanded.remove(r.path);
                } else {
                  _expanded.add(r.path);
                }
                _invalidate();
              })
          : secret
              ? () => setState(() => _revealed.contains(r.path) ? _revealed.remove(r.path) : _revealed.add(r.path))
              : null,
      onLongPress: () => copyToClipboard(
        context,
        r.container ? const JsonEncoder.withIndent('  ').convert(v) : (v is String ? v : jsonEncode(v)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(8 + r.depth * 16.0, 3, 8, 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: 22,
            child: r.container
                ? Icon(open ? Icons.expand_more : Icons.chevron_right, size: 20, color: cs.onSurfaceVariant)
                : null,
          ),
          Expanded(
            child: Text.rich(TextSpan(children: [
              TextSpan(
                text: r.label,
                style: r.isIndex
                    ? monoStyle.copyWith(color: cs.onSurfaceVariant)
                    : const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
              TextSpan(text: ': ', style: TextStyle(color: cs.onSurfaceVariant)),
              valueSpan,
            ])),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasData = _root != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(_label == null ? 'Raw configuration' : '$_label config', overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: _text ? 'Tree view' : 'Text view',
            icon: Icon(_text ? Icons.account_tree_outlined : Icons.notes),
            onPressed: hasData ? () => setState(() => _text = !_text) : null,
          ),
          IconButton(
            tooltip: 'Copy JSON',
            icon: const Icon(Icons.copy),
            onPressed: hasData ? () => copyToClipboard(context, _json) : null,
          ),
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => _view.currentState?.reload()),
        ],
      ),
      body: AsyncView<Json>(
        key: _view,
        loader: () async {
          final d = await context.api.getObj('/daemons/${widget.daemonId}/config');
          if (mounted) {
            setState(() {
              _label = d['daemonLabel'] as String?;
              _setRoot(d['config']);
            });
          }
          return d;
        },
        builder: (context, d, reload) {
          if (_root == null) {
            return const EmptyView(text: 'No configuration available for this daemon.');
          }
          if (_text) {
            _pretty ??= _json;
            return RefreshIndicator(
              onRefresh: reload,
              child: ListView(padding: const EdgeInsets.all(8), children: [CodeBlock(_pretty!)]),
            );
          }
          final rows = _visibleRows;
          return Column(children: [
            SearchField(
              hint: 'Filter top-level keys',
              onChanged: (q) => setState(() {
                _filter = q;
                _invalidate();
              }),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                Expanded(
                  child: Text('${rows.length} rows', style: Theme.of(context).textTheme.bodySmall),
                ),
                TextButton.icon(onPressed: _expandAll, icon: const Icon(Icons.unfold_more, size: 18), label: const Text('Expand all')),
                TextButton.icon(onPressed: _collapseAll, icon: const Icon(Icons.unfold_less, size: 18), label: const Text('Collapse all')),
              ]),
            ),
            const Divider(height: 1),
            Expanded(
              child: RefreshIndicator(
                onRefresh: reload,
                child: rows.isEmpty
                    ? ListView(children: const [SizedBox(height: 240, child: EmptyView(text: 'No keys match the filter.'))])
                    : ListView.builder(
                        padding: const EdgeInsets.only(bottom: 24),
                        itemCount: rows.length,
                        itemBuilder: (context, i) => _row(context, rows[i]),
                      ),
              ),
            ),
          ]);
        },
      ),
    );
  }
}

import 'dart:convert';
import 'dart:io' show InternetAddress;
import 'dart:typed_data' show Uint8List;

import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show DaemonDetailScreen, storkInt, storkItems;
import 'hosts_screen.dart' show HostDetailScreen, HostFormScreen;
import 'leases_screen.dart' show LeaseTile;
import 'shared_networks_screen.dart' show SharedNetworkDetailScreen, SharedNetworksScreen;
import 'shell.dart' show TabAppBar;

// ---------------------------------------------------------------------------
// Helpers shared with shared_networks_screen.dart
// ---------------------------------------------------------------------------

/// Deep copy of a decoded JSON value.
Object? jsonDeepCopy(Object? v) => switch (v) {
      Map() => <String, dynamic>{for (final e in v.entries) '${e.key}': jsonDeepCopy(e.value)},
      List() => [for (final e in v) jsonDeepCopy(e)],
      _ => v,
    };

Json jsonCopy(Json m) => jsonDeepCopy(m) as Json;

/// True when all values serialize to the same JSON.
bool sameJson(Iterable<Object?> values) => values.map(jsonEncode).toSet().length <= 1;

num? _num(Object? v) => v is num ? v : null;

bool _filled(Object? v) => v != null && '$v'.isNotEmpty;

/// Human-readable Kea parameter name, like the web UI's `unhyphen | uncamel`
/// ("validLifetime" → "Valid Lifetime", "ddnsSendUpdates" → "DDNS Send Updates").
String paramLabel(String key) {
  var t = key.trim().replaceAllMapped(RegExp(r'-(\w)'), (m) => m[1]!.toUpperCase()).replaceAll('_', '');
  if (t.isEmpty) return key;
  t = t.replaceAllMapped(RegExp('([A-Z]+)'), (m) => ' ${m[1]}');
  t = t.replaceAll(RegExp('ddns', caseSensitive: false), 'DDNS');
  t = t.replaceAll(RegExp('dhcp', caseSensitive: false), 'DHCP');
  for (final w in const ['pd', 'na', 'ip', 'id']) {
    t = t.replaceAllMapped(RegExp('\\b$w(s)?\\b', caseSensitive: false), (m) => '${w.toUpperCase()}${m[1] ?? ''}');
  }
  t = t.trim();
  return t[0].toUpperCase() + t.substring(1);
}

/// Readable parameter value; null for null/empty values (they are hidden).
String? paramValueText(Object? v) {
  if (v == null) return null;
  if (v is List) {
    final items = v.map(paramValueText).whereType<String>().toList();
    return items.isEmpty ? null : items.join(', ');
  }
  if (v is Map) {
    final parts = [
      for (final e in v.entries)
        if (paramValueText(e.value) case final s?) '${paramLabel('${e.key}')}: $s',
    ];
    return parts.isEmpty ? null : parts.join('\n');
  }
  if (v is String && v.isEmpty) return null;
  return '$v';
}

/// "12 of 150 assigned" style caption from Stork stats.
String? statsCaption(Json? stats, {required bool v6, bool pd = false}) {
  if (stats == null) return null;
  final (a, t, d) = pd
      ? ('assigned-pds', 'total-pds', 'declined-pds')
      : v6
          ? ('assigned-nas', 'total-nas', 'declined-nas')
          : ('assigned-addresses', 'total-addresses', 'declined-addresses');
  if (stats[t] == null && stats[a] == null) return null;
  final declined = Fmt.big(stats[d]);
  return '${Fmt.count(stats[a])} of ${Fmt.count(stats[t])} assigned'
      '${declined > BigInt.zero ? ' · ${Fmt.count(declined)} declined' : ''}';
}

String _statLabel(String key) {
  final s = key.replaceAll('-', ' ');
  return s.isEmpty ? key : s[0].toUpperCase() + s.substring(1);
}

String? subnetName(Json subnet) {
  for (final ls in storkItems(subnet['localSubnets'])) {
    final n = (ls['userContext'] as Json?)?['subnet-name'];
    if (_filled(n)) return '$n';
  }
  return null;
}

// ---- DHCP option definitions (subset of Kea's standard options) ----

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
  150: _OptDef('tftp-server-address', 'ipv4-address', array: true),
};

const _v6Opts = <int, _OptDef>{
  21: _OptDef('sip-server-dns', 'fqdn', array: true),
  22: _OptDef('sip-server-addr', 'ipv6-address', array: true),
  23: _OptDef('dns-servers', 'ipv6-address', array: true),
  24: _OptDef('domain-search', 'fqdn', array: true),
  31: _OptDef('sntp-servers', 'ipv6-address', array: true),
  56: _OptDef('ntp-server', 'ipv6-address', array: true),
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
  'psid',
];

String _optionLabel(Json o) {
  final code = (o['code'] as num?)?.toInt();
  final name = (o['universe'] == 6 ? _v6Opts : _v4Opts)[code]?.name;
  return name == null ? 'Option $code' : '$name ($code)';
}

String _fieldText(Json f) {
  final v = [for (final x in (f['values'] as List?) ?? const []) '$x'];
  return (f['fieldType'] == 'ipv6-prefix' || f['fieldType'] == 'psid') && v.length == 2 ? '${v[0]}/${v[1]}' : v.join(' ');
}

String _optionValues(Json o) {
  final fields = storkItems(o['fields']);
  return fields.isEmpty ? '(empty)' : fields.map(_fieldText).join(', ');
}

// ---------------------------------------------------------------------------
// Read-only building blocks
// ---------------------------------------------------------------------------

/// Parameters of one server at several inheritance levels (most specific first).
class NamedParameters {
  const NamedParameters(this.name, this.levels);
  final String name;
  final List<Json?> levels;
}

/// Effective DHCP parameters with their inheritance (web
/// `cascaded-parameters-board`); null values are hidden.
class CascadedParametersBoard extends StatelessWidget {
  const CascadedParametersBoard({super.key, required this.levels, required this.data});
  final List<String> levels;
  final List<NamedParameters> data;

  static const _excluded = {'options', 'optionsHash', 'unknown'};

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final keys = <String>{
      for (final d in data)
        for (final l in d.levels)
          for (final k in (l ?? const {}).keys)
            if (!_excluded.contains(k)) k,
    };
    final rows = <(String, List<(String, List<String?>, int)>)>[];
    for (final k in keys) {
      final perServer = <(String, List<String?>, int)>[];
      for (final d in data) {
        final values = [for (final l in d.levels) paramValueText(l?[k])];
        perServer.add((d.name, values, values.indexWhere((v) => v != null)));
      }
      if (perServer.every((p) => p.$3 < 0)) continue;
      rows.add((paramLabel(k), perServer));
    }
    rows.sort((a, b) => a.$1.compareTo(b.$1));
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text('No parameters configured.', style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
      );
    }
    final valueStyle = monoStyle.copyWith(color: t.colorScheme.onSurface);
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    Widget effective((String, List<String?>, int) p, {bool withServer = false}) => Text.rich(
          TextSpan(children: [
            if (withServer) TextSpan(text: '${p.$1}: ', style: muted),
            TextSpan(text: p.$3 < 0 ? '–' : p.$2[p.$3], style: valueStyle),
            if (p.$3 >= 0 && levels.length > 1) TextSpan(text: '  (${levels[p.$3].toLowerCase()})', style: muted),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (label, perServer) in rows)
        Builder(builder: (context) {
          final same = sameJson(perServer.map((p) => [p.$2, p.$3]));
          final subtitle = same
              ? effective(perServer.first)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [for (final p in perServer) effective(p, withServer: true)],
                );
          if (levels.length < 2) {
            return ListTile(dense: true, title: Text(label), subtitle: subtitle);
          }
          return ExpansionTile(
            dense: true,
            shape: const Border(),
            title: Text(label),
            subtitle: subtitle,
            childrenPadding: const EdgeInsets.fromLTRB(28, 0, 16, 10),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final p in same ? [perServer.first] : perServer) ...[
                if (!same) Padding(padding: const EdgeInsets.only(top: 6), child: Text(p.$1, style: muted)),
                for (final (i, level) in levels.indexed)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 120, child: Text(level, style: t.textTheme.bodySmall)),
                      Expanded(child: SelectableText(p.$2[i] ?? '–', style: valueStyle)),
                      if (i == p.$3) Icon(Icons.check, size: 16, color: StatusColors.of(context).ok),
                    ]),
                  ),
              ],
            ],
          );
        }),
    ]);
  }
}

/// Readable DHCP options at several configuration levels.
class DhcpOptionSetView extends StatelessWidget {
  const DhcpOptionSetView({super.key, required this.levels, required this.options});
  final List<String> levels;
  final List<List<Json>> options;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final rows = [
      for (final (i, level) in levels.indexed)
        for (final o in i < options.length ? options[i] : const <Json>[]) _optionRow(context, o, levels.length > 1 ? level : null, 0),
    ];
    if (rows.isEmpty) return Text('No options configured.', style: TextStyle(color: t.colorScheme.onSurfaceVariant));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }

  static Widget _optionRow(BuildContext context, Json o, String? level, int depth) {
    final t = Theme.of(context);
    final subs = storkItems(o['options']);
    return Padding(
      padding: EdgeInsets.only(left: depth * 16.0, top: 4, bottom: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(_optionLabel(o), style: const TextStyle(fontWeight: FontWeight.w600)),
          if (level != null) StatusChip.muted(context, level),
          if (o['alwaysSend'] == true) StatusChip.muted(context, 'always sent'),
          if (o['neverSend'] == true) StatusChip.muted(context, 'never sent'),
        ]),
        SelectableText(_optionValues(o), style: monoStyle.copyWith(color: t.colorScheme.onSurface)),
        if ((o['clientClasses'] as List?)?.isNotEmpty == true)
          Text('client classes: ${(o['clientClasses'] as List).join(', ')}', style: t.textTheme.bodySmall),
        if (_filled(o['encapsulate'])) Text('encapsulates ${o['encapsulate']}', style: t.textTheme.bodySmall),
        for (final s in subs) _optionRow(context, s, null, depth + 1),
      ]),
    );
  }
}

/// Pool parameters other than options as "Label: value" lines.
List<String> _poolParamLines(Json? p) => [
      for (final e in (p ?? const {}).entries)
        if (e.key != 'options' && e.key != 'unknown' && e.key != 'optionsHash')
          if (paramValueText(e.value) case final s?) '${paramLabel(e.key)}: $s',
    ];

/// Address pool with its utilization (web `address-pool-bar`).
class AddressPoolBar extends StatelessWidget {
  const AddressPoolBar(this.pool, {super.key});
  final Json pool;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final range = '${pool['pool'] ?? ''}';
    final params = pool['keaConfigPoolParameters'] as Json?;
    final caption = statsCaption(pool['stats'] as Json?, v6: range.contains(':'));
    final opts = storkItems(params?['options']);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SelectableText(range, style: monoStyle.copyWith(fontWeight: FontWeight.w600, color: t.colorScheme.onSurface)),
        const SizedBox(height: 4),
        UtilizationBar(_num(pool['utilization']) ?? 0, label: caption ?? 'addresses'),
        for (final l in _poolParamLines(params)) Text(l, style: t.textTheme.bodySmall),
        if (opts.isNotEmpty) DhcpOptionSetView(levels: const ['pool'], options: [opts]),
      ]),
    );
  }
}

/// Delegated prefix pool with its utilization (web `delegated-prefix-bar`).
class DelegatedPrefixBar extends StatelessWidget {
  const DelegatedPrefixBar(this.pool, {super.key});
  final Json pool;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final params = pool['keaConfigPoolParameters'] as Json?;
    final opts = storkItems(params?['options']);
    final text = '${pool['prefix'] ?? ''}  del.: ${pool['delegatedLength'] ?? '?'}'
        '${_filled(pool['excludedPrefix']) ? '  ex.: ${pool['excludedPrefix']}' : ''}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SelectableText(text, style: monoStyle.copyWith(fontWeight: FontWeight.w600, color: t.colorScheme.onSurface)),
        const SizedBox(height: 4),
        UtilizationBar(_num(pool['utilization']) ?? 0, label: statsCaption(pool['stats'] as Json?, v6: true, pd: true) ?? 'prefixes'),
        for (final l in _poolParamLines(params)) Text(l, style: t.textTheme.bodySmall),
        if (opts.isNotEmpty) DhcpOptionSetView(levels: const ['pool'], options: [opts]),
      ]),
    );
  }
}

/// Utilization and raw statistics of a subnet or shared network; [locals]
/// (entries with daemonLabel + stats) add a per-server breakdown.
class NetworkStatsCard extends StatelessWidget {
  const NetworkStatsCard({super.key, required this.network, required this.v6, this.locals = const []});
  final Json network;
  final bool v6;
  final List<Json> locals;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final stats = (network['stats'] as Json?) ?? const {};
    final perServer = locals.where((l) => (l['stats'] as Json?)?.isNotEmpty == true).toList();
    final keys = stats.keys.toList()..sort();
    final oop = _num(network['outOfPoolAddrUtilization']);
    final oopTotal = Fmt.big(stats[v6 ? 'total-out-of-pool-nas' : 'total-out-of-pool-addresses']);
    return SectionCard(title: 'Statistics', children: [
      UtilizationBar(_num(network['addrUtilization']) ?? 0, label: v6 ? 'Addresses (NA)' : 'Addresses'),
      if (statsCaption(stats, v6: v6) case final c?) Text(c, style: t.textTheme.bodySmall),
      if (v6) ...[
        const SizedBox(height: 8),
        UtilizationBar(_num(network['pdUtilization']) ?? 0, label: 'Prefixes (PD)'),
        if (statsCaption(stats, v6: true, pd: true) case final c?) Text(c, style: t.textTheme.bodySmall),
      ],
      if (oop != null && oopTotal > BigInt.zero) ...[
        const SizedBox(height: 8),
        UtilizationBar(oop, label: 'Out-of-pool reservations'),
      ],
      if (keys.isNotEmpty) ...[
        const Divider(height: 20),
        for (final k in keys) KV(_statLabel(k), Fmt.count(stats[k])),
      ],
      if (network['statsCollectedAt'] != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('Collected ${Fmt.relative(network['statsCollectedAt'])} (${Fmt.dateTime(network['statsCollectedAt'])})',
              style: t.textTheme.bodySmall),
        ),
      if (perServer.length > 1)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          shape: const Border(),
          title: const Text('Per server'),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final l in perServer) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 2),
                child: Text('${l['daemonLabel'] ?? 'daemon ${l['daemonId']}'}', style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              for (final k in ((l['stats'] as Json).keys.toList()..sort())) KV(_statLabel(k), Fmt.count((l['stats'] as Json)[k])),
            ],
          ],
        ),
    ]);
  }
}

/// Servers holding a subnet / shared network; taps open the daemon.
class DhcpServersCard extends StatelessWidget {
  const DhcpServersCard({super.key, required this.title, required this.locals, this.showSubnetId = false});
  final String title;
  final List<Json> locals;
  final bool showSubnetId;

  @override
  Widget build(BuildContext context) => SectionCard(title: title, padding: false, children: [
        if (locals.isEmpty) const ListTile(title: Text('Not served by any DHCP server')),
        for (final l in locals)
          ListTile(
            dense: true,
            leading: const Icon(Icons.dns_outlined),
            title: Text('${l['daemonLabel'] ?? 'daemon ${l['daemonId']}'}'),
            subtitle: showSubnetId ? Text('Kea subnet ID ${l['id'] ?? '–'}') : null,
            trailing: const Icon(Icons.chevron_right),
            onTap: l['daemonId'] == null ? null : () => context.push(DaemonDetailScreen(id: storkInt(l['daemonId']))),
          ),
      ]);
}

/// Subnet row used in lists: prefix, name, shared network, Kea IDs, utilization.
class SubnetTile extends StatelessWidget {
  const SubnetTile(this.subnet, {super.key, this.onTap, this.showSharedNetwork = true});
  final Json subnet;
  final VoidCallback? onTap;
  final bool showSharedNetwork;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = subnet;
    final prefix = '${s['subnet'] ?? ''}';
    final v6 = prefix.contains(':');
    final name = subnetName(s);
    final stats = s['stats'] as Json?;
    final byId = <String, List<String>>{};
    for (final ls in storkItems(s['localSubnets'])) {
      byId.putIfAbsent('${ls['id'] ?? '?'}', () => []).add('${ls['daemonLabel'] ?? 'daemon ${ls['daemonId']}'}');
    }
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final hasPd = v6 && (Fmt.big(stats?['total-pds']) > BigInt.zero || (_num(s['pdUtilization']) ?? 0) > 0);
    return ListTile(
      onTap: onTap,
      title: Row(children: [
        Flexible(
          child: Text(prefix,
              overflow: TextOverflow.ellipsis,
              style: monoStyle.copyWith(fontSize: 15, fontWeight: FontWeight.w600, color: t.colorScheme.onSurface)),
        ),
        if (name != null) ...[
          const SizedBox(width: 8),
          Flexible(child: Text(name, overflow: TextOverflow.ellipsis, style: TextStyle(color: t.colorScheme.onSurfaceVariant))),
        ],
      ]),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (showSharedNetwork && _filled(s['sharedNetwork'])) Text('Shared network ${s['sharedNetwork']}', style: muted),
        for (final e in byId.entries)
          Text('Kea ID ${e.key} · ${e.value.join(', ')}', style: muted, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 4),
        UtilizationBar(_num(s['addrUtilization']) ?? 0, label: statsCaption(stats, v6: v6) ?? 'addresses'),
        if (hasPd) UtilizationBar(_num(s['pdUtilization']) ?? 0, label: statsCaption(stats, v6: true, pd: true) ?? 'prefixes'),
      ]),
    );
  }
}

/// DHCPv4 / DHCPv6 filter chips for list screens.
class DhcpVersionChips extends StatelessWidget {
  const DhcpVersionChips({super.key, required this.value, required this.onChanged, this.trailing});
  final int? value;
  final ValueChanged<int?> onChanged;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        child: Row(children: [
          for (final (v, label) in const [(null, 'All'), (4, 'DHCPv4'), (6, 'DHCPv6')])
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(label),
                selected: value == v,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => onChanged(v),
              ),
            ),
          const Spacer(),
          ?trailing,
        ]),
      );
}

/// Sort menu for subnet / shared network lists.
class NetworkSortButton extends StatelessWidget {
  const NetworkSortButton({super.key, required this.fields, required this.field, required this.dir, required this.onChanged});
  final Map<String, String> fields;
  final String? field;
  final String dir;
  final void Function(String? field, String dir) onChanged;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: 'Sort',
        icon: Badge(isLabelVisible: field != null, smallSize: 8, child: const Icon(Icons.sort)),
        onSelected: (v) {
          if (v == '') {
            onChanged(null, 'asc');
          } else if (v == field) {
            onChanged(v, dir == 'asc' ? 'desc' : 'asc');
          } else {
            onChanged(v, 'asc');
          }
        },
        itemBuilder: (_) => [
          CheckedPopupMenuItem(value: '', checked: field == null, child: const Text('Default order')),
          for (final e in fields.entries)
            CheckedPopupMenuItem(
              value: e.key,
              checked: field == e.key,
              child: Row(children: [
                Expanded(child: Text(e.value)),
                if (field == e.key) Icon(dir == 'asc' ? Icons.arrow_upward : Icons.arrow_downward, size: 16),
              ]),
            ),
        ],
      );
}

// ---------------------------------------------------------------------------
// Form building blocks
// ---------------------------------------------------------------------------

final _ipv4Re = RegExp(r'^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$');

/// Address as (value, bit width); null when invalid.
(BigInt, int)? _ip(String s) {
  s = s.trim();
  if (!s.contains(':') && !_ipv4Re.hasMatch(s)) return null;
  final a = InternetAddress.tryParse(s);
  if (a == null) return null;
  var v = BigInt.zero;
  for (final b in a.rawAddress) {
    v = (v << 8) | BigInt.from(b);
  }
  return (v, a.rawAddress.length * 8);
}

String _ipText(BigInt v, int bits) {
  if (bits == 32) return [for (var i = 3; i >= 0; i--) ((v >> (i * 8)) & BigInt.from(255)).toString()].join('.');
  final bytes = [for (var i = 15; i >= 0; i--) ((v >> (i * 8)) & BigInt.from(255)).toInt()];
  return InternetAddress.fromRawAddress(Uint8List.fromList(bytes)).address;
}

class _Prefix {
  _Prefix(this.addr, this.len, this.bits);
  final BigInt addr;
  final int len;
  final int bits;
  BigInt get hostMask => (BigInt.one << (bits - len)) - BigInt.one;
  BigInt get network => addr & ~hostMask;
  bool get canonical => addr & hostMask == BigInt.zero;
  bool contains(BigInt ip, int ipBits) => ipBits == bits && (ip & ~hostMask) == network;
  String get canonicalText => '${_ipText(network, bits)}/$len';

  static _Prefix? parse(String s) {
    final p = s.trim().split('/');
    if (p.length != 2) return null;
    final ip = _ip(p[0]);
    final len = int.tryParse(p[1]);
    if (ip == null || len == null || len < 0 || len > ip.$2) return null;
    return _Prefix(ip.$1, len, ip.$2);
  }
}

/// Pool range "start-end" → (start, end, bits) or null.
(BigInt, BigInt, int)? _range(String s) {
  final p = s.trim().split('-');
  if (p.length != 2) return null;
  final a = _ip(p[0]), b = _ip(p[1]);
  if (a == null || b == null || a.$2 != b.$2) return null;
  return (a.$1, b.$1, a.$2);
}

final _fqdnRe = RegExp(r'^(?=.{1,253}\.?$)([a-zA-Z0-9_]([a-zA-Z0-9_-]{0,61}[a-zA-Z0-9])?\.)*[a-zA-Z0-9_]([a-zA-Z0-9_-]{0,61}[a-zA-Z0-9])?\.?$');

String? _validateOptField(String type, String raw) {
  final s = raw.trim();
  if (s.isEmpty) return 'Required';
  switch (type) {
    case 'ipv4-address':
      if (!_ipv4Re.hasMatch(s)) return 'Invalid IPv4 address';
    case 'ipv6-address':
      if (_ip(s)?.$2 != 128) return 'Invalid IPv6 address';
    case 'ipv6-prefix':
      final p = _Prefix.parse(s);
      if (p == null || p.bits != 128) return 'Use prefix/length';
    case 'psid':
      final p = s.split('/');
      if (p.length != 2 || int.tryParse(p[0]) == null || int.tryParse(p[1]) == null) return 'Use psid/length';
    case 'fqdn':
      if (!_fqdnRe.hasMatch(s)) return 'Invalid domain name';
    case 'bool':
      if (!const ['true', 'false'].contains(s.toLowerCase())) return 'true or false';
    case 'binary':
      if (Fmt.hexId(s) == null) return 'Hex bytes';
    case 'uint8' || 'uint16' || 'uint32' || 'int8' || 'int16' || 'int32':
      final n = int.tryParse(s);
      final (lo, hi) = switch (type) {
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

class DhcpOptionFieldDraft {
  DhcpOptionFieldDraft(this.type, [String value = '']) : ctl = TextEditingController(text: value);
  String type;
  final TextEditingController ctl;
}

/// Editable DHCP option (code plus typed values). Options loaded from the
/// server keep their other attributes (suboptions, client classes, ...).
class DhcpOptionDraft {
  DhcpOptionDraft({int? code, this.alwaysSend = false, this.orig})
      : code = TextEditingController(text: code == null ? '' : '$code');

  factory DhcpOptionDraft.fromJson(Json o) {
    final d = DhcpOptionDraft(code: (o['code'] as num?)?.toInt(), alwaysSend: o['alwaysSend'] == true, orig: o);
    for (final f in storkItems(o['fields'])) {
      d.fields.add(DhcpOptionFieldDraft('${f['fieldType']}', _fieldText(f)));
    }
    return d;
  }

  final TextEditingController code;
  bool alwaysSend;
  final Json? orig;
  final List<DhcpOptionFieldDraft> fields = [];

  /// Option body like web `DhcpOptionSetFormService.convertFormToOptions`.
  Json toJson(int universe) {
    final base = orig == null ? <String, dynamic>{} : jsonCopy(orig!);
    return base
      ..['alwaysSend'] = alwaysSend
      ..['neverSend'] = base['neverSend'] == true
      ..['code'] = int.parse(code.text.trim())
      ..['encapsulate'] = base['encapsulate'] ?? ''
      ..['fields'] = [
        for (final f in fields)
          {
            'fieldType': f.type,
            'values': switch (f.type) {
              'ipv6-prefix' || 'psid' => [for (final p in f.ctl.text.trim().split('/')) p.trim()],
              'bool' => [f.ctl.text.trim().toLowerCase()],
              _ => [f.ctl.text.trim()],
            },
          },
      ]
      ..['universe'] = universe
      ..['options'] = base['options'] ?? <Json>[];
  }

  void dispose() {
    code.dispose();
    for (final f in fields) {
      f.ctl.dispose();
    }
  }
}

/// Editor card for one [DhcpOptionDraft].
class DhcpOptionDraftEditor extends StatefulWidget {
  const DhcpOptionDraftEditor({super.key, required this.draft, required this.v6, required this.onRemove, required this.onChanged});
  final DhcpOptionDraft draft;
  final bool v6;
  final VoidCallback onRemove;
  final VoidCallback onChanged;

  @override
  State<DhcpOptionDraftEditor> createState() => _DhcpOptionDraftEditorState();
}

class _DhcpOptionDraftEditorState extends State<DhcpOptionDraftEditor> {
  DhcpOptionDraft get o => widget.draft;

  void _changed(VoidCallback fn) {
    setState(fn);
    widget.onChanged();
  }

  void _setCode(String v) {
    final def = (widget.v6 ? _v6Opts : _v4Opts)[int.tryParse(v.trim())];
    if (def == null) return;
    if (o.fields.isEmpty || o.fields.any((f) => f.type != def.type)) {
      for (final f in o.fields) {
        f.ctl.dispose();
      }
      o.fields
        ..clear()
        ..add(DhcpOptionFieldDraft(def.type));
    }
  }

  @override
  Widget build(BuildContext context) {
    final defs = widget.v6 ? _v6Opts : _v4Opts;
    final def = defs[int.tryParse(o.code.text.trim())];
    final code = int.tryParse(o.code.text.trim());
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
                onChanged: (v) => _changed(() => _setCode(v)),
                validator: (v) {
                  final n = int.tryParse((v ?? '').trim());
                  return n == null || n < 1 || n > (widget.v6 ? 65535 : 254) ? 'Invalid' : null;
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: PopupMenuButton<int>(
                tooltip: 'Pick a standard option',
                onSelected: (c) => _changed(() {
                  o.code.text = '$c';
                  _setCode('$c');
                }),
                itemBuilder: (_) => [
                  for (final e in defs.entries) PopupMenuItem(value: e.key, child: Text('${e.key}  ${e.value.name}')),
                ],
                child: InputDecorator(
                  decoration: const InputDecoration(labelText: 'Option'),
                  child: Text(def?.name ?? (code == null ? 'Pick…' : 'custom'), overflow: TextOverflow.ellipsis),
                ),
              ),
            ),
            IconButton(tooltip: 'Remove option', icon: const Icon(Icons.delete_outline), onPressed: widget.onRemove),
          ]),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Always send'),
            value: o.alwaysSend,
            onChanged: (v) => _changed(() => o.alwaysSend = v ?? false),
          ),
          for (final (fi, f) in o.fields.indexed)
            Padding(
              key: ObjectKey(f),
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: 130,
                  child: DropdownButtonFormField<String>(
                    initialValue: _fieldTypes.contains(f.type) ? f.type : 'string',
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Field type'),
                    items: [for (final ft in _fieldTypes) DropdownMenuItem(value: ft, child: Text(ft))],
                    onChanged: (v) => _changed(() => f.type = v!),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextFormField(
                    controller: f.ctl,
                    autocorrect: false,
                    style: monoStyle,
                    onChanged: (_) => widget.onChanged(),
                    decoration: InputDecoration(
                      labelText: 'Value',
                      hintText: switch (f.type) {
                        'ipv4-address' => '192.0.2.1',
                        'ipv6-address' => '2001:db8::1',
                        'ipv6-prefix' => '2001:db8::/48',
                        'psid' => '12/4',
                        'fqdn' => 'example.org',
                        'bool' => 'true',
                        'binary' => '01:02:03',
                        _ => null,
                      },
                    ),
                    validator: (v) => _validateOptField(f.type, v ?? ''),
                  ),
                ),
                IconButton(
                  tooltip: 'Remove value',
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: () => _changed(() => o.fields.removeAt(fi).ctl.dispose()),
                ),
              ]),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _changed(
                  () => o.fields.add(DhcpOptionFieldDraft(def?.type ?? (o.fields.isEmpty ? 'string' : o.fields.last.type)))),
              icon: const Icon(Icons.add, size: 18),
              label: Text(def?.array == true || o.fields.isNotEmpty ? 'Add value' : 'Add field'),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Lease lifetime and renew/rebind timer fields; applied to a Kea parameter
/// set only when edited, so per-server differences survive untouched fields.
class KeaTimersDraft {
  final valid = TextEditingController();
  final renew = TextEditingController();
  final rebind = TextEditingController();
  final _orig = <String, String>{};

  static const _keys = ['validLifetime', 'renewTimer', 'rebindTimer'];
  List<TextEditingController> get _ctls => [valid, renew, rebind];

  void load(Json? params) {
    for (final (i, k) in _keys.indexed) {
      final v = params?[k];
      _ctls[i].text = v == null ? '' : '${(v as num).toInt()}';
      _orig[k] = _ctls[i].text;
    }
  }

  /// Writes edited values into [params] (removing cleared ones). Keeps
  /// min/max-valid-lifetime consistent with a changed valid lifetime.
  void apply(Json params, {bool force = false}) {
    for (final (i, k) in _keys.indexed) {
      final text = _ctls[i].text.trim();
      if (!force && text == (_orig[k] ?? '')) continue;
      final n = int.tryParse(text);
      if (n == null) {
        params.remove(k);
        continue;
      }
      params[k] = n;
      if (k == 'validLifetime') {
        final old = int.tryParse(_orig[k] ?? '');
        for (final mk in const ['minValidLifetime', 'maxValidLifetime']) {
          final m = (params[mk] as num?)?.toInt();
          if (m == null) continue;
          if (m == old || (mk == 'minValidLifetime' && n < m) || (mk == 'maxValidLifetime' && n > m)) params[mk] = n;
        }
      }
    }
  }

  String? _check(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return null;
    final n = int.tryParse(s);
    return n == null || n < 0 || n > 4294967295 ? 'Seconds (0..4294967295)' : null;
  }

  String? _order() {
    final r = int.tryParse(renew.text.trim()), b = int.tryParse(rebind.text.trim()), v = int.tryParse(valid.text.trim());
    if (r != null && b != null && r > b) return 'Renew timer must not exceed rebind timer';
    if (b != null && v != null && b > v) return 'Rebind timer must not exceed valid lifetime';
    return null;
  }

  Widget fields(BuildContext context, {String? inheritedHint}) {
    InputDecoration deco(String label) => InputDecoration(
          labelText: label,
          suffixText: 's',
          helperText: inheritedHint,
        );
    Widget f(TextEditingController c, String label, {bool order = false}) => TextFormField(
          controller: c,
          keyboardType: TextInputType.number,
          decoration: deco(label),
          validator: (v) => _check(v) ?? (order ? _order() : null),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      f(valid, 'Valid lifetime'),
      const SizedBox(height: 10),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: f(renew, 'Renew timer (T1)', order: true)),
        const SizedBox(width: 10),
        Expanded(child: f(rebind, 'Rebind timer (T2)', order: true)),
      ]),
    ]);
  }

  void dispose() {
    for (final c in _ctls) {
      c.dispose();
    }
  }
}

/// Explanatory notice card used in forms.
class FormNotice extends StatelessWidget {
  const FormNotice({super.key, required this.text, this.color});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return Card(
      color: c.withValues(alpha: 0.10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline, color: c),
          const SizedBox(width: 8),
          Expanded(child: Text(text)),
        ]),
      ),
    );
  }
}

/// Asks before discarding edits; returns true when leaving is fine.
Future<bool> confirmDiscard(BuildContext context) =>
    confirm(context, title: 'Discard changes?', message: 'Your changes have not been saved.', action: 'Discard');

// ---------------------------------------------------------------------------
// Subnets list
// ---------------------------------------------------------------------------

const _subnetSortFields = <String, String>{
  'prefix': 'Prefix',
  'name': 'Name',
  'shared_network': 'Shared network',
  'kea_subnet_id': 'Kea subnet ID',
  'addr_utilization': 'Address utilization',
  'total_addresses': 'Total addresses',
  'assigned_addresses': 'Assigned addresses',
  'pd_utilization': 'Prefix utilization',
  'total_pds': 'Total prefixes',
  'assigned_pds': 'Assigned prefixes',
};

/// Subnets tab (web `subnets-page`): paged `/subnets` with text, DHCP version
/// filter and sorting.
class SubnetsScreen extends StatefulWidget {
  const SubnetsScreen({super.key});

  @override
  State<SubnetsScreen> createState() => _SubnetsScreenState();
}

class _SubnetsScreenState extends State<SubnetsScreen> {
  String _text = '';
  int? _version;
  String? _sortField;
  String _sortDir = 'asc';
  int _generation = 0;
  int? _total;
  static const _desktopWidths = [5, 4, 3, 5];

  void _reload() => setState(() {
        _generation++;
        _total = null;
      });

  Future<void> _open(int id) async {
    final r = await context.push<bool>(SubnetDetailScreen(id: id));
    if (r == true) _reload();
  }

  Future<void> _create() async {
    final r = await context.push<Object?>(const SubnetFormScreen());
    if (r == null || !mounted) return;
    _reload();
    if (r is int && r > 0) _open(r);
  }

  @override
  Widget build(BuildContext context) {
    final api = context.api;
    final desktop = isDesktop(context);
    return Scaffold(
      appBar: TabAppBar(title: 'Subnets', actions: [
        if (desktop) IconButton(tooltip: 'Refresh subnets', icon: const Icon(Icons.refresh), onPressed: _reload),
        IconButton(
          tooltip: 'Shared networks',
          icon: const Icon(Icons.hub_outlined),
          onPressed: () => context.push(const SharedNetworksScreen()),
        ),
        NetworkSortButton(
          fields: _subnetSortFields,
          field: _sortField,
          dir: _sortDir,
          onChanged: (f, d) => setState(() {
            _sortField = f;
            _sortDir = d;
            _total = null;
          }),
        ),
        if (desktop && context.session.canWrite)
          DesktopToolbarAction(onPressed: _create, icon: Icons.add, label: 'Add subnet'),
      ]),
      floatingActionButton: context.session.canWrite && !desktop
          ? FloatingActionButton.extended(onPressed: _create, icon: const Icon(Icons.add), label: const Text('Add subnet'))
          : null,
      body: ContentWidth(
        max: desktop ? 1400 : 900,
        child: LayoutBuilder(builder: (context, constraints) {
          final table = useDesktopColumns(context, constraints);
          return Column(children: [
          SearchField(
            hint: 'Prefix, address, pool or shared network',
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
                : Text('${Fmt.count(_total)} subnet${_total == 1 ? '' : 's'}', style: Theme.of(context).textTheme.bodySmall),
          ),
          if (table) DesktopColumns.header(_desktopWidths, const ['Prefix', 'Shared network', 'Kea ID', 'Address utilization']),
          Expanded(
            child: PagedList(
              key: ValueKey('$_text|$_version|$_sortField|$_sortDir|$_generation'),
              emptyText: 'No subnets found',
              fetch: (start, limit) async {
                final p = ApiPage.from(await api.get('/subnets', {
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
              itemBuilder: (ctx, s) {
                void open() => _open(storkInt(s['id']));
                if (!table) return SubnetTile(s, onTap: open);
                return DesktopColumns(widths: _desktopWidths, onOpen: open, cells: [
                  desktopCell(s['subnet'], mono: true),
                  desktopCell(s['sharedNetwork']),
                  desktopCell(storkItems(s['localSubnets']).map((ls) => ls['id']).whereType<num>().toSet().join(', ')),
                  UtilizationBar(_num(s['addrUtilization'])),
                ]);
              },
            ),
          ),
          ]);
        }),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Subnet detail
// ---------------------------------------------------------------------------

/// Subnet details (web `subnet-tab`): servers, pools, statistics, user
/// context, cascaded DHCP parameters and options, plus actions.
class SubnetDetailScreen extends StatefulWidget {
  const SubnetDetailScreen({super.key, required this.id});
  final int id;

  @override
  State<SubnetDetailScreen> createState() => _SubnetDetailScreenState();
}

class _SubnetDetailScreenState extends State<SubnetDetailScreen> {
  final _view = GlobalKey<AsyncViewState<Json>>();
  bool _changed = false;

  Future<void> _edit() async {
    final r = await context.push<Object?>(SubnetFormScreen(subnetId: widget.id));
    if (r != null && mounted) {
      _changed = true;
      _view.currentState?.reload();
    }
  }

  Future<void> _delete(Json s) async {
    final ok = await confirm(context,
        title: 'Delete subnet',
        message: 'Are you sure that you want to permanently delete subnet ${s['subnet']} from all its DHCP servers?');
    if (!ok || !mounted) return;
    final api = context.api;
    final r = await runBusy(context, () async {
      await api.delete('/subnets/${widget.id}');
      return true;
    }, success: 'Subnet ${s['subnet']} deleted');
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
          loader: () => context.api.getObj('/subnets/${widget.id}'),
          builder: (ctx, s, reload) => _build(ctx, s, reload),
        ),
      );

  Widget _build(BuildContext context, Json s, Future<void> Function() reload) {
    final canWrite = context.session.canWrite;
    final t = Theme.of(context);
    final prefix = '${s['subnet'] ?? ''}';
    final v6 = prefix.contains(':');
    final locals = storkItems(s['localSubnets']);
    final inNetwork = _filled(s['sharedNetwork']);
    final networkId = storkInt(s['sharedNetworkId']);
    final name = subnetName(s);
    final levels = ['Subnet', if (inNetwork) 'Shared network', 'Global'];
    List<Json?> paramLevels(Json ls) {
      final k = ls['keaConfigSubnetParameters'] as Json?;
      return [
        k?['subnetLevelParameters'] as Json?,
        if (inNetwork) k?['sharedNetworkLevelParameters'] as Json?,
        k?['globalParameters'] as Json?,
      ];
    }

    List<List<Json>> optionLevels(Json ls) => [for (final l in paramLevels(ls)) storkItems(l?['options'])];
    final equalPools = sameJson(locals.map((l) => [
          storkItems(l['pools']).map((p) => p['pool']).toList(),
          storkItems(l['prefixDelegationPools']).map((p) => [p['prefix'], p['delegatedLength'], p['excludedPrefix']]).toList(),
        ]));
    final equalOptions = sameJson(locals.map(optionLevels));
    final equalContext = sameJson(locals.map((l) => l['userContext']));
    final hasContext = locals.any((l) => l['userContext'] != null);
    String scope(Json ls, bool equal) => equal ? 'all servers' : '${ls['daemonLabel'] ?? 'daemon ${ls['daemonId']}'}';

    return Scaffold(
      appBar: AppBar(title: Text(prefix), actions: [
        if (canWrite && locals.isNotEmpty) IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined), onPressed: _edit),
        PopupMenuButton<String>(
          onSelected: (v) => switch (v) {
            'network' => context.push(SharedNetworkDetailScreen(id: networkId)),
            'delete' => _delete(s),
            _ => null,
          },
          itemBuilder: (_) => [
            if (networkId > 0)
              const PopupMenuItem(value: 'network', child: ListTile(leading: Icon(Icons.hub_outlined), title: Text('Show in shared network'))),
            if (canWrite)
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
              SectionCard(title: 'Subnet', children: [
                KV('Prefix', prefix, mono: true),
                if (name != null) KV('Name', name),
                KV('Family', v6 ? 'DHCPv6' : 'DHCPv4'),
                if (inNetwork)
                  KV('Shared network', '${s['sharedNetwork']}',
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: InkWell(
                          onTap: networkId > 0 ? () => context.push(SharedNetworkDetailScreen(id: networkId)) : null,
                          child: Text('${s['sharedNetwork']}',
                              style: TextStyle(color: t.colorScheme.primary, decoration: TextDecoration.underline)),
                        ),
                      )),
                if (_filled(s['clientClass'])) KV('Client class', '${s['clientClass']}'),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  OutlinedButton.icon(
                    onPressed: () => context.push(_SubnetLeasesScreen(subnetId: widget.id, prefix: prefix)),
                    icon: const Icon(Icons.receipt_long_outlined, size: 18),
                    label: const Text('Leases in subnet'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => context.push(_SubnetHostsScreen(subnetId: widget.id, prefix: prefix)),
                    icon: const Icon(Icons.devices_other_outlined, size: 18),
                    label: const Text('Hosts in subnet'),
                  ),
                  if (canWrite)
                    OutlinedButton.icon(
                      onPressed: () => context.push(HostFormScreen(presetSubnetId: widget.id)),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add reservation'),
                    ),
                ]),
              ]),
              DhcpServersCard(title: 'DHCP servers using the subnet', locals: locals, showSubnetId: true),
              for (final (i, ls) in locals.indexed)
                if (i == 0 || !equalPools)
                  SectionCard(title: 'Pools · ${scope(ls, equalPools)}', children: [
                    if (storkItems(ls['pools']).isEmpty && storkItems(ls['prefixDelegationPools']).isEmpty)
                      Text('No pools configured.', style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
                    for (final p in storkItems(ls['pools'])) AddressPoolBar(p),
                    for (final p in storkItems(ls['prefixDelegationPools'])) DelegatedPrefixBar(p),
                  ]),
              if (s['addrUtilization'] != null || s['pdUtilization'] != null || s['stats'] != null)
                NetworkStatsCard(network: s, v6: v6, locals: locals),
              if (hasContext)
                for (final (i, ls) in locals.indexed)
                  if (i == 0 || !equalContext)
                    SectionCard(title: 'User context · ${scope(ls, equalContext)}', children: [
                      if (ls['userContext'] == null)
                        Text('No user context configured.', style: TextStyle(color: t.colorScheme.onSurfaceVariant))
                      else
                        CodeBlock(const JsonEncoder.withIndent('  ').convert(ls['userContext'])),
                    ]),
              if (locals.isNotEmpty) ...[
                SectionCard(title: 'DHCP parameters', padding: false, children: [
                  CascadedParametersBoard(
                    levels: levels,
                    data: [for (final ls in locals) NamedParameters('${ls['daemonLabel'] ?? 'daemon ${ls['daemonId']}'}', paramLevels(ls))],
                  ),
                ]),
                for (final (i, ls) in locals.indexed)
                  if (i == 0 || !equalOptions)
                    SectionCard(title: 'DHCP options · ${scope(ls, equalOptions)}', children: [
                      DhcpOptionSetView(levels: [for (final l in levels) l.toLowerCase()], options: optionLevels(ls)),
                    ]),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

class _SubnetLeasesScreen extends StatefulWidget {
  const _SubnetLeasesScreen({required this.subnetId, required this.prefix});
  final int subnetId;
  final String prefix;

  @override
  State<_SubnetLeasesScreen> createState() => _SubnetLeasesScreenState();
}

class _SubnetLeasesScreenState extends State<_SubnetLeasesScreen> {
  String _text = '';
  int? _total;

  @override
  Widget build(BuildContext context) {
    final api = context.api;
    return Scaffold(
      appBar: AppBar(title: Text('Leases in ${widget.prefix}')),
      body: ContentWidth(
        child: Column(children: [
          SearchField(
            hint: 'Address, identifier or hostname',
            onChanged: (q) => setState(() {
              _text = q;
              _total = null;
            }),
          ),
          if (_total != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('${Fmt.count(_total)} lease${_total == 1 ? '' : 's'}', style: Theme.of(context).textTheme.bodySmall),
              ),
            ),
          Expanded(
            child: PagedList(
              key: ValueKey(_text),
              emptyText: 'No leases in this subnet',
              fetch: (start, limit) async {
                final p = ApiPage.from(await api.get('/lease-list', {
                  'start': start,
                  'limit': limit,
                  'subnetId': widget.subnetId,
                  'text': _text.isEmpty ? null : _text,
                }));
                if (mounted && _total != p.total) setState(() => _total = p.total);
                return p;
              },
              itemBuilder: (ctx, l) => LeaseTile(l),
            ),
          ),
        ]),
      ),
    );
  }
}

class _SubnetHostsScreen extends StatefulWidget {
  const _SubnetHostsScreen({required this.subnetId, required this.prefix});
  final int subnetId;
  final String prefix;

  @override
  State<_SubnetHostsScreen> createState() => _SubnetHostsScreenState();
}

class _SubnetHostsScreenState extends State<_SubnetHostsScreen> {
  String _text = '';
  int? _total;
  int _generation = 0;

  Future<void> _open(Json h) async {
    final r = await context.push<bool>(HostDetailScreen(id: storkInt(h['id'])));
    if (r == true && mounted) setState(() => _generation++);
  }

  Future<void> _addReservation() async {
    final result = await context.push<bool>(HostFormScreen(presetSubnetId: widget.subnetId));
    if (result == true && mounted) setState(() => _generation++);
  }

  @override
  Widget build(BuildContext context) {
    final api = context.api;
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('Hosts in ${widget.prefix}'), actions: [
        if (isDesktop(context) && context.session.canWrite)
          DesktopToolbarAction(onPressed: _addReservation, icon: Icons.add, label: 'Add reservation'),
      ]),
      floatingActionButton: context.session.canWrite && !isDesktop(context)
          ? FloatingActionButton(tooltip: 'Add reservation', onPressed: _addReservation, child: const Icon(Icons.add))
          : null,
      body: ContentWidth(
        child: Column(children: [
          SearchField(
            hint: 'Identifier, IP address or hostname',
            onChanged: (q) => setState(() {
              _text = q;
              _total = null;
            }),
          ),
          if (_total != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('${Fmt.count(_total)} host${_total == 1 ? '' : 's'}', style: t.textTheme.bodySmall),
              ),
            ),
          Expanded(
            child: PagedList(
              key: ValueKey('$_text|$_generation'),
              emptyText: 'No host reservations in this subnet',
              fetch: (start, limit) async {
                final p = ApiPage.from(await api.get('/hosts', {
                  'start': start,
                  'limit': limit,
                  'subnetId': widget.subnetId,
                  'text': _text.isEmpty ? null : _text,
                }));
                if (mounted && _total != p.total) setState(() => _total = p.total);
                return p;
              },
              itemBuilder: (ctx, h) {
                final ips = [
                  for (final r in [...storkItems(h['addressReservations']), ...storkItems(h['prefixReservations'])])
                    '${r['address'] ?? ''}'.replaceAll(RegExp(r'/(32|128)$'), ''),
                ];
                final ids = storkItems(h['hostIdentifiers']);
                final hostname = '${h['hostname'] ?? ''}';
                return ListTile(
                  onTap: () => _open(h),
                  title: Text(hostname.isNotEmpty ? hostname : 'Host ${h['id']}',
                      overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (ips.isNotEmpty)
                      Text(ips.join(', '),
                          style: monoStyle.copyWith(fontWeight: FontWeight.w600, color: t.colorScheme.onSurface),
                          overflow: TextOverflow.ellipsis),
                    for (final id in ids)
                      Text('${id['idType']}  ${id['idHexValue'] ?? ''}',
                          style: monoStyle.copyWith(fontSize: 12, color: t.colorScheme.onSurfaceVariant),
                          overflow: TextOverflow.ellipsis),
                  ]),
                  trailing: const Icon(Icons.chevron_right),
                );
              },
            ),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Subnet form (create / edit through the Stork config transaction API)
// ---------------------------------------------------------------------------

class _PoolDraft {
  _PoolDraft(String range, [Map<int, Json>? orig])
      : ctl = TextEditingController(text: range),
        orig = orig ?? {};
  final TextEditingController ctl;

  /// Original pool objects by daemon ID (empty for pools added in the form).
  final Map<int, Json> orig;
}

/// Creates or edits a subnet, mirroring web `subnet-form`: begins a config
/// transaction, submits a Subnet body (the begin subnet deep-copied with the
/// edits applied) and cancels the transaction when leaving without saving.
/// Pops with the new subnet ID after a create, `true` after an update.
class SubnetFormScreen extends StatefulWidget {
  const SubnetFormScreen({super.key, this.subnetId});
  final int? subnetId;

  @override
  State<SubnetFormScreen> createState() => _SubnetFormScreenState();
}

class _SubnetFormScreenState extends State<SubnetFormScreen> {
  final _form = GlobalKey<FormState>();
  StorkApi? _api;
  int? _txId;
  bool _saved = false;
  bool _loading = true;
  bool _dirty = false;
  Object? _beginError;

  List<Json> _daemons = const [];
  List<Json> _networks4 = const [];
  List<Json> _networks6 = const [];
  List<String> _existing = const [];
  Json? _orig;

  final _prefix = TextEditingController();
  final Set<int> _selected = {};
  int? _networkId;
  final _name = TextEditingController();
  String _origName = '';
  final _timers = KeaTimersDraft();
  final List<_PoolDraft> _pools = [];
  final List<DhcpOptionDraft> _options = [];
  bool _optionsDirty = false;
  bool _splitWarning = false;

  bool get _isUpdate => widget.subnetId != null;
  String get _base => _isUpdate ? '/subnets/${widget.subnetId}/transaction' : '/subnets/new/transaction';
  bool get _v6 => _prefix.text.contains(':');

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
    _prefix.dispose();
    _name.dispose();
    _timers.dispose();
    for (final p in _pools) {
      p.ctl.dispose();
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
        _api!.delete('$_base/${r['id']}').catchError((_) => null);
        return;
      }
      setState(() {
        _txId = storkInt(r['id']);
        _daemons = storkItems(r['daemons']).where((d) => d['name'] == 'dhcp4' || d['name'] == 'dhcp6').toList();
        _networks4 = storkItems(r['sharedNetworks4']);
        _networks6 = storkItems(r['sharedNetworks6']);
        _existing = [for (final s in (r['subnets'] as List?) ?? const []) '$s'];
        if (r['subnet'] is Json) {
          _initFrom(jsonCopy(r['subnet'] as Json));
        } else {
          _selected.addAll(_familyDaemons(false).map((d) => storkInt(d['id'])));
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

  void _initFrom(Json s) {
    _orig = s;
    _prefix.text = '${s['subnet'] ?? ''}';
    final locals = storkItems(s['localSubnets']);
    _selected.addAll(locals.map((l) => storkInt(l['daemonId'])));
    final nid = storkInt(s['sharedNetworkId']);
    _networkId = nid > 0 ? nid : null;
    _origName = subnetName(s) ?? '';
    _name.text = _origName;
    Json? params(Json ls) => (ls['keaConfigSubnetParameters'] as Json?)?['subnetLevelParameters'] as Json?;
    final first = locals.firstOrNull;
    final p = first == null ? null : params(first);
    _timers.load(p);
    for (final o in storkItems(p?['options'])) {
      _options.add(DhcpOptionDraft.fromJson(o));
    }
    final byRange = <String, _PoolDraft>{};
    for (final ls in locals) {
      for (final pool in storkItems(ls['pools'])) {
        final range = '${pool['pool']}';
        final d = byRange.putIfAbsent(range, () {
          final nd = _PoolDraft(range);
          _pools.add(nd);
          return nd;
        });
        d.orig[storkInt(ls['daemonId'])] = pool;
      }
    }
    _splitWarning = !sameJson(locals.map((l) {
      final pp = params(l);
      return [pp?['validLifetime'], pp?['renewTimer'], pp?['rebindTimer'], pp?['options'], (l['userContext'] as Json?)?['subnet-name']];
    }));
  }

  List<Json> _familyDaemons(bool v6) => _daemons.where((d) => d['name'] == (v6 ? 'dhcp6' : 'dhcp4')).toList();

  Set<int> _netDaemons(Json n) => storkItems(n['localSharedNetworks']).map((l) => storkInt(l['daemonId'])).toSet();

  /// Shared networks served by exactly the selected daemons (web SubnetFormState).
  List<Json> get _selectableNetworks => (_v6 ? _networks6 : _networks4).where((n) {
        final ids = _netDaemons(n);
        return ids.length == _selected.length && ids.containsAll(_selected);
      }).toList();

  void _touch() {
    if (_dirty) return;
    _dirty = true;
    if (mounted) setState(() {});
  }

  void _onPrefixChanged(String v) {
    final v6 = v.contains(':');
    final fam = _familyDaemons(v6).map((d) => storkInt(d['id'])).toSet();
    if (!fam.containsAll(_selected) || _selected.isEmpty) {
      setState(() {
        _selected
          ..clear()
          ..addAll(fam);
        _networkId = null;
      });
    } else {
      setState(() {});
    }
  }

  String? _validatePrefix(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'Required';
    final p = _Prefix.parse(s);
    if (p == null) return 'Use address/length, e.g. 192.0.2.0/24';
    if (!p.canonical) return 'Not in canonical form, use ${p.canonicalText}';
    if (_existing.contains(p.canonicalText) || _existing.contains(s)) return 'This subnet already exists';
    return null;
  }

  String? _validatePool(_PoolDraft d) {
    final s = d.ctl.text.trim();
    if (s.isEmpty) return 'Required';
    final r = _range(s);
    if (r == null) return 'Use first-last, e.g. 192.0.2.10-192.0.2.100';
    if (r.$1 > r.$2) return 'First address is greater than last';
    final p = _Prefix.parse(_prefix.text);
    if (p != null && (!p.contains(r.$1, r.$3) || !p.contains(r.$2, r.$3))) return 'Not within ${_prefix.text.trim()}';
    for (final o in _pools) {
      if (identical(o, d)) continue;
      final or = _range(o.ctl.text);
      if (or != null && or.$3 == r.$3 && r.$1 <= or.$2 && or.$1 <= r.$2) return 'Overlaps ${o.ctl.text.trim()}';
    }
    return null;
  }

  /// Builds the Subnet body like web `subnet-form` onSubmit /
  /// `convertFormToSubnet`, preserving every attribute not edited here.
  Json _buildSubnet() {
    final v6 = _v6;
    final orig = _orig;
    final subnet = orig == null ? <String, dynamic>{} : jsonCopy(orig);
    final origLocals = storkItems(orig?['localSubnets']);
    final origDaemons = origLocals.map((l) => storkInt(l['daemonId'])).toSet();
    final nameChanged = _name.text.trim() != _origName;
    if (!_isUpdate) subnet['subnet'] = _Prefix.parse(_prefix.text)!.canonicalText;
    if (_isUpdate) subnet['id'] = widget.subnetId;
    final net = _selectableNetworks.where((n) => storkInt(n['id']) == _networkId).firstOrNull;
    if (net != null) {
      subnet['sharedNetworkId'] = storkInt(net['id']);
      subnet['sharedNetwork'] = net['name'];
    } else {
      subnet
        ..remove('sharedNetworkId')
        ..remove('sharedNetwork');
    }
    final locals = <Json>[];
    for (final d in _daemons) {
      final id = storkInt(d['id']);
      if (!_selected.contains(id)) continue;
      final own = origLocals.where((l) => storkInt(l['daemonId']) == id).firstOrNull;
      final base = own ?? origLocals.firstOrNull;
      final ls = base == null ? <String, dynamic>{} : jsonCopy(base);
      ls
        ..['daemonId'] = id
        ..remove('daemonLabel')
        ..remove('stats')
        ..remove('statsCollectedAt');
      if (own == null) {
        // Same Kea subnet ID as the existing servers (web assignLocalSubnetIDsForUpdate).
        if (base != null && base['id'] != null) {
          ls['id'] = base['id'];
        } else {
          ls.remove('id');
        }
      }
      final params = ((ls['keaConfigSubnetParameters'] as Json?)?['subnetLevelParameters'] as Json?) ?? <String, dynamic>{};
      params.remove('optionsHash');
      ls['keaConfigSubnetParameters'] = {'subnetLevelParameters': params};
      _timers.apply(params, force: base == null);
      if (_optionsDirty || base == null) {
        params['options'] = [for (final o in _options) o.toJson(v6 ? 6 : 4)];
      }
      ls['pools'] = [
        for (final p in _pools)
          if (p.orig.isEmpty || p.orig.containsKey(id) || !origDaemons.contains(id))
            (jsonCopy(p.orig[id] ?? p.orig.values.firstOrNull ?? <String, dynamic>{})
              ..['pool'] = p.ctl.text.trim().replaceAll(' ', '')
              ..remove('stats')
              ..remove('statsCollectedAt')
              ..remove('utilization')),
      ];
      ls['prefixDelegationPools'] = [
        for (final p in storkItems(ls['prefixDelegationPools']))
          p
            ..remove('stats')
            ..remove('statsCollectedAt')
            ..remove('utilization'),
      ];
      if (nameChanged || base == null) {
        final ctx = (ls['userContext'] as Json?) ?? <String, dynamic>{};
        final name = _name.text.trim();
        if (name.isEmpty) {
          ctx.remove('subnet-name');
        } else {
          ctx['subnet-name'] = name;
        }
        ls['userContext'] = ctx.isEmpty ? null : ctx;
      }
      locals.add(ls);
    }
    subnet['localSubnets'] = locals;
    return subnet;
  }

  Future<void> _submit() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    if (_selected.isEmpty) {
      showError(context, 'Select at least one DHCP server');
      return;
    }
    final fam = _familyDaemons(_v6).map((d) => storkInt(d['id'])).toSet();
    if (!fam.containsAll(_selected)) {
      showError(context, 'Selected servers do not match the subnet family (${_v6 ? 'DHCPv6' : 'DHCPv4'})');
      return;
    }
    for (final o in _options) {
      if (o.fields.isEmpty) {
        showError(context, 'Option ${o.code.text} has no values');
        return;
      }
    }
    final body = _buildSubnet();
    final api = context.api;
    final r = await runBusy(context, () async => await api.post('$_base/$_txId/submit', body: body) ?? true,
        success: _isUpdate ? 'Subnet updated' : 'Subnet ${body['subnet']} created');
    if (r == null || !mounted) return;
    _saved = true;
    final newId = r is Json ? storkInt(r['subnetId']) : 0;
    Navigator.pop(context, _isUpdate || newId == 0 ? true : newId);
  }

  @override
  Widget build(BuildContext context) {
    final title = _isUpdate ? 'Edit subnet' : 'New subnet';
    if (_loading) {
      return Scaffold(appBar: AppBar(title: Text(title)), body: const Center(child: CircularProgressIndicator()));
    }
    if (_beginError != null) {
      return Scaffold(appBar: AppBar(title: Text(title)), body: ErrorView(error: _beginError, onRetry: _begin));
    }
    final t = Theme.of(context);
    final v6 = _v6;
    final prefixKnown = _Prefix.parse(_prefix.text) != null;
    final shownDaemons = prefixKnown ? _familyDaemons(v6) : _daemons;
    final networks = _selectableNetworks;
    if (_networkId != null && !networks.any((n) => storkInt(n['id']) == _networkId)) _networkId = null;
    final locked = _networkId != null;
    final pdPools = storkItems(_orig?['localSubnets']).expand((l) => storkItems(l['prefixDelegationPools'])).toList();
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
                    text: 'No DHCP servers can be edited. Subnets can only be managed on Kea servers with the '
                        'libdhcp_subnet_cmds or libdhcp_cb_cmds hook loaded.',
                  ),
                if (_splitWarning)
                  FormNotice(
                    color: StatusColors.of(context).warn,
                    text: 'The servers use different lifetimes, options or names for this subnet. The values of the first '
                        'server are shown; a field you change is applied to all selected servers, untouched fields keep '
                        'each server\'s own value.',
                  ),
                SectionCard(title: 'Subnet', children: [
                  TextFormField(
                    controller: _prefix,
                    enabled: !_isUpdate,
                    autocorrect: false,
                    style: monoStyle,
                    decoration: const InputDecoration(labelText: 'Subnet prefix', hintText: '192.0.2.0/24 or 2001:db8:1::/64'),
                    validator: _isUpdate ? null : _validatePrefix,
                    onChanged: _onPrefixChanged,
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _name,
                    decoration: const InputDecoration(labelText: 'Subnet name (optional)', helperText: 'Stored as user-context subnet-name'),
                  ),
                ]),
                SectionCard(title: 'DHCP servers', children: [
                  if (locked)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text('Servers are set by the shared network; unselect it to change them.', style: t.textTheme.bodySmall),
                    ),
                  Wrap(spacing: 8, runSpacing: 4, children: [
                    for (final d in shownDaemons)
                      FilterChip(
                        label: Text('${d['label'] ?? '${Fmt.daemonName(d['name'])} ${d['id']}'}'),
                        selected: _selected.contains(storkInt(d['id'])),
                        onSelected: locked
                            ? null
                            : (on) => setState(() {
                                  _touch();
                                  final id = storkInt(d['id']);
                                  on ? _selected.add(id) : _selected.remove(id);
                                }),
                      ),
                  ]),
                  if (shownDaemons.isEmpty) Text('No ${v6 ? 'DHCPv6' : 'DHCPv4'} servers available.', style: t.textTheme.bodySmall),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<int?>(
                    key: ValueKey('net|${networks.length}|$_networkId'),
                    initialValue: _networkId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'Shared network',
                      helperText: networks.isEmpty ? 'No shared network is served by exactly the selected servers' : null,
                    ),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('None')),
                      for (final n in networks) DropdownMenuItem<int?>(value: storkInt(n['id']), child: Text('${n['name']}')),
                    ],
                    onChanged: (v) => setState(() {
                      _touch();
                      _networkId = v;
                    }),
                  ),
                ]),
                SectionCard(
                  title: 'Address pools',
                  trailing: TextButton.icon(
                    onPressed: () => setState(() {
                      _touch();
                      _pools.add(_PoolDraft(''));
                    }),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add pool'),
                  ),
                  children: [
                    if (_pools.isEmpty) Text('No pools.', style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
                    for (final (i, p) in _pools.indexed)
                      Padding(
                        key: ObjectKey(p),
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(
                            child: TextFormField(
                              controller: p.ctl,
                              autocorrect: false,
                              style: monoStyle,
                              decoration: InputDecoration(
                                labelText: 'Pool ${i + 1}',
                                hintText: v6 ? '2001:db8:1::10-2001:db8:1::ff' : '192.0.2.10-192.0.2.100',
                                helperText: p.orig.isNotEmpty && p.orig.length < _selected.length
                                    ? 'Only on ${p.orig.keys.map((id) => _daemons.where((d) => storkInt(d['id']) == id).firstOrNull?['label'] ?? id).join(', ')}'
                                    : null,
                              ),
                              validator: (_) => _validatePool(p),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Remove pool',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => setState(() {
                              _touch();
                              _pools.removeAt(i).ctl.dispose();
                            }),
                          ),
                        ]),
                      ),
                    if (pdPools.isNotEmpty)
                      Text(
                        'Delegated prefix pools (${{for (final p in pdPools) '${p['prefix']}/${p['delegatedLength']}'}.join(', ')}) are kept unchanged.',
                        style: t.textTheme.bodySmall,
                      ),
                  ],
                ),
                SectionCard(title: 'Lease lifetimes', children: [
                  _timers.fields(context, inheritedHint: 'Empty: inherited from the shared network or global level'),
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
                    if (_options.isEmpty) Text('No subnet-level options.', style: TextStyle(color: t.colorScheme.onSurfaceVariant)),
                    for (final (i, o) in _options.indexed)
                      DhcpOptionDraftEditor(
                        key: ObjectKey(o),
                        draft: o,
                        v6: v6,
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
                const SizedBox(height: 8),
                FilledButton.icon(onPressed: _submit, icon: const Icon(Icons.check), label: Text(_isUpdate ? 'Save subnet' : 'Create subnet')),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

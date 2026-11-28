import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'communication_screen.dart' show CommunicationScreen;
import 'daemons_screen.dart'
    show DaemonDetailScreen, DaemonStatusIcon, DaemonsScreen, HaPair, VersionStatus, haAge, haHealthColor, haHealthIcon,
        haPairChip, haPairs, haServerHealth, storkInt, storkItems;
import 'events_screen.dart' show EventsPreview;
import 'machines_screen.dart' show MachinesScreen, showAgentInstallSheet;
import 'shared_networks_screen.dart' show SharedNetworkDetailScreen, SharedNetworksScreen;
import 'shell.dart' show TabAppBar;
import 'subnets_screen.dart' show SubnetDetailScreen, SubnetsScreen;

class _DashData {
  _DashData(this.overview, this.ha, this.commIssues, this.unauthorized, this.dnsDaemons);
  final Json overview;
  final List<HaPair> ha;
  final List<Json> commIssues;
  final int unauthorized;
  final List<Json> dnsDaemons;
}

/// Main dashboard (mirrors the Stork web UI dashboard), HA first.
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final _view = GlobalKey<AsyncViewState<_DashData>>();
  int _gen = 0;

  Future<_DashData> _load() async {
    final api = context.api;
    Future<T> soft<T>(Future<T> f, T fallback) => f.catchError((Object _) => fallback);
    final overviewF = api.getObj('/overview');
    final commF = soft(api.getObj('/daemons/communication-issues').then((j) => storkItems(j['items'])), const <Json>[]);
    final unauthF = soft(api.get('/machines/unauthorized/count').then((n) => (n as num?)?.toInt() ?? 0), 0);
    final dnsF = soft(
        api.getObj('/daemons', {'start': 0, 'limit': 20, 'daemons': 'named,pdns'}).then((j) => storkItems(j['items'])),
        const <Json>[]);
    final overview = await overviewF;

    // HA pairs: ask each HA-enabled DHCP daemon, dedupe the relationships.
    final ha = <HaPair>[];
    final seen = <String>{};
    final haDaemons = storkItems(overview['dhcpDaemons']).where((d) => d['haEnabled'] == true).toList();
    final statuses = await Future.wait(
        haDaemons.map((d) => soft(api.get('/daemons/${d['id']}/services/status').then(haPairs), const <HaPair>[])));
    for (final list in statuses) {
      for (final p in list) {
        final ids = p.servers.map((s) => storkInt(s['id'])).toList()..sort();
        if (seen.add('${p.daemon}|${p.name}|${ids.join(',')}')) ha.add(p);
      }
    }
    return _DashData(overview, ha, await commF, await unauthF, await dnsF);
  }

  Future<void> _reload() async {
    setState(() => _gen++);
    await _view.currentState?.reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: TabAppBar(title: 'Dashboard', actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _reload),
        ]),
        body: AsyncView<_DashData>(
          key: _view,
          autoRefresh: const Duration(seconds: 30),
          loader: _load,
          builder: (context, data, reload) => RefreshIndicator(
            onRefresh: _reload,
            child: ContentWidth(
              max: isDesktop(context) ? 1400 : 1000,
              child: LayoutBuilder(builder: (context, constraints) => ListView(
                padding: EdgeInsets.all(isDesktop(context) ? 16 : 12),
                children: _content(context, data, columns: useDesktopColumns(context, constraints)),
              )),
            ),
          ),
        ),
      );

  List<Widget> _content(BuildContext context, _DashData data, {required bool columns}) {
    final o = data.overview;
    final dhcp = storkItems(o['dhcpDaemons']);
    final hasV6 = storkItems((o['subnets6'] as Json?)?['items']).isNotEmpty ||
        Fmt.big((o['dhcp6Stats'] as Json?)?['totalNAs']) > BigInt.zero ||
        Fmt.big((o['dhcp6Stats'] as Json?)?['totalPDs']) > BigInt.zero ||
        dhcp.any((d) => d['name'] == 'dhcp6');
    final c = StatusColors.of(context);
    final banners = <Widget>[
      if (data.commIssues.isNotEmpty)
        _Banner(
          color: c.error,
          icon: Icons.sensors_off_outlined,
          text: 'Communication issues with ${data.commIssues.length} daemon${data.commIssues.length == 1 ? '' : 's'}',
          onTap: () => context.push(const CommunicationScreen()),
        ),
      if (data.unauthorized > 0)
        _Banner(
          color: c.warn,
          icon: Icons.hourglass_empty,
          text: '${data.unauthorized} unauthorized machine${data.unauthorized == 1 ? '' : 's'} waiting for authorization',
          onTap: () => context.push(const MachinesScreen(unauthorized: true)),
        ),
    ];
    if (dhcp.isEmpty && data.dnsDaemons.isEmpty) {
      return [...banners, const _Welcome()];
    }
    final activity = EventsPreview(key: ValueKey('ev$_gen'));
    final networks = [
      if (dhcp.isNotEmpty) ...[
        _StatsCard(v6: false, stats: (o['dhcp4Stats'] as Json?) ?? const {}),
        _SubnetsCard(v6: false, subnets: (o['subnets4'] as Json?) ?? const {}),
        if (storkItems((o['sharedNetworks4'] as Json?)?['items']).isNotEmpty)
          _NetworksCard(v6: false, networks: (o['sharedNetworks4'] as Json?) ?? const {}),
        if (hasV6) ...[
          _StatsCard(v6: true, stats: (o['dhcp6Stats'] as Json?) ?? const {}),
          _SubnetsCard(v6: true, subnets: (o['subnets6'] as Json?) ?? const {}),
          if (storkItems((o['sharedNetworks6'] as Json?)?['items']).isNotEmpty)
            _NetworksCard(v6: true, networks: (o['sharedNetworks6'] as Json?) ?? const {}),
        ],
      ],
    ];
    final services = [
      if (dhcp.isNotEmpty) _DhcpDaemonsCard(daemons: dhcp),
      if (data.dnsDaemons.isNotEmpty) _DnsDaemonsCard(daemons: data.dnsDaemons),
      activity,
    ];
    Widget stack(List<Widget> items) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final item in items) Padding(padding: const EdgeInsets.only(bottom: 12), child: item),
    ]);
    return [
      ...banners,
      if (data.ha.isNotEmpty) _HaCard(pairs: data.ha),
      if (columns && networks.isNotEmpty)
        Padding(
          padding: EdgeInsets.only(top: data.ha.isNotEmpty ? 12 : 0),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: stack(networks)),
            const SizedBox(width: 12),
            Expanded(child: stack(services)),
          ]),
        )
      else ...[...networks, ...services],
      const SizedBox(height: 24),
    ];
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.color, required this.icon, required this.text, required this.onTap});
  final Color color;
  final IconData icon;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
        color: color.withValues(alpha: 0.12),
        child: ListTile(
          leading: Icon(icon, color: color),
          title: Text(text, style: TextStyle(fontWeight: FontWeight.w600, color: color)),
          trailing: Icon(Icons.chevron_right, color: color),
          onTap: onTap,
        ),
      );
}

class _Welcome extends StatelessWidget {
  const _Welcome();

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Welcome to Stork!', style: t.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          const Text('Stork is a monitoring solution for ISC Kea DHCP and ISC BIND 9. It also integrates with the '
              'third-party PowerDNS server.'),
          const SizedBox(height: 10),
          const Text('The Stork documentation (Stork ARM) describes how to configure and use Stork.'),
          const SizedBox(height: 10),
          const Text('Currently, no machines are specified for monitoring in Stork. To add a new machine, install the '
              'Stork agent on it and authorize it on the Services page (unauthorized machines).'),
          const SizedBox(height: 10),
          const Text('Stork uses the "status-get" command to collect Kea status information. This command is only '
              'available in Kea 1.6.3 and later, so Stork cannot fully interact with older Kea versions.'),
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: () => context.push(const MachinesScreen(unauthorized: true)),
              icon: const Icon(Icons.dns_outlined),
              label: const Text('Machines'),
            ),
            if (context.session.canWrite)
              OutlinedButton.icon(
                onPressed: () => showAgentInstallSheet(context),
                icon: const Icon(Icons.download),
                label: const Text('Install agent'),
              ),
          ]),
        ]),
      ),
    );
  }
}

// ---- HA ----

class _HaCard extends StatelessWidget {
  const _HaCard({required this.pairs});
  final List<HaPair> pairs;

  @override
  Widget build(BuildContext context) => SectionCard(
        title: 'High Availability',
        children: [
          for (var i = 0; i < pairs.length; i++) ...[
            if (i > 0) const Divider(height: 24),
            _HaPairView(pair: pairs[i]),
          ],
        ],
      );
}

class _HaPairView extends StatelessWidget {
  const _HaPairView({required this.pair});
  final HaPair pair;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(Icons.sync_alt, color: t.colorScheme.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(pair.name?.isNotEmpty == true ? pair.name! : 'Relationship', style: t.textTheme.titleMedium),
            Text(Fmt.daemonName(pair.daemon), style: t.textTheme.bodySmall),
          ]),
        ),
        haPairChip(context, pair),
      ]),
      const SizedBox(height: 10),
      LayoutBuilder(builder: (context, box) {
        final tiles = [for (final s in pair.servers) _HaServerTile(server: s)];
        if (box.maxWidth >= 560 && tiles.length > 1) {
          return IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (var i = 0; i < tiles.length; i++) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: tiles[i])],
            ]),
          );
        }
        return Column(children: [
          for (var i = 0; i < tiles.length; i++) ...[if (i > 0) const SizedBox(height: 8), tiles[i]],
        ]);
      }),
    ]);
  }
}

class _HaServerTile extends StatelessWidget {
  const _HaServerTile({required this.server});
  final Json server;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = server;
    final h = haServerHealth(s);
    final color = haHealthColor(context, h);
    final id = storkInt(s['id']);
    final role = '${s['role'] ?? ''}';
    final state = (s['state'] as String?)?.isNotEmpty == true ? s['state'] as String : 'fetching...';
    final failover = Fmt.parseDate(s['failoverTime']);
    final small = t.textTheme.bodySmall;
    return Material(
      color: color.withValues(alpha: 0.07),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: color.withValues(alpha: 0.35))),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: id > 0 ? () => context.push(DaemonDetailScreen(id: id)) : null,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(haHealthIcon(h), color: color, size: 20),
              const SizedBox(width: 6),
              Expanded(
                child: Text(id > 0 ? '${s['label'] ?? 'daemon $id'}' : 'non-monitored server',
                    style: t.textTheme.titleSmall, overflow: TextOverflow.ellipsis),
              ),
              StatusChip(role.isEmpty ? '?' : role, color: t.colorScheme.primary),
            ]),
            const SizedBox(height: 8),
            Text(state, style: t.textTheme.titleMedium?.copyWith(color: color, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Wrap(spacing: 12, runSpacing: 2, children: [
              Text(s['inTouch'] == null ? 'control: unknown' : (s['inTouch'] == true ? 'in touch' : 'not in touch'),
                  style: small?.copyWith(color: s['inTouch'] == false ? StatusColors.of(context).error : null)),
              Text('status ${haAge(s['age'])}', style: small),
              Text('scopes: ${((s['scopes'] as List?) ?? const []).isEmpty ? 'none' : (s['scopes'] as List).join(', ')}', style: small),
            ]),
            const SizedBox(height: 2),
            Text(failover == null ? 'Last failover: never' : 'Last failover: ${Fmt.dateTime(failover)} (${Fmt.relative(failover)})',
                style: small),
          ]),
        ),
      ),
    );
  }
}

// ---- DHCP statistics ----

String _pct(Object? assigned, Object? total) {
  final t = Fmt.big(total);
  if (t == BigInt.zero) return '0 %';
  final a = Fmt.big(assigned);
  return Fmt.percent((a * BigInt.from(1000) ~/ t).toInt() / 10);
}

class _StatsCard extends StatelessWidget {
  const _StatsCard({required this.v6, required this.stats});
  final bool v6;
  final Json stats;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    Widget stat(String label, Object? assigned, Object? total) {
      final tot = Fmt.big(total);
      final pct = tot == BigInt.zero ? 0.0 : (Fmt.big(assigned) * BigInt.from(1000) ~/ tot).toInt() / 10;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(label, style: t.textTheme.bodyMedium)),
            Text('${Fmt.count(assigned)} / ${Fmt.count(total)}', style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(width: 8),
            SizedBox(width: 56, child: Text(_pct(assigned, total), textAlign: TextAlign.end, style: t.textTheme.bodySmall)),
          ]),
          const SizedBox(height: 4),
          UtilizationBar(pct, compact: true),
        ]),
      );
    }

    return SectionCard(
      title: v6 ? 'DHCPv6 statistics' : 'DHCPv4 statistics',
      children: v6
          ? [
              stat('Addresses (NA)', stats['assignedNAs'], stats['totalNAs']),
              stat('Prefixes (PD)', stats['assignedPDs'], stats['totalPDs']),
              KV('Declined', Fmt.count(stats['declinedNAs'])),
            ]
          : [
              stat('Addresses', stats['assignedAddresses'], stats['totalAddresses']),
              KV('Declined', Fmt.count(stats['declinedAddresses'])),
            ],
    );
  }
}

class _SubnetsCard extends StatelessWidget {
  const _SubnetsCard({required this.v6, required this.subnets});
  final bool v6;
  final Json subnets;

  @override
  Widget build(BuildContext context) {
    final items = storkItems(subnets['items']);
    final total = storkInt(subnets['total']);
    final c = StatusColors.of(context);
    return SectionCard(
      title: '${v6 ? 'DHCPv6' : 'DHCPv4'} subnets: $total',
      padding: false,
      trailing: TextButton(onPressed: () => context.push(const SubnetsScreen()), child: const Text('More')),
      children: [
        if (items.isEmpty) const ListTile(dense: true, title: Text('No subnets')),
        for (final sn in items)
          Builder(builder: (context) {
            final util = (sn['addrUtilization'] as num?) ?? 0;
            final pd = sn['pdUtilization'] as num?;
            final keaId = storkItems(sn['localSubnets']).firstOrNull?['id'];
            final stats = (sn['stats'] as Json?) ?? const {};
            return ListTile(
              title: Row(children: [
                if (keaId != null) Text('[$keaId] ', style: Theme.of(context).textTheme.bodySmall),
                Expanded(child: Text('${sn['subnet'] ?? ''}', style: monoStyle.copyWith(fontWeight: FontWeight.w600))),
                if (util > 90)
                  Icon(Icons.error, size: 18, color: c.error)
                else if (util > 80)
                  Icon(Icons.warning_amber_rounded, size: 18, color: c.warn),
              ]),
              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const SizedBox(height: 4),
                UtilizationBar(util, label: v6 ? 'addresses' : '${Fmt.count(stats['assigned-addresses'])} / ${Fmt.count(stats['total-addresses'])}'),
                if (v6 && pd != null) UtilizationBar(pd, label: 'prefixes'),
              ]),
              onTap: sn['id'] == null ? null : () => context.push(SubnetDetailScreen(id: storkInt(sn['id']))),
            );
          }),
      ],
    );
  }
}

class _NetworksCard extends StatelessWidget {
  const _NetworksCard({required this.v6, required this.networks});
  final bool v6;
  final Json networks;

  @override
  Widget build(BuildContext context) {
    final items = storkItems(networks['items']);
    return SectionCard(
      title: '${v6 ? 'DHCPv6' : 'DHCPv4'} shared networks: ${storkInt(networks['total'])}',
      padding: false,
      trailing: TextButton(onPressed: () => context.push(const SharedNetworksScreen()), child: const Text('More')),
      children: [
        for (final n in items)
          ListTile(
            title: Text('${n['name'] ?? ''}'),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('${storkItems(n['subnets']).length} subnets'),
              const SizedBox(height: 4),
              UtilizationBar((n['addrUtilization'] as num?) ?? 0, label: 'addresses'),
            ]),
            onTap: n['id'] == null ? null : () => context.push(SharedNetworkDetailScreen(id: storkInt(n['id']))),
          ),
      ],
    );
  }
}

// ---- Daemons ----

class _DhcpDaemonsCard extends StatelessWidget {
  const _DhcpDaemonsCard({required this.daemons});
  final List<Json> daemons;

  static String _rps(Object? v) => v == null ? '–' : (v as num).toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = StatusColors.of(context);
    final small = t.textTheme.bodySmall;
    return SectionCard(
      title: 'DHCP service status',
      padding: false,
      trailing: TextButton(onPressed: () => context.push(const DaemonsScreen()), child: const Text('All daemons')),
      children: [
        for (final d in daemons)
          ListTile(
            isThreeLine: true,
            leading: DaemonStatusIcon(d),
            title: Text('${Fmt.daemonName(d['name'])} on ${d['machineLabel'] ?? 'machine ${d['machineId']}'}'),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 10, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                VersionStatus(name: d['name'] as String?, version: d['version'] as String?, style: small),
                Text('up ${Fmt.duration(d['uptime'] as num?)}', style: small),
                Tooltip(
                  message: 'Responses (${d['name'] == 'dhcp4' ? 'ACKs' : 'REPLYs'}) per second over the last 15 minutes / 24 hours',
                  child: Text('RPS ${_rps(d['rps1'])} / ${_rps(d['rps2'])}', style: small),
                ),
              ]),
              const SizedBox(height: 2),
              Wrap(spacing: 10, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(_haText(d), style: small),
                if (_failure(d) != null) Text('HA failure: ${_failure(d)}', style: small),
                if (storkInt(d['agentCommErrors']) > 0)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.warning_amber_rounded, size: 15, color: c.warn),
                    const SizedBox(width: 3),
                    Text('${d['agentCommErrors']} agent comm errors', style: small?.copyWith(color: c.warn)),
                  ]),
              ]),
            ]),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push(DaemonDetailScreen(id: storkInt(d['id']))),
          ),
      ],
    );
  }

  static const _order = {
    'unavailable': 0, 'terminated': 0, 'partner-down': 1, 'communication-recovery': 1, 'partner-in-maintenance': 2,
    'in-maintenance': 2, 'waiting': 3, 'syncing': 3, 'ready': 3,
  };

  /// Most alarming HA state of a daemon, like the web UI.
  static Json? _worst(Json d) {
    final ov = storkItems(d['haOverview']);
    if (ov.isEmpty) return null;
    ov.sort((a, b) => (_order[a['haState']] ?? 9).compareTo(_order[b['haState']] ?? 9));
    return ov.first;
  }

  static String _haText(Json d) {
    if (d['haEnabled'] != true) return 'HA not configured';
    final w = _worst(d);
    final st = w?['haState'] as String?;
    return 'HA ${st == null || st.isEmpty ? 'fetching…' : st}';
  }

  static String? _failure(Json d) {
    if (d['haEnabled'] != true) return null;
    final w = _worst(d);
    if (w == null || (w['haState'] as String?)?.isEmpty != false) return null;
    final f = Fmt.parseDate(w['haFailureAt']);
    return f == null ? 'never' : Fmt.dateTime(f);
  }
}

class _DnsDaemonsCard extends StatelessWidget {
  const _DnsDaemonsCard({required this.daemons});
  final List<Json> daemons;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall;
    return SectionCard(
      title: 'DNS service status',
      padding: false,
      children: [
        for (final d in daemons)
          ListTile(
            leading: DaemonStatusIcon(d),
            title: Text('${Fmt.daemonName(d['name'])} on ${d['machineLabel'] ?? 'machine ${d['machineId']}'}'),
            subtitle: Wrap(spacing: 10, children: [
              VersionStatus(name: d['name'] as String?, version: d['version'] as String?, style: small),
              Text('up ${Fmt.duration(d['uptime'] as num?)}', style: small),
              if (d['zoneCount'] != null) Text('${d['zoneCount']} zone configs', style: small),
            ]),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push(DaemonDetailScreen(id: storkInt(d['id']))),
          ),
      ],
    );
  }
}

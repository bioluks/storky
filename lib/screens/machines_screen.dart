import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show DaemonDetailScreen, DaemonStatusIcon, VersionStatus, storkInt, storkItems;
import 'events_screen.dart' show EventsPreview, EventsScreen;
import 'shell.dart' show TabAppBar;

/// Machines ("Services" tab): authorized and unauthorized Stork agents.
///
/// With [unauthorized] set, the screen is a pushed page (back button)
/// opened on the unauthorized list.
class MachinesScreen extends StatefulWidget {
  const MachinesScreen({super.key, this.unauthorized = false});
  final bool unauthorized;

  @override
  State<MachinesScreen> createState() => _MachinesScreenState();
}

class _MachinesScreenState extends State<MachinesScreen> {
  final _list = GlobalKey<PagedListState>();
  late bool _authorized = !widget.unauthorized;
  String _q = '';
  String? _sort;
  String _dir = 'asc';
  int _unauthCount = 0;
  bool? _registrationEnabled;

  @override
  void initState() {
    super.initState();
    _loadCounts();
  }

  Future<void> _loadCounts() async {
    final api = context.api;
    try {
      final n = await api.get('/machines/unauthorized/count');
      if (mounted) setState(() => _unauthCount = (n as num?)?.toInt() ?? 0);
    } catch (_) {}
    try {
      final s = await api.getObj('/settings');
      if (mounted) setState(() => _registrationEnabled = s['enableMachineRegistration'] as bool?);
    } catch (_) {}
  }

  Future<void> _refresh() async {
    _loadCounts();
    await _list.currentState?.refresh();
  }

  void _apply(VoidCallback change) {
    setState(change);
    _list.currentState?.refresh();
  }

  Future<void> _authorize(Json m) async {
    final api = context.api;
    final r = await runBusy(context, () => setMachineAuthorized(api, m, true), success: 'Machine authorized');
    if (r != null) await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    final desktop = isDesktop(context);
    final actions = [
      if (desktop) IconButton(tooltip: 'Refresh machines', icon: const Icon(Icons.refresh), onPressed: _refresh),
      PopupMenuButton<String>(
        tooltip: 'Sort',
        icon: const Icon(Icons.sort),
        onSelected: (v) => _apply(() {
          if (v == _sort) {
            _dir = _dir == 'asc' ? 'desc' : 'asc';
          } else {
            _sort = v;
            _dir = 'asc';
          }
        }),
        itemBuilder: (_) => [
          for (final o in const [
            ('hostname', 'Hostname'),
            ('address', 'Address'),
            ('agent_version', 'Agent version'),
            ('cpus_load', 'CPU load'),
            ('used_memory', 'Used memory'),
            ('last_visited_at', 'Last visited'),
          ])
            CheckedPopupMenuItem(
              value: o.$1,
              checked: _sort == o.$1,
              child: Text(_sort == o.$1 ? '${o.$2} (${_dir == 'asc' ? '↑' : '↓'})' : o.$2),
            ),
        ],
      ),
      if (s.canWrite)
        IconButton(
          tooltip: 'Install Stork agent on a new machine',
          icon: const Icon(Icons.add_to_queue),
          onPressed: () => showAgentInstallSheet(context),
        ),
    ];
    final body = ContentWidth(
      max: desktop ? 1400 : 900,
      child: LayoutBuilder(builder: (context, constraints) {
        final table = _authorized && useDesktopColumns(context, constraints);
        return PagedList(
        key: _list,
        emptyText: _authorized ? 'No machines found' : 'No unauthorized machines',
        header: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SearchField(hint: 'Search machines', onChanged: (q) => _apply(() => _q = q)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                const ButtonSegment(value: true, label: Text('Authorized'), icon: Icon(Icons.verified_user_outlined)),
                ButtonSegment(
                  value: false,
                  icon: const Icon(Icons.hourglass_empty),
                  label: Badge(
                    isLabelVisible: _unauthCount > 0,
                    label: Text('$_unauthCount'),
                    offset: const Offset(14, -6),
                    child: const Text('Unauthorized'),
                  ),
                ),
              ],
              selected: {_authorized},
              onSelectionChanged: (v) => _apply(() => _authorized = v.first),
            ),
          ),
          if (!_authorized && _registrationEnabled == false)
            Card(
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              color: StatusColors.of(context).warn.withValues(alpha: 0.1),
              child: ListTile(
                leading: Icon(Icons.warning_amber_rounded, color: StatusColors.of(context).warn),
                title: const Text('Registration of new machines is disabled. Enable it in the Stork settings if you '
                    'expect new machines on this list.'),
              ),
            ),
          const SizedBox(height: 8),
          if (table) DesktopColumns.header(_machineWidths, const ['Machine', 'Address', 'Agent version', 'Daemons', 'Status']),
        ]),
        fetch: (start, limit) async => ApiPage.from(await context.api.get('/machines', {
          'start': start,
          'limit': limit,
          'text': _q.isEmpty ? null : _q,
          'authorized': _authorized,
          'sortField': _sort,
          'sortDir': _sort == null ? null : _dir,
        })),
        itemBuilder: (context, m) => table ? _desktopMachine(m) : MachineTile(
          machine: m,
          onAuthorize: !_authorized && s.canWrite ? () => _authorize(m) : null,
          onChanged: _refresh,
        ),
        );
      }),
    );
    return Scaffold(
      appBar: widget.unauthorized
          ? AppBar(title: const Text('Machines'), actions: actions)
          : TabAppBar(title: desktop ? 'Machines' : 'Services', actions: actions),
      body: body,
    );
  }

  static const _machineWidths = [4, 4, 3, 3, 4];

  Widget _desktopMachine(Json machine) => DesktopColumns(widths: _machineWidths, cells: [
    desktopCell(machine['hostname'] ?? machine['address']),
    desktopCell('${machine['address']}:${machine['agentPort']}', mono: true),
    desktopCell(machine['agentVersion']),
    desktopCell(storkItems(machine['daemons']).map((daemon) => Fmt.daemonName(daemon['name'])).join(', ')),
    desktopCell(machine['error'], empty: 'Connected'),
  ], onOpen: () async {
    final changed = await context.push<bool>(MachineDetailScreen(id: storkInt(machine['id'])));
    if (changed == true && mounted) await _refresh();
  });
}

/// PUT /machines/{id} with the machine body and `authorized` set.
Future<Json?> setMachineAuthorized(StorkApi api, Json machine, bool authorized) async {
  final body = Map<String, dynamic>.of(machine)..['authorized'] = authorized;
  final r = await api.put('/machines/${machine['id']}', body: body);
  return r is Json ? r : body;
}

class MachineTile extends StatelessWidget {
  const MachineTile({super.key, required this.machine, this.onAuthorize, this.onChanged});
  final Json machine;
  final VoidCallback? onAuthorize;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final m = machine;
    final t = Theme.of(context);
    final c = StatusColors.of(context);
    final err = m['error'] as String?;
    final daemons = storkItems(m['daemons']);
    final small = t.textTheme.bodySmall;
    return ListTile(
      isThreeLine: true,
      leading: Icon(Icons.dns, color: err != null && err.isNotEmpty ? c.error : t.colorScheme.primary),
      title: Text('${(m['hostname'] as String?)?.isNotEmpty == true ? m['hostname'] : m['address']}'),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${m['address']}:${m['agentPort']}', style: monoStyle.copyWith(fontSize: 12, color: t.colorScheme.onSurfaceVariant)),
        Wrap(spacing: 10, children: [
          if ((m['agentVersion'] as String?)?.isNotEmpty == true)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Text('agent ', style: small),
              VersionStatus(name: 'stork', version: m['agentVersion'] as String?, style: small),
            ]),
          if (m['cpusLoad'] != null) Text('load ${m['cpusLoad']}', style: small),
          if (m['usedMemory'] != null)
            Text(m['memory'] == null ? 'mem ${m['usedMemory']} %' : 'mem ${m['usedMemory']} % of ${m['memory']} GiB', style: small),
        ]),
        if (onAuthorize != null && (m['agentToken'] as String?)?.isNotEmpty == true)
          Text('Agent token: ${m['agentToken']}', style: monoStyle.copyWith(fontSize: 11), overflow: TextOverflow.ellipsis),
        if (err != null && err.isNotEmpty) Text(err, style: small?.copyWith(color: c.error)),
        if (daemons.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(spacing: 6, runSpacing: 4, children: [
              for (final d in daemons)
                StatusChip(
                  '${Fmt.daemonName(d['name'])} ${d['version'] ?? ''}'.trim(),
                  color: d['monitored'] == false ? c.muted : (d['active'] == true ? c.ok : c.error),
                  icon: d['active'] == true ? Icons.check_circle : Icons.cancel,
                ),
            ]),
          ),
      ]),
      trailing: onAuthorize != null
          ? FilledButton.tonal(onPressed: onAuthorize, child: const Text('Authorize'))
          : const Icon(Icons.chevron_right),
      onTap: () async {
        final changed = await context.push<bool>(MachineDetailScreen(id: storkInt(m['id'])));
        if (changed == true) onChanged?.call();
      },
    );
  }
}

/// "Installing Stork Agent on a New Machine" instructions with the server
/// token (mirrors the web UI dialog).
Future<void> showAgentInstallSheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const FractionallySizedBox(heightFactor: 0.85, child: _AgentInstallSheet()),
    );

class _AgentInstallSheet extends StatefulWidget {
  const _AgentInstallSheet();

  @override
  State<_AgentInstallSheet> createState() => _AgentInstallSheetState();
}

class _AgentInstallSheetState extends State<_AgentInstallSheet> {
  String? _token;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final j = await context.api.getObj('/machines-server-token');
      if (mounted) setState(() => _token = j['token'] as String?);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _regenerate() async {
    final ok = await confirm(context,
        title: 'Regenerate server token',
        message: 'Agents being installed with the old token will be rejected. Already registered machines are not '
            'affected. Regenerate only if the token has been compromised.',
        action: 'Regenerate');
    if (!ok || !mounted) return;
    final api = context.api;
    final j = await runBusy(context, () => api.put('/machines-server-token'), success: 'Server token regenerated');
    if (j is Json && mounted) setState(() => _token = j['token'] as String?);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = context.session;
    final base = context.api.baseUrl.toString().replaceFirst(RegExp(r'/+$'), '');
    final cmds = 'wget $base/stork-install-agent.sh\nchmod a+x stork-install-agent.sh\nsudo ./stork-install-agent.sh';
    return ListView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 24), children: [
      Text('Agent installation instructions', style: t.textTheme.titleLarge),
      const SizedBox(height: 12),
      const Text('Copy these commands and paste them into a terminal on the machine where the Stork agent is being installed.'),
      const SizedBox(height: 8),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: CodeBlock(cmds)),
        IconButton(tooltip: 'Copy commands', icon: const Icon(Icons.copy), onPressed: () => copyToClipboard(context, cmds)),
      ]),
      const SizedBox(height: 16),
      const Text('During agent installation, you will be prompted for a server token.'),
      const SizedBox(height: 8),
      if (_error != null)
        ErrorView(error: _error)
      else if (_token == null)
        const Center(child: CircularProgressIndicator())
      else
        Row(children: [
          Expanded(child: CodeBlock(_token!)),
          IconButton(tooltip: 'Copy server token', icon: const Icon(Icons.copy), onPressed: () => copyToClipboard(context, _token!)),
        ]),
      if (s.isSuperAdmin && _token != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(onPressed: _regenerate, icon: const Icon(Icons.refresh), label: const Text('Regenerate')),
        ),
      const SizedBox(height: 8),
      const Text('Providing the token will cause the new machine to be automatically added to the Stork server and authorized.'),
      const SizedBox(height: 8),
      const Text('If Enter is pressed with no token value provided, the new machine will wait for authorization; it then '
          'appears on the Unauthorized list.'),
    ]);
  }
}

// ---------------------------------------------------------------------------
// Machine detail
// ---------------------------------------------------------------------------

class MachineDetailScreen extends StatefulWidget {
  const MachineDetailScreen({super.key, required this.id});
  final int id;

  @override
  State<MachineDetailScreen> createState() => _MachineDetailScreenState();
}

class _MachineDetailScreenState extends State<MachineDetailScreen> {
  final _view = GlobalKey<AsyncViewState<Json>>();
  Json? _fresh;
  bool _changed = false;
  int _gen = 0;

  Future<void> _reload() async {
    setState(() => _gen++);
    await _view.currentState?.reload();
  }

  Future<void> _getState() async {
    final api = context.api;
    final j = await runBusy(context, () => api.getObj('/machines/${widget.id}/state'), success: 'Machine state refreshed');
    if (j == null) return;
    _fresh = j;
    await _reload();
  }

  Future<void> _ping(Json m) async {
    final api = context.api;
    await runBusy(context, () async {
      final token = (await api.getObj('/machines-server-token'))['token'];
      await api.post('/machines/${widget.id}/ping', body: {'agentToken': m['agentToken'] ?? '', 'serverToken': token ?? ''});
    }, success: 'Machine responded to ping');
  }

  Future<void> _setAuthorized(Json m, bool v) async {
    if (!v) {
      final ok = await confirm(context,
          title: 'Unauthorize machine',
          message: 'Stork stops monitoring ${m['hostname'] ?? m['address']} until it is authorized again.',
          action: 'Unauthorize');
      if (!ok || !mounted) return;
    }
    final api = context.api;
    final r = await runBusy(context, () => setMachineAuthorized(api, m, v), success: v ? 'Machine authorized' : 'Machine unauthorized');
    if (r != null) {
      _changed = true;
      await _reload();
    }
  }

  Future<void> _delete(Json m) async {
    final ok = await confirm(context,
        title: 'Remove machine',
        message: 'Remove ${m['hostname'] ?? m['address']} and all its daemons from Stork? '
            'The agent re-registers if it is still running and registration is enabled.',
        action: 'Remove');
    if (!ok || !mounted) return;
    final api = context.api;
    final r = await runBusy(context, () => api.delete('/machines/${widget.id}').then((_) => true), success: 'Machine removed');
    if (r == true && mounted) Navigator.pop(context, true);
  }

  Future<void> _editAddress(Json m) async {
    final addr = TextEditingController(text: '${m['address'] ?? ''}');
    final port = TextEditingController(text: '${m['agentPort'] ?? ''}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Change machine address'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('The Stork server will use the new address and/or port to communicate with this machine. Ensure '
              'the agent is using them too.'),
          const SizedBox(height: 12),
          TextField(controller: addr, decoration: const InputDecoration(labelText: 'Address'), autocorrect: false),
          const SizedBox(height: 8),
          TextField(
            controller: port,
            decoration: const InputDecoration(labelText: 'Port', hintText: '8080'),
            keyboardType: TextInputType.number,
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Change')),
        ],
      ),
    );
    final a = addr.text.trim();
    final p = int.tryParse(port.text.trim()) ?? 8080;
    addr.dispose();
    port.dispose();
    if (ok != true || !mounted || a.isEmpty) return;
    final api = context.api;
    final body = Map<String, dynamic>.of(m)
      ..['address'] = a
      ..['agentPort'] = p;
    final r = await runBusy(context, () => api.put('/machines/${widget.id}', body: body).then((_) => true), success: 'Address changed');
    if (r == true) {
      _changed = true;
      await _reload();
    }
  }

  Future<void> _dump() async {
    final api = context.api;
    final url = api.baseUrl.replace(path: '${api.baseUrl.path.replaceFirst(RegExp(r'/+$'), '')}/api/machines/${widget.id}/dump');
    // Fetch once to check availability and report the approximate size.
    final body = await runBusy(context, () => api.getText('/machines/${widget.id}/dump'));
    if (body == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.archive_outlined),
        title: const Text('Troubleshooting dump'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('The server prepared a gzip archive of about ${Fmt.bytes(body.length)}. '
              'Download it in a browser where you are logged into the Stork web UI:'),
          const SizedBox(height: 8),
          SelectableText('$url', style: monoStyle.copyWith(fontSize: 12)),
        ]),
        actions: [
          TextButton(onPressed: () => copyToClipboard(c, '$url'), child: const Text('Copy URL')),
          FilledButton(
            onPressed: () {
              Navigator.pop(c);
              launchUrl(url, mode: LaunchMode.externalApplication);
            },
            child: const Text('Open in browser'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) Navigator.pop(context, _changed || result == true);
        },
        child: Scaffold(
          appBar: AppBar(title: const Text('Machine'), actions: [
            IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _reload),
          ]),
          body: AsyncView<Json>(
            key: _view,
            loader: () async {
              final f = _fresh;
              _fresh = null;
              return f ?? await context.api.getObj('/machines/${widget.id}');
            },
            builder: (context, m, reload) => RefreshIndicator(
              onRefresh: _reload,
              child: ContentWidth(
                max: 1000,
                child: ListView(padding: const EdgeInsets.all(12), children: _sections(context, m)),
              ),
            ),
          ),
        ),
      );

  List<Widget> _sections(BuildContext context, Json m) {
    final s = context.session;
    final t = Theme.of(context);
    final c = StatusColors.of(context);
    final authorized = m['authorized'] == true;
    final err = m['error'] as String?;
    final daemons = storkItems(m['daemons']);
    final virtRole = m['virtualizationRole'] as String?;
    return [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(Icons.dns, size: 32, color: t.colorScheme.primary),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${(m['hostname'] as String?)?.isNotEmpty == true ? m['hostname'] : m['address']}',
                      style: t.textTheme.titleLarge),
                  Text('${m['address']}:${m['agentPort']}', style: monoStyle.copyWith(color: t.colorScheme.onSurfaceVariant)),
                ]),
              ),
              if (s.canWrite)
                IconButton(tooltip: 'Change address', icon: const Icon(Icons.edit_outlined), onPressed: () => _editAddress(m)),
            ]),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 6, children: [
              authorized ? StatusChip.ok(context, 'Authorized') : StatusChip.warn(context, 'Unauthorized'),
              if (err != null && err.isNotEmpty) StatusChip.error(context, err),
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (!authorized && s.canWrite)
                FilledButton.icon(onPressed: () => _setAuthorized(m, true), icon: const Icon(Icons.verified_user), label: const Text('Authorize')),
              if (authorized) ...[
                FilledButton.tonalIcon(onPressed: _getState, icon: const Icon(Icons.sync), label: const Text('Get latest state')),
                OutlinedButton.icon(onPressed: () => _ping(m), icon: const Icon(Icons.network_ping), label: const Text('Ping')),
                OutlinedButton.icon(onPressed: _dump, icon: const Icon(Icons.download), label: const Text('Dump troubleshooting data')),
              ],
              OutlinedButton.icon(
                onPressed: () => context.push(EventsScreen(machineId: widget.id)),
                icon: const Icon(Icons.event_note_outlined),
                label: const Text('Events'),
              ),
              if (authorized && s.canWrite)
                OutlinedButton.icon(
                  onPressed: () => _setAuthorized(m, false),
                  icon: const Icon(Icons.remove_moderator_outlined),
                  label: const Text('Unauthorize'),
                ),
              if (s.canWrite)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: c.error),
                  onPressed: () => _delete(m),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Remove'),
                ),
            ]),
          ]),
        ),
      ),
      if (!authorized && (m['agentToken'] as String?)?.isNotEmpty == true)
        SectionCard(title: 'Agent token', children: [
          Text('Before authorizing, ensure this agent token is the same as the one in the agent’s logs or in '
              '/var/lib/stork-agent/tokens/agent-token.txt.', style: t.textTheme.bodySmall),
          const SizedBox(height: 8),
          CodeBlock('${m['agentToken']}'),
        ]),
      SectionCard(title: 'System information', children: [
        KV('Address', '${m['address']}:${m['agentPort']}', mono: true),
        KV('Hostname', m['hostname'] as String?),
        KV('Agent version', m['agentVersion'] as String?,
            child: authorized
                ? VersionStatus(name: 'stork', version: m['agentVersion'] as String?, chip: true)
                : Text('${m['agentVersion'] ?? '–'}')),
        KV('CPUs', m['cpus'] == null ? null : '${m['cpus']}'),
        KV('CPU load', m['cpusLoad'] as String?),
        KV('Memory', '${m['memory'] ?? '?'} GiB'),
        KV('Used memory', m['usedMemory'] == null ? null : '${m['usedMemory']} %',
            child: m['usedMemory'] == null ? null : UtilizationBar(m['usedMemory'] as num)),
        KV('Uptime', '${m['uptime'] ?? '?'} days'),
        KV('OS', m['os'] as String?),
        KV('Platform family', m['platformFamily'] as String?),
        KV('Platform', '${m['platform'] ?? ''} ${m['platformVersion'] ?? ''}'.trim()),
        KV('Kernel', '${m['kernelVersion'] ?? ''} ${m['kernelArch'] ?? ''}'.trim()),
        KV('Virtualization', [virtRole, if (m['virtualizationSystem'] != null && m['virtualizationSystem'] != '') m['virtualizationSystem']]
            .whereType<String>()
            .where((e) => e.isNotEmpty)
            .join(' · ')),
        KV('Host ID', m['hostID'] as String?, mono: true),
        KV('Last visited', Fmt.parseDate(m['lastVisitedAt']) == null ? 'never' : '${Fmt.dateTime(m['lastVisitedAt'])} (${Fmt.relative(m['lastVisitedAt'])})'),
      ]),
      SectionCard(title: 'Daemons', padding: false, children: [
        if (daemons.isEmpty) const ListTile(dense: true, title: Text('No daemons detected')),
        for (final d in daemons)
          ListTile(
            leading: DaemonStatusIcon(d),
            title: Text('${d['label'] ?? Fmt.daemonName(d['name'])}'),
            subtitle: Row(children: [
              Text('${Fmt.daemonName(d['name'])} · '),
              Flexible(child: VersionStatus(name: d['name'] as String?, version: d['version'] as String?, style: t.textTheme.bodySmall)),
              if (d['uptime'] != null) Text(' · up ${Fmt.duration(d['uptime'] as num?)}'),
            ]),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push(DaemonDetailScreen(id: storkInt(d['id']))),
          ),
      ]),
      EventsPreview(key: ValueKey('ev$_gen'), machineId: widget.id),
      const SizedBox(height: 24),
    ];
  }
}

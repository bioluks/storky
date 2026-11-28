import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show InlineAsync, storkItems, storkInt;

/// Loads `GET /daemons/{id}/config-reports`; null when no review exists
/// (204) or a review is still in progress (202).
Future<Json?> _fetchReports(StorkApi api, int daemonId, {required bool issuesOnly}) async {
  final r = await api.get('/daemons/$daemonId/config-reports', {'start': 0, 'limit': 1000, 'issuesOnly': issuesOnly});
  return r is Json ? r : null;
}

/// Runs a review and polls for the new reports (like the web UI: up to 5
/// retries with a growing delay). Returns the reports or null.
Future<Json?> _runReview(StorkApi api, int daemonId, {required bool issuesOnly, String? previousCreatedAt}) async {
  await api.put('/daemons/$daemonId/config-review');
  for (var i = 0; i <= 5; i++) {
    await Future<void>.delayed(Duration(seconds: i + 1));
    final r = await _fetchReports(api, daemonId, issuesOnly: issuesOnly);
    final created = (r?['review'] as Json?)?['createdAt'];
    if (r != null && (previousCreatedAt == null || created != previousCreatedAt)) return r;
  }
  throw ApiException(0, 'Config review is in progress for this daemon. Try refreshing the reports later.');
}

String _summaryText(Json r) {
  final issues = storkInt(r['totalIssues']);
  final reports = storkInt(r['totalReports']);
  return '$issues issue${issues == 1 ? '' : 's'} found in $reports report${reports == 1 ? '' : 's'}';
}

/// Configuration review reports of a daemon (mirrors `config-review-panel`).
class ConfigReportsScreen extends StatefulWidget {
  const ConfigReportsScreen({super.key, required this.daemonId});
  final int daemonId;

  @override
  State<ConfigReportsScreen> createState() => _ConfigReportsScreenState();
}

class _ConfigReportsScreenState extends State<ConfigReportsScreen> {
  final _view = GlobalKey<AsyncViewState<Json?>>();
  bool _issuesOnly = true;
  Json? _last;

  Future<void> _run() async {
    final api = context.api;
    final prev = (_last?['review'] as Json?)?['createdAt'] as String?;
    final r = await runBusy(context, () => _runReview(api, widget.daemonId, issuesOnly: _issuesOnly, previousCreatedAt: prev),
        success: 'Review completed');
    if (r != null) await _view.currentState?.reload();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    return Scaffold(
      appBar: AppBar(title: const Text('Config review'), actions: [
        IconButton(
          tooltip: 'Checkers',
          icon: const Icon(Icons.tune),
          onPressed: () => context.push(ConfigCheckersScreen(daemonId: widget.daemonId)),
        ),
        IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => _view.currentState?.reload()),
        if (isDesktop(context) && s.canWrite)
          DesktopToolbarAction(onPressed: _run, icon: Icons.playlist_add_check, label: 'Run review'),
      ]),
      floatingActionButton: s.canWrite && !isDesktop(context)
          ? FloatingActionButton.extended(onPressed: _run, icon: const Icon(Icons.playlist_add_check), label: const Text('Run review'))
          : null,
      body: AsyncView<Json?>(
        key: _view,
        loader: () async => _last = await _fetchReports(context.api, widget.daemonId, issuesOnly: _issuesOnly),
        builder: (context, r, reload) {
          final t = Theme.of(context);
          final items = storkItems(r?['items']);
          final shown = _issuesOnly ? items.where((i) => (i['content'] as String?)?.isNotEmpty == true).toList() : items;
          final review = r?['review'] as Json?;
          return RefreshIndicator(
            onRefresh: reload,
            child: ContentWidth(
              child: ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 96), children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      if (r != null && review != null) ...[
                        Text(_summaryText(r), style: t.textTheme.titleSmall),
                        Text('Reviewed ${Fmt.dateTime(review['createdAt'])} (${Fmt.relative(review['createdAt'])})',
                            style: t.textTheme.bodySmall),
                      ] else
                        Text(
                          r == null
                              ? 'Configuration review was not performed for this daemon, or it is in progress.'
                              : 'No review data.',
                          style: t.textTheme.bodyMedium,
                        ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FilterChip(
                          label: const Text('Issues only'),
                          avatar: Icon(_issuesOnly ? Icons.filter_alt : Icons.filter_alt_off, size: 18),
                          showCheckmark: false,
                          selected: _issuesOnly,
                          onSelected: (v) {
                            setState(() => _issuesOnly = v);
                            reload();
                          },
                        ),
                      ),
                    ]),
                  ),
                ),
                if (shown.isEmpty)
                  SizedBox(
                    height: 200,
                    child: EmptyView(
                      icon: Icons.fact_check_outlined,
                      text: r == null
                          ? 'Configuration review was not performed for this daemon.'
                          : 'No configuration issues were found for this daemon.',
                    ),
                  ),
                for (final rep in shown) ConfigReportTile(report: rep),
              ]),
            ),
          );
        },
      ),
    );
  }
}

class ConfigReportTile extends StatelessWidget {
  const ConfigReportTile({super.key, required this.report});
  final Json report;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = StatusColors.of(context);
    final content = report['content'] as String?;
    final issue = content != null && content.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(issue ? Icons.edit_note : Icons.done_all, size: 20, color: issue ? c.warn : c.ok),
            const SizedBox(width: 8),
            Flexible(child: StatusChip('${report['checker'] ?? ''}', color: issue ? t.colorScheme.primary : c.ok)),
          ]),
          const SizedBox(height: 8),
          SelectableText(issue ? Fmt.eventText(content) : 'No issues found.',
              style: t.textTheme.bodyMedium?.copyWith(fontStyle: issue ? null : FontStyle.italic)),
        ]),
      ),
    );
  }
}

/// Compact review section for the daemon detail screen.
class ConfigReviewSummary extends StatelessWidget {
  const ConfigReviewSummary({super.key, required this.daemonId});
  final int daemonId;

  @override
  Widget build(BuildContext context) => SectionCard(
        title: 'Configuration review',
        padding: false,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            tooltip: 'Checkers',
            icon: const Icon(Icons.tune, size: 20),
            onPressed: () => context.push(ConfigCheckersScreen(daemonId: daemonId)),
          ),
          TextButton(onPressed: () => context.push(ConfigReportsScreen(daemonId: daemonId)), child: const Text('All reports')),
        ]),
        children: [
          InlineAsync<Json?>(
            loader: () => _fetchReports(context.api, daemonId, issuesOnly: true),
            builder: (context, r) {
              final issues = storkItems(r?['items']).where((i) => (i['content'] as String?)?.isNotEmpty == true).toList();
              final review = r?['review'] as Json?;
              final c = StatusColors.of(context);
              return Column(children: [
                ListTile(
                  dense: true,
                  leading: Icon(
                    r == null ? Icons.help_outline : (issues.isEmpty ? Icons.check_circle : Icons.warning_amber_rounded),
                    color: r == null ? c.muted : (issues.isEmpty ? c.ok : c.warn),
                  ),
                  title: Text(r == null ? 'Configuration review was not performed for this daemon.' : _summaryText(r)),
                  subtitle: review == null ? null : Text('Reviewed ${Fmt.relative(review['createdAt'])}'),
                  onTap: () => context.push(ConfigReportsScreen(daemonId: daemonId)),
                ),
                for (final rep in issues.take(3))
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.edit_note, size: 20),
                    title: Text('${rep['checker']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(Fmt.eventText(rep['content'] as String?)),
                    onTap: () => context.push(ConfigReportsScreen(daemonId: daemonId)),
                  ),
              ]);
            },
          ),
        ],
      );
}

String checkerDescription(String name) => switch (name) {
      'lease_cmds_presence' => 'This checker verifies whether the lease_cmds hook library is loaded.',
      'host_cmds_presence' => 'This checker verifies whether the host_cmds hook library is loaded when host backend is in use.',
      'dispensable_shared_network' =>
        'This checker verifies whether a shared network can be removed because it is empty or contains only one subnet.',
      'dispensable_subnet' => 'This checker verifies whether a subnet can be removed because it includes no pools and no '
          'reservations. The check is skipped when the host_cmds hook library is loaded because host reservations may be '
          'present in the database.',
      'out_of_pool_reservation' => 'This checker suggests the use of out-of-pool host reservation mode when there are subnets '
          'with all host reservations outside of the dynamic pools.',
      'overlapping_subnet' => 'This checker verifies that subnet prefixes do not overlap.',
      'canonical_prefix' => 'This checker verifies that subnet prefixes are in the canonical form.',
      'ha_mt_presence' => 'This checker verifies whether the High-Availability hook is running in multi-threading mode when '
          'Kea is running in this mode.',
      'ha_dedicated_ports' => 'This checker verifies that the multi-threading mode of High Availability is enabled together '
          'with the dedicated HTTP listeners, and that the peers communicate via the HTTP ports exposed by the dedicated '
          'listeners rather than via the Kea Control Agent.',
      'address_pools_exhausted_by_reservations' =>
        'This checker verifies that all available addresses in IP pools are not reserved for hosts.',
      'pd_pools_exhausted_by_reservations' =>
        'This checker verifies that all available delegated prefixes in PD pools are not reserved for hosts.',
      'subnet_cmds_and_cb_mutual_exclusion' => 'This checker detects whether the subnet commands hook is simultaneously used '
          'with a configuration backend database; if so, it suggests replacing subnet commands with the configuration '
          'backend command hook.',
      'agent_credentials_over_https' => 'This checker verifies whether the Stork agent is communicating with the Kea Control '
          'Agent using TLS when HTTP authentication credentials (i.e., Basic Auth) are configured.',
      'ca_control_sockets' => 'This checker verifies that the Kea Control Agent configuration includes the control sockets.',
      'statistics_unavailable_due_to_number_overflow' => 'This checker verifies whether statistics gathering is unavailable '
          'or inaccurate due to a number overflow in the statistics returned by the Kea DHCP daemon.',
      _ => '',
    };

/// Config checker preferences, global (`daemonId == null`) or per daemon.
class ConfigCheckersScreen extends StatefulWidget {
  const ConfigCheckersScreen({super.key, this.daemonId});
  final int? daemonId;

  @override
  State<ConfigCheckersScreen> createState() => _ConfigCheckersScreenState();
}

class _ConfigCheckersScreenState extends State<ConfigCheckersScreen> {
  final _view = GlobalKey<AsyncViewState<List<Json>>>();
  final Map<String, String> _changes = {};

  String get _path => widget.daemonId == null ? '/daemons/global/config-checkers' : '/daemons/${widget.daemonId}/config-checkers';

  Future<void> _submit() async {
    final body = {
      'items': [for (final e in _changes.entries) {'name': e.key, 'state': e.value}],
      'total': _changes.length,
    };
    final api = context.api;
    final r = await runBusy(context, () => api.put(_path, body: body).then((_) => true), success: 'Checker preferences saved');
    if (r == true) {
      setState(_changes.clear);
      await _view.currentState?.reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final canEdit = context.session.canWrite;
    final global = widget.daemonId == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(global ? 'Config checkers' : 'Daemon config checkers'),
        actions: [
          if (_changes.isNotEmpty) TextButton(onPressed: () => setState(_changes.clear), child: const Text('Reset')),
          if (isDesktop(context) && canEdit && _changes.isNotEmpty)
            DesktopToolbarAction(onPressed: _submit, icon: Icons.check, label: 'Submit (${_changes.length})'),
        ],
      ),
      floatingActionButton: canEdit && _changes.isNotEmpty && !isDesktop(context)
          ? FloatingActionButton.extended(
              onPressed: _submit, icon: const Icon(Icons.check), label: Text('Submit (${_changes.length})'))
          : null,
      body: AsyncView<List<Json>>(
        key: _view,
        loader: () async => storkItems((await context.api.getObj(_path))['items']),
        builder: (context, items, reload) => RefreshIndicator(
          onRefresh: reload,
          child: ContentWidth(
            child: items.isEmpty
                ? ListView(children: const [SizedBox(height: 300, child: EmptyView(text: 'There are no checkers enabled.'))])
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                    itemCount: items.length + 1,
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                          child: Text(
                            global
                                ? 'Each checker analyzes the daemon configurations to detect a particular issue. '
                                    'Disable checkers whose reports are not desired in this deployment.'
                                : 'Each checker analyzes the configuration of this daemon. The state may be inherited '
                                    'from the global settings; the actual state is shown in brackets.',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        );
                      }
                      final ch = items[i - 1];
                      final name = '${ch['name']}';
                      return _CheckerCard(
                        checker: ch,
                        state: _changes[name] ?? '${ch['state'] ?? 'inherit'}',
                        changed: _changes.containsKey(name),
                        allowInherit: !global,
                        onChanged: canEdit
                            ? (v) => setState(() {
                                  if (v == ch['state']) {
                                    _changes.remove(name);
                                  } else {
                                    _changes[name] = v;
                                  }
                                })
                            : null,
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}

class _CheckerCard extends StatelessWidget {
  const _CheckerCard({required this.checker, required this.state, required this.changed, required this.allowInherit, this.onChanged});
  final Json checker;
  final String state;
  final bool changed;
  final bool allowInherit;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = StatusColors.of(context);
    final name = '${checker['name']}';
    final desc = checkerDescription(name);
    final globally = checker['globallyEnabled'] == true;
    final effective = state == 'inherit' ? (globally ? 'enabled' : 'disabled') : state;
    return Card(
      shape: changed
          ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: t.colorScheme.primary, width: 1.5))
          : null,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(effective == 'enabled' ? Icons.check_circle : Icons.cancel, size: 18, color: effective == 'enabled' ? c.ok : c.error),
            const SizedBox(width: 8),
            Expanded(child: Text(name, style: monoStyle.copyWith(fontWeight: FontWeight.w700, color: t.colorScheme.onSurface))),
          ]),
          if (desc.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(desc, style: t.textTheme.bodySmall)),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final s in ((checker['selectors'] as List?) ?? const []))
              StatusChip('$s', color: t.colorScheme.primary, icon: Icons.memory),
            for (final tr in ((checker['triggers'] as List?) ?? const []))
              StatusChip('$tr', color: c.muted, icon: Icons.bolt),
          ]),
          const SizedBox(height: 10),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              const ButtonSegment(value: 'enabled', label: Text('Enabled')),
              const ButtonSegment(value: 'disabled', label: Text('Disabled')),
              if (allowInherit)
                ButtonSegment(value: 'inherit', label: Text('Inherit (${globally ? 'on' : 'off'})', overflow: TextOverflow.ellipsis)),
            ],
            selected: {state},
            onSelectionChanged: onChanged == null ? null : (v) => onChanged!(v.first),
          ),
        ]),
      ),
    );
  }
}

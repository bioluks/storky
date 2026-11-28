import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show DaemonDetailScreen, daemonStatusText, keaDaemonNames, storkItems, storkInt;
import 'machines_screen.dart' show MachineDetailScreen;

/// Daemons with communication problems, grouped by machine (mirrors
/// `communication-status-tree`).
class CommunicationScreen extends StatelessWidget {
  const CommunicationScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Communication')),
        body: AsyncView<List<Json>>(
          loader: () async => storkItems((await context.api.getObj('/daemons/communication-issues'))['items']),
          builder: (context, daemons, reload) {
            final machines = <int, List<Json>>{};
            for (final d in daemons) {
              machines.putIfAbsent(storkInt(d['machineId']), () => []).add(d);
            }
            return RefreshIndicator(
              onRefresh: reload,
              child: ContentWidth(
                child: ListView(padding: const EdgeInsets.all(12), children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                    child: Text(
                      'Daemons for which the Stork server reports communication problems. Faulty processes are '
                      'marked with a warning icon; tap a node for details.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  if (daemons.isEmpty)
                    const SizedBox(
                      height: 300,
                      child: EmptyView(icon: Icons.check_circle_outline, text: 'No communication issues found.'),
                    ),
                  for (final e in machines.entries) _MachineNode(machineId: e.key, daemons: e.value),
                ]),
              ),
            );
          },
        ),
      );
}

enum _CommState { ok, failing, disabled }

_CommState _state(bool monitored, int errors) =>
    !monitored ? _CommState.disabled : (errors > 0 ? _CommState.failing : _CommState.ok);

class _MachineNode extends StatelessWidget {
  const _MachineNode({required this.machineId, required this.daemons});
  final int machineId;
  final List<Json> daemons;

  @override
  Widget build(BuildContext context) {
    final first = daemons.first;
    final agentErrors = daemons.map((d) => storkInt(d['agentCommErrors'])).fold(0, (a, b) => a > b ? a : b);
    final children = <Widget>[];
    for (final d in daemons) {
      final monitored = d['monitored'] != false;
      final label = '${d['label'] ?? Fmt.daemonName(d['name'])}';
      if (d['name'] == 'named') {
        children
          ..add(_Node(
            depth: 1,
            icon: Icons.link,
            title: 'Control channel of $label',
            state: _state(monitored, storkInt(d['daemonCommErrors'])),
            errors: {'Control channel errors': storkInt(d['daemonCommErrors'])},
            hint: 'The named daemon has two communication channels for control and statistics. If only one of the '
                'channels is failing, the daemon is still operational. If both are failing, it may be an indication '
                'that the daemon is down.',
            onOpen: () => context.push(DaemonDetailScreen(id: storkInt(d['id']))),
          ))
          ..add(_Node(
            depth: 1,
            icon: Icons.link,
            title: 'Statistics channel of $label',
            state: _state(monitored, storkInt(d['statsCommErrors'])),
            errors: {'Statistics channel errors': storkInt(d['statsCommErrors'])},
            hint: daemonStatusText(d),
            onOpen: () => context.push(DaemonDetailScreen(id: storkInt(d['id']))),
          ));
        continue;
      }
      final isKea = keaDaemonNames.contains(d['name']);
      children.add(_Node(
        depth: 1,
        icon: isKea ? Icons.account_tree_outlined : Icons.link,
        title: '${isKea ? 'Kea daemon' : 'Daemon'} on $label',
        state: _state(monitored, storkInt(d['daemonCommErrors']) + storkInt(d['caCommErrors'])),
        errors: {
          'Daemon errors': storkInt(d['daemonCommErrors']),
          'Control Agent errors': storkInt(d['caCommErrors']),
        },
        hint: !monitored
            ? 'This daemon is not monitored.'
            : isKea
                ? 'There are communication issues with the daemon. The Stork agent may be responding, but it is '
                    'unable to forward commands to the Kea daemon.'
                : 'There are communication issues with the daemon. The daemon may be down or failing.',
        details: daemonStatusText(d),
        onOpen: () => context.push(DaemonDetailScreen(id: storkInt(d['id']))),
      ));
    }
    return Card(
      child: Column(children: [
        _Node(
          depth: 0,
          icon: Icons.dns_outlined,
          title: 'Stork Agent on ${first['machineLabel'] ?? 'machine $machineId'}',
          state: _state(true, agentErrors),
          errors: {'Agent errors': agentErrors},
          hint: 'The Stork server reports that there are communication issues with the Stork agent on this machine. '
              'It may be a failure of the Stork agent or the machine may be down. Other daemons on this machine may be '
              'operational, but communication with them may not be possible due to the issues with the Stork agent.',
          onOpen: machineId > 0 ? () => context.push(MachineDetailScreen(id: machineId)) : null,
        ),
        ...children,
      ]),
    );
  }
}

class _Node extends StatelessWidget {
  const _Node({
    required this.depth,
    required this.icon,
    required this.title,
    required this.state,
    required this.errors,
    required this.hint,
    this.details,
    this.onOpen,
  });
  final int depth;
  final IconData icon;
  final String title;
  final _CommState state;
  final Map<String, int> errors;
  final String hint;
  final String? details;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final c = StatusColors.of(context);
    final color = switch (state) { _CommState.ok => c.ok, _CommState.failing => c.error, _CommState.disabled => c.muted };
    final failing = errors.entries.where((e) => e.value > 0).toList();
    return ExpansionTile(
      shape: const Border(),
      tilePadding: EdgeInsets.only(left: 16.0 + depth * 24, right: 12),
      childrenPadding: EdgeInsets.fromLTRB(16.0 + depth * 24 + 40, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      leading: Icon(icon, color: color),
      title: Text(title, style: TextStyle(color: state == _CommState.ok ? null : color, fontWeight: FontWeight.w600)),
      subtitle: Wrap(spacing: 6, runSpacing: 4, children: [
        if (state == _CommState.disabled) StatusChip.muted(context, 'not monitored'),
        if (state == _CommState.ok) StatusChip.ok(context, 'OK'),
        for (final e in failing) StatusChip.warn(context, '${e.key}: ${e.value}'),
      ]),
      children: [
        if (state != _CommState.ok) Text(hint, style: Theme.of(context).textTheme.bodySmall),
        if (details != null && state == _CommState.failing) ...[
          const SizedBox(height: 6),
          Text(details!, style: Theme.of(context).textTheme.bodySmall),
        ],
        if (onOpen != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(onPressed: onOpen, icon: const Icon(Icons.open_in_new, size: 18), label: const Text('Open')),
          ),
      ],
    );
  }
}

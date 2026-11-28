import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show InlineAsync, storkItems, storkInt;

/// Event list (mirrors the web UI events page/panel).
class EventsScreen extends StatefulWidget {
  const EventsScreen({super.key, this.machineId, this.daemonId});
  final int? machineId;
  final int? daemonId;

  @override
  State<EventsScreen> createState() => _EventsScreenState();
}

class _EventsScreenState extends State<EventsScreen> {
  final _list = GlobalKey<PagedListState>();
  int _level = 0;
  String? _daemonName;
  int? _machineId;
  int? _userId;
  List<Json> _machines = const [];
  List<Json> _users = const [];

  @override
  void initState() {
    super.initState();
    _machineId = widget.machineId;
    _loadFilters();
  }

  Future<void> _loadFilters() async {
    final api = context.api;
    final superAdmin = SessionScope.read(context).isSuperAdmin;
    try {
      final m = storkItems((await api.getObj('/machines/directory'))['items']);
      if (mounted) setState(() => _machines = m);
    } catch (_) {}
    if (superAdmin) {
      try {
        final u = storkItems((await api.getObj('/users', {'start': 0, 'limit': 1000}))['items']);
        if (mounted) setState(() => _users = u);
      } catch (_) {}
    }
  }

  void _apply(VoidCallback change) {
    setState(change);
    _list.currentState?.refresh();
  }

  Future<void> _clear() async {
    final ok = await confirm(context,
        title: 'Clear all events', message: 'Delete all events (on all pages)? This cannot be undone.', action: 'Clear');
    if (!ok || !mounted) return;
    final r = await runBusy(context, () => context.api.delete('/events').then((_) => true), success: 'Events cleared');
    if (r == true) _list.currentState?.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    final title = widget.daemonId != null
        ? 'Daemon events'
        : widget.machineId != null
            ? 'Machine events'
            : 'Events';
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: [
        IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () => _list.currentState?.refresh()),
        if (s.isSuperAdmin)
          PopupMenuButton<String>(
            onSelected: (_) => _clear(),
            itemBuilder: (_) => const [PopupMenuItem(value: 'clear', child: Text('Clear all events'))],
          ),
      ]),
      body: ContentWidth(
        child: PagedList(
          key: _list,
          emptyText: 'No events found',
          separated: true,
          header: _filters(context),
          fetch: (start, limit) async => ApiPage.from(await context.api.get('/events', {
            'start': start,
            'limit': limit,
            'level': _level == 0 ? null : _level,
            'machineId': _machineId,
            'daemonId': widget.daemonId,
            'daemonName': _daemonName,
            'userId': _userId,
          })),
          itemBuilder: (context, e) => EventTile(event: e),
        ),
      ),
    );
  }

  Widget _filters(BuildContext context) {
    Widget menu<T>({
      required String label,
      required T? value,
      required List<(T, String)> options,
      required ValueChanged<T?> onChanged,
    }) {
      final current = options.where((o) => o.$1 == value).firstOrNull;
      return PopupMenuButton<Object>(
        tooltip: label,
        onSelected: (v) => onChanged(v == _none ? null : v as T),
        itemBuilder: (_) => [
          CheckedPopupMenuItem<Object>(value: _none, checked: value == null, child: const Text('Any')),
          for (final o in options) CheckedPopupMenuItem<Object>(value: o.$1 as Object, checked: o.$1 == value, child: Text(o.$2)),
        ],
        child: Chip(
          avatar: Icon(value == null ? Icons.filter_list : Icons.filter_alt, size: 18),
          label: Text(current == null ? label : '$label: ${current.$2}'),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('All'), icon: Icon(Icons.info_outline)),
            ButtonSegment(value: 1, label: Text('Warnings'), icon: Icon(Icons.warning_amber_rounded)),
            ButtonSegment(value: 2, label: Text('Errors'), icon: Icon(Icons.error_outline)),
          ],
          selected: {_level},
          showSelectedIcon: false,
          onSelectionChanged: (v) => _apply(() => _level = v.first),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          if (widget.daemonId == null)
            menu<int>(
              label: 'Machine',
              value: _machineId,
              options: [for (final m in _machines) (storkInt(m['id']), '${m['address'] ?? m['id']}')],
              onChanged: (v) => _apply(() => _machineId = v),
            ),
          if (widget.daemonId == null)
            menu<String>(
              label: 'Daemon',
              value: _daemonName,
              options: const [
                ('dhcp4', 'DHCPv4'),
                ('dhcp6', 'DHCPv6'),
                ('d2', 'DDNS'),
                ('ca', 'Control Agent'),
                ('netconf', 'NETCONF'),
                ('named', 'BIND 9'),
                ('pdns', 'PowerDNS'),
              ],
              onChanged: (v) => _apply(() => _daemonName = v),
            ),
          if (_users.isNotEmpty)
            menu<int>(
              label: 'User',
              value: _userId,
              options: [for (final u in _users) (storkInt(u['id']), '${u['login'] ?? u['email'] ?? u['id']}')],
              onChanged: (v) => _apply(() => _userId = v),
            ),
        ]),
      ]),
    );
  }
}

const _none = Object();

/// Level icon/color of a Stork event.
(IconData, Color) eventLevelStyle(BuildContext context, Object? level) {
  final c = StatusColors.of(context);
  return switch (level) {
    1 => (Icons.warning_amber_rounded, c.warn),
    2 => (Icons.error_outline, c.error),
    _ => (Icons.info_outline, Theme.of(context).colorScheme.primary),
  };
}

/// One event row; tap expands the selectable details.
class EventTile extends StatefulWidget {
  const EventTile({super.key, required this.event, this.dense = false});
  final Json event;
  final bool dense;

  @override
  State<EventTile> createState() => _EventTileState();
}

class _EventTileState extends State<EventTile> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final e = widget.event;
    final t = Theme.of(context);
    final (icon, color) = eventLevelStyle(context, e['level']);
    final details = (e['details'] as String?)?.trim() ?? '';
    final text = Fmt.eventText(e['text'] as String?);
    return ListTile(
      dense: widget.dense,
      leading: Tooltip(message: Fmt.eventLevel(e['level'] ?? 0), child: Icon(icon, color: color)),
      title: Text(text, maxLines: _open ? null : 3, overflow: _open ? null : TextOverflow.ellipsis),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Tooltip(message: Fmt.dateTime(e['createdAt']), child: Text(Fmt.relative(e['createdAt']), style: t.textTheme.bodySmall)),
        if (_open) ...[
          const SizedBox(height: 6),
          SelectableText(Fmt.dateTime(e['createdAt']), style: t.textTheme.bodySmall),
          if (details.isNotEmpty) ...[const SizedBox(height: 6), CodeBlock(details)],
        ],
      ]),
      trailing: details.isNotEmpty || text.length > 120 ? Icon(_open ? Icons.expand_less : Icons.expand_more) : null,
      onTap: () => setState(() => _open = !_open),
      onLongPress: () => copyToClipboard(context, details.isEmpty ? text : '$text\n$details'),
    );
  }
}

/// Latest events card for detail screens, with a link to the full list.
class EventsPreview extends StatelessWidget {
  const EventsPreview({super.key, this.machineId, this.daemonId, this.limit = 5});
  final int? machineId;
  final int? daemonId;
  final int limit;

  @override
  Widget build(BuildContext context) => SectionCard(
        title: 'Events',
        padding: false,
        trailing: TextButton(
          onPressed: () => context.push(EventsScreen(machineId: machineId, daemonId: daemonId)),
          child: const Text('All events'),
        ),
        children: [
          InlineAsync<ApiPage>(
            loader: () async => ApiPage.from(await context.api.get('/events', {
              'start': 0,
              'limit': limit,
              'machineId': machineId,
              'daemonId': daemonId,
            })),
            builder: (context, p) => p.items.isEmpty
                ? const ListTile(dense: true, title: Text('No events found'))
                : Column(children: [
                    for (final e in p.items) EventTile(event: e, dense: true),
                    if (p.total > p.items.length)
                      ListTile(
                        dense: true,
                        title: Text('${p.total - p.items.length} more…'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => context.push(EventsScreen(machineId: machineId, daemonId: daemonId)),
                      ),
                  ]),
          ),
        ],
      );
}

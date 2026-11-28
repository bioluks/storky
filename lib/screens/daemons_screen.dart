import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'config_review_screen.dart' show ConfigReviewSummary;
import 'dns_screens.dart' show ZonesScreen;
import 'events_screen.dart' show EventsPreview;
import 'global_config_screen.dart' show DaemonConfigScreen;
import 'log_screen.dart' show LogScreen;
import 'machines_screen.dart' show MachineDetailScreen;

// ---------------------------------------------------------------------------
// Helpers shared by the services / monitoring screens (dashboard, machines,
// daemons, communication, events).
// ---------------------------------------------------------------------------

/// Items of a JSON array (non-map entries dropped).
List<Json> storkItems(Object? v) => ((v as List?) ?? const []).whereType<Json>().toList();

int storkInt(Object? v) => (v as num?)?.toInt() ?? 0;

const keaDaemonNames = {'dhcp4', 'dhcp6', 'd2', 'ca', 'netconf'};

int daemonCommErrorCount(Json d) =>
    storkInt(d['daemonCommErrors']) + storkInt(d['agentCommErrors']) + storkInt(d['caCommErrors']) + storkInt(d['statsCommErrors']);

/// Explanation of the daemon status icon (mirrors the web UI tooltip).
String daemonStatusText(Json d) {
  if (d['monitored'] == false) {
    return 'Monitoring of this daemon has been disabled. It can be enabled on the daemon page.';
  }
  final agent = storkInt(d['agentCommErrors']);
  if (agent > 0) {
    return 'Communication with the Stork Agent on this machine is broken. The last $agent attempt(s) to '
        'communicate with the agent failed. Please make sure that the agent is up on this machine and that '
        'the firewall settings permit communication with the agent.';
  }
  final ca = storkInt(d['caCommErrors']);
  if (ca > 0) {
    return 'Communication with the Kea Control Agent on this machine is broken. The Stork Agent appears to be '
        'working, but the Kea CA is down or returns errors. The last $ca attempt(s) to communicate with the '
        'Kea CA failed.';
  }
  final dmn = storkInt(d['daemonCommErrors']);
  if (dmn > 0) {
    return 'Communication with the daemon on this machine is broken. The Stork Agent and Kea Control Agent '
        'appear to be working, but the daemon behind it is not responding or responds with errors. The last '
        '$dmn attempt(s) to communicate with the daemon failed.';
  }
  final stats = storkInt(d['statsCommErrors']);
  if (stats > 0) {
    return 'Communication with the BIND 9 statistics endpoint is broken. The last $stats attempt(s) to '
        'communicate with the BIND 9 daemon over the statistics channel failed.';
  }
  if (d['active'] == false) return 'The daemon is not active.';
  return 'Communication with the daemon is OK.';
}

/// Status icon of a daemon: not monitored / inactive / comm errors / ok.
class DaemonStatusIcon extends StatelessWidget {
  const DaemonStatusIcon(this.daemon, {super.key, this.size = 22});
  final Json daemon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = StatusColors.of(context);
    final (icon, color) = daemon['monitored'] == false
        ? (Icons.block, c.muted)
        : daemon['active'] != true
            ? (Icons.cancel, c.error)
            : daemonCommErrorCount(daemon) > 0
                ? (Icons.warning_amber_rounded, c.warn)
                : (Icons.check_circle, c.ok);
    return Tooltip(message: daemonStatusText(daemon), child: Icon(icon, color: color, size: size));
  }
}

/// Loads data inline (inside a scrollable) with a small spinner/error row.
class InlineAsync<T> extends StatefulWidget {
  const InlineAsync({super.key, required this.loader, required this.builder, this.autoRefresh, this.placeholderHeight = 64});
  final Future<T> Function() loader;
  final Widget Function(BuildContext context, T data) builder;
  final Duration? autoRefresh;
  final double placeholderHeight;

  @override
  State<InlineAsync<T>> createState() => InlineAsyncState<T>();
}

class InlineAsyncState<T> extends State<InlineAsync<T>> {
  T? _data;
  bool _has = false;
  Object? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    reload();
    if (widget.autoRefresh != null) _timer = Timer.periodic(widget.autoRefresh!, (_) => reload());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> reload() async {
    try {
      final d = await widget.loader();
      if (!mounted) return;
      setState(() {
        _data = d;
        _has = true;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_has) {
      if (_error != null) {
        return ListTile(
          leading: Icon(Icons.error_outline, color: StatusColors.of(context).error),
          title: Text('$_error'),
          trailing: TextButton(onPressed: reload, child: const Text('Retry')),
        );
      }
      return SizedBox(
        height: widget.placeholderHeight,
        child: const Center(child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5))),
      );
    }
    return widget.builder(context, _data as T);
  }
}

// ---- Software version assessment (mirrors the web UI version-status) ----

enum VersionSeverity { error, warn, info, secondary, success }

class VersionFeedback {
  const VersionFeedback(this.severity, this.messages, [this.update]);
  final VersionSeverity severity;
  final List<String> messages;
  final String? update;
}

class _Ver implements Comparable<_Ver> {
  const _Ver(this.major, this.minor, this.patch);
  final int major;
  final int minor;
  final int patch;

  static _Ver? parse(Object? s) {
    final m = RegExp(r'(\d+)(?:\.(\d+))?(?:\.(\d+))?').firstMatch('${s ?? ''}');
    if (m == null) return null;
    return _Ver(int.parse(m[1]!), int.tryParse(m[2] ?? '') ?? 0, int.tryParse(m[3] ?? '') ?? 0);
  }

  @override
  int compareTo(_Ver o) => major != o.major ? major - o.major : (minor != o.minor ? minor - o.minor : patch - o.patch);

  /// Range like "3.0.x".
  bool inRange(Object? range) {
    final r = '${range ?? ''}'.split('.');
    return r.length >= 2 && int.tryParse(r[0]) == major && int.tryParse(r[1]) == minor;
  }

  @override
  String toString() => '$major.$minor.$patch';
}

String? versionAppType(String? daemonName) => switch (daemonName) {
      'dhcp4' || 'dhcp6' || 'd2' || 'ca' || 'netconf' => 'kea',
      'named' => 'bind9',
      'stork' => 'stork',
      _ => null,
    };

/// Compares [version] of [daemonName] ('stork' for the agent) with the
/// `/software-versions` metadata, like the Stork web UI.
VersionFeedback versionFeedback(String? version, String? daemonName, Json data, {String? serverVersion}) {
  const unknown = VersionFeedback(VersionSeverity.secondary, ["Couldn't assess the software version."]);
  final app = versionAppType(daemonName);
  final v = _Ver.parse(version);
  if (app == null || v == null) return unknown;
  final appName = switch (app) { 'bind9' => 'BIND9', 'kea' => 'Kea', _ => 'Stork agent' };
  bool isDev(_Ver x) => (app == 'stork' && x.compareTo(const _Ver(2, 0, 0)) < 0) || x.minor.isOdd;
  final dev = isDev(v);
  final appData = (data[app] as Json?) ?? const {};
  final date = data['date'] ?? 'unknown';

  VersionFeedback stork(VersionFeedback f) {
    final sv = _Ver.parse(serverVersion);
    if (app == 'stork' && sv != null && sv.compareTo(v) != 0) {
      return VersionFeedback(
        f.severity.index < VersionSeverity.warn.index ? f.severity : VersionSeverity.warn,
        [...f.messages, 'Stork server $sv and Stork agent $v versions do not match! Please install matching versions!'],
        f.update,
      );
    }
    return f;
  }

  var isSecure = false;
  final secureDev = <_Ver>[];
  for (final s in storkItems(appData['latestSecure'])) {
    final sv = _Ver.parse(s['version']);
    if (sv == null) continue;
    if (isDev(sv)) secureDev.add(sv);
    if (v.inRange(s['range'])) {
      if (v.compareTo(sv) < 0) {
        return stork(VersionFeedback(VersionSeverity.error,
            ['Security update $sv was released for $appName. Please update as soon as possible!'], '$sv'));
      }
      isSecure = true;
      break;
    }
  }
  if (!isSecure && dev && secureDev.isNotEmpty) {
    secureDev.sort();
    if (v.compareTo(secureDev.first) < 0) {
      return stork(VersionFeedback(VersionSeverity.error,
          ['Security update ${secureDev.first} was released for $appName. Please update as soon as possible!'], '${secureDev.first}'));
    }
  }

  final stable = storkItems(appData['currentStable']);
  final sorted = ((appData['sortedStableVersions'] as List?) ?? const []).map(_Ver.parse).whereType<_Ver>().toList();
  final sortedText = sorted.join(', ');
  if (!dev) {
    if (appData['currentStable'] == null) {
      return stork(VersionFeedback(VersionSeverity.secondary, ['As of $date, the $appName $v stable version is not known yet.']));
    }
    for (final s in stable) {
      final sv = _Ver.parse(s['version']);
      if (sv == null || !v.inRange(s['range'])) continue;
      final c = v.compareTo(sv);
      if (c < 0) {
        return stork(VersionFeedback(VersionSeverity.info,
            ['Stable $appName version update ($sv) is available (known as of $date).'], '$sv'));
      }
      if (c > 0) {
        return stork(VersionFeedback(VersionSeverity.secondary,
            ['Current stable $appName version (known as of $date) is $sv. You are using more recent version $v.']));
      }
      return stork(VersionFeedback(VersionSeverity.success, ['$v is current $appName stable version (known as of $date).']));
    }
    if (sorted.isNotEmpty) {
      if (v.compareTo(sorted.first) < 0) {
        return stork(VersionFeedback(VersionSeverity.warn,
            ['$appName version $v is older than current stable version/s $sortedText.'], '${sorted.first}'));
      }
      return stork(VersionFeedback(VersionSeverity.secondary,
          ['$appName version $v is more recent than current stable version/s $sortedText (known as of $date).']));
    }
    return stork(unknown);
  }

  final latestDev = _Ver.parse((appData['latestDev'] as Json?)?['version']);
  if (latestDev != null) {
    final c = v.compareTo(latestDev);
    final f = c < 0
        ? VersionFeedback(VersionSeverity.warn,
            ['Development $appName version update ($latestDev) is available (known as of $date).'], '$latestDev')
        : c > 0
            ? VersionFeedback(VersionSeverity.secondary,
                ['Current development $appName version (known as of $date) is $latestDev. You are using more recent version $v.'])
            : VersionFeedback(VersionSeverity.success, ['$v is current $appName development version (known as of $date).']);
    return stork(VersionFeedback(f.severity, [
      ...f.messages,
      if (stable.isNotEmpty) 'Please be advised that using development version in production is not recommended.',
    ], f.update));
  }
  if (sorted.isNotEmpty) {
    return stork(VersionFeedback(VersionSeverity.secondary,
        ['$appName has current stable version/s $sortedText available (known as of $date).']));
  }
  return stork(unknown);
}

final _swCache = Expando<Future<Json>>();

/// `/software-versions`, fetched once per API instance.
Future<Json> softwareVersions(StorkApi api) => _swCache[api] ??= api.getObj('/software-versions').catchError((Object e) {
      _swCache[api] = null;
      throw e;
    });

Color versionSeverityColor(BuildContext context, VersionSeverity s) {
  final c = StatusColors.of(context);
  return switch (s) {
    VersionSeverity.error => c.error,
    VersionSeverity.warn => c.warn,
    VersionSeverity.info => Theme.of(context).colorScheme.primary,
    VersionSeverity.secondary => c.muted,
    VersionSeverity.success => c.ok,
  };
}

/// Version text with an assessment icon; [chip] adds an "update available"
/// style chip. Tap shows the full assessment.
class VersionStatus extends StatefulWidget {
  const VersionStatus({super.key, required this.name, required this.version, this.chip = false, this.style});
  final String? name;
  final String? version;
  final bool chip;
  final TextStyle? style;

  @override
  State<VersionStatus> createState() => _VersionStatusState();
}

class _VersionStatusState extends State<VersionStatus> {
  VersionFeedback? _fb;

  @override
  void initState() {
    super.initState();
    final v = widget.version;
    if (versionAppType(widget.name) == null || v == null || v.isEmpty) return;
    final session = SessionScope.read(context);
    softwareVersions(session.api).then((data) {
      if (!mounted) return;
      setState(() => _fb = versionFeedback(v, widget.name, data, serverVersion: session.serverVersion));
    }, onError: (_) {});
  }

  void _show() {
    final fb = _fb;
    if (fb == null) return;
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        icon: Icon(_icon(fb.severity), color: versionSeverityColor(c, fb.severity)),
        title: Text('Version ${widget.version}'),
        content: Text(fb.messages.join('\n\n')),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Close'))],
      ),
    );
  }

  static IconData _icon(VersionSeverity s) => switch (s) {
        VersionSeverity.error => Icons.cancel,
        VersionSeverity.warn => Icons.warning_amber_rounded,
        VersionSeverity.success => Icons.check_circle,
        _ => Icons.info_outline,
      };

  @override
  Widget build(BuildContext context) {
    final v = widget.version;
    if (v == null || v.isEmpty) return Text('–', style: widget.style);
    final fb = _fb;
    final color = fb == null ? null : versionSeverityColor(context, fb.severity);
    final text = Row(mainAxisSize: MainAxisSize.min, children: [
      Flexible(child: Text(v, style: widget.style, overflow: TextOverflow.ellipsis)),
      if (fb != null) ...[const SizedBox(width: 4), Icon(_icon(fb.severity), size: 16, color: color)],
    ]);
    Widget child = text;
    if (widget.chip && fb != null) {
      final label = switch (fb.severity) {
        VersionSeverity.error => 'Security update ${fb.update ?? ''}'.trim(),
        VersionSeverity.success => 'Up to date',
        _ when fb.update != null => 'Update ${fb.update} available',
        _ => null,
      };
      child = Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        text,
        if (label != null) StatusChip(label, color: color!, icon: fb.update != null ? Icons.system_update_alt : null),
      ]);
    }
    return InkWell(onTap: fb == null ? null : _show, child: child);
  }
}

// ---- Kea HA status ----

class HaPair {
  HaPair(this.name, this.daemon, this.servers);

  /// Relationship name (may be empty for single-relationship configs).
  final String? name;
  final String? daemon;

  /// [primary, secondary/standby/backup].
  final List<Json> servers;
}

/// Parses `GET /daemons/{id}/services/status`.
List<HaPair> haPairs(dynamic resp) {
  final out = <HaPair>[];
  for (final item in storkItems((resp as Json?)?['items'])) {
    final status = item['status'] as Json?;
    final ha = status?['haServers'] as Json?;
    if (ha == null) continue;
    final servers = [ha['primaryServer'], ha['secondaryServer']].whereType<Json>().toList();
    if (servers.isEmpty) continue;
    out.add(HaPair(ha['relationship'] as String?, status?['daemon'] as String?, servers));
  }
  return out;
}

enum HaHealth { ok, pending, warn, error }

const _haOkStates = {'load-balancing', 'hot-standby', 'passive-backup', 'backup'};

HaHealth haServerHealth(Json s) {
  final state = s['state'] as String?;
  if (s['inTouch'] == false || storkInt(s['commInterrupted']) > 0) return HaHealth.error;
  if (state == null || state.isEmpty) return HaHealth.pending;
  if (state == 'unavailable' || state == 'terminated') return HaHealth.error;
  return _haOkStates.contains(state) ? HaHealth.ok : HaHealth.warn;
}

HaHealth haPairHealth(HaPair p) =>
    p.servers.map(haServerHealth).fold(HaHealth.ok, (a, b) => a.index >= b.index ? a : b);

Color haHealthColor(BuildContext context, HaHealth h) {
  final c = StatusColors.of(context);
  return switch (h) { HaHealth.ok => c.ok, HaHealth.pending => c.muted, HaHealth.warn => c.warn, HaHealth.error => c.error };
}

IconData haHealthIcon(HaHealth h) => switch (h) {
      HaHealth.ok => Icons.check_circle,
      HaHealth.pending => Icons.hourglass_empty,
      HaHealth.warn => Icons.warning_amber_rounded,
      HaHealth.error => Icons.error,
    };

String haAge(Object? age) {
  final a = (age as num?)?.toInt();
  if (a != null && a < 0) return 'n/a';
  if (a == null || a == 0) return 'just now';
  if (a < 60) return '$a seconds ago';
  return '${(a / 60).round()} minutes ago';
}

String haScopes(Json s) {
  final scopes = ((s['scopes'] as List?) ?? const []).join(', ');
  if (scopes.isEmpty && s['state'] == 'hot-standby' && s['role'] == 'standby') return 'none (standby server)';
  return scopes.isEmpty ? 'none' : scopes;
}

/// Pair chip: green "Synced · `state`" when both healthy.
Widget haPairChip(BuildContext context, HaPair p) {
  final h = haPairHealth(p);
  final state = p.servers.map((s) => s['state'] as String?).firstWhere((s) => s != null && s.isNotEmpty, orElse: () => null);
  final label = switch (h) {
    HaHealth.ok => 'Synced · ${state ?? 'ok'}',
    HaHealth.pending => 'Fetching…',
    _ => state ?? 'problem',
  };
  return StatusChip(label, color: haHealthColor(context, h), icon: haHealthIcon(h));
}

/// High Availability section of a Kea DHCP daemon (mirrors `ha-status`).
class HaStatusSection extends StatelessWidget {
  const HaStatusSection({super.key, required this.daemonId, required this.daemonName});
  final int daemonId;
  final String daemonName;

  @override
  Widget build(BuildContext context) => InlineAsync<List<HaPair>>(
        autoRefresh: const Duration(seconds: 15),
        loader: () async => haPairs(await context.api.get('/daemons/$daemonId/services/status')),
        builder: (context, pairs) {
          final mine = pairs.where((p) => p.daemon == daemonName && p.servers.any((s) => storkInt(s['id']) == daemonId)).toList();
          if (mine.isEmpty) return const SizedBox.shrink();
          return SectionCard(
            title: 'High Availability',
            children: [
              for (var i = 0; i < mine.length; i++) ...[
                if (i > 0) const Divider(height: 24),
                _HaRelationshipTable(pair: mine[i], daemonId: daemonId, index: i),
              ],
            ],
          );
        },
      );
}

class _HaRelationshipTable extends StatelessWidget {
  const _HaRelationshipTable({required this.pair, required this.daemonId, required this.index});
  final HaPair pair;
  final int daemonId;
  final int index;

  static String _heartbeat(Json s) {
    final ci = (s['commInterrupted'] as num?)?.toInt() ?? 0;
    return ci < 0 ? 'unknown' : (ci > 0 ? 'failed' : 'ok');
  }

  static String _control(Json s) => s['inTouch'] == null ? 'unknown' : (s['inTouch'] == true ? 'online' : 'offline');

  static String _unacked(Json s) {
    if (storkInt(s['commInterrupted']) <= 0) return 'n/a';
    final unacked = storkInt(s['unackedClients']);
    final all = unacked + storkInt(s['unackedClientsLeft']);
    return all > 0 ? '$unacked of ${all + 1}' : 'n/a';
  }

  static String _failoverNumber(Json s, Object? n) {
    if (storkInt(s['unackedClients']) == 0 && storkInt(s['unackedClientsLeft']) == 0) return 'n/a';
    final v = storkInt(n);
    return '${v < 0 ? 0 : v}';
  }

  static int _progress(Json s) {
    final unacked = storkInt(s['unackedClients']);
    final left = storkInt(s['unackedClientsLeft']);
    final all = unacked + (left > 0 ? left : 0);
    if (all == 0) return -1;
    return (100 * unacked) ~/ (all + 1);
  }

  static String _summary(Json s, Json? other) {
    if (_progress(s) >= 0) return 'Server has started the failover procedure.';
    if (((s['scopes'] as List?) ?? const []).isEmpty) return 'Server is responding to no DHCP traffic.';
    if (((other?['scopes'] as List?) ?? const []).isEmpty) return 'Server is responding to all DHCP traffic.';
    return 'Server is responding to DHCP traffic.';
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final local = pair.servers.firstWhere((s) => storkInt(s['id']) == daemonId, orElse: () => pair.servers.first);
    final remote = pair.servers.where((s) => !identical(s, local)).firstOrNull;
    final servers = [local, ?remote];
    final c = StatusColors.of(context);
    HaHealth stateIcon(Json s) {
      final st = s['state'] as String?;
      if (st == null || st.isEmpty) return HaHealth.pending;
      return {'load-balancing', 'hot-standby', 'passive-backup'}.contains(st) ? HaHealth.ok : HaHealth.warn;
    }

    final rows = <(String, List<(String, HaHealth?)>)>[
      if (remote != null)
        ('Heartbeat status', [for (final s in servers) (_heartbeat(s), storkInt(s['commInterrupted']) > 0 ? HaHealth.error : HaHealth.ok)]),
      ('Control status', [for (final s in servers) (_control(s), s['inTouch'] == true ? HaHealth.ok : HaHealth.error)]),
      ('State', [for (final s in servers) ((s['state'] as String?)?.isNotEmpty == true ? s['state'] as String : 'fetching...', stateIcon(s))]),
      ('Scopes', [for (final s in servers) (haScopes(s), null)]),
      ('Status time', [for (final s in servers) (Fmt.dateTime(s['statusTime']), null)]),
      ('Status age', [for (final s in servers) (haAge(s['age']), null)]),
      if (remote != null) ...[
        ('Last in partner-down', [for (final s in servers) (Fmt.parseDate(s['failoverTime']) == null ? 'never' : Fmt.dateTime(s['failoverTime']), null)]),
        ('Unacked clients', [for (final s in servers) (_unacked(s), null)]),
        ('Connecting clients', [for (final s in servers) (_failoverNumber(s, s['connectingClients']), null)]),
        ('Analyzed packets', [for (final s in servers) (_failoverNumber(s, s['analyzedPackets']), null)]),
        ('Failover progress', [for (final s in servers) (_progress(s) >= 0 ? '${_progress(s)} %' : 'n/a', null)]),
        ('Summary', [(_summary(local, remote), null), (_summary(remote, local), null)]),
      ],
    ];
    final label = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    Widget cell(String text, HaHealth? h) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (h != null) ...[Icon(haHealthIcon(h), size: 15, color: haHealthColor(context, h)), const SizedBox(width: 4)],
            Expanded(child: Text(text, style: t.textTheme.bodySmall)),
          ]),
        );
    Widget head(Json s, bool isRemote) {
      final h = haServerHealth(s);
      final id = storkInt(s['id']);
      final title = Text(isRemote ? 'Partner' : 'This server', style: t.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700));
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [Flexible(child: title), const SizedBox(width: 4), Icon(haHealthIcon(h), size: 15, color: haHealthColor(context, h))]),
          Text('${s['role'] ?? ''}', style: t.textTheme.bodySmall),
          if (isRemote)
            InkWell(
              onTap: id > 0 ? () => context.push(DaemonDetailScreen(id: id)) : null,
              child: Text(id > 0 ? '${s['label'] ?? 'daemon $id'}' : 'non-monitored machine',
                  style: t.textTheme.bodySmall?.copyWith(color: id > 0 ? t.colorScheme.primary : c.muted)),
            ),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(pair.name?.isNotEmpty == true ? 'Relationship ${pair.name}' : 'Relationship #${index + 1}',
              style: t.textTheme.titleSmall),
        ),
        haPairChip(context, pair),
      ]),
      const SizedBox(height: 8),
      Table(
        columnWidths: {0: const FlexColumnWidth(1.1), for (var i = 1; i <= servers.length; i++) i: const FlexColumnWidth(1)},
        defaultVerticalAlignment: TableCellVerticalAlignment.top,
        border: TableBorder(horizontalInside: BorderSide(color: t.dividerColor.withValues(alpha: 0.4))),
        children: [
          TableRow(children: [const SizedBox.shrink(), head(local, false), if (remote != null) head(remote, true)]),
          for (final r in rows)
            TableRow(children: [
              Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: Text(r.$1, style: label)),
              for (final v in r.$2) cell(v.$1, v.$2),
            ]),
        ],
      ),
    ]);
  }
}

// ---------------------------------------------------------------------------
// Daemons list
// ---------------------------------------------------------------------------

const _daemonFilterOptions = <(String, String)>[
  ('dhcp4', 'Kea DHCPv4'),
  ('dhcp6', 'Kea DHCPv6'),
  ('d2', 'Kea DDNS'),
  ('ca', 'Kea CA'),
  ('netconf', 'Kea NETCONF'),
  ('named', 'BIND 9'),
  ('pdns', 'PowerDNS'),
];

class DaemonsScreen extends StatefulWidget {
  const DaemonsScreen({super.key});

  @override
  State<DaemonsScreen> createState() => _DaemonsScreenState();
}

class _DaemonsScreenState extends State<DaemonsScreen> {
  final _list = GlobalKey<PagedListState>();
  String _q = '';
  final Set<String> _names = {};
  String _sort = 'name';
  String _dir = 'asc';

  void _apply(VoidCallback change) {
    setState(change);
    _list.currentState?.refresh();
  }

  Future<void> _resync() async {
    final ok = await confirm(context,
        title: 'Resynchronize Kea configs',
        message: 'This clears the Kea configuration hashes held by the Stork server, so that the configurations '
            'of all Kea daemons are fetched and processed again on the next pull. It may take a while.',
        action: 'Resynchronize',
        destructive: false);
    if (!ok || !mounted) return;
    await runBusy(context, () => context.api.delete('/daemons/kea/config-hashes'),
        success: 'Kea configurations will be refetched');
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    final t = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Daemons'), actions: [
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
            for (final o in const [('name', 'Daemon'), ('version', 'Version'), ('machine_hostname', 'Machine hostname'), ('machine_address', 'Machine address')])
              CheckedPopupMenuItem(
                value: o.$1,
                checked: _sort == o.$1,
                child: Text(_sort == o.$1 ? '${o.$2} (${_dir == 'asc' ? '↑' : '↓'})' : o.$2),
              ),
          ],
        ),
        if (s.canWrite)
          PopupMenuButton<String>(
            onSelected: (_) => _resync(),
            itemBuilder: (_) => const [PopupMenuItem(value: 'resync', child: Text('Resynchronize Kea configs'))],
          ),
      ]),
      body: ContentWidth(
        child: Column(children: [
          SearchField(hint: 'Search daemons (name, version, machine)', onChanged: (q) => _apply(() => _q = q)),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final o in _daemonFilterOptions)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(o.$2),
                      selected: _names.contains(o.$1),
                      onSelected: (v) => _apply(() => v ? _names.add(o.$1) : _names.remove(o.$1)),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: PagedList(
              key: _list,
              emptyText: 'No daemons were found.',
              fetch: (start, limit) async => ApiPage.from(await context.api.get('/daemons', {
                'start': start,
                'limit': limit,
                'text': _q.isEmpty ? null : _q,
                'daemons': _names.isEmpty ? null : _names.toList(),
                'sortField': _sort,
                'sortDir': _dir,
              })),
              itemBuilder: (context, d) => ListTile(
                leading: DaemonStatusIcon(d),
                title: Text('${d['label'] ?? Fmt.daemonName(d['name'])}'),
                subtitle: Row(children: [
                  Text('${Fmt.daemonName(d['name'])} · '),
                  Flexible(child: VersionStatus(name: d['name'] as String?, version: d['version'] as String?, style: t.textTheme.bodySmall)),
                  Flexible(child: Text(' · ${d['machineLabel'] ?? ''}', overflow: TextOverflow.ellipsis)),
                ]),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final changed = await context.push<bool>(DaemonDetailScreen(id: storkInt(d['id'])));
                  if (changed == true) _list.currentState?.refresh();
                },
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Daemon detail
// ---------------------------------------------------------------------------

class DaemonDetailScreen extends StatefulWidget {
  const DaemonDetailScreen({super.key, required this.id});
  final int id;

  @override
  State<DaemonDetailScreen> createState() => _DaemonDetailScreenState();
}

class _DaemonDetailScreenState extends State<DaemonDetailScreen> {
  final _view = GlobalKey<AsyncViewState<Json>>();
  int _gen = 0;

  Future<void> _reload() async {
    setState(() => _gen++);
    await _view.currentState?.reload();
  }

  Future<void> _setMonitored(Json d, bool v) async {
    final r = await runBusy(context, () => context.api.put('/daemons/${widget.id}', body: {'monitored': v}).then((_) => true),
        success: v ? 'Monitoring enabled' : 'Monitoring disabled');
    if (r == true) await _reload();
  }

  Future<void> _delete(Json d) async {
    final ok = await confirm(context,
        title: 'Delete daemon',
        message: 'Delete ${d['label'] ?? 'this daemon'}? Stork stops monitoring it and removes its data. '
            'It reappears if the agent still detects it.');
    if (!ok || !mounted) return;
    final r = await runBusy(context, () => context.api.delete('/daemons/${widget.id}').then((_) => true), success: 'Daemon deleted');
    if (r == true && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Daemon'), actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _reload),
        ]),
        body: AsyncView<Json>(
          key: _view,
          loader: () => context.api.getObj('/daemons/${widget.id}'),
          builder: (context, d, reload) => RefreshIndicator(
            onRefresh: _reload,
            child: ContentWidth(
              max: 1000,
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: _sections(context, d),
              ),
            ),
          ),
        ),
      );

  List<Widget> _sections(BuildContext context, Json d) {
    final s = context.session;
    final t = Theme.of(context);
    final c = StatusColors.of(context);
    final name = d['name'] as String?;
    final isKea = keaDaemonNames.contains(name);
    final isDhcp = name == 'dhcp4' || name == 'dhcp6';
    final machineId = storkInt(d['machineId']);
    final erred = d['active'] == true &&
        storkInt(d['agentCommErrors']) + storkInt(d['caCommErrors']) + storkInt(d['daemonCommErrors']) > 0;

    Widget msg(String text, Color color, IconData icon) => Card(
          color: color.withValues(alpha: 0.1),
          child: ListTile(leading: Icon(icon, color: color), title: Text(text, style: t.textTheme.bodyMedium)),
        );

    return [
      Card(
        child: ListTile(
          leading: DaemonStatusIcon(d, size: 30),
          title: Text('${d['label'] ?? Fmt.daemonName(name)}', style: t.textTheme.titleMedium),
          subtitle: Text('${Fmt.daemonName(name)} on machine ${d['machineLabel'] ?? machineId}'),
          trailing: const Icon(Icons.chevron_right),
          onTap: machineId > 0 ? () => context.push(MachineDetailScreen(id: machineId)) : null,
        ),
      ),
      if (erred) msg(daemonStatusText(d), c.error, Icons.error),
      if (d['active'] != true)
        if (d['monitored'] != false)
          msg('There is a communication issue with the daemon.', c.error, Icons.error)
        else
          msg('This daemon is currently not monitored by Stork. The daemon was manually disabled.', c.warn, Icons.warning_amber_rounded),
      Card(
        child: Column(children: [
          if (d['monitored'] != null)
            SwitchListTile(
              title: const Text('Monitoring'),
              subtitle: const Text('Stork pulls state, statistics and configuration'),
              value: d['monitored'] == true,
              onChanged: s.canWrite ? (v) => _setMonitored(d, v) : null,
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              if (isKea)
                OutlinedButton.icon(
                  icon: const Icon(Icons.description_outlined),
                  label: const Text('Raw configuration'),
                  onPressed: () => context.push(DaemonConfigScreen(daemonId: widget.id)),
                ),
              if (name == 'named') ...[
                OutlinedButton.icon(
                  icon: const Icon(Icons.description_outlined),
                  label: const Text('BIND 9 config'),
                  onPressed: () => context.push(_Bind9ConfigScreen(daemonId: widget.id, fileType: 'config')),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.key),
                  label: const Text('RNDC key config'),
                  onPressed: () => context.push(_Bind9ConfigScreen(daemonId: widget.id, fileType: 'rndc-key')),
                ),
              ],
              if (name == 'named' || name == 'pdns')
                OutlinedButton.icon(
                  icon: const Icon(Icons.language),
                  label: const Text('Zones'),
                  onPressed: () => context.push(const ZonesScreen()),
                ),
              if (s.canWrite)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: c.error),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Delete'),
                  onPressed: () => _delete(d),
                ),
            ]),
          ),
        ]),
      ),
      SectionCard(title: 'Overview', children: [
        KV('Version', d['version'] as String?,
            child: VersionStatus(name: name, version: d['version'] as String?, chip: true)),
        if ((d['extendedVersion'] as String?)?.isNotEmpty == true) KV('Version ext', d['extendedVersion'] as String?),
        KV('Uptime', Fmt.duration(d['uptime'] as num?)),
        KV('Last reloaded', Fmt.parseDate(d['reloadedAt']) == null ? 'never' : Fmt.dateTime(d['reloadedAt'])),
        if (d['pid'] != null) KV('PID', '${d['pid']}'),
        if (isKea && ((d['hooks'] as List?) ?? const []).any((h) => '$h'.contains('libdhcp_cb_cmds')))
          KV('Server tag', (d['serverTag'] as String?)?.isNotEmpty == true ? d['serverTag'] as String : '(empty: all)'),
        if (name == 'named') ...[
          KV('Zone configs', '${d['zoneCount'] ?? 0}'),
          KV('Automatic zones', '${d['autoZoneCount'] ?? 0}'),
        ],
        if (name == 'pdns') ...[
          for (final k in const ['url', 'configUrl', 'zonesUrl', 'autoprimariesUrl'])
            if ((d[k] as String?)?.isNotEmpty == true) KV(k, d[k] as String?, mono: true),
        ],
        if (daemonCommErrorCount(d) > 0) ...[
          if (storkInt(d['agentCommErrors']) > 0) KV('Agent comm errors', '${d['agentCommErrors']}'),
          if (storkInt(d['caCommErrors']) > 0) KV('CA comm errors', '${d['caCommErrors']}'),
          if (storkInt(d['daemonCommErrors']) > 0) KV('Daemon comm errors', '${d['daemonCommErrors']}'),
          if (storkInt(d['statsCommErrors']) > 0) KV('Stats comm errors', '${d['statsCommErrors']}'),
        ],
      ]),
      if (name == 'named') ..._bind9Views(context, d),
      if (isKea)
        SectionCard(
          title: 'Hooks',
          padding: false,
          children: [
            if (((d['hooks'] as List?) ?? const []).isEmpty)
              const ListTile(dense: true, title: Text('No hooks')),
            for (final h in ((d['hooks'] as List?) ?? const []).map((e) => '$e'))
              ListTile(
                dense: true,
                leading: const Icon(Icons.extension_outlined, size: 20),
                title: Text(h.split('/').last, style: monoStyle),
                subtitle: h.contains('/') ? Text(h, style: monoStyle.copyWith(fontSize: 11)) : null,
                onTap: () => copyToClipboard(context, h),
              ),
          ],
        ),
      SectionCard(
        title: 'Access points',
        padding: false,
        children: [
          if (storkItems(d['accessPoints']).isEmpty) const ListTile(dense: true, title: Text('No access points')),
          for (final ap in storkItems(d['accessPoints'])) _AccessPointTile(daemonId: widget.id, ap: ap, showKey: s.isSuperAdmin),
        ],
      ),
      if (isKea && (storkItems(d['files']).isNotEmpty || storkItems(d['backends']).isNotEmpty))
        SectionCard(title: 'Data storage', padding: false, children: [
          for (final f in storkItems(d['files']))
            ListTile(
              dense: true,
              leading: const Icon(Icons.insert_drive_file_outlined, size: 20),
              title: Text('${f['filetype'] ?? 'File'}'),
              subtitle: Text(_fileName(f), style: monoStyle),
            ),
          for (final b in storkItems(d['backends']))
            ListTile(
              dense: true,
              leading: const Icon(Icons.storage, size: 20),
              title: Text('${_dbName(b['backendType'])} (${_dbConn(b)})'),
              subtitle: Text(((b['dataTypes'] as List?) ?? const []).join(', ')),
            ),
        ]),
      if (isKea)
        SectionCard(title: 'Loggers', padding: false, children: [
          if (storkItems(d['logTargets']).isEmpty) const ListTile(dense: true, title: Text('No loggers found')),
          for (final l in storkItems(d['logTargets'])) _logTile(context, d, l),
        ]),
      if (isKea) ConfigReviewSummary(key: ValueKey('review$_gen'), daemonId: widget.id),
      if (isDhcp) HaStatusSection(key: ValueKey('ha$_gen'), daemonId: widget.id, daemonName: name!),
      EventsPreview(key: ValueKey('ev$_gen'), daemonId: widget.id),
      const SizedBox(height: 24),
    ];
  }

  Widget _logTile(BuildContext context, Json d, Json l) {
    final output = '${l['output'] ?? ''}';
    final viewable = output != 'stdout' && output != 'stderr' && !output.startsWith('syslog');
    return ListTile(
      dense: true,
      leading: const Icon(Icons.article_outlined, size: 20),
      title: Text('${l['name'] ?? ''}'),
      subtitle: Text(output, style: monoStyle.copyWith(fontSize: 12)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        StatusChip.muted(context, '${l['severity'] ?? ''}'),
        if (viewable) const Icon(Icons.chevron_right),
      ]),
      onTap: viewable
          ? () => context.push(LogScreen(id: storkInt(l['id']), title: '${l['name'] ?? 'Log'} · ${d['label'] ?? ''}'))
          : null,
    );
  }

  List<Widget> _bind9Views(BuildContext context, Json d) {
    final views = storkItems(d['views']);
    if (views.isEmpty) return const [];
    final c = StatusColors.of(context);
    return [
      SectionCard(title: 'View statistics', children: [
        for (final v in views) ...[
          if (views.length > 1) Padding(padding: const EdgeInsets.only(top: 6), child: Text('${v['name']}', style: Theme.of(context).textTheme.titleSmall)),
          KV(
            'Query hit ratio',
            null,
            child: Builder(builder: (context) {
              final ratio = (v['queryHitRatio'] as num?)?.toDouble();
              final pct = ratio == null ? 0 : (100 * ratio).floor();
              final (icon, color) = pct < 60
                  ? (Icons.warning_amber_rounded, c.error)
                  : pct < 80
                      ? (Icons.error_outline, c.warn)
                      : (Icons.check_circle_outline, c.ok);
              return Row(children: [
                Text(ratio == null || ratio == 0 ? '?' : '$pct %'),
                const SizedBox(width: 6),
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 8),
                Flexible(child: Text('hits ${v['queryHits'] ?? 0}, misses ${v['queryMisses'] ?? 0}', style: Theme.of(context).textTheme.bodySmall)),
              ]);
            }),
          ),
        ],
      ]),
    ];
  }

  static String _fileName(Json f) {
    final n = f['filename'] as String?;
    if (n == null || n.isEmpty) {
      return f['persist'] == true ? 'default (persistence enabled)' : 'none (persistence disabled)';
    }
    return n;
  }

  static String _dbName(Object? t) => switch (t) {
        'memfile' => 'Memfile',
        'mysql' => 'MySQL',
        'postgresql' => 'PostgreSQL',
        'cql' => 'Cassandra',
        _ => 'Unknown',
      };

  static String _dbConn(Json b) {
    final sb = StringBuffer();
    if ((b['user'] as String?)?.isNotEmpty == true) sb.write('${b['user']}@');
    sb.write(b['host'] ?? '');
    if (storkInt(b['port']) > 0) sb.write(':${b['port']}');
    sb.write('/${b['database'] ?? ''}');
    if (b['tlsClientCertConfigured'] == true) sb.write(' (client TLS)');
    return sb.toString();
  }
}

class _AccessPointTile extends StatefulWidget {
  const _AccessPointTile({required this.daemonId, required this.ap, required this.showKey});
  final int daemonId;
  final Json ap;
  final bool showKey;

  @override
  State<_AccessPointTile> createState() => _AccessPointTileState();
}

class _AccessPointTileState extends State<_AccessPointTile> {
  String? _key;
  bool _loading = false;

  Future<void> _fetchKey() async {
    setState(() => _loading = true);
    try {
      final k = await context.api.get('/daemons/${widget.daemonId}/access-points/${widget.ap['type']}/key');
      if (mounted) setState(() => _key = '${k ?? ''}');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ap = widget.ap;
    final c = StatusColors.of(context);
    var addr = '${ap['address'] ?? ''}';
    if (addr.contains(':') && !(addr.startsWith('[') && addr.endsWith(']'))) addr = '[$addr]';
    final port = ap['port'];
    final full = port != null && port != 0 ? '$addr:$port' : addr;
    final secure = ap['protocol'] == 'https' || ap['protocol'] == 'rndc';
    final key = _key;
    return ListTile(
      dense: true,
      leading: Tooltip(
        message: secure ? 'secured connection' : 'unsecured connection',
        child: Icon(secure ? Icons.lock : Icons.lock_open, size: 20, color: secure ? c.ok : c.error),
      ),
      title: Text('${ap['type'] ?? ''}'.isEmpty ? 'access point' : '${ap['type']} (${ap['protocol'] ?? ''})'),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(full, style: monoStyle.copyWith(fontSize: 12)),
        if (key != null) SelectableText(key.isEmpty ? 'Key: (no value)' : 'Key: $key', style: monoStyle.copyWith(fontSize: 12)),
      ]),
      onLongPress: () => copyToClipboard(context, full),
      trailing: widget.showKey && key == null
          ? IconButton(
              tooltip: 'Show key',
              icon: _loading
                  ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.visibility_off_outlined),
              onPressed: _loading ? null : _fetchKey,
            )
          : null,
    );
  }
}

/// BIND 9 configuration / RNDC key preview (`GET /daemons/{id}/bind9-config`).
class _Bind9ConfigScreen extends StatefulWidget {
  const _Bind9ConfigScreen({required this.daemonId, required this.fileType});
  final int daemonId;
  final String fileType;

  @override
  State<_Bind9ConfigScreen> createState() => _Bind9ConfigScreenState();
}

class _Bind9ConfigScreenState extends State<_Bind9ConfigScreen> {
  bool _full = false;
  String _text = '';

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(widget.fileType == 'rndc-key' ? 'RNDC key config' : 'BIND 9 config'),
          actions: [
            if (widget.fileType == 'config')
              IconButton(
                tooltip: _full ? 'Collapse views and zones' : 'Show full config (views and zones)',
                icon: Icon(_full ? Icons.unfold_less : Icons.unfold_more),
                onPressed: () => setState(() => _full = !_full),
              ),
            IconButton(tooltip: 'Copy', icon: const Icon(Icons.copy), onPressed: () => copyToClipboard(context, _text)),
          ],
        ),
        body: AsyncView<List<Json>>(
          key: ValueKey(_full),
          loader: () async {
            final j = await context.api.getObj('/daemons/${widget.daemonId}/bind9-config', {
              'filter': _full ? null : ['config'],
              'fileSelector': [widget.fileType],
            });
            final files = storkItems(j['files']);
            _text = files.map((f) => ((f['contents'] as List?) ?? const []).join('\n')).join('\n\n');
            return files;
          },
          builder: (context, files, reload) => RefreshIndicator(
            onRefresh: reload,
            child: ListView(padding: const EdgeInsets.all(12), children: [
              if (files.isEmpty) const EmptyView(text: 'No configuration returned'),
              for (final f in files) ...[
                SectionHeader('${f['sourcePath'] ?? f['fileType'] ?? ''}'),
                CodeBlock(((f['contents'] as List?) ?? const []).join('\n')),
              ],
            ]),
          ),
        ),
      );
}

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/stork_api.dart';
import '../core/background.dart';
import '../core/session.dart';
import '../core/store.dart' show AppPrefs;
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'daemons_screen.dart' show VersionStatus, softwareVersions, storkInt, storkItems;
import 'machines_screen.dart' show MachineDetailScreen;

// ---------------------------------------------------------------------------
// Stork server settings (webui `settings-page`)
// ---------------------------------------------------------------------------

const _intervalSettings = {
  'statePullerInterval': 'State puller interval',
  'bind9StatsPullerInterval': 'BIND 9 statistics puller interval',
  'keaHostsPullerInterval': 'Kea hosts puller interval',
  'keaStatsPullerInterval': 'Kea statistics puller interval',
  'keaStatusPullerInterval': 'Kea status puller interval',
  'keaLeasesPullerInterval': 'Kea leases puller interval',
};

const _grafanaSettings = {
  'grafanaUrl': 'URL to Grafana',
  'grafanaDhcp4DashboardId': 'ID of the DHCPv4 dashboard in Grafana',
  'grafanaDhcp6DashboardId': 'ID of the DHCPv6 dashboard in Grafana',
};

/// Server-wide Stork settings, pullers and software versions.
class StorkSettingsScreen extends StatefulWidget {
  const StorkSettingsScreen({super.key});

  @override
  State<StorkSettingsScreen> createState() => _StorkSettingsScreenState();
}

class _StorkSettingsScreenState extends State<StorkSettingsScreen> {
  final _settingsKey = GlobalKey<_SettingsFormState>();
  int _gen = 0;

  @override
  Widget build(BuildContext context) {
    final api = context.api;
    final canWrite = context.session.canWrite;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Stork settings'),
        actions: [
          if (canWrite)
            IconButton(
              tooltip: 'Save settings',
              onPressed: () => _settingsKey.currentState?.save(),
              icon: const Icon(Icons.save_outlined),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => setState(() => _gen++),
        child: ListView(key: ValueKey(_gen), padding: const EdgeInsets.all(12), children: [
          ContentWidth(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _Loader<Json>(
                loader: () => api.getObj('/settings'),
                builder: (context, s) => _SettingsForm(key: _settingsKey, initial: s, editable: canWrite),
              ),
              const SizedBox(height: 8),
              _Loader<List<Json>>(
                loader: () async => storkItems((await api.getObj('/pullers'))['items']),
                builder: (context, p) => _PullersCard(pullers: p),
              ),
              const SizedBox(height: 8),
              const _VersionsCard(),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Inline loader for a card inside a scroll view.
class _Loader<T> extends StatefulWidget {
  const _Loader({super.key, required this.loader, required this.builder});
  final Future<T> Function() loader;
  final Widget Function(BuildContext context, T data) builder;

  @override
  State<_Loader<T>> createState() => _LoaderState<T>();
}

class _LoaderState<T> extends State<_Loader<T>> {
  late Future<T> _f = widget.loader();

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
        future: _f,
        builder: (context, snap) {
          if (snap.hasError) {
            return Card(
              child: ErrorView(error: snap.error, onRetry: () => setState(() => _f = widget.loader())),
            );
          }
          if (!snap.hasData) {
            return const SizedBox(height: 96, child: Center(child: CircularProgressIndicator()));
          }
          return widget.builder(context, snap.data as T);
        },
      );
}

class _SettingsForm extends StatefulWidget {
  const _SettingsForm({super.key, required this.initial, required this.editable});
  final Json initial;
  final bool editable;

  @override
  State<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<_SettingsForm> {
  final _form = GlobalKey<FormState>();
  late final Json _s = {...widget.initial};
  late final Map<String, TextEditingController> _ctl = {
    for (final k in [..._intervalSettings.keys, 'zoneTransferPruningMaxAge'])
      k: TextEditingController(text: '${_s[k] ?? 0}'),
    for (final k in _grafanaSettings.keys) k: TextEditingController(text: '${_s[k] ?? ''}'),
  };

  @override
  void dispose() {
    for (final c in _ctl.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (!(_form.currentState?.validate() ?? false)) {
      showInfo(context, 'There are issues with the form values.');
      return;
    }
    final body = <String, dynamic>{..._s};
    for (final k in [..._intervalSettings.keys, 'zoneTransferPruningMaxAge']) {
      body[k] = int.parse(_ctl[k]!.text.trim());
    }
    for (final k in _grafanaSettings.keys) {
      body[k] = _ctl[k]!.text.trim();
    }
    final api = context.api;
    final ok = await runBusy(context, () async {
      await api.put('/settings', body: body);
      return true;
    }, success: 'Settings saved.');
    if (ok == true && mounted) setState(() => _s.addAll(body));
  }

  String? _intValidator(String? v, {int min = 0}) {
    final n = int.tryParse((v ?? '').trim());
    if (n == null) return 'It is required.';
    if (n < min) return min == 0 ? 'It must not be negative.' : 'It must be greater than or equal to $min seconds.';
    return null;
  }

  Widget _intField(String key, String label, {int min = 0, String? helper}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextFormField(
          controller: _ctl[key],
          enabled: widget.editable,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            labelText: '$label (seconds)',
            helperText: helper ?? Fmt.duration(int.tryParse(_ctl[key]!.text) ?? 0),
          ),
          onChanged: (_) => setState(() {}),
          validator: (v) => _intValidator(v, min: min),
        ),
      );

  Widget _switch(String key, String title, String subtitle) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: Text(subtitle),
        value: _s[key] == true,
        onChanged: widget.editable ? (v) => setState(() => _s[key] = v) : null,
      );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Form(
      key: _form,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!widget.editable)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('Only admin users can change the settings.',
                style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          ),
        SectionCard(title: 'Security', children: [
          _switch('enableMachineRegistration', 'Enable machine registration',
              'Disable to block registration of new machines; existing machines can still re-register.'),
        ]),
        const SizedBox(height: 8),
        SectionCard(title: 'Automatic software update checking', children: [
          _switch('enableOnlineSoftwareVersions', 'Enable online checking for software updates',
              'Downloads the latest Kea, BIND 9 and Stork release metadata from isc.org. '
                  'When disabled, built-in offline data is used.'),
        ]),
        const SizedBox(height: 8),
        SectionCard(title: 'Intervals', children: [
          Text(
            'Idle time between the end of one pull from the machines and the start of the next.',
            style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
          ),
          for (final e in _intervalSettings.entries) _intField(e.key, e.value),
        ]),
        const SizedBox(height: 8),
        SectionCard(title: 'Zone transfers', children: [
          _switch('enableZoneTransferPruning', 'Enable zone transfer pruning',
              'Periodically removes old zone transfers from the database.'),
          _intField('zoneTransferPruningMaxAge', 'Maximum age of zone transfers to keep', min: 60),
        ]),
        const SizedBox(height: 8),
        SectionCard(title: 'Grafana', children: [
          for (final e in _grafanaSettings.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: TextFormField(
                controller: _ctl[e.key],
                enabled: widget.editable,
                keyboardType: e.key == 'grafanaUrl' ? TextInputType.url : TextInputType.text,
                autocorrect: false,
                decoration: InputDecoration(labelText: e.value),
              ),
            ),
        ]),
        if (widget.editable) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(onPressed: save, icon: const Icon(Icons.save_outlined), label: const Text('Save settings')),
          ),
        ],
      ]),
    );
  }
}

class _PullersCard extends StatelessWidget {
  const _PullersCard({required this.pullers});
  final List<Json> pullers;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SectionCard(
      title: 'Pullers',
      padding: false,
      children: [
        if (pullers.isEmpty) const ListTile(title: Text('No pullers reported by the server.')),
        for (final p in pullers)
          ListTile(
            dense: true,
            leading: const Icon(Icons.sync),
            title: Text('${p['name'] ?? p['id']}'),
            subtitle: Text(
              'Last invoked ${Fmt.relative(p['lastInvokedAt'])} · finished ${Fmt.relative(p['lastFinishedAt'])}',
            ),
            trailing: Text('every ${Fmt.duration(storkInt(p['interval']))}', style: t.textTheme.bodyMedium),
          ),
      ],
    );
  }
}

/// Parses "2.6.0" → [2, 6, 0]; null when not a version.
List<int>? _parseVer(Object? s) {
  final m = RegExp(r'(\d+)(?:\.(\d+))?(?:\.(\d+))?').firstMatch('${s ?? ''}');
  if (m == null) return null;
  return [int.parse(m[1]!), int.tryParse(m[2] ?? '') ?? 0, int.tryParse(m[3] ?? '') ?? 0];
}

int _cmpVer(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return 0;
}

/// Highest current stable version of [app] in `/software-versions` data.
String? _latestStable(Json data, String app) {
  final appData = (data[app] as Json?) ?? const {};
  final list = [
    ...((appData['sortedStableVersions'] as List?) ?? const []).map((e) => '$e'),
    ...storkItems(appData['currentStable']).map((e) => '${e['version']}'),
  ];
  String? best;
  List<int>? bestV;
  for (final s in list) {
    final v = _parseVer(s);
    if (v != null && (bestV == null || _cmpVer(v, bestV) > 0)) {
      best = s;
      bestV = v;
    }
  }
  return best;
}

class _VersionsCard extends StatelessWidget {
  const _VersionsCard();

  @override
  Widget build(BuildContext context) {
    final session = context.session;
    final api = context.api;
    return _Loader<(Json, List<Json>)>(
      loader: () async {
        final r = await Future.wait([
          softwareVersions(api).catchError((Object _) => <String, dynamic>{}),
          api.getObj('/machines/versions'),
        ]);
        return (r[0], storkItems(r[1]['items']));
      },
      builder: (context, d) {
        final (sw, machines) = d;
        final t = Theme.of(context);
        final latestStork = _latestStable(sw, 'stork');
        String stable(String app) {
          final list = storkItems(((sw[app] as Json?) ?? const {})['currentStable']).map((e) => '${e['version']}').toList();
          return list.isEmpty ? '–' : list.join(', ');
        }

        final source = sw['dataSource'] == null
            ? null
            : '${sw['dataSource'] == 'online' ? 'Online' : 'Offline'} data as of ${sw['date'] ?? 'unknown'}';
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SectionCard(title: 'Software versions', children: [
            KV('Stork server', null,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: VersionStatus(name: 'stork', version: session.serverVersion, chip: true),
                )),
            KV('Latest Kea', stable('kea'), mono: true),
            KV('Latest BIND 9', stable('bind9'), mono: true),
            KV('Latest Stork', stable('stork'), mono: true),
            if (source != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(source, style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
              ),
          ]),
          const SizedBox(height: 8),
          SectionCard(
            title: 'Stork agents',
            padding: false,
            children: [
              if (machines.isEmpty) const ListTile(title: Text('No machines.')),
              for (final m in machines) _agentTile(context, m, latestStork),
            ],
          ),
        ]);
      },
    );
  }

  Widget _agentTile(BuildContext context, Json m, String? latest) {
    final v = '${m['agentVersion'] ?? ''}';
    final pv = _parseVer(v);
    final lv = _parseVer(latest);
    final outdated = pv != null && lv != null && _cmpVer(pv, lv) < 0;
    final daemons = storkItems(m['daemons'])
        .map((d) => '${Fmt.daemonName(d['name'])} ${d['version'] ?? ''}'.trim())
        .join(', ');
    return ListTile(
      leading: const Icon(Icons.dns_outlined),
      title: Text('${m['hostname'] ?? m['address'] ?? 'Machine ${m['id']}'}'),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Text('Agent '),
          Flexible(child: VersionStatus(name: 'stork', version: v.isEmpty ? null : v)),
        ]),
        if (daemons.isNotEmpty) Text(daemons, overflow: TextOverflow.ellipsis),
      ]),
      trailing: outdated
          ? StatusChip('Update $latest available', color: StatusColors.of(context).warn, icon: Icons.system_update_alt)
          : null,
      onTap: m['id'] == null ? null : () => context.push(MachineDetailScreen(id: storkInt(m['id']))),
    );
  }
}

// ---------------------------------------------------------------------------
// Device-local app settings
// ---------------------------------------------------------------------------

const _sourceUrl = 'https://github.com/bioluks/storky';
const _lockAfterOptions = {0: 'Immediately', 60: '1 min', 300: '5 min', 900: '15 min'};
const _intervalOptions = [15, 30, 60];
const _thresholdOptions = [80, 90, 95];

/// Theme, app lock, background alerts and about (stored on this device).
class AppSettingsScreen extends StatefulWidget {
  const AppSettingsScreen({super.key});

  @override
  State<AppSettingsScreen> createState() => _AppSettingsScreenState();
}

class _AppSettingsScreenState extends State<AppSettingsScreen> {
  late final Future<PackageInfo> _info = PackageInfo.fromPlatform();

  Future<void> _setAppLock(bool enable) async {
    final session = SessionScope.read(context);
    if (enable) {
      bool ok;
      try {
        ok = await LocalAuthentication().authenticate(localizedReason: 'Enable app lock');
      } catch (e) {
        if (mounted) showError(context, e);
        return;
      }
      if (!ok) return;
    }
    await session.updatePrefs((p) => p.appLock = enable);
  }

  Future<void> _updateAlerts(void Function(AppPrefs p) change) async {
    final session = SessionScope.read(context);
    await session.updatePrefs(change);
    try {
      await Background.configure(session);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (mounted) showInfo(context, 'Could not open $url');
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.session;
    final prefs = session.prefs;
    final t = Theme.of(context);
    final muted = t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: const Text('App settings')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        ContentWidth(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SectionCard(title: 'Appearance', children: [
              Text('Theme', style: t.textTheme.labelLarge),
              const SizedBox(height: 8),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'system', label: Text('System'), icon: Icon(Icons.brightness_auto)),
                  ButtonSegment(value: 'light', label: Text('Light'), icon: Icon(Icons.light_mode_outlined)),
                  ButtonSegment(value: 'dark', label: Text('Dark'), icon: Icon(Icons.dark_mode_outlined)),
                ],
                selected: {prefs.themeMode},
                onSelectionChanged: (s) => session.updatePrefs((p) => p.themeMode = s.first),
              ),
            ]),
            const SizedBox(height: 8),
            SectionCard(title: 'Security', children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('App lock'),
                subtitle: const Text('Require biometrics or the device passcode to open Storky'),
                value: prefs.appLock,
                onChanged: _setAppLock,
              ),
              if (prefs.appLock)
                DropdownButtonFormField<int>(
                  initialValue: _lockAfterOptions.containsKey(prefs.lockAfterSeconds) ? prefs.lockAfterSeconds : 60,
                  decoration: const InputDecoration(labelText: 'Lock after'),
                  items: [
                    for (final e in _lockAfterOptions.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: (v) {
                    if (v != null) session.updatePrefs((p) => p.lockAfterSeconds = v);
                  },
                ),
            ]),
            if (Background.supported) ...[
              const SizedBox(height: 8),
              SectionCard(title: 'Background alerts', children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Background alerts'),
                  subtitle: const Text('Notify about DHCP daemon, HA and pool utilization problems'),
                  value: prefs.alertsEnabled,
                  onChanged: (v) => _updateAlerts((p) => p.alertsEnabled = v),
                ),
                if (prefs.alertsEnabled) ...[
                  const SizedBox(height: 4),
                  DropdownButtonFormField<int>(
                    initialValue: _intervalOptions.contains(prefs.alertIntervalMinutes) ? prefs.alertIntervalMinutes : 15,
                    decoration: const InputDecoration(labelText: 'Check every'),
                    items: [for (final m in _intervalOptions) DropdownMenuItem(value: m, child: Text('$m min'))],
                    onChanged: (v) {
                      if (v != null) _updateAlerts((p) => p.alertIntervalMinutes = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<int>(
                    initialValue: _thresholdOptions.contains(prefs.alertUtilizationThreshold)
                        ? prefs.alertUtilizationThreshold
                        : 90,
                    decoration: const InputDecoration(labelText: 'Utilization threshold'),
                    items: [for (final p in _thresholdOptions) DropdownMenuItem(value: p, child: Text('$p %'))],
                    onChanged: (v) {
                      if (v != null) _updateAlerts((p) => p.alertUtilizationThreshold = v);
                    },
                  ),
                ],
                if (Platform.isIOS)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'On iOS, the system decides when background checks run; they may be delayed or skipped.',
                      style: muted,
                    ),
                  ),
              ]),
            ],
            const SizedBox(height: 8),
            SectionCard(title: 'About', padding: false, children: [
              FutureBuilder<PackageInfo>(
                future: _info,
                builder: (context, snap) {
                  final i = snap.data;
                  return ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(i?.appName.isNotEmpty == true ? i!.appName : 'Storky'),
                    subtitle: Text(i == null ? '…' : 'Version ${i.version} (${i.buildNumber})'),
                  );
                },
              ),
              const ListTile(leading: Icon(Icons.gavel_outlined), title: Text('License: MPL-2.0')),
              ListTile(
                leading: const Icon(Icons.code),
                title: const Text('Source code'),
                subtitle: const Text(_sourceUrl),
                trailing: const Icon(Icons.open_in_new, size: 18),
                onTap: () => _open(_sourceUrl),
              ),
              if (session.profile != null)
                ListTile(
                  leading: const Icon(Icons.public),
                  title: const Text('Open Stork web UI'),
                  subtitle: Text(session.profile!.url),
                  trailing: const Icon(Icons.open_in_new, size: 18),
                  onTap: () => _open(session.profile!.url),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Text('Storky is not affiliated with ISC.', style: muted),
              ),
            ]),
          ]),
        ),
      ]),
    );
  }
}

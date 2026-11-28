import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:home_widget/home_widget.dart';
import 'package:workmanager/workmanager.dart';

import '../api/stork_api.dart';
import 'session.dart';
import 'store.dart';

const _taskName = 'com.askingmeric.storky.check';
const _androidWidget = 'StorkyWidgetProvider';

/// Health snapshot of a Stork server, used for alerts and the home widget.
class Health {
  Health({
    required this.serverName,
    required this.haState,
    required this.haOk,
    required this.daemonsUp,
    required this.daemonsTotal,
    required this.maxUtilization,
    required this.maxUtilizationSubnet,
    required this.problems,
  });

  final String serverName;
  final String haState; // e.g. "hot-standby", "partner-down", "–"
  final bool haOk;
  final int daemonsUp;
  final int daemonsTotal;
  final double maxUtilization;
  final String maxUtilizationSubnet;

  /// Stable key → human-readable message for every current problem.
  final Map<String, String> problems;
}

/// Collects a [Health] snapshot from `/overview` and HA status endpoints.
Future<Health> collectHealth(StorkApi api, String serverName, {int threshold = 90}) async {
  final ov = await api.getObj('/overview');
  final problems = <String, String>{};
  final daemons = ((ov['dhcpDaemons'] as List?) ?? const []).cast<Json>();
  var up = 0;
  for (final d in daemons) {
    final label = '${d['label'] ?? d['name']}';
    if (d['active'] == true) {
      up++;
    } else if (d['monitored'] != false) {
      problems['down:${d['id']}'] = '$label is down';
    }
  }

  var haState = '–';
  var haOk = true;
  final checkedRelationships = <String>{};
  for (final d in daemons.where((d) => d['haEnabled'] == true)) {
    try {
      final st = await api.getObj('/daemons/${d['id']}/services/status');
      for (final item in ((st['items'] as List?) ?? const []).cast<Json>()) {
        final ha = (item['status'] as Json?)?['haServers'] as Json?;
        if (ha == null) continue;
        final rel = '${ha['relationship'] ?? 'ha'}';
        if (!checkedRelationships.add(rel)) continue;
        final p = (ha['primaryServer'] as Json?) ?? const {};
        final s = (ha['secondaryServer'] as Json?) ?? const {};
        final ps = '${p['state'] ?? 'unavailable'}';
        final ss = '${s['state'] ?? 'unavailable'}';
        haState = ps == ss ? ps : '$ps / $ss';
        const healthy = {'hot-standby', 'load-balancing', 'passive-backup', 'backup'};
        final ok = healthy.contains(ps) && healthy.contains(ss) && p['inTouch'] != false && s['inTouch'] != false;
        if (!ok) {
          haOk = false;
          problems['ha:$rel'] = 'HA "$rel": ${p['label'] ?? 'primary'} $ps, ${s['label'] ?? 'secondary'} $ss';
        }
      }
    } catch (_) {
      // Daemon unreachable: already reported by active flag or comm issues.
    }
  }

  var maxU = 0.0;
  var maxSubnet = '';
  for (final key in ['subnets4', 'subnets6']) {
    for (final sn in (((ov[key] as Json?)?['items'] as List?) ?? const []).cast<Json>()) {
      final u = (sn['addrUtilization'] as num?)?.toDouble() ?? 0;
      if (u > maxU) {
        maxU = u;
        maxSubnet = '${sn['subnet']}';
      }
      if (u >= threshold) {
        problems['util:${sn['id']}'] = 'Subnet ${sn['subnet']} is ${u.toStringAsFixed(0)} % utilized';
      }
    }
  }

  try {
    final ci = await api.getObj('/daemons/communication-issues');
    for (final d in ((ci['items'] as List?) ?? const []).cast<Json>()) {
      // Only alert on daemons Stork currently cannot reach.
      if (d['active'] == false) {
        problems['comm:${d['id']}'] = 'Stork cannot reach ${d['label'] ?? d['name']}';
      }
    }
  } catch (_) {}

  return Health(
    serverName: serverName,
    haState: haState,
    haOk: haOk,
    daemonsUp: up,
    daemonsTotal: daemons.length,
    maxUtilization: maxU,
    maxUtilizationSubnet: maxSubnet,
    problems: problems,
  );
}

/// Pushes a [Health] snapshot to the Android home-screen widget.
Future<void> updateHomeWidget(Health h) async {
  if (!Platform.isAndroid) return;
  await HomeWidget.saveWidgetData<String>('server', h.serverName);
  await HomeWidget.saveWidgetData<String>('ha', h.haState);
  await HomeWidget.saveWidgetData<bool>('haOk', h.haOk);
  await HomeWidget.saveWidgetData<String>('daemons', '${h.daemonsUp}/${h.daemonsTotal}');
  await HomeWidget.saveWidgetData<int>('util', h.maxUtilization.round());
  await HomeWidget.saveWidgetData<String>('utilSubnet', h.maxUtilizationSubnet);
  await HomeWidget.saveWidgetData<int>('problems', h.problems.length);
  await HomeWidget.saveWidgetData<String>('updated', DateTime.now().toIso8601String());
  await HomeWidget.updateWidget(androidName: _androidWidget);
}

/// Background task entry point (separate isolate on Android).
@pragma('vm:entry-point')
void backgroundDispatcher() {
  Workmanager().executeTask((task, input) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      await _runCheck();
      return true;
    } catch (_) {
      return true; // Don't trigger WorkManager backoff on transient errors.
    }
  });
}

Future<void> _runCheck() async {
  final store = Store.instance;
  final prefs = await store.prefs();
  final profiles = await store.profiles();
  final widgetActive = Platform.isAndroid && await Background._hasWidget();
  if (!prefs.alertsEnabled && !widgetActive) return;
  final notifications = prefs.alertsEnabled ? await _initNotifications() : null;
  for (final p in profiles) {
    final active = p.id == (prefs.activeProfileId ?? profiles.first.id);
    if (!prefs.alertsEnabled && !active) continue;
    final pw = await store.password(p.id);
    if (pw == null) continue;
    final uri = Session.serverUri(p.url);
    if (uri == null) continue;
    final api = StorkApi(uri);
    try {
      await api.login(p.username, pw, method: p.authMethod);
      final h = await collectHealth(api, p.name, threshold: prefs.alertUtilizationThreshold);
      if (await store.password(p.id) != pw) continue;
      final currentPrefs = await store.prefs();
      if (widgetActive && active && currentPrefs.activeProfileId == prefs.activeProfileId) {
        await updateHomeWidget(h);
      }
      if (notifications != null && currentPrefs.alertsEnabled) {
        final prev = await store.alertState(p.id);
        final fresh = h.problems.keys.where((k) => !prev.containsKey(k)).toList();
        final resolved = prev.keys.where((k) => !h.problems.containsKey(k)).toList();
        for (final k in fresh) {
          await notifications.show(
            id: _notificationId(p.id, k),
            title: p.name,
            body: h.problems[k],
            notificationDetails: _details,
          );
        }
        for (final k in resolved) {
          await notifications.cancel(id: _notificationId(p.id, k));
        }
        await store.saveAlertState(p.id, h.problems);
      }
    } catch (_) {
      // Unreachable server: stay quiet; repeated failures are common on
      // mobile networks and would be noisy.
    } finally {
      try {
        if (api.hasSession) await api.logout();
      } catch (_) {
        // An unreachable server will expire the throwaway session itself.
      }
      api.close();
    }
  }
}

// Stable across Dart isolates and scoped to the server profile.
int _notificationId(String profile, String problem) {
  var hash = 2166136261;
  for (final unit in '$profile:$problem'.codeUnits) {
    hash = ((hash ^ unit) * 16777619) & 0x7fffffff;
  }
  return hash;
}

const _details = NotificationDetails(
  android: AndroidNotificationDetails(
    'alerts',
    'Server alerts',
    channelDescription: 'DHCP daemon, HA and pool utilization problems',
    importance: Importance.high,
    priority: Priority.high,
    icon: 'ic_stat_storky',
    visibility: NotificationVisibility.private,
  ),
  iOS: DarwinNotificationDetails(),
  macOS: DarwinNotificationDetails(),
);

Future<FlutterLocalNotificationsPlugin> _initNotifications() async {
  final n = FlutterLocalNotificationsPlugin();
  await n.initialize(
    settings: const InitializationSettings(
      android: AndroidInitializationSettings('ic_stat_storky'),
      iOS: DarwinInitializationSettings(requestAlertPermission: false, requestBadgePermission: false, requestSoundPermission: false),
      macOS: DarwinInitializationSettings(requestAlertPermission: false, requestBadgePermission: false, requestSoundPermission: false),
      linux: LinuxInitializationSettings(defaultActionName: 'Open'),
      windows: WindowsInitializationSettings(appName: 'Storky', appUserModelId: 'com.askingmeric.storky', guid: '6f1c2b7e-3a51-4f0c-9d2e-8a7b5c4d3e21'),
    ),
  );
  return n;
}

/// Background alerts + widget refresh scheduling.
///
/// Android: WorkManager periodic job (min 15 min, survives reboot, no
/// Google services). iOS: BGAppRefreshTask (the OS decides when; best
/// effort). Desktop: no background scheduling (app must be open).
abstract final class Background {
  static bool get supported => Platform.isAndroid || Platform.isIOS;

  static Future<void> init() async {
    if (!supported) return;
    await Workmanager().initialize(backgroundDispatcher);
  }

  /// Applies the alert prefs from [s]; requests notification permission
  /// when enabling.
  static Future<void> configure(Session s) async {
    if (!supported) return;
    final wm = Workmanager();
    final widgetActive = Platform.isAndroid && await _hasWidget();
    if (!s.prefs.alertsEnabled && !widgetActive) {
      await wm.cancelByUniqueName(_taskName);
      return;
    }
    if (s.prefs.alertsEnabled) {
      final n = await _initNotifications();
      await n.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
      await n.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()
          ?.requestPermissions(alert: true, badge: false, sound: true);
    }
    await wm.registerPeriodicTask(
      _taskName,
      _taskName,
      frequency: Duration(minutes: s.prefs.alertIntervalMinutes.clamp(15, 24 * 60)),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    );
  }

  static Future<bool> _hasWidget() async {
    try {
      final w = await HomeWidget.getInstalledWidgets();
      return w.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Refresh only when the user has placed a widget.
  static Future<void> refreshWidget(Session s) async {
    final profile = s.profile;
    if (!Platform.isAndroid || profile == null || !await _hasWidget()) return;
    try {
      final h = await collectHealth(s.api, profile.name, threshold: s.prefs.alertUtilizationThreshold);
      if (s.state == SessionState.loggedIn && s.profile?.id == profile.id) {
        await updateHomeWidget(h);
      }
    } catch (_) {}
  }

  static Future<void> clearWidget() async {
    if (!Platform.isAndroid) return;
    try {
      await HomeWidget.saveWidgetData<String>('server', null);
      await HomeWidget.saveWidgetData<String>('utilSubnet', null);
      await HomeWidget.updateWidget(androidName: _androidWidget);
    } catch (_) {}
  }
}

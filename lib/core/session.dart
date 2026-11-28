import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import 'store.dart';

enum SessionState { starting, needsLogin, loggedIn }

/// Owns server profiles, the active [StorkApi] and the logged-in user.
///
/// Persistence model: the password is stored in the platform keystore and
/// used to transparently create a new Stork session whenever the server
/// returns 401 (Stork sessions expire after 24 h and on server restart).
class Session extends ChangeNotifier {
  Session(this._store);

  final Store _store;

  SessionState state = SessionState.starting;
  List<ServerProfile> profiles = [];
  AppPrefs prefs = AppPrefs();
  ServerProfile? profile;
  StorkApi? _api;
  Json? user;
  String? serverVersion;
  String? lastError;

  StorkApi get api => _api!;

  /// Stork group ids: 1 super-admin, 2 admin, 3 read-only.
  List<int> get groups =>
      ((user?['groups'] as List?) ?? const []).map((e) => (e as num).toInt()).toList();
  bool get isSuperAdmin => groups.contains(1);
  bool get canWrite => groups.contains(1) || groups.contains(2);
  int? get userId => (user?['id'] as num?)?.toInt();

  Future<void> start() async {
    profiles = await _store.profiles();
    prefs = await _store.prefs();
    profile = profiles.where((p) => p.id == prefs.activeProfileId).firstOrNull ??
        profiles.firstOrNull;
    if (profile == null) {
      state = SessionState.needsLogin;
      notifyListeners();
      return;
    }
    await _resume(profile!);
  }

  Future<void> _resume(ServerProfile p) async {
    if (serverUri(p.url) == null) {
      lastError = 'Enter a valid HTTPS server URL';
      state = SessionState.needsLogin;
      notifyListeners();
      return;
    }
    _bind(p);
    final pw = await _store.password(p.id);
    if (pw == null) {
      state = SessionState.needsLogin;
      notifyListeners();
      return;
    }
    try {
      user = await api.login(p.username, pw, method: p.authMethod);
      lastError = null;
      state = SessionState.loggedIn;
      unawaited(_loadVersion());
    } on ApiException catch (e) {
      lastError = e.message;
      // Rejected credentials (password changed on server): ask again.
      // Transport errors: still enter the app; screens show the error and
      // the next request retries the login.
      state = e.statusCode == 400 || e.statusCode == 401
          ? SessionState.needsLogin
          : SessionState.loggedIn;
    }
    notifyListeners();
  }

  void _bind(ServerProfile p) {
    _api?.close();
    profile = p;
    _attach(StorkApi(Uri.parse(p.url)), p);
  }

  void _attach(StorkApi client, ServerProfile p) {
    _api = client;
    client.reauthenticate = () => _reauth(client, p);
  }

  Future<bool> _reauth(StorkApi client, ServerProfile p) async {
    final pw = await _store.password(p.id);
    if (!identical(client, _api)) return false;
    if (pw != null) {
      try {
        final renewed = await client.login(p.username, pw, method: p.authMethod);
        if (!identical(client, _api)) return false;
        user = renewed;
        return true;
      } on ApiException catch (e) {
        if (e.statusCode != 400 && e.statusCode != 401) return false;
        if (!identical(client, _api)) return false;
      }
    }
    client.clearSession();
    user = null;
    state = SessionState.needsLogin;
    lastError = 'Your session expired. Please log in again.';
    notifyListeners();
    return false;
  }

  Future<void> _loadVersion() async {
    final client = api;
    try {
      final version = (await client.version())['version'] as String?;
      if (!identical(client, _api)) return;
      serverVersion = version;
      notifyListeners();
    } catch (_) {}
  }

  static Uri? serverUri(String input) {
    var text = input.trim();
    if (text.isEmpty) return null;
    if (!text.contains('://')) text = 'https://$text';
    final url = Uri.tryParse(text);
    if (url == null || url.scheme != 'https' || url.host.isEmpty ||
        url.userInfo.isNotEmpty || url.hasQuery || url.hasFragment) {
      return null;
    }
    return url.replace(path: url.path.replaceFirst(RegExp(r'/+$'), ''));
  }

  /// Logs in with fresh credentials, creating or updating a profile.
  Future<void> login({
    required String url,
    required String username,
    required String password,
    required bool remember,
    String authMethod = 'internal',
    String? name,
    String? profileId,
  }) async {
    final server = serverUri(url);
    if (server == null) throw ApiException(0, 'Enter a valid HTTPS server URL');
    final normalized = server.toString();
    final api = StorkApi(server);
    try {
      final u = await api.login(username, password, method: authMethod);
      final existing = profiles.where((p) =>
          p.id == profileId || (p.url == normalized && p.username == username));
      final p = existing.isNotEmpty
          ? existing.first.copyWith(
              name: name, url: normalized, username: username, authMethod: authMethod)
          : ServerProfile(
              id: _newId(),
              name: (name == null || name.isEmpty) ? Uri.parse(normalized).host : name,
              url: normalized,
              username: username,
              authMethod: authMethod,
            );
      profiles = [for (final x in profiles) if (x.id != p.id) x, p];
      await _store.saveProfiles(profiles);
      if (remember) {
        await _store.savePassword(p.id, password);
      } else {
        await _store.deletePassword(p.id);
      }
      prefs.activeProfileId = p.id;
      await _store.savePrefs(prefs);
      _api?.close();
      profile = p;
      serverVersion = null;
      _attach(api, p);
      user = u;
      lastError = null;
      state = SessionState.loggedIn;
      unawaited(_loadVersion());
      notifyListeners();
    } catch (e) {
      api.close();
      rethrow;
    }
  }

  Future<void> switchProfile(ServerProfile p) async {
    if (p.id == profile?.id) return;
    prefs.activeProfileId = p.id;
    await _store.savePrefs(prefs);
    user = null;
    serverVersion = null;
    state = SessionState.starting;
    notifyListeners();
    await _resume(p);
  }

  /// Ends the server session and forgets the stored password for the
  /// active profile (profile itself is kept for quick re-login).
  Future<void> logout() async {
    final p = profile;
    final client = _api;
    _api = null;
    client?.reauthenticate = null;
    user = null;
    state = SessionState.needsLogin;
    lastError = null;
    notifyListeners();
    try {
      if (p != null) await _store.deletePassword(p.id);
      try {
        await client?.logout();
      } on ApiException {
        // The server may be offline; the device no longer has the password.
      }
    } finally {
      client?.close();
    }
  }

  Future<void> removeProfile(ServerProfile p) async {
    profiles = profiles.where((x) => x.id != p.id).toList();
    await _store.saveProfiles(profiles);
    await _store.deleteProfileData(p.id);
    if (profile?.id == p.id) {
      try {
        await _api?.logout();
      } catch (_) {}
      _api?.close();
      _api = null;
      profile = profiles.firstOrNull;
      prefs.activeProfileId = profile?.id;
      await _store.savePrefs(prefs);
      user = null;
      if (profile != null) {
        state = SessionState.starting;
        notifyListeners();
        await _resume(profile!);
        return;
      }
      state = SessionState.needsLogin;
    }
    notifyListeners();
  }

  Future<void> updatePrefs(void Function(AppPrefs p) change) async {
    change(prefs);
    await _store.savePrefs(prefs);
    notifyListeners();
  }

  static String _newId() {
    final r = Random.secure();
    return List.generate(12, (_) => r.nextInt(16).toRadixString(16)).join();
  }
}

/// Makes [Session] available to the widget tree.
class SessionScope extends InheritedNotifier<Session> {
  const SessionScope({super.key, required Session session, required super.child})
      : super(notifier: session);

  static Session of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SessionScope>()!.notifier!;

  /// Access without subscribing to rebuilds.
  static Session read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<SessionScope>()!.notifier!;
}

extension SessionContext on BuildContext {
  Session get session => SessionScope.of(this);
  StorkApi get api => SessionScope.read(this).api;
}

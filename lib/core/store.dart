import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// A Stork server the app can connect to.
class ServerProfile {
  ServerProfile({
    required this.id,
    required this.name,
    required this.url,
    required this.username,
    this.authMethod = 'internal',
  });

  factory ServerProfile.fromJson(Map<String, dynamic> j) => ServerProfile(
        id: j['id'] as String,
        name: j['name'] as String,
        url: j['url'] as String,
        username: j['username'] as String,
        authMethod: (j['authMethod'] as String?) ?? 'internal',
      );

  final String id;
  final String name;
  final String url;
  final String username;
  final String authMethod;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'username': username,
        'authMethod': authMethod,
      };

  ServerProfile copyWith({String? name, String? url, String? username, String? authMethod}) =>
      ServerProfile(
        id: id,
        name: name ?? this.name,
        url: url ?? this.url,
        username: username ?? this.username,
        authMethod: authMethod ?? this.authMethod,
      );
}

/// App-level preferences.
class AppPrefs {
  AppPrefs({
    this.activeProfileId,
    this.appLock = false,
    this.lockAfterSeconds = 60,
    this.themeMode = 'system',
    this.alertsEnabled = false,
    this.alertIntervalMinutes = 15,
    this.alertUtilizationThreshold = 90,
  });

  factory AppPrefs.fromJson(Map<String, dynamic> j) => AppPrefs(
        activeProfileId: j['activeProfileId'] as String?,
        appLock: (j['appLock'] as bool?) ?? false,
        lockAfterSeconds: (j['lockAfterSeconds'] as num?)?.toInt() ?? 60,
        themeMode: (j['themeMode'] as String?) ?? 'system',
        alertsEnabled: (j['alertsEnabled'] as bool?) ?? false,
        alertIntervalMinutes: (j['alertIntervalMinutes'] as num?)?.toInt() ?? 15,
        alertUtilizationThreshold:
            (j['alertUtilizationThreshold'] as num?)?.toInt() ?? 90,
      );

  String? activeProfileId;
  bool appLock;
  int lockAfterSeconds;
  String themeMode; // system | light | dark
  bool alertsEnabled;
  int alertIntervalMinutes;
  int alertUtilizationThreshold;

  Map<String, dynamic> toJson() => {
        'activeProfileId': activeProfileId,
        'appLock': appLock,
        'lockAfterSeconds': lockAfterSeconds,
        'themeMode': themeMode,
        'alertsEnabled': alertsEnabled,
        'alertIntervalMinutes': alertIntervalMinutes,
        'alertUtilizationThreshold': alertUtilizationThreshold,
      };
}

/// Persistent state lives in Android Keystore-backed storage, iOS Keychain,
/// the macOS login Keychain, libsecret on Linux, or DPAPI on Windows.
class Store {
  Store._();
  static final Store instance = Store._();

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  static const _kProfiles = 'profiles';
  static const _kPrefs = 'prefs';
  static String _kPassword(String id) => 'pw:$id';
  static String _kAlertState(String id) => 'alerts:$id';

  Future<List<ServerProfile>> profiles() async {
    final raw = await _storage.read(key: _kProfiles);
    if (raw == null) return [];
    return (jsonDecode(raw) as List)
        .cast<Map<String, dynamic>>()
        .map(ServerProfile.fromJson)
        .toList();
  }

  Future<void> saveProfiles(List<ServerProfile> list) => _storage.write(
      key: _kProfiles, value: jsonEncode(list.map((p) => p.toJson()).toList()));

  Future<AppPrefs> prefs() async {
    final raw = await _storage.read(key: _kPrefs);
    return raw == null
        ? AppPrefs()
        : AppPrefs.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> savePrefs(AppPrefs p) =>
      _storage.write(key: _kPrefs, value: jsonEncode(p.toJson()));

  Future<String?> password(String profileId) =>
      _storage.read(key: _kPassword(profileId));

  Future<void> savePassword(String profileId, String password) =>
      _storage.write(key: _kPassword(profileId), value: password);

  Future<void> deletePassword(String profileId) =>
      _storage.delete(key: _kPassword(profileId));

  /// Last-seen alert fingerprints per profile, so background checks only
  /// notify on changes.
  Future<Map<String, dynamic>> alertState(String profileId) async {
    final raw = await _storage.read(key: _kAlertState(profileId));
    return raw == null ? {} : jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<void> saveAlertState(String profileId, Map<String, dynamic> s) =>
      _storage.write(key: _kAlertState(profileId), value: jsonEncode(s));

  Future<void> deleteProfileData(String profileId) async {
    await _storage.delete(key: _kPassword(profileId));
    await _storage.delete(key: _kAlertState(profileId));
  }
}

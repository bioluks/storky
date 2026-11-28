import 'package:local_auth/local_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../core/session.dart';
import '../ui/logo.dart';

/// Optional biometric / device-credential gate shown on cold start and when
/// the app returns from background after `lockAfterSeconds`.
class AppLock extends StatefulWidget {
  const AppLock({super.key, required this.child});
  final Widget child;

  @override
  State<AppLock> createState() => _AppLockState();
}

class _AppLockState extends State<AppLock> with WidgetsBindingObserver {
  final _auth = LocalAuthentication();
  bool _locked = true;
  bool _prompting = false;
  DateTime? _pausedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool get _enabled => SessionScope.read(context).prefs.appLock;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // React to the pref being toggled.
    context.session;
    if (!_enabled) {
      _locked = false;
    } else if (_locked && !_prompting) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_enabled) return;
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _pausedAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      final p = _pausedAt;
      _pausedAt = null;
      final after = SessionScope.read(context).prefs.lockAfterSeconds;
      if (p != null && !_prompting && DateTime.now().difference(p).inSeconds >= after) {
        setState(() => _locked = true);
        _unlock();
      }
    }
  }

  Future<void> _unlock() async {
    if (_prompting || !_locked) return;
    _prompting = true;
    try {
      final ok = await _auth.authenticate(
        localizedReason: 'Unlock Storky',
        persistAcrossBackgrounding: true,
      );
      if (ok && mounted) setState(() => _locked = false);
    } on LocalAuthException catch (e) {
      // No passcode/biometrics configured on the device: the lock cannot be
      // enforced, so do not trap the user out of the app.
      if (e.code == LocalAuthExceptionCode.noCredentialsSet) {
        if (mounted) setState(() => _locked = false);
      }
    } catch (_) {
      // Stay locked; user can retry via the button.
    } finally {
      _prompting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = _enabled && _locked;
    return Stack(children: [
      // Keep the app tree alive (and hidden) behind the lock.
      Offstage(offstage: locked, child: TickerMode(enabled: !locked, child: widget.child)),
      if (locked)
        Positioned.fill(
          child: Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: SafeArea(
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const StorkyLogo(size: 88),
                  const SizedBox(height: 24),
                  Text('Storky is locked', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: _unlock,
                    icon: const Icon(Icons.fingerprint),
                    label: const Text('Unlock'),
                  ),
                ]),
              ),
            ),
          ),
        ),
    ]);
  }
}

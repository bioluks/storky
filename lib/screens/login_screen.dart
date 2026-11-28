import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../core/store.dart';
import '../ui/logo.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, this.editProfile, this.addNew = false});

  /// When set, pre-fills the form for re-login or editing that profile.
  final ServerProfile? editProfile;

  /// Pushed from the server switcher to add another server.
  final bool addNew;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _url;
  late final TextEditingController _user;
  final _pass = TextEditingController();
  late final TextEditingController _name;
  bool _remember = true;
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  List<Json> _methods = const [];
  String _method = 'internal';
  String? _probedUrl;

  @override
  void initState() {
    super.initState();
    final s = SessionScope.read(context);
    final p = widget.editProfile ?? (widget.addNew ? null : s.profile);
    _url = TextEditingController(text: p?.url ?? '');
    _user = TextEditingController(text: p?.username ?? '');
    _name = TextEditingController(text: p?.name ?? '');
    _method = p?.authMethod ?? 'internal';
    _error = widget.addNew ? null : s.lastError;
    if (_url.text.isNotEmpty) _probe();
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _name.dispose();
    super.dispose();
  }

  /// Fetches authentication methods (internal, LDAP, ...) from the server.
  Future<void> _probe() async {
    final server = Session.serverUri(_url.text);
    if (server == null || server.toString() == _probedUrl) return;
    _probedUrl = server.toString();
    final api = StorkApi(server);
    try {
      final m = await api.authenticationMethods();
      if (!mounted || Session.serverUri(_url.text) != server) return;
      setState(() {
        _methods = m;
        if (!m.any((x) => x['id'] == _method) && m.isNotEmpty) _method = m.first['id'] as String;
      });
    } catch (_) {
      if (mounted) setState(() => _methods = const []);
    } finally {
      api.close();
    }
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await SessionScope.read(context).login(
        url: _url.text,
        username: _user.text.trim(),
        password: _pass.text,
        remember: _remember,
        authMethod: _method,
        name: _name.text.trim(),
        profileId: widget.editProfile?.id,
      );
      if (mounted && (widget.addNew || widget.editProfile != null) && Navigator.canPop(context)) {
        Navigator.pop(context);
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.statusCode == 400 ? 'Invalid username or password' : e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final desktop = switch (t.platform) {
      TargetPlatform.macOS || TargetPlatform.windows || TargetPlatform.linux => true,
      _ => false,
    };
    final method = _methods.where((m) => m['id'] == _method).firstOrNull;
    final idLabel = (method?['formLabelIdentifier'] as String?) ?? 'Username/Email';
    final secretLabel = (method?['formLabelSecret'] as String?) ?? 'Password';
    final s = context.session;
    return Scaffold(
      appBar: (widget.addNew || widget.editProfile != null)
          ? AppBar(title: Text(widget.addNew ? 'Add server' : 'Edit server'))
          : null,
      body: SafeArea(
        child: Center(
          child: _LoginViewport(
            desktop: desktop,
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Form(
                key: _form,
                child: AutofillGroup(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Center(child: StorkyLogo(size: desktop ? 56 : 88)),
                    SizedBox(height: desktop ? 4 : 12),
                    Text('Storky', textAlign: TextAlign.center, style: t.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700, color: t.colorScheme.primary)),
                    Text('Client for ISC Stork', textAlign: TextAlign.center, style: t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
                    SizedBox(height: desktop ? 16 : 28),
                    TextFormField(
                      controller: _url,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(labelText: 'Stork server URL', hintText: 'https://stork.example.org', prefixIcon: Icon(Icons.dns_outlined)),
                      validator: (v) {
                        if (v == null || v.trim().isEmpty) return 'Required';
                        return Session.serverUri(v) == null ? 'Enter a valid HTTPS server URL' : null;
                      },
                      onEditingComplete: () {
                        _probe();
                        FocusScope.of(context).nextFocus();
                      },
                      onTapOutside: (_) => _probe(),
                    ),
                    const SizedBox(height: 14),
                    if (_methods.length > 1) ...[
                      DropdownButtonFormField<String>(
                        initialValue: _method,
                        decoration: const InputDecoration(labelText: 'Authentication method', prefixIcon: Icon(Icons.verified_user_outlined)),
                        items: [for (final m in _methods) DropdownMenuItem(value: m['id'] as String, child: Text('${m['name']}'))],
                        onChanged: (v) => setState(() => _method = v!),
                      ),
                      const SizedBox(height: 14),
                    ],
                    TextFormField(
                      controller: _user,
                      autocorrect: false,
                      autofillHints: const [AutofillHints.username],
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(labelText: idLabel, prefixIcon: const Icon(Icons.person_outline)),
                      validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _pass,
                      obscureText: _obscure,
                      autofillHints: const [AutofillHints.password],
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: secretLabel,
                        prefixIcon: const Icon(Icons.lock_outline),
                        suffixIcon: IconButton(
                          icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                      validator: (v) => (v == null || v.isEmpty) ? 'Required' : null,
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _name,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(labelText: 'Display name (optional)', prefixIcon: Icon(Icons.label_outline)),
                    ),
                    const SizedBox(height: 6),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _remember,
                      onChanged: (v) => setState(() => _remember = v),
                      title: const Text('Stay logged in'),
                      subtitle: const Text('Password is kept in the device keystore and used to renew the session automatically.'),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(color: t.colorScheme.errorContainer, borderRadius: BorderRadius.circular(8)),
                        child: Text(_error!, style: TextStyle(color: t.colorScheme.onErrorContainer)),
                      ),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white))
                          : const Text('Log in'),
                    ),
                    if (!widget.addNew && widget.editProfile == null && s.profiles.length > 1) ...[
                      const SizedBox(height: 16),
                      Text('Saved servers', style: t.textTheme.labelLarge),
                      for (final p in s.profiles)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.dns_outlined),
                          title: Text(p.name),
                          subtitle: Text('${p.username} · ${p.url}'),
                          onTap: () => s.switchProfile(p),
                        ),
                    ],
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Keep the sign-in form stationary at normal desktop sizes, but let it
/// overflow naturally when a small window or larger text needs more room.
class _LoginViewport extends StatelessWidget {
  const _LoginViewport({required this.desktop, required this.padding, required this.child});

  final bool desktop;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scrollView = SingleChildScrollView(
      padding: padding,
      physics: desktop ? const ClampingScrollPhysics() : null,
      child: child,
    );
    if (!desktop) return scrollView;
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false, overscroll: false),
      child: scrollView,
    );
  }
}

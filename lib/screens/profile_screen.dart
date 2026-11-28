import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../core/store.dart';
import '../ui/format.dart';
import '../ui/widgets.dart';
import 'users_screen.dart' show authMethodLabel, isInternalUser, storkPasswordErrors;

/// The logged-in user's account and password change (webui `profile-page`
/// and `password-change-page`).
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  Future<void> _logout(BuildContext context) async {
    final ok = await confirm(context,
        title: 'Log out?', message: 'The stored password for this server will be forgotten.', action: 'Log out', destructive: false);
    if (!ok || !context.mounted) return;
    final session = SessionScope.read(context);
    Navigator.of(context).popUntil((r) => r.isFirst);
    await session.logout();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    final Json u = s.user ?? const {};
    final groups = s.groups.map(Fmt.group).join(', ');
    final name = [u['name'], u['lastname']].where((e) => e != null && '$e'.isNotEmpty).join(' ');
    return Scaffold(
      appBar: AppBar(title: const Text('Profile')),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        ContentWidth(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SectionCard(
              title: name.isEmpty ? '${u['login'] ?? u['email'] ?? 'User'}' : name,
              children: [
                KV('ID', u['id'] == null ? null : '${u['id']}'),
                KV('Login', u['login'] as String?),
                KV('Email', u['email'] as String?),
                KV('Last name', u['lastname'] as String?),
                KV('First name', u['name'] as String?),
                KV('Groups', groups),
                KV('Authentication', authMethodLabel(u['authenticationMethodId'])),
                if ('${u['externalId'] ?? ''}'.isNotEmpty) KV('External ID', '${u['externalId']}'),
                if (s.profile != null) KV('Server', s.profile!.url, mono: true),
              ],
            ),
            const SizedBox(height: 8),
            if (isInternalUser(u) && s.userId != null)
              _PasswordCard(userId: s.userId!)
            else
              SectionCard(title: 'Password', children: [
                Text(
                  'You have authenticated via an external authentication service. You cannot change the '
                  'password here; use the password-change form provided by your authentication service.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ]),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () => _logout(context),
                style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                icon: const Icon(Icons.logout),
                label: const Text('Log out'),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _PasswordCard extends StatefulWidget {
  const _PasswordCard({required this.userId});
  final int userId;

  @override
  State<_PasswordCard> createState() => _PasswordCardState();
}

class _PasswordCardState extends State<_PasswordCard> {
  final _form = GlobalKey<FormState>();
  final _old = TextEditingController();
  final _new = TextEditingController();
  final _confirm = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _old.dispose();
    _new.dispose();
    _confirm.dispose();
    super.dispose();
  }

  String? _validateNew(String? v) {
    final p = v ?? '';
    if (p.isEmpty) return 'This field is required.';
    final e = storkPasswordErrors(p);
    if (e.isNotEmpty) return e.join('\n');
    if (p == _old.text) return 'New password must be different from the current password.';
    return null;
  }

  Future<void> _submit() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    final session = SessionScope.read(context);
    final api = session.api;
    final profileId = session.profile?.id;
    final newPassword = _new.text;
    final ok = await runBusy(context, () async {
      await api.put('/users/${widget.userId}/password', body: {
        'oldpassword': _old.text,
        'newpassword': newPassword,
      });
      // Keep the stored credentials in sync so automatic re-login works.
      if (profileId != null && await Store.instance.password(profileId) != null) {
        await Store.instance.savePassword(profileId, newPassword);
      }
      return true;
    }, success: 'Password changed.');
    if (ok == true && mounted) {
      _old.clear();
      _new.clear();
      _confirm.clear();
      _form.currentState?.reset();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    InputDecoration deco(String label, {String? helper}) => InputDecoration(
          labelText: label,
          helperText: helper,
          helperMaxLines: 3,
          errorMaxLines: 6,
          suffixIcon: IconButton(
            tooltip: _obscure ? 'Show passwords' : 'Hide passwords',
            icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        );
    return SectionCard(title: 'Change password', children: [
      Form(
        key: _form,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            'The new password must be at least 12 characters long and contain an uppercase letter, '
            'a lowercase letter, a digit and a special or whitespace character.',
            style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _old,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: const [AutofillHints.password],
            decoration: deco('Current password'),
            validator: (v) => (v ?? '').isEmpty ? 'This field is required.' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _new,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: const [AutofillHints.newPassword],
            decoration: deco('New password'),
            validator: _validateNew,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _confirm,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            decoration: deco('Confirm new password'),
            validator: (v) {
              if ((v ?? '').isEmpty) return 'This field is required.';
              if (v != _new.text) return 'Passwords must match.';
              return null;
            },
          ),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(onPressed: _submit, icon: const Icon(Icons.key), label: const Text('Change password')),
          ),
        ]),
      ),
    ]);
  }
}

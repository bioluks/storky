import 'package:material_ui/material_ui.dart';

import '../api/stork_api.dart';
import '../core/session.dart';
import '../ui/desktop.dart';
import '../ui/format.dart';
import '../ui/nav.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

// ---------------------------------------------------------------------------
// Shared user helpers (also used by the profile screen).
// ---------------------------------------------------------------------------

/// Characters accepted in a Stork password (webui `passwordPattern`):
/// letters, digits, ASCII special characters and whitespace.
final _passwordPattern = RegExp(r'''^[a-zA-Z0-9~`!@#$%^&*()_+\-=\[\]\\{}|;':",./<>?\s]+$''');

/// Checks [p] against the Stork password policy (webui `PasswordPolicy`):
/// 12-120 characters, at least one uppercase letter, one lowercase letter,
/// one digit and one special or whitespace character. Returns one message
/// per violated rule; empty when the password is acceptable.
List<String> storkPasswordErrors(String p) {
  final errors = <String>[];
  if (p.length < 12) errors.add('Password must be at least 12 characters long.');
  if (p.length > 120) errors.add('Password must be at most 120 characters long.');
  if (p.isNotEmpty && !_passwordPattern.hasMatch(p)) {
    errors.add('Password must only contain letters, digits, special, or whitespace characters.');
  }
  bool any(bool Function(int c) test) => p.codeUnits.any(test);
  bool upper(int c) => c >= 0x41 && c <= 0x5A;
  bool lower(int c) => c >= 0x61 && c <= 0x7A;
  bool digit(int c) => c >= 0x30 && c <= 0x39;
  if (!any(upper)) errors.add('Password must contain at least one uppercase letter.');
  if (!any(lower)) errors.add('Password must contain at least one lowercase letter.');
  if (!any(digit)) errors.add('Password must contain at least one digit.');
  if (!any((c) => !upper(c) && !lower(c) && !digit(c))) {
    errors.add('Password must contain at least one special character or whitespace.');
  }
  return errors;
}

/// Human label of an authentication method id (webui
/// `getAuthenticationMethodLabel`); empty means internal.
String authMethodLabel(Object? id) {
  final s = '${id ?? ''}';
  if (s.isEmpty) return 'internal';
  return s == 'ldap' || s == 'oidc' ? s.toUpperCase() : s;
}

/// True for accounts whose password is managed by Stork itself.
bool isInternalUser(Json? u) {
  final m = u?['authenticationMethodId'];
  return m == null || m == '' || m == 'internal';
}

List<int> _userGroups(Json u) =>
    ((u['groups'] as List?) ?? const []).map((e) => (e as num).toInt()).toList();

String _groupNames(Json u) {
  final g = _userGroups(u);
  return g.isEmpty ? '' : g.map(Fmt.group).join(', ');
}

String _fullName(Json u) =>
    [u['name'], u['lastname']].where((e) => e != null && '$e'.isNotEmpty).join(' ');

/// Deletes [u] after confirmation; refuses to delete the logged-in user.
Future<bool> _deleteUser(BuildContext context, Json u) async {
  final s = SessionScope.read(context);
  if ((u['id'] as num?)?.toInt() == s.userId) {
    showError(context, 'You cannot delete your own account.');
    return false;
  }
  final ok = await confirm(context,
      title: 'Delete user account',
      message: 'Delete the user account "${u['login'] ?? u['email'] ?? u['id']}"? This cannot be undone.');
  if (!ok || !context.mounted) return false;
  final r = await runBusy(context, () async {
    await s.api.delete('/users/${u['id']}');
    return true;
  }, success: 'User account deleted');
  return r == true;
}

// ---------------------------------------------------------------------------
// Users list
// ---------------------------------------------------------------------------

/// Super-admin only: list of Stork user accounts (webui `users-page`).
class UsersScreen extends StatefulWidget {
  const UsersScreen({super.key});

  @override
  State<UsersScreen> createState() => _UsersScreenState();
}

class _UsersScreenState extends State<UsersScreen> {
  final _listKey = GlobalKey<PagedListState>();
  String _text = '';
  String _sortField = 'login';
  String _sortDir = 'asc';

  static const _sortFields = {
    'login': 'Login',
    'email': 'Email',
    'name': 'First name',
    'lastname': 'Last name',
    'auth_method': 'Authentication',
    'external_id': 'External ID',
  };

  void _reload() => _listKey.currentState?.refresh();

  Future<void> _create() async {
    final ok = await context.push<bool>(const UserFormScreen());
    if (ok == true) _reload();
  }

  Future<void> _open(Json u) async {
    await context.push<void>(_UserDetailScreen(id: (u['id'] as num).toInt()));
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    if (!s.isSuperAdmin) {
      return Scaffold(
        appBar: AppBar(title: const Text('Users')),
        body: const EmptyView(text: 'Only super-admin users can manage user accounts.', icon: Icons.lock_outline),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('Users'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.sort),
            tooltip: 'Sort',
            onSelected: (v) {
              setState(() {
                if (v == 'asc' || v == 'desc') {
                  _sortDir = v;
                } else {
                  _sortField = v;
                }
              });
              _reload();
            },
            itemBuilder: (_) => [
              for (final e in _sortFields.entries)
                CheckedPopupMenuItem(value: e.key, checked: _sortField == e.key, child: Text(e.value)),
              const PopupMenuDivider(),
              CheckedPopupMenuItem(value: 'asc', checked: _sortDir == 'asc', child: const Text('Ascending')),
              CheckedPopupMenuItem(value: 'desc', checked: _sortDir == 'desc', child: const Text('Descending')),
            ],
          ),
          if (isDesktop(context))
            DesktopToolbarAction(onPressed: _create, icon: Icons.person_add_alt_1, label: 'New user'),
        ],
      ),
      floatingActionButton: isDesktop(context) ? null : FloatingActionButton.extended(
        onPressed: _create,
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('New user'),
      ),
      body: ContentWidth(
        child: PagedList(
          key: _listKey,
          fetch: (start, limit) async => ApiPage.from(await context.api.get('/users', {
            'start': start,
            'limit': limit,
            'text': _text.isEmpty ? null : _text,
            'sortField': _sortField,
            'sortDir': _sortDir,
          })),
          header: SearchField(
            hint: 'Search login, email or name',
            onChanged: (q) {
              setState(() => _text = q);
              _reload();
            },
          ),
          emptyText: _text.isEmpty ? 'No users found.' : 'No users match "$_text".',
          itemBuilder: (context, u) => _UserTile(user: u, isMe: (u['id'] as num?)?.toInt() == s.userId, onTap: () => _open(u)),
        ),
      ),
    );
  }
}

class _UserTile extends StatelessWidget {
  const _UserTile({required this.user, required this.isMe, required this.onTap});
  final Json user;
  final bool isMe;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final login = '${user['login'] ?? user['email'] ?? '–'}';
    final sub = [_fullName(user), user['email'] ?? ''].where((e) => '$e'.isNotEmpty).join(' · ');
    return ListTile(
      leading: CircleAvatar(child: Text(login.isEmpty ? '?' : login[0].toUpperCase())),
      title: Row(children: [
        Flexible(child: Text(login, overflow: TextOverflow.ellipsis)),
        if (isMe) ...[const SizedBox(width: 8), StatusChip("It's you", color: StatusColors.of(context).ok)],
      ]),
      subtitle: sub.isEmpty ? null : Text(sub, overflow: TextOverflow.ellipsis),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(_groupNames(user), style: t.textTheme.bodyMedium),
          Text(authMethodLabel(user['authenticationMethodId']),
              style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.onSurfaceVariant)),
        ],
      ),
      onTap: onTap,
    );
  }
}

// ---------------------------------------------------------------------------
// User detail
// ---------------------------------------------------------------------------

class _UserDetailScreen extends StatefulWidget {
  const _UserDetailScreen({required this.id});
  final int id;

  @override
  State<_UserDetailScreen> createState() => _UserDetailScreenState();
}

class _UserDetailScreenState extends State<_UserDetailScreen> {
  int _gen = 0;

  Future<void> _edit() async {
    final ok = await context.push<bool>(UserFormScreen(id: widget.id));
    if (ok == true) setState(() => _gen++);
  }

  Future<void> _delete(Json u) async {
    if (await _deleteUser(context, u) && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    return Scaffold(
      appBar: AppBar(title: const Text('User account')),
      body: AsyncView<Json>(
        key: ValueKey(_gen),
        loader: () => context.api.getObj('/users/${widget.id}'),
        builder: (context, u, reload) {
          final isMe = widget.id == s.userId;
          return RefreshIndicator(
            onRefresh: reload,
            child: ListView(padding: const EdgeInsets.all(12), children: [
              ContentWidth(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  SectionCard(
                    title: '${u['login'] ?? u['email'] ?? 'User'}',
                    trailing: isMe ? StatusChip("It's you", color: StatusColors.of(context).ok) : null,
                    children: [
                      KV('ID', '${u['id']}'),
                      KV('Login', u['login'] as String?),
                      KV('Email', u['email'] as String?),
                      KV('Last name', u['lastname'] as String?),
                      KV('First name', u['name'] as String?),
                      KV('Group', _groupNames(u)),
                      KV('Authentication', authMethodLabel(u['authenticationMethodId'])),
                      KV('External ID', u['externalId'] as String?),
                      if (isInternalUser(u))
                        KV('Must change password', u['changePassword'] == true ? 'Yes' : 'No'),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(spacing: 12, runSpacing: 8, children: [
                    FilledButton.icon(onPressed: _edit, icon: const Icon(Icons.edit_outlined), label: const Text('Edit')),
                    OutlinedButton.icon(
                      onPressed: isMe ? null : () => _delete(u),
                      style: OutlinedButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('Delete'),
                    ),
                  ]),
                  if (isMe)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('You cannot delete the account you are logged in with.',
                          style: Theme.of(context).textTheme.bodySmall),
                    ),
                ]),
              ),
            ]),
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Create / edit form
// ---------------------------------------------------------------------------

/// Creates a user account (no [id]) or edits an existing one (webui
/// `user-form`). Pops `true` after a successful save or delete.
class UserFormScreen extends StatelessWidget {
  const UserFormScreen({super.key, this.id});
  final int? id;

  @override
  Widget build(BuildContext context) {
    final api = context.api;
    return AsyncView<(List<Json>, Json?)>(
      loader: () async {
        final r = await Future.wait<dynamic>([
          api.get('/groups'),
          if (id != null) api.getObj('/users/$id'),
        ]);
        return (ApiPage.from(r[0]).items, id != null ? r[1] as Json : null);
      },
      builder: (context, d, _) => _UserForm(groups: d.$1, user: d.$2),
    ).wrapScaffold(id == null ? 'New user' : 'Edit user');
  }
}

extension on Widget {
  /// Shows a plain scaffold while the form data loads; the form replaces it.
  Widget wrapScaffold(String title) => _LoadingScaffold(title: title, child: this);
}

class _LoadingScaffold extends StatelessWidget {
  const _LoadingScaffold({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => _FormScaffoldScope(
        title: title,
        child: child,
      );
}

/// Provides the title so [_UserForm] can build the full scaffold (with save
/// and delete actions) once data is available; while loading, a bare
/// scaffold with the same title is shown.
class _FormScaffoldScope extends StatelessWidget {
  const _FormScaffoldScope({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: Text(title)), body: child);
}

class _UserForm extends StatefulWidget {
  const _UserForm({required this.groups, required this.user});
  final List<Json> groups;
  final Json? user;

  @override
  State<_UserForm> createState() => _UserFormState();
}

class _UserFormState extends State<_UserForm> {
  static const _maxLen = 120;
  static final _loginRe = RegExp(r'^[a-zA-Z0-9_]+$');
  static final _nameRe = RegExp(r'^[\w](?!.*\s{2,}).*[\w]$');
  // Angular's Validators.email pattern.
  static final _emailRe = RegExp(
      r"^(?=.{1,254}$)(?=.{1,64}@)[a-zA-Z0-9!#$%&'*+/=?^_`{|}~-]+(?:\.[a-zA-Z0-9!#$%&'*+/=?^_`{|}~-]+)*@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$");

  final _form = GlobalKey<FormState>();
  late final _login = TextEditingController(text: widget.user?['login'] as String?);
  late final _email = TextEditingController(text: widget.user?['email'] as String?);
  late final _first = TextEditingController(text: widget.user?['name'] as String?);
  late final _last = TextEditingController(text: widget.user?['lastname'] as String?);
  final _pw = TextEditingController();
  final _pw2 = TextEditingController();
  late int? _group = _initialGroup();
  late bool _changePassword = widget.user == null ? true : widget.user!['changePassword'] == true;
  bool _showPw = false;

  bool get _isNew => widget.user == null;
  bool get _internal => _isNew || isInternalUser(widget.user);
  bool get _groupsExternal => widget.user?['externallyManagedGroups'] == true;

  int? _initialGroup() {
    final u = widget.user;
    if (u == null) return null;
    final g = _userGroups(u);
    if (g.isEmpty) return null;
    return widget.groups.any((x) => x['id'] == g.first) ? g.first : null;
  }

  @override
  void dispose() {
    for (final c in [_login, _email, _first, _last, _pw, _pw2]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _required(String? v, {RegExp? pattern, String? patternMsg}) {
    final s = v ?? '';
    if (s.isEmpty) return 'This field is required.';
    if (s.length > _maxLen) return 'This field value is too long.';
    if (pattern != null && !pattern.hasMatch(s)) return patternMsg ?? 'This field value is incorrect.';
    return null;
  }

  String? _validateEmail(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return null;
    if (s.length > _maxLen) return 'This field value is too long.';
    if (!_emailRe.hasMatch(s)) return 'Email is invalid.';
    return null;
  }

  String? _validatePw(String? v) {
    final s = v ?? '';
    if (s.isEmpty) return _isNew ? 'Password is required.' : null;
    final e = storkPasswordErrors(s);
    return e.isEmpty ? null : e.join('\n');
  }

  String? _validatePw2(String? v) {
    final s = v ?? '';
    if (s.isEmpty && _isNew) return 'Password is required.';
    if (s != _pw.text) return 'Passwords must match.';
    return null;
  }

  Future<void> _save() async {
    if (!(_form.currentState?.validate() ?? false)) return;
    final u = widget.user;
    final account = {
      'user': {
        'id': u?['id'] ?? 0,
        'login': _login.text.trim(),
        'email': _email.text.trim(),
        'name': _first.text.trim(),
        'lastname': _last.text.trim(),
        'groups': [_group],
        'authenticationMethodId': '',
        'changePassword': _changePassword,
      },
      'password': _pw.text,
    };
    final api = context.api;
    final ok = await runBusy(context, () async {
      if (_isNew) {
        await api.post('/users', body: account);
      } else {
        await api.put('/users', body: account);
      }
      return true;
    }, success: _isNew ? 'User account created' : 'User account updated');
    if (ok == true && mounted) Navigator.pop(context, true);
  }

  Future<void> _delete() async {
    if (await _deleteUser(context, widget.user!) && mounted) {
      // Pop the form and the (now stale) detail screen below it.
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    final t = Theme.of(context);
    final isMe = widget.user != null && (widget.user!['id'] as num?)?.toInt() == s.userId;
    final groupDesc = _groupsExternal
        ? "Group assignment for this user account is managed by the '${authMethodLabel(widget.user!['authenticationMethodId'])}' authentication service."
        : widget.groups.where((g) => g['id'] == _group).firstOrNull?['description'] as String?;
    const nameHint =
        'Must contain at least two word characters, and it cannot begin or end with whitespace. Only single whitespaces are allowed.';

    final form = Form(
      key: _form,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Card(
          color: t.colorScheme.surfaceContainerLow,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Text(
              _isNew
                  ? 'Specify the login, first name and last name. An email address is optional but recommended; '
                      'if provided, the user can sign in with either the login or the email. The user must belong to one '
                      'group: super-admin (full control, including user accounts), admin (everything except managing '
                      'users) or read-only (no create, update or delete actions).'
                  : _internal
                      ? 'Modify the account information or change the group. The password remains unchanged if the '
                          'password fields are left blank.'
                      : "The external authentication service '${authMethodLabel(widget.user!['authenticationMethodId'])}' "
                          'manages this user profile. It can only be modified in that service.',
              style: t.textTheme.bodySmall,
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_internal) ...[
          TextFormField(
            controller: _login,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Login *', helperText: 'Letters, digits or underscore.'),
            validator: (v) => _required(v?.trim(),
                pattern: _loginRe, patternMsg: 'Login must only contain letters, digits, or an underscore.'),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _email,
            autocorrect: false,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Email'),
            validator: _validateEmail,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _first,
            decoration: const InputDecoration(labelText: 'First name *'),
            validator: (v) => _required(v, pattern: _nameRe, patternMsg: nameHint),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _last,
            decoration: const InputDecoration(labelText: 'Last name *'),
            validator: (v) => _required(v, pattern: _nameRe, patternMsg: nameHint),
          ),
          const SizedBox(height: 12),
        ],
        DropdownButtonFormField<int>(
          initialValue: _group,
          decoration: InputDecoration(labelText: 'Group *', helperText: groupDesc, helperMaxLines: 4),
          items: [
            for (final g in widget.groups)
              DropdownMenuItem(value: (g['id'] as num).toInt(), child: Text('${g['name']}')),
          ],
          onChanged: _groupsExternal ? null : (v) => setState(() => _group = v),
          validator: (v) => v == null ? 'This field is required.' : null,
        ),
        if (_internal) ...[
          const SizedBox(height: 12),
          TextFormField(
            controller: _pw,
            obscureText: !_showPw,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: _isNew ? 'Password *' : 'New password',
              helperText: 'At least 12 characters with an uppercase and a lowercase letter, a digit and a special '
                  'or whitespace character.${_isNew ? '' : ' Leave blank to keep the current password.'}',
              helperMaxLines: 3,
              errorMaxLines: 6,
              suffixIcon: IconButton(
                tooltip: _showPw ? 'Hide' : 'Show',
                icon: Icon(_showPw ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _showPw = !_showPw),
              ),
            ),
            onChanged: (_) => setState(() {}),
            validator: _validatePw,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _pw2,
            obscureText: !_showPw,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: _isNew ? 'Repeat password *' : 'Repeat new password'),
            validator: _validatePw2,
          ),
          const SizedBox(height: 4),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _changePassword,
            onChanged: (v) => setState(() => _changePassword = v ?? false),
            title: const Text('Force password change'),
            subtitle: const Text('The user must set a new password at the next login.'),
          ),
        ],
        const SizedBox(height: 16),
        Row(children: [
          FilledButton.icon(
            onPressed: _groupsExternal ? null : _save,
            icon: const Icon(Icons.save_outlined),
            label: const Text('Save'),
          ),
          const SizedBox(width: 12),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ]),
      ]),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(_isNew ? 'New user' : 'Edit ${widget.user!['login'] ?? 'user'}'),
        actions: [
          if (!_isNew && !isMe)
            IconButton(tooltip: 'Delete user', icon: const Icon(Icons.delete_outline), onPressed: _delete),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: ContentWidth(max: 640, child: form),
      ),
    );
  }
}

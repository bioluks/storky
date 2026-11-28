import 'package:material_ui/material_ui.dart';

import '../core/background.dart';
import '../core/session.dart';
import '../ui/logo.dart';
import '../ui/nav.dart';
import 'communication_screen.dart';
import 'config_review_screen.dart';
import 'daemons_screen.dart';
import 'dashboard_screen.dart';
import 'dns_screens.dart';
import 'events_screen.dart';
import 'global_config_screen.dart';
import 'hosts_screen.dart';
import 'leases_screen.dart';
import 'login_screen.dart';
import 'machines_screen.dart';
import 'migrations_screen.dart';
import 'profile_screen.dart';
import 'settings_screen.dart';
import 'shared_networks_screen.dart';
import 'subnets_screen.dart';
import 'users_screen.dart';

/// Primary destinations (bottom bar on phones, rail on wide screens).
class _Dest {
  const _Dest(this.label, this.icon, this.selectedIcon, this.build);
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final Widget Function() build;
}

final _primary = <_Dest>[
  _Dest('Dashboard', Icons.space_dashboard_outlined, Icons.space_dashboard, () => const DashboardScreen()),
  _Dest('Leases', Icons.lan_outlined, Icons.lan, () => const LeasesScreen()),
  _Dest('Hosts', Icons.bookmark_border, Icons.bookmark, () => const HostsScreen()),
  _Dest('Subnets', Icons.account_tree_outlined, Icons.account_tree, () => const SubnetsScreen()),
  _Dest('Services', Icons.dns_outlined, Icons.dns, () => const MachinesScreen()),
];

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  int _index = 0;
  // Lazily built, then kept alive to preserve scroll/search state.
  final _built = <int, Widget>{};
  late Session _session;

  void _sessionChanged() {
    if (_session.state != SessionState.loggedIn) Background.clearWidget();
  }

  @override
  void initState() {
    super.initState();
    _session = SessionScope.read(context);
    _session.addListener(_sessionChanged);
    WidgetsBinding.instance.addObserver(this);
    // Apply background-check schedule and refresh the home widget with
    // fresh data from the foreground session.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final s = SessionScope.read(context);
      Background.configure(s);
      Background.refreshWidget(s);
    });
  }

  @override
  void dispose() {
    _session.removeListener(_sessionChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      Background.refreshWidget(SessionScope.read(context));
    }
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final pages = IndexedStack(
      index: _index,
      children: [
        for (var i = 0; i < _primary.length; i++)
          // Offstage tabs keep their FABs alive; only the visible tab may
          // take part in Hero animations, or default FAB tags collide.
          HeroMode(
            enabled: i == _index,
            child: i == _index || _built.containsKey(i) ? (_built[i] ??= _primary[i].build()) : const SizedBox.shrink(),
          ),
      ],
    );
    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _index = 0);
      },
      child: Scaffold(
        drawer: wide ? null : const AppDrawer(),
        body: wide
            ? Row(children: [
                NavigationRail(
                  extended: MediaQuery.sizeOf(context).width >= 1200,
                  selectedIndex: _index,
                  onDestinationSelected: (i) => setState(() => _index = i),
                  leading: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Builder(
                      builder: (c) => IconButton(
                        tooltip: 'Menu',
                        icon: const Icon(Icons.menu),
                        onPressed: () => showModalBottomSheet(
                          context: c,
                          isScrollControlled: true,
                          showDragHandle: true,
                          builder: (_) => const FractionallySizedBox(heightFactor: 0.85, child: AppDrawer(asSheet: true)),
                        ),
                      ),
                    ),
                  ),
                  destinations: [
                    for (final d in _primary)
                      NavigationRailDestination(icon: Icon(d.icon), selectedIcon: Icon(d.selectedIcon), label: Text(d.label)),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: pages),
              ])
            : pages,
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                selectedIndex: _index,
                onDestinationSelected: (i) => setState(() => _index = i),
                labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
                destinations: [
                  for (final d in _primary)
                    NavigationDestination(icon: Icon(d.icon), selectedIcon: Icon(d.selectedIcon), label: d.label),
                ],
              ),
      ),
    );
  }
}

/// Secondary destinations and account/server controls.
class AppDrawer extends StatelessWidget {
  const AppDrawer({super.key, this.asSheet = false});
  final bool asSheet;

  @override
  Widget build(BuildContext context) {
    final s = context.session;
    final t = Theme.of(context);
    void go(Widget page) {
      Navigator.pop(context);
      context.push(page);
    }

    final list = ListView(
      padding: EdgeInsets.zero,
      children: [
        if (!asSheet)
          DrawerHeader(
            margin: EdgeInsets.zero,
            decoration: BoxDecoration(color: t.appBarTheme.backgroundColor),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                child: const StorkyLogo(size: 44),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text('${s.user?['login'] ?? ''}', style: TextStyle(color: t.appBarTheme.foregroundColor, fontWeight: FontWeight.w700, fontSize: 17)),
                  Text(s.profile?.name ?? '', overflow: TextOverflow.ellipsis, style: TextStyle(color: t.appBarTheme.foregroundColor?.withValues(alpha: 0.85))),
                  if (s.serverVersion != null)
                    Text('Stork ${s.serverVersion}', style: TextStyle(color: t.appBarTheme.foregroundColor?.withValues(alpha: 0.7), fontSize: 12)),
                ]),
              ),
            ]),
          ),
        _ServerSwitcher(session: s),
        const Divider(),
        const _Group('DHCP'),
        _Item(Icons.hub_outlined, 'Shared networks', () => go(const SharedNetworksScreen())),
        _Item(Icons.tune, 'Global configuration', () => go(const GlobalConfigScreen())),
        _Item(Icons.move_up, 'Migrations', () => go(const MigrationsScreen())),
        const _Group('DNS'),
        _Item(Icons.language, 'Zones', () => go(const ZonesScreen())),
        _Item(Icons.swap_horiz, 'Zone transfers', () => go(const ZoneTransfersScreen())),
        const _Group('Services'),
        _Item(Icons.memory, 'Daemons', () => go(const DaemonsScreen())),
        _Item(Icons.sensors_outlined, 'Communication', () => go(const CommunicationScreen())),
        _Item(Icons.fact_check_outlined, 'Config checkers', () => go(const ConfigCheckersScreen())),
        const _Group('Monitoring'),
        _Item(Icons.event_note_outlined, 'Events', () => go(const EventsScreen())),
        const _Group('Configuration'),
        if (s.isSuperAdmin) _Item(Icons.group_outlined, 'Users', () => go(const UsersScreen())),
        _Item(Icons.settings_outlined, 'Stork settings', () => go(const StorkSettingsScreen())),
        _Item(Icons.person_outline, 'Profile', () => go(const ProfileScreen())),
        _Item(Icons.phone_android_outlined, 'App settings', () => go(const AppSettingsScreen())),
        const Divider(),
        _Item(Icons.logout, 'Log out', () async {
          Navigator.pop(context);
          await s.logout();
        }),
        const SizedBox(height: 16),
      ],
    );
    return asSheet ? list : Drawer(child: list);
  }
}

class _Group extends StatelessWidget {
  const _Group(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Text(text.toUpperCase(),
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                letterSpacing: 0.8, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.primary)),
      );
}

class _Item extends StatelessWidget {
  const _Item(this.icon, this.label, this.onTap);
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
        dense: true,
        leading: Icon(icon, size: 22),
        title: Text(label, style: const TextStyle(fontSize: 14.5)),
        onTap: onTap,
      );
}

class _ServerSwitcher extends StatelessWidget {
  const _ServerSwitcher({required this.session});
  final Session session;

  @override
  Widget build(BuildContext context) => ExpansionTile(
        leading: const Icon(Icons.dns_outlined),
        title: Text(session.profile?.name ?? 'Server', overflow: TextOverflow.ellipsis),
        subtitle: Text(session.profile?.url ?? '', overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
        shape: const Border(),
        children: [
          for (final p in session.profiles)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 32, right: 8),
              leading: Icon(p.id == session.profile?.id ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 20),
              title: Text(p.name),
              subtitle: Text('${p.username} · ${p.url}', overflow: TextOverflow.ellipsis),
              onTap: () {
                Navigator.pop(context);
                session.switchProfile(p);
              },
              trailing: PopupMenuButton<String>(
                onSelected: (v) async {
                  if (v == 'edit') {
                    Navigator.pop(context);
                    context.push(LoginScreen(editProfile: p));
                  } else if (v == 'remove') {
                    Navigator.pop(context);
                    await session.removeProfile(p);
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'edit', child: Text('Edit / re-login')),
                  PopupMenuItem(value: 'remove', child: Text('Remove')),
                ],
              ),
            ),
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.only(left: 32),
            leading: const Icon(Icons.add, size: 20),
            title: const Text('Add server'),
            onTap: () {
              Navigator.pop(context);
              context.push(const LoginScreen(addNew: true));
            },
          ),
        ],
      );
}

/// Standard app bar for primary tabs: opens the drawer on phones.
class TabAppBar extends StatelessWidget implements PreferredSizeWidget {
  const TabAppBar({super.key, required this.title, this.actions, this.bottom});
  final String title;
  final List<Widget>? actions;
  final PreferredSizeWidget? bottom;

  @override
  Size get preferredSize => Size.fromHeight(kToolbarHeight + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) => AppBar(
        title: Text(title),
        actions: actions,
        bottom: bottom,
        automaticallyImplyLeading: false,
        // Tabs have their own Scaffold nested in the Shell's; the drawer lives
        // on the Shell's Scaffold (phones only).
        leading: MediaQuery.sizeOf(context).width < 840
            ? IconButton(icon: const Icon(Icons.menu), tooltip: 'Menu', onPressed: () => _openShellDrawer(context))
            : null,
      );

  static void _openShellDrawer(BuildContext context) {
    // The drawer belongs to the Shell's scaffold (an ancestor of the tab's
    // own scaffold); walk up to find it.
    ScaffoldState? found;
    context.visitAncestorElements((e) {
      if (e is StatefulElement && e.state is ScaffoldState && (e.state as ScaffoldState).hasDrawer) {
        found = e.state as ScaffoldState;
        return false;
      }
      return true;
    });
    found?.openDrawer();
  }
}

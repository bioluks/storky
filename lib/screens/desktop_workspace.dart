import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/session.dart';
import '../ui/logo.dart';
import 'login_screen.dart';

typedef WorkspacePage = ({String label, IconData icon, WidgetBuilder builder});
typedef WorkspaceGroup = ({String label, List<WorkspacePage> pages});

class DesktopWorkspace extends StatefulWidget {
  const DesktopWorkspace({super.key, required this.groups});
  final List<WorkspaceGroup> groups;

  @override
  State<DesktopWorkspace> createState() => _DesktopWorkspaceState();
}

class _DesktopWorkspaceState extends State<DesktopWorkspace> {
  final _navigator = GlobalKey<NavigatorState>();
  late WorkspacePage _page = widget.groups.first.pages.first;

  final _routes = _WorkspaceRoutes();
  bool _switching = false;

  Future<void> _leaveDetails(VoidCallback action) async {
    if (_switching) return;
    final nav = _navigator.currentState!;
    _switching = true;
    try {
      while (nav.canPop()) {
        final previous = _routes.top;
        if (!await nav.maybePop() || !mounted || identical(previous, _routes.top)) return;
      }
      action();
    } finally {
      _switching = false;
    }
  }

  void _select(WorkspacePage page) => _leaveDetails(() {
    if (page.label == _page.label) return;
    setState(() => _page = page);
    _navigator.currentState!.pushReplacement<void, void>(_sectionRoute(page));
  });

  Route<void> _sectionRoute(WorkspacePage page) => PageRouteBuilder<void>(
    pageBuilder: (context, _, _) => page.builder(context),
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
  );

  void _open(Widget page) => _navigator.currentState!.push<void>(MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final session = context.session;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final mac = theme.platform == TargetPlatform.macOS;
    SingleActivator shortcut(LogicalKeyboardKey key) => SingleActivator(key, meta: mac, control: !mac);
    final primary = widget.groups.first.pages;
    const numbers = [LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3, LogicalKeyboardKey.digit4, LogicalKeyboardKey.digit5];
    return CallbackShortcuts(
      bindings: {
        for (var i = 0; i < primary.length; i++)
          shortcut(numbers[i]): () => _select(primary[i]),
        shortcut(LogicalKeyboardKey.comma): () => _select(widget.groups.last.pages.last),
        shortcut(LogicalKeyboardKey.bracketLeft): () => _navigator.currentState?.maybePop(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: LayoutBuilder(builder: (context, constraints) {
              final compact = constraints.maxWidth < 860;
              return Row(children: [
                SizedBox(
                  width: compact ? 62 : 208,
                  child: Material(
                    color: colors.surfaceContainerLow,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      _ServerMenu(compact: compact, session: session, open: _open, leaveDetails: _leaveDetails),
                      const Divider(),
                      Expanded(child: ListView(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                        children: [
                          for (final group in widget.groups) ...[
                            if (group.label.isNotEmpty)
                              if (compact)
                                const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Divider())
                              else
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(10, 12, 8, 4),
                                  child: Text(group.label, style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
                                ),
                            for (final page in group.pages)
                              _WorkspaceItem(page: page, compact: compact, selected: page.label == _page.label, onTap: () => _select(page)),
                          ],
                        ],
                      )),
                      const Divider(),
                      if (!compact)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 9, 12, 10),
                          child: Text('Stork ${session.serverVersion ?? ''}'.trim(), style: theme.textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
                        ),
                    ]),
                  ),
                ),
                const VerticalDivider(width: 1),
                Expanded(child: Navigator(
                  key: _navigator,
                  observers: [_routes],
                  onGenerateRoute: (_) => _sectionRoute(_page),
                )),
              ]);
            }),
          ),
        ),
      ),
    );
  }
}

class _WorkspaceRoutes extends NavigatorObserver {
  Route<dynamic>? top;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    top = topRoute;
  }
}

class _WorkspaceItem extends StatelessWidget {
  const _WorkspaceItem({required this.page, required this.compact, required this.selected, required this.onTap});
  final WorkspacePage page;
  final bool compact;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      key: ValueKey('desktop-section:${page.label}'),
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Semantics(
        label: compact ? page.label : null,
        selected: selected,
        button: true,
        child: Tooltip(
          message: compact ? page.label : '',
          excludeFromSemantics: true,
          child: Material(
            color: selected ? colors.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 34),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                  child: Row(mainAxisAlignment: compact ? MainAxisAlignment.center : MainAxisAlignment.start, children: [
                    Icon(page.icon, size: 17, color: selected ? colors.primary : colors.onSurfaceVariant),
                    if (!compact) ...[
                      const SizedBox(width: 8),
                      Flexible(child: Text(page.label, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(
                        color: selected ? colors.onPrimaryContainer : colors.onSurface,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      ))),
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

class _ServerMenu extends StatelessWidget {
  const _ServerMenu({required this.compact, required this.session, required this.open, required this.leaveDetails});
  final bool compact;
  final Session session;
  final ValueChanged<Widget> open;
  final ValueChanged<VoidCallback> leaveDetails;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(8),
    child: PopupMenuButton<VoidCallback>(
      tooltip: 'Switch or manage servers',
      onSelected: leaveDetails,
      itemBuilder: (context) => [
        for (final p in session.profiles)
          CheckedPopupMenuItem<VoidCallback>(
            value: () => session.switchProfile(p),
            checked: p.id == session.profile?.id,
            child: Text(p.name),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(value: () => open(const LoginScreen(addNew: true)), child: const Text('Add server…')),
        if (session.profile case final profile?) ...[
          PopupMenuItem(value: () => open(LoginScreen(editProfile: profile)), child: const Text('Edit active server…')),
          PopupMenuItem(value: () async {
            final remove = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
              title: const Text('Remove server?'),
              content: Text('Remove ${profile.name} and its saved credentials from this device?'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
                FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Remove')),
              ],
            ));
            if (remove == true) await session.removeProfile(profile);
          }, child: const Text('Remove active server…')),
        ],
        const PopupMenuDivider(),
        PopupMenuItem(value: session.logout, child: const Text('Log out')),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: Row(mainAxisAlignment: compact ? MainAxisAlignment.center : MainAxisAlignment.start, children: [
          const StorkyLogo(size: 26),
          if (!compact) ...[
            const SizedBox(width: 8),
            Expanded(child: Text(session.profile?.name ?? 'Storky', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))),
            const Icon(Icons.unfold_more, size: 16),
          ],
        ]),
      ),
    ),
  );
}

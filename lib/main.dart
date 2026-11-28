import 'package:material_ui/material_ui.dart';

import 'core/background.dart';
import 'core/session.dart';
import 'core/store.dart';
import 'screens/app_lock.dart';
import 'screens/login_screen.dart';
import 'screens/shell.dart';
import 'ui/desktop.dart';
import 'ui/logo.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final session = Session(Store.instance);
  await Background.init();
  runApp(StorkyApp(session: session));
  await session.start();
}

class StorkyApp extends StatelessWidget {
  const StorkyApp({super.key, required this.session});
  final Session session;

  @override
  Widget build(BuildContext context) => SessionScope(
        session: session,
        child: ListenableBuilder(
          listenable: session,
          builder: (context, _) => MaterialApp(
            title: 'Storky',
            debugShowCheckedModeBanner: false,
            scrollBehavior: const DesktopScrollBehavior(),
            theme: storkTheme(Brightness.light),
            darkTheme: storkTheme(Brightness.dark),
            themeMode: switch (session.prefs.themeMode) {
              'light' => ThemeMode.light,
              'dark' => ThemeMode.dark,
              _ => ThemeMode.system,
            },
            builder: (context, child) => AppLock(child: child!),
            home: switch (session.state) {
              SessionState.starting => const _Splash(),
              SessionState.needsLogin => const LoginScreen(),
              // Key by profile so switching servers rebuilds every screen.
              SessionState.loggedIn => Shell(key: ValueKey(session.profile?.id)),
            },
          ),
        ),
      );
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) => const Scaffold(
        body: Center(child: StorkyLogo(size: 96)),
      );
}

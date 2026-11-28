// Live smoke test against a real Stork server.
//
// Run only on a disposable Android emulator with a dedicated test account:
// this clears Storky's saved profiles and compiles credentials into a test APK.
// Never distribute that APK or publish the resulting screenshots.
//
//   .flutter/bin/flutter drive -d <emulator> \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/smoke_test.dart --dart-define-from-file=<local-json>
//
// The JSON provides STORK_URL, STORK_USER, and STORK_PASS.
// Screenshots stay under build/screenshots.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:storky/core/session.dart';
import 'package:storky/core/store.dart';
import 'package:storky/main.dart';

const _url = String.fromEnvironment('STORK_URL');
const _user = String.fromEnvironment('STORK_USER');
const _pass = String.fromEnvironment('STORK_PASS');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('log in and open every screen', (tester) async {
    expect(_url.isNotEmpty && _user.isNotEmpty && _pass.isNotEmpty, isTrue,
        reason: 'pass STORK_URL/STORK_USER/STORK_PASS via --dart-define');

    // Start from a clean state.
    final store = Store.instance;
    for (final p in await store.profiles()) {
      await store.deleteProfileData(p.id);
    }
    await store.saveProfiles([]);
    await store.savePrefs(AppPrefs());

    final session = Session(store);
    await tester.pumpWidget(StorkyApp(session: session));
    await session.start();
    await settle(tester);
    await binding.convertFlutterSurfaceToImage();

    var shot = 0;
    Future<void> snap(String name) async {
      await settle(tester);
      expectNoErrors(tester);
      await binding.takeScreenshot('${(shot++).toString().padLeft(2, '0')}-$name');
    }

    await snap('login');
    await tester.enterText(find.widgetWithText(TextFormField, 'Stork server URL'), _url);
    await tester.enterText(find.widgetWithText(TextFormField, 'Username/Email'), _user);
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), _pass);
    await tester.enterText(find.widgetWithText(TextFormField, 'Display name (optional)'), 'Dreamscape');
    await tester.tap(find.text('Log in'));
    await settle(tester, seconds: 8);
    expect(session.state, SessionState.loggedIn, reason: session.lastError);
    await snap('dashboard');
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await snap('dashboard-scrolled');

    for (final tab in ['Leases', 'Hosts', 'Subnets', 'Services']) {
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(tab)));
      await snap(tab.toLowerCase());
      // Open the first list entry's detail page, if any.
      final tiles = find.descendant(of: find.byType(Scrollable).last, matching: find.byType(ListTile));
      if (tiles.evaluate().isNotEmpty) {
        await tester.tap(tiles.first);
        await snap('${tab.toLowerCase()}-detail');
        await tester.pageBack();
        await settle(tester);
      }
    }

    // Every drawer destination.
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Dashboard')));
    await settle(tester);
    const drawerItems = [
      'Shared networks', 'Global configuration', 'Migrations', 'Zones', 'Zone transfers',
      'Daemons', 'Communication', 'Config checkers', 'Events', 'Users', 'Stork settings',
      'Profile', 'App settings',
    ];
    for (final item in drawerItems) {
      await tester.tap(find.byTooltip('Menu').first);
      await settle(tester);
      final entry = find.descendant(of: find.byType(Drawer), matching: find.text(item));
      await tester.scrollUntilVisible(entry, 120, scrollable: find.descendant(of: find.byType(Drawer), matching: find.byType(Scrollable)).first);
      await settle(tester, seconds: 1);
      await tester.ensureVisible(entry);
      await settle(tester, seconds: 1);
      await tester.tap(entry);
      await snap(item.toLowerCase().replaceAll(' ', '-'));
      await tester.pageBack();
      await settle(tester);
    }

    // Persistence: a fresh Session must log in from the keystore alone.
    final restored = Session(store);
    await restored.start();
    expect(restored.state, SessionState.loggedIn, reason: restored.lastError);
  });
}

/// pumpAndSettle can hang on progress indicators; pump for a bounded time.
Future<void> settle(WidgetTester tester, {int seconds = 4}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
    if (!tester.binding.hasScheduledFrame && find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.byType(CircularProgressIndicator).evaluate().isEmpty) return;
    }
  }
}

void expectNoErrors(WidgetTester tester) {
  final ex = tester.takeException();
  expect(ex, isNull, reason: '$ex');
  expect(find.byType(ErrorWidget), findsNothing);
}

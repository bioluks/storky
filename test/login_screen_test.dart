import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:storky/core/session.dart';
import 'package:storky/core/store.dart';
import 'package:storky/screens/login_screen.dart';
import 'package:storky/ui/theme.dart';

void main() {
  testWidgets('desktop sign-in stays still when the form fits', (tester) async {
    await showDesktopLogin(tester, const Size(800, 600));
    final button = find.widgetWithText(FilledButton, 'Log in');
    expect(button.hitTestable(), findsOneWidget);
    final before = tester.getCenter(button);

    await wheelDown(tester);

    expect(find.byType(Scrollbar), findsNothing);
    expect(tester.getCenter(button), before);
  });

  testWidgets('short desktop windows can scroll to the sign-in button', (
    tester,
  ) async {
    await showDesktopLogin(tester, const Size(650, 320));
    final button = find.widgetWithText(FilledButton, 'Log in');
    expect(button.hitTestable(), findsNothing);

    await wheelDown(tester);

    expect(button.hitTestable(), findsOneWidget);
    expect(find.byType(Scrollbar), findsNothing);
  });
}

Future<void> showDesktopLogin(WidgetTester tester, Size size) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    SessionScope(
      session: Session(Store.instance),
      child: MaterialApp(
        theme: storkTheme(Brightness.light).copyWith(platform: TargetPlatform.macOS),
        home: const LoginScreen(),
      ),
    ),
  );
}

Future<void> wheelDown(WidgetTester tester) async {
  await tester.sendEventToBinding(
    PointerScrollEvent(
      position: tester.getCenter(find.byType(SingleChildScrollView)),
      scrollDelta: const Offset(0, 400),
    ),
  );
  await tester.pumpAndSettle();
}

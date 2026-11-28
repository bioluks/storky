import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:storky/api/stork_api.dart';
import 'package:storky/core/session.dart';
import 'package:storky/core/store.dart';
import 'package:storky/main.dart';

void main() {
  testWidgets('desktop lease details keep the sidebar and support keyboard back', (tester) async {
    await _showApp(tester, TargetPlatform.macOS, const Size(1100, 720));
    final pool = find.ancestor(of: find.text('DHCPv4 statistics'), matching: find.byType(Card));
    final services = find.ancestor(of: find.text('DHCP service status'), matching: find.byType(Card));
    expect(tester.getTopLeft(pool).dy, tester.getTopLeft(services).dy);
    expect(tester.getTopLeft(services).dx, greaterThan(tester.getTopLeft(pool).dx));
    expect(find.byType(NavigationBar), findsNothing);

    await _command(tester, LogicalKeyboardKey.digit2, LogicalKeyboardKey.metaLeft);
    expect(find.text('Client identifier'), findsOneWidget);
    await tester.tap(find.byTooltip('Filter and sort'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('192.0.2.10'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Switch or manage servers'), findsOneWidget);
    expect(find.text('Lease database'), findsNothing);

    await _command(tester, LogicalKeyboardKey.bracketLeft, LogicalKeyboardKey.metaLeft);
    expect(find.text('192.0.2.10'), findsOneWidget);
    expect(find.text('Lease database'), findsOneWidget);

    await tester.tap(find.text('192.0.2.10'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hosts'));
    await tester.pumpAndSettle();
    expect(find.text('Reserved addresses'), findsOneWidget);
    expect(find.text('Lease database'), findsNothing);
  });

  testWidgets('a narrow desktop window uses a compact sidebar and readable lease rows', (tester) async {
    await _showApp(tester, TargetPlatform.windows, const Size(650, 600));
    await _command(tester, LogicalKeyboardKey.digit2, LogicalKeyboardKey.controlLeft);
    expect(find.byType(NavigationBar), findsNothing);
    final sidebarEntry = find.byKey(const ValueKey('desktop-section:Leases'));
    expect(sidebarEntry.hitTestable(), findsOneWidget);
    expect(find.descendant(of: sidebarEntry, matching: find.text('Leases')), findsNothing);
    expect(find.text('Client identifier'), findsNothing);
    expect(find.text('192.0.2.10').hitTestable(), findsOneWidget);
  });

  testWidgets('a phone keeps the bottom tabs and phone lease rows', (tester) async {
    await _showApp(tester, TargetPlatform.android, const Size(430, 780));
    final tabs = find.byType(NavigationBar);
    expect(tabs, findsOneWidget);
    await tester.tap(find.descendant(of: tabs, matching: find.text('Leases')));
    await tester.pumpAndSettle();
    expect(find.text('192.0.2.10').hitTestable(), findsOneWidget);
    expect(find.text('Client identifier'), findsNothing);
    expect(find.byTooltip('Menu'), findsOneWidget);
  });
}

Future<void> _showApp(WidgetTester tester, TargetPlatform platform, Size size) async {
  debugDefaultTargetPlatformOverride = platform;
  await tester.binding.setSurfaceSize(size);
  addTearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    await tester.binding.setSurfaceSize(null);
  });
  final session = _TestSession();
  addTearDown(session.api.close);
  await tester.pumpWidget(StorkyApp(session: session));
  await tester.pumpAndSettle();
}

Future<void> _command(WidgetTester tester, LogicalKeyboardKey key, LogicalKeyboardKey modifier) async {
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(modifier);
  await tester.pumpAndSettle();
}

class _TestSession extends Session {
  _TestSession() : super(Store.instance) {
    state = SessionState.loggedIn;
    user = {'groups': [3]};
  }

  @override
  final api = StorkApi(Uri.parse('https://stork.example'), client: MockClient((request) async {
    final response = switch (request.url.path) {
      '/api/machines/unauthorized/count' => 0,
      '/api/overview' => {
        'dhcpDaemons': [
          {'id': 1, 'name': 'dhcp4', 'active': true, 'version': '3.0.5', 'machineLabel': 'kea'},
        ],
        'dhcp4Stats': {'assignedAddresses': 14, 'totalAddresses': 100},
      },
      '/api/lease-list' => {
        'total': 1,
        'items': [
          {'ipAddress': '192.0.2.10', 'hostname': 'workstation', 'hwAddress': '02:00:00:00:00:01'},
        ],
      },
      _ => {'items': [], 'total': 0},
    };
    return http.Response(jsonEncode(response), 200);
  }));
}

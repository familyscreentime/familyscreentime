import 'dart:io';

import 'package:family_screen_time/src/controller.dart';
import 'package:family_screen_time/src/store.dart';
import 'package:family_screen_time/src/ui/permissions.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const channel = MethodChannel('org.familyscreentime/platform');

  testWidgets('protection is turned off here, after a confirmation', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    var admin = true;
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'permissionStatus') return {'deviceAdmin': admin};
          if (call.method == 'disableDeviceAdmin') admin = false;
          return null;
        });
    final dir = Directory.systemTemp.createTempSync('fst');
    addTearDown(() => dir.deleteSync(recursive: true));
    final c = AppController(
      LocalStore(dir),
      const AppSettings(deviceId: 'd', language: 'fr', childId: 'emma'),
      const FamilyData(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: PermissionsView(controller: c)),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Désactiver'), findsOneWidget);
    await tester.ensureVisible(find.text('Désactiver'));
    await tester.tap(find.text('Désactiver'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // The dialog's own button.
    expect(find.text('Désactiver'), findsNWidgets(2));
    await tester.tap(find.text('Désactiver').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls, contains('disableDeviceAdmin'));
    expect(find.text('Désactiver'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('accessibility is explained and agreed to before it opens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final opened = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'permissionStatus') return <String, bool>{};
          if (call.method == 'openPermissionSettings') {
            opened.add((call.arguments as Map<Object?, Object?>)['kind']);
          }
          return null;
        });
    final dir = Directory.systemTemp.createTempSync('fst');
    addTearDown(() => dir.deleteSync(recursive: true));
    final c = AppController(
      LocalStore(dir),
      const AppSettings(deviceId: 'd', language: 'fr', childId: 'emma'),
      const FamilyData(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: PermissionsView(controller: c)),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Activer').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.textContaining('jamais à l\'éditeur ni à des tiers'),
      findsOneWidget,
    );
    await tester.tap(find.text('Refuser'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(opened, isEmpty);

    await tester.tap(find.text('Activer').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Accepter et activer'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(opened, ['accessibility']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a service stopped by Android, and Xiaomi\'s autostart', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final opened = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'permissionStatus') {
            return {
              'accessibility': false,
              'accessibilityStopped': true,
              'autostart': false,
            };
          }
          if (call.method == 'openPermissionSettings') {
            opened.add((call.arguments as Map<Object?, Object?>)['kind']);
          }
          return null;
        });
    final dir = Directory.systemTemp.createTempSync('fst');
    addTearDown(() => dir.deleteSync(recursive: true));
    final c = AppController(
      LocalStore(dir),
      const AppSettings(deviceId: 'd', language: 'fr', childId: 'emma'),
      const FamilyData(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: PermissionsView(controller: c)),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('arrêtée par Android'), findsOneWidget);
    expect(find.text('Démarrage automatique'), findsOneWidget);
    // Straight to the settings: it was agreed to already.
    await tester.tap(find.text('Relancer'));
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);
    expect(opened, ['accessibility']);
    expect(await missingRequiredPermission(c), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the diagnostic log is shared from parent mode only', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final shared = <Object?>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'permissionStatus') return <String, bool>{};
          if (call.method == 'diagnostics') return '/cache/exports/diag.txt';
          if (call.method == 'shareFile') {
            shared.add((call.arguments as Map<Object?, Object?>)['path']);
            return true;
          }
          return null;
        });
    final dir = Directory.systemTemp.createTempSync('fst');
    addTearDown(() => dir.deleteSync(recursive: true));
    final c = AppController(
      LocalStore(dir),
      const AppSettings(deviceId: 'd', language: 'fr', childId: 'emma'),
      const FamilyData(),
    );
    Future<void> show() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: PermissionsView(controller: c)),
          ),
        ),
      );
      await tester.pump();
    }

    await show();
    expect(find.text('Partager le journal de diagnostic'), findsNothing);

    c.enterParentMode();
    await tester.pumpWidget(const SizedBox());
    await show();
    final button = find.text('Partager le journal de diagnostic');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(shared, ['/cache/exports/diag.txt']);
    c.leaveParentMode();
    await tester.pumpWidget(const SizedBox());
  });
}

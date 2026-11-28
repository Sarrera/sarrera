// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/presentation/login_screen.dart';
import 'package:frontend/main.dart';

void main() {
  testWidgets('LoginScreen allows typing admin password and shows User, Password, and API Key together in User tab',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: LoginScreen(),
        ),
      ),
    );
    await tester.pump();

    // 1. Admin tab is active by default and password field accepts text input
    final adminPassField = find.byKey(const ValueKey('admin_password_field'));
    expect(adminPassField, findsOneWidget);
    await tester.enterText(adminPassField, 'SuperSecretAdmin123');
    await tester.pump();
    expect(
      tester.widget<TextField>(adminPassField).controller?.text,
      equals('SuperSecretAdmin123'),
    );

    // 2. Switch to Usuario / Dev tab
    await tester.tap(find.text('Usuario / Dev'));
    await tester.pump();

    // All three fields (Username, Password, Virtual API Key) are visible simultaneously without toggling
    final devUserField = find.byKey(const ValueKey('dev_username_field'));
    final devPassField = find.byKey(const ValueKey('dev_password_field'));
    final devKeyField = find.byKey(const ValueKey('dev_apikey_field'));

    expect(devUserField, findsOneWidget);
    expect(devPassField, findsOneWidget);
    expect(devKeyField, findsOneWidget);

    await tester.enterText(devKeyField, 'sk-test-key-12345');
    await tester.pump();
    expect(
      tester.widget<TextField>(devKeyField).controller?.text,
      equals('sk-test-key-12345'),
    );

    // 3. Switch back to Administrador tab and verify password field still works
    await tester.tap(find.text('Administrador'));
    await tester.pump();
    final adminPassFieldAfter = find.byKey(const ValueKey('admin_password_field'));
    await tester.enterText(adminPassFieldAfter, 'NewAdminPass456');
    await tester.pump();
    expect(
      tester.widget<TextField>(adminPassFieldAfter).controller?.text,
      equals('NewAdminPass456'),
    );
  });
}

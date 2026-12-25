import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/theme/wisteria_theme.dart';
import 'package:wisteria/features/workspace/privacy_policy_viewer_page.dart';
import 'package:wisteria/features/workspace/settings_page.dart';

void main() {
  test('Privacy Policy asset file exists and matches README/viewer path', () {
    final file = File(PrivacyPolicyViewerPage.defaultAssetPath);
    expect(file.existsSync(), isTrue);
    expect(file.lengthSync(), greaterThan(0));
    final readme = File('README.md').readAsStringSync();
    expect(readme, contains('assets/policy/Wisteria_Privacy_Policy.pdf'));
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('assets/policy/Wisteria_Privacy_Policy.pdf'));
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'Settings shows Privacy & Legal section and opens viewer in $brightness',
      (tester) async {
        final db = WisteriaDatabase(NativeDatabase.memory());
        addTearDown(db.close);

        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: buildWisteriaTheme(brightness: brightness),
            home: SettingsPage(database: db),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Privacy & Legal'), findsOneWidget);
        expect(find.text('Privacy Policy'), findsOneWidget);
        expect(
          find.text('Learn how Wisteria handles and protects your information.'),
          findsOneWidget,
        );
        // Security & Account also uses a navigation chevron; verify the
        // Privacy Policy row specifically displays its chevron.
        expect(
          find.descendant(
            of: find.ancestor(
              of: find.text('Privacy Policy'),
              matching: find.byType(Row),
            ).first,
            matching: find.byIcon(Icons.chevron_right_rounded),
          ),
          findsOneWidget,
        );

        await tester.ensureVisible(find.text('Privacy Policy'));
        await tester.tap(find.text('Privacy Policy'));
        // Advance past the route transition without blocking on native PDFium.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(PrivacyPolicyViewerPage), findsOneWidget);
        expect(find.text('Bundled Offline Document'), findsOneWidget);
        expect(find.text('Back to Settings'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('Back to Settings'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(SettingsPage), findsOneWidget);
      },
    );
  }

  testWidgets('Privacy Policy viewer handles missing asset cleanly', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (_) async => null);
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));

    await tester.binding.setSurfaceSize(const Size(1024, 768));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildWisteriaTheme(brightness: Brightness.dark),
        home: const PrivacyPolicyViewerPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Privacy Policy Unavailable'), findsOneWidget);
    expect(
      find.textContaining(PrivacyPolicyViewerPage.defaultAssetPath),
      findsOneWidget,
    );
    expect(find.text('Back to Settings'), findsNWidgets(2));
  });

  testWidgets('Privacy Policy viewer handles empty asset cleanly', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
      'flutter/assets',
      (_) async => ByteData(0),
    );
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildWisteriaTheme(brightness: Brightness.light),
        home: const PrivacyPolicyViewerPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Privacy Policy Unavailable'), findsOneWidget);
    expect(
      find.text('The bundled Privacy Policy document is empty.'),
      findsOneWidget,
    );
  });
}

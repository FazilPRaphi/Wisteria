import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wisteria/features/patients/patient_details_page.dart';
import 'package:wisteria/features/workspace/workspace_shell.dart';

import 'examination_archive_test.dart' as archive;
import 'patient_analytics_test.dart' as analytics;

// On Windows an unclaimed overlay node makes the native AXTree reject the
// update. Check the same parent/child identifiers before engine serialization.
void checkOverlayParents(
  WidgetTester tester,
  String target, {
  bool visible = true,
}) {
  final parents = <Object>{};
  final children = <Object>{};
  bool collect(SemanticsNode node) {
    if (node.traversalParentIdentifier case final parent?) parents.add(parent);
    if (node.traversalChildIdentifier case final child?) children.add(child);
    node.visitChildren(collect);
    return true;
  }

  collect(
    tester.binding.renderViews.single.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  if (visible) {
    expect(children, isNotEmpty, reason: 'No visible tooltip for $target');
  }
  expect(
    children.difference(parents),
    isEmpty,
    reason: 'Orphaned tooltip on $target',
  );
}

Future<TestGesture> createMouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer();
  addTearDown(mouse.removePointer);
  return mouse;
}

Future<void> hover(
  WidgetTester tester,
  List<Finder> targets, {
  TestGesture? pointer,
}) async {
  final mouse = pointer ?? await createMouse(tester);
  for (final target in targets) {
    await mouse.moveTo(tester.getCenter(target));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    checkOverlayParents(tester, target.toString());
  }
}

void main() {
  testWidgets('Workspace arrows and page changes preserve overlay links', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1520, 930));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final db = await archive.archive(count: 5);
    await tester.pumpWidget(MaterialApp(home: WorkspaceShell(database: db)));
    await tester.pumpAndSettle();
    final next = find.byTooltip('Next interface');
    final previous = find.byTooltip('Previous interface');
    await hover(tester, [previous, next]);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Doctor Profile'), findsOneWidget);
    await tester.tap(previous);
    await tester.pumpAndSettle();
    checkOverlayParents(tester, 'workspace', visible: false);
    // Unsubscribe from the workspace profile stream before Drift closes.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(Duration.zero);
  });

  testWidgets(
    'Back navigation with live tooltips keeps parents during transitions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1520, 930));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final db = await archive.archive(count: 5);
      await tester.pumpWidget(
        MaterialApp(
          home: PatientDetailsPage(database: db, patientId: 'p'),
        ),
      );
      await tester.pumpAndSettle();
      final mouse = await createMouse(tester);
      for (final (key, anchor) in [
        (
          'card_examination_records',
          find.descendant(of: archive.record(0), matching: find.text('NORMAL')),
        ),
        ('card_patient_analytics', analytics.byKey('point-exam-0')),
      ]) {
        await tester.tap(find.byKey(Key(key)));
        await tester.pumpAndSettle();
        final navigator = Navigator.of(tester.element(anchor));
        await hover(tester, [anchor], pointer: mouse);
        navigator.pop();
        for (var i = 0; i < 16; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          checkOverlayParents(tester, 'returning from $key', visible: false);
        }
        await tester.pumpAndSettle();
      }
    },
  );
  testWidgets('Archive cells retain tooltip accessibility parents on hover', (
    tester,
  ) async {
    await archive.renderArchive(tester, await archive.archive(count: 5));
    final row = archive.record(0);
    await hover(tester, [
      for (final label in [
        'exam-0',
        'Chest X-Ray',
        'NORMAL',
        'Pneumonia ResNet18',
      ])
        find.descendant(of: row, matching: find.text(label)),
      find.descendant(of: row, matching: find.byTooltip('Open examination')),
      find.descendant(of: row, matching: find.byTooltip('Record actions')),
    ]);
  });
  testWidgets(
    'Analytics points and rows retain tooltip accessibility parents on hover',
    (tester) async {
      await analytics.showPage(tester, await analytics.records());
      final mouse = await createMouse(tester);
      await hover(tester, [
        analytics.byKey('point-0'),
        analytics.byKey('point-1'),
      ], pointer: mouse);
      await tester.tap(find.text('View full history'));
      await tester.pumpAndSettle();
      await hover(tester, [
        find.descendant(
          of: analytics.byKey('exam-0'),
          matching: find.text('Class A'),
        ),
      ], pointer: mouse);
    },
  );
}

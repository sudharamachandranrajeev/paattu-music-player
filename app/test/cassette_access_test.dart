import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/ui/settings_page.dart';

void main() {
  testWidgets('only a tap opens special access, and resume checks grant and revocation', (tester) async {
    var granted = false;
    var launches = 0;
    Future<bool> access({required bool open}) async {
      if (!open) return granted;
      launches++;
      return true;
    }

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SizedBox(
      width: 320,
      child: CassetteAccessTile(access: access),
    ))));
    await tester.pumpAndSettle();
    expect(launches, 0);
    await tester.tap(find.text('Set up background access'));
    await tester.pumpAndSettle();
    expect(launches, 1);
    for (final allowed in [true, false]) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      granted = allowed;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text(allowed ? 'Background access allowed' : 'Set up background access'), findsOneWidget);
      expect(launches, 1);
    }
  });
}

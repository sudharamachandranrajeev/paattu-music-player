import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paattu/src/ui/settings_page.dart';

void main() {
  testWidgets('all lock themes selectable on a narrow screen with large text', (tester) async {
    var choice = 'system';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.linear(1.45)),
      child: Center(child: SizedBox(width: 320, child: SingleChildScrollView(
        child: StatefulBuilder(builder: (context, setState) => LockThemePicker(
          selected: choice, onChanged: (id) => setState(() => choice = id),
        )),
      ))),
    ))));
    for (final (id, name) in const [
      ('pocket', 'Pocket Tape'), ('schematic', 'Schematic'), ('vinyl', 'Vinyl'),
      ('silver', 'Silver cassette'), ('graphite', 'Graphite cassette'), ('system', 'Android only'),
    ]) {
      final tile = find.text(name);
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(choice, id);
      expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('last wake can be checked locally without opening system settings', (tester) async {
    var status = 'waiting';
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ListView(children: [
      SizedBox(width: 320, child: CassetteAccessTile(
        access: ({required bool open}) async {
          expect(open, isFalse);
          return true;
        },
        status: () async => status,
      )),
    ]))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Waiting for a wake'), findsOneWidget);
    for (final entry in {'requested': 'did not get focus', 'shown': 'received focus', 'unlocked': 'No active lock screen'}.entries) {
      status = entry.key;
      await tester.tap(find.byTooltip('Check last wake'));
      await tester.pumpAndSettle();
      expect(find.textContaining(entry.value), findsOneWidget);
    }
  });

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

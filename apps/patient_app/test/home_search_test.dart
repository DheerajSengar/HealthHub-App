import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/features/home/home_search.dart';
import 'package:patient_app/features/home/recent_searches.dart';

import 'app_harness.dart';

final _field = find.byKey(const Key('home-search-field'));
final _panel = find.byKey(const Key('home-search-panel'));

Finder _inPanel(Finder f) => find.descendant(of: _panel, matching: f);

/// Text of every plain or rich Text in the panel, so bold-highlighted matches still read as one string.
Finder _panelText(String s) => find.descendant(of: _panel, matching: find.textContaining(s, findRichText: true));

void main() {
  group('recent search list', () {
    test('newest first, each term once ignoring case, at most 8, too-short terms ignored', () {
      var l = <String>[];
      l = withSearch(l, 'Cardiology');
      l = withSearch(l, 'asha');
      l = withSearch(l, 'CARDIOLOGY');
      expect(l, ['CARDIOLOGY', 'asha']);
      expect(withSearch(l, ' a '), l, reason: 'one letter is not worth remembering');
      for (var i = 0; i < 12; i++) {
        l = withSearch(l, 'term $i');
      }
      expect(l.length, maxRecentSearches);
      expect(l.first, 'term 11');
    });

    test('while typing, only earlier searches that contain the words (and are not the same words) are offered', () {
      const recent = ['Cardiology', 'Dr. Asha Rao', 'Dermatology'];
      expect(matchRecent(recent, 'car'), ['Cardiology']);
      expect(matchRecent(recent, 'cardiology'), isEmpty);
      expect(matchRecent(recent, ''), recent);
    });
  });

  group('Home search box', () {
    testWidgets('empty box: a hint only (no speciality chips); nothing recent yet', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await tester.tap(_field);
      await tester.pumpAndSettle();

      expect(_panel, findsOneWidget);
      expect(_panelText('Type a doctor or speciality.'), findsOneWidget);
      expect(_panelText('POPULAR'), findsNothing);
      expect(_inPanel(find.byType(ActionChip)), findsNothing);
      expect(_panelText('RECENT SEARCHES'), findsNothing);
    });

    testWidgets('typing shows matches at once, with doctors, specialities and a "Search for" row', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await tester.tap(_field);
      await tester.pumpAndSettle();
      await tester.enterText(_field, 'car');
      await tester.pump();

      expect(_panelText('Vikram Shah'), findsOneWidget, reason: 'matched by speciality "Cardiology"');
      expect(_panelText('Asha Rao'), findsNothing);
      expect(_panelText('1 doctor'), findsOneWidget);
      expect(_inPanel(find.text('Search for "car"')), findsOneWidget);

      await tester.enterText(_field, 'zzz');
      await tester.pump();
      expect(_panelText('No doctor matches "zzz".'), findsOneWidget);
      expect(_inPanel(find.text('Search for "zzz"')), findsOneWidget);
    });

    testWidgets('searching remembers the words; they come back, and match, the next time', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await tester.tap(_field);
      await tester.pumpAndSettle();
      await tester.enterText(_field, 'cardio');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Find a doctor'), findsWidgets, reason: 'the full Doctors list opened');
      expect(find.widgetWithText(TextField, 'cardio'), findsOneWidget, reason: 'with the same words');

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(_panel, findsNothing, reason: 'the box lost focus when the list opened');
      expect(h.store.data.values.any((v) => v.contains('cardio')), isTrue, reason: 'saved on the phone');

      await tester.tap(_field);
      await tester.enterText(_field, '');
      await tester.pumpAndSettle();
      expect(_panelText('RECENT SEARCHES'), findsOneWidget);
      expect(_panelText('cardio'), findsWidgets);

      // Typing part of it brings the earlier search down under the box.
      await tester.enterText(_field, 'car');
      await tester.pump();
      expect(_inPanel(find.byIcon(Icons.history)), findsOneWidget);
    });

    testWidgets('a recent search can be removed, or all of them cleared', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await tester.tap(_field);
      await tester.pumpAndSettle();
      for (final w in ['alpha', 'beta']) {
        await tester.enterText(_field, w);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(_field);
        await tester.enterText(_field, '');
        await tester.pumpAndSettle();
      }
      expect(_inPanel(find.byIcon(Icons.history)), findsNWidgets(2));

      await tester.tap(find.byTooltip('Remove "beta" from recent searches'));
      await tester.pumpAndSettle();
      expect(_inPanel(find.byIcon(Icons.history)), findsOneWidget);

      await tester.tap(_inPanel(find.text('Clear all')));
      await tester.pumpAndSettle();
      expect(_inPanel(find.byIcon(Icons.history)), findsNothing);
      expect(_panel, findsOneWidget, reason: 'the box keeps focus while the list is edited');
    });

    testWidgets('tapping a doctor opens booking and remembers the name', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await tester.tap(_field);
      await tester.pumpAndSettle();
      await tester.enterText(_field, 'vik');
      await tester.pump();
      await tester.tap(_panelText('Vikram Shah'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Vikram Shah'), findsWidgets);
      expect(h.store.data.values.any((v) => v.contains('Dr. Vikram Shah')), isTrue);
    });
  });
}


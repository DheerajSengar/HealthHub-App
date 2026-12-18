import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/token_store.dart';
import 'package:patient_app/features/assistant/assistant_models.dart';
import 'package:patient_app/features/assistant/assistant_page.dart';
import 'package:patient_app/features/assistant/assistant_repository.dart';

import 'app_harness.dart';
import 'helpers.dart';

Future<void> openChat(WidgetTester tester) async {
  await tester.tap(find.byType(AssistantBubble));
  await tester.pumpAndSettle();
}

Future<void> ask(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField).last, text);
  await tester.tap(find.byTooltip('Send'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the bubble floats bottom-right on every tab and opens the chat as its own page', (tester) async {
    final h = Harness();
    await h.pump(tester);
    for (final tab in ['Home', 'Doctors', 'Visits', 'My health', 'Profile']) {
      await openTab(tester, tab);
      expect(find.byType(AssistantBubble), findsOneWidget, reason: tab);
      final center = tester.getCenter(find.byType(AssistantBubble));
      expect(center.dx, greaterThan(700), reason: tab);
      expect(center.dy, greaterThan(1900), reason: tab);
    }
    await openTab(tester, 'My health');
    final add = find.descendant(of: find.byType(FloatingActionButton), matching: find.byIcon(Icons.add));
    expect(tester.getRect(find.byType(AssistantBubble)).overlaps(tester.getRect(add)), isFalse);

    await openChat(tester);
    expect(find.text('Health assistant'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    await goBack(tester);
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets('a question shows its answer, where it came from and the unreviewed notice', (tester) async {
    final h = Harness();
    await h.pump(tester);
    await openChat(tester);
    expect(find.textContaining('has not been checked by a doctor'), findsOneWidget);
    await ask(tester, 'I have a fever');
    expect(find.text('I have a fever'), findsOneWidget);
    expect(find.textContaining('Rest and drink fluids'), findsOneWidget);
    expect(find.text('From our health guide: Fever in adults'), findsOneWidget);

    await tester.tap(find.byTooltip('Helpful'));
    await tester.pumpAndSettle();
    expect(h.assistant.ratings.single.$2, isTrue);
    await tester.tap(find.text('Book a doctor'));
    await tester.pumpAndSettle();
    expect(find.text('Dr. Asha Rao'), findsOneWidget);
  });

  testWidgets('a suggestion or a related topic can be tapped instead of typed', (tester) async {
    final h = Harness();
    await h.pump(tester);
    await openChat(tester);
    await tester.tap(find.text('First aid for a burn'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ActionChip, 'Dengue'));
    await tester.pumpAndSettle();
    expect(h.assistant.sent.map((s) => s.text), ['First aid for a burn', 'Dengue']);
    expect(h.assistant.sent.map((s) => s.conversationId).toSet(), hasLength(1));
  });

  testWidgets('no connection: the question stays, 112 is shown, and trying again re-sends the same id', (tester) async {
    final h = Harness()..assistant.failNext.add(networkDown);
    await h.pump(tester);
    await openChat(tester);
    await ask(tester, 'I have a fever');
    expect(find.text('I have a fever'), findsOneWidget);
    expect(find.text('If this is an emergency, call 112.'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(h.assistant.sent, hasLength(2));
    expect(h.assistant.sent[0].messageId, h.assistant.sent[1].messageId);
    expect(find.textContaining('Rest and drink fluids'), findsOneWidget);
  });

  testWidgets('an emergency reply has call buttons that open the dialler', (tester) async {
    final h = Harness();
    await h.pump(tester);
    await openChat(tester);
    await ask(tester, 'chest pain');
    expect(find.text('Get help now'), findsOneWidget);
    await tester.tap(find.text('Call 112'));
    await tester.tap(find.text('Ambulance 108'));
    expect(h.dialled, ['112', '108']);
    expect(find.text('Book a doctor'), findsNothing, reason: 'an appointment is the wrong advice here');
  });

  testWidgets('a crisis reply offers Tele-MANAS first', (tester) async {
    final h = Harness();
    await h.pump(tester);
    await openChat(tester);
    await ask(tester, 'crisis');
    await tester.tap(find.text('Call Tele-MANAS 14416'));
    expect(h.dialled, ['14416']);
  });

  testWidgets('history: reopen an earlier chat, continue it, then delete it', (tester) async {
    final h = Harness();
    await h.pump(tester);
    await openChat(tester);
    await ask(tester, 'I have a fever');
    final id = h.assistant.sent.single.conversationId;
    await tester.tap(find.byTooltip('New chat'));
    await tester.pumpAndSettle();
    expect(find.text('Recent chats'), findsOneWidget);

    await tester.tap(find.byTooltip('Chat history'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('I have a fever'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Rest and drink fluids'), findsOneWidget);
    await ask(tester, 'and at night?');
    expect(h.assistant.sent.last.conversationId, id);

    await tester.tap(find.byTooltip('Chat history'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('No chats yet'), findsOneWidget);
    await goBack(tester);
    expect(find.textContaining('Rest and drink fluids'), findsNothing, reason: 'the open chat was deleted too');
    expect(find.text('How can I help you today?'), findsOneWidget);
  });

  testWidgets('AI consent is asked only when AI is available, and the answer is remembered', (tester) async {
    final h = Harness()..assistant.aiAvailable = true;
    await h.pump(tester);
    await openChat(tester);
    expect(find.textContaining('sent to Anthropic'), findsOneWidget);
    await tester.tap(find.text('No, guide only'));
    await tester.pumpAndSettle();
    expect(h.assistant.consent, isFalse);
    expect(find.textContaining('sent to Anthropic'), findsNothing);
  });

  testWidgets('the chat fits a small phone with large text', (tester) async {
    final h = Harness();
    await h.pump(tester);
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await openChat(tester);
    await ask(tester, 'chest pain');
    await ask(tester, 'I have a fever');
    expect(tester.takeException(), isNull);
  });

  test('the API client sends what the server expects and reads its reply', () async {
    final adapter = FakeAdapter((o) async => jsonResponse(200, {
          'conversation': {'id': 'c', 'title': 't', 'topics': <String>[], 'createdAt': '2030-01-10T10:00:00.000Z', 'updatedAt': '2030-01-10T10:00:00.000Z'},
          'message': {'id': 'm', 'role': 'user', 'text': 'q', 'at': '2030-01-10T10:00:00.000Z'},
          'reply': {
            'id': 'm', 'role': 'assistant', 'text': 'a', 'at': '2030-01-10T10:00:01.000Z', 'kind': 'a-new-kind', 'engine': 'ai',
            'sources': [{'id': 'fever', 'title': 'Fever in adults', 'sections': ['about']}], 'related': <Object>[], 'helpful': null,
          },
        }));
    final repo = HttpAssistantRepository(Api(tokens: MemoryTokenStore(), onSessionExpired: () {}, adapter: adapter));
    final r = await repo.send(conversationId: 'c', messageId: 'm', text: 'q');
    expect(adapter.calls.single.path, '/v1/assistant/messages');
    expect(adapter.calls.single.data, {'conversationId': 'c', 'messageId': 'm', 'text': 'q'});
    expect((r.kind, r.byAi, r.sources.single.title), (ReplyKind.answer, true, 'Fever in adults'));
  });
}

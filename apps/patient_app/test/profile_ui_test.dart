import 'dart:async';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:patient_app/app/theme_mode.dart';
import 'package:patient_app/core/format.dart';
import 'package:patient_app/core/storage/local_store.dart';
import 'package:patient_app/features/profile/profile_models.dart';
import 'package:patient_app/features/scheduling/scheduling_models.dart';
import 'package:patient_app/shared/ui.dart';

import 'app_harness.dart';
import 'helpers.dart';

ThemeMode themeOf(WidgetTester tester) => tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode!;

Finder field(int i) => find.byType(TextFormField).at(i);

/// Opens the state picker on the address form and chooses [state] from the list.
Future<void> pickState(WidgetTester tester, String state) async {
  await tester.tap(find.text('Select state'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, state));
  await tester.pumpAndSettle();
}

/// A phone-sized screen (1260 x 2800 px at 3x = 420 x 933 dp, like the test phone) instead of the default 800 x 600.
void usePhoneScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(1260, 2800);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

/// The Book button only (the offline hint text above it also contains the word "Book").
final bookButton = find.descendant(of: find.byType(FilledButton), matching: find.textContaining('Book '));

/// An account profile that only arrives when the test says so (to test screens that open before it loads).
class SlowProfile extends FakeProfileRepository {
  SlowProfile(Profile p) : super(profile: p);
  final gate = Completer<void>();
  @override
  Future<Profile> profile() async {
    await gate.future;
    return super.profile();
  }
}

class _BrokenStore implements LocalStore {
  @override
  Future<String?> read(String key) async => throw StateError('keystore unavailable');
  @override
  Future<void> write(String key, String value) async => throw StateError('keystore unavailable');
  @override
  Future<void> delete(String key) async {}
}

void main() {
  group('light by default, dark on request', () {
    testWidgets('starts light; the moon icon switches to dark, remembers it, and the sun icon switches back', (tester) async {
      final h = Harness();
      await h.pump(tester);
      expect(themeOf(tester), ThemeMode.light);
      expect(find.byIcon(Icons.dark_mode_outlined), findsOneWidget);

      await tester.tap(find.byIcon(Icons.dark_mode_outlined));
      await tester.pumpAndSettle();
      expect(themeOf(tester), ThemeMode.dark);
      expect(h.store.data['ui.theme.v1'], 'dark');
      expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);

      await tester.tap(find.byIcon(Icons.light_mode_outlined));
      await tester.pumpAndSettle();
      expect(themeOf(tester), ThemeMode.light);
      expect(h.store.data['ui.theme.v1'], 'light');
    });

    testWidgets('a saved dark choice is used from the very first frame', (tester) async {
      await Harness(theme: ThemeMode.dark).pump(tester);
      expect(themeOf(tester), ThemeMode.dark);
      expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
    });

    testWidgets("the phone's own dark setting does not turn the app dark", (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await Harness().pump(tester);
      expect(themeOf(tester), ThemeMode.light);
      final ctx = tester.element(find.text('Hello, Asha'));
      expect(Theme.of(ctx).brightness, Brightness.light);
    });

    testWidgets('if saving fails the switch still applies for this session', (tester) async {
      final h = Harness();
      await h.pump(tester);
      h.store.failWrites = true;
      await tester.tap(find.byIcon(Icons.dark_mode_outlined));
      await tester.pumpAndSettle();
      expect(themeOf(tester), ThemeMode.dark);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the Profile screen has a Dark mode switch that stays in step with the icon', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'Profile');
      expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      expect(themeOf(tester), ThemeMode.dark);
      expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);
      await openTab(tester, 'Home');
      expect(find.byIcon(Icons.light_mode_outlined), findsOneWidget);
    });

    test('loadSavedThemeMode: dark only for "dark"; anything else, or broken storage, is light', () async {
      final s = MemoryLocalStore();
      expect(await loadSavedThemeMode(s), ThemeMode.light);
      s.data['ui.theme.v1'] = 'dark';
      expect(await loadSavedThemeMode(s), ThemeMode.dark);
      s.data['ui.theme.v1'] = 'purple';
      expect(await loadSavedThemeMode(s), ThemeMode.light);
      expect(await loadSavedThemeMode(_BrokenStore()), ThemeMode.light);
    });
  });

  group('Profile hub', () {
    testWidgets('shows who is signed in and how many people and addresses are saved', (tester) async {
      await Harness(profile: FakeProfileRepository(members: [memberMeera], addresses: [homeAddress, workAddress])).pump(tester);
      await openTab(tester, 'Profile');
      expect(find.text('Asha'), findsWidgets);
      expect(find.text('asha@example.com'), findsOneWidget);
      expect(find.text('1 added'), findsOneWidget);
      expect(find.text('2 saved'), findsOneWidget);
    });

    testWidgets('empty lists invite the person to add the first one', (tester) async {
      await Harness().pump(tester);
      await openTab(tester, 'Profile');
      expect(find.text('Add someone you book for'), findsOneWidget);
      expect(find.text('Add your first address'), findsOneWidget);
    });
  });

  group('Edit profile', () {
    testWidgets('is prefilled; saving renames the person everywhere straight away', (tester) async {
      final h = Harness(profile: FakeProfileRepository(profile: const Profile(id: 'u1', email: 'asha@example.com', name: 'Asha', phone: '9876543210', gender: Gender.female, birthYear: 1990)));
      await h.pump(tester);
      await openTab(tester, 'Profile');
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      expect(find.text('Edit profile'), findsOneWidget);
      expect(tester.widget<TextFormField>(field(0)).controller!.text, 'Asha');
      expect(tester.widget<TextFormField>(field(1)).controller!.text, '9876543210');
      expect(tester.widget<TextFormField>(field(2)).controller!.text, '40', reason: '2030 - 1990');

      await tester.enterText(field(0), '  Ravi   Kumar ');
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();

      expect(h.profile.profileUpdates.single['name'], 'Ravi Kumar');
      expect(h.profile.profileUpdates.single['birthYear'], 1990);
      expect(find.text('Edit profile'), findsNothing, reason: 'the form closes; a rename must not re-open it (router refresh bug)');
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('Ravi Kumar'), findsWidgets, reason: 'the Profile header shows the new name');
      await openTab(tester, 'Home');
      expect(find.text('Hello, Ravi'), findsOneWidget);
    });

    testWidgets('an invalid mobile number is caught on the form; a server error is shown and nothing is lost', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'Profile');
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      await tester.enterText(field(1), '12345');
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a 10-digit mobile number'), findsOneWidget);
      expect(h.profile.profileUpdates, isEmpty);

      await tester.enterText(field(1), '98765 43210');
      h.profile.failNext.add(apiError('VALIDATION', 400, 'phone is invalid'));
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      expect(find.text('phone is invalid'), findsOneWidget);
      expect(find.text('Edit profile'), findsOneWidget, reason: 'stays on the form so nothing typed is lost');
    });

    testWidgets('on a phone-sized screen age and gender are stacked and "Female" is not cut short', (tester) async {
      usePhoneScreen(tester);
      await Harness().pump(tester);
      await openTab(tester, 'Profile');
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(find.text('GENDER (OPTIONAL)')).dy, greaterThan(tester.getBottomLeft(field(2)).dy), reason: 'gender sits below age, not beside it');
      for (final label in ['Male', 'Female', 'Other']) {
        expect(tester.renderObject<RenderParagraph>(find.text(label)).didExceedMaxLines, isFalse, reason: '"$label" must be fully visible');
      }

      await tester.enterText(field(2), '200');
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      expect(find.text('Enter an age from 0 to 120'), findsOneWidget);
      await tester.enterText(field(2), '34');
      await tester.pump();
      expect(find.text('Enter an age from 0 to 120'), findsNothing, reason: 'cleared as soon as the age is fixed');
    });

    testWidgets('mobile, age and gender are optional: clearing them sends nulls', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openTab(tester, 'Profile');
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();
      final u = h.profile.profileUpdates.single;
      expect(u['phone'], isNull);
      expect(u['gender'], isNull);
      expect(u['birthYear'], isNull);
    });
  });

  group('Family members', () {
    testWidgets('an empty list shows an invitation, not a blank page', (tester) async {
      await Harness().pump(tester);
      await openProfileRow(tester, 'Family members');
      expect(find.text('No family members yet'), findsOneWidget);
      expect(find.text('Add family member'), findsOneWidget);
    });

    testWidgets('adding a person: the form checks every field, then saves and lists them', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openProfileRow(tester, 'Family members');
      await tester.tap(find.text('Add family member'));
      await tester.pumpAndSettle();
      expect(find.text('Add a family member'), findsOneWidget);

      await tester.tap(find.text('Save member'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a name'), findsOneWidget);
      expect(find.text('Enter an age from 0 to 120'), findsOneWidget);
      expect(find.text('Choose one'), findsOneWidget);
      expect(h.profile.savedMembers, isEmpty, reason: 'nothing is sent while the form is invalid');

      await tester.enterText(field(0), '  Meera   Rao ');
      await tester.enterText(field(1), '64');
      await tester.tap(find.text('Female'));
      await tester.pump();
      await tester.tap(find.text('Save member'));
      await tester.pumpAndSettle();

      final saved = h.profile.savedMembers.single;
      expect(saved.isNew, isTrue);
      expect(saved.member.name, 'Meera Rao');
      expect(saved.member.relation, Relation.parent);
      expect(saved.member.gender, Gender.female);
      expect(saved.member.birthYear, 1966, reason: 'a birth year is stored, so the age stays right as time passes');
      expect(find.text('Add a family member'), findsNothing, reason: 'the sheet closes');
      expect(find.text('Meera Rao'), findsOneWidget);
      expect(find.text('Parent · 64 years · Female'), findsOneWidget);
    });

    testWidgets('on a phone-sized screen age and gender are stacked and "Female" is not cut short', (tester) async {
      usePhoneScreen(tester);
      await Harness().pump(tester);
      await openProfileRow(tester, 'Family members');
      await tester.tap(find.text('Add family member'));
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(find.text('GENDER')).dy, greaterThan(tester.getBottomLeft(field(1)).dy), reason: 'gender sits below age, not beside it');
      for (final label in ['Male', 'Female', 'Other']) {
        // "Other" is also a relation chip, so look only inside the gender tiles.
        final tile = find.descendant(of: find.byType(OptionTiles<Gender>), matching: find.text(label));
        expect(tester.renderObject<RenderParagraph>(tile).didExceedMaxLines, isFalse, reason: '"$label" must be fully visible');
      }

      await tester.tap(find.text('Save member'));
      await tester.pumpAndSettle();
      expect(find.text('Enter an age from 0 to 120'), findsOneWidget, reason: 'the whole message fits on the field');
    });

    testWidgets('an error goes away as soon as that field is fixed, without pressing Save again', (tester) async {
      await Harness().pump(tester);
      await openProfileRow(tester, 'Family members');
      await tester.tap(find.text('Add family member'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save member'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a name'), findsOneWidget);
      expect(find.text('Enter an age from 0 to 120'), findsOneWidget);

      await tester.enterText(field(0), 'Meera');
      await tester.pump();
      expect(find.text('Enter a name'), findsNothing, reason: 'the fixed field stops complaining');
      expect(find.text('Enter an age from 0 to 120'), findsOneWidget, reason: 'the untouched field still does');
    });

    testWidgets('a failed save keeps the sheet open, shows why, and the retry reuses the same id (no duplicate)', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openProfileRow(tester, 'Family members');
      await tester.tap(find.text('Add family member'));
      await tester.pumpAndSettle();
      await tester.enterText(field(0), 'Aarav');
      await tester.enterText(field(1), '7');
      await tester.tap(find.text('Male'));
      await tester.pump();

      h.profile.failNext.add(networkDown);
      await tester.tap(find.text('Save member'));
      await tester.pumpAndSettle();
      expect(find.textContaining("Can't reach the server"), findsOneWidget);
      expect(find.text('Add a family member'), findsOneWidget);
      expect(h.profile.memberList, isEmpty);

      await tester.tap(find.text('Save member'));
      await tester.pumpAndSettle();
      expect(h.profile.savedMembers.length, 2);
      expect(h.profile.savedMembers[0].member.id, h.profile.savedMembers[1].member.id, reason: 'same id, so the server can de-duplicate');
      expect(h.profile.memberList.length, 1);
      expect(find.text('Aarav'), findsOneWidget);
    });

    testWidgets('tapping a person edits them: prefilled, saved as an update to the same id', (tester) async {
      final h = Harness(profile: FakeProfileRepository(members: [memberMeera]));
      await h.pump(tester);
      await openProfileRow(tester, 'Family members');
      await tester.tap(find.text('Meera Rao'));
      await tester.pumpAndSettle();

      expect(find.text('Edit family member'), findsOneWidget);
      expect(tester.widget<TextFormField>(field(0)).controller!.text, 'Meera Rao');
      expect(tester.widget<TextFormField>(field(1)).controller!.text, '64');

      await tester.enterText(field(0), 'Meera K Rao');
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();

      expect(h.profile.savedMembers.single.isNew, isFalse);
      expect(h.profile.savedMembers.single.member.id, 'm1');
      expect(find.text('Meera K Rao'), findsOneWidget);
    });

    testWidgets('removing asks first; "Keep" changes nothing, "Remove" deletes', (tester) async {
      final h = Harness(profile: FakeProfileRepository(members: [memberMeera, memberAarav]));
      await h.pump(tester);
      await openProfileRow(tester, 'Family members');

      await tester.tap(find.byTooltip('Remove Meera Rao'));
      await tester.pumpAndSettle();
      expect(find.text('Remove Meera Rao?'), findsOneWidget);
      expect(find.textContaining('Visits you already booked'), findsOneWidget);
      await tester.tap(find.text('Keep'));
      await tester.pumpAndSettle();
      expect(h.profile.deletedMembers, isEmpty);
      expect(find.text('Meera Rao'), findsOneWidget);

      await tester.tap(find.byTooltip('Remove Meera Rao'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();
      expect(h.profile.deletedMembers, ['m1']);
      expect(find.text('Meera Rao'), findsNothing);
      expect(find.text('Aarav Rao'), findsOneWidget);
      expect(find.text('Meera Rao was removed.'), findsOneWidget);
    });

    testWidgets('removing someone another device already removed is handled gracefully', (tester) async {
      final h = Harness(profile: FakeProfileRepository(members: [memberMeera]));
      await h.pump(tester);
      await openProfileRow(tester, 'Family members');
      h.profile.failNext.add(apiError('NOT_FOUND', 404, 'Family member not found'));
      h.profile.memberList = [];
      await tester.tap(find.byTooltip('Remove Meera Rao'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();
      expect(find.text('That person was already removed.'), findsOneWidget);
      expect(find.text('No family members yet'), findsOneWidget, reason: 'the list refreshed');
    });

    testWidgets('at the limit of 10 people the add button is disabled and says why', (tester) async {
      final ten = [for (var i = 0; i < 10; i++) Member(id: 'm$i', name: 'Person $i', relation: Relation.other, gender: Gender.other, birthYear: 1990)];
      await Harness(profile: FakeProfileRepository(members: ten)).pump(tester);
      await openProfileRow(tester, 'Family members');
      final button = find.ancestor(of: find.text('You can add up to 10 people'), matching: find.byWidgetPredicate((w) => w is FilledButton));
      expect(button, findsOneWidget);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
    });

    testWidgets('a load failure shows Try again, which recovers', (tester) async {
      final h = Harness(profile: FakeProfileRepository(members: [memberMeera]));
      h.profile.loadError = networkDown;
      await h.pump(tester);
      await openProfileRow(tester, 'Family members');
      expect(find.text('Try again'), findsOneWidget);
      h.profile.loadError = null;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Meera Rao'), findsOneWidget);
    });
  });

  group('Saved addresses', () {
    testWidgets('lists addresses with the default marked, and "Make default" moves the mark', (tester) async {
      final h = Harness(profile: FakeProfileRepository(addresses: [homeAddress, workAddress]));
      await h.pump(tester);
      await openProfileRow(tester, 'Saved addresses');

      expect(find.text('12 Green Park, Sector 5'), findsOneWidget);
      expect(find.text('Gurugram, Haryana - 122002'), findsOneWidget);
      expect(find.text('Default'), findsOneWidget);
      expect(find.text('Make default'), findsOneWidget, reason: 'only the non-default one offers it');

      await tester.tap(find.text('Make default'));
      await tester.pumpAndSettle();
      expect(h.profile.defaultCalls, ['a2']);
      expect(find.text('Default'), findsOneWidget);
      expect(h.profile.addressList.firstWhere((a) => a.isDefault).id, 'a2');
    });

    testWidgets('deleting asks first, then removes; deleting the default promotes another', (tester) async {
      final h = Harness(profile: FakeProfileRepository(addresses: [homeAddress, workAddress]));
      await h.pump(tester);
      await openProfileRow(tester, 'Saved addresses');

      await tester.tap(find.text('Delete').first); // the home (default) address
      await tester.pumpAndSettle();
      expect(find.text('Delete home address?'), findsOneWidget);
      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(h.profile.deletedAddresses, isEmpty);

      await tester.tap(find.text('Delete').first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(h.profile.deletedAddresses, ['a1']);
      expect(find.text('12 Green Park, Sector 5'), findsNothing);
      expect(find.text('Default'), findsOneWidget, reason: 'the remaining address became the default');
    });

    testWidgets('the first address: the form is prefilled from the account and saves as the default', (tester) async {
      final h = Harness(profile: FakeProfileRepository(profile: const Profile(id: 'u1', email: 'asha@example.com', name: 'Asha', phone: '9876543210')));
      await h.pump(tester);
      await openProfileRow(tester, 'Saved addresses');
      await tester.tap(find.text('Add new address'));
      await tester.pumpAndSettle();

      expect(find.text('Make this my default address'), findsNothing, reason: 'the first address is the default automatically');
      expect(tester.widget<TextFormField>(field(5)).controller!.text, 'Asha');
      expect(tester.widget<TextFormField>(field(6)).controller!.text, '9876543210');

      await tester.enterText(field(0), '12 Green Park');
      await tester.enterText(field(3), '201301');
      await tester.enterText(field(4), 'Noida');
      await pickState(tester, 'Uttar Pradesh');
      await tester.tap(find.text('Save address'));
      await tester.pumpAndSettle();

      final saved = h.profile.savedAddresses.single;
      expect(saved.isNew, isTrue);
      expect(saved.address.line1, '12 Green Park');
      expect(saved.address.pincode, '201301');
      expect(saved.address.state, 'Uttar Pradesh');
      expect(saved.address.label, AddressLabel.home);
      expect(find.text('Saved addresses'), findsOneWidget, reason: 'back on the list');
      expect(find.text('12 Green Park'), findsOneWidget);
      expect(find.text('Default'), findsOneWidget);
    });

    testWidgets('the account mobile arrives after the form opens: it fills an empty field but never overwrites typing', (tester) async {
      Future<(SlowProfile, Finder)> open(WidgetTester tester) async {
        final slow = SlowProfile(const Profile(id: 'u1', email: 'asha@example.com', name: 'Asha', phone: '9876543210'));
        await Harness(profile: slow).pump(tester);
        await tester.tap(find.text('Add your address'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Add new address'));
        await tester.pumpAndSettle();
        expect(find.text('Save address'), findsOneWidget);
        return (slow, field(6));
      }

      final (slow, phone) = await open(tester);
      expect(tester.widget<TextFormField>(phone).controller!.text, isEmpty, reason: 'profile has not loaded yet');
      slow.gate.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<TextFormField>(phone).controller!.text, '9876543210', reason: 'filled in once it arrives');
    });

    testWidgets('a mobile typed before the account profile arrives is kept', (tester) async {
      final slow = SlowProfile(const Profile(id: 'u1', email: 'asha@example.com', name: 'Asha', phone: '9876543210'));
      await Harness(profile: slow).pump(tester);
      await tester.tap(find.text('Add your address'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add new address'));
      await tester.pumpAndSettle();

      await tester.enterText(field(6), '9123456780');
      slow.gate.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<TextFormField>(field(6)).controller!.text, '9123456780');
    });

    testWidgets('an empty form shows what is missing and sends nothing', (tester) async {
      final h = Harness(profile: FakeProfileRepository(addresses: [homeAddress]));
      await h.pump(tester);
      await openProfileRow(tester, 'Saved addresses');
      await tester.tap(find.text('Add new address'));
      await tester.pumpAndSettle();

      await tester.enterText(field(5), '');
      await tester.enterText(field(6), '123');
      await tester.tap(find.text('Save address'));
      await tester.pumpAndSettle();
      expect(find.text('Enter your house or flat'), findsOneWidget);
      expect(find.text('Enter a 6-digit PIN code'), findsOneWidget);
      expect(find.text('Enter your city'), findsOneWidget);
      expect(find.text('Choose a state'), findsOneWidget);
      expect(find.text('Enter a contact name'), findsOneWidget);
      expect(find.text('Enter a 10-digit mobile number'), findsOneWidget);
      expect(h.profile.savedAddresses, isEmpty);
    });

    testWidgets('the state is chosen from a searchable list that shows what is selected', (tester) async {
      final h = Harness(profile: FakeProfileRepository(addresses: [homeAddress]));
      await h.pump(tester);
      await openProfileRow(tester, 'Saved addresses');
      await tester.tap(find.text('Add new address'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Select state'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'Kerala'), findsOneWidget, reason: 'the whole list is there to begin with');

      await tester.enterText(find.byKey(const Key('state-search')), 'uttar');
      await tester.pump();
      expect(find.widgetWithText(ListTile, 'Uttar Pradesh'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Uttarakhand'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Kerala'), findsNothing, reason: 'the list is narrowed as you type');

      await tester.enterText(find.byKey(const Key('state-search')), 'zzz');
      await tester.pump();
      expect(find.textContaining('No state matches'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('state-search')), 'hary');
      await tester.pump();
      await tester.tap(find.widgetWithText(ListTile, 'Haryana'));
      await tester.pumpAndSettle();
      expect(find.text('Select state'), findsNothing, reason: 'the sheet closed and the field now shows the choice');
      expect(find.text('Haryana'), findsOneWidget);

      await tester.tap(find.text('Haryana'));
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.widgetWithText(ListTile, 'Haryana'), matching: find.byIcon(Icons.check)), findsOneWidget, reason: 'the current choice is ticked');
    });

    testWidgets('closing the state list without choosing keeps the field as it was', (tester) async {
      await Harness(profile: FakeProfileRepository(addresses: [homeAddress])).pump(tester);
      await openProfileRow(tester, 'Saved addresses');
      await tester.tap(find.text('Add new address'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select state'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10)); // the dimmed area above the sheet
      await tester.pumpAndSettle();
      expect(find.text('Select state'), findsOneWidget, reason: 'still nothing chosen');
      expect(find.widgetWithText(ListTile, 'Kerala'), findsNothing);
    });

    testWidgets('a fixed field loses its error straight away; the state error clears once a state is chosen', (tester) async {
      await Harness(profile: FakeProfileRepository(addresses: [homeAddress])).pump(tester);
      await openProfileRow(tester, 'Saved addresses');
      await tester.tap(find.text('Add new address'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save address'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a 6-digit PIN code'), findsOneWidget);
      expect(find.text('Choose a state'), findsOneWidget);

      await tester.enterText(field(3), '201301');
      await tester.pump();
      expect(find.text('Enter a 6-digit PIN code'), findsNothing);
      expect(find.text('Choose a state'), findsOneWidget);

      await pickState(tester, 'Goa');
      expect(find.text('Choose a state'), findsNothing);
    });

    testWidgets('editing an address shows its saved state in the field', (tester) async {
      await Harness(profile: FakeProfileRepository(addresses: [homeAddress])).pump(tester);
      await openProfileRow(tester, 'Saved addresses');
      await tester.tap(find.text('Edit').first);
      await tester.pumpAndSettle();
      expect(find.text('Uttar Pradesh'), findsOneWidget);
      expect(find.text('Select state'), findsNothing);
    });

    testWidgets('a later address can be made the default from the form', (tester) async {
      final h = Harness(profile: FakeProfileRepository(addresses: [homeAddress]));
      await h.pump(tester);
      await openProfileRow(tester, 'Saved addresses');
      await tester.tap(find.text('Add new address'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Work'));
      await tester.enterText(field(0), 'Tower B');
      await tester.enterText(field(3), '122002');
      await tester.enterText(field(4), 'Gurugram');
      await tester.enterText(field(6), '9876543210');
      await pickState(tester, 'Haryana');
      await tester.tap(find.byType(SwitchListTile));
      await tester.pump();
      await tester.tap(find.text('Save address'));
      await tester.pumpAndSettle();

      final saved = h.profile.savedAddresses.single;
      expect(saved.makeDefault, isTrue);
      expect(saved.address.label, AddressLabel.work);
      expect(h.profile.addressList.firstWhere((a) => a.isDefault).id, saved.address.id);
    });

    testWidgets('editing is prefilled and saves as an update, keeping the default', (tester) async {
      final h = Harness(profile: FakeProfileRepository(addresses: [homeAddress, workAddress]));
      await h.pump(tester);
      await openProfileRow(tester, 'Saved addresses');
      await tester.tap(find.text('Edit').first);
      await tester.pumpAndSettle();

      expect(find.text('Edit address'), findsOneWidget);
      expect(tester.widget<TextFormField>(field(0)).controller!.text, '12 Green Park');
      expect(find.text('Make this my default address'), findsNothing);
      await tester.enterText(field(0), '99 New Street');
      await tester.tap(find.text('Save changes'));
      await tester.pumpAndSettle();

      expect(h.profile.savedAddresses.single.isNew, isFalse);
      expect(h.profile.savedAddresses.single.address.id, 'a1');
      expect(find.text('99 New Street, Sector 5'), findsOneWidget);
      expect(find.text('Default'), findsOneWidget);
    });

    testWidgets('a failed save keeps the form and its text, and retrying reuses the id', (tester) async {
      final h = Harness();
      await h.pump(tester);
      await openProfileRow(tester, 'Saved addresses');
      await tester.tap(find.text('Add new address'));
      await tester.pumpAndSettle();
      await tester.enterText(field(0), '12 Green Park');
      await tester.enterText(field(3), '201301');
      await tester.enterText(field(4), 'Noida');
      await tester.enterText(field(6), '9876543210');
      await pickState(tester, 'Uttar Pradesh');

      h.profile.failNext.add(apiError('VALIDATION', 400, 'You can save up to 10 addresses'));
      await tester.tap(find.text('Save address'));
      await tester.pumpAndSettle();
      expect(find.text('You can save up to 10 addresses'), findsOneWidget);
      expect(tester.widget<TextFormField>(field(0)).controller!.text, '12 Green Park');

      await tester.tap(find.text('Save address'));
      await tester.pumpAndSettle();
      expect(h.profile.savedAddresses.length, 2);
      expect(h.profile.savedAddresses[0].address.id, h.profile.savedAddresses[1].address.id);
      expect(h.profile.addressList.length, 1);
    });
  });

  group('Location chip on Home', () {
    testWidgets('shows the default address as "Home · Noida"; with none it asks for one', (tester) async {
      await Harness(profile: FakeProfileRepository(addresses: [workAddress, homeAddress])).pump(tester);
      expect(find.text('Home · Noida'), findsOneWidget);
    });

    testWidgets('with no address it invites the person to add one', (tester) async {
      await Harness().pump(tester);
      expect(find.text('Add your address'), findsOneWidget);
    });

    testWidgets('tapping opens the picker; choosing another address changes the chip', (tester) async {
      final h = Harness(profile: FakeProfileRepository(addresses: [homeAddress, workAddress]));
      await h.pump(tester);
      await tester.tap(find.text('Home · Noida'));
      await tester.pumpAndSettle();
      expect(find.text('Choose your location'), findsOneWidget);
      expect(find.textContaining('Gurugram, Haryana - 122002'), findsOneWidget);

      await tester.tap(find.text('Work'));
      await tester.pumpAndSettle();
      expect(h.profile.defaultCalls, ['a2']);
      expect(find.text('Choose your location'), findsNothing, reason: 'the sheet closes');
      expect(find.text('Work · Gurugram'), findsOneWidget);
    });

    testWidgets('a failure keeps the picker open and explains', (tester) async {
      final h = Harness(profile: FakeProfileRepository(addresses: [homeAddress, workAddress]));
      await h.pump(tester);
      await tester.tap(find.text('Home · Noida'));
      await tester.pumpAndSettle();
      h.profile.failNext.add(networkDown);
      await tester.tap(find.text('Work'));
      await tester.pumpAndSettle();
      expect(find.textContaining("Can't reach the server"), findsOneWidget);
      expect(find.text('Choose your location'), findsOneWidget);
      expect(find.text('Home · Noida'), findsOneWidget, reason: 'nothing changed');
    });

    testWidgets('"Add new address" in the picker opens the form, and Back returns to Home', (tester) async {
      await Harness().pump(tester);
      await tester.tap(find.text('Add your address'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add new address'));
      await tester.pumpAndSettle();
      expect(find.text('Save address'), findsOneWidget);
      await goBack(tester);
      expect(find.text('Hello, Asha'), findsOneWidget);
    });
  });

  group('Booking for a family member', () {
    Future<void> openBooking(WidgetTester tester, Harness h) async {
      h.scheduling.slotList = [Slot(startAt: visit, endAt: visit.add(const Duration(minutes: 30)))];
      await h.pump(tester);
      await tester.tap(find.text('Dr. Asha Rao'));
      await tester.pumpAndSettle();
    }

    testWidgets('offers Me and each family member; the default is Me', (tester) async {
      final h = Harness(profile: FakeProfileRepository(members: [memberMeera, memberAarav]));
      await openBooking(tester, h);
      expect(find.text('Who is this visit for?'), findsOneWidget);
      expect(find.text('Me (Asha)'), findsOneWidget);
      expect(find.text('Meera Rao (Parent)'), findsOneWidget);
      expect(find.text('Aarav Rao (Child)'), findsOneWidget);
      expect(find.text('Add person'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Me (Asha)')).selected, isTrue);
    });

    testWidgets('booking for a member sends who it is for, and the confirmation names them', (tester) async {
      final h = Harness(profile: FakeProfileRepository(members: [memberMeera]));
      await openBooking(tester, h);
      await tester.tap(find.text('Meera Rao (Parent)'));
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, formatTime(visit)));
      await tester.pump();
      await tester.tap(bookButton);
      await tester.pumpAndSettle();

      expect(find.text('For: Meera Rao (Parent)'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();

      final b = h.scheduling.bookings.single;
      expect(b.forMember?.id, 'm1');
      expect(b.forMember?.name, 'Meera Rao');
      expect(b.forMember?.relation, Relation.parent);
    });

    testWidgets('booking for yourself sends no member', (tester) async {
      final h = Harness(profile: FakeProfileRepository(members: [memberMeera]));
      await openBooking(tester, h);
      await tester.tap(find.widgetWithText(ChoiceChip, formatTime(visit)));
      await tester.pump();
      await tester.tap(bookButton);
      await tester.pumpAndSettle();
      expect(find.text('For: Asha'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();
      expect(h.scheduling.bookings.single.forMember, isNull);
    });

    testWidgets('a retry after a lost connection reuses the key; changing the person starts a new booking', (tester) async {
      final h = Harness(profile: FakeProfileRepository(members: [memberMeera]));
      h.scheduling.bookOutcomes.addAll([networkDown, networkDown, null]);
      await openBooking(tester, h);
      await tester.tap(find.widgetWithText(ChoiceChip, formatTime(visit)));
      await tester.pump();

      Future<void> book() async {
        await tester.tap(bookButton);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
        await tester.pumpAndSettle();
      }

      await book(); // 1st: unknown outcome (offline)
      await book(); // 2nd, same person: SAME key, so it can never double-book
      expect(h.scheduling.bookings[0].key, h.scheduling.bookings[1].key);

      await tester.tap(find.text('Meera Rao (Parent)'));
      await tester.pump();
      await book(); // a different person: a new key (this is a different booking)
      expect(h.scheduling.bookings[2].key, isNot(h.scheduling.bookings[0].key));
      expect(h.scheduling.bookings[2].forMember?.id, 'm1');
    });

    testWidgets('if family members cannot load, booking for yourself still works', (tester) async {
      final h = Harness();
      h.profile.loadError = networkDown;
      await openBooking(tester, h);
      expect(find.text("Couldn't load your family members."), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, formatTime(visit)));
      await tester.pump();
      await tester.tap(bookButton);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();
      expect(h.scheduling.bookings.single.forMember, isNull);
    });

    testWidgets('"Add person" adds someone without leaving the booking, and selects them', (tester) async {
      final h = Harness();
      await openBooking(tester, h);
      await tester.tap(find.text('Add person'));
      await tester.pumpAndSettle();
      await tester.enterText(field(0), 'Aarav Rao');
      await tester.enterText(field(1), '7');
      await tester.tap(find.text('Male'));
      await tester.pump();
      await tester.tap(find.text('Child'));
      await tester.pump();
      await tester.tap(find.text('Save member'));
      await tester.pumpAndSettle();

      expect(find.text('Aarav Rao (Child)'), findsOneWidget);
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Aarav Rao (Child)')).selected, isTrue);
      expect(find.text('Book a time'), findsNothing);
    });

    testWidgets('visits for a family member say who they are for, on Visits and on Home', (tester) async {
      final h = Harness();
      h.scheduling.appointments = [
        makeAppointment(startAt: visit, status: AppointmentStatus.confirmed, forMember: ForMember.of(memberMeera)),
      ];
      await h.pump(tester);
      expect(find.text('For Meera Rao (Parent)'), findsOneWidget, reason: 'Home upcoming card');
      await openTab(tester, 'Visits');
      expect(find.text('For Meera Rao (Parent)'), findsOneWidget);
    });

    testWidgets('visits for yourself show no "For" line', (tester) async {
      final h = Harness();
      h.scheduling.appointments = [makeAppointment(startAt: visit, status: AppointmentStatus.confirmed)];
      await h.pump(tester);
      expect(find.textContaining('For '), findsNothing);
    });
  });
}

import 'package:dialer/core/contacts/contacts_repository.dart';
import 'package:dialer/core/prefs/dialer_prefs.dart';
import 'package:dialer/core/telecom/telecom_bridge.dart';
import 'package:dialer/app/main_shell.dart' show navDock;
import 'package:dialer/features/contacts/contact_details_screen.dart';
import 'package:dialer/features/contacts/contact_subpages.dart';
import 'package:dialer/features/recents/call_details_screen.dart';
import 'package:dialer/features/recents/call_log.dart';
import 'package:dialer/features/recents/call_log_repository.dart';
import 'package:dialer/features/recents/recents_screen.dart';
import 'package:dialer/l10n/app_localizations.dart';
import 'package:dialer/theme/one_ui_theme.dart';
import 'package:dialer/widgets/letter_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'real_font.dart';

/// The Calls row with Settings › Tap a recent call on "Menu under the row": the call button at its
/// end calls, the avatar opens the caller's page, and the rest of the row opens the menu.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final native = <MethodCall>[];
  final repo = CallLogRepository.instance;
  final prefs = DialerPrefs.instance;
  var sims = <Map<String, Object>>[];

  CallLogEntry call(
    int id,
    String number, {
    bool private = false,
    String? app,
    CallType type = CallType.incoming,
    int day = 23,
  }) => CallLogEntry(
    id: id,
    number: number,
    type: type,
    isPrivate: private,
    app: app,
    appPackage: app == null ? null : 'com.example.app',
    date: DateTime(2026, 10, day),
  );

  setUp(() {
    native.clear();
    sims = [];
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    ContactsRepository.instance.debugSetContacts([
      DialerContact(id: 'a', name: 'Alice', numbers: const ['111'], labels: const ['Mobile']),
    ]);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in ['flutter_contacts', 'com.syedarhamraza.dialer/call_state']) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), (_) async => null);
    }
    messenger.setMockMethodCallHandler(const MethodChannel('com.syedarhamraza.dialer/telecom'), (c) async {
      native.add(c);
      if (c.method == 'getSims') return sims;
      if (c.method == 'getBlocking') return <String, Object>{};
      return null;
    });
    prefs
      ..rowCallButton.value = true
      ..callButtonStyle.value = 'outline'
      ..recentTap.value = 'menu';
  });

  tearDown(() {
    prefs
      ..rowCallButton.value = false
      ..callButtonStyle.value = 'tint'
      ..recentTap.value = 'details'
      ..simChoice.value = 'phone'
      ..swipeToCall.value = false;
    repo.calls.value = [];
    TelecomBridge.instance.sims.value = [];
    ContactsRepository.instance.debugSetContacts([]);
    navDock.value = null;
  });

  Future<void> open(WidgetTester tester, {Locale? locale, ValueNotifier<bool>? keypadOpen}) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: OneUITheme.darkTheme,
        home: Scaffold(body: RecentsScreen(keypadOpen: keypadOpen)),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool called() => native.any((c) => c.method == 'placeCall');

  test('the row starts with the call button and the menu, once', () async {
    prefs
      ..rowCallButton.value = false
      ..callButtonStyle.value = 'tint'
      ..recentTap.value = 'details';
    await prefs.setRecentTap('dial');
    await prefs.applyCallRowDefaults();
    expect((prefs.rowCallButton.value, prefs.callButtonStyle.value, prefs.recentTap.value), (true, 'outline', 'menu'));

    // Changed in Settings afterwards: it stays so at the next start.
    await prefs.setRecentTap('details');
    await prefs.setRowCallButton(false);
    await prefs.loadChoices();
    await prefs.applyCallRowDefaults();
    expect((prefs.rowCallButton.value, prefs.recentTap.value), (false, 'details'));

    // And the menu choice is read back.
    await prefs.setRecentTap('menu');
    prefs.recentTap.value = 'details';
    await prefs.loadChoices();
    expect(prefs.recentTap.value, 'menu');
  });

  testWidgets('a tap on the row opens its menu and never calls; a second tap closes it', (tester) async {
    repo.calls.value = [call(1, '111')];
    await open(tester);
    expect(find.text('Message'), findsNothing);
    expect(find.byTooltip('Call details'), findsNothing); // the call button took info's place
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    expect(find.text('Message'), findsOneWidget);
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    expect(find.text('Add'), findsNothing); // saved already
    expect(find.byType(ContactDetailsScreen), findsNothing);
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    expect(find.text('Message'), findsNothing);
    expect(called(), isFalse);
  });

  testWidgets('one menu is open at a time', (tester) async {
    repo.calls.value = [call(2, '0300 1234567', day: 24), call(1, '111')];
    await open(tester);
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('0300 1234567').first);
    await tester.pumpAndSettle();
    expect(find.text('Message'), findsOneWidget);
    expect(find.text('Add'), findsOneWidget); // the unsaved number's
    expect(tester.getTopLeft(find.text('Message')).dy, lessThan(tester.getTopLeft(find.text('Alice')).dy));
  });

  testWidgets('the menu stays open when the same caller calls again', (tester) async {
    repo.calls.value = [call(1, '111')];
    await open(tester);
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    repo.calls.value = [call(2, '111'), call(1, '111')];
    await tester.pumpAndSettle();
    expect(find.text('Alice (2)'), findsOneWidget);
    expect(find.text('Message'), findsOneWidget);
  });

  testWidgets('the button calls and leaves the menu shut', (tester) async {
    repo.calls.value = [call(2, '111'), call(1, '111')];
    await open(tester);
    await tester.tap(find.byTooltip('Call'));
    await tester.pumpAndSettle();
    final placed = native.singleWhere((c) => c.method == 'placeCall');
    expect((placed.arguments as Map)['number'], '111');
    expect(find.text('Message'), findsNothing);
  });

  testWidgets('the button asks for the SIM when calls ask', (tester) async {
    sims = [
      {'id': 'a', 'label': 'SIM 1'},
      {'id': 'b', 'label': 'SIM 2'},
    ];
    prefs.simChoice.value = 'menu';
    repo.calls.value = [call(1, '111')];
    await open(tester);
    await tester.tap(find.byTooltip('Call'));
    await tester.pumpAndSettle();
    expect(called(), isFalse);
    await tester.tap(find.text('SIM 2').last);
    await tester.pumpAndSettle();
    final placed = native.singleWhere((c) => c.method == 'placeCall');
    expect((placed.arguments as Map)['simId'], 'b');
  });

  testWidgets("the avatar opens the contact, or an unsaved number's page", (tester) async {
    repo.calls.value = [call(2, '0300 1234567', day: 24), call(1, '111')];
    await open(tester);
    await tester.tap(find.byType(CallerAvatar).last);
    await tester.pumpAndSettle();
    expect(find.byType(ContactDetailsScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CallerAvatar).first);
    await tester.pumpAndSettle();
    expect(find.byType(CallDetailsScreen), findsOneWidget);
    expect(called(), isFalse);
  });

  testWidgets('Message writes to the number and History lists its calls', (tester) async {
    repo.calls.value = [call(2, '0300 1234567', day: 24), call(1, '111')];
    await open(tester);
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Message'));
    await tester.pumpAndSettle();
    expect((native.singleWhere((c) => c.method == 'sendSms').arguments as Map).values, contains('111'));
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.byType(ContactHistoryScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('0300 1234567').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.byType(CallDetailsScreen), findsOneWidget);
    expect(called(), isFalse);
  });

  testWidgets('Add offers a new or an existing contact', (tester) async {
    repo.calls.value = [call(1, '0300 1234567')];
    await open(tester);
    await tester.tap(find.text('0300 1234567').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(find.text('Create new contact'), findsOneWidget);
  });

  testWidgets('a long press selects, on the avatar too, and shuts the menu; taps then only tick', (tester) async {
    repo.calls.value = [call(2, '0300 1234567', day: 24), call(1, '111')];
    await open(tester);
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    await tester.longPress(find.byType(CallerAvatar).last);
    await tester.pumpAndSettle();
    expect(find.text('Message'), findsNothing);
    expect(find.byTooltip('Call'), findsNothing);
    expect(find.text('1 selected'), findsWidgets);
    await tester.tap(find.byType(CallerAvatar).first);
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsWidgets);
    expect(find.byType(CallDetailsScreen), findsNothing);
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsWidgets);
    expect(find.text('Message'), findsNothing);
    expect(called(), isFalse);
  });

  testWidgets('a private number keeps info, has no call button, and a tap opens its page', (tester) async {
    repo.calls.value = [call(1, '', private: true)];
    await open(tester);
    expect(find.byTooltip('Call'), findsNothing);
    expect(find.byTooltip('Call details'), findsOneWidget);
    final info = tester.getRect(find.byTooltip('Call details'));
    await tester.tapAt(Offset(info.left - 120, info.center.dy));
    await tester.pumpAndSettle();
    expect(find.byType(CallDetailsScreen), findsOneWidget);
    expect(called(), isFalse);
  });

  testWidgets("an app's call: the button offers that app, the row its menu", (tester) async {
    repo.calls.value = [call(1, '111', app: 'WhatsApp')];
    await open(tester);
    await tester.tap(find.text('Alice'));
    await tester.pumpAndSettle();
    expect(find.text('Message'), findsOneWidget);
    await tester.tap(find.byTooltip('Call'));
    await tester.pumpAndSettle();
    expect(native.any((c) => c.method == 'callBack'), isFalse); // asks first
    await tester.tap(find.textContaining('WhatsApp').last);
    await tester.pumpAndSettle();
    expect(native.any((c) => c.method == 'callBack'), isTrue);
    expect(called(), isFalse);
  });

  testWidgets('opened at the bottom, the menu scrolls clear of the floating tabs', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    repo.calls.value = [for (var i = 30; i > 0; i--) call(i, '0300 12345${10 + i}')];
    await open(tester);
    // The last row whose name shows above the bottom edge.
    final rows = find.byTooltip('Call');
    final last = [for (var i = 0; i < rows.evaluate().length; i++) rows.at(i)]
        .lastWhere((r) => tester.getRect(r).bottom < 895);
    await tester.tapAt(Offset(200, tester.getCenter(last).dy));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('Message')).bottom, lessThan(900 - 80));
  });

  testWidgets('scrolled down with a menu open, a new call leaves the rows and the menu where they are', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    CallLogEntry other(int i) => call(i, '0300 12345${10 + i}');
    repo.calls.value = [for (var i = 60; i > 0; i--) other(i)];
    await open(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
    await tester.pumpAndSettle();
    final rows = find.byTooltip('Call');
    // The first row wholly on screen, under the header: its menu makes it the tallest one there.
    final top = [for (var i = 0; i < rows.evaluate().length; i++) rows.at(i)]
        .firstWhere((r) => tester.getRect(r).top > 60);
    await tester.tapAt(Offset(200, tester.getCenter(top).dy));
    await tester.pumpAndSettle();
    // Up until that row is the topmost of the list.
    await tester.drag(find.byType(CustomScrollView), Offset(0, -tester.getRect(top).top - 40));
    await tester.pumpAndSettle();
    final before = tester.getTopLeft(find.text('Message')).dy;
    repo.calls.value = [other(62), other(61), ...repo.calls.value];
    await tester.pump();
    expect(tester.getTopLeft(find.text('Message')).dy, moreOrLessEquals(before, epsilon: 1));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Message')).dy, moreOrLessEquals(before, epsilon: 1));
  });

  testWidgets('swipe to call still works on the row', (tester) async {
    prefs.swipeToCall.value = true;
    repo.calls.value = [call(1, '111')];
    await open(tester);
    await tester.drag(find.text('Alice'), const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(called(), isTrue);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('the menu fits on a narrow phone in $locale', (tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(loadRealFont);
      repo.calls.value = [call(1, '0300 1234567')];
      await open(tester, locale: locale);
      await tester.tap(find.textContaining('0300 1234567').first);
      await tester.pumpAndSettle();
      expect(find.text(lookupAppLocalizations(locale).rowHistory), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

import 'package:dialer/app/main_shell.dart';
import 'package:dialer/core/prefs/dialer_prefs.dart';
import 'package:dialer/core/telecom/telecom_bridge.dart';
import 'package:dialer/features/blocking/blocking_repository.dart';
import 'package:dialer/features/keypad/keypad_screen.dart';
import 'package:dialer/features/recents/call_log.dart';
import 'package:dialer/features/recents/call_log_repository.dart';
import 'package:dialer/features/settings/dialing_settings_screen.dart';
import 'package:dialer/l10n/app_localizations.dart';
import 'package:dialer/theme/one_ui_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Settings › Keypad › Empty Call button: the number it fills in.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final repo = CallLogRepository.instance;
  final prefs = DialerPrefs.instance;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const telecom = MethodChannel('com.syedarhamraza.dialer/telecom');
  final native = <MethodCall>[];
  Object? newest;

  Map<String, Object?> row(int id, String type, {String? number, String presentation = 'allowed', String? app}) => {
    'id': id,
    'number': number ?? '0300 000000$id',
    'type': type,
    'date': DateTime(2026, 12).millisecondsSinceEpoch + id * 1000,
    'presentation': presentation,
    'app': app,
    'appPackage': app,
  };

  /// The log, newest first.
  void log(List<Map<String, Object?>> rows) => repo.calls.value = rows.map(CallLogEntry.fromMap).toList();

  setUp(() {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    prefs.emptyCall.value = 'outgoing';
    native.clear();
    newest = null;
    messenger.setMockMethodCallHandler(telecom, (call) async {
      native.add(call);
      return call.method == 'getNewestCalls' ? newest : null;
    });
    for (final name in ['com.syedarhamraza.dialer/call_state', 'flutter_contacts']) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
  });
  tearDown(() {
    prefs.emptyCall.value = 'outgoing';
    repo.calls.value = const [];
    BlockingRepository.instance.numbers.value = const [];
  });

  /// What each choice fills in: the last outgoing call, then the last call.
  void expectFills(String? outgoing, String? last) {
    prefs.emptyCall.value = 'outgoing';
    expect(repo.redialNumber, outgoing, reason: 'last outgoing call');
    prefs.emptyCall.value = 'last';
    expect(repo.redialNumber, last, reason: 'last call');
  }

  group('with a newer', () {
    final dialled = row(1, 'outgoing');
    for (final type in ['incoming', 'missed', 'rejected', 'answeredExternally', 'voicemail']) {
      test('$type call', () {
        log([row(2, type), dialled]);
        expectFills('0300 0000001', '0300 0000002');
      });
    }

    test('outgoing call', () {
      log([row(2, 'outgoing'), dialled]);
      expectFills('0300 0000002', '0300 0000002');
    });

    for (final (what, skipped) in [
      ('private call', row(2, 'incoming', presentation: 'private')),
      ('private call with no number', row(2, 'missed', number: '', presentation: 'private')),
      ('unknown caller', row(2, 'missed', number: '', presentation: 'unknown')),
      ('call with no number', row(2, 'incoming', number: '')),
      ('blocked call', row(2, 'blocked')),
      ("other app's incoming call", row(2, 'incoming', app: 'WhatsApp')),
      ("other app's outgoing call", row(2, 'outgoing', app: 'WhatsApp')),
    ]) {
      test('$what, both skip it', () {
        log([skipped, dialled]);
        expectFills('0300 0000001', '0300 0000001');
      });
    }

    test('call from someone blocked since, both skip it', () {
      log([row(2, 'rejected'), dialled]);
      BlockingRepository.instance.numbers.value = ['0300 0000002'];
      expectFills('0300 0000001', '0300 0000001');
    });
  });

  test('nothing to fill in: an empty log, only calls to skip, or none outgoing', () {
    log([]);
    expectFills(null, null);
    log([row(2, 'blocked'), row(1, 'incoming', number: '', presentation: 'private')]);
    expectFills(null, null);
    log([row(1, 'missed')]);
    expectFills(null, '0300 0000001');
  });

  test('the choice is saved and read back, and anything else falls back to the default', () async {
    await prefs.setEmptyCall('last');
    prefs.emptyCall.value = 'outgoing';
    await prefs.loadChoices();
    expect(prefs.emptyCall.value, 'last');
    prefs.emptyCall.value = 'outgoing';
    await prefs.setEmptyCall('gone');
    prefs.emptyCall.value = 'outgoing';
    await prefs.loadChoices();
    expect(prefs.emptyCall.value, 'outgoing');
  });

  Future<void> open(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: OneUITheme.darkTheme.copyWith(platform: TargetPlatform.android),
        scrollBehavior: OneUITheme.scrollBehavior,
        home: screen,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the empty Call button only fills the number in, a call that just ended included', (tester) async {
    await open(tester, const MainShell());
    final input = tester.widget<KeypadScreen>(find.byType(KeypadScreen)).input;
    final call = find.bySemanticsLabel('Call');
    Iterable<String> placed() => native.map((c) => c.method).where((m) => m == 'placeCall');

    await tester.tap(call);
    await tester.pumpAndSettle();
    expect(input.value, '');

    prefs.emptyCall.value = 'last';
    log([row(1, 'outgoing')]);
    // Just logged: the list on screen doesn't have it yet.
    newest = {
      'ids': [2, 1],
      'rows': [row(2, 'missed'), row(1, 'outgoing')],
    };
    await tester.tap(call);
    await tester.pumpAndSettle();
    expect(input.value, '0300 0000002');
    expect(placed(), isEmpty);
    await tester.tap(call);
    await tester.pumpAndSettle();
    expect(placed(), hasLength(1));
  });

  testWidgets('Settings › Keypad shows the choice and changes it', (tester) async {
    TelecomBridge.instance.sims.value = const [];
    await open(tester, const KeypadSettingsScreen());
    expect(find.text('Last outgoing call'), findsOneWidget);
    await tester.tap(find.text('Empty Call button'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Last call'));
    await tester.pumpAndSettle();
    expect(prefs.emptyCall.value, 'last');
    expect(find.text('Last call'), findsOneWidget);
    expect(find.text('Last outgoing call'), findsNothing);
  });
}

import 'dart:typed_data';

import 'package:dialer/app/main_shell.dart';
import 'package:dialer/core/crash_reporting.dart';
import 'package:dialer/core/telecom/telecom_bridge.dart';
import 'package:dialer/features/recents/call_log.dart';
import 'package:dialer/features/recents/call_log_repository.dart';
import 'package:dialer/l10n/app_localizations.dart';
import 'package:dialer/theme/one_ui_theme.dart';
import 'package:dialer/widgets/select_mark.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Android's side of the call log, on the test's clock: its rows, how long reading them takes, and
/// the notices, which a test sends itself (late, or never).
class _Phone {
  _Phone(this.messenger);
  final TestDefaultBinaryMessenger messenger;

  var log = <Map<Object?, Object?>>[];

  /// How long the whole log takes to read; the rows are the ones it held when the read began.
  var fullRead = Duration.zero;
  var fullReads = 0;

  /// How long reading the newest calls takes.
  var quickRead = Duration.zero;

  /// How long the app's process had been running by then.
  var processMs = 3600000;

  /// How long a deletion takes.
  var deletion = Duration.zero;

  /// Unseen missed calls, which opening Calls marks as seen.
  var unseen = 0;

  static const _telecom = MethodChannel('com.syedarhamraza.dialer/telecom');

  void attach() {
    messenger.setMockMethodCallHandler(const MethodChannel('com.syedarhamraza.dialer/call_log'), (call) async {
      if (call.method != 'getCallLog') return null;
      fullReads++;
      final rows = [...log];
      if (fullRead > Duration.zero) await Future<void>.delayed(fullRead);
      return rows;
    });
    messenger.setMockMethodCallHandler(_telecom, (call) async {
      switch (call.method) {
        case 'markMissedRead':
          final marked = unseen;
          unseen = 0;
          return marked;
        // As CallLogSource.newest: nothing when the caller already has it all, else every id and the newest 50.
        case 'getNewestCalls':
          final ids = [for (final row in log) row['id']! as int]..sort((a, b) => b - a);
          if (call.arguments['id'] == (ids.firstOrNull ?? 0) && call.arguments['count'] == ids.length) return null;
          final newest = log.take(50).toList();
          if (quickRead > Duration.zero) await Future<void>.delayed(quickRead);
          return {'ids': Int64List.fromList(ids), 'rows': newest, 'processMs': processMs};
        case 'deleteCalls':
          await Future<void>.delayed(deletion);
          (call.arguments['ids'] as List).cast<int>().forEach(remove);
      }
      return null;
    });
    for (final name in ['com.syedarhamraza.dialer/call_state', 'flutter_contacts']) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
  }

  /// Logs a call, newest first, without telling the app.
  void logCall(int id, String number, {String type = 'missed', Duration ago = Duration.zero, DateTime? at}) => log = [
    {
      'id': id,
      'number': number,
      'type': type,
      'date': (at ?? DateTime.now()).subtract(ago).millisecondsSinceEpoch,
      'presentation': 'allowed',
    },
    ...log,
  ];

  void remove(int id) => log = [
    for (final row in log)
      if (row['id'] != id) row,
  ];

  Future<void> _send(String channel, ByteData? message) => messenger.handlePlatformMessage(channel, message, (_) {});

  /// Android's notice that the log changed.
  Future<void> notice() => _send(_telecom.name, _telecom.codec.encodeMethodCall(const MethodCall('onCallLogChanged')));

  /// The calls going on, as Telecom reports them.
  Future<void> calls(Map<String, String> states) => _send(
    'com.syedarhamraza.dialer/call_state',
    const StandardMethodCodec().encodeSuccessEnvelope({
      'calls': [
        for (final MapEntry(:key, :value) in states.entries) {'id': key, 'state': value, 'number': '0300 7654321'},
      ],
    }),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final repo = CallLogRepository.instance;
  late _Phone phone;

  setUp(() {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    phone = _Phone(TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger)..attach();
    TelecomBridge.instance.onCallLogChanged = null;
    repo.calls.value = const [];
    repo.loaded.value = false;
    phone.logCall(1, '0300 1111111', type: 'incoming', ago: const Duration(hours: 1));
  });

  Future<void> open(WidgetTester tester) async {
    repo.start().ignore(); // as DialerApp does beside the shell
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: OneUITheme.darkTheme.copyWith(platform: TargetPlatform.android),
        scrollBehavior: OneUITheme.scrollBehavior,
        home: const MainShell(),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> lock(WidgetTester tester) async {
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(const Duration(seconds: 5));
  }

  /// Back on screen, and as long as it may take to look up to date.
  Future<void> comeBack(WidgetTester tester) async {
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// The list's calls, newest first.
  List<int> shown() => [for (final c in repo.calls.value) c.id];

  testWidgets("a call Android's late notice is still to come for shows on opening", (tester) async {
    await open(tester);
    expect(find.text('0300 1111111'), findsOneWidget);
    await lock(tester);
    phone.logCall(2, '0300 2222222'); // 3 s before opening: the notice comes 7 s after it
    await comeBack(tester);
    expect(find.text('0300 2222222'), findsOneWidget);
    await tester.pump(const Duration(seconds: 7));
    await phone.notice();
    await tester.pump(const Duration(seconds: 1));
    expect(shown(), [2, 1]);
  });

  testWidgets('a missed call logged just before Calls opens shows, and marking it seen reads nothing again', (
    tester,
  ) async {
    await open(tester);
    await lock(tester);
    final reads = phone.fullReads;
    phone
      ..logCall(2, '0300 2222222')
      ..unseen = 1;
    await comeBack(tester);
    // Our own "seen" mark's notice, which the missed call's own late one can't be told from.
    await phone.notice();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('0300 2222222'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(phone.fullReads, reads);
    expect(shown(), [2, 1]);
  });

  testWidgets('returning with no notice at all shows the call', (tester) async {
    await open(tester);
    await lock(tester);
    phone.logCall(2, '0300 2222222');
    await comeBack(tester);
    expect(find.text('0300 2222222'), findsOneWidget);
  });

  testWidgets('several calls while locked all show, newest first', (tester) async {
    await open(tester);
    await lock(tester);
    phone
      ..logCall(2, '0300 2222222', ago: const Duration(minutes: 3))
      ..logCall(3, '0300 3333333', type: 'incoming', ago: const Duration(minutes: 2))
      ..logCall(4, '0300 2222222', ago: const Duration(minutes: 1));
    await comeBack(tester);
    expect(shown(), [4, 3, 2, 1]);
    expect(find.textContaining('0300 3333333'), findsOneWidget);
    expect(find.textContaining('0300 2222222'), findsWidgets);
  });

  testWidgets('a call logged while the whole log is being read shows, and the older read does not hide it', (
    tester,
  ) async {
    await open(tester);
    phone.fullRead = const Duration(seconds: 5);
    await phone.notice(); // something small changed: a slow read begins
    await tester.pump(const Duration(seconds: 1));
    await lock(tester);
    phone.fullRead = const Duration(seconds: 9);
    await phone.notice();
    await tester.pump(const Duration(seconds: 1));
    phone.logCall(2, '0300 2222222');
    await comeBack(tester);
    expect(shown(), [2, 1]);
    await tester.pump(const Duration(seconds: 10)); // the read from before the call ends
    expect(shown(), [2, 1]);
  });

  testWidgets('a call that ends while the app is open shows without a notice', (tester) async {
    await open(tester);
    await phone.calls({'call-1': 'active'});
    await tester.pump();
    await phone.calls({});
    phone.logCall(2, '0300 2222222', type: 'incoming');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(shown(), [2, 1]);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a new process shows the newest calls while the whole log is still being read', (tester) async {
    phone
      ..fullRead = const Duration(seconds: 9)
      ..logCall(2, '0300 2222222');
    await tester.runAsync(repo.preloadCached); // as main() does before the first frame
    await open(tester);
    expect(find.text('0300 2222222'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    expect(shown(), [2, 1]);
  });

  testWidgets('a call some vivo phones never remove counts as over once it is disconnected', (tester) async {
    await open(tester);
    await phone.calls({'call-1': 'ringing'});
    await phone.calls({'call-1': 'disconnected'});
    phone.logCall(2, '0300 2222222');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(shown(), [2, 1]);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("a call the vault took is gone on opening, and a read from before that doesn't bring it back", (
    tester,
  ) async {
    phone.logCall(2, '0300 2222222');
    await open(tester);
    expect(shown(), [2, 1]);
    phone.fullRead = const Duration(seconds: 5);
    await phone.notice();
    await tester.pump(const Duration(seconds: 1)); // the slow read has begun, with the call still there
    await lock(tester);
    phone.fullRead = const Duration(seconds: 9);
    await phone.notice();
    await tester.pump(const Duration(seconds: 1));
    phone.remove(2);
    await comeBack(tester);
    expect(shown(), [1]);
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(shown(), [1]);
    }
  });

  testWidgets("deleted calls don't come back, and a call logged meanwhile still shows", (tester) async {
    phone.logCall(2, '0300 2222222');
    await open(tester);
    phone.deletion = const Duration(seconds: 1);
    final deleting = repo.delete([2]);
    await tester.pump(const Duration(milliseconds: 100));
    phone.logCall(3, '0300 3333333');
    await comeBack(tester);
    expect(shown(), [3, 1]);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(shown(), [3, 1]);
    }
    await deleting;
  });

  testWidgets('a missed call Android relabels as blocked follows, right after our own seen mark too', (tester) async {
    await open(tester);
    await lock(tester);
    phone
      ..logCall(2, '0300 2222222')
      ..unseen = 1;
    await comeBack(tester);
    expect(repo.calls.value.first.type, CallType.missed);
    phone.log.first['type'] = 'blocked';
    await phone.notice();
    await tester.pump(const Duration(milliseconds: 50));
    expect(repo.calls.value.first.type, CallType.blocked);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('more calls than the quick read brings all show', (tester) async {
    await open(tester);
    await lock(tester);
    for (var id = 2; id <= 71; id++) {
      phone.logCall(id, '0300 2222222', ago: Duration(seconds: 71 - id));
    }
    await comeBack(tester);
    expect(shown().take(50), [for (var id = 71; id > 21; id--) id]);
    await tester.pump(const Duration(seconds: 1));
    expect(shown(), [for (var id = 71; id > 0; id--) id]);
  });

  testWidgets('coming back with nothing new reads and rebuilds nothing', (tester) async {
    await open(tester);
    await lock(tester);
    final (list, reads) = (repo.calls.value, phone.fullReads);
    await comeBack(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(repo.calls.value, same(list));
    expect(phone.fullReads, reads);
  });

  group('a late call is reported', () {
    final reports = <String>[];
    setUp(() {
      reports.clear();
      onReport = reports.add;
    });
    tearDown(() {
      onReport = null;
      CallLogRepository.now = DateTime.now;
    });

    /// The test's clock, which starts in 2015, from now on.
    DateTime Function() clockOf(WidgetTester tester) {
      final (real, fake) = (DateTime.now(), tester.binding.clock.now());
      return () => real.add(tester.binding.clock.now().difference(fake));
    }

    /// Lets the quick read answer only after [wait], as on a phone where it's slow.
    Future<void> comeBackSlow(WidgetTester tester, Duration wait) async {
      phone.quickRead = wait;
      await comeBack(tester);
      await tester.pump(wait);
      await tester.pump(wait);
    }

    Iterable<String> problems() => reports.where((r) => r.startsWith('StaleCalls'));

    testWidgets('once a day, with its timings and nothing about the call', (tester) async {
      final now = CallLogRepository.now = clockOf(tester);
      await open(tester);
      await lock(tester);
      phone.logCall(2, '0300 2222222', at: now());
      await tester.pump(const Duration(seconds: 3));
      await comeBackSlow(tester, const Duration(seconds: 2));
      expect(shown(), [2, 1]);
      expect(problems(), ['StaleCalls: StaleCalls: returned']);
      expect(reports, containsAll(['calls_stale_ms=2000', 'calls_read_ms=2000']));
      expect(reports.join(), isNot(contains('0300')));

      await lock(tester);
      phone.logCall(3, '0300 3333333', at: now());
      await tester.pump(const Duration(seconds: 3));
      await comeBackSlow(tester, const Duration(seconds: 2));
      expect(shown(), [3, 2, 1]);
      expect(problems(), hasLength(1));
    });

    testWidgets('saying whether the process was new', (tester) async {
      for (final (age, how) in [(2500, 'new process'), (3600000, 'new engine')]) {
        final now = CallLogRepository.now = clockOf(tester);
        repo.calls.value = [CallLogEntry.fromMap(phone.log.last)];
        phone
          ..log = [phone.log.last]
          ..logCall(2, '0300 2222222', at: now())
          ..quickRead = const Duration(seconds: 2)
          ..processMs = age;
        await tester.pump(const Duration(seconds: 1));
        repo.preloadCached().ignore();
        await tester.pump(const Duration(seconds: 3));
        expect(shown(), [2, 1]);
        expect(reports, contains('calls_open=$how'));
      }
    });

    testWidgets('but not a quick one, nor one that ended after the app opened', (tester) async {
      final now = CallLogRepository.now = clockOf(tester);
      await open(tester);
      await lock(tester);
      phone.logCall(2, '0300 2222222', at: now());
      await tester.pump(const Duration(seconds: 3));
      await comeBack(tester);
      expect(shown(), [2, 1]);
      expect(problems(), isEmpty);

      // Rings while the app opens: logged once it's over, from when it began to ring.
      await lock(tester);
      final rang = now();
      await phone.calls({'call-1': 'ringing'});
      await tester.pump(const Duration(seconds: 3));
      await comeBack(tester);
      await tester.pump(const Duration(seconds: 5));
      await phone.calls({'call-1': 'disconnected'});
      phone.logCall(3, '0300 3333333', at: rang);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(shown(), [3, 2, 1]);
      expect(problems(), isEmpty);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('a list being used', () {
    /// On a phone's screen, with the keypad down.
    Future<void> openList(WidgetTester tester) async {
      tester.view
        ..physicalSize = const Size(1260, 2800)
        ..devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await open(tester);
      TelecomBridge.instance.onOpenRecents!();
      await tester.pumpAndSettle();
    }

    setUp(() {
      phone.log = [];
      for (var id = 1; id <= 40; id++) {
        phone.logCall(
          id,
          '0300 11111${10 + id}',
          type: 'incoming',
          ago: Duration(minutes: 41 - id),
        );
      }
    });

    testWidgets('keeps the rows being read in place when calls come in, and shows new ones at the top', (tester) async {
      await openList(tester);
      await tester.drag(find.text('0300 1111150'), const Offset(0, -700));
      await tester.pumpAndSettle();
      final row = find.text('0300 1111135');
      final at = tester.getTopLeft(row);
      phone
        ..logCall(41, '0300 2222222')
        ..logCall(42, '0300 3333333');
      await phone.notice();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump();
      expect(shown().first, 42);
      expect(tester.getTopLeft(row).dy, moreOrLessEquals(at.dy, epsilon: 2));
      // A caller from below calls again: their row goes to the top, the ones above it stay.
      phone.logCall(43, '0300 1111134');
      await phone.notice();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump();
      expect(shown().first, 43);
      expect(tester.getTopLeft(row).dy, moreOrLessEquals(at.dy, epsilon: 2));

      await tester.drag(row, const Offset(0, 3000));
      await tester.pumpAndSettle();
      final top = tester.getTopLeft(find.text('0300 1111134 (2)'));
      phone.logCall(44, '0300 4444444');
      await phone.notice();
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump();
      expect(tester.getTopLeft(find.text('0300 4444444')).dy, moreOrLessEquals(top.dy, epsilon: 2));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets("keeps ticked rows ticked when their caller calls again, and Delete leaves the new call", (
      tester,
    ) async {
      addTearDown(() => navDock.value = null);
      await openList(tester);
      await tester.longPress(find.text('0300 1111149'));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsWidgets);
      phone.logCall(41, '0300 1111149');
      await phone.notice();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('1 selected'), findsWidgets);
      expect(tester.widgetList<SelectMark>(find.byType(SelectMark)).where((m) => m.selected ?? false), hasLength(1));
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(shown(), contains(41));
      expect(shown(), isNot(contains(39)));
    });
  });
}

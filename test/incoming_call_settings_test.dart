import 'package:dialer/features/settings/call_settings_pages.dart';
import 'package:dialer/l10n/app_localizations.dart';
import 'package:dialer/theme/one_ui_theme.dart';
import 'package:dialer/widgets/one_ui_switch.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Settings › Incoming calls › Keep answered calls in the banner, on the phones that have somewhere
/// to keep them (CallNotifications.keepsAnswered).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const title = 'Keep answered calls in the banner';
  const inIsland = 'Keep the call small at the top of the screen';
  const inNotifications = 'The call stays in your notifications; tap it to open the call screen';

  final saved = <Object?>[];

  Future<void> open(WidgetTester tester, {required String maker, required int sdk, required bool keeps}) async {
    saved.clear();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('com.syedarhamraza.dialer/telecom'), (call) async {
      if (call.method == 'setCallSetting') saved.add(call.arguments);
      return call.method == 'getCallSettings' ? <String, Object?>{'answerInBanner': keeps} : null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/device_info'), (_) async {
      return <String, Object?>{
        for (final key in [
          'board', 'bootloader', 'device', 'display', 'fingerprint', 'hardware', 'host', 'id', 'model', 'product', //
          'tags', 'type',
        ])
          key: '',
        'brand': maker,
        'manufacturer': maker,
        'isPhysicalDevice': true,
        'isLowRamDevice': false,
        for (final key in ['time', 'freeDiskSize', 'totalDiskSize', 'physicalRamSize', 'availableRamSize']) key: 0,
        'version': <String, Object?>{
          'codename': 'REL',
          'incremental': '',
          'previewSdkInt': 0,
          'release': '',
          'sdkInt': sdk,
        },
      };
    });
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: OneUITheme.darkTheme,
        home: IncomingCallRemindersScreen(key: UniqueKey()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a vivo on Android 15 can keep answered calls, and is told where they go', (tester) async {
    await open(tester, maker: 'vivo', sdk: 35, keeps: false);
    expect(find.text(title), findsOneWidget);
    expect(find.text(inNotifications), findsOneWidget);
    expect(find.text(inIsland), findsNothing);
    expect(tester.widget<OneUISwitch>(find.byType(OneUISwitch).first).value, isFalse);

    await tester.tap(find.text(title));
    await tester.pumpAndSettle();
    expect(saved.last, {'key': 'answerInBanner', 'value': true});
  });

  testWidgets('a vivo on Android 16 keeps them in its island', (tester) async {
    await open(tester, maker: 'vivo', sdk: 36, keeps: true);
    expect(find.text(title), findsOneWidget);
    expect(find.text(inIsland), findsOneWidget);
    expect(find.text(inNotifications), findsNothing);
  });

  testWidgets('phones with nowhere to keep them have no such row', (tester) async {
    for (final (maker, sdk) in [('OPPO', 35), ('samsung', 36)]) {
      await open(tester, maker: maker, sdk: sdk, keeps: true);
      expect(find.text('Flash notification'), findsOneWidget, reason: maker);
      expect(find.text(title), findsNothing, reason: maker);
    }
    await open(tester, maker: 'OPPO', sdk: 36, keeps: true);
    expect(find.text(title), findsOneWidget);
  });
}

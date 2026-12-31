import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dialer/theme/one_ui_theme.dart';
import 'package:dialer/theme/smooth_ripple.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const row = Size(400, 82);

  Future<void> pumpRow(WidgetTester tester, ThemeData theme, {BorderRadius? radius}) => tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: const Key('shot'),
            child: SizedBox(
              width: row.width,
              height: row.height + 40,
              child: Material(
                color: theme.scaffoldBackgroundColor,
                child: Center(
                  child: InkWell(
                    onTap: () {},
                    borderRadius: radius,
                    splashColor: theme.colorScheme.onSurface.withValues(alpha: .5),
                    highlightColor: Colors.transparent,
                    child: SizedBox.fromSize(size: row),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Future<(Uint8List, int)> shot(WidgetTester tester) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
    return (await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return (data!.buffer.asUint8List(), image.width);
    }))!;
  }

  for (final theme in [OneUITheme.darkTheme, OneUITheme.lightTheme]) {
    testWidgets('a press spreads one smooth wave, with no grain (${theme.brightness.name})', (tester) async {
      expect(theme.splashFactory, SmoothRipple.splashFactory);
      await pumpRow(tester, theme);
      final (idle, width) = await shot(tester);
      final gesture = await tester.startGesture(tester.getTopLeft(find.byType(InkWell)) + const Offset(100, 41));
      await tester.pump(const Duration(milliseconds: 100)); // the press is known
      await tester.pump();
      var seen = 0;
      for (var frame = 0; frame < 11; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
        final (pixels, _) = await shot(tester);
        int at(int x, int y) => pixels[(y * width + x) * 4];
        for (var y = 21; y < 100; y += 6) {
          for (var x = 1; x < width - 1; x++) {
            // Grain is a pixel unlike both its neighbours; the wave's own slope passes between them.
            final bump = at(x, y) * 2 - at(x - 1, y) - at(x + 1, y);
            expect(bump.abs(), lessThanOrEqualTo(4), reason: 'frame $frame at $x,$y');
          }
        }
        if ((at(width ~/ 2, 60) - idle[(60 * width + width ~/ 2) * 4]).abs() > 8) seen++;
        // Nothing outside the row.
        for (final y in [5, row.height ~/ 1 + 35]) {
          expect(at(width ~/ 2, y), idle[(y * width + width ~/ 2) * 4]);
        }
      }
      expect(seen, greaterThan(3));
      await gesture.up();
      await tester.pumpAndSettle();
      final (after, _) = await shot(tester);
      expect(after, idle);
    });
  }

  testWidgets('the wave keeps to a rounded button', (tester) async {
    await pumpRow(tester, OneUITheme.darkTheme, radius: BorderRadius.circular(41));
    final (idle, width) = await shot(tester);
    await tester.tapAt(tester.getCenter(find.byType(InkWell)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final (pixels, _) = await shot(tester);
    expect(pixels[(61 * width + 200) * 4], greaterThan(idle[(61 * width + 200) * 4] + 40));
    expect(pixels[(23 * width + 2) * 4], idle[(23 * width + 2) * 4]); // the corner
    await tester.pumpAndSettle();
  });

  testWidgets('a row that leaves mid-wave takes the wave with it', (tester) async {
    await pumpRow(tester, OneUITheme.darkTheme);
    await tester.tapAt(tester.getCenter(find.byType(InkWell)));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}

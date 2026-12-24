import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/app.dart';
import 'package:coopwing_client/design/concentric.dart';
import 'package:coopwing_client/screens/my_games_screen.dart';
import 'package:coopwing_client/services/localization.dart';
import 'package:coopwing_client/widgets/content_column_page.dart';

import 'package:coopwing_client/widgets/desktop.dart';

void main() {
  test('Muted actions and status text retain contrast', () {
    for (final pair in [
      (Concentric.ink, Concentric.room),
      (Concentric.ink, Concentric.roomHover),
      (Concentric.ink, Concentric.roomPressed),
      (Concentric.ink, Concentric.orange),
      (Concentric.ink, Concentric.hover),
      (Concentric.ink, Concentric.pressed),
      (Concentric.link, Concentric.selected),
      (Concentric.muted, Concentric.well),
      (Concentric.danger, Concentric.errorTint),
      (Concentric.ok, Concentric.tint(Concentric.ok)),
      (Concentric.warning, Concentric.tint(Concentric.warning)),
    ]) {
      final ratio =
          (pair.$2.computeLuminance() + .05) /
          (pair.$1.computeLuminance() + .05);
      expect(ratio, greaterThanOrEqualTo(4.5), reason: pair.toString());
    }
  });

  testWidgets('Long content starts at the top and can scroll to the end', (
    tester,
  ) async {
    const content = SizedBox(key: Key('tall-content'), height: 1400);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ContentColumnPage(child: content)),
      ),
    );
    final page = find.byType(ContentColumnPage);
    final body = find.byWidget(content);
    expect(
      tester.getRect(body).top,
      tester.getRect(page).top + Concentric.inset,
    );
    await tester.drag(page, const Offset(0, -1600));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(body).bottom,
      closeTo(tester.getRect(page).bottom - 24, .01),
    );
  });

  test(
    'Concentric primary button states use separate action and disabled colors',
    () {
      final style = Concentric.theme().filledButtonTheme.style!;
      expect(style.backgroundColor!.resolve({}), Concentric.orange);
      expect(style.foregroundColor!.resolve({}), Concentric.ink);
      expect(
        style.backgroundColor!.resolve({WidgetState.hovered}),
        Concentric.hover,
      );
      expect(
        style.backgroundColor!.resolve({WidgetState.pressed}),
        Concentric.pressed,
      );
      expect(
        style.backgroundColor!.resolve({
          WidgetState.disabled,
          WidgetState.hovered,
        }),
        Concentric.disabled,
      );
      expect(style.side!.resolve({WidgetState.focused})?.width, 2);
    },
  );

  testWidgets(
    'Settings keep unsaved input on language change and the whole switch row works',
    (tester) async {
      disableDesktopDropForTesting = true;
      addTearDown(() {
        disableDesktopDropForTesting = false;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      Localization().setLanguage(Language.en);
      await tester.pumpWidget(const S2PassPreviewApp());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('nav-4')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'relay.example');
      await tester.tap(find.text('中文'));
      await tester.pumpAndSettle();
      expect(find.text('relay.example'), findsOneWidget);
      expect(find.text('暖白'), findsOneWidget);
      await tester.tap(find.text(Localization().get('developer_mode')));
      // The preview saves, then reloads settings and presets on separate timers.
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      expect(find.text('relay.example'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final language in Language.values) {
    testWidgets('Add game dialog fits narrow desktop in ${language.name}', (
      tester,
    ) async {
      disableDesktopDropForTesting = true;
      addTearDown(() {
        disableDesktopDropForTesting = false;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1280, 720);
      Localization().setLanguage(language);
      await tester.pumpWidget(const S2PassPreviewApp());
      await tester.pumpAndSettle();
      final add = find.byKey(const Key('home-add-game'));
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.byType(DesktopDialogHeader), findsOneWidget);
      expect(
        tester.getRect(find.byType(DesktopDialogHeader)).top,
        greaterThanOrEqualTo(0),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip(Localization().get('close')));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    });
    testWidgets(
      'All six pages fit at desktop scale factors in ${language.name}',
      (tester) async {
        disableDesktopDropForTesting = true;
        addTearDown(() {
          disableDesktopDropForTesting = false;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        Localization().setLanguage(language);
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 720);
        await tester.pumpWidget(const S2PassPreviewApp());
        await tester.pumpAndSettle();
        for (final scale in [1.0, 1.25, 1.5, 2.0]) {
          tester.view.devicePixelRatio = scale;
          await tester.pumpAndSettle();
          final panel = find.byKey(const ValueKey('shell-content'));
          final sidebar = find.byKey(const ValueKey('shell-navigation'));
          final bounds = tester.getRect(panel);
          expect(bounds.left, closeTo(tester.getRect(sidebar).right + 8, .01));
          // The native caption switches to the same sidebar width at 720dp.
          expect(bounds.left, 1280 / scale < 720 ? 72 : 176);
          expect(bounds.top, 0);
          expect(bounds.right, closeTo(1280 / scale, .01));
          expect(bounds.bottom, closeTo(720 / scale, .01));
          expect(tester.widget<Container>(sidebar).decoration, isNull);
          for (var i = 0; i < 6; i++) {
            final nav = find.byKey(ValueKey('nav-$i'));
            await tester.ensureVisible(nav);
            await tester.tap(nav);
            await tester.pumpAndSettle();
            expect(tester.getRect(panel), bounds);
            final page = tester.widget<ContentColumnPage>(
              find.byType(ContentColumnPage),
            );
            final content = tester.getRect(find.byWidget(page.child));
            final header = tester.getRect(find.byType(DesktopPageHeader));

            expect(content.width, lessThanOrEqualTo(Concentric.pageWidth));
            expect(content.top, closeTo(Concentric.inset, .01));
            expect(tester.getRect(nav).top, greaterThanOrEqualTo(0));
            expect(header.topLeft, content.topLeft);
            expect(header.width, content.width);
            expect(content.center.dx, closeTo(bounds.center.dx, .01));
            if (i == 0) {
              expect(
                tester.getRect(find.byKey(const Key('home-create'))).top,
                closeTo(header.bottom, .01),
              );
            }
            if (i == 4) {
              expect(find.byType(DesktopGroup), findsNWidgets(2));
              expect(find.byType(DesktopSettingRow), findsNWidgets(6));
              expect(
                find.descendant(
                  of: find.byType(DesktopGroup),
                  matching: find.byType(Divider),
                ),
                findsNWidgets(4),
              );
              if (scale == 1) {
                expect(
                  tester.getRect(find.byType(Switch)).bottom,
                  lessThan(bounds.bottom),
                );
                expect(
                  tester.getRect(find.byType(TextField).first).left,
                  greaterThan(bounds.center.dx),
                );
              }
            }
            expect(
              find.descendant(of: panel, matching: find.byType(IndexedStack)),
              findsOneWidget,
            );
            expect(
              tester
                  .widget<IndexedStack>(find.byType(IndexedStack).first)
                  .index,
              i,
            );
            expect(tester.takeException(), isNull);
          }
        }
      },
    );
  }
}

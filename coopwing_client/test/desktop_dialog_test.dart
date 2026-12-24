import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/design/concentric.dart';
import 'package:coopwing_client/models/backend_api_models.dart';
import 'package:coopwing_client/services/localization.dart';
import 'package:coopwing_client/services/window_modal_observer.dart';
import 'package:coopwing_client/widgets/desktop_dialog.dart';

void main() {
  test(
    'backend errors follow the selected language without leaking raw exceptions',
    () {
      final loc = Localization();
      final previous = loc.language;
      addTearDown(() => loc.setLanguage(previous));
      const timeout = BackendError(
        code: 'BACKEND_TIMEOUT',
        message: 'raw text',
      );
      loc.setLanguage(Language.zh);
      expect(systemMessage(timeout), contains('响应超时'));
      expect(systemMessage(timeout), isNot(contains('raw text')));
      expect(
        systemMessage(Exception('private path')),
        loc.get('noticeGeneric'),
      );
      loc.setLanguage(Language.en);
      expect(systemMessage(timeout), contains('timed out'));
      expect(systemMessage(timeout), contains('BACKEND_TIMEOUT'));
    },
  );

  testWidgets(
    'caption follows both modal transitions and Enter cancels deletion',
    (tester) async {
      final alpha = <int>[];
      final observer = WindowModalObserver(
        apply: (value) async => alpha.add(value),
      );
      late BuildContext page;
      await tester.pumpWidget(
        MaterialApp(
          theme: Concentric.theme(),
          navigatorObservers: [observer],
          home: Builder(
            builder: (context) {
              page = context;
              return const Scaffold();
            },
          ),
        ),
      );
      final first = confirmGameRemoval(page, 'A');
      await tester.pumpAndSettle();
      expect(alpha.last, 38);
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).style,
        Concentric.dangerAction,
      );
      expect(
        tester
            .widget<TextButton>(
              find.widgetWithText(TextButton, Localization().get('cancel')),
            )
            .autofocus,
        isTrue,
      );
      final second = confirmGameRemoval(page, 'B');
      await tester.pumpAndSettle();
      expect(alpha.last, 70);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(await second, isFalse);
      expect(alpha.last, 38);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(await first, isFalse);
      expect(alpha.last, 0);
      expect(alpha.any((value) => value > 0 && value < 38), isTrue);
    },
  );
}

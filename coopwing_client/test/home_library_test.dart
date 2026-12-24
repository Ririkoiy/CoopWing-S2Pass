import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/app.dart';
import 'package:coopwing_client/design/concentric.dart';
import 'package:coopwing_client/models/game_profile.dart';
import 'package:coopwing_client/screens/home_screen.dart';
import 'package:coopwing_client/screens/my_games_screen.dart';
import 'package:coopwing_client/services/localization.dart';
import 'package:coopwing_client/services/mock_backend_client.dart';

class _LibraryClient extends MockBackendClient {
  int reads = 0;
  bool fail = false;

  @override
  Future<List<GameProfileDto>> listGames() async {
    reads++;
    if (fail) throw StateError('offline');
    return super.listGames();
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    disableDesktopDropForTesting = true;
    Localization().setLanguage(Language.en);
  });
  tearDown(() => disableDesktopDropForTesting = false);

  testWidgets(
    'Room artwork responds to mouse hover, press and release after language change',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const S2PassPreviewApp());
      await tester.pumpAndSettle();
      expect(find.text('Create Room'), findsOneWidget);
      Localization().setLanguage(Language.zh);
      await tester.pumpAndSettle();
      expect(find.text('创建房间'), findsOneWidget);
      final create = find.byKey(const Key('home-create'));
      final join = find.byKey(const Key('home-join'));
      final bounds = tester.getRect(create);
      expect(tester.getRect(join).top, bounds.top);
      expect(tester.getRect(join).left - bounds.right, 16);
      expect(tester.getRect(find.text('合翼卫？卫什么啊？何意味啊。')).bottom, lessThan(720));
      Color? color() =>
          (tester
                      .widget<AnimatedContainer>(
                        find
                            .descendant(
                              of: create,
                              matching: find.byType(AnimatedContainer),
                            )
                            .first,
                      )
                      .decoration
                  as BoxDecoration)
              .color;
      expect(color(), Concentric.room);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer();
      addTearDown(mouse.removePointer);
      final onArt = bounds.centerRight - const Offset(80, 0);
      await mouse.moveTo(onArt);
      await tester.pumpAndSettle();
      expect(color(), Concentric.roomHover);
      await mouse.down(onArt);
      await tester.pumpAndSettle();
      expect(color(), Concentric.roomPressed);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('create-basic-fields')), findsOneWidget);
    },
  );

  testWidgets(
    'Home shares one library read, adds through the real form and opens the selected profile',
    (tester) async {
      final client = _LibraryClient();
      addTearDown(client.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(S2PassPreviewApp(backendClient: client));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(client.reads, 1);
      expect(find.text('Keep your favorite games here'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('home-add-game')));
      expect(find.byType(AddGameForm), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Executable Path'),
        r'C:\Games\ArcadeTest.exe',
      );
      await _tap(tester, find.widgetWithText(FilledButton, 'Add Game'));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(client.reads, 2);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.text('ArcadeTest'), findsOneWidget);
      await _tap(tester, find.text('ArcadeTest'));
      expect(find.byType(MyGamesScreen), findsOneWidget);
      expect(find.byIcon(Icons.expand_less), findsWidgets);
      await _tap(tester, find.byKey(const Key('nav-0')));
      await _tap(tester, find.byKey(const Key('home-view-all')));
      expect(find.byType(MyGamesScreen), findsOneWidget);
      expect(client.reads, 2);
    },
  );

  testWidgets(
    'Read failures are distinct from empty libraries and retry recovers',
    (tester) async {
      final client = _LibraryClient()..fail = true;
      addTearDown(client.dispose);
      await tester.pumpWidget(S2PassPreviewApp(backendClient: client));
      await tester.pumpAndSettle();
      expect(find.text('Game library unavailable'), findsOneWidget);
      expect(find.text('Keep your favorite games here'), findsNothing);
      client.fail = false;
      await _tap(tester, find.byKey(const Key('home-retry')));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(find.text('Keep your favorite games here'), findsOneWidget);
      expect(client.reads, 2);
    },
  );

  testWidgets(
    'Narrow window and scaled type keep long game names and active room usable',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 460);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final games = List.generate(
        10,
        (index) => GameProfileDto(
          gameId: 'id-$index',
          displayName: 'Very long game title 游戏名称 ' * 10,
          executablePath: r'C:\Games\Game.exe',
          createdAt: 0,
          updatedAt: 0,
        ),
      );
      var resumed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 460),
              textScaler: TextScaler.linear(1.5),
            ),
            child: Scaffold(
              body: HomeScreen(
                health: null,
                room: (online: true, active: true, roomId: 'ROOM-1234'),
                library: AsyncSnapshot.withData(ConnectionState.done, games),
                onNavigateMyGames: () {},
                onAddGame: () {},
                onRetry: () {},
                onShowGame: (_) {},
                onNavigateRoomConnection: (mode) {
                  resumed = mode == null;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-create')), findsNothing);
      expect(find.textContaining('ROOM-1234'), findsOneWidget);
      await _tap(tester, find.byKey(const Key('home-resume')));
      expect(resumed, isTrue);
      await tester.ensureVisible(find.byKey(const Key('home-game-id-0')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}

import 'package:flutter/material.dart';

import '../design/concentric.dart';
import '../models/backend_health.dart';
import '../models/game_profile.dart';
import '../services/localization.dart';
import '../services/mock_backend_client.dart' show MockBackendClient;
import '../widgets/backend_bridge_panel.dart' show RoomSummary;
import '../widgets/content_column_page.dart';
import '../widgets/desktop.dart';
import '../widgets/room_art.dart';
import '../widgets/status_chip.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.health,
    required this.room,
    required this.library,
    required this.onNavigateMyGames,
    required this.onNavigateRoomConnection,
    required this.onAddGame,
    required this.onShowGame,
    required this.onRetry,
  });

  final BackendHealth? health;
  final RoomSummary? room;
  final AsyncSnapshot<List<GameProfileDto>> library;
  final VoidCallback onNavigateMyGames;
  final ValueChanged<String?> onNavigateRoomConnection;
  final VoidCallback onAddGame;
  final ValueChanged<String> onShowGame;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final online =
        room?.online ?? (health?.status == BackendConnectionStatus.connected);
    final active = room?.active == true;
    final id = room?.roomId;
    return ContentColumnPage(
      fillViewport: true,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DesktopPageHeader(
                title: loc.get('app_title'),
                leading: Image.asset(
                  'assets/branding/app_icon.png',
                  width: 36,
                  height: 36,
                  filterQuality: FilterQuality.none,
                  errorBuilder: (context, error, stackTrace) =>
                      const Icon(Icons.pets_outlined, size: 32),
                ),
                subtitle: loc.get('home_welcome'),
                trailing: StatusChip(
                  label: loc.get(online ? 'home_online' : 'home_offline'),
                  color: online ? Concentric.ok : Concentric.danger,
                ),
              ),
              if (active)
                _RoomEntry(
                  key: const Key('home-resume'),
                  label: loc.get('home_return_room'),
                  hint: id == null || id.isEmpty
                      ? loc.get('current_session')
                      : '${loc.get('room_id')}  $id',
                  primary: true,
                  artWidth: 144,
                  onTap: () => onNavigateRoomConnection(null),
                )
              else
                LayoutBuilder(
                  builder: (context, bounds) {
                    final sideBySide =
                        bounds.maxWidth >= 720 &&
                        MediaQuery.textScalerOf(context).scale(14) <= 18;
                    final width = sideBySide
                        ? (bounds.maxWidth - 16) / 2
                        : bounds.maxWidth;
                    final artWidth = width >= 448
                        ? 160.0
                        : width >= 320
                        ? 120.0
                        : width >= 256
                        ? 80.0
                        : 0.0;
                    final create = _RoomEntry(
                      key: const Key('home-create'),
                      label: loc.get('create_room'),
                      hint: loc.get('home_create_hint'),
                      primary: true,
                      artWidth: artWidth,
                      onTap: () => onNavigateRoomConnection('create'),
                    );
                    final join = _RoomEntry(
                      key: const Key('home-join'),
                      label: loc.get('join_room'),
                      hint: loc.get('home_join_hint'),
                      primary: false,
                      artWidth: artWidth,
                      onTap: () => onNavigateRoomConnection('join'),
                    );
                    if (!sideBySide) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [create, const SizedBox(height: 16), join],
                      );
                    }
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: create),
                          const SizedBox(width: 16),
                          Expanded(child: join),
                        ],
                      ),
                    );
                  },
                ),
              const SizedBox(height: 32),
              _GameShelf(
                library: library,
                onAddGame: onAddGame,
                onViewAll: onNavigateMyGames,
                onShowGame: onShowGame,
                onRetry: onRetry,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 32),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 16,
              runSpacing: 8,
              children: [
                Tooltip(
                  message: loc.get('home_short_warning'),
                  child: Text(
                    'v${MockBackendClient.previewVersion}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                Text(
                  loc.get('home_chinese_name_easter_egg'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RoomEntry extends StatefulWidget {
  const _RoomEntry({
    super.key,
    required this.label,
    required this.hint,
    required this.primary,
    required this.artWidth,
    required this.onTap,
  });
  final String label;
  final String hint;
  final bool primary;
  final double artWidth;
  final VoidCallback onTap;

  @override
  State<_RoomEntry> createState() => _RoomEntryState();
}

class _RoomEntryState extends State<_RoomEntry> {
  bool hovered = false;
  bool pressed = false;
  bool focused = false;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Concentric.transition;
    final background = widget.primary
        ? pressed
              ? Concentric.roomPressed
              : hovered
              ? Concentric.roomHover
              : Concentric.room
        : pressed
        ? const Color(0xffded5c8)
        : hovered
        ? const Color(0xffe8e0d5)
        : Concentric.well;
    return Semantics(
      button: true,
      child: AnimatedContainer(
        duration: duration,
        curve: Concentric.curve,
        decoration: BoxDecoration(
          color: background,
          borderRadius: Concentric.panelRadius,
          border: Border.all(
            color: focused ? Concentric.link : Colors.transparent,
            width: 2,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: Concentric.panelRadius,
            onTap: widget.onTap,
            onHover: (value) => setState(() => hovered = value),
            onHighlightChanged: (value) => setState(() => pressed = value),
            onFocusChange: (value) => setState(() => focused = value),
            overlayColor: const WidgetStatePropertyAll(Colors.transparent),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
              child: Row(
                children: [
                  Expanded(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 120),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.label,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 22,
                                  height: 1.3,
                                  letterSpacing: -.3,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                widget.hint,
                                style: const TextStyle(
                                  fontSize: 14,
                                  height: 1.5,
                                  color: Concentric.body,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          AnimatedSlide(
                            duration: duration,
                            curve: Concentric.curve,
                            offset: Offset(hovered && !pressed ? 0.2 : 0, 0),
                            child: const Icon(
                              Icons.arrow_forward_rounded,
                              size: 24,
                              color: Concentric.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (widget.artWidth > 0) ...[
                    const SizedBox(width: 8),
                    RoomArt(create: widget.primary, width: widget.artWidth),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GameShelf extends StatelessWidget {
  const _GameShelf({
    required this.library,
    required this.onAddGame,
    required this.onViewAll,
    required this.onShowGame,
    required this.onRetry,
  });
  final AsyncSnapshot<List<GameProfileDto>> library;
  final VoidCallback onAddGame;
  final VoidCallback onViewAll;
  final ValueChanged<String> onShowGame;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final games = library.data ?? const <GameProfileDto>[];
    final loading = library.connectionState == ConnectionState.waiting;
    final actions = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          key: const Key('home-add-game'),
          onPressed: onAddGame,
          icon: const Icon(Icons.add_rounded),
          label: Text(loc.get('add_game')),
        ),
        TextButton.icon(
          key: const Key('home-view-all'),
          onPressed: onViewAll,
          iconAlignment: IconAlignment.end,
          icon: const Icon(Icons.chevron_right_rounded),
          label: Text(loc.get('home_view_all')),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 8,
          spacing: 16,
          children: [DesktopSectionHeading(loc.get('my_games')), actions],
        ),
        const SizedBox(height: 16),
        if (games.isNotEmpty)
          LayoutBuilder(
            builder: (context, bounds) {
              // A single shelf, with the complete library one click away.
              final count = ((bounds.maxWidth + 16) / 144).floor().clamp(1, 8);
              final width = ((bounds.maxWidth - 16 * (count - 1)) / count)
                  .clamp(0.0, 176.0);
              return Wrap(
                spacing: 16,
                runSpacing: 16,
                children: [
                  for (final game in games.take(count))
                    SizedBox(
                      width: width,
                      child: _GameIcon(
                        game: game,
                        onTap: () => onShowGame(game.gameId),
                      ),
                    ),
                ],
              );
            },
          )
        else if (loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Center(child: Text(loc.get('loading'))),
          )
        else
          _ShelfMessage(unavailable: library.hasError, onRetry: onRetry),
      ],
    );
  }
}

class _ShelfMessage extends StatelessWidget {
  const _ShelfMessage({required this.unavailable, required this.onRetry});
  final bool unavailable;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    final title = unavailable ? 'home_unavailable' : 'home_empty';
    final copy = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(loc.get(title), style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          loc.get('${title}_hint'),
          style: const TextStyle(color: Concentric.muted, fontSize: 14),
        ),
      ],
    );
    final retry = TextButton.icon(
      key: const Key('home-retry'),
      onPressed: onRetry,
      icon: const Icon(Icons.refresh_rounded),
      label: Text(loc.get('home_retry')),
    );
    return DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Concentric.line)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final wide = bounds.maxWidth >= 520;
            return Row(
              children: [
                if (bounds.maxWidth >= 320) ...[
                  Icon(
                    unavailable
                        ? Icons.cloud_off_outlined
                        : Icons.sports_esports_outlined,
                    size: 40,
                    color: Concentric.muted,
                  ),
                  const SizedBox(width: 16),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      copy,
                      if (unavailable && !wide) ...[
                        const SizedBox(height: 8),
                        retry,
                      ],
                    ],
                  ),
                ),
                if (unavailable && wide) ...[const SizedBox(width: 16), retry],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Profiles expose names and paths, but no artwork. A deterministic local
/// monogram avoids opening executables or fetching untrusted cover URLs.
class _GameIcon extends StatelessWidget {
  const _GameIcon({required this.game, required this.onTap});
  final GameProfileDto game;
  final VoidCallback onTap;
  static const colors = [
    Color(0xffedd1b9),
    Color(0xffd8e3dc),
    Color(0xffe7dfcf),
    Color(0xffe4deea),
    Color(0xffdce3eb),
  ];

  @override
  Widget build(BuildContext context) {
    final name = game.displayName.trim().isEmpty
        ? game.executablePath.split(RegExp(r'[\\/]')).last
        : game.displayName.trim();
    final tint =
        colors[game.gameId.codeUnits.fold(0, (int a, b) => a + b) %
            colors.length];
    return Tooltip(
      message: '$name\n${Localization().get('home_game_hint')}',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('home-game-${game.gameId}'),
          onTap: onTap,
          borderRadius: Concentric.wellRadius,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Ink(
                height: 104,
                decoration: BoxDecoration(
                  color: tint,
                  borderRadius: Concentric.wellRadius,
                ),
                child: Stack(
                  children: [
                    Center(
                      child: Text(
                        name.characters.take(2).toString().toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 28,
                          color: Concentric.body,
                        ),
                      ),
                    ),
                    const Positioned(
                      bottom: 8,
                      right: 8,
                      child: Icon(
                        Icons.sports_esports_outlined,
                        size: 18,
                        color: Concentric.muted,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                child: Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

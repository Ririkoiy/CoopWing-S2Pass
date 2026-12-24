# Co-opWinG v0.6.1 Preview Usage

This guide covers the public preview workflow. Co-opWinG is experimental and does not guarantee compatibility with every game or network.

## Requirements

- Windows 10 or Windows 11.
- Co-opWinG desktop client from `coopwing_client/` or a preview package built from this source.
- A reachable relay/signaling server running `server.py`, or a local test server.
- A game that can be pointed at local TCP/UDP ports or that exposes observable local ports.

## First Run

1. Start Co-opWinG.
2. Wait for backend health to show ready.
3. Keep the backend host as `127.0.0.1` unless you are developing the backend itself.
4. Configure your relay/signaling host. The public example uses `relay.example.invalid`; replace it locally with your own host.

## Room Connection

1. Choose Create or Join.
2. Enter the relay/signaling host and ports. Defaults are TCP `9000` and UDP `9001`.
3. Enter a player name.
4. For Join, enter the room ID from the host.
5. Choose an adapter mode:
   - Bundle: shared TCP+UDP forwarding plus best-effort UDP broadcast/LAN discovery forwarding.
   - UDP Only: generic UDP forwarding.
   - TCP Only: generic TCP forwarding.
6. Enter the game port when known.
7. Start the session and test the game.

## Process Port Detection

Use this only as a helper for finding candidates.

1. Start the game locally.
2. In My Games, confirm “Game is running”. Co-opWinG records a local port snapshot.
3. Open or join the game room/lobby.
4. Confirm “Room is open”. Co-opWinG records a second snapshot.
5. Review the candidate ports generated from the difference between the scans.
6. Confirm and test a candidate before using it in Room Connection.

The scan is local observation only. It does not inspect game memory, inject into the game, bypass Steam, or prove that a candidate will work.

## Steam-aware Hints

Co-opWinG can read local Steam install metadata and running process information when available. It uses that data only to add local profile hints and warnings. It does not log in to Steam, call Steam Web APIs, bypass Steam authentication, or convert Steamworks P2P games into LAN games automatically.

## LAN Discovery

LAN discovery helps find nearby Co-opWinG instances. It does not create rooms, join rooms, or guarantee that the game’s own LAN browser will show anything.

## Secondary IP

Secondary IP support is under Advanced settings. It is optional and manual-only.

- Co-opWinG does not modify NICs automatically by default.
- Use it only when a game cannot use loopback/local addresses and you understand the risk.
- Review the preview/dry-run information before confirming any change.
- Restore/release managed changes after testing.

## Relay Diagnostics

Relay diagnostics expose status and counters useful for troubleshooting. The UI and backend status surfaces must not expose raw `relay_token` values.

## What Co-opWinG Does Not Do

- It is not a VPN.
- It does not install a virtual network adapter.
- It does not install a system driver.
- It does not inject into games.
- It does not bypass DRM, anti-cheat, Steam authentication, or platform protections.
- It does not promise universal compatibility.

## Development Checks

From the repository root:

```powershell
python -m unittest discover -s tests
cd coopwing_client
flutter analyze
flutter test
```

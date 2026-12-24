# Co-opWinG

Language: 简体中文 | [English](#english)

[English Usage](USAGE.md) | [中文使用说明](USAGE.zh-CN.md)

## 简体中文

**Co-opWinG v0.6.1 Preview** 是一个面向 Windows 预览测试的联机网络辅助工具。它通过本地后端、房间连接、通用 UDP/TCP 转发、TCP+UDP Bundle、LAN discovery 和 relay fallback 诊断，帮助测试部分合作游戏或旧游戏的连接场景。

它不是稳定版产品。兼容性取决于游戏网络模型、端口行为、NAT/防火墙、VPS 质量和用户确认的配置。

## 名字说明

Co-opWinG 可以理解为：

## 合翼卫

“Co-op” 对应合作联机，“Wing” 有“翼”的含义。

*合翼卫？卫什么啊？何意味啊？*

## 当前功能

- Windows preview desktop UI，产品显示名为 **Co-opWinG**。
- 本地 Python 后端进程管理，Flutter UI 只通过本地 HTTP 与后端交互。
- Create room / join room flow。
- Generic UDP forwarding。
- Generic TCP forwarding。
- TCP+UDP Bundle support，默认组合 TCP、UDP 和尽力而为的 UDP broadcast/LAN discovery 转发。
- LAN discovery，用于发现附近 Co-opWinG 实例；不保证游戏内 LAN 房间自动出现。
- Relay fallback / relay diagnostics，用于观察 relay 路径、计数器和状态；用户界面不暴露 `relay_token`。
- Advanced Windows Secondary IP support：仅在 Advanced settings 中手动启用，默认不自动修改网卡；这是实验性、有风险的功能。
- Process Port Detection：用户先启动游戏并确认 “Game is running”，再打开/加入房间并确认 “Room is open”；Co-opWinG 比较两次本地端口扫描并给出候选端口，候选必须由用户确认和测试。
- Running local game detection 和 Steam-aware 本地 metadata/profile hints。Steam 支持仅基于本机进程、文件和 profile 提示，不调用 Steam Web API，不登录账户。

## 明确边界

Co-opWinG 不是 VPN，不安装虚拟网卡，不安装系统驱动，不注入游戏，不承诺通用兼容性。

Co-opWinG 不绕过 DRM、反作弊、Steam 认证或任何游戏平台保护。Steam/game port detection 只是本地观察和 profile suggestion；端口建议是候选，不是保证。

Secondary IP 不是自动功能，也不适合每个网络环境。只有在用户进入 Advanced 设置、阅读风险提示并确认后，才会执行相关操作。

## 基本流程

1. 启动 Co-opWinG。
2. 等待本地后端健康状态变为可用。
3. 在 Room Connection 中创建或加入房间。
4. 选择 Bundle、UDP Only 或 TCP Only。
5. 如果不知道端口，可在 My Games 中使用两步端口检测流程生成候选。
6. 用户确认候选端口后再测试游戏连接。
7. 如连接失败，查看 logs、adapter counters、relay diagnostics 和 LAN discovery 状态。

详细步骤见 [中文使用说明](USAGE.zh-CN.md)。

## 自建 relay/signaling 节点

可以在拥有公网地址的服务器上运行 `server.py`。需要开放：

```text
TCP 9000
UDP 9001
```

示例：

```powershell
python server.py --advertise-host <your-public-host>
```

公开仓库只提供占位配置；请在本地 `config/servers.json` 中填写自己的服务器地址。

## 仓库结构

```text
adapters/             通用转发 adapter 和 transport helpers
backend/              本地 HTTP 后端、会话、扫描、LAN discovery、Secondary IP helpers
config/               仅包含占位示例配置
coopwing_client/      Flutter Windows preview client
tests/                Python unittest suite
tools/                smoke tests and diagnostics
server.py             S2Pass signaling / relay server
network_core.py       Internal S2Pass client core
```

内部协议/Core 仍使用 **S2Pass** 命名；**Co-opWinG** 是对外产品名。

## 开发验证

```powershell
python -m unittest discover -s tests
cd coopwing_client
flutter analyze
flutter test
```

## License

This project is licensed under **GNU General Public License v3.0 only** (`GPL-3.0-only`). See [LICENSE](LICENSE).

---

<a id="english"></a>

# Co-opWinG

**Co-opWinG v0.6.1 Preview** is a Windows preview networking helper for co-op and older multiplayer game testing. It uses a local backend, room create/join flows, generic UDP/TCP forwarding, TCP+UDP Bundle mode, LAN discovery, and relay fallback diagnostics to help test connectivity cases.

This is still preview software. Compatibility depends on the game networking model, observed ports, NAT/firewall behavior, relay quality, and user-confirmed configuration.

## Current Features

- Windows preview desktop UI with **Co-opWinG** as the product-facing display name.
- Local Python backend process management; the Flutter UI talks to the backend over local HTTP only.
- Create room / join room flow.
- Generic UDP forwarding.
- Generic TCP forwarding.
- TCP+UDP Bundle support, combining TCP, UDP, and best-effort UDP broadcast/LAN discovery forwarding.
- LAN discovery for nearby Co-opWinG instances; it does not guarantee in-game LAN rooms will appear.
- Relay fallback / relay diagnostics for relay path status and counters; raw `relay_token` values are not shown in the UI.
- Advanced Windows Secondary IP support: optional, manual-only, under Advanced settings, experimental, and risk-bearing. It does not modify NICs automatically by default.
- Process Port Detection: the user starts a game and confirms “Game is running”, then opens/joins a room and confirms “Room is open”; Co-opWinG compares the two local scans and offers candidate ports for user confirmation/testing.
- Running local game detection and Steam-aware local metadata/profile hints. Steam support is local observation only: no Steam login, no Steam Web API, and no platform bypass.

## Boundaries

Co-opWinG is not a VPN, does not install a virtual network adapter, does not install a system driver, does not inject into games, and does not promise universal compatibility.

It does not bypass DRM, anti-cheat, Steam authentication, or game platform protections. Steam/game port detection is local observation and profile suggestion only. Port suggestions are candidates, not guarantees.

Secondary IP is not automatic and must not be treated as safe for every network. Use it only after reviewing the Advanced settings warnings.

## Basic Flow

1. Start Co-opWinG.
2. Wait for the local backend health state to become ready.
3. Create or join a room from Room Connection.
4. Choose Bundle, UDP Only, or TCP Only.
5. If the game port is unknown, use the two-step Process Port Detection flow in My Games.
6. Confirm and test any candidate ports before relying on them.
7. If connection fails, inspect logs, adapter counters, relay diagnostics, and LAN discovery state.

See [USAGE.md](USAGE.md) for details.

## Self-hosting

Run `server.py` on a host reachable by both players and open:

```text
TCP 9000
UDP 9001
```

Example:

```powershell
python server.py --advertise-host <your-public-host>
```

The public repository ships placeholder config only. Put your own relay/signaling host in local `config/servers.json`.

## Repository Layout

```text
adapters/             Generic forwarding adapters and transport helpers
backend/              Local HTTP backend, sessions, scanning, LAN discovery, Secondary IP helpers
config/               Placeholder example configuration only
coopwing_client/      Flutter Windows preview client
tests/                Python unittest suite
tools/                Smoke tests and diagnostics
server.py             S2Pass signaling / relay server
network_core.py       Internal S2Pass client core
```

Some internal protocol/core names intentionally remain **S2Pass**. **Co-opWinG** is the public product name.

## Development Checks

```powershell
python -m unittest discover -s tests
cd coopwing_client
flutter analyze
flutter test
```

## License

This project is licensed under **GNU General Public License v3.0 only** (`GPL-3.0-only`). See [LICENSE](LICENSE).

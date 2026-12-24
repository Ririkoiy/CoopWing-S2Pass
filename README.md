<div align="center">

<img src="coopwing_client/assets/branding/app_icon.png" width="80" alt="Co-opWinG">

# Co-opWinG

**想和朋友再开一局，游戏却只有「局域网联机」？**

[**下载 Windows x64 版**](https://github.com/Ririkoiy/CoopWing-S2Pass/releases/download/v0.6.1-preview/Co-opWinG-v0.6.1-preview-windows.zip) · [更新说明](https://github.com/Ririkoiy/CoopWing-S2Pass/releases/tag/v0.6.1-preview) · [中文指南](USAGE.zh-CN.md) · [English](#english)

Windows 10 / 11 · v0.6.1 Preview

</div>

哪怕隔着几座城市，你们也可以用 Co-opWinG 试试游戏里的局域网模式。一个人建房，把房间 ID 发给朋友。等大家都进了同一个 Co-opWinG 房间，再回到游戏里开局。

**开玩前，你们需要一台都能连上的中继服务器。** 下载包里只有示例地址。朋友已经搭好了？找对方要地址就行，整组人共用一台。还没有的话，下面有自建步骤。

## 第一次联机

1. **启动客户端。** 把下载的 ZIP 完整解压到可写目录，运行 `CoopWing.exe`，按 Windows 提示确认管理员权限。别单独把 exe 拖到桌面，它需要旁边的 `backend`、`data` 和 DLL 文件。
2. **填好中继地址。** 等首页显示本地后端已连接，打开「设置」，把 `relay.example.invalid` 换成你们的中继地址并保存。两边填同一个地址。
3. **在首页开房或加入。** 各自填好玩家名，第一次可以先用默认的组合模式。如果已知游戏端口，填入对应端口。

   | 房主 | 朋友 |
   | --- | --- |
   | 点「创建房间」，启动连接后把房间 ID 发给朋友。 | 点「加入房间」，粘贴房主发来的 ID，启动连接。 |

4. **回到游戏里。** 房主在游戏里开一局局域网游戏，朋友从游戏的联机菜单加入。已经开好游戏房间的，可以直接试着加入。

## 进了同一个房间，游戏里却搜不到？

Co-opWinG 的房间负责连接玩家。游戏能不能自动搜到对方，还取决于它怎么发现局域网里的房间。

- **不确定游戏用哪个端口？** 打开「我的游戏」，在游戏启动后和游戏大厅打开后各检测一次。对比结果会列出可能的端口，确认后再试。支持识别部分正在运行的 Steam 游戏。
- **连 Co-opWinG 房间都进不去？** 先核对中继地址、端口和房间 ID，再打开「网络诊断」查看连接状态。

预览版无法保证每款游戏都兼容，也不能给只支持 Steam 在线匹配的游戏加上局域网模式。更多细节见[中文使用说明](USAGE.zh-CN.md)。

<details>
<summary><strong>我来搭中继，需要做什么？</strong></summary>

在一台大家都能访问的公网服务器上，从仓库根目录运行下面的命令。把 `relay.example.com` 换成服务器的公网 IP 或域名。

```sh
python server.py --advertise-host relay.example.com
```

默认需要放行 **TCP 9000** 和 **UDP 9001**。联机时保持服务运行，把服务器地址和端口告诉朋友。使用源码配置时可参考 [servers.example.json](config/servers.example.json)，在本地填写 `config/servers.json`。

</details>

<details>
<summary><strong>它会改网卡设置吗？端口检测会读取什么？</strong></summary>

Co-opWinG 默认不修改网卡配置，不安装虚拟网卡或驱动。高级设置里的「辅助 IP」（Secondary IP）会改动网卡配置，属于实验功能。首次联机建议保持关闭。如果手动启用过，退出时请留意恢复结果。

端口检测只观察本机进程、端口和 Steam 本地信息。它不读取游戏内存、不注入游戏、不登录 Steam，也不绕过 DRM、反作弊或平台认证。

</details>

### 为什么叫合翼卫？

Co-op 是一起玩，Wing 是翅膀。连起来就是……合翼卫。

*合翼卫？卫什么啊？何意味啊？*

---

## English

**Want to revisit an old co-op game with a friend who lives miles away?** If the game supports LAN play, Co-opWinG can help you try it over the internet. One player creates a room, shares the ID, and everyone heads back to the game to play.

[**Download for Windows x64**](https://github.com/Ririkoiy/CoopWing-S2Pass/releases/download/v0.6.1-preview/Co-opWinG-v0.6.1-preview-windows.zip) · [Release notes](https://github.com/Ririkoiy/CoopWing-S2Pass/releases/tag/v0.6.1-preview) · [Setup guide](USAGE.md) · [简体中文](#co-opwing)

Windows 10 / 11 · v0.6.1 Preview

**Your group needs one shared relay server.** The download includes a placeholder address. If a friend already runs a relay, ask for the address. Otherwise, see the setup instructions below.

### Play together

1. **Everyone:** Extract the whole ZIP to a writable folder. Run `CoopWing.exe` and approve the Windows administrator prompt. Keep the `backend` and `data` folders and the DLLs beside the executable.
2. **Set up the relay:** Wait for the local backend to connect. In Settings, replace `relay.example.invalid` with the same relay address on each PC and save.
3. **Meet in Co-opWinG:** Choose **Create Room** and send the room ID to your friends. They choose **Join Room** and paste the ID. Each player enters a name and starts the connection. Try the default Bundle mode first and enter the game port if you know it.
4. **Switch back to the game:** One player hosts a LAN game. Everyone else joins through the game's multiplayer menu.

### Can't find the game?

Joining a Co-opWinG room connects the players. Whether the game lists a LAN lobby depends on how it discovers other players.

- **Unsure which port to use?** In **My Games**, run detection once with the game running and again with the lobby open. Review and test the suggested ports. Co-opWinG can also recognize some running Steam games.
- **Can't join the Co-opWinG room itself?** Check the relay address, ports and room ID, then open network diagnostics.

Compatibility varies. Co-opWinG can't add LAN play to a game that only supports Steam matchmaking. See the [setup guide](USAGE.md) for details.

<details>
<summary><strong>Host a relay for your group</strong></summary>

On a public server everyone can reach, run the following from the repository root. Replace `relay.example.com` with your public IP address or hostname.

```sh
python server.py --advertise-host relay.example.com
```

Allow **TCP 9000** and **UDP 9001** by default. Keep the server running while you play and share the address and ports with your friends. For a source checkout, use [servers.example.json](config/servers.example.json) as a template for `config/servers.json`.

</details>

<details>
<summary><strong>Network settings and game detection</strong></summary>

Co-opWinG leaves network adapter settings alone by default and installs no virtual adapter or driver. The experimental Secondary IP option changes adapter settings. Leave it off for your first session. If you enable it, check the cleanup result on exit.

Detection uses local process, port and Steam metadata. Co-opWinG does not read game memory, inject code, sign in to Steam or bypass DRM, anti-cheat or platform authentication.

</details>

---

<details>
<summary><strong>开发者指南 · Development</strong></summary>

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

</details>

## License

[GNU General Public License v3.0 only](LICENSE) (`GPL-3.0-only`).

# Co-opWinG v0.6.1 Preview 使用说明

本说明适用于公开预览版。Co-opWinG 仍是实验性工具，不保证兼容所有游戏或网络环境。

## 需求

- Windows 10 或 Windows 11。
- 从 `coopwing_client/` 构建的 Co-opWinG 桌面客户端，或基于本源码生成的预览包。
- 可访问的 relay/signaling 服务器运行 `server.py`，或本地测试服务器。
- 游戏需要能配置本地 TCP/UDP 端口，或至少能被本地端口扫描观察到候选端口。

## 首次启动

1. 启动 Co-opWinG。
2. 等待 backend health 显示 ready。
3. 除非正在开发后端，否则 backend host 保持 `127.0.0.1`。
4. 配置自己的 relay/signaling host。公开示例使用 `relay.example.invalid`，需要在本地替换成你自己的服务器。

## Room Connection

1. 选择 Create 或 Join。
2. 输入 relay/signaling host 和端口。默认 TCP `9000`、UDP `9001`。
3. 输入玩家名。
4. Join 模式需要输入房主给出的 room ID。
5. 选择 adapter mode：
   - Bundle：共享 TCP+UDP 转发，并尽力转发 UDP broadcast/LAN discovery 流量。
   - UDP Only：通用 UDP 转发。
   - TCP Only：通用 TCP 转发。
6. 如果已知游戏端口，填入端口。
7. 启动 session 并测试游戏。

## Process Port Detection

这个功能只用于生成候选端口。

1. 先在本机启动游戏。
2. 在 My Games 中确认 “Game is running”，Co-opWinG 会记录一次本地端口快照。
3. 打开或加入游戏房间/lobby。
4. 确认 “Room is open”，Co-opWinG 会记录第二次快照。
5. 查看两次扫描差异生成的候选端口。
6. 由用户确认并测试候选端口，再用于 Room Connection。

端口扫描只是本地观察。它不读取游戏内存、不注入游戏、不绕过 Steam，也不能证明候选端口一定可用。

## Steam-aware 提示

当本机存在 Steam 安装和运行进程信息时，Co-opWinG 可以读取本地 metadata 来生成 profile hints 和风险提示。它不会登录 Steam，不调用 Steam Web API，不绕过 Steam 认证，也不会自动把 Steamworks P2P 游戏转换成 LAN 游戏。

## LAN Discovery

LAN discovery 用于发现附近的 Co-opWinG 实例。它不会创建房间、加入房间，也不保证游戏自己的 LAN 房间列表会出现内容。

## Secondary IP

Secondary IP 位于 Advanced settings。它是可选、手动、实验性的功能。

- 默认不会自动修改网卡。
- 只有当游戏不能使用 loopback/local 地址且你理解风险时才应尝试。
- 执行前先阅读 preview/dry-run 信息。
- 测试后释放或恢复 Co-opWinG 管理的更改。

## Relay Diagnostics

Relay diagnostics 用于显示排障状态和计数器。UI 和 backend status 不应暴露原始 `relay_token`。

## Co-opWinG 不做什么

- 不是 VPN。
- 不安装虚拟网卡。
- 不安装系统驱动。
- 不注入游戏。
- 不绕过 DRM、反作弊、Steam 认证或游戏平台保护。
- 不承诺通用兼容性。

## 开发验证

在仓库根目录运行：

```powershell
python -m unittest discover -s tests
cd coopwing_client
flutter analyze
flutter test
```

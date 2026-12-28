# vein

**专为 Coding Agent 打造的形式化验证终端运行时 —— 使用 [Blood](https://blood-lang.org) 编写。**

[English](README.md) · **简体中文**

`vein` 通过单线程 `kqueue`/`epoll` 守护进程把你的 Coding Agent（Claude Code、Codex、OpenCode、交互式 Shell、构建监听任务）托管在持久化伪终端（PTY）中。关闭窗口或断开连接不断流，一眼看清哪个 Agent 正在 **working**、卡在 **blocked** 等确认、还是处于 **idle**，支持 Agent 间通过本地 Unix Socket 互相拉起、等待和发指令，并同时提供 **交互式 TUI** 和 **1.8 MB 原生 GPU 桌面监控窗**。

<p align="center">
  <img src="docs/vein-ui.png" alt="使用 Blood pkg/ui 构建的 Vein 原生 GPU 桌面监控窗" width="880"><br>
  <sub><code>vein-ui</code> —— 基于 Blood <code>pkg/ui</code> 构建的 1.8 MB 原生 GPU 桌面监控窗（零 Electron）。</sub>
</p>

## 核心特性

- **极致轻量与秒开**：`vein`（含 Daemon + CLI + VT 仿真器 + TUI）单二进制仅 **2.1 MB**，热启动中位数 **~2.5 ms**，空载守护进程内存仅 **3.0 MB RSS**；`vein-ui` 原生 GPU 桌面端仅 **1.8 MB**。
- **形式化验证的会话状态机**：使用 Blood 内置 `pkg/verify` 对完整可达状态空间做穷举模型检测（`deadlock: true`），并配合 `std.Tape` 属性测试自动收缩反例。
- **编译期线性 PTY 句柄防泄漏**：借助 Blood 线性类型系统，在编译阶段保证每个 `pty.Pty` 句柄在所有退出路径上都被精确关闭，零句柄泄漏。
- **内置 VT100 & `OSC 133` 终端仿真**：基于 Blood `pkg/vt`，`vein read` 直接输出剥离 ANSI 噪音的干净纯文本，`vein attach` 秒级还原完整带样式的实时屏幕。
- **双信号 `blocked` 阻塞识别**：融合内核态 `pty.LineMode.CanonicalNoEcho`（精准识别 `sudo`/`ssh`/`read -s` 密码输入）与屏幕尾部审批提示词启发式（`[y/N]`、`Allow once`、`Do you want to proceed` 等），第一时间标出卡住的 Agent。
- **Agent 原生协作原语**：支持 `wait --until blocked|idle|ready|exited`、`wait --output <文本>`、`keys <name> enter esc up ctrl+c`、实时 NDJSON `events` 事件流，并自带开箱即用的 [`skills/vein/SKILL.md`](skills/vein/SKILL.md)。

> **支持平台**：macOS（Apple Silicon，macOS 15+）与 Linux（`x86_64` / `arm64`），基于 Blood `0.0.25` 构建验证。

---

## 快速开始

### 1. 从源码构建

先安装 [Blood 工具链](https://github.com/anomalyco/blood#get-started)，然后执行：

```sh
git clone https://github.com/trash-boy/vein && cd vein

# 构建 CLI + 守护进程 + TUI（2.1 MB，macOS 与无头 Linux 均可直接编译）
blood pkg fetch
blood check --all-errors && blood test && blood lint
blood build vein.main -o ./vein

# 可选：构建原生 GPU 桌面监控窗（1.8 MB，macOS Metal / Linux Vulkan）
cd desktop && blood pkg fetch && blood build vein_ui.main -o ../vein-ui && cd ..
```

### 2. 启动、脱离与监控

```sh
# 后台启动 Coding Agent 或长任务（自动拉起守护进程）
./vein run --bg --name claude -- claude
./vein run --bg --name tests  -- cargo watch -x test

# 查看所有会话的实时状态（working / blocked / idle / exited）
./vein ls
# NAME              STATE      PID      ATT  DETAIL
# claude            ▲ blocked  69798    0    [approval prompt] Do you want to proceed? [y/N]
# tests             ● working  69790    0    Compiling...

# 交互式接管 —— 按 Ctrl+\ 或 Ctrl+B d 随时脱离，后台进程继续运行
./vein attach claude

# 打开终端多会话 TUI 看板
./vein tui

# 或打开原生 GPU 桌面监控窗
./vein-ui
```

### 3. 多 Agent 自动协作示例

```sh
# 启动本地开发服务并等待指定就绪日志出现
vein run --bg --name api -- npm run dev
vein wait api --output "listening on :8730" --timeout 30

# 拉起子 Agent，阻塞等待其求助或空闲，读取屏幕并用命名按键回复
vein run --bg --name reviewer -- codex
vein wait reviewer --until ready --timeout 180 --json
vein read reviewer --lines 60
vein keys reviewer y enter

# 实时订阅全部会话生命周期事件（NDJSON）
vein events
```

### 4. 可直接运行的示例脚本

[`examples/`](examples/) 目录提供了 3 个开箱即用的完整示例脚本（编译 `./vein` 后直接运行）：

- [`examples/agent-handoff.sh`](examples/agent-handoff.sh) — 拉起后台 Agent，通过 `wait --until blocked` 捕获审批提示，读取干净屏幕并用 `vein keys y enter` 自动放行。
- [`examples/dev-server-wait.sh`](examples/dev-server-wait.sh) — 后台启动服务并用 `wait --output` 精准等待端口就绪日志，最后用 `keys ctrl+c` 优雅退出。
- [`examples/event-watcher.sh`](examples/event-watcher.sh) — 使用 `vein events` 实时订阅 NDJSON 生命周期事件流。

```sh
./examples/agent-handoff.sh
./examples/dev-server-wait.sh
./examples/event-watcher.sh
```

---

## 命令速查

| 命令 | 说明 |
| --- | --- |
| `vein` | 打开交互式 TUI 看板（非 TTY 管道下自动回退为 `ls`） |
| `vein run [--bg] [--name N] [--cwd D] [-- CMD...]` | 启动持久化 PTY 会话（加 `--bg` 后台运行，否则直接进入交互） |
| `vein ls [--json]` | 列出全部会话及其 `starting / working / blocked / idle / exited` 状态 |
| `vein attach <name>` | 交互式接入会话并还原 VT 屏幕（`Ctrl+\` 或 `Ctrl+B d` 脱离） |
| `vein read <name> [--lines N] [--raw]` | 读取最近 N 行干净纯文本（默认 50 行）或原始 VT 流 |
| `vein send <name> [--no-enter] [--ctrl-c] <text...>` | 发送文本输入或 `Ctrl+C` 中断信号 |
| `vein keys <name> <key...>` | 发送命名按键（`enter`、`esc`、`up`、`down`、`left`、`right`、`tab`、`bs`、`ctrl+c` 等） |
| `vein wait <name> [--until ...] [--output TEXT] [--timeout S] [--json]` | 阻塞等待目标状态、指定输出文本出现或进程退出 |
| `vein events [--session NAME] [--count N]` | 实时输出 NDJSON 生命周期事件流（`started` / `state` / `exited` / `killed` / `attached` / `detached`） |
| `vein kill <name \| --all>` | 终止单个或全部会话 |
| `vein tui` | 多会话终端看板（`↑/↓/j/k` 切换、`Enter` 接入、`s` 发送、`n` 新建、`x` 终止、`q` 退出） |
| `vein daemon [start\|stop\|status\|--foreground]` | 管理后台 PTY 守护进程 |
| `vein-ui [--socket PATH] [--demo] [--screenshot OUT.png]` | 启动原生 GPU 桌面监控窗或离屏渲染 Retina 2x 截图 |

全局参数：`--socket PATH`（覆盖 `$VEIN_SOCKET` / `~/.vein/vein.sock`）、`-V/--version`、`-h/--help`。

---

## 形式化验证（`pkg/verify`）

[`verify_tests.blood`](verify_tests.blood) 对核心会话状态机 `SessionMachine` 做了无死锁全状态空间穷举证明，验证以下 6 条安全不变量在任意并发事件顺序下恒成立：

1. **退出单调性**：已退出会话绝不会重新复活为 `working` / `blocked` / `idle`。
2. **脱离隔离性**：客户端 `detach` 绝不会杀死或改变存活会话的状态。
3. **退出零饿死**：会话退出或被杀时，所有阻塞中的 `wait` 订阅者必然全部被唤醒。
4. **唤醒及时性**：不存在条件已满足却仍滞留等待的订阅者。
5. **连接数有界**：客户端 attach 计数永不下溢或越界。
6. **阻塞原因一致**：非 `Blocked` 状态下 `block_reason` 恒为 `None`。

运行完整验证门禁（编译检查 + 单元测试 + 模型检测 + 0 警告 Lint + 10 步真实 PTY 端到端测试）：

```sh
blood check --all-errors
blood test
blood lint
blood build vein.main -o ./vein
./scripts/e2e.sh ./vein
```

---

## 开源协议

[MIT](LICENSE)

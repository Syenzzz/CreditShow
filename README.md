<div align="center">

<br />

<a href="https://github.com/Syenzzz/CreditShow/releases/latest">
  <img src="docs/assets/hero.png" alt="CreditShow — 三家 AI 订阅余量，贴在屏边，一眼见底" width="100%" />
</a>

<br />
<br />

# CreditShow

**面向 Windows 与 macOS 的黑曜石液态玻璃 AI 订阅额度悬浮小组件**  
同屏常驻 **OpenAI Codex** · **Google Antigravity** · **Anthropic Claude** 双窗口余量

<p>
  <a href="https://github.com/Syenzzz/CreditShow/releases/latest">
    <img src="https://img.shields.io/github/v/release/Syenzzz/CreditShow?style=flat-square&label=Release&labelColor=111318&color=2A2F3A" alt="Latest Release" />
  </a>
  <a href="https://github.com/Syenzzz/CreditShow/releases/tag/v1.1.0-beta.1">
    <img src="https://img.shields.io/github/v/release/Syenzzz/CreditShow?include_prereleases&style=flat-square&label=macOS%20Beta&labelColor=111318&color=384152" alt="macOS Beta Pre-release" />
  </a>
  <a href="https://github.com/Syenzzz/CreditShow/releases">
    <img src="https://img.shields.io/github/downloads/Syenzzz/CreditShow/total?style=flat-square&label=Downloads&labelColor=111318&color=2A2F3A" alt="Downloads" />
  </a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%2F11%20%C2%B7%20macOS%2013%2B-2A2F3A?style=flat-square&labelColor=111318" alt="Platform Windows 10/11 and macOS 13+" />
  <img src="https://img.shields.io/badge/Stack-.NET%2010%20WPF%20%C2%B7%20SwiftUI%20AppKit-2A2F3A?style=flat-square&labelColor=111318" alt="Stack .NET 10 WPF and SwiftUI AppKit" />
  <a href="https://github.com/Syenzzz/CreditShow/actions/workflows/ci.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/Syenzzz/CreditShow/ci.yml?style=flat-square&label=CI&labelColor=111318&color=2A2F3A" alt="CI" />
  </a>
  <a href="https://github.com/Syenzzz/CreditShow/actions/workflows/release.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/Syenzzz/CreditShow/release.yml?style=flat-square&label=Release%20CI&labelColor=111318&color=2A2F3A" alt="Release CI" />
  </a>
</p>

<p>
  <a href="https://github.com/Syenzzz/CreditShow/releases/latest"><strong>下载 Windows 正式版</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/Syenzzz/CreditShow/releases/tag/v1.1.0-beta.1"><strong>下载 macOS Beta</strong></a>
  &nbsp;·&nbsp;
  <a href="#视觉与交互">视觉与交互</a>
  &nbsp;·&nbsp;
  <a href="#macos-实机效果">macOS 实机效果</a>
  &nbsp;·&nbsp;
  <a href="#数据源与隐私">数据源与隐私</a>
  &nbsp;·&nbsp;
  <a href="#联网更新">联网更新</a>
  &nbsp;·&nbsp;
  <a href="#快速开始">快速开始</a>
  &nbsp;·&nbsp;
  <a href="#本地开发">本地开发</a>
</p>

</div>

---

## 视觉与交互

<p align="center">
  <img src="docs/assets/design-interaction.png" alt="双层同心余量环、水滴毛细拉丝吸附与托盘微缩环" width="100%" />
</p>

- **双层同心进度环**：外环指示 **5 小时短期余量**，内环指示 **7 天周余量**；点击任意圆环弹出精确百分比、订阅档位徽章与重置倒计时，默认不堆砌常驻文字。
- **状态一目了然**：实线亮弧表示实时有效余量，虚线环表示已跨重置时刻待刷新，暗轨表示已耗尽（`0%`），低于 `1%` 时显示 `<1%` 避免误判归零。
- **液态玻璃磁吸交互**：拖离屏边聚拢为悬浮圆球，靠近屏幕四边触发毛细桥吸附；停靠顶部或底部时自动转为横排胶囊布局。支持系统“减少动态效果”无障碍开关、高刷新率显示同步与静止自动停帧。
- **托盘 / 菜单栏微缩同步**：Windows 任务栏托盘与 macOS 顶部菜单栏均会按系统浅/深色外观自适应渲染当前最低剩余弧度，悬停即可查看最低百分比。

---

## macOS 实机效果

<p align="center">
  <img src="docs/assets/macos-preview.png" alt="CreditShow macOS 原生界面 2x Retina 渲染效果：四边贴壁悬浮条、液态拖拽球与毛细桥、详情浮窗、自定义排序与浅深菜单栏双环图标" width="100%" />
</p>

- **原生 SwiftUI + AppKit**：Apple Silicon（`arm64`）与 Intel（`x86_64`）Universal 通用安装包，体积约 3.5 MB，无 Dock 图标打扰，支持跨桌面空间（Spaces）、全屏辅助悬浮与多屏/刘海屏负坐标适配。
- **独立穿透阴影层**：外围 20pt 阴影与半月弧绘制在永久穿透子窗中，交互窗口紧贴玻璃主体轮廓并按矢量路径命中，避免透明边距遮挡下方应用点击。

---

## 数据源与隐私

<p align="center">
  <img src="docs/assets/local-architecture.png" alt="三家本机官方取数通道与隐私安全保障" width="100%" />
</p>

| 服务 | 本地取数方式 | 前置条件 | 说明 |
| :--- | :--- | :--- | :--- |
| **OpenAI Codex** | `codex` CLI 本地 `rateLimits/read` | 已在本机登录 Codex CLI 订阅账号 | 仅读取账户限额，不创建会话、不消耗额外 Token；macOS 端自动兼容 Homebrew、`~/.local/bin`、`nvm`、`CODEX_HOME` 及 `Codex.app` 内置路径 |
| **Google Antigravity** | `agy usage --json` | 已在本机安装 Antigravity CLI（`agy`） | 仅使用 Antigravity App 时补装 `agy` 即可复用本地登录与订阅配额，无需改用终端；按 `poolKey` 自动合并共享配额模型组，支持在右键菜单手动标注 Google 订阅档位（`Free` / `Plus` / `Pro` / `Ultra`） |
| **Anthropic Claude** | 状态栏桥接程序（Windows：`CreditShow.StatusLineBridge.exe` / macOS：`CreditShowStatusLineBridge`） | 已启用 Claude Code | 网页、桌面与 Claude Code 共用额度；点击弹窗内「接入状态栏」一键配置，具备并发改写检查、符号链接保护、权限保留、防递归与超时透传，卸载时校验备份后无损还原原有状态栏 |

> **网络边界说明**：额度采集与账号指纹校验全部在本地完成，持久化文件仅保存展示所需的余量数值与重置时间（Windows 位于 `%LocalAppData%\CreditShow`，macOS 位于 `~/Library/Application Support/CreditShow`），自动剔除会话、工作目录与项目路径。应用发起的外部请求仅用于向 `Syenzzz/CreditShow` 检查及下载新版 Release。

---

## 联网更新

<p align="center">
  <img src="docs/assets/auto-update.png" alt="联网检测、SHA-256 校验与一键覆盖重启" width="100%" />
</p>

- **正式与测试渠道隔离**：启动 5 秒后及运行期间每 6 小时静默检测 GitHub Releases 最新稳定版；所有入口（静态清单、GitHub API 与 `403`/`429` 网页重定向回退）均自动过滤草稿、Pre-release 标记与带预发布后缀的版本，确保 Beta 预发布不会打扰正式版用户，且 Beta 版可正常发现后续正式版。
- **非打扰提示**：发现新版本时弹出暗色玻璃更新弹窗（自动弹出不抢占输入焦点），并将浮窗与托盘/菜单栏右键菜单入口切换为 `更新至 vX.Y.Z`；支持 **跳过此版本**。
- **平台升级策略**：
  - **Windows 正式版**：点击 **立即更新** 后自动下载对应安装包或轻量增量补丁、比对 `SHA-256` 摘要并防路径穿越解压，退出后自动覆盖程序目录并重启；个人配置与缓存不受影响。
  - **macOS 测试版（Beta）**：保留版本检测、更新说明查看与 **前往发布页下载**（仅打开可信 `github.com/Syenzzz/CreditShow/releases` 页面），暂禁用应用内自动替换与自动清除 quarantine 属性，请手动下载替换 `/Applications/CreditShow.app`。

---

## 快速开始

### Windows（Windows 10 / 11 x64 · 稳定版）

1. 前往 [Releases 最新正式版](https://github.com/Syenzzz/CreditShow/releases/latest) 下载 `CreditShow-v*-win-x64.zip`。
2. 解压到任意**可写目录**（如 `D:\Tools\CreditShow`，避免放入需管理员权限覆盖的 `Program Files`，以便使用一键自动更新）。
3. 双击运行 `CreditShow.exe`（发布包已内置 .NET 10 运行时，无需额外安装桌面运行环境）。
4. 默认展示 **Codex** 与 **Antigravity**，如需显示 **Claude**，右键浮窗或系统托盘勾选 `Claude` 并在详情弹窗中点击 **接入状态栏**。

### macOS（macOS 13+ · Apple Silicon & Intel Universal · Beta）

1. 前往 [v1.1.0-beta.1 Pre-release](https://github.com/Syenzzz/CreditShow/releases/tag/v1.1.0-beta.1)（或 [Releases 列表](https://github.com/Syenzzz/CreditShow/releases)）下载 `CreditShow-v*-macos-universal.zip` 并核对发布页提供的 `SHA-256` 摘要。
2. 解压后请先将 `CreditShow.app` 拖入 `/Applications`（或 `~/Applications`）再运行；若从临时目录、只读卷或磁盘映像运行，仍可查看额度，但会自动拦截写入 Claude 配置与登录项路径。
3. **签名与首次打开说明**：当前 macOS 测试版仅使用本地 ad-hoc 签名，**未经过 Apple Developer ID 签名与公证（Notarization）**。首次运行若被 Gatekeeper 拦阻，请在确认来自官方 GitHub Releases 后右键选择 **打开**，或在终端手动执行：
   ```bash
   xattr -dr com.apple.quarantine /Applications/CreditShow.app
   open /Applications/CreditShow.app
   ```
4. 默认展示 **Codex** 与 **Antigravity**，且新安装**默认关闭开机自启**；如需接入 **Claude** 或启用开机自启，右键浮窗或右键点击顶部菜单栏微缩环按需开启（开机自启通过 `~/Library/LaunchAgents/com.syenzzz.creditshow.plist` 管理）。

### 常用交互与快捷键

| 操作 | 效果 |
| :--- | :--- |
| 左键点击圆环 | 展开 / 切换 / 收起该服务的额度详情弹窗 |
| 拖拽主体 | 自由移动或贴边吸附（支持四边与多显示器跨缩放） |
| 右键浮窗 / 托盘（菜单栏）图标 | 切换显示服务、设置 Google 订阅徽章、自定义排序、贴边吸附、开机自启、检查更新 |
| 左键点击托盘 / 菜单栏图标 | 快速呼出并置前浮窗 |
| `F5` / `Ctrl + R`（Windows）· `⌘ + R`（macOS） | 立即刷新当前显示的服务额度（默认每 5 分钟自动刷新） |
| `Esc` | 关闭当前打开的详情弹窗、排序弹窗或更新弹窗 |

<details>
<summary><strong>命令行参数与环境变量（可选）</strong></summary>

#### 命令行参数

```powershell
# Windows：手动安装 / 无损卸载 Claude Code 状态栏桥接
.\CreditShow.exe --install-claude-bridge
.\CreditShow.exe --uninstall-claude-bridge
```

```bash
# macOS：手动安装 / 无损卸载 Claude Code 状态栏桥接
/Applications/CreditShow.app/Contents/MacOS/CreditShow --install-claude-bridge
/Applications/CreditShow.app/Contents/MacOS/CreditShow --uninstall-claude-bridge

# macOS：离屏导出 2x Retina UI 预览截图 / 矢量 AppIcon.iconset
/Applications/CreditShow.app/Contents/MacOS/CreditShow --render-previews ./previews
/Applications/CreditShow.app/Contents/MacOS/CreditShow --render-app-icon ./AppIcon.iconset
```

#### 环境变量

macOS 端 CLI 路径查找优先级：`settings.json` 显式路径 > 进程环境变量 > `PATH` 与常见工具目录自动发现 > 默认应用内置路径。

| 变量名 | 说明 |
| :--- | :--- |
| `CREDITSHOW_DISABLE_UPDATE_CHECK` | 设为任意非空值以关闭启动及后台定时更新检测 |
| `CREDITSHOW_DATA_DIR` | 指定配置、快照缓存与更新暂存目录（Windows 默认 `%LocalAppData%\CreditShow`，macOS 默认 `~/Library/Application Support/CreditShow`） |
| `CREDITSHOW_CODEX_PATH` | 显式覆盖 `codex` 可执行文件路径（macOS） |
| `CREDITSHOW_AGY_PATH` | 显式覆盖 `agy` 可执行文件路径 |
| `CREDITSHOW_CLAUDE_PATH` | 显式覆盖 `claude` 可执行文件路径（macOS） |
| `CODEX_HOME` | 自定义 Codex 配置目录，自动透传给 `codex app-server` 子进程 |
| `CLAUDE_CONFIG_DIR` | 自定义 Claude Code 配置目录（与官方 CLI 约定一致） |
| `CREDITSHOW_CLAUDE_SETTINGS` | 显式覆盖 Claude `settings.json` 路径 |
| `CREDITSHOW_CLAUDE_USER_STATE` | 显式覆盖 Claude `.claude.json` 路径 |

</details>

---

## 项目结构

```text
CreditShow/
├── .github/workflows/
│   ├── ci.yml                          # Push / PR 自动运行 Windows + macOS ARM64/Intel 双架构同包冒烟与 UI 预览
│   └── release.yml                     # 推送 v* 标签后严格校验版本、双架构同包验证并发布稳定版或 Pre-release
├── scripts/
│   └── parse-release-tag.py            # 统一语义化标签解析与单调 CFBundleVersion 计算
├── Directory.Build.props               # 统一版本号与程序集元数据
├── CreditShow.slnx                     # Windows .NET 10 解决方案入口
├── docs/assets/                        # README 视觉展示配图（含 macOS 2x 渲染实拍）
├── src/
│   ├── CreditShow/                     # Windows WPF 桌面浮窗、液态玻璃绘制、系统托盘与更新弹窗
│   ├── CreditShow.Core/                # .NET 跨平台核心库（三家 Provider、刷新协调、设置与更新）
│   └── CreditShow.StatusLineBridge/    # Windows / .NET Claude Code 状态栏透明转接程序
├── macos/
│   ├── Package.swift                   # macOS Swift Package 入口（macOS 13+）
│   ├── scripts/
│   │   ├── package-app.sh              # 生成 AppIcon.icns、构建 Universal CreditShow.app 与 zip
│   │   └── smoke-test.sh               # 双架构、plist、图标、桥接、LaunchServices 就绪与预览图冒烟校验
│   ├── Sources/
│   │   ├── CreditShowCore/             # macOS 原生核心库（三家 Provider、安全守卫、多屏/拖拽/动画数学、更新器）
│   │   ├── CreditShowMac/              # 原生 AppKit + SwiftUI 黑曜石液态玻璃浮窗、菜单栏与离屏预览渲染器
│   │   └── CreditShowStatusLineBridge/ # 原生毫秒级启动 Claude Code 状态栏转接程序
│   └── Tests/CreditShowCoreTests/      # macOS XCTest 核心单元测试
└── tests/
    ├── SharedFixtures/                 # Windows 与 macOS 双端共享的脱敏 JSON 回归夹具
    └── CreditShow.Tests/               # Windows 单元测试与模拟 HTTP/UI 测试套件
```

---

## 本地开发

### Windows

需要 Windows 10/11 与 [.NET 10 SDK](https://dotnet.microsoft.com/)：

```powershell
# Release 编译
dotnet build CreditShow.slnx -c Release

# 运行全部单元测试
dotnet run --project tests/CreditShow.Tests/CreditShow.Tests.csproj -c Release

# 发布自包含 win-x64 独立便携版
dotnet publish src/CreditShow/CreditShow.csproj -c Release -r win-x64 --self-contained true -p:DebugType=None -p:DebugSymbols=false -o dist/CreditShow-win-x64
```

### macOS

需要 macOS 13+ 与 Xcode 15+（或 Swift 5.9+ Command Line Tools）：

```bash
# 运行 macOS 核心单元测试
cd macos && swift test

# 构建并打包 Universal (Apple Silicon + Intel) CreditShow.app（含 AppIcon.icns）
bash macos/scripts/package-app.sh --version 1.1.0-beta.1 --output dist

# 对解压后的最终安装包运行全量冒烟测试并导出 2x UI 预览图
bash macos/scripts/smoke-test.sh dist/CreditShow.app preview-output --expected-version 1.1.0-beta.1
```

### 发布新版本

仓库已集成 [release.yml](.github/workflows/release.yml) 工作流，支持严格校验稳定版（`vX.Y.Z`）与预发布版（`vX.Y.Z-(alpha|beta|rc).N`）：

```powershell
# 示例：发布预发布测试版（自动标为 Pre-release 且不影响 Latest 正式渠道）
git tag -a v1.1.0-beta.1 -m "CreditShow v1.1.0-beta.1"
git push origin v1.1.0-beta.1

# 示例：发布正式版（同时更新 Latest 与 latest.json）
git tag -a v1.1.0 -m "CreditShow v1.1.0"
git push origin main --tags
```

工作流会自动执行标签校验、Windows 构建与测试、macOS Universal 打包、ARM64 与 Intel（`macos-15-intel`）同包 SHA-256 冒烟验证，全部通过后才发布对应附件与多平台 `latest.json`。

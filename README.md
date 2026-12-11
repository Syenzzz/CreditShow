<div align="center">

<br />

<a href="https://github.com/Syenzzz/CreditShow/releases/latest">
  <img src="docs/assets/hero.png" alt="CreditShow — 三家 AI 订阅余量，贴在屏边，一眼见底" width="100%" />
</a>

<br />
<br />

# CreditShow

**面向 Windows 的黑曜石液态玻璃 AI 订阅额度悬浮小组件**  
同屏常驻 **OpenAI Codex** · **Google Antigravity** · **Anthropic Claude** 双窗口余量

<p>
  <a href="https://github.com/Syenzzz/CreditShow/releases/latest">
    <img src="https://img.shields.io/github/v/release/Syenzzz/CreditShow?style=flat-square&label=Release&labelColor=111318&color=2A2F3A" alt="Latest Release" />
  </a>
  <a href="https://github.com/Syenzzz/CreditShow/releases">
    <img src="https://img.shields.io/github/downloads/Syenzzz/CreditShow/total?style=flat-square&label=Downloads&labelColor=111318&color=2A2F3A" alt="Downloads" />
  </a>
  <img src="https://img.shields.io/badge/Platform-Windows%2010%20%2F%2011%20x64-2A2F3A?style=flat-square&labelColor=111318" alt="Platform Windows 10/11 x64" />
  <img src="https://img.shields.io/badge/Stack-.NET%2010%20%C2%B7%20WPF-2A2F3A?style=flat-square&labelColor=111318" alt="Stack .NET 10 WPF" />
  <a href="https://github.com/Syenzzz/CreditShow/actions/workflows/release.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/Syenzzz/CreditShow/release.yml?style=flat-square&label=Release%20CI&labelColor=111318&color=2A2F3A" alt="Release CI" />
  </a>
</p>

<p>
  <a href="https://github.com/Syenzzz/CreditShow/releases/latest"><strong>下载最新版</strong></a>
  &nbsp;·&nbsp;
  <a href="#视觉与交互">视觉与交互</a>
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
- **液态玻璃磁吸交互**：拖离屏边聚拢为悬浮圆球，靠近屏幕四边触发毛细桥吸附；停靠顶部或底部时自动转为横排胶囊布局。
- **托盘微缩同步**：收起到系统托盘后，任务栏图标仍会按浅/深色任务栏主题自适应渲染当前最低剩余弧度，悬停即可查看最低百分比。

---

## 数据源与隐私

<p align="center">
  <img src="docs/assets/local-architecture.png" alt="三家本机官方取数通道与隐私安全保障" width="100%" />
</p>

| 服务 | 本地取数方式 | 前置条件 | 说明 |
| :--- | :--- | :--- | :--- |
| **OpenAI Codex** | `codex` CLI 本地 `rateLimits/read` | 已在本机登录 Codex CLI 订阅账号 | 仅读取账户限额，不创建会话、不消耗额外 Token |
| **Google Antigravity** | `agy usage --json` | 已在本机安装 Antigravity CLI（`agy`） | 仅使用 Antigravity App 时补装 `agy` 即可复用本地登录与订阅配额，无需改用终端；自动合并共享配额模型组，支持在右键菜单手动标注 Google 订阅档位（`Free` / `Plus` / `Pro` / `Ultra`） |
| **Anthropic Claude** | `CreditShow.StatusLineBridge.exe` 状态栏桥接 | 已启用 Claude Code | 网页、桌面与 Claude Code 共用额度；点击弹窗内「接入状态栏」一键配置，卸载时无损还原原有状态栏 |

> **网络边界说明**：额度采集与账号指纹校验全部在本地完成，持久化文件仅保存展示所需的余量数值与重置时间（位于 `%LocalAppData%\CreditShow`），自动剔除会话、工作目录与项目路径。应用发起的外部请求仅用于向 `Syenzzz/CreditShow` 检查及下载新版 Release。

---

## 联网更新

<p align="center">
  <img src="docs/assets/auto-update.png" alt="联网检测、SHA-256 校验与一键覆盖重启" width="100%" />
</p>

- **自动感知**：启动 5 秒后及运行期间每 6 小时静默检测 GitHub Releases 最新稳定版；若遇到公共出口 IP 的 GitHub API 限流（`403` / `429`），自动回退至 `releases/latest` 网页重定向检测。
- **非打扰提示**：发现新版本时同步推送系统托盘通知与暗色玻璃更新弹窗（自动弹出不抢占输入焦点），并将浮窗与托盘右键菜单入口切换为 `更新至 vX.Y.Z`；支持 **跳过此版本**。
- **安全升级**：点击 **立即更新** 后自动下载压缩包、比对 GitHub Release 提供的 `SHA-256` 摘要并做防路径穿越解压，退出后自动覆盖程序目录并重启；个人配置与缓存保留在 `%LocalAppData%\CreditShow` 中不受影响。

---

## 快速开始

1. 前往 [Releases 页面](https://github.com/Syenzzz/CreditShow/releases/latest) 下载 `CreditShow-v*-win-x64.zip`。
2. 解压到任意**可写目录**（如 `D:\Tools\CreditShow`，避免放入需管理员权限覆盖的 `Program Files`，以便使用一键自动更新）。
3. 双击运行 `CreditShow.exe`（发布包已内置 .NET 10 运行时，无需额外安装桌面运行环境）。
4. 默认展示 **Codex** 与 **Antigravity**，如需显示 **Claude**，右键浮窗或系统托盘勾选 `Claude` 并在详情弹窗中点击 **接入状态栏**。

### 常用交互与快捷键

| 操作 | 效果 |
| :--- | :--- |
| 左键点击圆环 | 展开 / 切换 / 收起该服务的额度详情弹窗 |
| 拖拽主体 | 自由移动或贴边吸附（支持四边与多显示器跨 DPI） |
| 右键浮窗 / 托盘图标 | 切换显示服务、设置 Google 订阅徽章、置顶、贴边吸附、开机自启、检查更新 |
| 左键点击托盘图标 | 快速隐藏到托盘或恢复显示浮窗 |
| `F5` / `Ctrl + R` | 立即刷新当前显示的服务额度（默认每 5 分钟自动刷新） |
| `Esc` | 关闭当前打开的详情弹窗或更新弹窗 |

<details>
<summary><strong>命令行参数与环境变量（可选）</strong></summary>

#### 命令行参数

```powershell
# 手动安装 / 无损卸载 Claude Code 状态栏桥接
.\CreditShow.exe --install-claude-bridge
.\CreditShow.exe --uninstall-claude-bridge
```

#### 环境变量

| 变量名 | 说明 |
| :--- | :--- |
| `CREDITSHOW_DISABLE_UPDATE_CHECK` | 设为任意非空值以关闭启动及后台定时更新检测 |
| `CREDITSHOW_DATA_DIR` | 指定配置、快照缓存与更新暂存目录（默认 `%LocalAppData%\CreditShow`） |
| `CREDITSHOW_AGY_PATH` | 显式覆盖 `agy.exe` 路径（未设置时自动查找 `PATH` 与 `%LocalAppData%\agy\bin\agy.exe`） |
| `CLAUDE_CONFIG_DIR` | 自定义 Claude Code 配置目录（与官方 CLI 约定一致） |
| `CREDITSHOW_CLAUDE_SETTINGS` | 显式覆盖 Claude `settings.json` 路径 |
| `CREDITSHOW_CLAUDE_USER_STATE` | 显式覆盖 Claude `.claude.json` 路径 |

</details>

---

## 项目结构

```text
CreditShow/
├── .github/workflows/release.yml       # 推送 v* 标签后自动测试、打包与发布 Release
├── Directory.Build.props               # 统一版本号与程序集元数据
├── CreditShow.slnx                     # .NET 10 解决方案入口
├── docs/assets/                        # README 视觉展示配图
├── src/
│   ├── CreditShow/                     # WPF 桌面浮窗、液态玻璃绘制、系统托盘与更新弹窗
│   ├── CreditShow.Core/                # 三家 Provider、刷新协调、设置存储与联网更新核心
│   └── CreditShow.StatusLineBridge/    # Claude Code 官方状态栏透明转接可执行程序
└── tests/
    └── CreditShow.Tests/               # 单元测试与脱敏 JSON 测试夹具
```

---

## 本地开发

需要 Windows 10/11 与 [.NET 10 SDK](https://dotnet.microsoft.com/)：

```powershell
# Release 编译
dotnet build CreditShow.slnx -c Release

# 运行全部单元测试
dotnet run --project tests/CreditShow.Tests/CreditShow.Tests.csproj -c Release

# 发布自包含 win-x64 独立便携版
dotnet publish src/CreditShow/CreditShow.csproj -c Release -r win-x64 --self-contained true -p:DebugType=None -p:DebugSymbols=false -o dist/CreditShow-win-x64
```

### 发布新版本

仓库已集成 [release.yml](.github/workflows/release.yml) 工作流。发布新版本时更新 [Directory.Build.props](Directory.Build.props) 中的 `<Version>`，提交并推送对应的语义化标签即可：

```powershell
git tag -a v1.1.0 -m "CreditShow v1.1.0"
git push origin main --tags
```

工作流会自动执行测试、生成 `CreditShow-v1.1.0-win-x64.zip` 并发布为新的 GitHub Release，已下载旧版本的客户端随后将同步收到更新提示。

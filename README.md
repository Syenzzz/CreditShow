# CreditShow

Windows 桌面 AI 订阅额度悬浮小组件，原生 WPF + .NET 10 编写，以黑曜石液态玻璃水滴形态贴合屏幕边缘，实时显示 **Codex**、**Antigravity** 与 **Claude** 的剩余额度。

## 核心特性

- **双层同心余量环**：外圈代表 5 小时短期余量，内圈代表 7 天周余量，点击圆环展开精确百分比、订阅档位与重置倒计时。
- **液态玻璃磁吸交互**：支持自由拖拽、贴边自动吸附（顶部/底部自动切换横排），收起后系统托盘同步渲染最低余量环。
- **纯本地取数**：直接复用本机已登录的官方 CLI 与 Claude Code 状态栏桥接，无需填写 API Key，不经过任何第三方服务器。
- **联网更新与一键升级**：启动及后台定时检测 GitHub Releases 新版本，发布新版本后已下载用户自动收到托盘与弹窗提示，支持一键下载校验、覆盖并重启。

## 快速开始

1. 前往 [Releases](https://github.com/Syenzzz/CreditShow/releases/latest) 下载最新的 `CreditShow-v*-win-x64.zip`。
2. 解压到任意可写目录，双击运行 `CreditShow.exe`（压缩包已内置 .NET 10 运行时，无需额外安装环境）。
3. 右键浮窗或系统托盘图标可切换显示的服务、设置置顶/贴边/开机自启，或手动点击 **检查更新**。

## 本地开发与测试

需要安装 [.NET 10 SDK](https://dotnet.microsoft.com/)（Windows 10/11）：

```powershell
# 编译
dotnet build CreditShow.slnx -c Release

# 运行单元测试
dotnet run --project tests/CreditShow.Tests/CreditShow.Tests.csproj -c Release

# 打包独立便携版（win-x64）
dotnet publish src/CreditShow/CreditShow.csproj -c Release -r win-x64 --self-contained true -o dist/CreditShow-win-x64
```

## 发布新版本（维护者说明）

仓库已内置 GitHub Actions 自动构建发布流（`.github/workflows/release.yml`）。后续发布新版本只需更新 `Directory.Build.props` 中的 `<Version>`，提交并推送形如 `v1.1.0` 的标签：

```powershell
git tag v1.1.0
git push origin main --tags
```

GitHub Actions 会自动运行测试、打包 `CreditShow-v1.1.0-win-x64.zip` 并发布 GitHub Release，已安装旧版本的用户将在下次启动或后台轮询时自动收到更新提示。

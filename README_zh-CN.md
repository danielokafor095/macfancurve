<p align="center">
  <img src="assets/app-icon.png" width="104" alt="MacFanCurve 图标">
</p>

<h1 align="center">MacFanCurve</h1>

<p align="center">
  适用于 Apple Silicon Mac 的开源风扇温控曲线与温度监测工具（macOS 15.7+）。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.7%2B-000000?logo=apple&logoColor=white" alt="macOS 15.7+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-2563EB" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift 6.2">
  <a href="CHANGELOG.md"><img src="https://img.shields.io/badge/Version-1.0.3-16A34A" alt="Version 1.0.3"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-64748B" alt="MIT License"></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/curve-editor-zh-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/curve-editor-zh-light.png">
    <img alt="MacFanCurve 温控曲线编辑器" src="assets/curve-editor-zh-light.png" width="800">
  </picture>
</p>

## 核心功能

- 完全免费开源，内置 3 套常用温控预设（静音、均衡、性能），支持不限数量创建自定义风扇策略。
- 提供交互式温度-转速曲线编辑器，支持绑定 7 类温度源（CPU 平均、GPU 平均、CPU / GPU 较高、最高单核、SSD 存储、电池、机身与环境），同时支持固定转速、系统控制和全速散热模式。
- 支持单风扇、双风扇及多风扇 Mac 的联动或独立转速控制，无风扇的 MacBook Air 自动提供只读温度监测。
- 原生 macOS 菜单栏应用，后台资源占用低，自动适配刘海屏菜单栏布局，并支持登录时静默启动。
- 实时监测 CPU（性能核与能效核）、GPU、SSD、电池与机身传感器温度，并记录 24 小时温度趋势图。
- 退出应用、程序异常或温度过高时，自动将风扇控制权交回 macOS。
- 内置 8 种语言（`English`、`简体中文`、`繁體中文`、`日本語`、`한국어`、`Deutsch`、`Français`、`Español`），支持应用内即时切换。

## 界面预览

### 固定转速控制

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/fixed-speed-zh-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/fixed-speed-zh-light.png">
    <img alt="MacFanCurve 固定转速控制" src="assets/fixed-speed-zh-light.png" width="800">
  </picture>
</p>

### 温度监测

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/thermal-monitor-zh-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/thermal-monitor-zh-light.png">
    <img alt="MacFanCurve 温度监测" src="assets/thermal-monitor-zh-light.png" width="800">
  </picture>
</p>

### 菜单栏布局

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/menubar-zh-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/menubar-zh-light.png">
    <img alt="MacFanCurve 菜单栏布局" src="assets/menubar-zh-light.png" width="534">
  </picture>
</p>

### 通用设置

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/settings-zh-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/settings-zh-light.png">
    <img alt="MacFanCurve 通用设置" src="assets/settings-zh-light.png" width="800">
  </picture>
</p>

## 安装

> [!NOTE]
> - **首次启动放行**：预构建包目前采用 ad-hoc 签名，首次打开如遇 macOS Gatekeeper 拦截，可运行 `xattr -dr com.apple.quarantine /Applications/MacFanCurve.app`，或在 **系统设置 → 隐私与安全性** 中允许打开。
> - **后台调速服务**：在 Apple Silicon 上调节风扇转速需要安装本地后台服务（`org.macfancurve.helper`），仅首次应用手动或曲线策略时弹出一次管理员授权；取消授权可继续只读监测。

### Homebrew

```bash
brew install --cask danielokafor095/tap/macfancurve
```

### DMG / ZIP 下载

前往 Releases 页面下载 `MacFanCurve-1.0.3-arm64.dmg`（推荐），打开后将 `MacFanCurve.app` 拖入 `/Applications`；页面同时提供 `MacFanCurve-1.0.3-arm64.zip`。

### 从源码构建

需要在 Apple Silicon Mac 上安装包含 Swift 6.2+ 的 Xcode 或 Command Line Tools：

```bash
git clone https://github.com/danielokafor095/macfancurve.git
cd macfancurve
./scripts/build-app.sh
./scripts/build-dmg.sh   # 可选：打包 dist/MacFanCurve-1.0.3-arm64.dmg
cp -R dist/MacFanCurve.app /Applications/
```

## 卸载

### 通过 Homebrew 安装

```bash
# 停止并移除后台服务（自动恢复 macOS 风扇控制）及应用
brew uninstall --cask macfancurve

# 可选：改用此命令一并清理已保存的温控策略与温度历史
brew uninstall --cask --zap macfancurve
```

### 通过 DMG / ZIP 或源码安装

```bash
# 停止并移除后台服务（自动恢复 macOS 风扇控制）
sudo bash -c '/bin/launchctl bootout system/org.macfancurve.helper 2>/dev/null || true; rm -f /Library/LaunchDaemons/org.macfancurve.helper.plist /Library/PrivilegedHelperTools/org.macfancurve.helper /var/run/org.macfancurve.helper.sock /var/log/org.macfancurve.helper.log'

# 删除应用程序
rm -rf /Applications/MacFanCurve.app

# 可选：清理已保存的温控策略与温度历史
rm -rf "$HOME/Library/Application Support/MacFanCurve"
```

## 致谢

MacFanCurve 的风扇控制流程与温度传感器监测设计受到 [Macs Fan Control](https://crystalidea.com/macs-fan-control) 与 [iStat Menus](https://bjango.com/mac/istatmenus/) 的启发。

## 开源协议

基于 [MIT License](LICENSE) 开源。版本变更记录见 [CHANGELOG.md](CHANGELOG.md)。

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
  <a href="CHANGELOG.md"><img src="https://img.shields.io/badge/Version-1.0.0-16A34A" alt="Version 1.0.0"></a>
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

- 免费自定义风扇策略：提供交互式温度-转速曲线编辑器，支持绑定指定温度传感器，同时支持固定转速、系统控制和全速散热。
- 支持单风扇、双风扇及多风扇 Mac 的联动或独立转速控制，无风扇的 MacBook Air 自动提供只读温度监测。
- 实时监测 CPU（性能核与能效核）、GPU、SSD、电池与机身传感器温度，并记录 24 小时温度趋势图。
- 原生 macOS 菜单栏应用，后台资源占用低，自动适配刘海屏菜单栏布局，并支持登录时静默启动。
- 内置 8 种语言（`English`、`简体中文`、`繁體中文`、`日本語`、`한국어`、`Deutsch`、`Français`、`Español`），支持应用内即时切换。
- 退出应用、程序异常或温度过高时，自动将风扇控制权交回 macOS。

## 界面预览

### 温度监测

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/thermal-monitor-zh-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/thermal-monitor-zh-light.png">
    <img alt="MacFanCurve 温度监测" src="assets/thermal-monitor-zh-light.png" width="800">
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

### Homebrew

```bash
brew install --cask danielokafor095/tap/macfancurve
```

### DMG / ZIP 下载

推荐在 Releases 页面下载 `MacFanCurve-1.0.0-arm64.dmg`，打开后将 `MacFanCurve.app` 拖入 `/Applications`（同时提供 `MacFanCurve-1.0.0-arm64.zip`）。由于预构建包采用 ad-hoc 签名，首次打开如遇 macOS 拦截，可运行 `xattr -cr /Applications/MacFanCurve.app`。

### 从源码构建

需要在 Apple Silicon Mac 上安装包含 Swift 6.2+ 的 Xcode 或 Command Line Tools：

```bash
git clone https://github.com/danielokafor095/macfancurve.git
cd macfancurve
./scripts/build-app.sh
./scripts/build-dmg.sh   # 可选：打包 dist/MacFanCurve-1.0.0-arm64.dmg
cp -R dist/MacFanCurve.app /Applications/
```

在 Apple Silicon 上调节风扇转速需要安装本地后台服务（`org.macfancurve.helper`），仅在首次应用手动或曲线策略时弹出一次 macOS 管理员授权提示；取消授权将继续保持只读监测。

## 卸载

停止并移除后台服务（会自动恢复 macOS 自动风扇控制），再删除应用程序：

```bash
sudo ./scripts/uninstall-helper.sh
rm -rf /Applications/MacFanCurve.app
```

如需一并清理已保存的策略和温度历史，可删除 `~/Library/Application Support/MacFanCurve`。

## 致谢

MacFanCurve 的风扇控制流程与温度传感器监测设计受到 [Macs Fan Control](https://crystalidea.com/macs-fan-control) 与 [iStat Menus](https://bjango.com/mac/istatmenus/) 的启发。

## 开源协议

基于 [MIT License](LICENSE) 开源。版本变更记录见 [CHANGELOG.md](CHANGELOG.md)。

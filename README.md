# RelayShelf

RelayShelf 是一个原生 macOS 菜单栏临时暂存架：把文件、文件夹、图片/截图、链接和文字放进浮窗，切到目标窗口或另一块显示器后，再拖到需要的地方。使用 Swift、AppKit 和 Swift Package Manager 实现。

## 功能

- 常驻菜单栏，不占用 Dock；带明确的“退出 RelayShelf”入口。
- 菜单栏手动显示/隐藏，或使用可配置的全局快捷键，默认 `⌥⌘R`。
- 拖动文件时，在屏幕可用外边缘停留约 0.6 秒可召出浮窗；普通鼠标移动和屏幕之间的接缝不会触发。
- 支持本地文件、文件夹、图片、URL 和纯文本；支持多选、移除、拖动排序和批量拖出。
- 文件默认保存引用；剪贴板图片或截图保存在应用数据目录。拖出使用复制语义，移除卡片不会删除原文件。
- 多显示器共享同一份内容状态，每块屏幕可独立召唤；窗口会避开菜单栏和 Dock。
- 菜单栏图标与多个菜单入口；可设置快捷键、边缘手势和停留时间。
- 原生浮窗支持浅色/深色模式、图钉固定、键盘操作和失效文件状态提示。

## 构建

需要 macOS 14+ 和 Swift 5.9+ 工具链。GitHub 仓库提供源码，不包含预编译的 `.app`。克隆仓库后，在项目根目录构建并启动：

```bash
git clone https://github.com/RuitianXu/RelayShelf.git
cd RelayShelf
./Scripts/build_app.sh
open RelayShelf.app
```

构建成功后，也可在 Finder 中双击根目录的 `RelayShelf.app`。

`Scripts/build_app.sh` 会编译 Release、生成 bundle 并做本地 ad-hoc 签名。机器上只安装了 Command Line Tools 时也可以构建。

额外检查：

```bash
./Scripts/run_checks.sh
```

请先退出正在运行的 RelayShelf。

## 使用

启动后浮窗出现在当前鼠标所在屏幕的可用边缘，普通显示不主动抢占其他应用的焦点。点击菜单栏图标可显示/隐藏、在全部屏幕显示、从剪贴板添加内容、打开设置或退出。

- **放置内容**：把文件、图片、链接或文字拖到浮窗；也可以点“粘贴剪贴板”。
- **移动窗口**：拖动顶部标题区域，位置会在本次运行中记住。边缘手势再次召出时会贴回触发的屏幕边缘。
- **选择**：单击选择，⌘ 单击切换，⇧ 单击范围选择，`⌘A` 全选。
- **移除**：卡片右上角 ×、`Delete` 或右键菜单。
- **顺序**：拖动卡片到间隙，或用右键菜单、`⌥←` / `⌥→`。
- **拖出**：选中一项或多项后拖到 Finder、浏览器或编辑器。
- **固定**：标题栏图钉；未固定时，成功拖出内容后面板自动收起。
- **键盘模式**：点击标题栏键盘按钮或使用菜单“键盘打开暂存架”，然后可用方向键、`⇧`、`⌥`、`Return`、`Delete`、`⌘A`、`⌘C`、`⌘V`、`P` 和 `Esc`。

## 数据与隐私

应用数据保存在 `~/Library/Application Support/RelayShelf/`：

```text
shelf.json   暂存卡片
Assets/      RelayShelf 管理的图片副本
Backups/     无法读取的数据文件备份
```

所有数据只保存在本机，不接入网络服务，也不监听键盘输入。剪贴板只在拖放或你主动粘贴时读取。

## 目录

```text
Sources/RelayShelfCore/   数据、持久化、多屏边界与停留逻辑
Sources/RelayShelf/       AppKit 菜单栏应用与浮窗
Tests/                    核心单元测试
Resources/                Info.plist 与应用图标
Scripts/                  构建和检查脚本
```

## 许可证

RelayShelf 采用 [MIT License](LICENSE) 开源许可证。

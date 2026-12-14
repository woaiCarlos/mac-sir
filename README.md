# mac-sir

用 **Apple TV Siri Remote（A1962）** 控制 Mac 的菜单栏小工具。按键映射、触摸面当触控板、边缘滚动、手势、按住 Siri 说话走虚拟麦克风、电量显示，都在一个常驻菜单栏的 app 里。

> 只支持 A1962（一代 PID `0x0266` / 二代 PID `0x026D`）。
> A2854、A2540 等新代遥控器不在范围内：它们的输入报告格式不同。

## 它做什么

| 能力 | 说明 |
|---|---|
| 按键映射 | 16 个按键各自映射到键盘按键、鼠标键、快捷键、文本、脚本、系统动作或启动某个 app |
| 触摸面当触控板 | 手指放上去就移动指针，不用按压；速度、死区、曲线、轴向可调 |
| 点击与拖拽 | 轻触左键、长按拖拽、中键/右键可绑到任意键上 |
| 边缘滚动 | 触摸面一侧的窄条变成滚轮，带惯性；默认关闭 |
| 手势 | 长按、双击、双键组合，每个手势可以给不同动作 |
| 按 app 切换映射 | 前台 app 变化时自动切换配置集 |
| 语音转写 | 按住 Siri 键，遥控器麦克风的音频经虚拟声卡送进系统听写，文字落进当前输入框 |
| 电量 | 读 BLE 电池服务，显示在状态面板 |
| 连接岛 | 遥控器连上时弹出一个材质胶囊（型号 + 电量），几秒后收起 |
| 自检 | 一个不依赖 XCTest 的 `remote-selftest`，覆盖协议解码、指针滤波、动作映射等纯逻辑 |

## 构建

需要 macOS 13 以上和 Xcode 命令行工具（Swift 5.9 以上）。不需要 Xcode 工程，纯 SwiftPM。

```bash
git clone https://github.com/woaiCarlos/mac-sir.git
cd mac-sir
swift build -c release
```

产物在 `.build/release/`：

- `mac-sir` —— 菜单栏 app 的可执行文件
- `remote-cli` —— 命令行调试工具
- `remote-selftest` —— 自检
- `mac-sir-hci-daemon` —— 特权抓包守护进程（可选）

### 打成 .app

```bash
scripts/build-app.sh
open dist/mac-sir.app
```

`build-app.sh` 用 ad-hoc 签名。想要稳定的签名身份（重建之后辅助功能、输入监控授权不被清掉），把身份名放进环境变量：

```bash
A1962_SIGN_IDENTITY="Your Local Identity" scripts/build-app.sh
```

身份必须在登录钥匙串里，仓库里不带任何钥匙串或证书。

### 自检

```bash
swift run -c release remote-selftest
```

全部通过时最后一行是 `all N checks passed`，任何一项失败退出码非零。

## 运行

第一次打开时按引导给权限：

- **辅助功能** —— 注入键盘/鼠标事件
- **输入监控** —— 读遥控器的 HID 报告
- **蓝牙** —— 读电量
- **麦克风 / 语音识别** —— 只在用语音转写时需要

权限在设置窗口的「权限」页里能看到状态并直接跳转系统设置。app 是菜单栏程序，没有 Dock 图标。

## 可选组件

### 虚拟声卡（语音转写用）

语音转写要把遥控器麦克风的音频送进系统听写，需要一个 HAL 虚拟麦克风插件：

```bash
scripts/build-driver.sh            # 构建 dist/A1962Audio.driver
sudo scripts/install-driver.sh     # 装进 /Library/Audio/Plug-Ins/HAL 并重启 coreaudiod
sudo scripts/uninstall-driver.sh   # 卸载
```

装上之后系统里多一个输入设备，app 的「语音」页可以让听写用它。不用语音功能就不必装。

### HCI 抓包守护进程（调试用）

```bash
sudo scripts/install-hci-daemon.sh     # 安装 launchd 守护进程
sudo scripts/uninstall-hci-daemon.sh   # 卸载
```

守护进程以 root 运行，按需调用 Apple 的 `packetlogger` 抓蓝牙包，抓到的数据通过 `/var/run/mac-sir/hci.sock` 交给 app 的 HCI 面板。没有这个守护进程，app 的其余功能照常工作。

## 命令行

`remote-cli` 用来单独验证链路，不启动界面：

```bash
remote-cli                 # 监听并打印按键/触摸事件
remote-cli --learn         # 打印每次按下的原始 usage，写映射表时用
remote-cli --probe-hid     # 打印遥控器的原始 HID 报告
remote-cli --battery 8     # 读 8 秒电量
remote-cli --seconds 60    # 60 秒后退出
```

完整参数见 `Sources/RemoteCLI/main.swift` 顶部。

## 目录

```
Sources/RemoteCore/       协议解码、指针管线、映射、语音、权限（纯逻辑，可测）
Sources/RemoteApp/        菜单栏 app 与设置窗口（SwiftUI）
Sources/RemoteCLI/        命令行工具
Sources/RemoteSelfTest/   自检
Sources/RemoteHCIDaemon/  特权抓包守护进程
AudioDriver/              HAL 虚拟麦克风插件（C）
Resources/                app 图标
scripts/                  构建、安装、抓包脚本
```

## 已知限制

- 触摸面的指针管线、手势手感需要真机调；不同 macOS 版本的注入行为可能不同。
- 虚拟声卡是 ad-hoc 签名，重装系统或重建后要重新安装。
- HCI 抓包依赖 Apple 的 `packetlogger`（Additional Tools for Xcode），没有它抓包功能不可用。

## 许可

MIT，见 [LICENSE](LICENSE)。

Apple TV、Siri Remote 是 Apple Inc. 的商标。本项目与 Apple 无关，未获其背书。

<div align="center">

<p>
  <a href="README.md">English</a> · <b>简体中文</b>
</p>

<img src="Assets/logo.png" width="112" alt="mac-sir">

# mac-sir

**把 Apple TV 的 Siri Remote（A1962）变成 Mac 的遥控器。**

按键映射、触控板指针、边缘滚动、手势，还有按住 Siri 直接说话进系统听写——一个常驻菜单栏的小工具。

<p>
  <a href="https://github.com/woaiCarlos/mac-sir/releases/latest"><img src="https://img.shields.io/github/v/release/woaiCarlos/mac-sir?style=flat-square&label=release" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/woaiCarlos/mac-sir?style=flat-square" alt="License"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-blue?style=flat-square" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-lightgrey?style=flat-square" alt="arm64">
  <a href="https://github.com/woaiCarlos/mac-sir/releases"><img src="https://img.shields.io/github/downloads/woaiCarlos/mac-sir/total?style=flat-square" alt="Downloads"></a>
</p>

<img src="Assets/screenshot.png" width="900" alt="mac-sir 设置窗口">

</div>

---

## 功能一览

| 功能 | 说明 |
|---|---|
| 按键映射 | 16 个按键各自映射到键盘按键、鼠标键、快捷键、一段文本、AppleScript、系统动作或启动某个 App |
| 触控板指针 | 手指放上触摸面就移动指针，不用按压；速度、死区、曲线、轴向可调 |
| 点击与拖拽 | 轻触左键、长按拖拽，中键 / 右键可绑到任意键上 |
| 边缘滚动 | 触摸面一侧的窄条变成滚轮，带惯性，左右手和宽度可调 |
| 手势 | 长按、双击、双键组合，每个手势可以给不同动作 |
| 按 App 切换配置 | 前台 App 变化时自动切换映射集 |
| 语音输入 | 按住 Siri 说话，遥控器麦克风的声音送进系统听写，文字落进当前输入框 |
| 电量与连接岛 | 读 BLE 电池服务；遥控器连上时弹出一个材质胶囊（型号 + 电量），几秒后收起 |
| 权限面板 | 输入监控 / 辅助功能 / 蓝牙的状态一眼可见，一键跳到系统设置 |
| 诊断 | 抓包面板、按键学习、连接日志，排查"为什么没反应"用 |

## 支持的设备

| | |
|---|---|
| 遥控器 | Apple TV Siri Remote 一代、二代（**A1962**，PID `0x0266` / `0x026D`） |
| 系统 | macOS 13 Ventura 及以上 |
| 架构 | Release 包是 Apple Silicon（arm64）；Intel Mac 可从源码构建 |

> A2854、A2540 等新代遥控器的输入报告格式不同，**不在支持范围内**。

## 安装

1. 到 [Releases](https://github.com/woaiCarlos/mac-sir/releases/latest) 下载 `mac-sir-1.0.0.zip`
2. 解压，把 `mac-sir.app` 拖进「应用程序」
3. 首次打开：在 Finder 里**右键**点图标，选「打开」

也可以先在终端去掉隔离标记：

```bash
xattr -dr com.apple.quarantine /Applications/mac-sir.app
open /Applications/mac-sir.app
```

**为什么会被系统拦一下**：发布包是 ad-hoc 签名，没有 Apple 开发者证书，也没有经过公证。它不需要联网、不上传任何数据，源码就是这里这一份。

### 首次启动

菜单栏出现图标后，按引导给这几项权限：

| 权限 | 用途 | 必需 |
|---|---|---|
| 输入监控 | 读遥控器的 HID 报告 | 是 |
| 辅助功能 | 注入按键和鼠标事件 | 是 |
| 蓝牙 | 读电量 | 否 |
| 麦克风 / 语音识别 | 语音输入 | 否 |

给完权限如果没反应，退出 App 再打开一次——输入监控的授权要重启进程才生效。

## 使用

1. 用系统蓝牙把遥控器配对（系统设置 → 蓝牙）
2. 菜单栏图标 → 打开设置，在「指针」页调速度，在「映射」页改按键
3. 想给某个键换动作：映射页点那一行的动作 → 选类型（按键 / 鼠标 / 快捷键 / 文本 / 脚本 / 系统动作 / App）
4. 不知道某个键的 usage：用「诊断」页的按键学习，按一下就把原始 usage 打出来

设置窗口的每个分区都能单独开关，默认只开了最基础的几项。

## 从源码构建

需要 macOS 13+、Xcode 命令行工具（Swift 5.9+），不需要 Xcode 工程。

```bash
git clone https://github.com/woaiCarlos/mac-sir.git
cd mac-sir
swift build -c release
```

打成 `.app`：

```bash
scripts/build-app.sh
open dist/mac-sir.app
```

脚本默认 ad-hoc 签名。想用本机已有的签名身份（重建后辅助功能 / 输入监控的授权不会被清掉）：

```bash
A1962_SIGN_IDENTITY="你的本地签名身份" scripts/build-app.sh
```

仓库里不含任何钥匙串或证书。

### 自检

```bash
swift run -c release remote-selftest
```

覆盖 HID 报告解码、指针滤波、手势判定、动作映射、配置迁移等纯逻辑。全部通过时最后一行是 `all N checks passed`。

## 附加组件（可选）

### 虚拟麦克风（语音输入需要）

```bash
scripts/build-driver.sh            # 构建 dist/A1962Audio.driver
sudo scripts/install-driver.sh     # 装进 /Library/Audio/Plug-Ins/HAL
sudo scripts/uninstall-driver.sh   # 卸载
```

装好后系统里多一个音频输入设备，设置窗口「语音」页可以让系统听写用它。没有它，语音输入会退回用 Mac 自带麦克风。

### HCI 抓包守护进程（调试用）

```bash
sudo scripts/install-hci-daemon.sh
sudo scripts/uninstall-hci-daemon.sh
```

以 root 按需调用 Apple 的 `packetlogger` 抓蓝牙包，通过 `/var/run/mac-sir/hci.sock` 交给 App 的抓包面板。不装也不影响其他功能。

## 命令行

`remote-cli` 用来单独验证链路，不启动界面：

```bash
remote-cli                 # 监听并打印按键和触摸事件
remote-cli --learn         # 打印每次按下的原始 usage，写映射表时用
remote-cli --probe-hid     # 打印遥控器的原始 HID 报告
remote-cli --battery 8     # 读 8 秒电量
remote-cli --seconds 60    # 60 秒后退出
```

完整参数见 [`Sources/RemoteCLI/main.swift`](Sources/RemoteCLI/main.swift) 顶部。

## 常见问题

**提示"Apple 无法验证"／打不开**

这是未公证的正常表现。右键 →「打开」，或者系统设置 → 隐私与安全性 → 点「仍要打开」。也可以用上面的 `xattr` 命令。

**给了权限还是没反应**

退出 App 再打开。输入监控的授权只在进程启动时读取。确认「权限」页里两项都是已授权。

**遥控器连不上**

先在系统蓝牙里配对并确认已连接；菜单栏面板「设备」里选中它。A1962 同时被系统 HID 和本 App 读取，不要同时开两个抓包工具。

**语音输入没声音**

需要先装虚拟麦克风（见上）。装好后在「语音」页确认设备已就绪。

**更新版本后权限又要重新给**

ad-hoc 签名的 App，每次重建 cdhash 都变，系统会当成新 App。用固定的签名身份构建（`A1962_SIGN_IDENTITY`）就不会。

**支持别的 Apple TV 遥控器吗**

不支持。只做 A1962 这一代。

## Star History

<a href="https://star-history.com/#woaiCarlos/mac-sir&Date">
  <img src="https://api.star-history.com/svg?repos=woaiCarlos/mac-sir&type=Date" alt="Star History Chart" width="620">
</a>

## 许可

[MIT](LICENSE)。

Apple TV、Siri Remote 是 Apple Inc. 的商标。本项目与 Apple 无关，未获其背书。

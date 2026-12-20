<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo-dark.png" />
    <source media="(prefers-color-scheme: light)" srcset="docs/logo-light.png" />
    <img alt="AndroidTV Remote Logo" src="docs/logo-light.png" width="112" />
  </picture>
</p>

<h1 align="center">AndroidTV Remote</h1>

<p align="center">
  类 Apple TV Remote 原生体验的 iPhone 遥控器应用与轻量级 Android TV 伴侣服务，适用于各类 Android TV / Google TV 设备。
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <img alt="iOS 18+" src="https://img.shields.io/badge/iOS-18%2B-000000?style=flat-square&logo=apple" />
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white" />
  <img alt="Android TV API 29+" src="https://img.shields.io/badge/Android%20TV-API%2029%2B-3DDC84?style=flat-square&logo=android&logoColor=white" />
  <img alt="Non-Commercial License" src="https://img.shields.io/badge/License-Non--Commercial-blue?style=flat-square" />
</p>

---

## 界面预览

| 遥控与自适应进度条 | 应用快速启动器 | 媒体详情与播放队列 | 灵动岛、锁屏与控制中心 |
| :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/01-remote-playing.png" width="200" alt="播放态遥控界面" /> | <img src="docs/screenshots/02-app-launcher.png" width="200" alt="应用启动器弹窗" /> | <img src="docs/screenshots/03-media-info.png" width="200" alt="媒体详情与队列" /> | <img src="docs/screenshots/04-lockscreen-widgets.png" width="200" alt="灵动岛与锁屏实时活动" /> |

## 双通道架构

项目采用「**原生协议控制 + 轻量伴侣增强**」的双通道设计：方向导航、音量与电源直接走 Google 官方 Android TV Remote Protocol v2 保证 ~10 ms 响应，同时通过局域网伴侣服务补齐真实进度条、应用图标启动器与锁屏控制。

```mermaid
flowchart LR
    subgraph iPhone ["iPhone（SwiftUI · iOS 18+）"]
        App["AndroidTV Remote 主应用<br/>触控板 · 方向键 · 硬件音量接管"]
        Ext["OrchardWidgets 扩展<br/>控制中心 · 灵动岛 · 锁屏实时活动"]
        Kit["ATVRemoteKit<br/>双向 TLS + Protobuf"]
        Client["CompanionClient<br/>HTTP + WebSocket + mDNS"]
        App --> Kit
        App --> Client
        Ext --> Client
    end

    subgraph TV ["Android TV / Google TV"]
        GService["Google TV Remote 系统服务<br/>TCP 6466 / 6467"]
        Companion["伴侣前台服务<br/>HTTP / WS :8766"]
        Media["MediaSession & 音频播放监听"]
        Dock["Leanback 应用列表与图标"]
        A11y["可选无障碍与 HDMI-CEC 控制"]
        Companion --> Media
        Companion --> Dock
        Companion --> A11y
    end

    Kit <-->|"双向 TLS · ~10ms 按键、音量、CEC、输入法"| GService
    Client <-->|"Bearer 鉴权 · 播放状态、拖动进度、应用启动、扫码读 PIN"| Companion
```

## 核心特性

- **原生 Apple TV Remote 手感**：纯黑 OLED SwiftUI 界面，支持速度感知触控板与四象限圆形方向盘一键切换、预编译 CoreHaptics 机械触感反馈，以及前台接管 iPhone 侧边实体音量键（自动隐藏系统音量弹窗）。
- **自适应三层媒体控制**：
  - **Tier 1（`MediaSession`）**：面向 YouTube TV、Plezy、Plex 及 ExoPlayer/Media3 播放器，提供可精确拖动的进度条（`seekTo`）、缓冲进度层、倍速调节、待播队列与封面展示。
  - **Tier 2（音频播放兜底）**：面向未发布 `MediaSession` 的播放器（如 BV、PureLive），自动切换为盲拖刻度条 + `±10s` 步进快进/快退，并尽力提取视频/直播间标题。
  - **Tier 3（空闲态）**：返回桌面启动器时自动收起播放条，最大化触控板操作面积。
- **快速应用启动器与扫码一键配对**：长按底部电视按钮以 120 Hz 弹性动画唤起应用弹窗，展示高分图标并支持一键启动；扫描电视伴侣应用上的二维码即可完成配对并自动回填 Remote v2 配对码。
- **电视键盘双向实时同步**：电视弹出输入框时自动唤起手机内嵌键盘，支持双向实时文本同步。
- **HDMI-CEC 待机模式切换**：支持在「通过 CEC 同时休眠电视与盒子」与「仅休眠盒子」之间随时切换。
- **iOS 18 系统集成**：支持控制中心快捷按钮、锁屏实时活动（Live Activity）与灵动岛播控。
- **多语言支持**：基于 Apple String Catalogs 原生内置英文与简体中文。

## 常用手势与按键

| 控件 | 点按 | 长按 |
| --- | --- | --- |
| **触控板** | 确认（`DPAD_CENTER`） | 长按确认 / 呼出菜单 |
| **返回（`‹`）** | 返回上一级 | 回到主页 |
| **电视（`📺`）** | 回到主页 | 弹出快速应用启动器 |
| **电源（`⏻`）** | 休眠状态下唤醒设备 | 按当前 CEC 模式休眠电视或盒子 |
| **`-10s` / `+10s`** | 快退 / 快进 10 秒 | 上一曲 / 下一曲（播放器支持时） |
| **iPhone 侧边音量键** | 直接调节电视音量 | 连续增减音量 |

## 目录结构

```text
AndroidTV-Controller/
├── protocol/                  # 协议定义与接口文档
│   ├── atvremote2/            # Android TV Remote v2 配对与控制 .proto 定义
│   └── companion-api.md       # 伴侣服务 HTTP + WebSocket + mDNS API 规范
├── android-companion/         # Kotlin 编写的 Android TV 伴侣 APK
├── ios/                       # SwiftUI iOS 18+ 主应用与小组件扩展
│   ├── project.yml            # XcodeGen 工程配置
│   ├── Packages/
│   │   ├── ATVRemoteKit/      # 纯 Swift Android TV Remote v2 客户端
│   │   └── CompanionClient/   # 纯 Swift 伴侣 HTTP/WebSocket 客户端
│   ├── OrchardRemote/         # iOS 主界面、触控板/方向盘、硬件音量接管
│   ├── OrchardWidgets/        # iOS 18 控制中心与实时活动扩展
│   └── Shared/                # 共享数据模型、App Group 配置与 App Intents
└── scripts/
    └── deploy-companion.sh    # 通过 ADB 一键编译、安装并授予权限
```

## 快速开始

### 环境要求

- **iOS 端**：macOS、Xcode 16+（Swift 6）、[XcodeGen](https://github.com/yonaskolb/XcodeGen) 以及用于真机签名的 Apple 开发者账号。
- **Android 伴侣端**：JDK 17/21、Android SDK（API 36）、Gradle 8.11+，并在 Android TV 上开启局域网 ADB 调试。

### 1. 编译并部署 Android 伴侣服务

```bash
TV_HOST=192.168.1.100 ./scripts/deploy-companion.sh
```

也可以手动编译并安装：

```bash
cd android-companion
./gradlew testDebugUnitTest assembleDebug
adb connect 192.168.1.100:5555
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

#### 推荐通过 ADB 授予的增强权限

| 对应能力 | ADB 命令 |
| --- | --- |
| MediaSession 精确进度条、倍速与队列 | `adb shell cmd notification allow_listener dev.moooyo.tx5companion/dev.moooyo.tx5companion.media.CompanionNotificationListener` |
| HDMI-CEC 与仅休眠盒子模式切换 | `adb shell pm grant dev.moooyo.tx5companion android.permission.WRITE_SECURE_SETTINGS` |
| 无 MediaSession 标题提取、文本注入与扫码自动读 PIN | 将 `dev.moooyo.tx5companion/dev.moooyo.tx5companion.accessibility.Tx5AccessibilityService` 追加到 `enabled_accessibility_services`（切勿覆盖原有无障碍服务） |

### 2. 编译并运行 iOS 应用

1. 将 `ios/project.yml` 与 `ios/Shared/AppSettings.swift` 中的 `PRODUCT_BUNDLE_IDENTIFIER`、`DEVELOPMENT_TEAM` 和 App Group 标识修改为你自己的 Apple 开发者团队配置。
2. 生成并打开 Xcode 工程：
   ```bash
   xcodegen generate --spec ios/project.yml
   open ios/OrchardRemote.xcodeproj
   ```
3. 运行两个 Swift Package 的单元测试：
   ```bash
   swift test --package-path ios/Packages/ATVRemoteKit
   swift test --package-path ios/Packages/CompanionClient
   ```

> **命名说明**：工程内部保留了 `OrchardRemote`、`Tx5Companion` 作为历史模块/包名，实际兼容所有内置 Google Android TV Remote Service 的 Android TV / Google TV 设备。

## 安全与网络边界说明

- **原生控制通道（`6466`/`6467`）**：使用存储在 iOS Keychain 中的自签名 RSA-2048 客户端证书进行双向 TLS 加密通信。
- **伴侣增强通道（`8766`）**：在局域网内使用明文 HTTP/WebSocket 并通过配对生成的 256 位 Bearer Token 鉴权；开启无障碍权限后具备读取屏幕配对码与注入文本的能力。
- **仅限受信任家庭局域网使用**：请勿将 `8766` 端口暴露至公网或不可信网络环境。

## 开源许可

本项目采用**非商业使用许可（Non-Commercial Use Only）**，详见 [LICENSE](LICENSE)。

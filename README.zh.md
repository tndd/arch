<div align="center">
  <img src="Resources/AppIcon.png" width="96" height="96" alt="Arch" />
  <h1>Arch</h1>
  <p>基于 Swift、SwiftUI、AppKit 与 WebKit 构建的轻量级 macOS 原生 Arc 风格浏览器</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-15.0%2B-000000?logo=apple&logoColor=white" alt="macOS 15.0+" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6.0" />
    <img src="https://img.shields.io/badge/Engine-WebKit-006CFF?logo=safari&logoColor=white" alt="WebKit" />
    <img src="https://img.shields.io/badge/Package%20Manager-SwiftPM-F05138?logo=swift&logoColor=white" alt="SwiftPM" />
  </p>
  <p>
    <a href="README.md">日本語</a> | <a href="README.en.md">English</a> | <strong>中文</strong>
  </p>
</div>

---

Arch 是一款兼顾 Arc 风格操作体验与 WebKit 轻量省电特性的 macOS 原生浏览器。无需依赖第三方扩展，即可开箱使用广告与追踪器拦截、网页配色调整（深色 / 浅色）、端侧网页翻译、Bitwarden 集成及原生通行密钥（WebAuthn）支持。

## 主要功能

- **Arc 风格界面与垂直侧边栏**
  - 无边框隐藏标题栏窗口，随各 Space 的渐变主题自动切换配色
  - 可折叠垂直侧边栏（`⌘S`），集成跨空间共享 Favorites 网格、Pinned 标签与文件夹（`⌘⇧F`）、以及支持一键清空的 Today 标签（`⌘⇧K`）
  - 内置 Library 抽屉，整合历史记录（`⌘Y`）、空间管理（`⌘⇧L`）与活动日志
  - 支持拖放整理标签与文件夹，结合音频播放感知的后台标签休眠以节省电量
- **分屏与标签页整理**
  - 左右并排显示两个标签页（`⌘E`），可拖动调整宽度，用 `⌘⇧E` 切换操作侧
  - 休眠的标签页恢复时保留前进 / 后退历史与滚动位置
  - 一段时间未查看的 Flow 标签页自动移入历史归档（默认 24 小时，可调整或关闭）。删除标签页和空间可撤销
- **基于 Space 的配置文件隔离**
  - 每个 Space 拥有独立的 `WKWebsiteDataStore(forIdentifier:)`，彻底隔离 Cookie、登录会话与本地存储
- **命令栏（`⌘T` / `⌘L`）**
  - 支持直接输入 URL、搜索建议、跨空间切换标签页，以及输入 `>` 执行内置命令
- **内置广告与追踪器拦截**
  - 结合 WebKit 原生 `WKContentRuleList` 与 CSS 元素隐藏规则，高效且低开销
  - 构建期转换并内置 EasyList、EasyPrivacy、Fanboy Annoyances 及日本补充列表（`japan-ads` / `japan-trackers`）——合计 111,396 条网络拦截规则、40,933 条全局元素隐藏选择器与 27,673 条按域名限定的选择器
  - 包含 YouTube 广告规则、按站点暂停/恢复（`⌘⇧B`），以及 uBlock / ABP 风格自定义规则（`||domain.com^`、`##.selector`、`domain.com##.selector`）
- **网页配色（深色 / 浅色）**
  - 深色会把明亮背景变暗、深色文字变亮，并保留原本就深色的区域；浅色保持明亮但减弱刺眼的白色（“动态”逐一转换颜色，保留鲜艳色彩与照片）；“自动”跟随 macOS 外观切换
  - 亮度、对比度、棕褐色、灰度、渲染策略（Dynamic / Filter）与自定义 CSS 实时生效，无需刷新页面
  - 支持全局设置、单站点覆盖与快捷键快速切换（`⌘⇧D`）
- **端侧网页翻译（`⌘⌥T`）**
  - 基于 Apple 的 `NaturalLanguage` 与 `Translation` 框架，在本地完成网页文本翻译
  - 支持 10 种目标语言（日语、英语、简体/繁体中文、韩语、法语、德语、西班牙语、意大利语、葡萄牙语），可即时恢复原文
- **Bitwarden 与通行密钥（WebAuthn）集成**
  - 对接官方 Bitwarden CLI（`bw`），支持密码库搜索、自动填充与 TOTP 验证码生成
  - 支持 Keychain 与 Touch ID，并采用带自动清除与隐藏标记的安全剪贴板（`org.nspasteboard.ConcealedType` / `TransientType`）
  - 借助 `SwiftCBOR` 规范 CBOR 编码实现原生 WebAuthn / 通行密钥支持
- **日常体验与诊断工具**
  - 页内查找（`⌘F` / `⌘G` / `⌘⇧G`）、前进/后退快照、悬浮滚动条
  - 一键在 Safari 中打开当前页面以处理 DRM 内容（`⌘⇧O`）
  - 设置窗口（`⌘,`）涵盖 7 大分类：外观、翻译、省电、网页配色、广告拦截、密码、实验性功能

## 运行环境

- **操作系统**: macOS 15.0 (Sequoia) 及以上
- **工具链**: Swift 6（Xcode 16+ 或 Command Line Tools）
  - 在仅安装 Command Line Tools 的环境中，`Package.swift` 会自动回退到 `swift-testing` 依赖包
- **可选依赖**:
  - [Bitwarden CLI](https://bitwarden.com/help/cli/)（`brew install bitwarden-cli`）— 用于密码管理与通行密钥集成
  - [uv](https://docs.astral.sh/uv/)（Python 3.11+）— 用于维护与诊断脚本的运行和测试

## 构建与运行

### 使用 SwiftPM 直接运行

```bash
swift run
```

### 打包为 `.app` 应用

构建并打包至 `dist/Arch.app`：

```bash
./scripts/bundle_app.sh release
open dist/Arch.app
```

如需直接安装到 `/Applications/Arch.app`，添加 `--install` 参数：

```bash
./scripts/bundle_app.sh release --install
```

可通过环境变量 `ARCH_CODESIGN_IDENTITY` 指定签名证书（未指定且不存在 `Arch Local Signing` 时，默认使用 ad-hoc 签名）。

## 测试

日常验证推荐使用本地验证脚本（`./scripts/verify.sh`）。三层测试划分与 GitHub Actions（仅 `main` push 触发）的分工说明见 [docs/local-ci-guide.md](docs/local-ci-guide.md)（日语）。

```bash
# 日常验证（Pure 并行 + Integration 串行 + Python 测试）
./scripts/verify.sh

# 仅运行 Pure 单元测试（最快反馈）
./scripts/verify.sh --unit

# 完整验证（含 15 万条内置 AdBlock 规则与 YouTube 布局审计）
./scripts/verify.sh --full
```

直接运行 SwiftPM / pytest：

```bash
swift test
ARCH_SKIP_SLOW_TESTS=1 swift test
uv run pytest
```

## 快捷键一览

| 快捷键 | 功能 |
| :--- | :--- |
| `⌘,` | 打开设置 |
| `⌘T` | 打开命令栏（新建标签页） |
| `⌘L` | 打开命令栏（编辑当前 URL） |
| `⌘D` | 固定 / 取消固定当前标签页 |
| `⌘⇧F` | 新建文件夹 |
| `⌘W` | 关闭 Today 标签页 / 休眠 Pinned 标签页 |
| `⌘S` | 显示 / 隐藏垂直侧边栏 |
| `⌘Y` | Library：切换历史记录抽屉 |
| `⌘⇧L` | Library：切换空间抽屉 |
| `⌘F` / `⌘G` / `⌘⇧G` | 页内查找 / 下一个 / 上一个 |
| `⌘R` | 重新加载 / 停止加载 |
| `⌘+`（`⌘=`）/ `⌘-` / `⌘0` | 放大 / 缩小 / 重置缩放 |
| `⌘[` / `⌘]` | 后退 / 前进 |
| `⌘E` / `⌘⇧E` | 打开或关闭分屏 / 切换到另一侧 |
| `⌘⌥↑` / `⌘⌥↓` | 上一个 / 下一个标签页 |
| `⌘⌥←` / `⌘⌥→` | 上一个 / 下一个空间 |
| `⌘⇧N` | 新建空间 |
| `⌘⇧K` | 清空 Today 标签页 |
| `⌘⇧C` | 复制当前 URL |
| `⌘⇧O` | 在 Safari 中打开当前页面（DRM 移交） |
| `⌘⇧D` | 循环切换网页配色（关闭 → 自动 → 浅色 → 深色） |
| `⌘⇧B` | 切换当前站点的广告拦截状态 |
| `⌘⌥T` | 端侧翻译当前页面 / 恢复原文 |
| `⌘⇧T` | 重新打开已关闭的标签页 |
| `⌘1`–`⌘9` | 切换当前空间内的标签页 |
| `⌃1`–`⌃9` | 切换空间 |

## 维护脚本

### 重新生成内置广告拦截规则

将从 [easylist.to](https://easylist.to/) 下载的上游列表与 `scripts/adblock/*.txt` 转换为 WebKit JSON 资源：

```bash
python3 scripts/convert_adblock_lists.py \
  --source easylist=path/to/easylist.txt \
  --source easyprivacy=path/to/easyprivacy.txt \
  --source annoyances=path/to/fanboy-annoyance.txt \
  --source japan-ads=scripts/adblock/japan-ads.txt \
  --source japan-trackers=scripts/adblock/japan-trackers.txt \
  --out Sources/ArchCore/Resources/AdBlock
```

### 分析睡眠耗电情况

将 macOS `pmset -g log` 睡眠耗电记录与 Arch 的 BehaviorLog（JSONL）进行关联分析：

```bash
uv run scripts/analyze_battery.py
```

## 目录结构

```text
arch/
├── Sources/
│   ├── Arch/              # 程序入口、AppDelegate、菜单与快捷键
│   ├── ArchCore/
│   │   ├── Engine/        # WebKit、广告拦截、网页配色、翻译、Bitwarden、WebAuthn
│   │   ├── Models/        # 数据模型、URL 解析、扩展设置
│   │   ├── Resources/     # 转换后的 AdBlock JSON 规则与报告
│   │   ├── State/         # BrowserStore（状态管理、持久化、省电、BehaviorLog）
│   │   └── Views/         # SwiftUI 视图（侧边栏、命令栏、设置、抽屉）
│   └── ArchObjCBridge/    # Objective-C 桥接层
├── Tests/ArchCoreTests/   # 单元测试与 WebKit 集成测试
├── Resources/             # 应用图标（AppIcon.icns / AppIcon.png）
├── scripts/               # 打包脚本、AdBlock 转换器、耗电分析脚本
└── Package.swift          # SwiftPM 清单
```

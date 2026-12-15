# MiniSearch (macOS)

> 轻量原生 macOS 全局悬浮搜索与网址启动器（纯 Swift 编译，仅 ~150KB）：在任何应用或桌面随时按 `⌥⌘N` 弹出搜索框，回车原地新开独立 Chrome 窗口，用完即关。

<p align="center">
  <img src="AppIcon_1024.png" width="128" height="128" alt="MiniSearch App Icon" />
</p>

[![Download macOS App](https://img.shields.io/badge/下载_macOS_App-MiniSearch--macOS--v1.0.0.zip-34A853?style=for-the-badge)](https://github.com/hwchen1/mini-search-mac/releases/latest/download/MiniSearch-macOS-v1.0.0.zip)

## ✨ 主要特性

- **原生 macOS Spotlight（`⌘ + Space`）风格**：680px 居中大圆角毛玻璃胶囊、自适应系统明暗主题、Google Logo 绿（`#34A853`）实心选中高亮，打开即刻展示最近搜索与访问历史。
- **系统级全局 `Option + Command + N`（`⌥⌘N`）**：无论在微信、VS Code、终端、桌面还是全屏应用，随时秒弹搜索框，无需辅助功能权限。
- **原地新开临时 Chrome 窗口**：回车直接在当前桌面新建独立 Chrome 窗口（不打扰已有的全屏 Chrome 主窗口），用完 `⌘W` 关闭即可；还支持一键切换「极简窗」（Chrome `--app=` 无地址栏小窗，类似 Little Arc）。
- **完整网址 & 多引擎快捷前缀**：
  - 自动识别域名 / `https://` / `localhost:端口` / `chrome://` 并直达
  - **大写 `G ` + 问题**：直达 Gemini 提问（配合 [Mini Search - Gemini Helper](https://github.com/hwchen1/mini-search-gemini-helper) 自动填入并发送；同时自动复制到剪贴板兜底）
  - **`ds ` + 问题**：直达 DeepSeek 对话（同样支持自动填入并发送 + 剪贴板兜底）
  - **小写 `g `**：Google 搜索 ｜ **`b `**：百度 ｜ **`x `**：X (Twitter) ｜ **`gh `**：GitHub ｜ **`bi `**：B 站 ｜ **`zh `**：知乎 ｜ **`yt `**：YouTube
- **同步 Chrome 浏览历史、搜索记录与书签**：直接只读解析 Chrome 全量 Profile 的 `History`（访问网页 + 搜索词）与 `Bookmarks`，打开即展示最近访问与搜索，输入支持多关键词按频次与时间综合联想（如 macOS 提示访问其他 App 数据，点「允许」或在系统设置「完全磁盘访问权限」勾选 MiniSearch 即可）。
- **智能网址 / 搜索识别**：严格区分真域名 / 严格 IPv4 & IPv6 / `localhost` 与文件名（`node.js`、`README.md`）、版本号（`v1.2.3`）、代码属性（`console.log`），不再逢点即误判为网址。
- **轻量常驻菜单栏**：不占 Dock，支持查看 Chrome 历史同步状态、默认搜索引擎切换（Google / 百度 / Bing / DDG）以及 `⌘C`/`⌘V`/`⌘A`。

## 📥 直接下载安装（Apple Silicon / macOS 13+）

1. 点击直接下载：**[MiniSearch-macOS-v1.0.0.zip](https://github.com/hwchen1/mini-search-mac/releases/latest/download/MiniSearch-macOS-v1.0.0.zip)**（或前往 [Releases 页面](https://github.com/hwchen1/mini-search-mac/releases)）
2. 解压后将 **`MiniSearch.app`** 拖进 `/Applications`（应用程序）文件夹
3. 由于是开源本地签名应用，首次打开若提示「无法验证开发者 / 已损坏」，在终端运行一次解除隔离属性即可：
   ```bash
   xattr -cr /Applications/MiniSearch.app
   open /Applications/MiniSearch.app
   ```
4. 首次回车唤起 Chrome 新窗口时，系统会询问「MiniSearch 想要控制 Google Chrome」，点击 **「允许」** 即可。

### 可选：设置开机自动启动

```bash
cp com.local.minisearch.plist ~/Library/LaunchAgents/
launchctl load -w ~/Library/LaunchAgents/com.local.minisearch.plist
```

### 可选：解决与 Chrome「拆分视图」快捷键 `⌥⌘N` 的冲突

如果你在 Chrome 里也希望按 `⌥⌘N` 触发 MiniSearch，可以把 Chrome 的「拆分视图」快捷键改映射到 `⌥N`（改完重启 Chrome 生效）：

```bash
defaults write com.google.Chrome NSUserKeyEquivalents -dict-add \
  "在拆分视图中显示标签页" "~n" \
  "Add Tab to New Split View" "~n"
```

## 🛠️ 从源码自行编译

只需 macOS 自带的 Xcode Command Line Tools（无需安装 Xcode）：

```bash
chmod +x build.sh
./build.sh
```

## 🔗 配套工具（Chrome 沉浸工作流全家桶）

- **[MiniSearch (macOS App)](https://github.com/hwchen1/mini-search-mac)**：系统级全局 `⌥⌘N` 悬浮搜索/网址框
- **[Mini Search - Gemini Helper](https://github.com/hwchen1/mini-search-gemini-helper)**：Gemini 自动填词发送助手
- **[Arc Edge Sidebar](https://github.com/hwchen1/arc-edge-sidebar)**：左边缘悬停侧边栏 + 分组拖拽
- **[Next Tab Switcher](https://github.com/hwchen1/next-tab-switcher)**：`Ctrl + Tab` 可视化固定纵向切换列表

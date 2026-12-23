# Mac 动态壁纸引擎

基于纯 **Swift** 与 **Apple 原生框架**开发的 macOS 低功耗动态桌面壁纸与系统屏保联动引擎。安装包约 **1.5 MB**，零第三方依赖，专为 16GB 及以下内存 Mac 笔记本优化。

## 快速安装

- **系统要求**：macOS 12.0 及以上（Apple Silicon / Intel）
- 前往 [Releases](https://github.com/jjckdh/mac-dynamic-wallpaper-engine/releases) 下载 `Mac动态壁纸引擎-macOS-arm64.zip`，解压后拖入「应用程序」文件夹。
- 首次打开若遇到 macOS 未公证安全提示，按住 `Control` 点击应用选择「打开」，或在终端执行：

```bash
xattr -cr /Applications/Mac动态壁纸引擎.app
```

## 核心功能

- **4K 硬解视频壁纸**：支持拖入或导入 `.mp4` / `.mov` / `.m4v` 视频，调用 VideoToolbox 硬件解码循环播放，SHA-256 自动去重；未选壁纸时自动待机（0% GPU）。
- **多显示器独立壁纸**：在壁纸资源库顶部选择目标显示器（或右键壁纸卡片），即可为不同屏幕分别设置不同壁纸，也支持一键「同步全部屏幕」；仅主屏输出音频避免串音。
- **原生 Steam 创意工坊（AppID 431960）**：原生卡片浏览与搜索，支持分类筛选、分页及三级年龄分级（`大众级` / `家长指导级` / `成人级`），手机 Steam 扫码即可一键下载导入。
- **轻量动图预览小窗**：点击工坊卡片即可查看动态 GIF / 高清封面、文件大小、分辨率与简介；已下载项直接实时预览视频，采用单帧流式解码，关闭即回收内存。
- **低功耗调度**：前景窗口遮挡自动暂停（0% GPU），锁屏/休眠释放渲染资源，电池或低电量模式自动降帧至 15 FPS，支持调节目标帧率、分辨率倍率与视频缓冲。
- **系统屏保与桌面增强**：附带原生 `.saver` 屏保插件（自动刷新缓存并支持访达定位），可同步锁屏静帧；内置桌面时钟叠层、定时/随机轮播与菜单栏快捷控制。
- **软件内一键更新**：支持在侧边栏或菜单栏自动检查 GitHub Releases 新版本（含免 API 限流回退），一键下载校验并重启完成原地替换。

## 常见问题

**1. 安装屏保插件后在系统设置里找不到？**
- 新版 macOS（Sonoma / Sequoia / Tahoe）：打开「系统设置 → 墙纸 → 右上角『屏幕保护程序…』→ 勾选『自定义』→ 滑到弹窗最下方『其他』」。
- 旧版 macOS：打开「系统设置 → 屏幕保护程序 → 最下方『其他』」。
- 如果安装时「系统设置」正好开着，按 `⌘Q` 完全退出重开一次即可刷出（也可以点插件面板里的「在访达中定位插件」确认文件位置）。

**2. 为什么不支持 Scene / Web 类型壁纸？**
- 高画质 Scene 壁纸高度依赖 Windows DirectX 着色器与脚本，在 macOS 上渲染不仅特效难完整还原，内存占用还会飙升至数百 MB，违背本软件极致省电、低内存的初衷。
- 如果有喜欢的 Scene 壁纸，建议录屏或转成 `.mp4` / `.mov` 后直接拖入使用。

**3. 首次运行提示“无法打开”或“已损坏”？**
- 应用使用临时自签名（ad-hoc），在终端执行一次 `xattr -cr /Applications/Mac动态壁纸引擎.app` 即可正常打开。

## 本地构建

需要 Xcode Command Line Tools 与 Python 3（Intel Mac 可直接本地构建）：

```bash
python3 tools/build_app.py
```

产物位于 `dist/`（含 `Mac动态壁纸引擎.app`、`MacDynamicWallpaper.saver` 与压缩包）。运行自检测试：

```bash
./build/MacDynamicWallpaperEngine --self-test
```

```text
├── Sources/
│   ├── App/          # 应用入口、生命周期与自检
│   ├── Core/         # 壁纸库、功耗调度、工坊与屏保同步
│   ├── Models/       # 数据模型
│   ├── Renderer/     # VideoToolbox 渲染、时钟叠层与多显示器管理
│   └── UI/           # 主窗口与各功能面板
├── ScreenSaverSources/  # macOS 原生 .saver 屏保插件
└── tools/               # 构建打包脚本
```

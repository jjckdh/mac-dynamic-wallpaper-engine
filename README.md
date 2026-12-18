# Mac 动态壁纸引擎（Mac Dynamic Wallpaper Engine）

基于纯 **Swift** 与 **Apple 原生框架**（`AppKit`、`Metal`、`AVFoundation`、`ScreenSaver`、`IOKit`）开发的 macOS 低功耗动态桌面壁纸与系统屏保联动引擎，零第三方依赖，面向 16GB 及以下内存 Mac 笔记本进行了内存与能耗优化（实测物理内存占用约 28–51 MB）。

## 核心功能

- **双内核桌面渲染**
  - 内置 5 套基于 **Metal MSL** 片元着色器的实时动态桌面预设（极光流体波纹、暖铜丝绸光影、深空星云粒子、等高线地形律动、赛博网格地平线），支持实时调色与流速度调节。
  - 支持拖入或导入本地 `.mp4` / `.mov` / `.m4v` 视频（含 4K），调用 **VideoToolbox** 硬件解码循环播放，并通过 SHA-256 指纹自动去重。
  - 着色器与视频渲染器互斥切换，切回着色器时立即销毁视频播放与缓冲管线。
- **原生 Steam 创意工坊商店（AppID 431960）**
  - 通过原生 `URLSession` 拉取创意工坊公开列表并以原生卡片网格渲染，支持关键词搜索、排序与分类筛选、分页及封面异步缓存。
  - 支持内置 Steam 登录弹窗并调用 Valve 官方 `steamcmd` 下载 431960 视频壁纸包，自动解析 `project.json` 导入并跳过非原生视频类型（如 Scene/Web）。
- **低功耗调度与实时监控**
  - 窗口遮挡自动暂停（0% GPU 占用）、锁屏/显示器休眠暂停释放纹理、电池或系统低电量模式自动降帧至 15 FPS。
  - 支持渲染目标帧率（15/24/30/60 FPS）、分辨率倍率（0.50x/0.75x/1.00x）及视频前向缓冲时长限制。
  - 基于 `task_vm_info` 与 `getrusage` 实时采样物理内存（`phys_footprint`）与 CPU 占比。
- **系统原生屏保与桌面增强**
  - 随附原生 `.saver` 屏保插件（`MacDynamicWallpaper.saver`），一键安装至系统屏保并与当前壁纸参数同步，支持导出高清静帧同步至系统原生锁屏/底层墙纸。
  - 提供桌面悬浮时钟叠层、播放列表定时/随机轮播以及顶部菜单栏常驻快捷控制。

## Steam 账号与隐私说明

- 所有运行期配置与 SteamCMD 登录凭证均仅保存在用户本机目录 `~/Library/Application Support/MacDynamicWallpaperEngine/`（包括 `workshop_config.json` 与 `steamcmd/config/config.vdf`）或系统 Steam 目录的 `config.vdf` 中。
- Steam 登录密码仅在内存中直接传递给 Valve 官方 `steamcmd` 进程进行验证，**绝不写盘保存**。
- 本仓库仅包含源代码、构建与工具脚本及操作手册模板，不包含任何开发者个人账号信息、登录缓存或已下载壁纸媒体文件。

## 环境要求与本地构建

- **运行环境**：macOS 12.0 及以上（Apple Silicon / Intel 64 位）
- **构建依赖**：Xcode Command Line Tools（`swiftc`、`iconutil`、`sips`、`codesign`）与 Python 3

### 构建应用与安装包

```bash
python3 tools/build_app.py
```

构建完成后会在 `dist/` 目录生成：
- `dist/Mac动态壁纸引擎.app`（内嵌 `MacDynamicWallpaper.saver`）
- `dist/MacDynamicWallpaper.saver`
- `dist/Mac动态壁纸引擎-macOS-arm64.zip`

### 运行自动化自检

```bash
./build/MacDynamicWallpaperEngine --self-test
```

### 首次运行未公证应用提示

本地 `codesign` 使用临时自签名（ad-hoc）。首次启动若遇到 macOS 安全提示，可按住 `Control` 键点击应用图标选择“打开”，或在终端执行：

```bash
xattr -cr /Applications/Mac动态壁纸引擎.app
```

## 项目目录结构

```text
.
├── Sources/
│   ├── App/          # 应用入口、生命周期管理与自检测试
│   ├── Core/         # 壁纸库、功耗调度、资源监控、Steam 创意工坊与屏保同步服务
│   ├── Models/       # 壁纸、配置、遥测与工坊数据模型
│   ├── Renderer/     # Metal 着色器、VideoToolbox 视频渲染与桌面窗口管理
│   └── UI/           # 主控制窗口、各功能面板与状态栏菜单
├── ScreenSaverSources/  # macOS 系统原生 .saver 屏保插件源码
├── tools/               # 构建打包、4K 测试视频生成与文档工具脚本
└── docs/                # 用户操作手册模板
```

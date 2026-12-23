# Mac 动态壁纸引擎（Mac Dynamic Wallpaper Engine）

基于纯 **Swift** 与 **Apple 原生框架**（`AppKit`、`AVFoundation`、`ScreenSaver`、`IOKit`）开发的 macOS 低功耗动态桌面壁纸与系统屏保联动引擎，零第三方依赖，面向 16GB 及以下内存 Mac 笔记本进行了内存与能耗优化。

## 核心功能

- **纯硬件解码视频桌面引擎**
  - 支持拖入或导入本地 `.mp4` / `.mov` / `.m4v` 视频（含 4K），调用 **VideoToolbox** 硬件解码循环播放，并通过 SHA-256 指纹自动去重。
  - 无视频壁纸选中时保持待机（0% GPU 占用），原生显示 macOS 系统桌面壁纸；切出或删除壁纸时立即销毁播放与缓冲管线。
  - 支持**多显示器独立壁纸**：在壁纸资源库顶部选择目标显示器（或右键壁纸卡片），即可为不同显示器分别设置不同视频壁纸；也支持一键「同步全部屏幕」。仅主屏输出音频（若未静音），避免多屏声音冲突。
- **原生 Steam 创意工坊商店（AppID 431960）**
  - 登录后优先通过 Steam Web API `IPublishedFileService/QueryFiles` 拉取创意工坊列表（避免受 `steamcommunity.com` 网页超时影响），未登录时回退网页列表；以原生卡片网格渲染，支持关键词搜索、排序与分类筛选、分页、封面异步缓存，以及与官方一致的三档**年龄分级**筛选（`大众级` / `家长指导级` / `成人级`）。
  - **点击卡片原生预览壁纸**：未下载项自动拉取原图高清封面 / **动态 GIF 预览**与工坊详情（文件大小、分辨率标签、订阅/收藏数、简介）；已下载项直接使用 `VideoToolbox` 实时播放本地视频（支持静音开关），关闭窗口立即释放全部内存。
  - 支持 **Steam 手机 App 一次扫码统一登录**（直接调用 Steam 官方登录 Web API 获取登录二维码，并在本地生成二维码图像；登录后自动保存本地凭证并续期访问令牌），同时打通分级浏览与工坊壁纸下载；自动解析 `project.json` 导入并跳过非原生视频类型（如 Scene/Web）。
- **低功耗调度与实时监控**
  - 窗口遮挡自动暂停（0% GPU 占用）、锁屏/显示器休眠暂停释放纹理、电池或系统低电量模式自动降帧至 15 FPS。
  - 支持渲染目标帧率（15/24/30/60 FPS）、分辨率倍率（0.50x/0.75x/1.00x）及视频前向缓冲时长限制。
  - 基于 `task_vm_info` 与 `getrusage` 实时采样物理内存（`phys_footprint`）与 CPU 占比。
- **系统原生屏保与桌面增强**
  - 随附原生 `.saver` 屏保插件（`MacDynamicWallpaper.saver`），一键安装至系统屏保、自动刷新后台屏保扩展缓存并提供访达定位入口，与当前壁纸参数实时同步，支持导出高清静帧同步至系统原生锁屏/底层墙纸。
  - 提供桌面悬浮时钟叠层、播放列表定时/随机轮播以及顶部菜单栏常驻快捷控制。

## Steam 账号与隐私说明

- 所有运行期配置与 Steam 登录凭证均仅保存在用户本机目录 `~/Library/Application Support/MacDynamicWallpaperEngine/`（包括 `workshop_config.json`、`steam_auth_session.json`（`0600` 权限）及 `depotdownloader_home/`（`0700` 权限））。
- 扫码登录全程通过官方 Steam 手机 App 确认并保存本地凭证，绝不向第三方或代码仓库上传密码、Cookie 或 Token；在软件右上角点击账号按钮可随时切换账号或退出并彻底清理本地凭证。
- 本仓库仅包含源代码与构建工具脚本，不包含任何开发者个人账号信息、登录缓存或已下载壁纸媒体文件。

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
│   ├── Renderer/     # VideoToolbox 视频渲染、桌面时钟叠层与多显示器窗口管理
│   └── UI/           # 主控制窗口、各功能面板与状态栏菜单
├── ScreenSaverSources/  # macOS 系统原生 .saver 屏保插件源码
└── tools/               # 构建打包与 4K 测试视频生成脚本
```

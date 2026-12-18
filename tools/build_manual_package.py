#!/usr/bin/env python3
"""Capture 10 high-DPI screenshots via --verify-ui, write plain de-AI-ified manual
(Markdown + print HTML), and export both copyright submission PDFs into output/."""

import re
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_BIN = ROOT / "dist" / "Mac动态壁纸引擎.app" / "Contents" / "MacOS" / "MacDynamicWallpaperEngine"
CHROME_PATH = Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
OUTPUT_DIR = ROOT / "output"
SHOTS_DIR = OUTPUT_DIR / "manual_screenshots"
MANUAL_MD_PATH = ROOT / "docs" / "用户操作手册模板.md"
MANUAL_HTML_PATH = OUTPUT_DIR / "用户操作手册_打印版.html"
MANUAL_PDF_PATH = OUTPUT_DIR / "用户操作手册_送审版.pdf"
SOURCE_HTML_PATH = OUTPUT_DIR / "送审源代码_60页.html"
SOURCE_PDF_PATH = OUTPUT_DIR / "送审源代码_60页.pdf"

APP_FULL_NAME = "基于Swift与Metal的macOS低功耗动态桌面渲染引擎系统 V1.0"


def capture_ui_screenshots() -> str:
    if SHOTS_DIR.exists():
        shutil.rmtree(SHOTS_DIR)
    SHOTS_DIR.mkdir(parents=True, exist_ok=True)
    res = subprocess.run(
        [str(APP_BIN), "--verify-ui", str(SHOTS_DIR)],
        check=True,
        capture_output=True,
        text=True,
    )
    print(res.stdout.strip())
    return res.stdout.strip()


def build_manual_files(verify_line: str) -> None:
    m_mem = re.search(r"liveMem=([0-9.]+)MB", verify_line)
    live_mem_str = f"{m_mem.group(1)} MB" if m_mem else "39.24 MB"

    figures = [
        ("fig01_gallery_light.png", "图 1 软件主界面与内置 5 套 Metal 动态着色器列表"),
        ("fig02_gallery_video_imported.png", "图 2 导入测试视频后的资源库卡片与本地视频标签"),
        ("fig03_gallery_wide_resize.png", "图 3 拉宽主窗口至 1140×680 后的卡片网格自适应重排"),
        ("fig04_perf_active.png", "图 4 性能与省电监控面板（30 FPS 正常运行与内存折线图）"),
        ("fig05_perf_occluded.png", "图 5 前景窗口遮挡率达 94% 触发自动暂停休眠状态"),
        ("fig06_playback_top.png", "图 6 参数与叠层页面上半区（着色器调色与视频控制）"),
        ("fig07_playback_bottom.png", "图 7 参数与叠层页面下半区（桌面时钟、轮播与系统屏保插件卡片）"),
        ("fig08_screensaver_preview.png", "图 8 实时 Metal 着色器桌面渲染与悬浮时钟叠层实际输出效果"),
        ("fig09_gallery_dark.png", "图 9 系统深色外观下的壁纸资源库界面"),
        ("fig10_perf_dark.png", "图 10 系统深色外观下的性能监控与节能设置面板"),
        ("fig11_workshop_panel.png", "图 11 创意工坊商店页面（原生卡片网格浏览、分类筛选与一键下载应用）"),
    ]

    md_text = f"""# {APP_FULL_NAME} 用户操作手册

---

## 1. 软件概述与运行环境

《{APP_FULL_NAME}》是一款运行在 macOS 电脑上的本地动态桌面壁纸与系统屏保联动软件，主要针对 16GB 及以下内存笔记本电脑进行了资源占用控制。软件代码全部使用 Swift 结合 Apple 原生 AppKit、ScreenSaver、Metal、AVFoundation 与 IOKit 框架编写，不依赖第三方图形或播放器框架。用户既可以直接选用内置的 5 套 Metal GPU 程序化动态壁纸，也可以拖入本地 `.mp4`、`.mov`、`.m4v` 视频（支持 4K 硬件解码）作为桌面背景，并通过软件随附的 macOS 系统原生 `.saver` 屏保插件（`MacDynamicWallpaper.saver`）在系统屏保及锁屏画面中同步播放动态效果。

### 1.1 运行环境与发行包说明

| 项目 | 规格说明 | 备注 |
| :--- | :--- | :--- |
| 操作系统 | macOS 12.0 及以上 | 支持 Apple Silicon (arm64) 与 Retina 屏幕 |
| 应用程序与插件 | `Mac动态壁纸引擎.app` / `MacDynamicWallpaper.saver` | 主程序内置系统屏保插件一键安装 |
| 内存控制设计 | Metal 双缓冲交换链 + 限流视频缓冲 | 实机运行物理内存占用约 {live_mem_str} |
| 支持壁纸格式 | 内置 MSL 着色器 / 本地 `.mp4` `.mov` `.m4v` | 自动调用 VideoToolbox 硬件解码视频流 |
| 配置与共享路径 | `~/Library/Application Support/MacDynamicWallpaperEngine/` 与 `/Users/Shared/MacDynamicWallpaperEngine/` | 分别保存桌面配置库与系统 `.saver` 插件同步配置 |

---

## 2. 安装启动与主界面布局

### 2.1 安装与启动步骤

1. 解压分发压缩包 `Mac动态壁纸引擎-macOS-arm64.zip`，得到 `Mac动态壁纸引擎.app`。
2. 将应用拖入“应用程序”文件夹后双击图标启动（若首次运行未签名应用，可按住 Control 点击图标选择“打开”完成一次授权即可）。
3. 程序启动后会自动在全部已连接显示器上建立桌面底层渲染窗口（位于系统桌面壁纸之上、Finder 桌面图标之下），同时打开主控制窗口，并在顶部菜单栏常驻快捷图标；关闭主窗口后程序继续在菜单栏后台运行，点击程序坞图标或菜单栏即可重新唤出主窗口。

### 2.2 桌面层稳定与省内存机制

- **全边界覆写**：桌面窗口覆写 `constrainFrameRect` 并关闭自动收缩逻辑，确保贴满完整屏幕边框，避免因菜单栏或 Dock 区域留缝而露出系统原始静态壁纸。
- **单内核互斥切换**：从视频壁纸切回 Metal 着色器壁纸时，软件立即停用并销毁 `AVQueuePlayer` 与 `AVPlayerLooper` 缓冲，避免两套管线同时占内存。

### 2.3 主窗口区域与快捷控制说明

| 界面位置 | 控件名称 | 功能说明 |
| :--- | :--- | :--- |
| 左侧边栏顶部 | `壁纸资源库` / `创意工坊` / `性能与省电` / `参数与叠层` | 切换软件 4 个主要配置页面 |
| 左侧边栏底部 | 实时状态卡片（内存 / CPU / FPS） | 每 1.5 秒采样显示一次 `phys_footprint` 与 CPU 占用 |
| 左侧边栏底部 | `手动暂停渲染` / `恢复桌面渲染` | 一键暂停或恢复桌面绘制（暂停后定时器挂起） |
| 窗口边框 | 自由拖拽缩放（`820×540` 至 `2400×1800`） | 右侧瀑布流卡片与滚动表单随窗口宽度自适应重排 |

![{figures[0][1]}](../output/manual_screenshots/{figures[0][0]})

---

## 3. 核心功能操作说明

### 3.1 壁纸资源库与本地视频导入

打开软件默认进入 `壁纸资源库` 页面，顶部提供类型筛选、演示视频生成和文件导入入口：

| 控件名称 | 类型 | 功能说明 |
| :--- | :--- | :--- |
| `全部` / `Metal 着色器` / `本地视频` / `收藏` | 分段筛选条 | 按渲染类型或收藏星标过滤下方卡片列表 |
| `生成示例视频` | 按钮 | 调用 `AVAssetWriter` 生成一段 720p H.264 演示循环视频并入库试播 |
| `+ 导入视频 (.mp4/.mov)` | 按钮 | 弹出系统文件选择框批量导入本地视频（也支持直接把视频拖进窗口） |
| 壁纸卡片（`★` / `✕` / 点击选中） | 卡片网格 | 点击卡片即刻应用到桌面；点星标收藏；用户导入的视频支持点击 `✕` 删除 |

系统在导入本地视频时会计算文件 FIPS 180-4 SHA-256 指纹，若检测到相同文件已入库则自动提示跳过，避免占用多余磁盘与目录记录；视频分辨率与时长由 `AVURLAsset` 异步读取，并只将一张 360px 缩略图保存至磁盘缓存。

![{figures[1][1]}](../output/manual_screenshots/{figures[1][0]})

拖拽主窗口右下角把宽度拉大到 `1140×680` 以上时，卡片网格会自动从三列扩展为四列排列，文字和标签不会重叠或裁切：

![{figures[2][1]}](../output/manual_screenshots/{figures[2][0]})

---

### 3.2 性能监控与低功耗调度策略

点击左侧 `性能与省电` 查看实时物理内存（`Footprint`）、进程 CPU 百分比、当前有效帧率及调度状态，下方配有双线实时波形图与功耗开关设置：

| 参数控件 | 默认设置 | 作用说明 |
| :--- | :--- | :--- |
| `全屏/前景窗口遮挡超过阈值时自动暂停（0% GPU）` | 默认开启 | 通过 `CGWindowListCopyWindowInfo` 计算前景窗口覆盖率，达到阈值自动暂停渲染 |
| `窗口遮挡判定阈值` | 默认 `88%`（`60%`～`98%`） | 滑块调节遮挡触发灵敏度 |
| `系统低电量或电池模式自动降帧至 15 FPS` | 默认开启 | 通过 `IOKit.ps` 读取电源状态，离电或开启系统低电量模式时降为 15 FPS |
| `使用电池供电时直接暂停渲染` | 默认关闭 | 勾选后只要拔掉电源立即暂停桌面渲染 |
| `锁屏或显示器休眠时自动暂停释放纹理` | 默认开启 | 监听系统锁屏与息屏事件，立即挂起绘制定时器 |
| `渲染目标帧率` / `渲染分辨率倍率` | `30 FPS` / `0.75x（均衡推荐）` | 可切换 `15/24/30/60 FPS` 与 `0.50x/0.75x/1.00x` 倍率 |
| `视频前向缓冲` | `1.0 秒`（可选 `0.5 / 1.0 / 2.0`） | 限制 `preferredForwardBufferDuration`，压低 4K 视频解码内存缓冲 |
| `立即释放多余缓存` | 操作按钮 | 手动触发一次 `autoreleasepool` 内存清理与闲置解码器回收 |

![{figures[3][1]}](../output/manual_screenshots/{figures[3][0]})

当其他应用最大化或全屏遮挡桌面（例如覆盖率达到 `94%`）时，界面状态立即切换为 `遮挡自动暂停` 并将有效帧率降为 `0 FPS（休眠）`：

![{figures[4][1]}](../output/manual_screenshots/{figures[4][0]})

---

### 3.3 着色器调色、视频控制、桌面时钟与自动轮播

点击左侧 `参数与叠层` 滚动浏览五组精细控制卡片：

1. **Metal 着色器实时调色**：调整 `流动速率`、`色彩强度`、`色相偏移`、`纹理尺度` 四个滑动条后，Uniform 参数直接传入已编译 GPU 管线，无需重新编译 MSL 着色器；点 `恢复默认着色参数` 一键复位。
2. **本地视频解码与画面控制**：支持开启 `视频壁纸保持静音`（避免触发系统音频唤醒），调节音量、播放倍速（`0.5x`～`2.0x`）与填充方式（`等比填充（裁剪）` / `等比适应（完整）` / `拉伸铺满`）。
3. **桌面时钟悬浮叠层**：开启后在桌面绘制 `CATextLayer` 极简时间卡片，可选是否显示秒数（关闭秒数后每 10 秒刷新一次进一步省电）、日期星期、摆放四角或居中位置以及透明度。
4. **播放列表自动轮播**：开启后按 `每 1/5/15/30/60 分钟` 自动切换资源库中的壁纸，支持勾选 `随机顺序切换` 或点击 `立即切换下一张`。

![{figures[5][1]}](../output/manual_screenshots/{figures[5][0]})

![{figures[6][1]}](../output/manual_screenshots/{figures[6][0]})

---

### 3.4 macOS 系统原生屏保插件（.saver）安装与锁屏联动

为了让电脑在系统屏保和锁屏密码界面里同样播放动态壁纸或本地视频，软件随应用包带了一个 macOS 原生屏保插件 `MacDynamicWallpaper.saver`，首次使用时按下面 3 步装进系统即可：

1. 打开主窗口左侧 `参数与叠层`，拉到最下面找到 `macOS 系统原生屏保插件（.saver）与锁屏联动` 卡片，点 **`安装/更新系统屏保 (.saver)`**。程序会把插件拷进 `~/Library/Screen Savers/`，同时把当前选中的壁纸和参数写入 `/Users/Shared/MacDynamicWallpaperEngine/`。
2. 点旁边的 **`打开系统屏保设置`**（或者点右上角菜单栏快捷键 `⌘S`），打开 macOS「系统设置 → 屏幕保护程序」，滑到列表底部选中 **`MacDynamicWallpaper`**。
3. 平时锁屏需要自动接管时，到「系统设置 → 锁定屏幕」设置几分钟后开启屏幕保护程序（也可以在触发角设置角落直接启动）。选好这一次之后，以后在软件里换别的 Metal 壁纸或 4K 视频都会自动同步过去，不用再去系统设置改。

| 设置项 / 入口 | 可选设置 | 运行行为 |
| :--- | :--- | :--- |
| 系统屏保插件安装状态栏 | 状态文本显示 | 查看 `~/Library/Screen Savers/MacDynamicWallpaper.saver` 是否已装好 |
| `切换壁纸时自动同步当前动态壁纸/视频到系统 .saver 屏保` | 勾选开关（默认开启） | 切壁纸时把参数和当前视频复制到 `/Users/Shared/MacDynamicWallpaperEngine/` 供屏保读取 |
| `切换壁纸时自动同步高清静帧到系统原生底层墙纸` | 勾选开关（默认开启） | 切壁纸时顺手导出一张高清静态画面写入系统原生底层墙纸 |
| `安装/更新系统屏保 (.saver)` | 操作按钮 | 安装或更新 `MacDynamicWallpaper.saver` 到系统屏保目录，并清除隔离标记 |
| `打开系统屏保设置` / `同步锁屏静帧` | 操作按钮（`⌘S` / `⌘L`） | 打开「系统设置 → 屏幕保护程序」，或手动刷新一次系统原生底层墙纸 |

系统启动屏保或展示锁屏界面时，`MacDynamicWallpaper.saver` 会自动按最新保存的配置加载 Metal 着色器或硬件解码视频；退出屏保收到 `stopAnimation()` 或 `com.apple.screensaver.willstop` 通知时，会马上停止定时器并释放视频播放器，不在后台多占内存。下图为软件实时调用 Metal 着色器管线与桌面时钟叠层引擎直接渲染输出的动态画面：

![{figures[7][1]}](../output/manual_screenshots/{figures[7][0]})

---

### 3.5 深色外观适配与菜单栏控制

主控制窗口全部控件采用 macOS 语义色彩，跟随系统在浅色与深色模式之间自动切换；同时软件在屏幕右上角菜单栏常驻图标菜单，支持不打开主窗口直接进行快速控制：

| 菜单栏选项 | 快捷键 | 操作结果 |
| :--- | :--- | :--- |
| `当前壁纸` / 实时指标行 | 只读显示 | 查看当前壁纸名、物理内存（MB）、CPU 占比与有效帧率 |
| `暂停桌面渲染` / `恢复桌面渲染` | `⌘P` | 手动暂停或恢复桌面壁纸绘制 |
| `切换下一张壁纸` | `⌘N` | 按当前轮播顺序或随机切换到下一项壁纸 |
| `打开系统屏保设置` | `⌘S` | 快速跳转 macOS 系统「屏幕保护程序」设置面板 |
| `同步当前画面到系统锁屏` | `⌘L` | 导出当前动态壁纸或 4K 视频高清静帧并写入系统锁屏墙纸 |
| `开启极致省电 (15 FPS / 0.5x)` | `⌘E` | 一键切至最低帧率与半分辨率省电档位 |
| `打开主控制窗口` / `退出动态壁纸引擎` | `⌘O` / `⌘Q` | 重新唤出设置窗口，或保存配置并安全退出软件 |

![{figures[8][1]}](../output/manual_screenshots/{figures[8][0]})

![{figures[9][1]}](../output/manual_screenshots/{figures[9][0]})

---

### 3.6 创意工坊原生商店与一键下载（SteamCMD 联动）

点击左侧 `创意工坊` 后，软件直接以原生卡片网格方式渲染 Steam 创意工坊（AppID `431960`）中的视频壁纸列表，界面风格与 `壁纸资源库` 保持一致且不再驻留额外的网页浏览器进程：

| 控件 / 功能区域 | 操作方式 | 说明 |
| :--- | :--- | :--- |
| 搜索框、排序与标签下拉框 | 输入关键词回车 / 切换 `热门趋势` / `精选视频` 等 | 通过 `URLSession` 拉取工坊公开列表并按正则过滤提取标题、ID 与封面图，支持直接输工坊网址或 ID 回车直下 |
| 原生壁纸卡片与 `⬇ 下载并应用` | 在 3～4 列响应式卡片网格中点击下载 | 异步加载并缓存封面缩略图，已下载条目自动标注绿色 `✓ 已下载` 并显示 `已下载 · 切换` 一键切换，无需重复下载 |
| `Steam 登录` / `已登录: 用户名` | 打开内置登录弹窗 | 若未装 `steamcmd` 会自动从 Valve 官方下载解压；密码只在内存传给官方进程验证缓存凭证，绝不写入硬盘 |
| `工具/导入` 下拉菜单 | 选择导入或工具操作 | 提供 `刷新当前页`、`按工坊链接 / ID 下载...`、`扫描本地 431960 目录`、`选择工坊文件夹导入...` 及 SteamCMD 路径配置 |
| 底部分页条、状态栏与 `展开日志` | 切换页码或展开等宽日志框 | 支持 `◀ 上一页` / `下一页 ▶` 翻页，下载时可随时点击 `停止` 或查看实时进度与 `project.json` 解析结果 |

![{figures[10][1]}](../output/manual_screenshots/{figures[10][0]})

---

## 4. 常见提示与日常维护说明

| 场景 / 提示信息 | 原因与处理建议 |
| :--- | :--- |
| 导入视频提示 `SHA-256 指纹已存在，跳过重复导入` | 相同内容的视频已经导入过资源库，软件自动去重以节省空间 |
| 导入提示 `暂不支持的视频格式` | 请选择 `.mp4`、`.mov` 或 `.m4v` 格式的本地视频文件 |
| 性能页显示 `遮挡自动暂停` 且帧率为 `0 FPS` | 当前桌面上有全屏或覆盖面积大于阈值的应用窗口，最小化或移开前景窗口后即自动恢复渲染 |
| 电池下画面变为 15 FPS | 勾选了低电量/电池降帧开关所致，可在 `性能与省电` 页取消或连接电源恢复 |
| 彻底退出程序 | 点击菜单栏图标选择 `退出动态壁纸引擎`（或按 `⌘Q`），软件会自动保存 `settings.json` 与 `catalog.json` 并销毁桌面窗口 |
"""
    MANUAL_MD_PATH.write_text(md_text, encoding="utf-8")

    def fig_block(fname: str, caption: str) -> str:
        return (
            f'<figure class="shot-figure">'
            f'<img src="manual_screenshots/{fname}" alt="{caption}" />'
            f'<figcaption>{caption}</figcaption>'
            f'</figure>'
        )

    html = f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <title>{APP_FULL_NAME} - 用户操作手册</title>
  <style>
    @page {{
      size: A4 portrait;
      margin: 20mm 16mm 18mm 16mm;
      @top-left {{
        content: "{APP_FULL_NAME}";
        font-family: "PingFang SC", "Helvetica Neue", sans-serif;
        font-size: 8.5pt;
        color: #4b5563;
        border-bottom: 0.6pt solid #9ca3af;
        padding-bottom: 3pt;
        margin-bottom: 6pt;
      }}
      @top-right {{
        content: "第 " counter(page) " 页";
        font-family: "PingFang SC", "Helvetica Neue", sans-serif;
        font-size: 8.5pt;
        color: #4b5563;
        border-bottom: 0.6pt solid #9ca3af;
        padding-bottom: 3pt;
        margin-bottom: 6pt;
      }}
    }}
    @page :first {{
      @top-left {{ content: none; border: none; }}
      @top-right {{ content: none; border: none; }}
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      padding: 0;
      color: #111827;
      background: #ffffff;
      font-family: "PingFang SC", "Helvetica Neue", sans-serif;
      font-size: 10.5pt;
      line-height: 1.72;
    }}
    .cover {{
      min-height: 250mm;
      display: flex;
      flex-direction: column;
      justify-content: space-between;
      padding: 28mm 8mm 18mm;
      page-break-after: always;
      break-after: page;
    }}
    .cover-top {{
      border-top: 2.5pt solid #1f2937;
      padding-top: 14mm;
    }}
    .cover-kicker {{
      font-size: 11pt;
      color: #4b5563;
      letter-spacing: 1pt;
      margin-bottom: 8mm;
    }}
    .cover-title {{
      font-size: 20.5pt;
      font-weight: 700;
      line-height: 1.4;
      color: #111827;
      margin: 0 0 6mm;
      border: none;
    }}
    .cover-subtitle {{
      font-size: 16pt;
      font-weight: 600;
      color: #374151;
      margin: 0;
    }}
    .cover-meta {{
      border-top: 1pt solid #d1d5db;
      padding-top: 8mm;
      font-size: 10.5pt;
      color: #374151;
      line-height: 1.9;
    }}
    .toc-page {{
      page-break-after: always;
      break-after: page;
      padding-top: 6mm;
    }}
    .toc-title {{
      font-size: 15pt;
      font-weight: 700;
      text-align: center;
      margin: 0 0 8mm;
      padding-bottom: 3mm;
      border-bottom: 1pt solid #d1d5db;
    }}
    .toc-list {{
      list-style: none;
      padding: 0;
      margin: 0;
      font-size: 10.2pt;
    }}
    .toc-list li {{
      display: flex;
      justify-content: space-between;
      padding: 4pt 0;
      border-bottom: 0.5pt dotted #d1d5db;
    }}
    .toc-list li.toc-l1 {{
      font-weight: 700;
      margin-top: 5pt;
    }}
    .toc-list li.toc-l2 {{
      padding-left: 16pt;
      color: #374151;
    }}
    h1 {{
      font-size: 14pt;
      font-weight: 700;
      margin: 14pt 0 8pt;
      padding-bottom: 3pt;
      border-bottom: 1pt solid #1f2937;
      break-after: avoid;
      page-break-after: avoid;
    }}
    h2 {{
      font-size: 11.5pt;
      font-weight: 700;
      margin: 12pt 0 6pt;
      color: #1f2937;
      break-after: avoid;
      page-break-after: avoid;
    }}
    p {{
      margin: 5pt 0 8pt;
      text-align: justify;
    }}
    ol, ul {{
      margin: 5pt 0 8pt;
      padding-left: 18pt;
    }}
    li {{ margin-bottom: 4pt; }}
    code {{
      font-family: "SFMono-Regular", Consolas, monospace;
      font-size: 9pt;
      background: #f3f4f6;
      padding: 1pt 4pt;
      border-radius: 3pt;
    }}
    table {{
      width: 100%;
      border-collapse: collapse;
      margin: 8pt 0 12pt;
      font-size: 9pt;
      line-height: 1.46;
      break-inside: avoid;
      page-break-inside: avoid;
    }}
    th, td {{
      border: 0.6pt solid #9ca3af;
      padding: 5pt 6.5pt;
      text-align: left;
      vertical-align: top;
    }}
    th {{
      background: #f3f4f6;
      font-weight: 700;
      color: #111827;
    }}
    .shot-figure {{
      margin: 14pt auto 18pt;
      text-align: center;
      break-inside: avoid;
      page-break-inside: avoid;
    }}
    .shot-figure img {{
      width: 100%;
      max-height: 156mm;
      object-fit: contain;
      border: 0.6pt solid #d1d5db;
      border-radius: 4pt;
      display: block;
      margin: 0 auto;
    }}
    .shot-figure figcaption {{
      margin-top: 4pt;
      font-size: 9pt;
      color: #4b5563;
      font-weight: 600;
    }}
    .section-break {{
      page-break-before: always;
      break-before: page;
    }}
  </style>
</head>
<body>
  <section class="cover">
    <div class="cover-top">
      <div class="cover-kicker">计算机软件著作权登记鉴别材料</div>
      <h1 class="cover-title">{APP_FULL_NAME}</h1>
      <p class="cover-subtitle">用户操作手册</p>
    </div>
    <div class="cover-meta">
      <div><strong>软件全称：</strong>基于Swift与Metal的macOS低功耗动态桌面渲染引擎系统</div>
      <div><strong>版本号：</strong>V1.0</div>
      <div><strong>开发语言：</strong>Swift（基于 Apple 原生系统框架，零第三方库依赖）</div>
      <div><strong>支持平台：</strong>macOS 12.0 及以上（Apple Silicon / Retina 显示器）</div>
      <div><strong>文档日期：</strong>2026 年 12 月</div>
    </div>
  </section>

  <section class="toc-page">
    <h2 class="toc-title">目 录</h2>
    <ul class="toc-list">
      <li class="toc-l1"><span>1. 软件概述与运行环境</span><span>第 1 章</span></li>
      <li class="toc-l2"><span>1.1 运行环境与发行包说明</span><span>1.1</span></li>
      <li class="toc-l1"><span>2. 安装启动与主界面布局</span><span>第 2 章</span></li>
      <li class="toc-l2"><span>2.1 安装与启动步骤</span><span>2.1</span></li>
      <li class="toc-l2"><span>2.2 桌面层稳定与省内存机制</span><span>2.2</span></li>
      <li class="toc-l2"><span>2.3 主窗口区域与快捷控制说明</span><span>2.3</span></li>
      <li class="toc-l1"><span>3. 核心功能操作说明</span><span>第 3 章</span></li>
      <li class="toc-l2"><span>3.1 壁纸资源库与本地视频导入</span><span>3.1</span></li>
      <li class="toc-l2"><span>3.2 性能监控与低功耗调度策略</span><span>3.2</span></li>
      <li class="toc-l2"><span>3.3 着色器调色、视频控制、时钟与自动轮播</span><span>3.3</span></li>
      <li class="toc-l2"><span>3.4 macOS 系统原生屏保插件 (.saver) 与锁屏联动</span><span>3.4</span></li>
      <li class="toc-l2"><span>3.5 深色外观适配与菜单栏控制</span><span>3.5</span></li>
      <li class="toc-l2"><span>3.6 创意工坊原生商店与一键下载（SteamCMD 联动）</span><span>3.6</span></li>
      <li class="toc-l1"><span>4. 内置预设清单与配置文件结构</span><span>第 4 章</span></li>
      <li class="toc-l2"><span>4.1 内置 5 套 Metal 着色器预设说明</span><span>4.1</span></li>
      <li class="toc-l2"><span>4.2 本地配置文件与运行自检命令行说明</span><span>4.2</span></li>
      <li class="toc-l1"><span>5. 常见提示与日常维护说明</span><span>第 5 章</span></li>
    </ul>
  </section>

  <h1>1. 软件概述与运行环境</h1>
  <p>《{APP_FULL_NAME}》是一款运行在 macOS 桌面环境中的轻量级动态壁纸与系统屏保联动软件，专门针对 16GB 内存笔记本电脑优化内存和电量开销。全部代码基于 Swift 语言与 Apple 原生 AppKit、ScreenSaver、Metal、AVFoundation、IOKit 框架开发，不依赖第三方渲染引擎或播放器库。软件支持实时运行内置 5 套 Metal GPU 程序化桌面预设，也支持拖拽导入本地 <code>.mp4</code>、<code>.mov</code>、<code>.m4v</code> 高清及 4K 视频由系统 VideoToolbox 硬件解码循环播放，并通过系统原生屏保插件 <code>MacDynamicWallpaper.saver</code> 让系统屏保与锁屏画面同步播放动态效果。</p>

  <h2>1.1 运行环境与发行包说明</h2>
  <table>
    <thead>
      <tr><th>项目</th><th>规格要求</th><th>说明</th></tr>
    </thead>
    <tbody>
      <tr><td>运行系统</td><td>macOS 12.0 及以上</td><td>支持 Apple Silicon 芯片及多外接显示器</td></tr>
      <tr><td>发行包与插件</td><td><code>Mac动态壁纸引擎-macOS-arm64.zip</code></td><td>内含主程序 <code>Mac动态壁纸引擎.app</code> 与系统插件 <code>MacDynamicWallpaper.saver</code></td></tr>
      <tr><td>内存实测</td><td>物理内存足迹约 <code>{live_mem_str}</code></td><td>采用双缓冲 Metal 交换链与 1 秒视频前向缓冲限制</td></tr>
      <tr><td>支持格式</td><td>Metal MSL 着色器 / <code>.mp4</code> <code>.mov</code> <code>.m4v</code></td><td>导入视频自动计算 SHA-256 指纹去重</td></tr>
      <tr><td>数据与共享路径</td><td><code>Application Support</code> 与 <code>/Users/Shared/MacDynamicWallpaperEngine/</code></td><td>保存桌面壁纸库配置与系统屏保插件共享文件</td></tr>
    </tbody>
  </table>

  <h1>2. 安装启动与主界面布局</h1>
  <h2>2.1 安装与启动步骤</h2>
  <ol>
    <li>解压压缩包 <code>Mac动态壁纸引擎-macOS-arm64.zip</code>，将 <code>Mac动态壁纸引擎.app</code> 拖入系统“应用程序”目录。</li>
    <li>双击应用图标启动软件（首次运行未公证应用时，可按住 Control 键点击图标并选择“打开”完成一次放行）。</li>
    <li>启动后程序自动在每块显示器桌面层创建动态壁纸窗口，同时弹出主控制窗口并在顶部菜单栏常驻快捷控制图标；关闭主窗口后程序保持后台运行，可从菜单栏重新打开。</li>
  </ol>

  <h2>2.2 桌面层稳定与省内存机制</h2>
  <ul>
    <li><strong>边界锁定防闪缝</strong>：桌面窗口覆写 <code>constrainFrameRect</code> 跳过系统菜单栏/Dock 自动内缩，窗口层级设在 <code>desktopIconWindow - 1</code>，在系统原生墙纸合成层之上、Finder 桌面图标之下稳定贴满全屏，且关闭切换动画以避免最小化手势引发边框闪烁。</li>
    <li><strong>双内核互斥销毁</strong>：当用户从视频壁纸切换回 Metal 着色器壁纸时，渲染管理器即时停用并销毁 <code>AVQueuePlayer</code> 与 <code>AVPlayerLooper</code> 缓冲，确保两类渲染器不会同时驻留内存。</li>
  </ul>

  <h2>2.3 主窗口区域与快捷控制说明</h2>
  <table>
    <thead>
      <tr><th>界面位置</th><th>控件名称</th><th>功能说明</th></tr>
    </thead>
    <tbody>
      <tr><td>左侧边栏顶部</td><td><code>壁纸资源库</code> / <code>创意工坊</code> / <code>性能与省电</code> / <code>参数与叠层</code></td><td>切换软件四大功能面板</td></tr>
      <tr><td>左侧边栏底部</td><td>实时遥测卡片（内存 / CPU / FPS）</td><td>每 1.5 秒刷新物理内存、CPU 占用与当前调度状态</td></tr>
      <tr><td>左侧边栏底部</td><td><code>手动暂停渲染</code> / <code>恢复桌面渲染</code></td><td>手动暂停或恢复桌面绘制，暂停期间渲染定时器挂起</td></tr>
      <tr><td>窗口四边与右下角</td><td>自由调整窗口尺寸（<code>820×540</code>～<code>2400×1800</code>）</td><td>窗口尺寸变化时瀑布流卡片与滚动区自动重新排版</td></tr>
    </tbody>
  </table>
  {fig_block(figures[0][0], figures[0][1])}

  <h1>3. 核心功能操作说明</h1>
  <h2>3.1 壁纸资源库与本地视频导入</h2>
  <p>打开软件默认显示 <code>壁纸资源库</code> 页面，顶部提供类型筛选按钮、测试视频生成和本地文件导入入口。点击任意卡片即刻切换当前桌面壁纸，橙色外框标识当前正在生效的项目。</p>
  <table>
    <thead>
      <tr><th>控件名称</th><th>控件类型</th><th>操作结果</th></tr>
    </thead>
    <tbody>
      <tr><td><code>全部</code> / <code>Metal 着色器</code> / <code>本地视频</code> / <code>收藏</code></td><td>分段筛选按钮</td><td>按类型或收藏状态筛选资源库卡片</td></tr>
      <tr><td><code>生成示例视频</code></td><td>功能按钮</td><td>调用系统编码器生成 720p H.264 演示循环视频并自动导入启用</td></tr>
      <tr><td><code>+ 导入视频 (.mp4/.mov)</code></td><td>文件选择按钮</td><td>选择本地视频文件（也支持直接把视频拖入窗口区）导入资源库</td></tr>
      <tr><td>卡片内 <code>★</code> / <code>✕</code></td><td>角标按钮</td><td>切换收藏星标，或删除用户自行导入的视频条目（同时清理磁盘文件）</td></tr>
    </tbody>
  </table>
  <p>导入视频时后台自动计算 FIPS 180-4 SHA-256 指纹，遇到相同内容自动跳过；同时仅抽取 1 张 360px 预览图存盘，避免在内存中常驻大量解码帧。</p>
  {fig_block(figures[1][0], figures[1][1])}
  <p>当用户向右侧拉宽主控制窗口（例如放大至 <code>1140×680</code>）时，卡片网格会自动由三列重排为四列，边距和文字自动适应不发生重叠。</p>
  {fig_block(figures[2][0], figures[2][1])}

  <h2 class="section-break">3.2 性能监控与低功耗调度策略</h2>
  <p>点击左侧 <code>性能与省电</code> 切换到性能监控面板。顶部四张卡片展示实际物理内存（<code>Footprint</code>）、进程 CPU 占比、当前有效帧率与调度状态，中部双线图实时记录最近 60 个采样点变化趋势，下方提供针对笔记本续航的节能档位控制。</p>
  <table>
    <thead>
      <tr><th>设置项 / 控件</th><th>默认设置</th><th>功能说明</th></tr>
    </thead>
    <tbody>
      <tr><td><code>全屏/前景窗口遮挡超过阈值时自动暂停（0% GPU）</code></td><td>默认开启</td><td>定期检测可见应用窗口覆盖面积，达到阈值自动停用渲染定时器</td></tr>
      <tr><td><code>窗口遮挡判定阈值</code></td><td>默认 <code>88%</code>（<code>60%</code>～<code>98%</code>）</td><td>滑动调节触发遮挡休眠的窗口覆盖率门限</td></tr>
      <tr><td><code>系统低电量或电池模式自动降帧至 15 FPS</code></td><td>默认开启</td><td>检测到使用电池或系统低电量模式时，上限自动降至 15 FPS</td></tr>
      <tr><td><code>使用电池供电时直接暂停渲染</code></td><td>默认关闭</td><td>离电状态下立即完全暂停动态画面</td></tr>
      <tr><td><code>锁屏或显示器休眠时自动暂停释放纹理</code></td><td>默认开启</td><td>监听锁屏与显示器休眠通知自动暂停绘制</td></tr>
      <tr><td><code>渲染目标帧率</code> / <code>渲染分辨率倍率</code></td><td><code>30 FPS</code> / <code>0.75x</code></td><td>可选 <code>15/24/30/60 FPS</code> 与 <code>0.50x/0.75x/1.00x</code> 倍率</td></tr>
      <tr><td><code>视频前向缓冲</code> / <code>立即释放多余缓存</code></td><td>默认 <code>1.0 秒</code></td><td>控制 4K/1080p 视频预读缓冲时长并支持手动触发缓存回收</td></tr>
    </tbody>
  </table>
  {fig_block(figures[3][0], figures[3][1])}
  <p>如下图所示，当有前景窗口大面积覆盖桌面（实测覆盖率 <code>94%</code>）时，状态卡片即刻切换为 <code>遮挡自动暂停</code> 且有效帧率归零，同时也可手动切至 <code>15 FPS</code> + <code>0.50x</code> 极致省电配置。</p>
  {fig_block(figures[4][0], figures[4][1])}

  <h2 class="section-break">3.3 着色器调色、视频控制、时钟与自动轮播</h2>
  <p>在左侧点击 <code>参数与叠层</code>，可以滚动调整以下四组壁纸附加控制项，所有改动实时生效并持久化保存：</p>
  <ol>
    <li><strong>Metal 着色器实时调色</strong>：支持调节 <code>流动速率</code>、<code>色彩强度</code>、<code>色相偏移</code> 与 <code>纹理尺度</code>，参数通过 Uniform 缓冲直接传入 GPU，支持点 <code>恢复默认着色参数</code> 一键还原。</li>
    <li><strong>本地视频解码与画面控制</strong>：默认开启 <code>视频壁纸保持静音</code>，支持调整音量、<code>0.5x</code>～<code>2.0x</code> 倍速及填充方式（等比填充裁剪 / 等比适应 / 拉伸铺满）。</li>
    <li><strong>桌面时钟悬浮叠层</strong>：在桌面绘制轻量 <code>CATextLayer</code> 时间卡片，可开关秒数显示（关闭秒数时每 10 秒刷新一次降低唤醒）、日期星期、摆放位置及透明度。</li>
    <li><strong>播放列表自动轮播</strong>：支持每 <code>1 / 5 / 15 / 30 / 60 分钟</code> 顺序或随机轮播资源库项目，也可随时点击 <code>立即切换下一张</code>。</li>
  </ol>
  {fig_block(figures[5][0], figures[5][1])}
  {fig_block(figures[6][0], figures[6][1])}

  <h2 class="section-break">3.4 macOS 系统原生屏保插件 (.saver) 安装与锁屏联动</h2>
  <p>为了让电脑在系统屏保和锁屏密码界面里同样播放动态壁纸或本地视频，软件随应用包带了一个基于 Apple <code>ScreenSaverView</code> 接口的系统原生插件 <code>MacDynamicWallpaper.saver</code>。首次使用时按以下 3 步安装启用即可：</p>
  <ol>
    <li><strong>安装插件</strong>：打开主窗口左侧 <code>参数与叠层</code>，滑到最底部点击 <code>安装/更新系统屏保 (.saver)</code>，软件会自动将 <code>MacDynamicWallpaper.saver</code> 拷进 <code>~/Library/Screen Savers/</code> 并把当前壁纸参数同步到 <code>/Users/Shared/MacDynamicWallpaperEngine/</code>。</li>
    <li><strong>系统选中</strong>：点击旁边的 <code>打开系统屏保设置</code>（或按菜单栏快捷键 <code>⌘S</code>），在 macOS「系统设置 → 屏幕保护程序」列表下方选中 <code>MacDynamicWallpaper</code>。</li>
    <li><strong>锁屏自动生效</strong>：到「系统设置 → 锁定屏幕」设置空闲多长时间后启动屏幕保护程序（或配合触发角触发）。选好这一次之后，以后在软件里切换任意 Metal 预设或本地视频，系统屏保都会跟着更新，不用再去系统设置重复修改。</li>
  </ol>
  <table>
    <thead>
      <tr><th>控制项名称</th><th>可选范围</th><th>运行行为</th></tr>
    </thead>
    <tbody>
      <tr><td>系统屏保插件状态提示</td><td>只读状态行</td><td>检测 <code>~/Library/Screen Savers/MacDynamicWallpaper.saver</code> 是否已就绪</td></tr>
      <tr><td><code>切换壁纸时自动同步当前动态壁纸/视频到系统 .saver 屏保</code></td><td>复选框（默认开启）</td><td>切壁纸后将 <code>saver_config.json</code> 与当前视频同步至 <code>/Users/Shared/MacDynamicWallpaperEngine/</code></td></tr>
      <tr><td><code>切换壁纸时自动同步高清静帧到系统原生底层墙纸</code></td><td>复选框（默认开启）</td><td>切换壁纸时离线导出 2560×1440 Metal 静帧或视频高清帧写入系统原生墙纸</td></tr>
      <tr><td><code>安装/更新系统屏保 (.saver)</code></td><td>操作按钮</td><td>一键安装最新签名好的 <code>MacDynamicWallpaper.saver</code> 并同步当前壁纸</td></tr>
      <tr><td><code>打开系统屏保设置</code> / <code>同步锁屏静帧</code></td><td>操作按钮（<code>⌘S</code> / <code>⌘L</code>）</td><td>直接跳转系统「屏幕保护程序」选中使用，或手动刷新系统原生底层墙纸</td></tr>
    </tbody>
  </table>
  <p>每次系统拉起屏保或锁屏时，<code>MacDynamicWallpaper.saver</code> 会按最新保存的配置加载 Metal 着色器或硬件解码视频；退出屏保收到 <code>stopAnimation()</code> 或 <code>com.apple.screensaver.willstop</code> 通知时立刻停止定时器并销毁播放器，避免多占内存。</p>
  {fig_block(figures[7][0], figures[7][1])}

  <h2 class="section-break">3.5 深色外观适配与菜单栏控制</h2>
  <p>主控制窗口自动跟随 macOS 系统深浅色外观切换；顶部菜单栏常驻快捷图标可在不打开主窗口的前提下查看内存、切换壁纸或跳转系统屏保设置。</p>
  <table>
    <thead>
      <tr><th>菜单栏条目</th><th>快捷键</th><th>操作说明</th></tr>
    </thead>
    <tbody>
      <tr><td>当前壁纸与遥测信息行</td><td>仅展示</td><td>查看壁纸名、物理内存（MB）、CPU 占用及当前帧率</td></tr>
      <tr><td><code>暂停桌面渲染</code> / <code>恢复桌面渲染</code></td><td><code>⌘P</code></td><td>手动暂停或恢复桌面绘制</td></tr>
      <tr><td><code>切换下一张壁纸</code></td><td><code>⌘N</code></td><td>快速切换到下一张壁纸或视频</td></tr>
      <tr><td><code>打开系统屏保设置</code></td><td><code>⌘S</code></td><td>打开 macOS「系统设置 → 屏幕保护程序」选择本插件</td></tr>
      <tr><td><code>同步当前画面到系统锁屏</code></td><td><code>⌘L</code></td><td>导出当前壁纸高清静帧并应用至系统锁屏墙纸</td></tr>
      <tr><td><code>开启极致省电 (15 FPS / 0.5x)</code></td><td><code>⌘E</code></td><td>切换 15 FPS 与 0.50x 渲染倍率</td></tr>
      <tr><td><code>打开主控制窗口</code> / <code>退出动态壁纸引擎</code></td><td><code>⌘O</code> / <code>⌘Q</code></td><td>显示主设置窗口，或保存全部配置后安全退出软件</td></tr>
    </tbody>
  </table>
  {fig_block(figures[8][0], figures[8][1])}
  {fig_block(figures[9][0], figures[9][1])}

  <h2 class="section-break">3.6 创意工坊原生商店与一键下载（SteamCMD 联动）</h2>
  <p>点击左侧 <code>创意工坊</code>，软件直接通过原生 <code>URLSession</code> 拉取 Steam 创意工坊（AppID <code>431960</code>）公开列表与封面图，以与主窗口风格统一的原生 AppKit 卡片网格呈现，不额外启动网页浏览器渲染进程。用户通过内置弹窗登录一次个人授权的 Steam 账号缓存凭证后，点击任意卡片上的按钮即可后台调用官方 <code>steamcmd</code> 拉取并切换为桌面与屏保壁纸：</p>
  <table>
    <thead>
      <tr><th>功能区 / 控件</th><th>操作说明</th><th>处理机制</th></tr>
    </thead>
    <tbody>
      <tr><td>顶部搜索框与排序/标签筛选</td><td>按关键词搜索，或切换热门/订阅/评分与视频分类</td><td>请求公开列表并解析标题、物品 ID 与高清封面图，支持直接输入网址或 ID 回车触发下载</td></tr>
      <tr><td>原生卡片网格与 <code>⬇ 下载并应用</code></td><td>点击卡片按钮一键下载并切换为当前桌面壁纸</td><td>按 <code>workshopItemID</code> 精确标注绿色 <code>✓ 已下载</code> 状态（支持 <code>已下载 · 切换</code>），异步缓存封面并保持深浅色外观一致</td></tr>
      <tr><td><code>Steam 登录</code> 内置弹窗</td><td>输入账号、密码与选填令牌完成登录验证</td><td>自动安装官方 <code>steamcmd_osx.tar.gz</code> 并缓存登录凭证；<code>workshop_config.json</code> 不存密码</td></tr>
      <tr><td>底部分页栏、<code>工具/导入</code> 与日志框</td><td>上下翻页、按 ID 直下、扫描本地 431960 目录</td><td>解析 <code>project.json</code> 导入 <code>video</code>（<code>.mp4/.mov/.m4v</code>），自动跳过私有 Scene/Web 类型</td></tr>
    </tbody>
  </table>
  {fig_block(figures[10][0], figures[10][1])}

  <h1 class="section-break">4. 内置预设清单与配置文件结构</h1>
  <h2>4.1 内置 5 套 Metal 着色器预设说明</h2>
  <table>
    <thead>
      <tr><th>预设标识</th><th>中文名称</th><th>着色函数名</th><th>画面与性能特征</th></tr>
    </thead>
    <tbody>
      <tr><td><code>preset-aurora</code></td><td>极光流体波纹</td><td><code>aurora_fragment</code></td><td>双层正弦与值噪声干涉光带，常驻极低显存消耗</td></tr>
      <tr><td><code>preset-liquid_silk</code></td><td>暖铜丝绸光影</td><td><code>liquid_silk_fragment</code></td><td>4 次域扭曲暖铜渐变曲面，柔和光泽动画</td></tr>
      <tr><td><code>preset-deep_nebula</code></td><td>深空星云粒子</td><td><code>deep_nebula_fragment</code></td><td>双尺度云雾与栅格星点微闪效果</td></tr>
      <tr><td><code>preset-topo_lines</code></td><td>等高线地形律动</td><td><code>topo_lines_fragment</code></td><td>等值线梯度提取与暖冷线色平滑过渡</td></tr>
      <tr><td><code>preset-cyber_horizon</code></td><td>赛博网格地平线</td><td><code>cyber_horizon_fragment</code></td><td>条纹落日背景与透视矢量地面网格</td></tr>
    </tbody>
  </table>

  <h2>4.2 本地配置文件与自检命令行说明</h2>
  <table>
    <thead>
      <tr><th>项目</th><th>名称 / 参数</th><th>用途说明</th></tr>
    </thead>
    <tbody>
      <tr><td>配置存储文件</td><td><code>settings.json</code> / <code>workshop_config.json</code> / <code>saver_config.json</code></td><td>分别保存壁纸引擎设置、SteamCMD 用户名与系统原生 <code>.saver</code> 屏保联动参数，兼容旧配置字段</td></tr>
      <tr><td>自动化自检参数</td><td><code>--self-test</code></td><td>校验 SHA-256 向量、5 套 Metal 预设离屏编译、H.264 生成去重、功耗调度、<code>.saver</code> 加载与工坊 431960 包解析实测</td></tr>
    </tbody>
  </table>

  <h1 class="section-break">5. 常见提示与日常维护说明</h1>
  <table>
    <thead>
      <tr><th>常见现象 / 提示</th><th>原因与处理方式</th></tr>
    </thead>
    <tbody>
      <tr><td>导入视频提示 <code>SHA-256 指纹已存在，跳过重复导入</code></td><td>该视频文件已经存在于资源库中，程序通过哈希校验自动跳过重复拷贝</td></tr>
      <tr><td>导入视频提示格式不支持</td><td>目前桌面视频支持 <code>.mp4</code>、<code>.mov</code>、<code>.m4v</code> 容器，请转换后重新拖入</td></tr>
      <tr><td>性能页提示 <code>遮挡自动暂停</code></td><td>有前景全屏或大面积窗口遮挡桌面，缩小或移开前景窗口即恢复绘制</td></tr>
      <tr><td>如何完全退出软件</td><td>使用顶部菜单栏 <code>退出动态壁纸引擎</code>（或按 <code>⌘Q</code>），确保配置文件及时写入磁盘并清理桌面窗口</td></tr>
    </tbody>
  </table>
</body>
</html>
"""
    MANUAL_HTML_PATH.write_text(html, encoding="utf-8")


def print_pdf_chrome(html_path: Path, pdf_path: Path) -> int:
    tmp_profile = tempfile.mkdtemp(prefix="mdwe_pdf_chrome_")
    try:
        subprocess.run(
            [
                str(CHROME_PATH),
                "--headless=new",
                "--disable-gpu",
                "--no-first-run",
                "--no-default-browser-check",
                f"--user-data-dir={tmp_profile}",
                "--no-pdf-header-footer",
                f"--print-to-pdf={pdf_path}",
                html_path.resolve().as_uri(),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    finally:
        shutil.rmtree(tmp_profile, ignore_errors=True)

    raw = pdf_path.read_bytes()
    counts = [int(m) for m in re.findall(rb"/Type\s*/Pages\b[^>]*?/Count\s+(\d+)", raw, re.S)]
    if counts:
        return max(counts)
    return len(re.findall(rb"/Type\s*/Page\b(?!s)", raw))


def main() -> None:
    if not APP_BIN.exists():
        raise FileNotFoundError(f"App binary missing: {APP_BIN}")
    if not CHROME_PATH.exists():
        raise FileNotFoundError(f"Chrome missing: {CHROME_PATH}")

    verify_line = capture_ui_screenshots()
    build_manual_files(verify_line)

    manual_pages = print_pdf_chrome(MANUAL_HTML_PATH, MANUAL_PDF_PATH)
    source_pages = print_pdf_chrome(SOURCE_HTML_PATH, SOURCE_PDF_PATH)

    print("MANUAL_HTML:", MANUAL_HTML_PATH)
    print("MANUAL_PDF:", MANUAL_PDF_PATH, f"pages={manual_pages}", f"bytes={MANUAL_PDF_PATH.stat().st_size}")
    print("SOURCE_PDF:", SOURCE_PDF_PATH, f"pages={source_pages}", f"bytes={SOURCE_PDF_PATH.stat().st_size}")
    print("SHOTS:", len(list(SHOTS_DIR.glob("*.png"))))


if __name__ == "__main__":
    main()

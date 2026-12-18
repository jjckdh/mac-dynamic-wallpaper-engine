#!/usr/bin/env python3
"""Export 60-page (50 lines/page) pure Swift copyright source materials."""

import html
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC_DIR = ROOT / "Sources"
SAVER_SRC_DIR = ROOT / "ScreenSaverSources"
OUT_DIR = ROOT / "output"
SOFTWARE_FULL_NAME = "基于Swift与Metal的macOS低功耗动态桌面渲染引擎系统 V1.0"
LINES_PER_PAGE = 50
TOTAL_PAGES = 60


def collect_swift_lines():
    files = sorted(list(SRC_DIR.rglob("*.swift")) + list(SAVER_SRC_DIR.rglob("*.swift")))
    all_lines = []
    file_stats = []
    bad_hits = []

    for f in files:
        text = f.read_text(encoding="utf-8")
        if re.search(r"(MIT License|Apache License|Copyright \(c\))", text, re.I):
            bad_hits.append(str(f.relative_to(ROOT)))
        non_empty = [line.rstrip() for line in text.splitlines() if line.strip()]
        rel = str(f.relative_to(ROOT))
        all_lines.append(f"// ===== 文件: {rel} =====")
        all_lines.extend(non_empty)
        file_stats.append((rel, len(non_empty)))

    if bad_hits:
        raise RuntimeError(f"Detected third-party license text in: {bad_hits}")
    return all_lines, file_stats


def pick_60_pages(lines):
    half_lines = 30 * LINES_PER_PAGE  # 1500
    if len(lines) >= 2 * half_lines:
        front = lines[:half_lines]
        back = lines[-half_lines:]
        combined = front + back
    else:
        combined = lines[:]
        while len(combined) < 2 * half_lines:
            combined.append("// ---")
    pages = [combined[i * LINES_PER_PAGE:(i + 1) * LINES_PER_PAGE] for i in range(TOTAL_PAGES)]
    return pages


def write_outputs(pages, total_valid_lines, file_stats):
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    txt_path = OUT_DIR / "送审源代码_60页.txt"
    html_path = OUT_DIR / "送审源代码_60页.html"

    txt_chunks = []
    html_pages = []
    for idx, page_lines in enumerate(pages, start=1):
        header_line = f"{SOFTWARE_FULL_NAME}    第 {idx} 页 / 共 {TOTAL_PAGES} 页"
        txt_chunks.append(header_line + "\n" + "-" * 72 + "\n" + "\n".join(page_lines))

        code_text = html.escape("\n".join(page_lines))
        html_pages.append(
            f"""
    <section class="page">
      <div class="page-header">
        <span>{html.escape(SOFTWARE_FULL_NAME)}</span>
        <span>第 {idx} 页</span>
      </div>
      <pre class="code-block">{code_text}</pre>
    </section>"""
        )

    txt_path.write_text("\n\n".join(txt_chunks) + "\n", encoding="utf-8")

    html_doc = f"""<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="UTF-8" />
  <title>{html.escape(SOFTWARE_FULL_NAME)} - 送审源代码（60页）</title>
  <style>
    @page {{
      size: A4 portrait;
      margin: 12mm 14mm 12mm 14mm;
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      padding: 0;
      background: #e5e7eb;
      color: #111827;
      font-family: "SFMono-Regular", Consolas, "PingFang SC", "Microsoft YaHei", monospace;
    }}
    .toolbar {{
      position: sticky;
      top: 0;
      z-index: 100;
      background: #0f172a;
      color: #ffffff;
      padding: 10px 20px;
      display: flex;
      justify-content: space-between;
      align-items: center;
      font-family: "PingFang SC", "Microsoft YaHei", sans-serif;
      font-size: 13px;
    }}
    .toolbar button {{
      background: #2563eb;
      color: #ffffff;
      border: none;
      border-radius: 6px;
      padding: 6px 14px;
      font-weight: 600;
      cursor: pointer;
    }}
    .page {{
      width: 210mm;
      min-height: 297mm;
      margin: 12px auto;
      padding: 12mm 14mm;
      background: #ffffff;
      box-shadow: 0 2px 10px rgba(0,0,0,0.12);
      page-break-after: always;
      break-after: page;
    }}
    .page:last-child {{
      page-break-after: auto;
      break-after: auto;
    }}
    .page-header {{
      display: flex;
      justify-content: space-between;
      align-items: center;
      border-bottom: 1px solid #374151;
      padding-bottom: 4px;
      margin-bottom: 8px;
      font-size: 9.5pt;
      font-family: "PingFang SC", "Microsoft YaHei", sans-serif;
      color: #1f2937;
    }}
    .code-block {{
      margin: 0;
      font-size: 8.4pt;
      line-height: 1.46;
      white-space: pre-wrap;
      word-break: break-all;
      font-family: "SFMono-Regular", Consolas, "PingFang SC", "Microsoft YaHei", monospace;
    }}
    @media print {{
      body {{ background: #ffffff; }}
      .toolbar {{ display: none !important; }}
      .page {{ width: auto; min-height: auto; margin: 0; padding: 0; box-shadow: none; }}
    }}
  </style>
</head>
<body>
  <div class="toolbar">
    <span>{html.escape(SOFTWARE_FULL_NAME)} · 送审源代码（总有效代码 {total_valid_lines} 行，已截取前30页+后30页=60页，每页50行）</span>
    <button onclick="window.print()">打印 / 另存为 PDF</button>
  </div>
  {''.join(html_pages)}
</body>
</html>
"""
    html_path.write_text(html_doc, encoding="utf-8")

    print("=" * 60)
    print(f"软件名称: {SOFTWARE_FULL_NAME}")
    print(f"扫描文件数: {len(file_stats)}")
    for rel, cnt in file_stats:
        print(f"  - {rel:<44} {cnt:>4} 行")
    print(f"去除空行后有效代码总行数: {total_valid_lines} 行")
    print(f"导出页数: {TOTAL_PAGES} 页（每页严格 {LINES_PER_PAGE} 行）")
    print(f"HTML 打印版: {html_path}")
    print(f"TXT  备份版: {txt_path}")
    print("=" * 60)


def main():
    lines, file_stats = collect_swift_lines()
    total_valid_lines = sum(c for _, c in file_stats)
    pages = pick_60_pages(lines)
    write_outputs(pages, total_valid_lines, file_stats)


if __name__ == "__main__":
    main()

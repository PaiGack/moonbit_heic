#!/usr/bin/env node
// Convert every image under testdata/ with both the official libheif tool
// (heif-convert) and this project's heic2png, then compare the primary image
// pixel by pixel. Results are written to a JSON file and rendered into docs/.
//
//   node scripts/compare_official.mjs
//   node scripts/compare_official.mjs --doc docs/testdata-官方工具对照.md
//   node scripts/compare_official.mjs --report /tmp/groups.md
//   node scripts/compare_official.mjs --plan
//
// This script diagnoses; it never gates. There is deliberately no `--check`:
// the numbers it prints are the ones under repair (docs/对齐官方实现方案.md §1).
// `--report` writes the five groups of §1, `--plan` lists the fixtures that
// have not been compared yet, and neither needs `heif-convert`.

import { execSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { decodePng, compareRgb } from "../testdata/analysis/png.mjs";
import {
  loadGroups,
  listTestdata,
  summarise,
  formatReport,
  plan,
  formatPlan,
} from "./groups.mjs";

const ROOT = path.resolve(import.meta.dirname, "..");
const TESTDATA = path.join(ROOT, "testdata");
const CLI = path.join(
  ROOT,
  "_build/native/debug/build/cmd/heic2png/heic2png.exe",
);
const OFFICIAL = "heif-convert";
const WORK = process.env.HEIC_COMPARE_WORK || "/tmp/heic-official-compare";
const RESULTS = path.join(WORK, "results.json");
const TIMEOUT_MS = 300_000;

///|
function args() {
  return process.argv.slice(2);
}

///|
/// Every HEIC/HEIF under testdata/, relative to it. The walk lives in
/// `groups.mjs` so the self-test can use it without this script.
function listImages() {
  return listTestdata(TESTDATA);
}

///|
function loadManifest() {
  const text = fs.readFileSync(path.join(TESTDATA, "manifest.tsv"), "utf8");
  const map = new Map();
  for (const line of text.split("\n").slice(1)) {
    if (!line.trim()) continue;
    const [file, exitCode, note, heicinfo] = line.split("\t");
    map.set(file, { exitCode, note: note || "", heicinfo: heicinfo || "" });
  }
  return map;
}

///|
function run(cmd, cmdArgs, timeout = TIMEOUT_MS) {
  const t0 = Date.now();
  const r = spawnSync(cmd, cmdArgs, {
    encoding: "utf8",
    timeout,
    maxBuffer: 4 * 1024 * 1024,
  });
  return {
    status: r.status,
    signal: r.signal || null,
    timedOut: !!r.error && r.error.code === "ETIMEDOUT",
    error: r.error ? String(r.error.message || r.error) : "",
    stdout: r.stdout || "",
    stderr: r.stderr || "",
    ms: Date.now() - t0,
  };
}

///|
function firstLine(text) {
  return String(text || "")
    .split("\n")
    .map((s) => s.trim())
    .find((s) => s.length > 0) || "";
}

///|
function whiteName(file) {
  return path.basename(file).replace(/\.(heic|heif)$/i, "").replace(/[^\w.-]+/g, "_");
}

///|
function officialCandidates(outPath) {
  if (fs.existsSync(outPath)) return [outPath];
  const stem = path.basename(outPath.slice(0, -4)).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const dir = path.dirname(outPath);
  return fs
    .readdirSync(dir)
    .filter((n) => new RegExp(`^${stem}-\\d+\\.png$`).test(n))
    .sort((a, b) => Number(a.match(/-(\d+)\.png$/)[1]) - Number(b.match(/-(\d+)\.png$/)[1]))
    .map((n) => path.join(dir, n));
}

///|
function pngSize(file) {
  const b = fs.readFileSync(file);
  return { width: b.readUInt32BE(16), height: b.readUInt32BE(20) };
}

///|
function describeSide(r, outFile, imageCount) {
  const side = {
    status: r.timedOut ? "timeout" : r.status,
    ms: r.ms,
    stderr: firstLine(r.stderr).replaceAll(`${TESTDATA}/`, ""),
    stdout: firstLine(r.stdout),
    output: outFile ? path.basename(outFile) : null,
    bytes: outFile ? fs.statSync(outFile).size : 0,
    imageCount,
  };
  if (outFile) {
    const png = decodePng(fs.readFileSync(outFile));
    side.width = png.width;
    side.height = png.height;
    side.depth = png.depth;
    side.colour = png.colour;
    side.rawRgb = png.rgb;
    side.rawAlpha = png.alpha;
  }
  return side;
}

///|
function compareOne(rel, force, extraOfficialArgs) {
  const index = listImages().indexOf(rel);
  const tag = `${index + 1}/${listImages().length}`.padStart(8);
  const src = path.join(TESTDATA, rel);
  const stem = whiteName(rel);
  const outDir = path.join(WORK, "png");
  fs.mkdirSync(outDir, { recursive: true });
  const officialOut = path.join(outDir, `${stem}.official.png`);
  const projectOut = path.join(outDir, `${stem}.project.png`);
  for (const p of [officialOut, projectOut]) {
    if (fs.existsSync(p)) fs.unlinkSync(p);
  }
  for (const p of fs.readdirSync(outDir)) {
    if (p.startsWith(`${stem}.official-`)) fs.unlinkSync(path.join(outDir, p));
  }
  console.log(`${tag} ${rel}`);

  const offRun = run(OFFICIAL, [...extraOfficialArgs, "--quiet", "-o", officialOut, src]);
  const projRun = run(CLI, ["-o", projectOut, src]);
  const proj = describeSide(projRun, fs.existsSync(projectOut) ? projectOut : null, 1);
  const candidates = officialCandidates(officialOut);
  let picked = candidates[0] || null;
  if (picked && proj.rawRgb && candidates.length > 1) {
    picked = candidates.find((c) => {
      const s = pngSize(c);
      return s.width === proj.width && s.height === proj.height;
    }) || picked;
  }
  const off = describeSide(offRun, picked, candidates.length);
  off.selectedIndex = picked ? candidates.indexOf(picked) + 1 : 0;

  const result = { file: rel, official: off, project: proj, comparison: {} };
  if (off.rawRgb && proj.rawRgb) {
    if (off.width === proj.width && off.height === proj.height) {
      const rgb = compareRgb(off.rawRgb, proj.rawRgb);
      const alpha = off.rawAlpha && proj.rawAlpha
        ? compareRgb(off.rawAlpha, proj.rawAlpha)
        : null;
      // JSON.stringify(Infinity) is null; store the exact-match marker as a
      // string so results.json, --report and --doc all show "∞", not "—".
      const serialisable = (c) => c && c.psnr === Infinity ? { ...c, psnr: "∞" } : c;
      result.comparison = {
        kind: "both-ok",
        dimsMatch: true,
        ...serialisable(rgb),
        alpha: serialisable(alpha),
      };
    } else {
      result.comparison = {
        kind: "both-ok",
        dimsMatch: false,
        note: `geometry ${off.width}x${off.height} vs ${proj.width}x${proj.height}`,
      };
    }
  } else if (off.rawRgb) {
    result.comparison = { kind: "only-official" };
  } else if (proj.rawRgb) {
    result.comparison = { kind: "only-project" };
  } else {
    result.comparison = { kind: "both-fail" };
  }
  for (const side of [off, proj]) {
    delete side.rawRgb;
    delete side.rawAlpha;
  }
  return result;
}

///|
function fmt(v, digits = 2) {
  if (v === Infinity || v === "Infinity" || v === "∞") return "∞";
  if (v === null || v === undefined) return "—";
  return Number(v).toFixed(digits);
}

///|
function writeDoc(results, outPath) {
  const manifest = loadManifest();
  const groups = new Map();
  for (const r of results) {
    const g = r.file.split("/")[0];
    if (!groups.has(g)) groups.set(g, []);
    groups.get(g).push(r);
  }
  const kindName = {
    "both-ok": "两侧都出图",
    "only-official": "仅官方出图",
    "only-project": "仅本项目出图",
    "both-fail": "两侧都失败",
  };
  const counts = {};
  for (const k of Object.keys(kindName)) {
    counts[k] = results.filter((r) => r.comparison.kind === k).length;
  }
  const bothOk = results.filter((r) => r.comparison.kind === "both-ok");
  const pixelOk = bothOk.filter((r) => r.comparison.dimsMatch);
  const identical = pixelOk.filter((r) => r.comparison.maxDiff === 0).length;
  const high = pixelOk.filter((r) => r.comparison.psnr >= 45).length;
  const officialOnly = results.filter((r) => r.comparison.kind === "only-official");
  const projectOnly = results.filter((r) => r.comparison.kind === "only-project");
  const bothFail = results.filter((r) => r.comparison.kind === "both-fail");
  const dimMismatch = bothOk.filter((r) => !r.comparison.dimsMatch);
  const multiImage = results.filter((r) => r.official.imageCount > 1);
  const versions = {
    date: new Date().toISOString(),
    os: execSync(". /etc/os-release && echo \"$PRETTY_NAME\"", { encoding: "utf8" }).trim(),
    heifConvert: execSync("heif-convert --version | head -1", { encoding: "utf8", shell: "/bin/bash" }).trim(),
    moon: execSync("moon --version", { encoding: "utf8" }).trim().replace(/\s+/g, " "),
    node: process.version,
  };
  const lines = [];
  lines.push("<!-- 由 node scripts/compare_official.mjs 生成；差异归因第 3、4 条与分组说明是手写补的，重跑时保留在本脚本里 -->");
  lines.push("# testdata 图片：官方 libheif 与本项目 heic2png 逐一对照");
  lines.push("");
  lines.push("> 本表是生成时刻的实测快照，逐行备注反映当时的代码状态；此后能力变化以 [README.mbt.md](../README.mbt.md) 为准，重跑本脚本刷新。");
  lines.push("");
  lines.push(`生成时间：${versions.date}`);
  lines.push("");
  lines.push("## 对照方法");
  lines.push("");
  lines.push(`- 官方工具：libheif 的 \`heif-convert\`（${versions.heifConvert}），命令 \`heif-convert --quiet -o <out.png> <input>\`，默认参数，不指定解码器插件。`);
  lines.push("- 本项目：MoonBit 原生 CLI `heic2png`（`moon build --target native` 产出的 `heic2png.exe`），命令 `heic2png -o <out.png> <input>`，默认 8-bit PNG。");
  lines.push("- 覆盖 `testdata/` 下全部 `.heic` / `.heif` / `.HEIC` 文件；`manifest.tsv` 记录码流属性，退出码与备注以本次实测为准，不参与转换。");
  lines.push("- 官方工具若一个文件含多张顶层图，会输出 `out-1.png`、`out-2.png`…；优先取与本项目主图尺寸一致的一张，否则取第一张，张数与所选序号记在“官方张数”列。");
  lines.push("- 两侧 PNG 用纯 JS 解码（支持 8/16 bit、RGB/RGBA），16 bit 样本归一到 8 bit 后，只比较 RGB 三通道：PSNR（8-bit 满量程）、MAE、单通道最大绝对差、有任一通道不同的像素占比。两侧 PNG 按各自声明的 alpha 选 RGB / RGBA；当前成功出图的 fixture 两侧都是 color type 2，alpha 差异不计入上述指标。");
  lines.push("- 失败侧记录退出码与 stderr 首行；两侧退出码语义不同（官方 1 为失败，本项目 1/2/3 分别为输入/不支持/解码失败），失败不计算像素指标。");
  lines.push("- 本表**只用于诊断**：脚本没有 `--check`，不把任何一次 PSNR 固定成基线。验收按阶段看受影响的指标组（颜色组 / 旋转组 / 几何组 / 容器组 / 回归组，分组定义在 `scripts/compare_groups.json`，口径见 `docs/对齐官方实现方案.md` §1），用 `--report` 出分组摘要：");
  lines.push("  ```bash");
  lines.push("  node scripts/compare_official.mjs --report /tmp/heic-groups.md   # 用已有 results.json，不重跑转换");
  lines.push("  node scripts/compare_official.mjs --plan                          # 只列还没对照的 fixture");
  lines.push("  ```");
  lines.push("- 缺少 `heif-convert` 或未构建 `heic2png` 时，脚本不写任何 `results.json`，打印缺什么、怎么装，退出码 2；设 `HEIC_COMPARE_SKIP=1` 则按设计跳过、退出码 0。CI 不跑像素对照，只跑不需要参考解码器的那部分自检（`scripts/ci/compare-official.sh`）。");
  lines.push("");
  lines.push("## 环境与复现");
  lines.push("");
  lines.push(`- 系统：${versions.os}`);
  lines.push(`- MoonBit：${versions.moon}；Node：${versions.node}`);
  lines.push("- 依赖安装（Debian/Ubuntu）：`apt-get install -y libheif-examples libheif-plugin-libde265`");
  lines.push("");
  lines.push("```bash");
  lines.push("moon build --target native");
  lines.push("node scripts/compare_official.mjs");
  lines.push("node scripts/compare_official.mjs --doc docs/testdata-官方工具对照.md");
  lines.push("node scripts/compare_official.mjs --report /tmp/heic-groups.md");
  lines.push("node scripts/compare_official.mjs --plan");
  lines.push("# 抽样诊断：官方强制最近邻色度上采样");
  lines.push("HEIC_COMPARE_WORK=/tmp/heic-nn node scripts/compare_official.mjs --file conformance/C001.heic --chroma nn --force --no-doc");
  lines.push("```");
  lines.push("");
  lines.push(`原始机器可读结果在 \`${RESULTS}\`（可通过 \`HEIC_COMPARE_WORK\` 改路径）。`);
  lines.push("");
  lines.push("## 汇总");
  lines.push("");
  lines.push(`共 ${results.length} 个文件：两侧都出图 ${counts["both-ok"]}，仅官方出图 ${counts["only-official"]}，仅本项目出图 ${counts["only-project"]}，两侧都失败 ${counts["both-fail"]}。`);
  lines.push(`两侧都出图且几何一致 ${pixelOk.length} 张，其中 RGB 完全相同 ${identical} 张，PSNR ≥ 45 dB ${high} 张，PSNR < 45 dB ${pixelOk.length - high} 张；几何不一致 ${dimMismatch.length} 张；官方输出多张顶层图的文件 ${multiImage.length} 个。`);
  lines.push("");
  lines.push("### 差异归因（按观察到的现象）");
  lines.push("");
  lines.push(`1. **能力边界**：${officialOnly.length} 张仅官方能出图；${bothFail.length} 张两侧都打不开（容器损坏、主图不可读、AVC/layered HEVC 无解码插件）。当前实现已覆盖多 slice / tiles / WPP、4:2:2/4:4:4 与多图层等早前的解码边界；退出码与备注以本次实测为准，manifest.tsv 中的“not implemented”字样属于修复前遗留。逐文件见下表。`);
  lines.push("2. **系统性小差异**：两侧都出图且几何一致的图里，绝大多数集中在 42–44 dB、MAE 约 1.1–1.5、单通道最大差 7–11，且 94%–99% 的像素至少有一通道不同——量级稳定，像颜色矩阵回退、色度取样位置与整数取整的实现差异，而不是随机解码错误。本项目在无 `nclx` 且码流 VUI 未明确声明颜色时回退 BT.709 limited；libheif 按其自身默认规则处理。两侧当前成功出图的 fixture 都是 color type 2。");
  lines.push("3. **不是色度插值，但 Issue 487 的颜色范围来自 SPS VUI**：抽样用 `heif-convert -C nn` 强制最近邻重跑 C001 / C013 / C042 / Issue 487，PSNR 与默认参数完全相同；所以 42 dB 量级差异不能用“最近邻 vs 双线性”解释。Issue 487 的 tile SPS 明确声明 `matrix_coefficients=6`、`video_full_range_flag=1`，官方据此按 BT.601 full-range 解码；项目原先忽略 VUI 才留下系统性亮度偏差。");
  // Historical diagnosis, kept in step with docs/对齐官方实现方案.md §2.2:
  // 180° rotation of the pre-fix project output singled out direction
  // mapping as the cause. The current run confirms C042 at 42.13 dB and
  // Issue 487 pixel-identical after also honouring its explicit VUI.
  // Also mirrored in docs/testdata-官方工具对照.md 差异归因第 4 条 — keep equal.
  lines.push("4. **修复前的两个离群值是方向映射错误，不是颜色也不是属性顺序**：`conformance/C042.heic`（`imir`）旧 PSNR 6.83 dB、`camera/Issue 487.heic`（48 tile grid + `irot` 270°）旧 PSNR 12.91 dB。把**旧项目输出**做一次 180° 旋转后再与官方比较，分别达到 **42.13 dB / 52.84 dB**——前者正好是普通组的系统性颜色差异水平，后者说明 grid 拼贴顺序本身基本正确。成因是方向映射：90° 与 270° 的实现互换，以及 `imir` 的轴语义（官方 `Box_imir::parse()` 把 `axis & 1 == 0` 映射为 vertical direction 的逐行 flip y，`heif-info` 的 “mirror: vertical” 与源码一致）。复测后 C042 为 42.13 dB，Issue 487 因 SPS VUI 的 BT.601 full-range 声明被尊重而与官方逐像素一致；证据链与修法见 `docs/对齐官方实现方案.md` §2.2。");
  lines.push("5. **主图选择（已修并复测）**：`conformance/C005.heic` 没有标记 primary，修复前官方取 1280×720 的主图，本项目取 128×72 的缩略图，几何不一致；转换入口已改用 `display_image()`，复测为 1280×720 且几何一致。");
  lines.push("6. **元数据语义**：官方默认丢弃 alpha 与 ICC/Exif，按 RGB 写出；本项目把 `auxC` alpha 合成为 RGBA，并把 ICC 原样写进 `iCCP`。字节不可能相同，alpha 也不参与上述 PSNR。");
  lines.push("");
  lines.push("## 逐文件结果");
  lines.push("");
  lines.push("> 状态列为“官方 / 本项目”：✅ 出图（附退出码），❌ 失败（附退出码）；PSNR/MAE/最大差/差异像素 仅在两侧都出图且尺寸一致时填写。");
  lines.push("");
  for (const [group, rows] of groups) {
    lines.push(`### ${group}（${rows.length} 张）`);
    lines.push("");
    lines.push("| 文件 | 清单预期 | 官方 | 本项目 | 官方张数 | 尺寸 | PSNR (dB) | MAE | 最大差 | 差异像素 | 备注 |");
    lines.push("|---|---|---|---|---:|---|---:|---:|---:|---:|---|");
    for (const r of rows) {
      const m = manifest.get(r.file) || {};
      const c = r.comparison;
      const offOk = !!r.official.output;
      const projOk = !!r.project.output;
      const status = (s, ok) => ok ? `✅ ${s.status}` : `❌ ${s.status}`;
      const dims = c.dimsMatch ? `${r.official.width}×${r.official.height}` : (c.note || "—");
      const psnr = c.dimsMatch ? fmt(c.psnr) : "—";
      const mae = c.dimsMatch ? fmt(c.mae, 2) : "—";
      const max = c.dimsMatch ? String(c.maxDiff) : "—";
      const diffPct = c.dimsMatch ? `${fmt(c.diffPixelPct, 1)}%` : "—";
      const notes = [];
      if (m.note) notes.push(m.note);
      if (c.kind === "only-official") notes.push(`项目: ${r.project.stderr.slice(0, 90)}`);
      if (c.kind === "only-project") notes.push(`官方: ${r.official.stderr.slice(0, 90)}`);
      if (c.kind === "both-fail") notes.push(`官方: ${r.official.stderr.slice(0, 70)}；项目: ${r.project.stderr.slice(0, 70)}`);
      if (c.dimsMatch && r.official.depth !== r.project.depth) notes.push(`位深 ${r.official.depth}/${r.project.depth}`);
      if (c.dimsMatch && r.official.colour !== r.project.colour) notes.push(`颜色类型 ${r.official.colour}/${r.project.colour}`);
      if (r.official.imageCount > 1) notes.push(`官方 ${r.official.imageCount} 张，取第 ${r.official.selectedIndex} 张`);
      lines.push(`| ${r.file} | ${m.exitCode ?? "—"} | ${status(r.official, offOk)} | ${status(r.project, projOk)} | ${r.official.imageCount || "—"} | ${dims} | ${psnr} | ${mae} | ${max} | ${diffPct} | ${notes.join("；")} |`);
    }
    lines.push("");
  }
  lines.push("## 需要单独看的案例");
  lines.push("");
  const specials = [
    ...officialOnly.map((r) => `- \`${r.file}\`：仅官方出图；项目：${r.project.stderr || "无输出"}`),
    ...projectOnly.map((r) => `- \`${r.file}\`：仅本项目出图；官方：${r.official.stderr || "无输出（退出码 " + r.official.status + "）"}`),
    ...bothFail.map((r) => `- \`${r.file}\`：两侧都失败；官方：${r.official.stderr || "无输出"}；项目：${r.project.stderr || "无输出"}`),
    ...dimMismatch.map((r) => `- \`${r.file}\`：几何不一致 ${r.comparison.note}`),
    ...pixelOk.filter((r) => r.comparison.psnr < 45).map((r) => `- \`${r.file}\`：PSNR ${fmt(r.comparison.psnr)} dB，最大差 ${r.comparison.maxDiff}，差异像素 ${fmt(r.comparison.diffPixelPct, 1)}%`),
  ];
  if (specials.length === 0) specials.push("- 无");
  lines.push(...specials);
  lines.push("");
  lines.push("## 结论");
  lines.push("");
  lines.push("- 对照的结论按上表逐文件读取，不用聚合数字代替单张图的差异。");
  lines.push("- 成功出图的差异应结合颜色类型、位深和 `manifest.tsv` 的码流属性解释：RGB/RGBA 与 alpha、位深归一化都会影响字节与指标，但不能替代逐像素 PSNR。逐文件“备注”列为 `manifest.tsv` 的码流属性；插件目录已补齐多 slice / tiles / WPP、4:4:4 与分层解码能力，是否仍失败以本次实测退出码为准。");
  lines.push("- 仅官方出图的条目反映本项目的解码范围限制，不是像素误差；两侧都失败的条目反映输入文件本身不可用。");
  lines.push("");
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, lines.join("\n"));
  console.log(`wrote ${outPath}`);
}

///|
/// Which external tools this run needs, and whether they are usable.
/// `heif-convert` is the reference decoder; CI does not have it (and should
/// not be asked to), so its absence is a documented skip, not a crash.
function toolsMissing() {
  const missing = [];
  if (!fs.existsSync(CLI)) {
    missing.push({ tool: `heic2png (${CLI})`, fix: "moon build --target native" });
  }
  const probe = spawnSync(OFFICIAL, ["--version"], { encoding: "utf8", timeout: 30_000 });
  if (probe.error || probe.status !== 0) {
    missing.push({
      tool: OFFICIAL,
      fix: "apt-get install -y libheif-examples libheif-plugin-libde265（Debian/Ubuntu）",
    });
  }
  return missing;
}

///|
function readResults() {
  return fs.existsSync(RESULTS) ? JSON.parse(fs.readFileSync(RESULTS, "utf8")) : [];
}

///|
function optionValue(argv, name, fallback) {
  const i = argv.indexOf(name);
  return i !== -1 && argv[i + 1] && !argv[i + 1].startsWith("--") ? argv[i + 1] : fallback;
}

///|
/// `--report`: the five groups of docs/对齐官方实现方案.md §1, rendered from
/// the `results.json` on disk. No thresholds, no pass/fail, no baseline.
function writeReport(results, outPath) {
  const text = formatReport(summarise(results, loadGroups()), {
    work: RESULTS,
    count: results.length,
  });
  if (outPath === "-") {
    process.stdout.write(text);
  } else {
    fs.mkdirSync(path.dirname(outPath), { recursive: true });
    fs.writeFileSync(outPath, text);
    console.log(`wrote ${outPath}`);
  }
}

///|
/// `--plan`: list group fixtures that are not in `results.json` yet. Costs no
/// external tool, which is exactly why CI can run it.
function printPlan(results) {
  const groups = loadGroups();
  const p = plan(results, groups, { files: listImages() });
  process.stdout.write(formatPlan(p, { work: RESULTS, groups: groups.length }));
  if (p.stale.length > 0) {
    console.error(`compare_official: ${p.stale.length} group fixture(s) missing from testdata`);
    process.exit(2);
  }
  if (p.pending.length > 0) {
    console.error(`compare_official: ${p.pending.length} fixture(s) not compared yet`);
    process.exit(1);
  }
}

///|
function main() {
  const argv = args();
  // HEIC_COMPARE_SKIP is a single, tool-independent path: "do not run the
  // pixel comparison here". CI uses it on machines with and without libheif,
  // so the message and exit status must not depend on local installations.
  const skip = !!process.env.HEIC_COMPARE_SKIP;
  const noDoc = argv.includes("--no-doc");
  const reportPath = optionValue(argv, "--report", null);

  // Both of these read the results on disk only; they must work on a machine
  // without `heif-convert` and without a native build.
  if (argv.includes("--plan")) {
    printPlan(readResults());
    return;
  }
  if (argv.includes("--doc") || reportPath) {
    if (!fs.existsSync(RESULTS)) {
      console.error(
        `compare_official: no results at ${RESULTS}; run the comparison first ` +
          `(needs ${OFFICIAL} and \`moon build --target native\`)`,
      );
      process.exit(2);
    }
    const results = readResults();
    if (argv.includes("--doc")) {
      const out = optionValue(argv, "--doc", path.join(ROOT, "docs/testdata-官方工具对照.md"));
      writeDoc(results, path.resolve(ROOT, out));
    }
    if (reportPath) writeReport(results, path.resolve(reportPath));
    return;
  }

  // Nothing below this line can run honestly without the reference tool and
  // the CLI. Stop before touching WORK: a half-filled results.json reads as
  // "compared, and this is what we saw". The skip path is checked first and
  // is identical whether or not the tools happen to be installed.
  const missing = toolsMissing();
  if (skip || missing.length > 0) {
    const lines = ["compare_official: 跳过像素对照。"];
    if (!skip) {
      lines.push("缺少依赖：", ...missing.map((m) => `  - ${m.tool}：${m.fix}`));
    }
    let existing = 0;
    try {
      existing = readResults().length;
    } catch {}
    if (existing > 0) {
      lines.push(`已有的 ${RESULTS} 未改动（${existing} 条），可继续用 --report / --doc 读取。`);
    } else {
      lines.push(`没有可用的 ${RESULTS}，本次未生成任何结果文件。`);
    }
    lines.push("HEIC_COMPARE_SKIP=1：按设计跳过，退出码 0。");
    const text = lines.join("\n");
    if (skip) {
      console.log(text);
      return;
    }
    console.error(text);
    process.exit(2);
  }

  fs.mkdirSync(WORK, { recursive: true });
  const results = readResults();
  const known = new Set(results.map((r) => r.file));
  let files = listImages();
  if (argv.includes("--file")) files = [argv[argv.indexOf("--file") + 1]];
  const force = argv.includes("--force");
  const limit = argv.includes("--limit") ? Number(argv[argv.indexOf("--limit") + 1]) : files.length;
  const extraOfficialArgs = argv.includes("--chroma") ? ["-C", argv[argv.indexOf("--chroma") + 1]] : [];
  let done = 0;
  for (const rel of files) {
    if (done >= limit) break;
    if (!force && known.has(rel)) continue;
    const r = compareOne(rel, force, extraOfficialArgs);
    const old = results.findIndex((x) => x.file === rel);
    if (old >= 0) results[old] = r;
    else results.push(r);
    results.sort((a, b) => a.file.localeCompare(b.file));
    fs.writeFileSync(RESULTS, JSON.stringify(results, null, 2));
    done++;
    console.log(`  ${r.comparison.kind}${r.comparison.dimsMatch ? ` psnr=${fmt(r.comparison.psnr)}` : ""}`);
  }
  if (!noDoc) {
    writeDoc(results, path.join(ROOT, "docs/testdata-官方工具对照.md"));
  }
  if (!noDoc || reportPath) writeReport(results, reportPath ? path.resolve(reportPath) : "-");
  console.log(`total ${results.length}/${files.length} written to ${RESULTS}`);
}

main();

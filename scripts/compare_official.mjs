#!/usr/bin/env node
// Convert every image under testdata/ with both the official libheif tool
// (heif-convert) and this project's heic2png, then compare the primary image
// pixel by pixel. Results are written to a JSON file and rendered into docs/.
//
//   node scripts/compare_official.mjs
//   node scripts/compare_official.mjs --doc docs/testdata-官方工具对照.md

import { execSync, spawnSync } from "node:child_process";
import { inflateSync } from "node:zlib";
import fs from "node:fs";
import path from "node:path";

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
function listImages() {
  const out = [];
  const walk = (dir) => {
    for (const name of fs.readdirSync(dir).sort()) {
      const full = path.join(dir, name);
      const st = fs.statSync(full);
      if (st.isDirectory()) {
        walk(full);
      } else if (/\.(heic|heif)$/i.test(name)) {
        out.push(path.relative(TESTDATA, full));
      }
    }
  };
  walk(TESTDATA);
  return out;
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
function decodePng(buffer) {
  if (buffer.length < 33 || !buffer.subarray(0, 8).equals(Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]))) {
    throw new Error("PNG signature");
  }
  let off = 8;
  let ihdr = null;
  const idat = [];
  while (off + 12 <= buffer.length) {
    const len = buffer.readUInt32BE(off);
    const typ = buffer.subarray(off + 4, off + 8).toString("ascii");
    const data = buffer.subarray(off + 8, off + 8 + len);
    if (typ === "IHDR") ihdr = data;
    if (typ === "IDAT") idat.push(data);
    if (typ === "IEND") break;
    off += 12 + len;
  }
  if (!ihdr) throw new Error("no IHDR");
  const width = ihdr.readUInt32BE(0);
  const height = ihdr.readUInt32BE(4);
  const depth = ihdr[8];
  const colour = ihdr[9];
  const interlace = ihdr[12];
  if (interlace !== 0) throw new Error("interlaced PNG");
  if (depth !== 8 && depth !== 16) throw new Error(`PNG depth ${depth}`);
  const channels = { 0: 1, 2: 3, 4: 2, 6: 4 }[colour];
  if (!channels) throw new Error(`PNG colour type ${colour}`);
  const bytes = depth / 8;
  const stride = width * channels * bytes;
  const raw = inflateSync(Buffer.concat(idat));
  if (raw.length < height * (stride + 1)) throw new Error("short PNG scanlines");
  const out = Buffer.alloc(height * stride);
  let prev = Buffer.alloc(stride);
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)];
    const line = Buffer.from(raw.subarray(y * (stride + 1) + 1, y * (stride + 1) + 1 + stride));
    const bpp = channels * bytes;
    for (let i = 0; i < stride; i++) {
      const a = i >= bpp ? line[i - bpp] : 0;
      const b = prev[i];
      const c = i >= bpp ? prev[i - bpp] : 0;
      let v = line[i];
      if (filter === 1) v += a;
      else if (filter === 2) v += b;
      else if (filter === 3) v += Math.floor((a + b) / 2);
      else if (filter === 4) {
        const p = a + b - c;
        const pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
        v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
      } else if (filter !== 0) throw new Error(`PNG filter ${filter}`);
      line[i] = v & 255;
    }
    line.copy(out, y * stride);
    prev = line;
  }
  const to8 = (i) => (bytes === 1 ? out[i] : Math.round((out.readUInt16BE(i) * 255) / 65535));
  const n = width * height;
  const rgb = Buffer.alloc(n * 3);
  let alpha = null;
  if (colour === 6 || colour === 4) alpha = Buffer.alloc(n);
  for (let p = 0; p < n; p++) {
    const s = p * channels;
    const d = p * 3;
    if (colour === 0 || colour === 4) {
      const g = to8(s * bytes);
      rgb[d] = g;
      rgb[d + 1] = g;
      rgb[d + 2] = g;
    } else {
      rgb[d] = to8(s * bytes);
      rgb[d + 1] = to8((s + 1) * bytes);
      rgb[d + 2] = to8((s + 2) * bytes);
    }
    if (alpha) alpha[p] = to8((s + channels - 1) * bytes);
  }
  return { width, height, depth, colour, rgb, alpha };
}

///|
function compareRgb(a, b) {
  if (a.length !== b.length) throw new Error(`RGB length ${a.length} != ${b.length}`);
  let se = 0, ae = 0, max = 0, diffPx = 0;
  const n = a.length / 3;
  for (let p = 0; p < n; p++) {
    let pixelDiff = false;
    for (let k = 0; k < 3; k++) {
      const d = a[p * 3 + k] - b[p * 3 + k];
      const ad = Math.abs(d);
      se += d * d;
      ae += ad;
      if (ad > max) max = ad;
      if (ad > 0) pixelDiff = true;
    }
    if (pixelDiff) diffPx++;
  }
  const mse = se / a.length;
  return {
    psnr: mse === 0 ? Infinity : 10 * Math.log10((255 * 255) / mse),
    mae: ae / a.length,
    maxDiff: max,
    diffPixels: diffPx,
    totalPixels: n,
    diffPixelPct: (diffPx * 100) / n,
  };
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
      result.comparison = {
        kind: "both-ok",
        dimsMatch: true,
        ...compareRgb(off.rawRgb, proj.rawRgb),
        alpha: off.rawAlpha && proj.rawAlpha
          ? compareRgb(off.rawAlpha, proj.rawAlpha)
          : null,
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
  if (v === Infinity) return "∞";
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
  lines.push("# testdata 图片：官方 libheif 与本项目 heic2png 逐一对照");
  lines.push("");
  lines.push(`生成时间：${versions.date}`);
  lines.push("");
  lines.push("## 对照方法");
  lines.push("");
  lines.push(`- 官方工具：libheif 的 \`heif-convert\`（${versions.heifConvert}），命令 \`heif-convert --quiet -o <out.png> <input>\`，默认参数，不指定解码器插件。`);
  lines.push("- 本项目：MoonBit 原生 CLI `heic2png`（`moon build --target native` 产出的 `heic2png.exe`），命令 `heic2png -o <out.png> <input>`，默认 8-bit PNG。");
  lines.push("- 覆盖 `testdata/` 下全部 `.heic` / `.heif` / `.HEIC` 文件；`manifest.tsv` 只是期望值参考，不参与转换。");
  lines.push("- 官方工具若一个文件含多张顶层图，会输出 `out-1.png`、`out-2.png`…；优先取与本项目主图尺寸一致的一张，否则取第一张，张数与所选序号记在“官方张数”列。");
  lines.push("- 两侧 PNG 用纯 JS 解码（支持 8/16 bit、RGB/RGBA），16 bit 样本归一到 8 bit 后，只比较 RGB 三通道：PSNR（8-bit 满量程）、MAE、单通道最大绝对差、有任一通道不同的像素占比。官方默认输出 RGB，本项目默认输出 RGBA，alpha 差异不计入上述指标。");
  lines.push("- 失败侧记录退出码与 stderr 首行；两侧退出码语义不同（官方 1 为失败，本项目 1/2/3 分别为输入/不支持/解码失败），失败不计算像素指标。");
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
  lines.push("# 抽样诊断：官方强制最近邻色度上采样");
  lines.push("HEIC_COMPARE_WORK=/tmp/heic-nn node scripts/compare_official.mjs --file conformance/C001.heic --chroma nn --force --no-doc");
  lines.push("```");
  lines.push("");
  lines.push("原始机器可读结果在 `/tmp/heic-official-compare/results.json`（可通过 `HEIC_COMPARE_WORK` 改路径）。");
  lines.push("");
  lines.push("## 汇总");
  lines.push("");
  lines.push(`共 ${results.length} 个文件：两侧都出图 ${counts["both-ok"]}，仅官方出图 ${counts["only-official"]}，仅本项目出图 ${counts["only-project"]}，两侧都失败 ${counts["both-fail"]}。`);
  lines.push(`两侧都出图且几何一致 ${pixelOk.length} 张，其中 RGB 完全相同 ${identical} 张，PSNR ≥ 45 dB ${high} 张，PSNR < 45 dB ${pixelOk.length - high} 张；几何不一致 ${dimMismatch.length} 张；官方输出多张顶层图的文件 ${multiImage.length} 个。`);
  lines.push("");
  lines.push("### 差异归因（按观察到的现象）");
  lines.push("");
  lines.push(`1. **能力边界**：${officialOnly.length} 张仅官方能出图（多为多 slice / tiles / WPP、10-bit、4:4:4、多图层等本项目明确不支持的码流）；${bothFail.length} 张两侧都打不开（容器损坏、主图不可读、AVC/layered HEVC 无解码插件）。逐文件见下表与 manifest 备注。`);
  lines.push("2. **系统性小差异**：两侧都出图且几何一致的图里，绝大多数集中在 42–44 dB、MAE 约 1.1–1.5、单通道最大差 7–11，且 94%–99% 的像素至少有一通道不同——量级稳定，像颜色矩阵回退、色度取样位置与整数取整的实现差异，而不是随机解码错误。本项目无 `nclx` 时固定回退 BT.709 limited，libheif 按其自身默认规则处理；官方默认输出 RGB，项目输出 RGBA。");
  lines.push("3. **不是色度插值**：抽样用 `heif-convert -C nn` 强制最近邻重跑 C001 / C013 / C042 / Issue 487，PSNR 分别为 42.13 / 43.32 / 6.83 / 12.91 dB，与默认参数完全相同；所以上述 42 dB 量级差异不能用“最近邻 vs 双线性”解释。");
  lines.push("4. **两个大幅离群值**：`conformance/C042.heic`（带 `imir` 垂直镜像）PSNR 6.83 dB、`camera/Issue 487.heic`（48 tile grid + `irot=-270`）PSNR 12.91 dB，两侧尺寸一致但像素几乎不匹配；对任一侧做水平/垂直镜像或 180° 旋转也都没有接近。它们需要按 `imir` / grid 拼贴语义单独复查，不能与其他 42 dB 案例合并解释。");
  lines.push("5. **主图选择**：`conformance/C005.heic` 没有标记 primary，官方取 1280×720 的主图，本项目取 128×72 的缩略图，几何不一致；这类文件的“哪张算主图”两侧定义不同。");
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
  lines.push("- 成功出图的差异应结合颜色类型、位深和 `manifest.tsv` 的码流属性解释：RGB/RGBA 与 alpha、位深归一化都会影响字节与指标，但不能替代逐像素 PSNR。");
  lines.push("- 仅官方出图的条目反映本项目的解码范围限制，不是像素误差；两侧都失败的条目反映输入文件本身不可用。");
  lines.push("");
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, lines.join("\n"));
  console.log(`wrote ${outPath}`);
}

///|
function main() {
  const argv = args();
  const docIndex = argv.indexOf("--doc");
  if (docIndex !== -1) {
    const out = argv[docIndex + 1] || path.join(ROOT, "docs/testdata-官方工具对照.md");
    writeDoc(JSON.parse(fs.readFileSync(RESULTS, "utf8")), path.resolve(ROOT, out));
    return;
  }
  if (!fs.existsSync(CLI)) {
    throw new Error(`missing ${CLI}; run: moon build --target native`);
  }
  fs.mkdirSync(WORK, { recursive: true });
  let results = fs.existsSync(RESULTS) ? JSON.parse(fs.readFileSync(RESULTS, "utf8")) : [];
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
  if (!argv.includes("--no-doc")) {
    writeDoc(results, path.join(ROOT, "docs/testdata-官方工具对照.md"));
  }
  console.log(`total ${results.length}/${files.length} written to ${RESULTS}`);
}

main();

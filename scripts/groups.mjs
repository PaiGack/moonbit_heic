// Fixture groups for the official-vs-project comparison, plus the pure
// functions that turn a `results.json` into a per-group summary.
//
// The groups are the five "affected metric groups" of
// docs/对齐官方实现方案.md §1. They say *which fixtures to look at*; they
// carry no PSNR numbers, so nothing here can be used to freeze a baseline —
// `--report` only prints, `--plan` only lists what has not been compared yet.
//
// Everything in this file is side-effect free and exported, so
// scripts/compare_official.test.mjs can exercise it on fixture data
// without `heif-convert` and without the MoonBit build.

import fs from "node:fs";
import path from "node:path";

export const ROOT = path.resolve(import.meta.dirname, "..");
export const TESTDATA = path.join(ROOT, "testdata");
export const GROUPS_FILE = path.join(import.meta.dirname, "compare_groups.json");

/// Read the group table. A missing or malformed entry is a hard error: a
/// silently empty group would look like "nothing left to do".
export function loadGroups(file = GROUPS_FILE) {
  const parsed = JSON.parse(fs.readFileSync(file, "utf8"));
  if (!Array.isArray(parsed.groups) || parsed.groups.length === 0) {
    throw new Error(`${file}: no groups`);
  }
  const seen = new Set();
  for (const g of parsed.groups) {
    if (!g.id || !Array.isArray(g.files) || g.files.length === 0) {
      throw new Error(`${file}: group ${JSON.stringify(g.id)} has no files`);
    }
    for (const f of g.files) {
      const key = `${g.id}/${f}`;
      if (seen.has(key)) throw new Error(`${file}: duplicate ${key}`);
      seen.add(key);
    }
  }
  return parsed.groups;
}

/// Every `*.heic` / `*.heif` under testdata/, relative and sorted — the same
/// walk compare_official.mjs does, kept here so it can be tested without it.
export function listTestdata(dir = TESTDATA) {
  const out = [];
  const walk = (d) => {
    for (const name of fs.readdirSync(d).sort()) {
      const full = path.join(d, name);
      if (fs.statSync(full).isDirectory()) walk(full);
      else if (/\.(heic|heif)$/i.test(name)) out.push(path.relative(dir, full));
    }
  };
  walk(dir);
  return out.sort();
}

/// One row per configured fixture, with the comparison columns `--report`
/// prints. A fixture that has not been compared yet is reported as `missing`
/// rather than dropped, so a partial run cannot masquerade as a clean one.
export function summarise(results, groups) {
  const byFile = new Map(results.map((r) => [r.file, r]));
  return groups.map((g) => ({
    id: g.id,
    name: g.name,
    stage: g.stage || "",
    expect: g.expect || "",
    rows: g.files.map((file) => {
      const r = byFile.get(file);
      if (!r) return { file, status: "missing" };
      const c = r.comparison || {};
      const off = r.official || {};
      const proj = r.project || {};
      const bothOut = !!off.output && !!proj.output;
      let status;
      if (c.kind === "both-ok" && c.dimsMatch) status = "pixels";
      else if (c.kind === "both-ok") status = "geometry";
      else if (c.kind) status = c.kind;
      else status = "unknown";
      return {
        file,
        status,
        bothOut,
        psnr: c.dimsMatch ? c.psnr : null,
        mae: c.dimsMatch ? c.mae : null,
        maxDiff: c.dimsMatch ? c.maxDiff : null,
        diffPixelPct: c.dimsMatch ? c.diffPixelPct : null,
        width: bothOut ? off.width : null,
        height: bothOut ? off.height : null,
        projectWidth: proj.width ?? null,
        projectHeight: proj.height ?? null,
        // `Crop`/`Orientation` can change the output size, so the project side
        // is not derivable from the official side; a geometry row has to carry
        // both or say nothing.
        officialColour: off.colour ?? null,
        projectColour: proj.colour ?? null,
        note: c.note || "",
      };
    }),
  }));
}

/// The five group blocks of §1 as plain text. Deliberately no verdict, no
/// pass/fail, no thresholds: a wrong number must not be able to turn this
/// into a baseline.
export function formatReport(summary, meta = {}) {
  const lines = [];
  lines.push("# 分组对照摘要（仅诊断，不设失败阈值）");
  lines.push("");
  if (meta.work) lines.push(`- results.json：\`${meta.work}\``);
  lines.push(`- 结果条数：${meta.count ?? 0}`);
  lines.push("- 分组口径见 docs/对齐官方实现方案.md §1「验收原则」；本摘要不记录基线，不判定通过/失败。");
  const compared = summary.reduce((n, g) => n + g.rows.filter((r) => r.status !== "missing").length, 0);
  const total = summary.reduce((n, g) => n + g.rows.length, 0);
  lines.push(`- 已对照 ${compared}/${total} 个分组 fixture。`);
  lines.push("");
  for (const g of summary) {
    const fixtures = g.rows.length;
    const missing = g.rows.filter((r) => r.status === "missing").length;
    const pixels = g.rows.filter((r) => r.status === "pixels");
    let head = `## ${g.name}（${g.id}）${g.stage ? ` · ${g.stage}` : ""}`;
    lines.push(head);
    lines.push("");
    if (g.expect) lines.push(`- 期望：${g.expect}`);
    lines.push(`- fixture：${fixtures} 个，已对照 ${fixtures - missing} 个，未对照 ${missing} 个`);
    lines.push("");
    lines.push("| 文件 | 状态 | PSNR (dB) | MAE | 最大差 | 差异像素 | 尺寸（官方/本项目） | color type（官方/本项目） |");
    lines.push("|---|---|---:|---:|---:|---:|---|---|");
    for (const r of g.rows) {
      const num = (v, d = 2) => (v === null || v === undefined ? "—" : v === Infinity || v === "∞" ? "∞" : Number(v).toFixed(d));
      const dim = (w, h) => (typeof w === "number" && typeof h === "number" ? `${w}×${h}` : "—");
      const dims = r.width === null
        ? r.status === "geometry" ? (r.note || "不一致") : "—"
        : `${dim(r.width, r.height)} / ${dim(r.projectWidth, r.projectHeight)}`;
      const ct = r.officialColour === null || r.projectColour === null
        ? "—"
        : `${r.officialColour} / ${r.projectColour}`;
      lines.push(
        `| ${r.file} | ${r.status} | ${num(r.psnr)} | ${num(r.mae)} | ${r.maxDiff ?? "—"} | ${r.diffPixelPct === null || r.diffPixelPct === undefined ? "—" : `${num(r.diffPixelPct, 1)}%`} | ${dims} | ${ct} |`,
      );
    }
    if (pixels.length > 0) {
      const score = (v) => v === "∞" ? Infinity : v;
      const best = Math.max(...pixels.map((r) => score(r.psnr)));
      const worst = Math.min(...pixels.map((r) => score(r.psnr)));
      lines.push("");
      lines.push(`- 可逐像素比较 ${pixels.length} 张，本次 PSNR 区间 ${worst === Infinity ? "∞" : worst.toFixed(2)} … ${best === Infinity ? "∞" : best.toFixed(2)} dB（只是读数，不是基线）。`);
    }
    lines.push("");
  }
  lines.push("## 用法");
  lines.push("");
  lines.push("```bash");
  lines.push("moon build --target native");
  lines.push("node scripts/compare_official.mjs                 # 逐文件跑完后自动打印分组摘要");
  lines.push("node scripts/compare_official.mjs --report x.md   # 用已有 results.json 重新出摘要");
  lines.push("node scripts/compare_official.mjs --plan          # 只列还没对照的 fixture，不跑工具");
  lines.push("```");
  lines.push("");
  return lines.join("\n");
}

/// Fixtures in the group table that the last `results.json` does not cover
/// yet, plus group entries that no longer exist under testdata/. `--plan`
/// exists so CI can exercise the script's argument handling and output path
/// on a machine with neither `heif-convert` nor a native build.
export function plan(results, groups, { files = null } = {}) {
  const known = new Set(results.map((r) => r.file));
  const available = files ? new Set(files) : null;
  const pending = [];
  const stale = [];
  for (const g of groups) {
    for (const file of g.files) {
      if (!known.has(file)) pending.push({ group: g.id, file });
      if (available && !available.has(file)) stale.push({ group: g.id, file });
    }
  }
  return { pending, stale };
}

/// Render `plan()` as text. Exit code choice is the caller's: a stale group
/// entry is a configuration bug, a pending fixture is just "not run yet".
export function formatPlan(p, meta = {}) {
  const lines = [];
  lines.push("# 分组对照计划（不运行任何外部工具）");
  lines.push("");
  if (meta.work) lines.push(`- results.json：\`${meta.work}\``);
  lines.push(`- 分组数：${meta.groups ?? 0}`);
  lines.push("");
  if (p.stale.length > 0) {
    lines.push("## 分组里引用了 testdata 中不存在的文件");
    lines.push("");
    for (const s of p.stale) lines.push(`- ${s.group}：\`${s.file}\` 不存在`);
    lines.push("");
  }
  if (p.pending.length > 0) {
    lines.push("## 还没对照的 fixture");
    lines.push("");
    for (const s of p.pending) lines.push(`- ${s.group}：\`${s.file}\``);
    lines.push("");
    lines.push("跑 `node scripts/compare_official.mjs` 补齐（需要 `heif-convert` 与 `moon build --target native`）。");
  } else {
    lines.push("## 分组里的 fixture 都已对照");
  }
  lines.push("");
  return lines.join("\n");
}

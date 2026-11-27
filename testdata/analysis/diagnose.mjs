#!/usr/bin/env node
// Pixel-level diagnostics for the official-vs-project HEIC comparison.
// Takes pairs of PNGs produced by scripts/compare_official.mjs and reports
// whether the project image matches the official one under a flip / 180°
// transform, plus a few sample pixels. This is how the C042 and Issue 487
// 180°-rotation root cause was found.

import fs from "node:fs";
import path from "node:path";
import { decodePng, compareRgb } from "./png.mjs";

function args() {
  return process.argv.slice(2);
}

function option(name, fallback) {
  const a = args();
  const i = a.indexOf(name);
  return i >= 0 ? a[i + 1] : fallback;
}

function pairs() {
  const a = args();
  const out = [];
  for (let i = 0; i < a.length - 1; i++) {
    if (a[i] === "--pair") out.push([a[i + 1], a[i + 2]]);
  }
  return out;
}

function transformRgb(rgb, w, h, kind) {
  if (kind === "identity") return rgb;
  const out = Buffer.alloc(rgb.length);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      let sx = x, sy = y;
      if (kind === "flip-x") sx = w - 1 - x;
      else if (kind === "flip-y") sy = h - 1 - y;
      else if (kind === "rotate-180") { sx = w - 1 - x; sy = h - 1 - y; }
      rgb.copy(out, (y * w + x) * 3, (sy * w + sx) * 3, (sy * w + sx) * 3 + 3);
    }
  }
  return out;
}

function main() {
  const work = option("--work", "/tmp/heic-official-compare");
  const pngDir = path.join(work, "png");
  const list = pairs();
  if (list.length === 0) {
    console.error("usage: diagnose.mjs --work <dir> --pair <official.png> <project.png> [--pair ...]");
    process.exit(2);
  }
  for (const [a, b] of list) {
    const off = decodePng(fs.readFileSync(path.join(pngDir, a)));
    const proj = decodePng(fs.readFileSync(path.join(pngDir, b)));
    console.log(`${a} vs ${b}: ${off.width}x${off.height} / ${proj.width}x${proj.height}`);
    if (off.width !== proj.width || off.height !== proj.height) {
      console.log("  geometry mismatch; skipping pixel comparison");
      continue;
    }
    for (const kind of ["identity", "flip-x", "flip-y", "rotate-180"]) {
      const q = transformRgb(proj.rgb, proj.width, proj.height, kind);
      const c = compareRgb(off.rgb, q);
      console.log(`  ${kind.padEnd(11)} psnr=${c.psnr.toFixed(2)} mae=${c.mae.toFixed(2)} max=${c.maxDiff}`);
    }
    const samples = [];
    const step = Math.max(1, Math.floor(off.height / 5));
    for (let y = 0; y < off.height && samples.length < 5; y += step) {
      const x = Math.floor(off.width / 2);
      const i = y * off.width + x;
      samples.push(`(${x},${y}) ${[...off.rgb.subarray(i * 3, i * 3 + 3)]} -> ${[...proj.rgb.subarray(i * 3, i * 3 + 3)]}`);
    }
    console.log("  samples: " + samples.join("; "));
  }
}

main();

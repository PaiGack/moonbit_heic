#!/usr/bin/env node
// Colour-fallback guard: decode a `colr`-less HEIC with the CLI and compare it
// against an INDEPENDENT BT.709 limited-range YUV->RGB reference.
//
//   node scripts/ci/psnr.mjs [--psnr 45] [--mae 1.0] <case> [<case>...]
//
// Why this exists: the no-`nclx` fallback is a decoder policy, and getting it
// wrong is invisible to the rest of CI — the decoder is still sample-exact, the
// PNG is still valid, only the picture is read with the wrong matrix and range.
// Issue #32 shipped exactly that (42 dB -> 26 dB) with every other check green,
// because nothing in CI compared output against the reference decoder's colour
// handling. `--no-colr` builds the item without a `colr` box, so the fallback
// path is what gets measured.
import { execFileSync, spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { yuv420pToRgba, decodePng, psnr, mae } from "../e2e/reference.mjs";

const root = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const argv = process.argv.slice(2);
const num = (flag, dflt) => {
  const f = argv.find((a) => a.startsWith(flag + "="));
  return f ? Number(f.split("=")[1]) : dflt;
};
const minPsnr = num("--psnr", 45);
const maxMae = num("--mae", 1);
const cases = argv.filter((a) => !a.startsWith("--"));
if (!cases.length) throw new Error("usage: node scripts/ci/psnr.mjs <case>...");

const dir = mkdtempSync(join(tmpdir(), "heic-psnr-"));
const fail = [];
try {
  for (const name of cases) {
    const heic = join(dir, `${name}.heic`);
    const yuv = join(dir, `${name}.yuv`);
    const png = join(dir, `${name}.png`);
    execFileSync(
      "node",
      ["scripts/e2e/build_case.mjs", name, heic, yuv, "--no-colr"],
      { cwd: root, stdio: "pipe" },
    );
    // Reference first: it is the independent implementation, and it fixes the
    // geometry the CLI output has to match.
    const golden = JSON.parse(readFileSync(join(root, "scripts/frame_golden.json"), "utf8"));
    const c = golden.cases.find((x) => x.name === name);
    if (!c) throw new Error(`missing golden case ${name}`);
    const ref = yuv420pToRgba(readFileSync(yuv), c.width, c.height, { limited: true });
    const r = spawnSync(
      "moon",
      ["run", "--target", "native", "cmd/heic2png", "--", heic, png],
      { cwd: root, encoding: "utf8" },
    );
    if (r.status !== 0) {
      fail.push(`${name}: CLI exited ${r.status}: ${(r.stderr || "").trim().slice(0, 200)}`);
      continue;
    }
    const dec = decodePng(readFileSync(png));
    if (dec.width !== c.width || dec.height !== c.height) {
      fail.push(`${name}: geometry ${dec.width}x${dec.height} != ${c.width}x${c.height}`);
      continue;
    }
    const p = psnr(dec.rgba, ref);
    const m = mae(dec.rgba, ref);
    const shown = p === Infinity ? "inf" : p.toFixed(2);
    console.log(`${name}: ${c.width}x${c.height} no-colr PSNR ${shown} dB, MAE ${m.toFixed(3)}`);
    if (p < minPsnr) fail.push(`${name}: PSNR ${shown} dB < ${minPsnr} dB`);
    if (m > maxMae) fail.push(`${name}: MAE ${m.toFixed(3)} > ${maxMae}`);
  }
} finally {
  rmSync(dir, { recursive: true, force: true });
}
if (fail.length) {
  for (const f of fail) console.error(`FAIL ${f}`);
  console.error(
    "The colour fallback changed. Check ColorDescription::default() against the reference decoder before touching this bar.",
  );
  process.exit(1);
}

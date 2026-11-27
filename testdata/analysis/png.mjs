// PNG decoding and pixel comparison shared by scripts/compare_official.mjs and
// the one-off diagnostics in testdata/analysis/. This module has no side effects
// and is safe to import from anywhere in the repo.

import { inflateSync } from "node:zlib";

/// Decode a PNG into normalized 8-bit RGB (+ alpha when present).
/// Shared by scripts/compare_official.mjs and testdata/analysis/diagnose.mjs.
export function decodePng(buffer) {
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

/// Compare two normalized RGB buffers: PSNR (8-bit), MAE, max channel diff.
export function compareRgb(a, b) {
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

// Self-test for the official-vs-project comparison harness. Run with:
//   node --test scripts/compare_official.test.mjs
//
// It never shells out to `heif-convert` and never needs a native build — the
// whole point is that the parts CI can check (group table, report, plan, the
// "no reference tool here" exit path) run on a machine that has neither.

import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, existsSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import test from 'node:test';

import {
  loadGroups,
  listTestdata,
  summarise,
  formatReport,
  plan,
  formatPlan,
  TESTDATA,
} from './groups.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const script = join(here, 'compare_official.mjs');

/// A PATH that cannot resolve the reference decoder, for tests that must not
/// depend on whether `heif-convert` happens to be installed on this machine.
const noOfficialToolEnv = () => ({ PATH: mkdtempSync(join(tmpdir(), 'empty-path-')) });

/// A fake `results.json` shaped like the one compare_official.mjs writes.
function fakeResults() {
  return [
    {
      file: 'conformance/C001.heic',
      official: { output: 'a.png', imageCount: 1, width: 1280, height: 720, colour: 2 },
      project: { output: 'b.png', width: 1280, height: 720, colour: 6 },
      comparison: { kind: 'both-ok', dimsMatch: true, psnr: 42.13, mae: 1.49, maxDiff: 8, diffPixelPct: 99.2 },
    },
    {
      file: 'conformance/C042.heic',
      official: { output: 'a.png', imageCount: 1, width: 1280, height: 720, colour: 2 },
      project: { output: 'b.png', width: 1280, height: 720, colour: 6 },
      comparison: { kind: 'both-ok', dimsMatch: true, psnr: 6.83, mae: 100.08, maxDiff: 255, diffPixelPct: 100 },
    },
    {
      file: 'conformance/C005.heic',
      official: { output: 'a.png', imageCount: 1, width: 1280, height: 720, colour: 2 },
      project: { output: 'b.png', width: 128, height: 72, colour: 2 },
      comparison: { kind: 'both-ok', dimsMatch: false, note: 'geometry 1280x720 vs 128x72' },
    },
  ];
}

function run(args, env = {}) {
  const work = mkdtempSync(join(tmpdir(), 'compare-'));
  const res = spawnSync(process.execPath, [script, ...args], {
    encoding: 'utf8',
    env: { ...process.env, HEIC_COMPARE_WORK: work, ...env },
  });
  return { code: res.status, out: res.stdout, err: res.stderr, work };
}

test('every group fixture exists under testdata', () => {
  const files = new Set(listTestdata(TESTDATA));
  for (const g of loadGroups()) {
    for (const f of g.files) {
      assert.ok(files.has(f), `${g.id}: ${f} is not under testdata/`);
    }
  }
});

test('归因第 4 条 in the doc and in the generator are the same sentence', () => {
  // docs/testdata-官方工具对照.md is half generated and half hand-written:
  // 差异归因 is emitted by writeDoc(), so a fix to the text has to land in
  // both places or the next `--doc` run silently resurrects the old claim.
  const doc = readFileSync(join(here, '..', 'docs', 'testdata-官方工具对照.md'), 'utf8');
  const line = doc.split('\n').find((l) => l.startsWith('4. **'));
  assert.ok(line, '归因第 4 条 not found in the doc');
  const generator = readFileSync(script, 'utf8');
  const emitted = generator.match(/lines\.push\("(4\. \*\*.*?)"\);/s);
  assert.ok(emitted, '归因第 4 条 not found in compare_official.mjs');
  assert.equal(line, emitted[1]);
  // And the retracted claim must be gone for good.
  assert.doesNotMatch(line, /也都没有接近/);
  assert.match(line, /42\.13 dB \/ 52\.84 dB/);
  assert.match(line, /§2\.2/);
});

test('the five groups of §1 are configured, and nothing twice', () => {
  const groups = loadGroups();
  assert.deepEqual(
    groups.map((g) => g.id),
    ['colour', 'orientation', 'geometry', 'container', 'regression'],
  );
  const keys = groups.flatMap((g) => g.files.map((f) => `${g.id}/${f}`));
  assert.equal(new Set(keys).size, keys.length);
  const ids = groups.map((g) => g.id);
  assert.equal(new Set(ids).size, ids.length);
});

test('the group table carries no baseline numbers', () => {
  // A PSNR / MAE / threshold in the config would turn a diagnosis into a
  // gate. Numbers are only ever printed, never stored.
  const text = readFileSync(join(here, 'compare_groups.json'), 'utf8');
  const parsed = JSON.parse(text);
  for (const g of parsed.groups) {
    assert.deepEqual(Object.keys(g).sort(), ['expect', 'files', 'id', 'name', 'stage']);
    for (const f of g.files) assert.equal(typeof f, 'string');
  }
});

test('summarise keeps the group shape and reports an unrun fixture as missing', () => {
  const groups = loadGroups();
  const results = fakeResults();
  const summary = summarise(results, groups);
  assert.equal(summary.length, groups.length);
  const colour = summary.find((g) => g.id === 'colour');
  assert.equal(colour.rows.length, groups[0].files.length);
  const c001 = colour.rows.find((r) => r.file === 'conformance/C001.heic');
  assert.equal(c001.status, 'pixels');
  assert.equal(c001.psnr, 42.13);
  assert.equal(c001.officialColour, 2);
  assert.equal(c001.projectColour, 6);
  // C002 was not compared: it must be visible, not silently dropped.
  const c002 = colour.rows.find((r) => r.file === 'conformance/C002.heic');
  assert.equal(c002.status, 'missing');
  const geometry = summary.find((g) => g.id === 'geometry');
  assert.equal(geometry.rows[0].status, 'geometry');
  assert.equal(geometry.rows[0].psnr, null);
});

test('the report prints all five groups and does not declare a verdict', () => {
  const groups = loadGroups();
  const text = formatReport(summarise(fakeResults(), groups), { count: 3 });
  for (const g of groups) assert.match(text, new RegExp(`${g.name}（${g.id}）`));
  assert.match(text, /conformance\/C001\.heic \| pixels \| 42\.13/);
  assert.match(text, /conformance\/C042\.heic \| pixels \| 6\.83/);
  assert.match(text, /2 \/ 6/);
  assert.doesNotMatch(text, /\b(FAIL|PASS|基线已锁|通过|失败)\b/);
  assert.match(text, /不设失败阈值/);
});

test('plan lists exactly the fixtures the results do not cover', () => {
  const groups = loadGroups();
  const files = listTestdata(TESTDATA);
  const p = plan(fakeResults(), groups, { files });
  const covered = new Set(fakeResults().map((r) => r.file));
  const expected = groups.flatMap((g) => g.files.filter((f) => !covered.has(f)));
  assert.deepEqual(p.pending.map((x) => x.file).sort(), expected.sort());
  assert.deepEqual(p.stale, []);
});

test('plan flags a group entry that names a file testdata does not have', () => {
  const groups = [{ id: 'g', name: 'G', files: ['conformance/NOPE.heic'] }];
  const p = plan([], groups, { files: listTestdata(TESTDATA) });
  assert.deepEqual(p.stale.map((x) => x.file), ['conformance/NOPE.heic']);
  const text = formatPlan(p, { groups: 1 });
  assert.match(text, /不存在/);
});

test('without heif-convert the script skips with a clear exit code and writes nothing', () => {
  const { code, err, work } = run([], noOfficialToolEnv());
  assert.equal(code, 2);
  assert.match(err, /跳过像素对照/);
  assert.match(err, /heif-convert/);
  assert.match(err, /HEIC_COMPARE_SKIP=1/);
  // No misleading results.json: an empty file would read as "compared, zero images".
  assert.equal(existsSync(join(work, 'results.json')), false);
});

test('HEIC_COMPARE_SKIP skips the comparison with exit 0, still writing nothing', () => {
  const { code, out, work } = run([], { HEIC_COMPARE_SKIP: '1' });
  assert.equal(code, 0);
  assert.match(out, /跳过像素对照/);
  assert.match(out, /HEIC_COMPARE_SKIP=1/);
  assert.equal(existsSync(join(work, 'results.json')), false);
});

test('--plan works without heif-convert and without results', () => {
  const { code, out, err } = run(['--plan']);
  assert.equal(code, 1);
  assert.match(out, /还没对照的 fixture/);
  assert.match(out, /conformance\/C001\.heic/);
  assert.match(err, /not compared yet/);
});

test('--plan is clean when every group fixture is already compared', () => {
  const work = mkdtempSync(join(tmpdir(), 'compare-'));
  const results = loadGroups()
    .flatMap((g) => g.files)
    .map((file) => ({
      file,
      official: { output: 'a.png', imageCount: 1 },
      project: { output: 'b.png' },
      comparison: { kind: 'both-ok', dimsMatch: true, psnr: 40, mae: 1, maxDiff: 3, diffPixelPct: 50 },
    }));
  writeFileSync(join(work, 'results.json'), JSON.stringify(results));
  const res = spawnSync(process.execPath, [script, '--plan'], {
    encoding: 'utf8',
    env: { ...process.env, HEIC_COMPARE_WORK: work },
  });
  assert.equal(res.status, 0, res.stderr);
  assert.match(res.stdout, /都已对照/);
});

test('--report without results fails loudly instead of printing an empty summary', () => {
  const { code, err } = run(['--report', join(tmpdir(), 'unused-groups.md')]);
  assert.equal(code, 2);
  assert.match(err, /no results at/);
});

test('--report renders the on-disk results into the five groups', () => {
  const work = mkdtempSync(join(tmpdir(), 'compare-'));
  writeFileSync(join(work, 'results.json'), JSON.stringify(fakeResults()));
  const out = join(work, 'groups.md');
  const res = spawnSync(process.execPath, [script, '--report', out], {
    encoding: 'utf8',
    env: { ...process.env, HEIC_COMPARE_WORK: work },
  });
  assert.equal(res.status, 0, res.stderr);
  const text = readFileSync(out, 'utf8');
  assert.match(text, /颜色组（colour）/);
  assert.match(text, /conformance\/C042\.heic \| pixels \| 6\.83/);
});

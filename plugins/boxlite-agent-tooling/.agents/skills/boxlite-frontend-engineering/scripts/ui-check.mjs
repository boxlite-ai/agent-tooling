#!/usr/bin/env node
// Checks rendered pages: axe (WCAG 2.2 AA), screenshots at three widths, and visible keyboard focus.
// Usage: node ui-check.mjs [--out DIR] [--browser PATH] URL...
// Exit 0: no violations. Exit 1: violations listed on stdout. Exit 2: setup failure; stderr names the fix.
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const WIDTHS = [375, 768, 1280];
const VIEWPORT_HEIGHT = 900;
const MAX_TAB_STOPS = 50;
const AXE_TAGS = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'];
const BROWSER_HINT = 'install Google Chrome or Microsoft Edge, or run: npx playwright@1.66.0 install chromium';
const scriptDir = path.dirname(fileURLToPath(import.meta.url));

class SetupError extends Error {}

function parseArgs(argv) {
  const options = { out: '.ui-check', browser: null, urls: [] };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '--out' || arg === '--browser') {
      if (i + 1 >= argv.length) throw new SetupError(`${arg} needs a value`);
      options[arg.slice(2)] = argv[++i];
    } else if (arg.startsWith('-')) {
      throw new SetupError(`unknown option ${arg}`);
    } else {
      let url;
      try { url = new URL(arg); } catch { throw new SetupError(`not a URL: ${arg}`); }
      if (url.protocol !== 'http:' && url.protocol !== 'https:') {
        throw new SetupError(`only http: and https: URLs are checked: ${arg}`);
      }
      options.urls.push(url.href);
    }
  }
  if (options.urls.length === 0) throw new SetupError('usage: node ui-check.mjs [--out DIR] [--browser PATH] URL...');
  return options;
}

function requireNode() {
  const [major, minor] = process.versions.node.split('.').map(Number);
  if (major < 22 || (major === 22 && minor < 12)) {
    throw new SetupError(`Node ${process.versions.node} is too old; install Node 22.12 or later`);
  }
}

function cacheRoot() {
  if (process.env.BOXLITE_UI_CHECK_CACHE) return process.env.BOXLITE_UI_CHECK_CACHE;
  if (process.platform === 'win32' && process.env.LOCALAPPDATA) {
    return path.join(process.env.LOCALAPPDATA, 'boxlite-agent-tooling', 'ui-check');
  }
  const base = process.env.XDG_CACHE_HOME || path.join(os.homedir(), '.cache');
  return path.join(base, 'boxlite-agent-tooling', 'ui-check');
}

// Installs the pinned lockfile once per lockfile hash; a partial install never becomes the cache.
function loadDependencies() {
  const lock = fs.readFileSync(path.join(scriptDir, 'package-lock.json'));
  const key = createHash('sha256').update(lock).digest('hex').slice(0, 16);
  const target = path.join(cacheRoot(), key);
  if (!fs.existsSync(path.join(target, 'node_modules', '@axe-core', 'playwright'))) {
    fs.mkdirSync(path.dirname(target), { recursive: true });
    const staging = fs.mkdtempSync(`${target}.tmp-`);
    for (const name of ['package.json', 'package-lock.json']) {
      fs.copyFileSync(path.join(scriptDir, name), path.join(staging, name));
    }
    const result = spawnSync('npm', ['ci', '--ignore-scripts', '--no-audit', '--no-fund'], {
      cwd: staging, encoding: 'utf8', shell: process.platform === 'win32',
      env: { ...process.env, PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD: '1' },
    });
    if (result.status !== 0) {
      fs.rmSync(staging, { recursive: true, force: true });
      const reason = (result.stderr || result.error?.message || '').trim().split('\n').slice(-3).join(' ');
      throw new SetupError(`npm ci failed in ${staging} (${reason}); check network access and npm`);
    }
    try { fs.renameSync(staging, target); } catch { fs.rmSync(staging, { recursive: true, force: true }); }
  }
  const require = createRequire(path.join(target, 'package.json'));
  return {
    chromium: require('playwright').chromium,
    AxeBuilder: require('@axe-core/playwright').default,
    axeVersion: require('axe-core/package.json').version,
  };
}

async function launch(chromium, browserPath) {
  const attempts = browserPath ? [{ executablePath: browserPath }] : [{ channel: 'chrome' }, { channel: 'msedge' }, {}];
  const errors = [];
  for (const options of attempts) {
    try { return await chromium.launch(options); } catch (error) { errors.push(error.message.split('\n')[0]); }
  }
  throw new SetupError(`no browser could start (${errors.join('; ')}); ${BROWSER_HINT}`);
}

function slugFor(url) {
  const { host, pathname } = new URL(url);
  return `${host}${pathname}`.replace(/[^A-Za-z0-9]+/g, '-').replace(/^-|-$/g, '') || 'page';
}

async function open(browser, url, width) {
  const context = await browser.newContext({ viewport: { width, height: VIEWPORT_HEIGHT }, reducedMotion: 'reduce' });
  const page = await context.newPage();
  try {
    await page.goto(url, { waitUntil: 'load', timeout: 30000 });
  } catch (error) {
    await context.close();
    throw new SetupError(`cannot load ${url} (${error.message.split('\n')[0]}); start the app or fix the URL`);
  }
  return { context, page };
}

// Tabs through the page; an element whose pixels don't change on focus has no visible indicator.
async function checkFocus(page) {
  const stops = [];
  const missing = [];
  let first = null;
  for (let i = 0; i < MAX_TAB_STOPS; i += 1) {
    await page.keyboard.press('Tab');
    const handle = await page.evaluateHandle(() => document.activeElement);
    const element = handle.asElement();
    const info = element && await element.evaluate((node) => {
      if (node === document.body || node === document.documentElement) return null;
      const name = (node.getAttribute('aria-label') || node.textContent || node.getAttribute('title') || '').trim();
      const id = node.id ? `#${node.id}` : '';
      const classes = [...node.classList].slice(0, 2).map((c) => `.${c}`).join('');
      return { selector: `${node.tagName.toLowerCase()}${id}${classes}`, name: name.slice(0, 30) || node.tagName.toLowerCase() };
    });
    if (!info) break;
    if (first && await element.evaluate((node, firstNode) => node === firstNode, first)) break;
    first ??= element;
    stops.push(info.name);
    await element.scrollIntoViewIfNeeded();
    await page.waitForTimeout(100);
    const box = await element.boundingBox();
    if (!box || box.width === 0 || box.height === 0) continue;
    const clip = { x: Math.max(0, box.x - 4), y: Math.max(0, box.y - 4), width: box.width + 8, height: box.height + 8 };
    const focused = await page.screenshot({ clip });
    await element.evaluate((node) => node.blur());
    await page.waitForTimeout(100);
    const unfocused = await page.screenshot({ clip });
    await element.evaluate((node) => node.focus());
    if (focused.equals(unfocused)) missing.push(info.selector);
  }
  return { stops, missing };
}

function contrastDetail(node) {
  const data = node.any?.[0]?.data;
  return data?.contrastRatio ? ` (${data.contrastRatio}:1, needs ${data.expectedContrastRatio})` : '';
}

async function checkUrl(deps, browser, url, outDir) {
  const found = new Map();
  const record = (key, entry, width) => {
    if (!found.has(key)) found.set(key, { ...entry, widths: [] });
    found.get(key).widths.push(width);
  };
  const shots = [];
  let order = [];
  for (const width of WIDTHS) {
    const { context, page } = await open(browser, url, width);
    try {
      const results = await new deps.AxeBuilder({ page }).withTags(AXE_TAGS).analyze();
      for (const violation of results.violations) {
        for (const node of violation.nodes) {
          const target = node.target.join(' ');
          const detail = violation.id === 'color-contrast' ? contrastDetail(node) : '';
          record(`${violation.id} ${target}`, { impact: violation.impact, id: violation.id, target: `${target}${detail}` }, width);
        }
      }
      const shot = path.join(outDir, `${slugFor(url)}-${width}.png`);
      await page.screenshot({ path: shot, fullPage: true });
      shots.push(shot);
      const focus = await checkFocus(page);
      if (width === WIDTHS[WIDTHS.length - 1]) order = focus.stops;
      for (const selector of focus.missing) {
        record(`focus-visible ${selector}`, { impact: 'serious', id: 'focus-visible', target: selector }, width);
      }
    } finally {
      await context.close();
    }
  }
  return { url, violations: [...found.values()], screenshots: shots, focusOrder: order };
}

function report(result, axeVersion) {
  const lines = [`ui-check: ${result.url}`, `ui-check: ${result.violations.length} violations (axe ${axeVersion}, WCAG 2.2 AA)`];
  for (const v of result.violations) {
    const widths = v.widths.length === WIDTHS.length ? 'all' : v.widths.join(',');
    lines.push(`  ${v.impact.padEnd(8)} ${v.id.padEnd(16)} ${v.target}  widths: ${widths}`);
  }
  lines.push(`ui-check: screenshots ${result.screenshots.join(' ')}`);
  lines.push(`ui-check: focus order: ${result.focusOrder.join(' → ') || '(no focusable elements)'}`);
  return lines.join('\n');
}

async function main() {
  const options = parseArgs(process.argv.slice(2));
  requireNode();
  const deps = loadDependencies();
  fs.mkdirSync(options.out, { recursive: true });
  const browser = await launch(deps.chromium, options.browser);
  try {
    const results = [];
    for (const url of options.urls) results.push(await checkUrl(deps, browser, url, options.out));
    fs.writeFileSync(path.join(options.out, 'report.json'), `${JSON.stringify(results, null, 2)}\n`);
    console.log(results.map((r) => report(r, deps.axeVersion)).join('\n'));
    return results.some((r) => r.violations.length > 0) ? 1 : 0;
  } finally {
    await browser.close();
  }
}

main().then((code) => { process.exitCode = code; }, (error) => {
  process.stderr.write(`ui-check: ${error instanceof SetupError ? error.message : error.stack}\n`);
  process.exitCode = 2;
});

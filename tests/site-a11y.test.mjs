import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, '..');
const SITE_DIR = path.join(REPO_ROOT, 'site');
const DIST_DIR = path.join(SITE_DIR, 'dist');
const CI_WORKFLOW = path.join(REPO_ROOT, '.github', 'workflows', 'ci.yml');
const REQUIRE_SITE_DIST_ENV = 'WATCHDOG_REQUIRE_SITE_DIST';

function hexToRgb(color) {
  const value = color.trim().replace(/^#/, '');
  assert.equal(value.length, 6, `Expected 6-digit hex color, got ${JSON.stringify(color)}`);
  return [
    parseInt(value.slice(0, 2), 16) / 255,
    parseInt(value.slice(2, 4), 16) / 255,
    parseInt(value.slice(4, 6), 16) / 255,
  ];
}

function relativeLuminance(color) {
  const [r, g, b] = hexToRgb(color).map((c) =>
    c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4
  );
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

function contrastRatio(fg, bg) {
  const l1 = relativeLuminance(fg);
  const l2 = relativeLuminance(bg);
  const [lighter, darker] = l1 >= l2 ? [l1, l2] : [l2, l1];
  return (lighter + 0.05) / (darker + 0.05);
}

function extractCssVars(css, selectorSubstring) {
  const tokens = {};
  const blockRe = /([^{}]+)\{([^{}]*)\}/gs;
  for (const match of css.matchAll(blockRe)) {
    const selector = match[1].replace(/\s+/g, ' ').trim();
    if (selector.includes(selectorSubstring)) {
      for (const varMatch of match[2].matchAll(/(--[a-zA-Z0-9-]+)\s*:\s*(#[0-9a-fA-F]{6})\s*;/g)) {
        tokens[varMatch[1]] = varMatch[2].toLowerCase();
      }
    }
  }
  return tokens;
}

function parseAttrs(attrString) {
  const attrs = Object.create(null);
  const attrRe = /([a-zA-Z0-9_:@.-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/g;
  for (const m of attrString.matchAll(attrRe)) {
    attrs[m[1].toLowerCase()] = m[2] ?? m[3] ?? m[4] ?? '';
  }
  return attrs;
}

function collectHtmlFiles(dir) {
  const results = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      results.push(...collectHtmlFiles(full));
    } else if (entry.isFile() && entry.name === 'index.html') {
      results.push(full);
    }
  }
  return results.sort();
}

function requireDistDir(distDir = DIST_DIR, envVal = process.env[REQUIRE_SITE_DIST_ENV]) {
  if (!fs.existsSync(distDir) || !fs.statSync(distDir).isDirectory()) {
    if (envVal === '1') {
      assert.fail(
        `Expected built docs site at ${distDir} when ${REQUIRE_SITE_DIST_ENV}=1; ` +
          'run `npm run build` in site/ before running site a11y tests.'
      );
    }
    return null;
  }
  return distDir;
}

test('astro.config.mjs and Search.astro wire persistent polite live region and placeholder contrast', () => {
  const astroCfg = fs.readFileSync(path.join(SITE_DIR, 'astro.config.mjs'), 'utf8');
  assert.match(astroCfg, /alt:\s*''/, 'Starlight logo.alt must be empty string');
  assert.ok(astroCfg.includes("Search: './src/components/Search.astro'"));
  assert.ok(astroCfg.includes("MarkdownContent: './src/components/MarkdownContent.astro'"));
  assert.ok(astroCfg.includes('focusableCodeBlocksPlugin'));

  const searchSrc = fs.readFileSync(
    path.join(SITE_DIR, 'src', 'components', 'Search.astro'),
    'utf8'
  );
  assert.ok(searchSrc.includes('class="sl-search-status"'));
  assert.ok(searchSrc.includes('role="status"'));
  assert.ok(searchSrc.includes('aria-live="polite"'));
  assert.ok(searchSrc.includes('aria-atomic="true"'));
  assert.ok(searchSrc.includes('data-search-status'));
  assert.ok(searchSrc.includes('MutationObserver'));
  assert.ok(searchSrc.includes('.pagefind-ui__message'));
  assert.ok(searchSrc.includes('characterData: true'));
  assert.ok(searchSrc.includes("if (statusRegion) statusRegion.textContent = '';"));
  assert.ok(searchSrc.includes('disconnectedCallback()'));

  const placeholderMatch = searchSrc.match(
    /#starlight__search\s+\.pagefind-ui__search-input::placeholder\s*\{([^}]*)\}/s
  );
  assert.ok(placeholderMatch, 'Search.astro must style .pagefind-ui__search-input::placeholder');
  assert.ok(placeholderMatch[1].includes('color: var(--sl-color-gray-3);'));
  assert.ok(placeholderMatch[1].includes('opacity: 1;'));
});

test('starlight-custom.css meets WCAG AA contrast for search placeholder in dark and light themes', () => {
  const css = fs.readFileSync(
    path.join(SITE_DIR, 'src', 'styles', 'starlight-custom.css'),
    'utf8'
  );
  const dark = extractCssVars(css, ":root:not([data-theme='light'])");
  const light = extractCssVars(css, ":root[data-theme='light']");

  assert.ok(
    contrastRatio(dark['--sl-color-gray-3'], dark['--sl-color-black']) >= 4.5,
    'Dark mode search placeholder contrast must be >= 4.5:1'
  );
  assert.ok(
    contrastRatio(light['--sl-color-gray-3'], light['--sl-color-black']) >= 4.5,
    'Light mode search placeholder contrast must be >= 4.5:1'
  );
});

test('ci.yml builds site/ before running built-HTML a11y tests with fail-closed env', () => {
  const ci = fs.readFileSync(CI_WORKFLOW, 'utf8');
  const buildPos = ci.indexOf('- name: Build site');
  const testPos = ci.indexOf('- name: Test built site (a11y)');
  assert.notEqual(buildPos, -1, 'ci.yml must define Build site step');
  assert.notEqual(testPos, -1, 'ci.yml must define Test built site (a11y) step');
  assert.ok(buildPos < testPos, 'Build site must run before Test built site (a11y)');
  assert.ok(
    ci.slice(testPos).includes(REQUIRE_SITE_DIST_ENV),
    `ci.yml must set ${REQUIRE_SITE_DIST_ENV} so missing site/dist fails closed`
  );
  assert.ok(ci.slice(testPos).includes('node --test tests/site-a11y.test.mjs'));
});

test('requireDistDir fails closed when WATCHDOG_REQUIRE_SITE_DIST=1 and skips otherwise', () => {
  const missing = path.join(SITE_DIR, '__nonexistent_dist_for_test__');
  assert.throws(() => requireDistDir(missing, '1'), assert.AssertionError);
  assert.equal(requireDistDir(missing, ''), null);
});

test('built landing page and handbook HTML expose search live region and a11y invariants', (t) => {
  const distDir = requireDistDir();
  if (!distDir) {
    t.skip('site/dist not built');
    return;
  }

  const landingHtml = fs.readFileSync(path.join(distDir, 'index.html'), 'utf8');
  assert.match(landingHtml, /href="[^"]*handbook\/"/, 'Landing page must link to handbook/');

  const handbookDir = path.join(distDir, 'handbook');
  const pages = collectHtmlFiles(handbookDir);
  assert.ok(pages.length > 0, 'Expected built Starlight handbook pages');

  let totalTables = 0;
  let totalPres = 0;

  for (const page of pages) {
    const html = fs.readFileSync(page, 'utf8');

    // Persistent polite status live region inside the search modal (WCAG 2.2 SC 4.1.3)
    const statusDivs = [];
    for (const m of html.matchAll(/<div\b([^>]*)>/gi)) {
      const attrs = parseAttrs(m[1]);
      if ('data-search-status' in attrs) {
        statusDivs.push(attrs);
      }
    }
    assert.ok(statusDivs.length >= 1, `${page}: expected persistent [data-search-status] live region`);
    for (const region of statusDivs) {
      assert.equal(region.role, 'status', `${page}: search status region must have role="status"`);
      assert.equal(
        region['aria-live'],
        'polite',
        `${page}: search status region must have aria-live="polite"`
      );
      assert.equal(
        region['aria-atomic'],
        'true',
        `${page}: search status region must have aria-atomic="true"`
      );
      assert.ok(
        (region.class || '').split(/\s+/).includes('sl-search-status'),
        `${page}: search status region must carry sl-search-status class`
      );
    }

    // Starlight logo must have empty alt=""
    const logoImgs = [];
    for (const m of html.matchAll(/<img\b([^>]*)>/gi)) {
      const attrs = parseAttrs(m[1]);
      if ((attrs.src || '').includes('logo')) {
        logoImgs.push(attrs);
      }
    }
    assert.ok(logoImgs.length >= 1, `${page}: expected Starlight logo <img>`);
    for (const img of logoImgs) {
      assert.equal(img.alt, '', `${page}: Starlight logo alt must be empty string`);
    }

    // Search shortcut <kbd> wrapper must be aria-hidden="true"
    const searchKbds = [];
    for (const m of html.matchAll(/<kbd\b([^>]*)>/gi)) {
      const attrs = parseAttrs(m[1]);
      if ((attrs.class || '').includes('md:sl-flex')) {
        searchKbds.push(attrs);
      }
    }
    assert.ok(searchKbds.length >= 1, `${page}: expected Starlight search <kbd> shortcut`);
    for (const kbd of searchKbds) {
      assert.equal(kbd['aria-hidden'], 'true', `${page}: search <kbd> must be aria-hidden="true"`);
    }

    // Every rendered table must be wrapped in a focusable scroll region with unique aria-label
    const allTables = [...html.matchAll(/<table\b/gi)];
    const wrappedTables = [...html.matchAll(/<div\b([^>]*\bsl-table-scroll\b[^>]*)>\s*<table\b/gi)];
    assert.equal(
      wrappedTables.length,
      allTables.length,
      `${page}: every <table> must be wrapped in .sl-table-scroll`
    );
    const tableLabels = new Set();
    for (const m of wrappedTables) {
      const attrs = parseAttrs(m[1]);
      assert.equal(attrs.tabindex, '0', `${page}: table scroll wrapper missing tabindex="0"`);
      assert.equal(attrs.role, 'region', `${page}: table scroll wrapper missing role="region"`);
      const label = (attrs['aria-label'] || '').trim();
      assert.ok(label.length > 0, `${page}: table scroll wrapper missing aria-label`);
      assert.ok(!tableLabels.has(label), `${page}: duplicate table aria-label ${JSON.stringify(label)}`);
      tableLabels.add(label);
    }
    totalTables += wrappedTables.length;

    // Every <pre role="region"> must have tabindex="0" and page-unique aria-label
    const preLabels = new Set();
    for (const m of html.matchAll(/<pre\b([^>]*)>/gi)) {
      const attrs = parseAttrs(m[1]);
      if (attrs.role !== 'region') continue;
      assert.equal(attrs.tabindex, '0', `${page}: <pre role="region"> missing tabindex="0"`);
      const label = (attrs['aria-label'] || '').trim();
      assert.ok(label.length > 0, `${page}: <pre role="region"> missing aria-label`);
      assert.ok(!preLabels.has(label), `${page}: duplicate <pre> aria-label ${JSON.stringify(label)}`);
      preLabels.add(label);
      totalPres += 1;
    }
  }

  assert.ok(totalTables > 0, 'Expected at least one rendered handbook table');
  assert.ok(totalPres > 0, 'Expected at least one rendered handbook code block');
});

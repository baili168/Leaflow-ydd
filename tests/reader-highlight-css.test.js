'use strict';

// Run with: node tests/reader-highlight-css.test.js
// Verifies the CSS compatibility compiler used by reader-ext.js on old WebKit.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const ext = require(path.join(
  root,
  'Leaflow/ReadMain/Views/Reader/WebViewVerticalScroll/ReaderWebViewResources/reader-ext.js'
));

function configure(isDark) {
  ext.applySettings({ highlightRules: [], highlightStyles: [], bodyStyles: [], isDarkMode: isDark });
}

function compileStyle(id, css, isDark) {
  configure(isDark);
  return ext._styleCSS({ id, css });
}

// 1. light-dark() resolves against the reader theme, not the system color scheme.
configure(false);
assert.equal(ext._resolveLightDark('color: light-dark(#2E4A6B, #A8C1DC);', false), 'color: #2E4A6B;');
assert.equal(ext._resolveLightDark('color: light-dark(#2E4A6B, #A8C1DC);', true), 'color: #A8C1DC;');
assert.equal(
  ext._resolveLightDark('background: light-dark(rgb(196 150 60 / .14), rgb(214 176 100 / .16));', true),
  'background: rgb(214 176 100 / .16);'
);
assert.equal(
  ext._resolveLightDark('color: light-dark(var(--a, red), var(--b, blue));', false),
  'color: var(--a, red);'
);
assert.equal(
  ext._resolveLightDark('color: light-dark(light-dark(red, green), blue);', false),
  'color: red;'
);
assert.equal(
  ext._resolveLightDark('content: "light-dark(red, blue)";', true),
  'content: "light-dark(red, blue)";'
);

// 2. Nested selectors become ordinary flat selectors that iOS 15 WebKit understands.
const tintLight = compileStyle('builtin-tint', `
  padding-inline: .15em;
  background: light-dark(rgb(196 150 60 / .14), rgb(214 176 100 / .16));
  border-radius: .2em;

  & > [data-g-name="open"],
  & > [data-g-name="close"] {
    color: light-dark(rgb(0 0 0 / .35), rgb(255 255 255 / .35));
  }
`, false);
assert.match(tintLight, /\.hls-builtin-tint \{/);
assert.match(tintLight, /background: rgb\(196 150 60 \/ \.14\);/);
assert.match(tintLight, /\.hls-builtin-tint > \[data-g-name="open"\], \.hls-builtin-tint > \[data-g-name="close"\] \{/);
assert.match(tintLight, /color: rgb\(0 0 0 \/ \.35\);/);
assert.ok(!tintLight.includes('&'));
assert.ok(!tintLight.includes('light-dark'));

const underlineDark = compileStyle('builtin-underline', `
  & > [data-g-name="text"] {
    text-decoration: underline;
    text-decoration-color: light-dark(rgb(0 0 0 / .4), rgb(255 255 255 / .4));
  }
`, true);
assert.match(underlineDark, /\.hls-builtin-underline > \[data-g-name="text"\] \{/);
assert.match(underlineDark, /text-decoration-color: rgb\(255 255 255 \/ \.4\);/);

// 3. Multiple levels and implicit descendant nesting are flattened in order.
const nested = compileStyle('custom', `
  color: red;
  & > span {
    color: blue;
    em { font-weight: bold; }
  }
  font-size: 12px;
`, false);
assert.match(nested, /\.hls-custom \{\s*color: red;\s*\}/);
assert.match(nested, /\.hls-custom > span \{\s*color: blue;\s*\}/);
assert.match(nested, /\.hls-custom > span em \{\s*font-weight: bold;\s*\}/);
assert.match(nested, /\.hls-custom \{\s*font-size: 12px;\s*\}/);
assert.ok(nested.indexOf('color: red') < nested.indexOf('color: blue'));
assert.ok(nested.indexOf('color: blue') < nested.indexOf('font-size: 12px'));

// 4. Strings and url data containing braces/semicolons are not parsed as CSS structure.
const quoted = compileStyle('quoted', `
  &::after {
    content: "a { b; } & light-dark(red, blue)";
    background-image: url("data:image/svg+xml,<svg>{x;y}</svg>");
  }
`, false);
assert.match(quoted, /content: "a \{ b; \} & light-dark\(red, blue\)";/);
assert.match(quoted, /background-image: url\("data:image\/svg\+xml,<svg>\{x;y\}<\/svg>"\);/);

// 5. Hoisted at-rules stay top-level and conditional at-rules wrap flattened rules.
const animated = compileStyle('animated', `
  @keyframes pulse { from { opacity: 0; } to { opacity: 1; } }
  color: red;
  @media (prefers-color-scheme: dark) {
    & > span { color: blue; }
  }
`, false);
assert.match(animated, /@keyframes pulse \{ from \{ opacity: 0; \} to \{ opacity: 1; \} \}/);
assert.match(animated, /\.hls-animated \{\s*color: red;\s*\}/);
assert.match(animated, /@media \(prefers-color-scheme: dark\) \{\s*\.hls-animated > span \{\s*color: blue;\s*\}\s*\}/);

// 6. Body snippets use the same light-dark resolution and nesting compiler.
configure(true);
const body = ext._bodyCSS(`
  .chapter-body > .para:first-child { color: light-dark(red, blue); }
  @media (min-width: 1px) {
    .chapter-body .note { & > span { color: light-dark(red, green); } }
  }
`);
assert.match(body, /\.chapter-body > \.para:first-child \{\s*color: blue;\s*\}/);
assert.match(body, /\.chapter-body \.note > span \{\s*color: green;\s*\}/);
assert.ok(!body.includes('light-dark'));
assert.ok(!body.includes('&'));

// 7. Every built-in style in the Swift source compiles to a flat, theme-aware rule.
const librarySource = fs.readFileSync(path.join(root, 'Leaflow/ReadMain/Core/HighlightLibrary.swift'), 'utf8');
const builtinStyles = [...librarySource.matchAll(/HighlightStyle\(\s*id: "([^"]+)",[\s\S]*?css: """\s*([\s\S]*?)\s*"""/g)]
  .map((match) => ({ id: match[1], css: match[2] }));
assert.equal(builtinStyles.length, 4, 'Expected four built-in highlight styles');
for (const style of builtinStyles) {
  const light = compileStyle(style.id, style.css, false);
  const dark = compileStyle(style.id, style.css, true);
  for (const output of [light, dark]) {
    assert.ok(output.includes(`.hls-${style.id}`), `${style.id} must scope its CSS`);
    assert.ok(!output.includes('light-dark'), `${style.id} must not emit light-dark()`);
    assert.ok(!output.includes('&'), `${style.id} must not emit nesting`);
  }
  assert.notEqual(light, dark, `${style.id} must adapt to dark mode`);
}
const inkBlue = builtinStyles.find((style) => style.id === 'builtin-ink-blue');
assert.match(compileStyle(inkBlue.id, inkBlue.css, false), /color: #2E4A6B;/);
assert.match(compileStyle(inkBlue.id, inkBlue.css, true), /color: #A8C1DC;/);

console.log('reader highlight CSS compatibility tests passed');

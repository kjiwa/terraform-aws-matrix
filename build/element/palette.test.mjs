// Needs the Element that tests/chrome/install.sh unpacked (CHAT_WORK, default tests/chrome/.work).
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { join, resolve } from "node:path";
import { test } from "node:test";
import { SEPARATOR, elementCss } from "./palette.mjs";

const WORK = resolve(process.env.CHAT_WORK ?? join(import.meta.dirname, "../../tests/chrome/.work"));
const BUNDLES = join(WORK, "web/bundles");
const BUNDLE = readdirSync(BUNDLES).find((name) => !name.includes("."));
const read = (name) => readFileSync(join(BUNDLES, BUNDLE, name), "utf8");
const themes = () => ({ light: read("theme-light.css"), dark: read("theme-dark.css") });

const COLORS = {
  light: { bg: "#f4f1ea", text: "#1d1f22", accent: "#1f5f8b", "on-accent": "#ffffff" },
  dark: { bg: "#17191c", text: "#ecebe6", accent: "#7fb8e0", "on-accent": "#101214" },
};

const channel = (n) => ((n /= 255) <= 0.03928 ? n / 12.92 : ((n + 0.055) / 1.055) ** 2.4);
const luminance = (hex) => [1, 3, 5].map((i) => channel(parseInt(hex.slice(i, i + 2), 16))).reduce((sum, c, i) => sum + c * [0.2126, 0.7152, 0.0722][i], 0);
const contrast = (a, b) => (Math.max(luminance(a), luminance(b)) + 0.05) / (Math.min(luminance(a), luminance(b)) + 0.05);

test("the brand's on-accent colour reads on its accent in both schemes", () => {
  for (const [scheme, colors] of Object.entries(COLORS)) {
    assert.ok(contrast(colors["on-accent"], colors.accent) >= 4.5, scheme);
  }
});

test("Element's home tiles, which hard-code white text on the accent, take the on-accent colour", () => {
  const css = elementCss({ colors: COLORS }, read("bundle.css"), themes());
  for (const [scheme, colors] of Object.entries(COLORS)) {
    const rule = css.split("\n").find((line) => line.startsWith(`.cpd-theme-${scheme} .mx_HomePage_default .mx_HomePage_default_buttons .mx_AccessibleButton`));
    assert.ok(rule, `${scheme}: no override for the home tiles`);
    assert.ok(rule.includes(`color:${colors["on-accent"]}`), `${scheme}: ${rule}`);
  }
});

test("a release with no accent surfaces to fix fails the build instead of passing silently", () => {
  assert.throws(() => elementCss({ colors: COLORS }, read("bundle.css"), { light: "", dark: "" }), /accent/);
});

test("Element's borders take the brand's border colour", () => {
  const css = elementCss({ colors: COLORS }, read("bundle.css"), themes());
  for (const scheme of Object.keys(COLORS)) {
    const block = css.split("\n").find((line) => line.startsWith(`.cpd-theme-${scheme}{`));
    for (const token of ["border-interactive-secondary", "border-disabled"]) {
      assert.ok(block.includes(`--cpd-color-${token}:var(--border)`), `${scheme}: ${token}`);
    }
  }
  const separators = [...read("bundle.css").matchAll(/([^{}@]+)\{([^{}]*)\}/g)].filter(([, selector, body]) => !/::|:(before|after)/.test(selector) && SEPARATOR.test(body));
  assert.ok(separators.length > 0, "the bundle draws separators in a grey");
  for (const [, selector, body] of separators) {
    const side = body.match(SEPARATOR)[1];
    assert.ok(css.includes(`:is(${selector.trim()}){${side}-color:var(--border)}`), `${selector.trim()}`);
  }
});

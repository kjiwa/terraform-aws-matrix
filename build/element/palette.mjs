const STEPS = [100, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 1100, 1200, 1300, 1400];

// The tokens Element draws its outlines with; the brand's --border (theme.css) replaces them.
const BORDER_TOKENS = ["border-interactive-secondary", "border-disabled"];
// Separators are drawn in a grey that doubles as a background, so no token reaches them.
export const SEPARATOR = /(?:^|;)\s*(border(?:-(?:top|right|bottom|left))?)\s*:[^;]*var\(--cpd-color-(?:bg-subtle-primary|gray-400)\)/;

const rgb = (hex) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));
const hex = (channels) =>
  `#${channels.map((n) => Math.round(Math.min(255, Math.max(0, n))).toString(16).padStart(2, "0")).join("")}`;
const mix = (a, b, t) => hex(rgb(a).map((n, i) => n + (rgb(b)[i] - n) * t));
const luma = (h) => {
  const [r, g, b] = rgb(h);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
};

// Compound's own palette for a scheme, read from the bundle so the new scale
// keeps the stock lightness steps.
function stockScale(bundleCss, scheme) {
  const block = bundleCss.match(new RegExp(`\\.cpd-theme-${scheme}\\{(--cpd-color-theme-bg:[^}]*)\\}`));
  if (!block) throw new Error(`Compound .cpd-theme-${scheme} palette not found in bundle.css`);
  return Object.fromEntries(
    block[1]
      .split(";")
      .filter((declaration) => declaration.includes(":"))
      .map((declaration) => declaration.split(/:(.*)/s).slice(0, 2)),
  );
}

// Redefines Compound's gray and green scales from the brand: gray runs from
// the page background to the text colour and green from the background through
// the accent (at step 900) to the text colour.
function scheme(name, colors, bundleCss) {
  const stock = stockScale(bundleCss, name);
  const first = luma(stock["--cpd-color-gray-100"]);
  const last = luma(stock["--cpd-color-gray-1400"]);
  const lines = [`--cpd-color-theme-bg:${colors.bg}`];
  for (const step of STEPS) {
    const along = (luma(stock[`--cpd-color-gray-${step}`]) - first) / (last - first);
    lines.push(`--cpd-color-gray-${step}:${mix(colors.bg, colors.text, along)}`);
    const green = step <= 900 ? mix(colors.bg, colors.accent, (step / 900) ** 2) : mix(colors.accent, colors.text, (step - 900) / 500);
    lines.push(`--cpd-color-green-${step}:${green}`);
  }
  lines.push(`--cpd-color-border-focused:${colors.accent}`);
  for (const token of BORDER_TOKENS) lines.push(`--cpd-color-${token}:var(--border)`);
  return `.cpd-theme-${name}{${lines.join(";")}}`;
}

// Element's legacy rules put literal text colours on accent backgrounds (the
// home tiles are white on the accent), which no token reaches. Finds those
// rules in a theme stylesheet and returns their selectors.
function accentSurfaces(themeCss) {
  const selectors = new Set();
  for (const [, selector, body] of themeCss.matchAll(/([^{}@]+)\{([^{}]*)\}/g)) {
    if (/background(-color)?:\s*var\(--cpd-color-(text-action-accent|bg-accent-rest)\)/.test(body) && /(^|;)\s*color:\s*#[0-9a-f]{3,8}\s*(;|$)/i.test(body)) {
      for (const one of selector.split(",")) selectors.add(one.trim());
    }
  }
  return [...selectors];
}

function onAccent(name, colors, themeCss) {
  const selectors = accentSurfaces(themeCss);
  if (!selectors.length) throw new Error(`no accent surfaces in Element's ${name} theme; this release needs palette.mjs updated`);
  return selectors
    .flatMap((selector) => [`.cpd-theme-${name} ${selector}`, `.cpd-theme-${name} ${selector} svg`])
    .map((selector) => `${selector}{color:${colors["on-accent"]}}`)
    .join("\n");
}

function separators(css, prefix = "") {
  return [...css.matchAll(/([^{}@]+)\{([^{}]*)\}/g)]
    .filter(([, selector, body]) => !/::|:(before|after)/.test(selector) && SEPARATOR.test(body))
    .map(([, selector, body]) => `${prefix}:is(${selector.trim()}){${body.match(SEPARATOR)[1]}-color:var(--border)}`);
}

// Element sets the font in a CSS layer, so an unlayered rule with doubled
// specificity wins without !important.
export function elementCss({ colors, font }, bundleCss, themeCss) {
  const rules = [];
  if (font) rules.push(`[class^="cpd-theme"][class^="cpd-theme"]{--cpd-font-family-sans:${font};--cpd-font-family-mono:${font}}`);
  if (colors) {
    rules.push(scheme("light", colors.light, bundleCss));
    rules.push(scheme("dark", colors.dark, bundleCss));
    rules.push(onAccent("light", colors.light, themeCss.light), onAccent("dark", colors.dark, themeCss.dark));
    rules.push(...separators(bundleCss));
    for (const name of ["light", "dark"]) rules.push(...separators(themeCss[name], `.cpd-theme-${name} `));
  }
  return `${rules.join("\n")}\n`;
}

export function backgroundSvg(colors) {
  return `<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"><style>rect{fill:${colors.light.bg}}@media (prefers-color-scheme:dark){rect{fill:${colors.dark.bg}}}</style><rect width="1" height="1"/></svg>`;
}

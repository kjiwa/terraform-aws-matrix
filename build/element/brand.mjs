// Brands a stock Element Web release in place.
//
//   node brand.mjs ELEMENT_DIR BRAND_DIR
//
// BRAND_DIR holds config.json and brand.json, plus whichever of theme.css,
// suite-kit.css, icon.svg and fonts/ brand.json names.
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { backgroundSvg, elementCss } from "./palette.mjs";

const HERE = import.meta.dirname;
const BODY_OPEN = '<body style="height: 100%; margin: 0;">';

const escape = (text) => text.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

function fontFaces(fonts) {
  return fonts
    .map(
      (font) =>
        `@font-face{font-family:"${font.family}";font-weight:${font.weight};font-display:swap;src:url("/brand/fonts/${font.file}") format("woff2")}`,
    )
    .join("\n");
}

function suiteBar(suite, icon) {
  const mark = icon ? '<img class="suite-mark" src="/brand/icon.svg" alt="">' : "";
  const current = suite.apps.find((app) => app.current);
  const items = [{ name: "Home", url: suite.url }, ...suite.apps]
    .map((app) => `<li><a class="menu-item" href="${escape(app.url)}"${app.current ? ' aria-current="page"' : ""}>${escape(app.name)}</a></li>`)
    .join("");
  const name = escape(current ? current.name : "Apps");
  const switcher = `<nav class="menu" aria-label="Apps"><button type="button" class="suite-switch menu-trigger" aria-expanded="false" aria-controls="switcher-menu" aria-label="${name}, switch app"><span class="menu-text">${name}</span></button><ul class="menu-list" id="switcher-menu" hidden>${items}</ul></nav>`;
  return `<header class="suite-bar"><a class="suite-home" href="${escape(suite.url)}">${mark}<span class="suite-name">${escape(suite.name)}</span></a>${switcher}</header>`;
}

function stylesheets(brand, brandDir) {
  const sheets = [];
  if (existsSync(join(brandDir, "theme.css"))) sheets.push("theme.css");
  if (brand.suite) sheets.push("suite.css", "bar.css");
  if (brand.fonts?.length) sheets.push("fonts.css");
  if (brand.colors || brand.font) sheets.push("element.css");
  return sheets;
}

function copyAssets(elementDir, brandDir) {
  const out = join(elementDir, "brand");
  mkdirSync(out, { recursive: true });
  const copies = [
    [join(brandDir, "theme.css"), "theme.css"],
    [join(brandDir, "suite-kit.css"), "suite.css"],
    [join(brandDir, "icon.svg"), "icon.svg"],
    [join(brandDir, "fonts"), "fonts"],
    [join(HERE, "bar.css"), "bar.css"],
    [join(HERE, "suite-bar.js"), "suite-bar.js"],
  ];
  for (const [from, to] of copies) if (existsSync(from)) cpSync(from, join(out, to), { recursive: true });
  return out;
}

function writeGenerated(out, elementDir, brand) {
  if (brand.fonts?.length) writeFileSync(join(out, "fonts.css"), `${fontFaces(brand.fonts)}\n`);
  if (brand.colors || brand.font) {
    const bundles = join(elementDir, "bundles");
    const bundle = readdirSync(bundles).find((name) => !name.includes("."));
    const read = (name) => readFileSync(join(bundles, bundle, name), "utf8");
    writeFileSync(join(out, "element.css"), elementCss(brand, read("bundle.css"), { light: read("theme-light.css"), dark: read("theme-dark.css") }));
  }
  if (brand.colors) writeFileSync(join(out, "bg.svg"), backgroundSvg(brand.colors));
}

// Element links its own PNG icons; the brand's SVG replaces them.
function brandIcons(html) {
  const links = html.match(/\s*<link rel="(?:apple-touch-icon|icon)"[^>]*>/g);
  if (!links) throw new Error("index.html has no icon links; this Element release needs brand.mjs updated");
  const [first, ...rest] = links;
  return rest.reduce((out, link) => out.replace(link, ""), html).replace(first, '\n    <link rel="icon" type="image/svg+xml" href="/brand/icon.svg">');
}

function replaceOnce(html, anchor, insertion) {
  if (!html.includes(anchor)) throw new Error(`index.html has no ${anchor}; this Element release needs brand.mjs updated`);
  return html.replace(anchor, () => insertion);
}

function patchIndex(elementDir, brandDir, brand) {
  const path = join(elementDir, "index.html");
  const links = stylesheets(brand, brandDir)
    .map((name) => `<link rel="stylesheet" href="/brand/${name}">`)
    .join("\n    ");
  let html = readFileSync(path, "utf8");
  if (brand.icon) html = brandIcons(html);
  if (links) html = replaceOnce(html, "</head>", `    ${links}\n  </head>`);
  if (brand.suite) {
    html = replaceOnce(html, BODY_OPEN, `${BODY_OPEN}\n    ${suiteBar(brand.suite, brand.icon)}`);
    html = replaceOnce(html, "</body>", '    <script type="module" src="/brand/suite-bar.js"></script>\n  </body>');
  }
  writeFileSync(path, html);
}

function main() {
  const [elementDir, brandDir] = process.argv.slice(2);
  if (!elementDir || !brandDir) {
    console.error("usage: node brand.mjs ELEMENT_DIR BRAND_DIR");
    process.exit(2);
  }
  const brand = JSON.parse(readFileSync(join(brandDir, "brand.json"), "utf8"));
  cpSync(join(brandDir, "config.json"), join(elementDir, "config.json"));
  const out = copyAssets(elementDir, brandDir);
  writeGenerated(out, elementDir, brand);
  patchIndex(elementDir, brandDir, brand);
}

main();

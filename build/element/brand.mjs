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
    [join(HERE, "mobile-web.js"), "mobile-web.js"],
  ];
  for (const [from, to] of copies) if (existsSync(from)) cpSync(from, join(out, to), { recursive: true });
  return out;
}

function bundleDir(elementDir) {
  const bundles = join(elementDir, "bundles");
  return join(bundles, readdirSync(bundles).find((name) => !name.includes(".")));
}

function writeGenerated(out, elementDir, brand) {
  if (brand.fonts?.length) writeFileSync(join(out, "fonts.css"), `${fontFaces(brand.fonts)}\n`);
  if (brand.colors || brand.font) {
    const read = (name) => readFileSync(join(bundleDir(elementDir), name), "utf8");
    writeFileSync(join(out, "element.css"), elementCss(brand, read("bundle.css"), { light: read("theme-light.css"), dark: read("theme-dark.css") }));
  }
  if (brand.colors) writeFileSync(join(out, "bg.svg"), backgroundSvg(brand.colors));
}

// The homeserver's account pages link /_tuwunel/oidc/account.css, and an
// edge behavior (edge.tf) serves this object in place of the homeserver's own.
// Fonts and the kit come first so the theme and account rules see their tokens.
function writeAccountSheet(elementDir, out, brand) {
  if (!brand.colors) return;
  const parts = ["fonts.css", "suite.css"].map((name) => join(out, name)).filter(existsSync);
  const sheet = [...parts, join(HERE, "account.css"), join(out, "theme.css")].map((path) => readFileSync(path, "utf8")).join("\n");
  const dir = join(elementDir, "_tuwunel", "oidc");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "account.css"), sheet);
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

// Phones use the web client: mobile-web.js sets the flag Element's bundle reads
// before it redirects them to its mobile guide.
function requireRedirectFlag(elementDir) {
  const dir = bundleDir(elementDir);
  const read = readdirSync(dir).some((name) => name.endsWith(".js") && readFileSync(join(dir, name), "utf8").includes("skip_mobile_redirect"));
  if (!read) throw new Error("no bundle reads skip_mobile_redirect; this Element release needs brand.mjs updated");
}

// The home-screen name, and no offer of Element's own apps.
function brandName(elementDir, html, title) {
  const name = escape(title);
  const named = ["apple-mobile-web-app-title", "application-name"].reduce(
    (out, meta) => replaceOnce(out, `<meta name="${meta}" content="Element">`, `<meta name="${meta}" content="${name}">`),
    html,
  );
  const path = join(elementDir, "manifest.json");
  const { related_applications: _apps, ...manifest } = JSON.parse(readFileSync(path, "utf8"));
  writeFileSync(path, `${JSON.stringify({ ...manifest, name: title, short_name: title }, null, 4)}\n`);
  return named;
}

function patchIndex(elementDir, brandDir, brand, title) {
  const path = join(elementDir, "index.html");
  requireRedirectFlag(elementDir);
  const head = [...stylesheets(brand, brandDir).map((name) => `<link rel="stylesheet" href="/brand/${name}">`), '<script src="/brand/mobile-web.js"></script>'].join("\n    ");
  let html = brandName(elementDir, readFileSync(path, "utf8"), title);
  if (brand.icon) html = brandIcons(html);
  html = replaceOnce(html, "</head>", `    ${head}\n  </head>`);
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
  const config = JSON.parse(readFileSync(join(brandDir, "config.json"), "utf8"));
  cpSync(join(brandDir, "config.json"), join(elementDir, "config.json"));
  const out = copyAssets(elementDir, brandDir);
  writeGenerated(out, elementDir, brand);
  writeAccountSheet(elementDir, out, brand);
  patchIndex(elementDir, brandDir, brand, config.brand);
}

main();

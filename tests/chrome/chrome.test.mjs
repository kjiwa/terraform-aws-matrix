// Renders the branded Element sign-in page and asserts that the bar sits above
// the client, nothing overflows, and the brand's font and colours reach
// Element's own components. Expected values come from the brand.json that
// install.sh rendered, so the build and the module cannot drift.
import assert from "node:assert/strict";
import { mkdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { after, before, describe, test } from "node:test";
import { chromium } from "playwright";
import { ORIGIN, start, workDir } from "./serve.mjs";

const WIDTHS = [320, 393, 768, 1280];
const SCHEMES = ["light", "dark"];
const TARGET = 44;

const brand = JSON.parse(readFileSync(join(workDir(), "brand", "brand.json"), "utf8"));
const firstFamily = (stack) => stack.split(",")[0].trim().replace(/^["']|["']$/g, "");

let server;
let browser;

before(async () => {
  mkdirSync(join(workDir(), "shots"), { recursive: true });
  server = await start();
  browser = await chromium.launch();
});

after(async () => {
  await browser?.close();
  server?.stop();
});

async function open(scheme, width) {
  const context = await browser.newContext({ colorScheme: scheme, viewport: { width, height: 800 } });
  const page = await context.newPage();
  await page.goto(`${ORIGIN}/#/login`);
  await page.waitForSelector("form input", { timeout: 30000 });
  // Element leaves invisible tooltips 5px past the viewport edge at narrow widths.
  await page.addStyleTag({ content: '[class*="_invisible_"] { display: none !important; }' });
  return { context, page };
}

function measure(page) {
  return page.evaluate(() => {
    const bar = document.querySelector(".suite-bar").getBoundingClientRect();
    const app = document.querySelector("#matrixchat").getBoundingClientRect();
    const theme = getComputedStyle(document.querySelector('[class*="cpd-theme"]'));
    return {
      barBottom: bar.bottom,
      appTop: app.top,
      appBottom: app.bottom,
      viewport: innerHeight,
      scrollWidth: document.documentElement.scrollWidth,
      innerWidth,
      barOverflow: [...document.querySelectorAll(".suite-bar, .suite-bar *")]
        .filter((el) => {
          const style = getComputedStyle(el);
          const contained = ["auto", "scroll"].includes(style.overflowX) || style.textOverflow === "ellipsis";
          return el.scrollWidth - el.clientWidth > 1 && !contained;
        })
        .map((el) => el.className),
      targets: [...document.querySelectorAll(".suite-bar a")].map((el) => {
        const box = el.getBoundingClientRect();
        return { text: el.textContent, width: box.width, height: box.height };
      }),
      current: [...document.querySelectorAll(".suite-bar [aria-current]")].map((el) => el.textContent),
      navFocusable: document.querySelector(".suite-bar nav").tabIndex === 0,
      clientFont: getComputedStyle(document.querySelector("form input")).fontFamily,
      barFont: getComputedStyle(document.querySelector(".suite-name")).fontFamily,
      accent: theme.getPropertyValue("--cpd-color-bg-accent-rest").trim(),
      canvas: theme.getPropertyValue("--cpd-color-theme-bg").trim(),
    };
  });
}

for (const scheme of SCHEMES) {
  describe(scheme, () => {
    for (const width of WIDTHS) {
      test(`${width}px`, async () => {
        const { context, page } = await open(scheme, width);
        try {
          const m = await measure(page);
          await page.screenshot({ path: join(workDir(), "shots", `${scheme}-${width}.png`) });
          assert.ok(m.barBottom <= m.appTop + 1, `bar ends at ${m.barBottom}, client starts at ${m.appTop}`);
          assert.ok(m.appBottom <= m.viewport + 1, `client ends at ${m.appBottom}, viewport is ${m.viewport}`);
          assert.ok(m.scrollWidth <= m.innerWidth, `page is ${m.scrollWidth}px wide in ${m.innerWidth}px`);
          assert.deepEqual(m.barOverflow, []);
          for (const target of m.targets) {
            assert.ok(target.width >= TARGET && target.height >= TARGET, `${target.text} is ${target.width}x${target.height}`);
          }
          assert.deepEqual(m.current, ["Chat"]);
          assert.ok(m.navFocusable, "the scrolling nav takes focus");
          const family = firstFamily(brand.font);
          assert.equal(firstFamily(m.clientFont), family);
          assert.equal(firstFamily(m.barFont), family);
          assert.equal(m.accent.toLowerCase(), brand.colors[scheme].accent.toLowerCase());
          assert.equal(m.canvas.toLowerCase(), brand.colors[scheme].bg.toLowerCase());
        } finally {
          await context.close();
        }
      });
    }
  });
}

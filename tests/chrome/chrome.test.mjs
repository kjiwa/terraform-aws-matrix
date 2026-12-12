// Renders the branded Element against a real tuwunel running the module's own
// configuration (homeserver.sh, so Docker is needed) and asserts that the bar
// sits above the client with a working app switcher and account button, nothing
// overflows, Element's tiles are readable, and the brand's font and colours
// reach Element's own components. Expected values come from the brand.json that
// install.sh rendered, so the build and the module cannot drift.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { after, before, describe, test } from "node:test";
import { chromium } from "playwright";
import { ORIGIN, start, workDir } from "./serve.mjs";

const WIDTHS = [320, 393, 768, 1280];
const SCHEMES = ["light", "dark"];
const TARGET = 44;
const TEXT_CONTRAST = 4.5;

const HERE = import.meta.dirname;
const brand = JSON.parse(readFileSync(join(workDir(), "brand", "brand.json"), "utf8"));
const firstFamily = (stack) => stack.split(",")[0].trim().replace(/^["']|["']$/g, "");
const homeserver = (...args) => execFileSync("sh", [join(HERE, "homeserver.sh"), ...args], { encoding: "utf8" }).trim();

const channel = (n) => ((n /= 255) <= 0.03928 ? n / 12.92 : ((n + 0.055) / 1.055) ** 2.4);
const luminance = (rgb) => rgb.reduce((sum, c, i) => sum + channel(c) * [0.2126, 0.7152, 0.0722][i], 0);
const contrast = (a, b) => (Math.max(luminance(a), luminance(b)) + 0.05) / (Math.min(luminance(a), luminance(b)) + 0.05);

let server;
let browser;
let people = 0;

before(async () => {
  mkdirSync(join(workDir(), "shots"), { recursive: true });
  homeserver("start");
  server = await start();
  browser = await chromium.launch();
});

after(async () => {
  await browser?.close();
  server?.stop();
  homeserver("stop");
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

// Each browser session needs its own person: a second sign-in as the same one
// asks for the first device's recovery key.
async function signIn(page) {
  people += 1;
  const handle = `person${people}`;
  const password = homeserver("register", handle);
  await page.fill('input[name="username"], input[type="text"]', handle);
  await page.fill('input[type="password"]', password);
  await page.keyboard.press("Enter");
  await page.waitForSelector(".suite-avatar", { timeout: 60000 });
  await page.waitForSelector(".mx_HomePage_default_buttons", { timeout: 60000 });
  return handle;
}

function measure(page) {
  return page.evaluate(() => {
    const bar = document.querySelector(".suite-bar").getBoundingClientRect();
    const app = document.querySelector("#matrixchat").getBoundingClientRect();
    const theme = getComputedStyle(document.querySelector('[class*="cpd-theme"]'));
    const shown = (el) => el.getClientRects().length > 0;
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
          return shown(el) && el.scrollWidth - el.clientWidth > 1 && !contained;
        })
        .map((el) => el.className),
      targets: [...document.querySelectorAll(".suite-bar a, .suite-bar button")].filter(shown).map((el) => {
        const box = el.getBoundingClientRect();
        return { text: el.textContent, width: box.width, height: box.height };
      }),
      clientFont: getComputedStyle(document.querySelector("form input, .mx_HomePage_default")).fontFamily,
      barFont: getComputedStyle(document.querySelector(".suite-name")).fontFamily,
      accent: theme.getPropertyValue("--cpd-color-bg-accent-rest").trim(),
      canvas: theme.getPropertyValue("--cpd-color-theme-bg").trim(),
    };
  });
}

async function assertSwitcher(page, width) {
  const trigger = page.locator(".suite-switch");
  assert.equal((await trigger.textContent()).trim(), "Chat");
  assert.equal(await trigger.getAttribute("aria-expanded"), "false");
  await trigger.click();
  assert.equal(await trigger.getAttribute("aria-expanded"), "true");
  const items = await page.locator(".suite-bar .menu-item").evaluateAll((links) => links.map((a) => ({ text: a.textContent, current: a.getAttribute("aria-current"), height: a.getBoundingClientRect().height })));
  assert.deepEqual(items.map((item) => item.text), ["Home", ...brand.suite.apps.map((app) => app.name)]);
  assert.deepEqual(items.filter((item) => item.current).map((item) => item.text), ["Chat"]);
  for (const item of items) assert.ok(item.height >= TARGET, `${item.text} is ${item.height}px tall`);
  const box = await page.locator(".suite-bar .menu-list").boundingBox();
  assert.ok(box.x >= 0 && box.x + box.width <= width, `the menu spans ${box.x}-${box.x + box.width} in ${width}px`);
  await page.keyboard.press("Escape");
  assert.equal(await trigger.getAttribute("aria-expanded"), "false");
  assert.ok(!(await page.locator(".suite-bar .menu-list").isVisible()), "Escape closes the menu");
}

async function assertAccount(page, width) {
  const bar = await page.locator(".suite-bar").boundingBox();
  const avatar = await page.locator(".suite-avatar").boundingBox();
  assert.ok(avatar.y >= bar.y && avatar.y + avatar.height <= bar.y + bar.height, "the avatar sits inside the bar");
  assert.ok(avatar.x + avatar.width <= width && avatar.x + avatar.width >= width - 2 * TARGET, "the avatar is at the right edge");
  assert.ok(avatar.width >= TARGET && avatar.height >= TARGET, `the avatar is ${avatar.width}x${avatar.height}`);
  assert.ok(!(await page.locator(".mx_QuickSettingsButton").isVisible()), "settings are not also at the bottom left");
  await page.locator(".suite-avatar").click();
  const settings = page.getByRole("menuitem", { name: "All settings" });
  await settings.waitFor();
  const menu = await page.getByRole("menu").boundingBox();
  assert.ok(menu.x >= 0 && menu.x + menu.width <= width, `the account menu spans ${menu.x}-${menu.x + menu.width} in ${width}px`);
  await page.keyboard.press("Escape");
}

async function assertTiles(page) {
  const tiles = await page.locator(".mx_HomePage_default_buttons .mx_AccessibleButton").evaluateAll((buttons) => {
    const rgb = (value) => value.match(/[\d.]+/g).slice(0, 3).map(Number);
    return buttons.map((button) => ({ text: button.textContent, color: rgb(getComputedStyle(button).color), background: rgb(getComputedStyle(button).backgroundColor) }));
  });
  assert.ok(tiles.length > 0, "the home page has tiles");
  for (const tile of tiles) {
    const ratio = contrast(tile.color, tile.background);
    assert.ok(ratio >= TEXT_CONTRAST, `${tile.text} reads at ${ratio.toFixed(2)}:1`);
  }
}

for (const scheme of SCHEMES) {
  describe(scheme, () => {
    for (const width of WIDTHS) {
      test(`${width}px`, async () => {
        const { context, page } = await open(scheme, width);
        try {
          await assertSwitcher(page, width);
          const handle = await signIn(page);
          await page.screenshot({ path: join(workDir(), "shots", `${scheme}-${width}.png`) });
          const m = await measure(page);
          assert.ok(m.barBottom <= m.appTop + 1, `bar ends at ${m.barBottom}, client starts at ${m.appTop}`);
          assert.ok(m.appBottom <= m.viewport + 1, `client ends at ${m.appBottom}, viewport is ${m.viewport}`);
          assert.ok(m.scrollWidth <= m.innerWidth, `page is ${m.scrollWidth}px wide in ${m.innerWidth}px`);
          assert.deepEqual(m.barOverflow, []);
          for (const target of m.targets) {
            assert.ok(target.width >= TARGET && target.height >= TARGET, `${target.text} is ${target.width}x${target.height}`);
          }
          const family = firstFamily(brand.font);
          assert.equal(firstFamily(m.clientFont), family);
          assert.equal(firstFamily(m.barFont), family);
          assert.equal(m.accent.toLowerCase(), brand.colors[scheme].accent.toLowerCase());
          assert.equal(m.canvas.toLowerCase(), brand.colors[scheme].bg.toLowerCase());
          assert.equal((await page.locator(".mx_HomePage_default h1").textContent()).trim(), `Welcome ${handle}`);
          await assertTiles(page);
          await assertSwitcher(page, width);
          await assertAccount(page, width);
        } finally {
          await context.close();
        }
      });
    }
  });
}

test("the page behind \"connected in another tab\" is the brand's flat canvas", async () => {
  const { context, page } = await open("light", 1280);
  try {
    await signIn(page);
    await (await context.newPage()).goto(`${ORIGIN}/`);
    await page.waitForSelector(".mx_SessionLockStolenView", { timeout: 30000 });
    const gradient = await page.evaluate(() => getComputedStyle(document.querySelector(".mx_SplashPage"), "::before").display);
    assert.equal(gradient, "none");
  } finally {
    await context.close();
  }
});

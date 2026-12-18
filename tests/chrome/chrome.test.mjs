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
import { chromium, devices } from "playwright";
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

// The kit's lengths and colours as the page resolves them.
function kit(page) {
  return page.evaluate(() => {
    const probe = document.createElement("div");
    document.body.append(probe);
    const length = (name) => {
      probe.style.cssText = `position:absolute;width:var(${name})`;
      return probe.getBoundingClientRect().width;
    };
    const color = (name) => {
      probe.style.cssText = `color:var(${name})`;
      return getComputedStyle(probe).color;
    };
    const resolved = {
      space1: length("--space-1"),
      space2: length("--space-2"),
      space3: length("--space-3"),
      bar: length("--bar") + 1,
      menuWidth: length("--menu-width"),
      border: color("--border"),
      accent: color("--accent"),
      text: color("--text"),
    };
    probe.remove();
    return resolved;
  });
}

const near = (actual, expected, what) => assert.ok(Math.abs(actual - expected) <= 1, `${what}: ${actual} is not ${expected}`);

async function assertAccount(page, width, handle, shot) {
  const k = await kit(page);
  const bar = await page.locator(".suite-bar").boundingBox();
  const avatar = await page.locator(".suite-avatar").boundingBox();
  near(avatar.x + avatar.width, width - k.space3, "the avatar's right edge");
  near(avatar.y + avatar.height / 2, bar.y + bar.height / 2, "the avatar's centre");
  const switcher = await page.locator(".suite-switch").boundingBox();
  assert.ok(Math.abs(avatar.y - switcher.y) < 0.1, `the avatar is at ${avatar.y}, the switcher at ${switcher.y}`);
  assert.ok(avatar.width >= TARGET && avatar.height >= TARGET, `the avatar is ${avatar.width}x${avatar.height}`);
  const initials = await page.locator(".suite-avatar").evaluate((el) => getComputedStyle(el, "::after").content);
  assert.equal(initials, `"${handle.slice(0, 2).toUpperCase()}"`, "the avatar shows two initials");
  assert.ok(!(await page.locator(".mx_QuickSettingsButton").isVisible()), "settings are not also at the bottom left");
  await page.locator(".suite-avatar").click();
  await page.getByRole("menuitem", { name: "All settings" }).waitFor();
  const menu = await page.getByRole("menu").boundingBox();
  const look = await page.getByRole("menu").evaluate((el) => {
    const style = getComputedStyle(el);
    return { border: style.borderTopColor, width: style.borderTopWidth, radius: style.borderTopLeftRadius };
  });
  near(menu.y, bar.y + bar.height + k.space1, "the account menu's top");
  near(menu.x + menu.width, width - k.space3, "the account menu's right edge");
  near(menu.width, Math.min(k.menuWidth, width - 2 * k.space3), "the account menu's width");
  assert.equal(look.border, k.border);
  assert.equal(look.width, "1px");
  await page.screenshot({ path: join(workDir(), "shots", `${shot}-menu.png`) });
  await page.keyboard.press("Escape");
}

async function assertBar(page) {
  const k = await kit(page);
  const bar = await page.evaluate(() => {
    const name = getComputedStyle(document.querySelector(".suite-name"));
    const home = document.querySelector(".suite-home").getBoundingClientRect();
    const switcher = document.querySelector(".suite-switch").getBoundingClientRect();
    return { spacing: name.letterSpacing, size: name.fontSize, weight: name.fontWeight, gap: switcher.left - home.right };
  });
  assert.ok(["normal", "0px"].includes(bar.spacing), `the wordmark is letter-spaced ${bar.spacing}`);
  assert.equal(bar.weight, "700");
  near(bar.gap, k.space2, "the gap between the wordmark and the switcher");
}

// Every border Element draws is the brand's border, or the accent that marks
// focus, or the text colour that marks the open space; an avatar's own tint is not a border.
async function assertBorders(page) {
  const k = await kit(page);
  const offenders = await page.evaluate((allowed) => {
    const found = {};
    for (const el of document.querySelectorAll("body *")) {
      if (!el.getClientRects().length || el.closest('[class*="avatar"], [class*="Avatar"]')) continue;
      const style = getComputedStyle(el);
      for (const side of ["Top", "Right", "Bottom", "Left"]) {
        const color = style[`border${side}Color`];
        if (parseFloat(style[`border${side}Width`]) > 0 && style[`border${side}Style`] !== "none" && !allowed.includes(color) && !/, 0\)$/.test(color)) {
          (found[color] ??= []).push(`${el.tagName.toLowerCase()}.${String(el.className).split(" ").slice(0, 2).join(".")}`);
        }
      }
    }
    return found;
  }, [k.border, k.accent, k.text]);
  assert.deepEqual(offenders, {}, "borders that are not the brand's");
}

async function assertHead(page) {
  const icons = await page.evaluate(() => [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')].map((link) => [link.rel, link.type, link.getAttribute("href")]));
  assert.deepEqual(icons, [["icon", "image/svg+xml", "/brand/icon.svg"]]);
}

async function assertThreads(page) {
  const k = await kit(page);
  const box = await page.locator(".mx_ThreadsActivityCentre_container").boundingBox();
  assert.ok(box, "the Threads button is shown");
  const height = await page.evaluate(() => innerHeight);
  assert.ok(height - (box.y + box.height) >= k.space3 - 1, `Threads is ${height - (box.y + box.height)}px from the bottom`);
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
          await assertAccount(page, width, handle, `${scheme}-${width}`);
          await assertBar(page);
          await assertBorders(page);
          await assertHead(page);
          await assertThreads(page);
        } finally {
          await context.close();
        }
      });
    }
  });
}

test("a phone stays in Element Web, branded, and the home screen names the app", async () => {
  const context = await browser.newContext(devices["iPhone 15"]);
  const page = await context.newPage();
  try {
    await page.goto(`${ORIGIN}/`);
    await page.locator(".suite-bar").waitFor();
    await page.getByRole("link", { name: "Sign in" }).waitFor({ timeout: 30000 });
    assert.equal(new URL(page.url()).pathname, "/", "a phone is not sent to Element's mobile guide");
    const title = JSON.parse(readFileSync(join(workDir(), "brand", "config.json"), "utf8")).brand;
    const names = await page.evaluate(() => ["apple-mobile-web-app-title", "application-name"].map((name) => document.querySelector(`meta[name="${name}"]`).content));
    assert.deepEqual(names, [title, title]);
    const manifest = await (await context.request.get(`${ORIGIN}/manifest.json`)).json();
    assert.equal(manifest.name, title);
    assert.equal(manifest.short_name, title);
    assert.equal(manifest.related_applications, undefined, "the manifest does not advertise Element's own apps");
  } finally {
    await context.close();
  }
});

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

const ACCOUNT = "/_tuwunel/oidc/account";
const CALLBACK = "/_tuwunel/oidc/account_callback";
const rgbHex = (value) => `#${value.match(/[\d.]+/g).slice(0, 3).map((n) => Number(n).toString(16).padStart(2, "0")).join("")}`;

function tokens(page) {
  return page.evaluate(() => {
    const probe = document.createElement("div");
    document.body.append(probe);
    const resolved = Object.fromEntries(
      ["--bg", "--surface", "--text", "--muted", "--border", "--accent", "--on-accent", "--danger"].map((name) => {
        probe.style.cssText = `color:var(${name})`;
        return [name, getComputedStyle(probe).color];
      }),
    );
    probe.remove();
    return resolved;
  });
}

// What the homeserver's own pages draw, as the browser resolves it.
function measureAccountPage(page) {
  return page.evaluate(() => {
    const shown = (el) => el.getClientRects().length > 0;
    const background = (el) => {
      for (let node = el; node; node = node.parentElement) {
        const color = getComputedStyle(node).backgroundColor;
        if (!/, 0\)$|transparent/.test(color)) return color;
      }
      return getComputedStyle(document.documentElement).backgroundColor;
    };
    const card = document.querySelector(".auth-card") ?? document.body;
    const text = [...document.querySelectorAll("h1, p, a, button, label, td, th, dt, dd, li")]
      .filter((el) => shown(el) && [...el.childNodes].some((node) => node.nodeType === 3 && node.textContent.trim()))
      .map((el) => ({ what: `${el.tagName.toLowerCase()} "${el.textContent.trim().slice(0, 30)}"`, color: getComputedStyle(el).color, background: background(el) }));
    const targets = [...document.querySelectorAll("a, button, input:not([type=hidden])")]
      .filter((el) => shown(el) && !el.closest(".auth-nav"))
      .map((el) => {
        const box = el.getBoundingClientRect();
        const checkbox = el.type === "checkbox";
        return { what: `${el.tagName.toLowerCase()} "${(el.textContent || el.name).trim().slice(0, 30)}"`, width: box.width, height: box.height, min: checkbox ? 24 : 44 };
      });
    const outside = [...document.querySelectorAll("body *")]
      .filter((el) => shown(el) && (el.getBoundingClientRect().right > innerWidth + 1 || el.getBoundingClientRect().left < -1))
      .map((el) => `${el.tagName.toLowerCase()}.${el.className}`);
    const rows = [...document.querySelectorAll("tbody tr")].map((row) =>
      [...row.cells].slice(1, 5).map((cell) => ({ text: cell.textContent.trim(), shown: shown(cell) })),
    );
    return {
      font: getComputedStyle(document.body).fontFamily,
      page: getComputedStyle(document.documentElement).backgroundColor,
      card: getComputedStyle(card).backgroundColor,
      scrollWidth: document.documentElement.scrollWidth,
      innerWidth,
      text,
      targets,
      outside,
      rows,
    };
  });
}

async function assertAccountPage(page, name, scheme, width, expectRows) {
  const t = await tokens(page);
  const m = await measureAccountPage(page);
  await page.screenshot({ path: join(workDir(), "shots", `account-${name}-${scheme}-${width}.png`), fullPage: true });
  const where = `${name}, ${scheme}, ${width}px`;
  assert.equal(rgbHex(t["--bg"]), brand.colors[scheme].bg.toLowerCase(), `${where}: the theme's background reaches the page`);
  assert.equal(firstFamily(m.font), firstFamily(brand.font), `${where}: the page uses the brand's font`);
  assert.equal(m.page, t["--bg"], `${where}: the canvas`);
  assert.equal(m.card, t["--surface"], `${where}: the card`);
  assert.ok(m.scrollWidth <= m.innerWidth, `${where}: the page is ${m.scrollWidth}px wide in ${m.innerWidth}px`);
  assert.deepEqual(m.outside, [], `${where}: elements outside the viewport`);
  for (const target of m.targets) {
    assert.ok(target.width >= target.min && target.height >= target.min, `${where}: ${target.what} is ${target.width}x${target.height}`);
  }
  assert.ok(m.text.length > 0, `${where}: the page has text`);
  const rgb = (value) => value.match(/[\d.]+/g).slice(0, 3).map(Number);
  for (const item of m.text) {
    const ratio = contrast(rgb(item.color), rgb(item.background));
    assert.ok(ratio >= TEXT_CONTRAST, `${where}: ${item.what} reads at ${ratio.toFixed(2)}:1`);
  }
  if (expectRows) {
    assert.equal(m.rows.length, expectRows, `${where}: one row per session`);
    for (const row of m.rows) {
      for (const cell of row) assert.ok(cell.shown && cell.text, `${where}: a session's field is missing`);
    }
  }
}

// A device with a password login, so the person has sessions to list.
async function addSession(context, handle, password, name) {
  const response = await context.request.post(`${ORIGIN}/_matrix/client/v3/login`, {
    data: { type: "m.login.password", identifier: { type: "m.id.user", user: handle }, password, initial_device_display_name: name },
  });
  assert.ok(response.ok(), `login as ${handle}: ${response.status()}`);
  return (await response.json()).device_id;
}

describe("the homeserver's account pages", () => {
  // Its account pages sign in through its own OIDC server, which the Element tests above do not need.
  before(() => homeserver("start", "native"));

  for (const scheme of SCHEMES) {
    for (const width of WIDTHS) {
      test(`${scheme} ${width}px`, async () => {
        const context = await browser.newContext({ colorScheme: scheme, viewport: { width, height: 800 } });
        const page = await context.newPage();
        try {
          people += 1;
          const handle = `person${people}`;
          const password = homeserver("register", handle);
          const deviceIds = [await addSession(context, handle, password, "Fixture Phone"), await addSession(context, handle, password, "Element X on a phone with a rather long device name")];

          await page.goto(`${ORIGIN}${ACCOUNT}?action=org.matrix.sessions_list`);
          await page.waitForSelector("#auth-username");
          await assertAccountPage(page, "sign-in", scheme, width);
          await page.fill("#auth-username", handle);
          await page.fill("#auth-password", password);
          await page.click('button[type="submit"]');
          await page.waitForURL(new RegExp(`${CALLBACK}\\?`));
          const token = new URL(page.url()).searchParams.get("loginToken");
          assert.ok(token, "the sign-in ends on the account page with a login token");
          await page.waitForSelector("tbody tr");
          await page.waitForFunction(() => ![...document.querySelectorAll("time")].some((el) => el.textContent === "—"));
          // The sign-in made a session of its own.
          await assertAccountPage(page, "sessions", scheme, width, deviceIds.length + 1);

          const pageFor = (action, extra = "") => `${ORIGIN}${CALLBACK}?action=${action}${extra}&loginToken=${token}`;
          const pages = {
            session: pageFor("org.matrix.session_view", `&device_id=${deviceIds[0]}`),
            "sign-out": pageFor("org.matrix.session_end", `&device_id=${deviceIds[0]}`),
            profile: pageFor("org.matrix.profile"),
            error: `${ORIGIN}${CALLBACK}?action=bogus`,
          };
          for (const [label, url] of Object.entries(pages)) {
            await page.goto(url);
            await assertAccountPage(page, label, scheme, width);
          }
        } finally {
          await context.close();
        }
      });
    }
  }
});

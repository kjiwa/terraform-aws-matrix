// Behaviour for the suite bar brand.mjs writes into Element's index.html: the
// app switcher opens and closes, and Element's own account button is dressed as
// the bar's avatar. Menu handling follows the portal's menu.js.
const SWITCH = ".suite-bar .menu-trigger";
const ACCOUNT = ".mx_UserMenu > button";

const open = (trigger) => trigger.getAttribute("aria-expanded") === "true";
const listOf = (trigger) => document.getElementById(trigger.getAttribute("aria-controls"));

function close(trigger) {
  trigger.setAttribute("aria-expanded", "false");
  listOf(trigger).hidden = true;
}

function show(trigger) {
  trigger.setAttribute("aria-expanded", "true");
  listOf(trigger).hidden = false;
  listOf(trigger).querySelector(".menu-item").focus();
}

function step(list, direction) {
  const items = [...list.querySelectorAll(".menu-item")];
  items[(items.indexOf(document.activeElement) + direction + items.length) % items.length].focus();
}

function bindSwitcher(trigger) {
  const menu = trigger.closest(".menu");
  const list = listOf(trigger);
  trigger.addEventListener("click", () => (open(trigger) ? close(trigger) : show(trigger)));
  // Safari does not focus a clicked item, so focusout would hide it first.
  list.addEventListener("mousedown", (event) => event.preventDefault());
  menu.addEventListener("keydown", (event) => {
    if (!open(trigger)) return;
    if (event.key === "Escape") {
      close(trigger);
      trigger.focus();
    } else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      step(list, event.key === "ArrowDown" ? 1 : -1);
    }
  });
  menu.addEventListener("focusout", (event) => {
    if (!menu.contains(event.relatedTarget)) close(trigger);
  });
  document.addEventListener("pointerdown", (event) => {
    if (!menu.contains(event.target) && open(trigger)) close(trigger);
  });
}

// React renders the button after the page loads and may rewrite its class, and
// Radix mounts the account menu in the body when it opens, so the classes and
// the initials are put back whenever the tree changes. The initials are an
// attribute that bar.css prints, because React owns the avatar's own letter.
let pending = false;
function wearAvatar() {
  pending = false;
  for (const button of document.querySelectorAll(ACCOUNT)) {
    button.classList.add("suite-avatar");
    const handle = button.querySelector("[aria-label]")?.getAttribute("aria-label").replace(/^@/, "") ?? "";
    button.dataset.initials = handle.slice(0, 2).toUpperCase();
    for (const wrapper of document.querySelectorAll("[data-radix-popper-content-wrapper]")) {
      wrapper.classList.toggle("suite-account-menu", wrapper.querySelector('[role="menu"]')?.getAttribute("aria-labelledby") === button.id);
    }
  }
}

for (const trigger of document.querySelectorAll(SWITCH)) bindSwitcher(trigger);
new MutationObserver(() => {
  if (!pending) {
    pending = true;
    requestAnimationFrame(wearAvatar);
  }
}).observe(document.body, { childList: true, subtree: true });
wearAvatar();

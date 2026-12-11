// The examples, light or dark, search, copy buttons, and the newest list of shared models.
// Without it the page still has everything: every example is shown, one under another.

// Examples: choosing a request shaves off the sizes it didn't need.
const sizes = ["none", "tiny", "medium", "large"];
const bench = document.querySelector("[data-bench]");

if (bench) {
  const asks = [...bench.querySelectorAll(".ask")];
  const takes = [...bench.querySelectorAll(".take")];
  const rungs = [...bench.querySelectorAll(".rung")];

  const choose = (i, focus) => {
    const need = sizes.indexOf(asks[i].dataset.need);
    asks.forEach((a, j) => {
      a.setAttribute("aria-selected", String(i === j));
      a.tabIndex = i === j ? 0 : -1;
    });
    takes.forEach((t, j) => (t.hidden = i !== j));
    rungs.forEach((r) => {
      const at = sizes.indexOf(r.dataset.size);
      r.classList.toggle("is-under", at < need);
      r.classList.toggle("is-took", at === need);
      r.classList.toggle("is-over", at > need);
      r.querySelector(".rung-state").textContent = at === need ? "takes it" : at > need ? "not needed" : "";
    });
    if (focus) asks[i].focus();
  };

  asks.forEach((a, i) => {
    a.addEventListener("click", () => choose(i));
    a.addEventListener("keydown", (ev) => {
      const step = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[ev.key];
      if (step) {
        ev.preventDefault();
        choose((i + step + asks.length) % asks.length, true);
      } else if (ev.key === "Home" || ev.key === "End") {
        ev.preventDefault();
        choose(ev.key === "Home" ? 0 : asks.length - 1, true);
      }
    });
  });
  choose(0);
}

// Light or dark. What's chosen is kept; until then it follows the system.
const themeButton = document.querySelector(".theme");
if (themeButton) {
  themeButton.addEventListener("click", () => {
    const root = document.documentElement;
    const dark = root.dataset.theme
      ? root.dataset.theme === "dark"
      : matchMedia("(prefers-color-scheme: dark)").matches;
    root.dataset.theme = dark ? "light" : "dark";
    try { localStorage.setItem("theme", root.dataset.theme); } catch (e) {}
  });
}

// Shared models
const gallery = document.getElementById("gallery");
const q = document.getElementById("q");
const found = document.getElementById("found");
const none = document.getElementById("none");

function filter() {
  const words = q.value.toLowerCase().split(/\s+/).filter(Boolean);
  let shown = 0;
  for (const card of gallery.children) {
    const hit = words.every((w) => card.dataset.words.includes(w));
    card.hidden = !hit;
    if (hit) shown++;
  }
  found.textContent = words.length ? `${shown} found` : `${gallery.children.length} shared`;
  none.hidden = shown > 0;
}

// Built with text only: a listing can't put anything on the page.
function card(e) {
  const el = (tag, cls, text) => {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  };
  const a = el("article", "card");
  a.dataset.words = `${e.name} ${e.about}`.toLowerCase();
  const top = el("div", "card-top");
  top.append(el("code", null, e.name), el("span", "kind", e.kind));
  const foot = el("div", "card-foot");
  const link = el("a", null, `by ${e.author} · ${e.commit.slice(0, 7)}`);
  link.href = `https://github.com/${e.repo}/blob/${e.commit}/${e.path}`;
  const copy = el("button", "copy", `whittle add ${e.name}`);
  copy.type = "button";
  copy.dataset.copy = `whittle add ${e.name}`;
  foot.append(link, copy);
  a.append(top, el("p", null, e.about), foot);
  return a;
}

const valid = (e) =>
  e && /^[a-z][a-z0-9-]{0,39}$/.test(e.name) && /^[0-9a-f]{40}$/.test(e.commit) &&
  /^[A-Za-z0-9][A-Za-z0-9-]{0,38}\/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}$/.test(e.repo) &&
  /^(models\/[a-z][a-z0-9-]{0,39}\/)?model\.json$/.test(e.path) && typeof e.about === "string" &&
  /^[A-Za-z0-9][A-Za-z0-9-]{0,38}$/.test(e.author);

if (gallery && q) {
  // The page has the list it was built with. A newer one replaces it, if there is one.
  fetch("index.json", { cache: "no-store" })
    .then((r) => (r.ok ? r.json() : null))
    .then((data) => {
      const list = data && Array.isArray(data.models) ? data.models.filter(valid) : null;
      if (!list || !list.length) return;
      gallery.replaceChildren(...list.map(card));
      filter();
    })
    .catch(() => {});

  q.addEventListener("input", filter);
}

document.addEventListener("click", (ev) => {
  const b = ev.target.closest(".copy");
  if (!b || !navigator.clipboard) return;
  navigator.clipboard.writeText(b.dataset.copy).then(() => {
    const was = b.textContent;
    b.classList.add("done");
    b.textContent = "Copied";
    setTimeout(() => {
      b.classList.remove("done");
      b.textContent = was;
    }, 1200);
  });
});

// Search, copy buttons, and the newest list of shared models.
const gallery = document.getElementById("gallery");
const q = document.getElementById("q");
const found = document.getElementById("found");

function filter() {
  const words = q.value.toLowerCase().split(/\s+/).filter(Boolean);
  let shown = 0;
  for (const card of gallery.children) {
    const hit = words.every((w) => card.dataset.words.includes(w));
    card.hidden = !hit;
    if (hit) shown++;
  }
  found.textContent = words.length ? `${shown} found` : `${gallery.children.length} shared`;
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

document.addEventListener("click", (ev) => {
  const b = ev.target.closest(".copy");
  if (!b) return;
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

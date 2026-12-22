/* Bufer on its own page: every copy made here becomes a record. It lives in this tab's memory only. */
(() => {
  const en = document.documentElement.lang === "en";
  const T = en
    ? { name: "Bufer", title: "Copied on this page", none: "Select any text on the page and press ⌘C. It will appear here.", noneTouch: "Select any text on the page and copy it. It will appear here.", field: "Click a record and it lands here", now: "just now", min: n => `${n} min ago`, ch: n => `${n} characters`, link: "link", color: "colour", del: "Delete", open: n => `Bufer: ${n} copied on this page` }
    : { name: "Bufer", title: "Скопійоване на цій сторінці", none: "Виділи будь-який текст на сторінці й натисни ⌘C. Він з'явиться тут.", noneTouch: "Виділи будь-який текст на сторінці й скопіюй. Він з'явиться тут.", field: "Клацни запис, і він стане сюди", now: "щойно", min: n => `${n} хв тому`, ch: n => `символів: ${n}`, link: "посилання", color: "колір", del: "Видалити", open: n => `Bufer: скопійовано на цій сторінці ${n}` };
  const touch = matchMedia("(hover: none)").matches, calm = matchMedia("(prefers-reduced-motion: reduce)"), items = []; let uid = 0;
  const el = (tag, cls, html = "") => { const e = document.createElement(tag); e.className = cls; e.innerHTML = html; return e; };
  const tab = el("button", "bl bl-tab", `<span class="bl-pile" aria-hidden="true"><i></i><i></i><i></i><b>0</b></span><span>${T.name}</span><kbd aria-hidden="true">⌘⇧V</kbd>`);
  tab.type = "button"; tab.dataset.n = 0; tab.setAttribute("aria-expanded", "false"); tab.setAttribute("aria-controls", "bl-win");
  const win = el("section", "bl bl-win", `<h2 id="bl-h">${T.title}</h2><ul class="bl-list"></ul><p class="bl-none">${touch ? T.noneTouch : T.none}</p><div class="bl-foot"><label for="bl-to">${T.field}</label><textarea id="bl-to"></textarea></div>`);
  win.id = "bl-win"; win.hidden = true; win.setAttribute("aria-labelledby", "bl-h");
  document.body.append(tab, win);
  const list = win.querySelector("ul"), none = win.querySelector(".bl-none"), to = win.querySelector("textarea"), num = tab.querySelector("b");
  let field = to;
  document.addEventListener("focusin", e => { if (e.target.matches("textarea, input:not([type]), input[type=text], input[type=search]")) field = e.target; });

  const ago = t => { const m = Math.floor((Date.now() - t) / 60000); return m < 1 ? T.now : T.min(m); };
  const kind = s => /^#[0-9a-f]{3,8}$/i.test(s) ? "color" : /^https?:\/\/\S+$/.test(s) ? "link" : "text";
  function draw() {
    num.textContent = items.length; tab.dataset.n = Math.min(2, Math.max(0, items.length - 1)); tab.setAttribute("aria-label", T.open(items.length)); none.hidden = items.length > 0;
    list.replaceChildren(...items.map(it => {
      const li = el("li", "", `<button type="button" class="put"><span aria-hidden="true"></span><span class="t"></span><small></small></button><button type="button" class="del" aria-label="${T.del}">✕</button>`), k = kind(it.text), ic = li.querySelector("span");
      ic.textContent = k === "link" ? "↗" : k === "color" ? "" : "T"; if (k === "color") ic.style.background = it.text;
      li.querySelector(".t").textContent = it.text; li.querySelector("small").textContent = `${ago(it.at)} · ${k === "text" ? T.ch(it.text.length) : T[k]}`;
      const put = li.firstChild; put.draggable = true; put.addEventListener("dragstart", e => e.dataTransfer.setData("text/plain", it.text));
      put.addEventListener("click", () => paste(it.text)); li.lastChild.addEventListener("click", () => { items.splice(items.indexOf(it), 1); draw(); (list.querySelector("button") || to).focus(); });
      return li;
    }));
  }
  function paste(text) {
    const f = field.isConnected && field.offsetParent ? field : to, a = f.selectionStart ?? f.value.length, b = f.selectionEnd ?? a;
    f.setRangeText(text, a, b, "end"); f.dispatchEvent(new Event("input", { bubbles: true })); f.focus();
  }
  function keep(text, from) {
    text = (text || "").trim(); if (!text) return;
    const i = items.findIndex(x => x.text === text); if (i >= 0) items.splice(i, 1);
    items.unshift({ id: ++uid, text, at: Date.now() }); if (items.length > 50) items.pop();
    const land = () => { draw(); tab.classList.remove("hit"); void tab.offsetWidth; tab.classList.add("hit"); };
    if (!from || calm.matches) return land();
    const f = el("div", "bl-fly"); f.textContent = text.replace(/\s+/g, " ").slice(0, 60); f.setAttribute("aria-hidden", "true"); document.body.append(f);
    const b = tab.getBoundingClientRect(), x0 = Math.max(8, Math.min(from.left, innerWidth - 250)), y0 = Math.max(8, Math.min(from.top, innerHeight - 60)), x1 = b.left + 8, y1 = b.top + 8;
    f.animate([{ transform: `translate(${x0}px, ${y0}px)`, opacity: 0 }, { transform: `translate(${x0}px, ${y0 - 14}px)`, opacity: 1, offset: .2 }, { transform: `translate(${(x0 + x1) / 2}px, ${Math.min(y0, y1) - 30}px) scale(.8)`, opacity: 1, offset: .6 }, { transform: `translate(${x1}px, ${y1}px) scale(.18)`, transformOrigin: "0 0", opacity: .7 }], { duration: 720, easing: "cubic-bezier(.4,0,.3,1)" }).onfinish = () => { f.remove(); land(); };
  }
  document.addEventListener("copy", e => {
    const f = document.activeElement; if (win.contains(e.target)) return;
    if (f && /^(TEXTAREA|INPUT)$/.test(f.tagName) && f.selectionEnd > f.selectionStart) return keep(f.value.slice(f.selectionStart, f.selectionEnd), f.getBoundingClientRect());
    const s = getSelection(); if (s.rangeCount) keep(String(s), s.getRangeAt(0).getBoundingClientRect());
  });
  document.addEventListener("click", e => { const b = e.target.closest?.("[data-copy]"); if (b) keep(document.getElementById(b.dataset.copy)?.textContent, b.getBoundingClientRect()); });
  const toggle = on => { win.hidden = !on; tab.setAttribute("aria-expanded", String(on)); if (on) { draw(); (list.querySelector(".put") || to).focus({ preventScroll: true }); } else tab.focus({ preventScroll: true }); };
  tab.addEventListener("click", () => toggle(win.hidden));
  addEventListener("keydown", e => {
    if ((e.metaKey || e.ctrlKey) && e.shiftKey && e.code === "KeyV") { e.preventDefault(); toggle(win.hidden); }
    else if (e.key === "Escape" && !win.hidden) toggle(false);
    else if (/^Arrow(Up|Down)$/.test(e.key) && document.activeElement?.classList.contains("put")) { e.preventDefault(); const a = [...list.querySelectorAll(".put")], i = a.indexOf(document.activeElement); a[(i + (e.key === "ArrowDown" ? 1 : a.length - 1)) % a.length].focus(); }
  });
  draw();
})();

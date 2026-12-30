// The chat's page (AIChatWebView). The AI's words are never put in as HTML: they are escaped, and
// only paragraphs, bold, lists, links to pages and formulas ($…$, $$…$$, drawn by KaTeX) are built.
"use strict";

const AIChat = (() => {
  const OPEN = "\uE000", CLOSE = "\uE001";

  function escape(text) {
    return text.replace(/[&<>"']/g, (c) => "&#" + c.charCodeAt(0) + ";");
  }

  function formula(tex, display) {
    try {
      return katex.renderToString(tex, {
        displayMode: display, throwOnError: false, trust: false, strict: "ignore",
        maxSize: 30, maxExpand: 300, output: "html",
      });
    } catch (e) {
      return escape(tex);
    }
  }

  // Takes the formulas out, a mark left in each one's place. Still arriving: from a formula not
  // closed yet on, nothing is shown.
  function takeFormulas(text, arriving, kept) {
    let out = "", i = 0;
    while (i < text.length) {
      const c = text[i];
      if (c === "\\" && text[i + 1] === "$") { out += "$"; i += 2; continue; }
      if (c !== "$") { out += c; i += 1; continue; }
      const display = text[i + 1] === "$";
      const start = i + (display ? 2 : 1);
      let end = -1;
      if (display) {
        end = text.indexOf("$$", start);
        if (end < 0 && arriving) return out + "…";
      } else {
        let limit = text.indexOf("\n\n", start);
        const last = limit < 0;
        if (last) limit = text.length;
        for (let k = start; k < limit; k++) {
          if (text[k] === "\\") { k += 1; continue; }
          if (text[k] === "$") { end = k; break; }
        }
        if (end < 0 && last && arriving) return out + "…";
        // (A price, not a formula: "$5 と $6".)
        if (end >= 0 && (end === start || /\s/.test(text[start]) && /\s/.test(text[end - 1]) || /[0-9]/.test(text[end + 1] || ""))
            && !/[\\^_={}]/.test(text.slice(start, end))) end = -1;
      }
      if (end < 0) { out += display ? "$$" : "$"; i = start; continue; }
      kept.push(formula(text.slice(start, end).trim(), display));
      out += OPEN + (kept.length - 1) + CLOSE;
      i = end + (display ? 2 : 1);
    }
    return out;
  }

  function inline(text) {
    let s = escape(text);
    s = s.replace(/\[((?:[^\[\]]|\[[^\[\]]*\])+)\]\(page:([0-9A-Fa-f-]{36}):([0-9A-Fa-f-]{36})\)/g,
      (_, label, note, page) => `<a role="link" data-note="${note}" data-page="${page}">${label}</a>`);
    return s.replace(/\*\*(?=\S)(.+?)\*\*/g, "<strong>$1</strong>");
  }

  function render(raw, arriving) {
    const kept = [];
    let text = raw.replace(/[\uE000\uE001]/g, "").replace(/\r\n?/g, "\n");
    text = takeFormulas(text, arriving, kept);
    // A link still arriving: its words only.
    if (arriving) text = text.replace(/\[([^\[\]\n]*)(\]\([^)\n]*)?$/, "$1");
    const html = [];
    let paragraph = [], list = null;
    const endParagraph = () => {
      if (paragraph.length) html.push("<p>" + paragraph.map(inline).join("<br>") + "</p>");
      paragraph = [];
    };
    const endList = () => {
      if (list) html.push('<div class="list">' + list.join("") + "</div>");
      list = null;
    };
    for (const line of text.split("\n")) {
      const item = /^(\s*)(?:([-*+•・])\s*(?!\*)|(\d{1,3})[.)．]\s+)(.*)$/.exec(line);
      const marked = item && (item[3] || item[2] === "・" || item[2] === "•" || /^\s*[-*+]\s/.test(line));
      const heading = /^\s{0,3}#{1,6}\s+(.*?)\s*#*$/.exec(line);
      if (marked) {
        endParagraph();
        list = list || [];
        const depth = Math.min(Math.floor(item[1].replace(/\t/g, "  ").length / 2), 3);
        const mark = item[3] ? item[3] + "." : "・";
        list.push(`<div class="item d${depth}"><span class="mark">${mark}</span><span class="body">${inline(item[4])}</span></div>`);
      } else if (heading) {
        endParagraph(); endList();
        html.push('<p class="heading"><strong>' + inline(heading[1]).replace(/<\/?strong>/g, "") + "</strong></p>");
      } else if (/^\s*$/.test(line)) {
        endParagraph(); endList();
      } else if (/^\s*(-{3,}|\*{3,})\s*$/.test(line)) {
        endParagraph(); endList();
      } else if (list && /^\s{2,}/.test(line) && !paragraph.length) {
        // The words of an item go on.
        list[list.length - 1] = list[list.length - 1].replace(/<\/span><\/div>$/, "<br>" + inline(line.trim()) + "</span></div>");
      } else {
        endList();
        paragraph.push(line);
      }
    }
    endParagraph(); endList();
    return html.join("").replace(/\uE000(\d+)\uE001/g, (_, n) => kept[+n] || "");
  }

  const tell = (message) => window.webkit.messageHandlers.chat.postMessage(message);

  // Where something is on the screen (the app's menus point at it).
  function place(element) {
    const r = element.getBoundingClientRect();
    return { x: r.left, y: r.top, width: r.width, height: r.height };
  }

  // The small pictures of the pages an answer names, by the answer's id: { n: {src, note, page,
  // title, number} }. They come one by one, apart from the messages (`picture`).
  const pictures = {};

  function strip(id) {
    const row = document.createElement("div");
    row.className = "pictures";
    const mine = pictures[id] || {};
    for (const n of Object.keys(mine).map(Number).sort((a, b) => a - b)) {
      const p = mine[n];
      const tile = document.createElement("div");
      tile.className = "picture";
      tile.setAttribute("role", "link");
      const image = document.createElement("img");
      image.src = p.src;
      image.alt = "";
      if (p.ratio) image.style.aspectRatio = String(p.ratio);
      const title = document.createElement("div");
      title.className = "title";
      title.textContent = p.title;
      const number = document.createElement("div");
      number.className = "number";
      number.textContent = p.number;
      tile.append(image, title, number);
      tile.addEventListener("click", () => tell({ kind: "page", note: p.note, page: p.page }));
      row.appendChild(tile);
    }
    return row;
  }

  const TOOLS = { copy: "コピー", export: "書き出す", redo: "もう一度答える" };

  function tools(m) {
    const row = document.createElement("div");
    row.className = "tools";
    for (const kind of m.tools) {
      const tool = document.createElement("button");
      tool.className = "tool " + kind;
      tool.setAttribute("aria-label", TOOLS[kind]);
      tool.appendChild(document.createElement("i"));
      tool.addEventListener("click", () => {
        if (kind === "copy") {
          tool.classList.add("done");
          setTimeout(() => tool.classList.remove("done"), 1500);
        }
        tell({ kind, id: m.id, rect: place(tool) });
      });
      row.appendChild(tool);
    }
    return row;
  }

  // Held down (a finger, the Pencil), or the other mouse button.
  function whenHeld(element, run) {
    let timer = null, x = 0, y = 0;
    const end = () => { clearTimeout(timer); timer = null; element.classList.remove("held"); };
    element.addEventListener("pointerdown", (e) => {
      if (e.button) return;
      end();
      x = e.clientX; y = e.clientY;
      element.classList.add("held");
      timer = setTimeout(() => { end(); run(); }, 450);
    });
    element.addEventListener("pointermove", (e) => { if (timer && Math.hypot(e.clientX - x, e.clientY - y) > 10) end(); });
    for (const name of ["pointerup", "pointercancel", "pointerleave"]) element.addEventListener(name, end);
    element.addEventListener("contextmenu", (e) => {
      e.preventDefault();
      if (e.pointerType === "mouse") { end(); run(); }
    });
  }

  function build(m) {
    const box = document.createElement("div");
    box.className = "message " + (m.role === "user" ? "user" : "ai");
    if (m.text) {
      const words = document.createElement("div");
      words.className = "words";
      if (m.role === "user") {
        words.textContent = m.text;
        if (m.id) whenHeld(words, () => tell({ kind: "question", id: m.id, rect: place(words) }));
      } else {
        words.innerHTML = render(m.text, m.arriving === true);
      }
      box.appendChild(words);
    }
    if (m.id && pictures[m.id]) box.appendChild(strip(m.id));
    if (m.tools && m.tools.length) box.appendChild(tools(m));
    for (const kind of ["error", "status", "foot"]) {
      if (!m[kind]) continue;
      const line = document.createElement("div");
      line.className = kind;
      line.textContent = m[kind];
      box.appendChild(line);
    }
    if (m.retry) {
      const again = document.createElement("button");
      again.textContent = "もう一度";
      again.addEventListener("click", () => tell({ kind: "retry" }));
      box.appendChild(again);
    }
    for (const link of box.querySelectorAll("a[data-note]")) {
      link.addEventListener("click", () => tell({ kind: "page", note: link.dataset.note, page: link.dataset.page }));
    }
    return box;
  }

  // A formula in a line that is wider than the line scrolls by itself (it breaks at its signs, so
  // only one with a long part in it is too wide).
  function fit(box) {
    for (const formula of box.querySelectorAll(".words .katex")) {
      if (formula.closest(".katex-display")) continue;
      formula.classList.remove("wide");
      const line = formula.closest("p, .body, .words");
      if (!line) continue;
      const most = line.clientWidth;
      if ([...formula.querySelectorAll(".katex-base, .base")].some((part) => part.offsetWidth > most)) formula.classList.add("wide");
    }
  }

  let shown = [], messagesNow = [];

  const isAtEnd = () => {
    const page = document.scrollingElement;
    return page.scrollHeight - page.scrollTop - window.innerHeight < 60;
  };
  const toEnd = () => window.scrollTo(0, document.scrollingElement.scrollHeight);

  // The whole conversation; only what is different is made again. `end`: to the bottom.
  function show(messages, end) {
    const list = document.getElementById("list");
    const atEnd = end || isAtEnd();
    messagesNow = messages;
    messages.forEach((m, i) => {
      const key = JSON.stringify(m);
      if (shown[i] === key) return;
      const box = build(m);
      if (list.children[i]) list.replaceChild(box, list.children[i]); else list.appendChild(box);
      fit(box);
      shown[i] = key;
    });
    while (list.children.length > messages.length) list.removeChild(list.lastChild);
    shown.length = messages.length;
    if (atEnd) toEnd();
  }

  // One small picture is there: put in its answer's row.
  function picture(id, n, p) {
    (pictures[id] = pictures[id] || {})[n] = p;
    const at = messagesNow.findIndex((m) => m.id === id);
    const box = at < 0 ? null : document.getElementById("list").children[at];
    if (!box) return;
    const atEnd = isAtEnd(), old = box.querySelector(".pictures"), row = strip(id);
    if (old) {
      const x = old.scrollLeft;
      old.replaceWith(row);
      row.scrollLeft = x;
    } else {
      const words = box.querySelector(".words");
      if (words) words.after(row); else box.prepend(row);
    }
    if (atEnd) toEnd();
  }

  // The buttons' icons: { name: data address }.
  function icons(all) {
    for (const [name, address] of Object.entries(all)) {
      document.documentElement.style.setProperty("--icon-" + name, `url("${address}")`);
    }
  }

  if (typeof window !== "undefined") {
    const again = () => fit(document.getElementById("list"));
    window.addEventListener("resize", again);
    // (The formulas' own letters come a moment after the first formula.)
    document.fonts?.addEventListener("loadingdone", again);
  }

  return { show, render, picture, icons };
})();

if (typeof module !== "undefined") module.exports = AIChat;

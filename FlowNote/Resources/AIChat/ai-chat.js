// The chat's page (AIChatWebView). The AI's words are never put in as HTML: they are escaped, and
// only paragraphs, bold, lists, tables, quotes, code, line breaks (<br>), links to pages and
// formulas ($…$, $$…$$, drawn by KaTeX) are built.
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

  function lineEnd(text, from) {
    const end = text.indexOf("\n", from);
    return end < 0 ? text.length : end;
  }

  // Takes the formulas and `code` out, a mark left in each one's place (nothing in them counts as
  // anything else). Still arriving: from a formula not closed yet on, nothing is shown.
  function takeFormulas(text, arriving, kept) {
    let out = "", i = 0;
    while (i < text.length) {
      const c = text[i];
      if (c === "\\" && text[i + 1] === "$") { out += "$"; i += 2; continue; }
      if (c === "`") {
        let from = i;
        while (text[from] === "`") from += 1;
        const ticks = from - i, line = lineEnd(text, i);
        // To as many ` again, on the same line.
        let end = from, run = 0;
        while (end < line && run !== ticks) {
          end += run;
          while (end < line && text[end] !== "`") end += 1;
          for (run = 0; end + run < line && text[end + run] === "`";) run += 1;
        }
        if (end < line) {
          const code = text.slice(from, end);
          kept.push("<code>" + links(escape(code.trim())) + "</code>");
          out += OPEN + (kept.length - 1) + CLOSE;
          i = end + ticks;
        } else {
          if (!(arriving && line === text.length && ticks === 1)) out += "`".repeat(ticks);
          i = from;
        }
        continue;
      }
      if (c !== "$") { out += c; i += 1; continue; }
      // (In a table's row a formula ends in that row.)
      const before = text.slice(text.lastIndexOf("\n", i) + 1, i);
      const rowEnd = /^[\s>]*\|/.test(before) ? lineEnd(text, i) : -1;
      const display = text[i + 1] === "$";
      const start = i + (display ? 2 : 1);
      let end = -1;
      if (display) {
        end = text.indexOf("$$", start);
        if (rowEnd >= 0 && end > rowEnd) end = -1;
        if (end < 0 && arriving && (rowEnd < 0 || rowEnd === text.length)) return out + "…";
      } else {
        let limit = rowEnd < 0 ? text.indexOf("\n\n", start) : rowEnd < text.length ? rowEnd : -1;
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
      let tex = text.slice(start, end);
      if (/^\s{0,3}>/.test(before)) tex = tex.replace(/\n[ \t]*>/g, "\n");
      kept.push(formula(tex.trim(), display));
      out += OPEN + (kept.length - 1) + CLOSE;
      i = end + (display ? 2 : 1);
    }
    return out;
  }

  const LINK = "\\[(?:[^\\[\\]]|\\[[^\\[\\]]*\\])+\\]\\(page:[0-9A-Fa-f-]{36}:[0-9A-Fa-f-]{36}\\)";

  // In escaped words.
  function links(s) {
    return s.replace(/\[((?:[^\[\]]|\[[^\[\]]*\])+)\]\(page:([0-9A-Fa-f-]{36}):([0-9A-Fa-f-]{36})\)/g,
      (_, label, note, page) => `<a role="link" data-note="${note}" data-page="${page}">${label}</a>`);
  }

  function inline(text) {
    return links(escape(text)).replace(/&#60;br\s*\/?&#62;/gi, "<br>")
      .replace(/\*\*(?=\S)(.+?)\*\*/g, "<strong>$1</strong>");
  }

  // A table's line in its cells; null: there is no | in it. (\| is a letter; one in a link's words
  // does not part them.)
  function cells(line) {
    if (!line.includes("|")) return null;
    const parts = [""];
    let bars = 0;
    for (const [piece] of line.trim().matchAll(new RegExp("\\\\\\||" + LINK + "|[\\s\\S]", "g"))) {
      if (piece === "|") { bars += 1; parts.push(""); } else parts[parts.length - 1] += piece === "\\|" ? "|" : piece;
    }
    if (!bars) return null;
    if (!parts[0].trim()) parts.shift();
    if (parts.length > 1 && !parts[parts.length - 1].trim()) parts.pop();
    return parts.map((part) => part.trim());
  }

  // The line under a table's head: how each column is set; null: it is none.
  function columns(line) {
    if (line === undefined || !/^[\s|:-]+$/.test(line)) return null;
    const parts = cells(line);
    if (!parts || !parts.every((part) => /^:?-+:?$/.test(part))) return null;
    return parts.map((part) => (part.endsWith(":") ? (part.startsWith(":") ? "middle" : "right") : ""));
  }

  function row(parts, sides, tag, kept) {
    const all = sides.map((side, n) => {
      // (\| in code, as outside it.)
      const words = (parts[n] || "").replace(/\uE000(\d+)\uE001/g, (mark, k) => {
        if ((kept[+k] || "").startsWith("<code>")) kept[+k] = kept[+k].replace(/\\\|/g, "|");
        return mark;
      });
      return `<${tag}${side ? ` class="${side}"` : ""}>${inline(words)}</${tag}>`;
    });
    return "<tr>" + all.join("") + "</tr>";
  }

  const QUOTE = /^\s{0,3}>\s?/;
  const HEADING = /^\s{0,3}#{1,6}\s+(.*?)\s*#*$/;

  function listItem(line) {
    const item = /^(\s*)(?:([-*+•・])\s*(?!\*)|(\d{1,3})[.)．]\s+)(.*)$/.exec(line);
    return item && (item[3] || item[2] === "・" || item[2] === "•" || /^\s*[-*+]\s/.test(line)) ? item : null;
  }

  // Lines, their formulas taken out, as HTML. `arriving`: the last line may not be whole yet.
  function blocks(lines, arriving, kept, depth) {
    const html = [], last = lines.length - 1;
    let paragraph = [], list = null;
    const endParagraph = () => {
      if (paragraph.length) html.push("<p>" + paragraph.map(inline).join("<br>") + "</p>");
      paragraph = [];
    };
    const endList = () => {
      if (list) html.push('<div class="list">' + list.join("") + "</div>");
      list = null;
    };
    for (let i = 0; i <= last; i++) {
      const line = lines[i];
      const item = listItem(line), heading = HEADING.exec(line);
      if (QUOTE.test(line) && depth < 5) {
        endParagraph(); endList();
        const inside = [];
        while (i <= last && QUOTE.test(lines[i])) inside.push(lines[i++].replace(QUOTE, ""));
        i -= 1;
        html.push("<blockquote>" + blocks(inside, arriving && i === last, kept, depth + 1) + "</blockquote>");
        continue;
      }
      const head = item || heading ? null : cells(line);
      if (head) {
        const sides = columns(lines[i + 1]);
        if (sides && sides.length === head.length) {
          endParagraph(); endList();
          const rows = [], barFirst = /^\s*\|/.test(line);
          for (i += 2; i <= last; i++) {
            const next = lines[i], parts = cells(next);
            // (A row is added when it is whole.)
            if (arriving && i === last && (parts || !barFirst && next.trim())) continue;
            if (!parts || !/^\s*\|/.test(next) && (listItem(next) || HEADING.test(next) || QUOTE.test(next))) break;
            rows.push(row(parts, sides, "td", kept));
          }
          i -= 1;
          html.push('<div class="table"><table><thead>' + row(head, sides, "th", kept) + "</thead><tbody>" + rows.join("") + "</tbody></table></div>");
          continue;
        }
        // Perhaps a table's head: not shown before the next line tells.
        if (arriving && (i === last || i + 1 === last && /^[\s|:-]*$/.test(lines[last]))) break;
      }
      if (item) {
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
        list[list.length - 1] = list[list.length - 1].replace(/<\/span><\/div>$/, () => "<br>" + inline(line.trim()) + "</span></div>");
      } else {
        endList();
        paragraph.push(line);
      }
    }
    endParagraph(); endList();
    return html.join("");
  }

  function render(raw, arriving) {
    const kept = [];
    let text = raw.replace(/[\uE000\uE001]/g, "").replace(/\r\n?/g, "\n");
    text = takeFormulas(text, arriving, kept);
    // A link still arriving: its words only.
    if (arriving) text = text.replace(/\[([^\[\]\n]*)(\]\([^)\n]*)?$/, "$1");
    return blocks(text.split("\n"), arriving, kept, 0).replace(/\uE000(\d+)\uE001/g, (_, n) => kept[+n] || "");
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

  // Where the pages an answer names are, by the answer's id (the app's own, not the AI's words):
  // { line: [node…] } (one note) or { tree: [node…] }; a node: { name, pages (a note's), inside }.
  const found = {};

  function element(tag, name, text) {
    const made = document.createElement(tag);
    if (name) made.className = name;
    if (text !== undefined) made.textContent = text;
    return made;
  }

  // A folder's or a note's name, a note's pages after it.
  function named(node) {
    const words = element("span", "named");
    words.append(element("i", node.pages ? "note" : "folder"), node.name);
    (node.pages || []).forEach((p, n) => {
      words.append(n ? "・" : "　");
      const link = element("a", "", p.number);
      link.setAttribute("role", "link");
      link.addEventListener("click", () => tell({ kind: "page", note: p.note, page: p.page }));
      words.append(link);
    });
    return words;
  }

  function branch(nodes) {
    const list = element("ul");
    for (const node of nodes) {
      const item = element("li");
      item.append(named(node));
      if (node.inside) item.append(branch(node.inside));
      list.append(item);
    }
    return list;
  }

  const depth = (nodes) => 1 + Math.max(0, ...nodes.map((node) => (node.inside ? depth(node.inside) : 0)));

  function whereabouts(id) {
    const box = element("div", "places"), all = found[id];
    box.append(element("div", "title", "場所"));
    if (all.line) {
      const line = element("div", "line");
      all.line.forEach((node, n) => {
        if (n) line.append(" › ");
        line.append(named(node));
      });
      box.append(line);
    } else {
      const tree = branch(all.tree);
      // (Many folders deep: narrower steps, so there is room for the names.)
      tree.style.setProperty("--step", `min(20px, ${40 / depth(all.tree)}vw)`);
      box.append(tree);
    }
    return box;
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
    if (m.id && found[m.id]) box.appendChild(whereabouts(m.id));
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
    for (const link of box.querySelectorAll(".words a[data-note]")) {
      link.addEventListener("click", () => tell({ kind: "page", note: link.dataset.note, page: link.dataset.page }));
    }
    return box;
  }

  // A formula in a line that is wider than the line scrolls by itself (it breaks at its signs, so
  // only one with a long part in it is too wide).
  function fit(box) {
    for (const formula of box.querySelectorAll(".words .katex")) {
      // (In a table: the table scrolls.)
      if (formula.closest(".katex-display, .table")) continue;
      formula.classList.remove("wide");
      const line = formula.closest("p, .body, .words");
      if (!line) continue;
      const most = line.clientWidth;
      if ([...formula.querySelectorAll(".katex-base, .base")].some((part) => part.offsetWidth > most)) formula.classList.add("wide");
    }
    // A table's columns get no narrower than some six letters (or what is in them): with too many
    // for the line, that table scrolls.
    for (const table of box.querySelectorAll(".table table")) {
      const heads = [...table.querySelectorAll("th")];
      heads.forEach((head) => { head.style.minWidth = ""; });
      table.classList.add("measured");
      const widths = heads.map((head) => head.getBoundingClientRect().width);
      table.classList.remove("measured");
      heads.forEach((head, n) => { head.style.minWidth = Math.min(Math.ceil(widths[n]), 110) + "px"; });
    }
  }

  let shown = [], messagesNow = [];
  // Just opened (or asked), nothing touched yet: what comes late does not take it off the bottom.
  let opening = 0;

  const isAtEnd = () => {
    const page = document.scrollingElement;
    return page.scrollHeight - page.scrollTop - window.innerHeight < 60;
  };
  const toEnd = () => window.scrollTo(0, document.scrollingElement.scrollHeight);

  // The whole conversation; only what is different is made again. `end`: to the bottom.
  function show(messages, end) {
    const list = document.getElementById("list");
    const atEnd = end || isAtEnd();
    if (end) opening = Date.now();
    messagesNow = messages;
    messages.forEach((m, i) => {
      const key = JSON.stringify(m);
      if (shown[i] === key) return;
      const box = build(m);
      // (Tables stay scrolled as they are while more arrives.)
      const old = list.children[i];
      const scrolled = old ? [...old.querySelectorAll(".table")].map((table) => table.scrollLeft) : [];
      if (old) list.replaceChild(box, old); else list.appendChild(box);
      fit(box);
      box.querySelectorAll(".table").forEach((table, n) => { if (scrolled[n]) table.scrollLeft = scrolled[n]; });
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

  // Where an answer's pages are is known (null: nowhere any more): under its words and pictures.
  // What is being read stays where it is on the screen.
  function places(id, all) {
    if (JSON.stringify(found[id] || null) === JSON.stringify(all)) return;
    if (all) found[id] = all; else delete found[id];
    const at = messagesNow.findIndex((m) => m.id === id);
    const box = at < 0 ? null : document.getElementById("list").children[at];
    if (!box) return;
    const page = document.scrollingElement, stays = Date.now() - opening < 700 && isAtEnd();
    const old = box.querySelector(".places"), before = box.querySelector(".pictures") || box.querySelector(".words");
    const top = old ? old.getBoundingClientRect().top : before ? before.getBoundingClientRect().bottom : 0;
    const height = page.scrollHeight, y = page.scrollTop;
    if (old) old.remove();
    if (all) { if (before) before.after(whereabouts(id)); else box.prepend(whereabouts(id)); }
    if (stays) toEnd(); else if (top < 0) window.scrollTo(0, y + page.scrollHeight - height);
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
    window.addEventListener("pointerdown", () => { opening = 0; }, true);
    window.addEventListener("wheel", () => { opening = 0; }, { passive: true });
    // (The formulas' own letters come a moment after the first formula.)
    document.fonts?.addEventListener("loadingdone", again);
  }

  return { show, render, picture, places, icons };
})();

if (typeof module !== "undefined") module.exports = AIChat;

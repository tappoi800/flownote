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

  function build(m) {
    const box = document.createElement("div");
    box.className = "message " + (m.role === "user" ? "user" : "ai");
    if (m.text) {
      const words = document.createElement("div");
      words.className = "words";
      if (m.role === "user") words.textContent = m.text; else words.innerHTML = render(m.text, m.arriving === true);
      box.appendChild(words);
    }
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

  let shown = [];

  // The whole conversation; only what is different is made again. `end`: to the bottom.
  function show(messages, end) {
    const list = document.getElementById("list");
    const page = document.scrollingElement;
    const atEnd = end || page.scrollHeight - page.scrollTop - window.innerHeight < 60;
    messages.forEach((m, i) => {
      const key = JSON.stringify(m);
      if (shown[i] === key) return;
      const box = build(m);
      if (list.children[i]) list.replaceChild(box, list.children[i]); else list.appendChild(box);
      shown[i] = key;
    });
    while (list.children.length > messages.length) list.removeChild(list.lastChild);
    shown.length = messages.length;
    if (atEnd) window.scrollTo(0, page.scrollHeight);
  }

  return { show, render };
})();

if (typeof module !== "undefined") module.exports = AIChat;

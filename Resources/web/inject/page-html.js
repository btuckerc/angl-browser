// Function body run once in angl's isolated world (PageReader.swift): the page as the reader sees it, for
// the Markdown tool. That tool gets no CSS, so what is hidden is left out here and what CSS turned
// into a block becomes one. Form contents are never read.
const limit = 16 << 20, deadline = performance.now() + 3000;
const kept = new Set(["id", "class", "role", "href", "alt", "title", "colspan", "rowspan", "scope", "lang", "dir", "start", "reversed",
  "open", "datetime", "aria-hidden", "aria-label", "data-lang", "data-language"]);
const skipped = new Set(["style", "noscript", "template", "head", "link", "meta", "object", "embed", "canvas", "svg", "iframe",
  "video", "audio", "textarea", "select", "datalist", "source", "track"]);
const empty = new Set(["br", "hr", "img", "input", "wbr"]);
// Elements that are part of a line until CSS says otherwise; so is any custom element.
const inlines = new Set(["span", "font", "a", "abbr", "b", "bdi", "cite", "code", "em", "i", "label", "mark", "small", "strong", "time", "u"]);
const replaced = { "&": "&amp;", "<": "&lt;", '"': "&quot;" };
const escape = (s) => s.replace(/[&<"]/g, (c) => replaced[c]);
const out = [];
let size = 0, visited = 0;
const put = (s) => {
  size += s.length;
  if (size > limit) throw new Error("page too large");
  out.push(s);
};

// Markdown can only spell a formula as TeX. For the reader each leaves a mark no page can guess, and reader.js
// puts the formula there. MathJax 2 keeps the source in a script after what it drew.
const formulas = [], spelled = new Set();
const mark = `${Math.random().toString(36).slice(2)}:`;
const formula = (math, tex, display) => {
  const sign = display ? "$$" : "$";
  formulas.push({ math, tex: sign + tex.trim() + sign });
  const text = `${mark}${formulas.length - 1}`;
  put(display ? `<p>${text}</p>` : text);
};
const texOf = (math) => math.querySelector('annotation[encoding="application/x-tex"]')?.textContent || math.getAttribute("alttext") || math.textContent;
const drawn = "mjx-container, .katex, .mwe-math-element, .MathJax, .MathJax_Display, .MathJax_SVG, .MathJax_CHTML";
// Everything a formula stands in, so that asking is cheap.
const holders = new Map();
const holdsMath = (node) => {
  const root = node.getRootNode();
  let set = holders.get(root);
  if (!set) {
    holders.set(root, set = new Set());
    for (const math of root.querySelectorAll?.("math") ?? []) for (let up = math.parentElement; up && !set.has(up); up = up.parentElement) set.add(up);
  }
  return set.has(node);
};

const imageOf = (el) => {
  const lazy = el.dataset?.src || el.dataset?.original || "";
  const src = el.currentSrc || el.getAttribute("src") || "";
  // A one-pixel image is a tracker or a placeholder for one that loads on scroll.
  if (/^(data:|$)/.test(src) || (el.complete && el.naturalWidth === 1)) return /^data:/.test(lazy) ? "" : lazy;
  return src.startsWith("blob:") ? "" : src;
};

// Bars, banners and side columns that stay put while the page scrolls, unless the article is in there.
const width = innerWidth * .6, height = innerHeight * .4;
const floats = (node, tag) => !/^(t[hdr]|thead|h\d|main|article)$/.test(tag) && (node.offsetWidth < width || node.offsetHeight < height) &&
  !node.querySelector("main, article, [role=main]");
const blocks = "p, h1, h2, h3, h4, h5, h6, ul, ol, table, pre, blockquote, main, article";
const permalink = (node) => node.getAttribute("href")?.includes("#") && /^[#¶§🔗\s]*$/u.test(node.textContent) && !node.querySelector("img");

// at.live: the node is laid out, so ask for its style. at.pre: in a <pre>. at.lines: its line feeds show. at.link: in a link.
// at.line: in a box that stands in a line of text, so what CSS stacks in it is still a part of that line.
const walk = (node, at) => {
  if ((++visited & 1023) === 0 && performance.now() > deadline) throw new Error("page too slow");
  if (node.nodeType === Node.TEXT_NODE) {
    if (at.mute) return;
    let data = node.data;
    if (node === range?.endContainer) data = data.slice(0, range.endOffset);
    if (node === range?.startContainer) data = data.slice(range.startOffset);
    data = escape(data);
    put(at.lines && !at.pre ? data.replace(/\n/g, "<br>") : data);
    return;
  }
  if (node.nodeType !== Node.ELEMENT_NODE) return;
  let tag = node.localName;
  if (tag === "script") {
    if (!/^math\/tex/.test(node.type)) return;
    const display = /mode=display/.test(node.type);
    if (!forReader) put(`<script type="${display ? "math/tex; mode=display" : "math/tex"}">${node.textContent.replace(/<\//g, "")}</script>`);
    else if (!spelled.has(node.id)) formula(null, node.textContent, display);
    return;
  }
  if (skipped.has(tag)) return;
  if (forReader && (tag === "math" || holdsMath(node) && node.matches(drawn))) {
    const math = tag === "math" ? node : node.querySelector("math");
    formula(math, texOf(math), math.getAttribute("display") === "block");
    if (/\bMathJax/.test(node.className)) {
      const id = node.id || node.querySelector('[id^="MathJax-Element"]')?.id;
      spelled.add(id?.match(/^MathJax-Element-\d+/)?.[0]);
    }
    return;
  }
  if (tag === "math") return put(node.outerHTML);
  // The extractor takes MathJax's classes for a drawing without its source.
  if (tag === "mjx-container" && holdsMath(node)) return put(node.querySelector("math").outerHTML);
  if (tag === "input" && node.type !== "checkbox") return;
  // An editor in a form holds a draft, not the article.
  if (!range && node.isContentEditable && (/(^|\s)textbox(\s|$)/i.test(node.getAttribute("role")) || node.closest("form"))) return;
  if (tag === "a") {
    if (!at.link && permalink(node)) return;
    at = { ...at, link: true };
  }
  const next = { ...at };
  let block = false;
  if (at.live) {
    const style = getComputedStyle(node), display = style.display, position = style.position;
    if (display === "none" || style.contentVisibility === "hidden") return;
    if (position === "absolute" && node.offsetWidth <= 1 && node.offsetHeight <= 1 && style.overflowX !== "visible" && !holdsMath(node)) return;
    if (at.main && (position === "fixed" || position === "sticky") && floats(node, tag)) return;
    next.mute = style.visibility !== "visible";
    next.lines = /^(pre|break-spaces)/.test(style.whiteSpace);
    if (!at.pre) {
      // Taking a box out of the flow makes it a block by name only.
      const inline = at.line || position === "absolute" || /^(inline|contents|ruby)/.test(display) &&
        !(tag === "div" && display.startsWith("inline-") && node.querySelector(blocks));
      if (inline) { if (tag === "div") tag = "span"; }
      else if (tag === "span" || tag === "font" || tag.includes("-")) tag = "div";
      else block = inlines.has(tag);
      next.line = at.line || inline && tag === "span" && display.startsWith("inline-");
      if ((at.line || position === "absolute") && !/^(inline|contents)/.test(display)) put(" ");
    }
  }
  if (tag === "pre") next.pre = true;
  let attributes = "";
  // A page behind a dialog is often aria-hidden as a whole, and still there to read.
  // In a selection, what is hidden from screen readers only was selected too. A formula's drawing repeats its source.
  const seen = node.hasAttribute("aria-hidden") && (range ? !node.closest(drawn) : node.querySelector(blocks));
  for (const { name, value } of node.attributes) if (kept.has(name) && !(name === "aria-hidden" && seen)) attributes += ` ${name}="${escape(value)}"`;
  if (tag === "img") {
    if (next.mute) return;
    const src = imageOf(node);
    if (!src) return;
    attributes += ` src="${escape(src)}"`;
  }
  if (tag === "input") attributes += ` type="checkbox"${node.checked ? " checked" : ""}`;
  if (tag === "li" && node.hasAttribute("value")) attributes += ` value="${node.value}"`;
  // What a closed <details> holds is part of the article, but has no layout to ask about.
  if (tag === "details" && !node.open && !range) { next.live = false; attributes += " open"; }
  if (block) put("<div>");
  put(`<${tag}${attributes}>`);
  if (empty.has(tag)) return;
  if (tag === "pre") put("\n"); // the parser drops the first one
  const assigned = tag === "slot" ? node.assignedNodes({ flatten: true }) : null;
  for (const child of within(node, assigned?.length ? assigned : (node.shadowRoot ?? node).childNodes)) {
    // Nobody saw what a closed <details> holds, so nobody selected it.
    if (range && tag === "details" && !node.open && child.localName !== "summary") continue;
    walk(child, next);
  }
  put(`</${tag}>`);
  if (block) put("</div>");
};

const reader = globalThis.__anglReader;
const range = (() => {
  if (!selection) return null;
  const s = getSelection();
  if (s.type !== "Range") return null;
  // A selection in a shadow tree shows only to who names the tree.
  const roots = [];
  const find = (root) => { for (const el of root.querySelectorAll("*")) if (el.shadowRoot) { roots.push(el.shadowRoot); find(el.shadowRoot); } };
  find(document);
  let shown;
  // macOS 15 began with the older of the two ways to do so.
  try { shown = s.getComposedRanges({ shadowRoots: roots })[0]; } catch { shown = s.getComposedRanges(...roots)[0]; }
  const range = document.createRange();
  for (const ends of [shown, s.getRangeAt(0)]) {
    if (!ends) continue;
    range.setStart(ends.startContainer, ends.startOffset);
    range.setEnd(ends.endContainer, ends.endOffset);
    if (!range.collapsed) return range;
  }
  // Rather nothing than a whole page that nobody selected.
  throw new Error("selection out of reach");
})();
// The nodes the selection's two ends stand in. Only there can a child lie outside of it.
const around = (node) => { const all = new Set(); for (; node; node = node.parentNode) all.add(node); return all; };
const starts = around(range?.startContainer), ends = around(range?.endContainer);
const within = (node, children) => {
  if (!range || !starts.has(node) && !ends.has(node) && node.localName !== "slot") return children;
  const list = [...children];
  const first = node === range.startContainer ? range.startOffset : Math.max(0, list.findIndex((child) => starts.has(child)));
  const last = node === range.endContainer ? range.endOffset : list.findIndex((child) => ends.has(child)) + 1 || list.length;
  return list.slice(first, last);
};
// reader.js shows an article only in the document it came from, wherever the tab went meanwhile.
const token = globalThis.__anglDocument ??= Math.random().toString(36);
const page = { token, url: document.baseURI, title: typeof document.title === "string" ? document.title.trim() : "", lang: document.documentElement.lang,
  dir: getComputedStyle(document.documentElement).direction };
if (range) {
  let common = range.commonAncestorContainer;
  if (common.nodeType === Node.TEXT_NODE) common = common.parentNode;
  // Items, rows and lines of code mean nothing without what they stand in.
  const context = common.closest?.("pre") ? ["pre"]
    : { ul: ["ul"], ol: ["ol"], dl: ["dl"], table: ["table"], thead: ["table"], tbody: ["table"], tfoot: ["table"], tr: ["table", "tr"] }[common.localName] ?? [];
  for (const tag of context) put(`<${tag}>`);
  const lines = common.nodeType === Node.ELEMENT_NODE && /^(pre|break-spaces)/.test(getComputedStyle(common).whiteSpace);
  for (const child of within(common, common.childNodes)) walk(child, { live: true, pre: context[0] === "pre", lines });
  for (const tag of context.reverse()) put(`</${tag}>`);
  return { ...page, html: out.join(""), selection: true };
}
if (reader) return { ...page, markdown: reader.tex(reader.markdown) };
if (document.contentType.startsWith("text/") && /\.(md|markdown)$/i.test(location.pathname) && !/html/.test(document.contentType)) {
  const markdown = document.body.textContent;
  if (markdown.length > limit) throw new Error("page too large");
  return { ...page, title: "", markdown, file: true };
}
if (document.body) walk(document.body, { live: true, main: true });
if (forReader) globalThis.__anglFormulas = { mark, formulas };
return { ...page, html: out.join("") };

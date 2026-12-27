// Function body run in angl's isolated world (PageReader.swift). Shows `html` (made from Markdown by the
// Blood tools) instead of the page. The page's own content stays where it is, undisplayed, so find,
// print, zoom and scrolling work on the article. Answers true, or why not.
const { mark, formulas } = globalThis.__anglFormulas ?? { formulas: [] };
delete globalThis.__anglFormulas;
if (token !== globalThis.__anglDocument) return "";
globalThis.__anglReader?.close();
// A modal dialog takes every click, whether it shows or not.
if (document.querySelector("dialog:modal")) return "Close the page's dialog first";

// The article comes from the page, so nothing in it is trusted: only these tags and attributes are made.
const allowed = { a: ["href", "title"], img: ["src", "alt", "title"], th: ["align"], td: ["align"], ol: ["start"] };
for (const tag of ["h1", "h2", "h3", "h4", "h5", "h6", "p", "ul", "li", "blockquote", "pre", "code", "em", "strong", "del", "sub", "sup",
  "kbd", "br", "hr", "table", "thead", "tbody", "tr"]) allowed[tag] = [];
const dropped = new Set(["script", "style", "iframe", "object", "embed", "template", "svg", "math", "noscript", "title", "textarea"]);
const protocols = new Set(["http:", "https:", "mailto:", location.protocol]);
const safe = (value) => {
  try { return protocols.has(new URL(value, document.baseURI).protocol); } catch { return false; }
};
const mathTags = new Set(("math maction menclose merror mfenced mfrac mi mmultiscripts mn mo mover mpadded mphantom mprescripts mroot mrow ms " +
  "mspace msqrt mstyle msub msubsup msup mtable mtd mtext mtr munder munderover none semantics").split(" "));
const mathAttributes = new Set(("accent accentunder close columnalign columnspacing columnspan dir display displaystyle fence largeop " +
  "linethickness lspace mathvariant maxsize minsize movablelimits notation open rowalign rowspacing rowspan rspace scriptlevel separator " +
  "stretchy symmetric width").split(" "));
const copyMath = (from) => {
  const el = document.createElementNS("http://www.w3.org/1998/Math/MathML", from.localName);
  // Hundreds of formulas are thousands of elements: make no attribute, list or text object that isn't needed.
  for (const name of from.getAttributeNames()) if (mathAttributes.has(name)) el.setAttribute(name, from.getAttribute(name));
  if (!from.firstElementChild) { el.textContent = from.textContent; return el; }
  for (let node = from.firstChild; node; node = node.nextSibling) {
    if (node.nodeType === Node.TEXT_NODE) el.append(node.data);
    else if (mathTags.has(node.localName)) el.appendChild(copyMath(node));
  }
  return el;
};
const withFormulas = (text) => text.split(mark).flatMap((part, i) => {
  if (i === 0) return part;
  const end = part.indexOf(""), { math, tex } = formulas[part.slice(0, end)] ?? { tex: "" };
  return [math ? copyMath(math) : tex, part.slice(end + 1)];
});
let length = 0;
const copy = (from, to) => {
  for (const node of from.childNodes) {
    if (node.nodeType === Node.TEXT_NODE) {
      length += node.data.trim().length;
      if (mark && node.data.includes(mark)) for (const part of withFormulas(node.data)) to.append(part); else to.append(node.data);
      continue;
    }
    if (node.nodeType !== Node.ELEMENT_NODE || dropped.has(node.localName)) continue;
    if (node.localName === "input") { to.append(node.checked ? "☑ " : "☐ "); continue; }
    const attributes = allowed[node.localName];
    if (!attributes) { copy(node, to); continue; }
    // An <img> loads as soon as it has an address, and a text file asked nobody for its pictures: they are links.
    if (file && node.localName === "img") {
      const src = node.getAttribute("src"), link = document.createElement(node.closest("a") || !src || !safe(src) ? "span" : "a");
      if (link.localName === "a") link.href = src;
      link.textContent = node.getAttribute("alt") || "Image";
      to.append(link);
      continue;
    }
    const el = document.createElement(node.localName);
    for (const name of attributes) {
      const value = node.getAttribute(name);
      if (value !== null && (name !== "href" && name !== "src" || safe(value))) el.setAttribute(name, value);
    }
    if (el.localName === "img") {
      if (!el.hasAttribute("src")) continue;
      el.loading = "lazy";
    }
    copy(node, el);
    // Permalink marks and icon links are empty by now.
    if (el.localName === "a" && !el.firstElementChild && !el.textContent.trim()) continue;
    to.append(el);
  }
};
const article = document.createElement("article");
copy(new DOMParser().parseFromString(html, "text/html").body, article);
if (length < minimum) return "No article on this page";
// "Tea - The Drinks Site" adds nothing to an article that opens with "Tea".
const first = article.querySelector("h1,h2")?.textContent.trim().toLowerCase();
if (title && !article.querySelector("h1") && !(first && title.toLowerCase().includes(first))) {
  const heading = document.createElement("h1");
  heading.textContent = title;
  article.prepend(heading);
}
if (lang) article.lang = lang;
article.dir = dir;

const host = document.createElement("angl-reader");
const root = host.attachShadow({ mode: "open" });
const sheet = new CSSStyleSheet();
sheet.replaceSync(css);
root.adoptedStyleSheets = [sheet];
const button = document.createElement("button");
button.textContent = "Show Original";
root.append(button, article);

// In a layer, !important wins over the page's own !important. The page is covered only while the reader is there.
const cover = new CSSStyleSheet();
cover.replaceSync(`@layer angl-reader {
  :root:has(> angl-reader) { all: revert !important; background: ${sheet.cssRules[0].style.getPropertyValue("--bg-base")} !important; }
  :root:has(> angl-reader) > body { display: none !important; } }`);
const position = [scrollX, scrollY];
const close = () => {
  cover.replaceSync("");
  host.remove();
  delete globalThis.__anglReader;
  removeEventListener("keydown", key, true);
  removeEventListener("popstate", close);
  scrollTo({ left: position[0], top: position[1], behavior: "instant" });
  document.adoptedStyleSheets = document.adoptedStyleSheets.filter((s) => s !== cover);
};
const key = (event) => {
  if (event.key !== "Escape" || event.isComposing) return;
  event.preventDefault();
  event.stopImmediatePropagation();
  close();
};
button.addEventListener("click", close);
article.addEventListener("click", (event) => {
  // A site's own router would take the click, change the address and leave this article standing.
  event.stopPropagation();
  const link = event.target.closest?.("a[href]");
  if (!link || !link.hash || link.href.split("#")[0] !== location.href.split("#")[0]) return;
  // Markdown keeps no ids: find the section by its heading, or show the place in the page itself.
  let target = null;
  try { target = document.getElementById(decodeURIComponent(link.hash.slice(1))); } catch {}
  const name = (target?.closest("h1,h2,h3,h4,h5,h6") ?? target?.querySelector("h1,h2,h3,h4,h5,h6") ?? target)?.textContent.trim();
  const heading = name && [...article.querySelectorAll("h1,h2,h3,h4,h5,h6")].find((h) => h.textContent.trim() === name);
  if (!heading) return close();
  event.preventDefault();
  heading.scrollIntoView({ block: "start", behavior: "instant" });
});
addEventListener("keydown", key, true);
addEventListener("popstate", close);
globalThis.__anglWatchLinks?.(root);

document.adoptedStyleSheets = [...document.adoptedStyleSheets, cover];
document.documentElement.append(host);
// The TeX of the formulas again, for Copy Page as Markdown.
const spelled = formulas.map((f) => f.tex);
const tex = (text) => mark ? text.split(mark).map((part, i) => i ? (spelled[part.slice(0, part.indexOf(""))] ?? "") + part.slice(part.indexOf("") + 1) : part).join("") : text;
globalThis.__anglReader = { root, markdown, tex, close };
// Styles set with !important on the elements themselves still win.
if (getComputedStyle(document.body).display !== "none" || /hidden|clip/.test(getComputedStyle(document.documentElement).overflowY)) { close(); return "Reader can't cover this page"; }
scrollTo({ left: 0, top: 0, behavior: "instant" });
return true;

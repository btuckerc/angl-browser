// Function body run in angl's isolated world (AgentShare.swift) for an agent that the user shares this tab with.
// Every run checks first that the document is still of the shared website, so no answer can be from another.
if (location.host.replace(/^www\./, "") !== site || (secure && location.protocol !== "https:")) return { off: location.host || "another page" };
const state = globalThis.__anglAgent ??= { refs: new Map(), numbers: new WeakMap(), secrets: new WeakSet() };
// References count on from document to document: e5 never means another thing later.
state.next = Math.max(state.next ?? 0, next);
const refOf = (el) => {
  let n = state.numbers.get(el);
  if (!n) { n = ++state.next; state.numbers.set(el, n); state.refs.set(n, new WeakRef(el)); }
  return `e${n}`;
};
const known = (ref) => {
  const el = state.refs.get(Number(/^e(\d+)$/.exec(ref)?.[1]))?.deref();
  return el?.isConnected ? el : null;
};
const fail = (error) => ({ error, next: state.next });
const squeeze = (text, most) => {
  const s = (text ?? "").slice(0, 20000).replace(/\s+/g, " ").trim();
  return s.length > most ? s.slice(0, most - 1) + "…" : s;
};
const parentOf = (el) => el.assignedSlot ?? el.parentElement ?? (el.parentNode instanceof ShadowRoot ? el.parentNode.host : null);

// What is in a form's fields is the user's: no field's content is ever told or shown, whatever the field is for.
const isField = (el) => el instanceof HTMLInputElement ? !/^(checkbox|radio|button|submit|reset|image)$/.test(el.type) : el instanceof HTMLTextAreaElement || el instanceof HTMLSelectElement;
// The text of a label, without that of fields in it.
const textOf = (node) => node.nodeType === Node.TEXT_NODE ? node.data : isField(node) ? " " : [...node.childNodes].map(textOf).join("");

// What only the user should put in, as far as names tell. A field that once hid its text stays so when the page shows it.
const secretWords = /name on.*card|card.?(holder|type)|cc.?(name|type)|card.?exp|cc.?exp|exp\w*.?(month|year|mm|yy)|passw|passcode|\botp\b|one.?time|2fa|mfa|verif\w*.?code|security.?code|\bpin\b|cvc|cvv|csc|card.?(num|no)|cc.?(num|exp|csc)|iban|\bssn\b|social.?sec/i;
// Read once per run: an element's own `labels` searches the whole document each time.
const labels = new Map();
const labelsOf = (el) => {
  const root = el.getRootNode();
  let found = labels.get(root);
  if (!found) {
    labels.set(root, found = new Map());
    for (const label of root.querySelectorAll?.("label") ?? []) if (label.control) found.set(label.control, [...(found.get(label.control) ?? []), label]);
  }
  return found.get(el) ?? [];
};
const labelOf = (el) => [(el.getAttribute("aria-labelledby") ?? "").split(/\s+/).map((id) => id && el.getRootNode().getElementById?.(id)).filter(Boolean).map(textOf).join(" "),
  labelsOf(el).map(textOf).join(" ")];
const secret = (el) => {
  if (!isField(el) || el.type === "file") return false;
  if (state.secrets.has(el)) return true;
  const words = [...["name", "id", "autocomplete", "aria-label", "placeholder", "title"].map((name) => el.getAttribute(name)), ...labelOf(el)].join(" ").replace(/([a-z])([A-Z])/g, "$1 $2").replace(/[\s_-]+/g, " ");
  const is = el.type === "password" || /password|one-time-code|\bcc-/i.test(el.getAttribute("autocomplete") ?? "") || secretWords.test(words);
  if (is) state.secrets.add(el);
  return is;
};

const roles = new Set(["button", "link", "checkbox", "radio", "switch", "tab", "menuitem", "menuitemcheckbox", "menuitemradio", "option", "combobox", "textbox", "searchbox", "slider", "treeitem"]);
const kindOf = (el, style) => {
  const tag = el.localName, role = el.getAttribute("role");
  if (tag === "input") return el.type === "hidden" ? null : ({ checkbox: "checkbox", radio: "radio", button: "button", submit: "button", reset: "button", image: "button", file: "file field" })[el.type] ?? "field";
  if (tag === "textarea") return "field";
  if (tag === "select") return "list";
  if (roles.has(role)) return role;
  if (tag === "a" && el.hasAttribute("href")) return "link";
  if (tag === "button" || tag === "summary") return "button";
  if (el.isContentEditable && !parentOf(el)?.isContentEditable) return "field";
  // Boxes that only a script makes clickable: the outermost one with the hand for a pointer.
  if (style.cursor === "pointer" && tag !== "label") { const up = parentOf(el); if (up && getComputedStyle(up).cursor !== "pointer") return "clickable"; }
  return null;
};
const nameOf = (el) => {
  const [by, label] = labelOf(el);
  return squeeze(el.getAttribute("aria-label") || by || label || el.getAttribute("placeholder") ||
    (/^(submit|button|reset)$/.test(el.type) && el.localName === "input" ? el.value : "") || (isField(el) ? "" : el.innerText) || el.querySelector?.("img[alt]")?.alt ||
    el.getAttribute("title") || el.getAttribute("alt") || el.getAttribute("name"), 160);
};
const describe = (el, kind) => {
  const parts = [kind, JSON.stringify(nameOf(el)), refOf(el)];
  if (kind === "link" && el.href) {
    const url = new URL(el.href, document.baseURI);
    parts.push("→ " + squeeze(url.origin === location.origin ? url.pathname + url.search + url.hash : url.origin, 120));
  }
  if (secret(el)) parts.push("(for the user to fill in)");
  else if (kind === "field" && isField(el)) parts.push(el.value ? "(filled in)" : "(empty)");
  else if (kind === "field") parts.push("= " + JSON.stringify(squeeze(el.innerText, 300)));
  else if (kind === "list") parts.push(`of ${JSON.stringify(Array.prototype.slice.call(el.options, 0, 30).map((o) => squeeze(o.label, 60)))}`);
  if (el.checked ?? el.getAttribute("aria-checked") === "true") parts.push("checked");
  for (const name of ["expanded", "selected", "pressed"]) if (el.getAttribute(`aria-${name}`) === "true") parts.push(name);
  if (el.disabled || el.getAttribute("aria-disabled") === "true") parts.push("disabled");
  return `[${parts.join(" ")}]`;
};

const skipped = new Set(["script", "style", "noscript", "template", "head", "link", "meta", "svg", "canvas", "object", "embed", "audio", "option"]);
const outline = () => {
  const lines = [], deadline = performance.now() + 3000;
  let line = "", size = 0, visited = 0, cut = false;
  const flush = (prefix = "") => {
    const text = line.replace(/\s+/g, " ").trim();
    line = "";
    if (!text || text === "|") return;
    size += text.length + prefix.length + 1;
    lines.push(prefix + text);
  };
  // What is long goes on in the next line.
  const add = (text) => {
    if (line.length + text.length > 2000 && line.trim()) flush();
    line += text;
  };
  const walk = (node) => {
    if (cut) return;
    if (size > 400000 || ((++visited & 255) === 0 && performance.now() > deadline)) { cut = true; return; }
    if (node.nodeType === Node.TEXT_NODE) {
      const { data } = node;
      for (let i = 0, end; i < data.length && size <= 400000; i = end) {
        end = i + 2000;
        const space = end < data.length ? data.slice(i, end).search(/\s\S*$/) : 0;
        if (space > 0) end = i + space;
        add(data.slice(i, end));
      }
      return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE) return;
    const tag = node.localName;
    if (skipped.has(tag)) return;
    const style = getComputedStyle(node);
    if (style.display === "none" || style.contentVisibility === "hidden") return;
    if (tag === "br") return flush();
    if (tag === "iframe" || tag === "frame") { add(" [embedded frame, not shared] "); return; }
    if (tag === "img") { if (style.visibility === "visible" && node.alt) add(` [image ${JSON.stringify(squeeze(node.alt, 120))}] `); return; }
    const kind = style.visibility === "visible" && kindOf(node, style);
    if (kind) {
      // Names read all the text within, which nested ones do over and over.
      if (performance.now() > deadline) { cut = true; return; }
      const holds = !/^(field|list|checkbox|radio|file field)$/.test(kind) && (node.querySelector("a[href],button,input,select,textarea") || node.innerText?.length > 160);
      if (!holds) { add(` ${describe(node, kind)} `); return; }
      add(` [${kind} ${refOf(node)}, with:] `);
    }
    const inline = /^(inline|contents|ruby)/.test(style.display), cell = style.display === "table-cell", heading = /^h[1-6]$/.test(tag);
    if (!inline && !cell) flush();
    const assigned = tag === "slot" ? node.assignedNodes({ flatten: true }) : [];
    if (style.visibility === "visible" || node.firstElementChild) {
      for (const child of assigned.length ? assigned : (node.shadowRoot ?? node).childNodes) if (child.nodeType !== Node.TEXT_NODE || style.visibility === "visible") walk(child);
    }
    if (cell) line += " | ";
    else if (heading) flush("#".repeat(Number(tag[1])) + " ");
    else if (!inline) flush(tag === "li" ? "- " : "");
  };
  for (const [n, ref] of state.refs) if (!ref.deref()) state.refs.delete(n);
  // Deeper than the stack goes is possible only for scripts.
  try { walk(document.documentElement); } catch (error) { if (!(error instanceof RangeError)) throw error; cut = true; }
  flush();
  if (cut) lines.push("(The page is longer than can be told here.)");
  return lines;
};
const look = () => {
  let focused = document.activeElement;
  while (focused?.shadowRoot?.activeElement) focused = focused.shadowRoot.activeElement;
  return { lines: outline(), title: squeeze(document.title, 200), url: location.href.slice(0, 2000), next: state.next,
    selection: focused && isField(focused) ? "" : squeeze(getSelection().toString(), 2000) };
};
// At rest: nothing has changed for a moment. Pages that never rest are told as they are.
const rest = () => new Promise((done) => {
  let quiet;
  const end = () => { observer.disconnect(); clearTimeout(quiet); clearTimeout(most); done(); };
  const again = () => { clearTimeout(quiet); quiet = setTimeout(end, 400); };
  const observer = new MutationObserver(again), most = setTimeout(end, 4000);
  observer.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
  again();
});

// Where a click or a form would take the tab, if that is not for an agent to do.
const leaves = (address, target) => {
  let url;
  try { url = new URL(address, document.baseURI); } catch { return null; }
  if (url.protocol === "javascript:") return null;
  if (!/^https?:$/.test(url.protocol)) return `That opens another app (${url.protocol}). Ask the user to do it.`;
  if (url.host.replace(/^www\./, "") !== site || (secure && url.protocol !== "https:")) return `That leads to ${url.host}, which the user did not share. Ask them.`;
  return target && !/^_(self|top|parent)$/i.test(target) ? `That opens another tab, which is not shared. Use navigate with ${url.pathname + url.search}` : null;
};
const submits = (form, by) => form && leaves(by?.getAttribute("formaction") || form.getAttribute("action") || location.href, by?.getAttribute("formtarget") || form.getAttribute("target"));
const show = (el) => el.animate?.([{ outline: "3px solid #e5484d", outlineOffset: "2px" }, { outline: "3px solid transparent", outlineOffset: "8px" }], { duration: 1200 });

if (op === "check") return { token: globalThis.__anglDocument ??= Math.random().toString(36) };
if (op === "look") return look();
if (op === "rest") { await rest(); return look(); }

if (op === "masks") {
  const rects = [];
  const find = (root) => {
    for (const el of root.querySelectorAll("*")) {
      if (/^(iframe|frame|object|embed)$/.test(el.localName) || isField(el)) {
        const r = el.getBoundingClientRect();
        if (r.width > 0 && r.height > 0 && r.bottom > 0 && r.top < innerHeight) rects.push([r.x, r.y, r.width, r.height].map(Math.round));
      }
      if (el.shadowRoot) find(el.shadowRoot);
    }
  };
  find(document);
  return { rects, width: innerWidth, scale: visualViewport.scale };
}

if (op === "scroll") {
  const page = document.scrollingElement;
  // Apps scroll a box in the page rather than the page.
  let box = page;
  if (page.scrollHeight <= page.clientHeight + 4) {
    for (let el = document.elementFromPoint(innerWidth / 2, innerHeight / 2); el; el = parentOf(el)) {
      if (el.scrollHeight > el.clientHeight + 4 && /auto|scroll/.test(getComputedStyle(el).overflowY)) { box = el; break; }
    }
  }
  const step = box.clientHeight * 0.85;
  box.scrollTo({ top: { down: box.scrollTop + step, up: box.scrollTop - step, top: 0, bottom: box.scrollHeight }[to] ?? box.scrollTop, behavior: "instant" });
  return { done: `Scrolled to ${Math.round(100 * box.scrollTop / Math.max(1, box.scrollHeight - box.clientHeight))} %` };
}

const el = known(ref);
if (!el) return fail(`There is no ${ref} on this page now. Look at the page again.`);
if (el.disabled || el.getAttribute("aria-disabled") === "true") return fail(`${ref} is disabled.`);
const style = getComputedStyle(el);
if (style.visibility !== "visible" || !el.getClientRects().length) return fail(`${ref} is hidden.`);
const label = squeeze(nameOf(el), 60) || ref;

if (op === "click") {
  if (secret(el)) return fail(`${ref} is for the user to fill in.`);
  if (el.type === "file") return fail("Only the user can choose a file.");
  const link = el.closest("a[href], area[href]");
  if (link?.hasAttribute("download")) return fail("That starts a download. Ask the user to do it.");
  const by = el.closest("button, input");
  const why = link ? leaves(link.href, link.getAttribute("target")) : /^(submit|image)$/.test(by?.type) && submits(by.form, by);
  if (why) return fail(why);
  el.scrollIntoView({ block: "center", inline: "nearest", behavior: "instant" });
  const box = el.getClientRects()[0], x = box.x + box.width / 2, y = box.y + box.height / 2;
  let hit = document.elementFromPoint(x, y);
  for (let within = hit; (within = within?.shadowRoot?.elementFromPoint(x, y)) && within !== hit;) hit = within;
  let up = hit;
  while (up && up !== el) up = parentOf(up);
  if (hit && !up && !el.contains(hit) && !labelsOf(el).some((l) => l.contains(hit))) return fail(`${ref} is covered by something else: ${(isField(hit) ? "" : squeeze(hit.innerText, 80)) || hit.localName}`);
  show(el);
  const at = { bubbles: true, cancelable: true, composed: true, view: window, clientX: x, clientY: y, button: 0 };
  for (const type of ["pointerover", "mouseover", "pointermove", "mousemove", "pointerdown", "mousedown", "pointerup", "mouseup"]) {
    const down = type.endsWith("down") ? 1 : 0;
    el.dispatchEvent(type.startsWith("pointer") ? new PointerEvent(type, { ...at, buttons: down, pointerId: 1, isPrimary: true, pointerType: "mouse" }) : new MouseEvent(type, { ...at, buttons: down, detail: 1 }));
  }
  // Answer before the page may be gone.
  setTimeout(() => { if (el.isConnected) el.click(); });
  return { done: `Clicked “${label}”` };
}

if (op === "fill") {
  if (secret(el)) return fail(`${ref} is for the user to fill in. Ask them to.`);
  if (el.readOnly) return fail(`${ref} can't be changed.`);
  const why = submit && submits(el.form);
  if (why) return fail(why);
  if (el instanceof HTMLSelectElement) {
    const wanted = text.trim().toLowerCase();
    const option = [...el.options].find((o) => o.label.trim().toLowerCase() === wanted || o.value.toLowerCase() === wanted);
    if (!option) return fail(`${ref} has no option ${JSON.stringify(squeeze(text, 80))}.`);
    el.value = option.value;
    option.selected = true;
  } else if (el instanceof HTMLTextAreaElement || el instanceof HTMLInputElement && !/^(checkbox|radio|file|button|submit|reset|image)$/.test(el.type)) {
    // Not focused: that would bring up angl's own login picker. Frameworks listen to the events.
    el.value = text;
    if (text && !el.value) return fail(`${ref} doesn't take ${JSON.stringify(squeeze(text, 80))}; it is of type ${el.type}.`);
  } else if (el.isContentEditable) {
    el.focus();
    getSelection().selectAllChildren(el);
    document.execCommand(text ? "insertText" : "delete", false, text);
  } else return fail(`${ref} is no field. Use click.`);
  show(el);
  if (!el.isContentEditable) {
    el.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, inputType: "insertReplacementText", data: text }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  }
  if (submit) {
    setTimeout(() => {
      const press = (type) => el.dispatchEvent(new KeyboardEvent(type, { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true }));
      const goes = press("keydown") && press("keypress");
      press("keyup");
      if (goes && el.form && el.isConnected && !(el instanceof HTMLTextAreaElement) && !submits(el.form)) el.form.requestSubmit();
    });
  }
  return { done: `Filled in “${label}”${submit ? " and pressed Return" : ""}` };
}
return fail("Unknown operation");

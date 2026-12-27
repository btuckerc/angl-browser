// Body of an async function in angl's world: lets the person point at one element of the page and
// resolves to a selector for it, or null. A layer over the page takes the pointer, so nothing on the
// page is clicked meanwhile. ↑ takes in more, ↓ less, ⎋ or a right-click stops.
window.__anglPick?.();
return await new Promise((resolve) => {
  const layer = document.createElement('div');
  layer.popover = 'manual';
  layer.style.cssText = 'all:initial!important;position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;'
    + 'z-index:2147483647!important;cursor:crosshair!important;background:transparent!important';
  const root = layer.attachShadow({ mode: 'closed' });
  const box = document.createElement('div');
  box.style.cssText = `position:fixed;box-sizing:border-box;pointer-events:none;border:2px solid ${accent};`
    + `background:color-mix(in srgb, ${accent} 22%, transparent);display:none`;
  root.append(box);
  let element = null;
  let narrower = [];

  const usable = (e) => e && e !== document.documentElement && e !== document.body && e !== layer && e.nodeType === 1;
  const draw = () => {
    if (!usable(element)) { box.style.display = 'none'; return; }
    const r = element.getBoundingClientRect();
    Object.assign(box.style, { display: 'block', left: `${r.left}px`, top: `${r.top}px`, width: `${r.width}px`, height: `${r.height}px` });
  };
  const at = (x, y) => {
    layer.style.setProperty('pointer-events', 'none', 'important');
    const found = document.elementFromPoint(x, y);
    layer.style.removeProperty('pointer-events');
    if (found === element || narrower[0] === found) return;
    element = usable(found) ? found : null;
    narrower = [];
    draw();
  };

  // Names a person wrote survive the site's next build; generated ones don't.
  const plain = (s) => /^[A-Za-z_][\w-]*$/.test(s) && !/\d{3}|[A-Za-z]\d+[A-Za-z]+\d|__\w{5,}$/.test(s);
  const only = (selector, e) => {
    try { const all = document.querySelectorAll(selector); return all.length === 1 && all[0] === e; } catch (_) { return false; }
  };
  const selectorFor = (target) => {
    let path = '';
    for (let e = target; e && e !== document.documentElement; e = e.parentElement) {
      const tag = /^[a-z][a-z0-9-]*$/.test(e.localName) ? e.localName : '*';
      const names = [];
      if (e.id && plain(e.id)) names.push(`#${e.id}`);
      const classes = [...e.classList].filter(plain).slice(0, 3).map((c) => `.${c}`).join('');
      if (classes) names.push(tag + classes);
      for (const name of names) if (only(name + path, target)) return name + path;
      const same = e.parentElement ? [...e.parentElement.children].filter((c) => c.localName === e.localName) : [];
      const step = (names.at(-1) ?? tag) + (same.length > 1 && tag !== '*' ? `:nth-of-type(${same.indexOf(e) + 1})` : '');
      if (only(step + path, target)) return step + path;
      path = ` > ${step}${path}`;
    }
    return null;
  };

  const keys = (e) => {
    e.preventDefault();
    e.stopImmediatePropagation();
    if (e.key === 'Escape') finish(null);
    else if (e.key === 'Enter') { if (usable(element)) finish(selectorFor(element)); }
    else if (e.key === 'ArrowUp' && usable(element?.parentElement)) { narrower.unshift(element); element = element.parentElement; draw(); }
    else if (e.key === 'ArrowDown' && narrower.length) { element = narrower.shift(); draw(); }
  };
  const away = () => finish(null);
  const finish = (selector) => {
    window.removeEventListener('keydown', keys, true);
    window.removeEventListener('scroll', draw, true);
    window.removeEventListener('pagehide', away);
    layer.remove();
    window.__anglPick = undefined;
    resolve(selector);
  };
  layer.addEventListener('mousemove', (e) => { if (!narrower.length || Math.hypot(e.movementX, e.movementY) > 3) at(e.clientX, e.clientY); });
  layer.addEventListener('click', (e) => {
    e.stopPropagation();
    if (!element) at(e.clientX, e.clientY);
    if (usable(element)) finish(selectorFor(element));
  });
  layer.addEventListener('contextmenu', (e) => { e.preventDefault(); finish(null); });
  window.addEventListener('keydown', keys, true);
  window.addEventListener('scroll', draw, true);
  window.addEventListener('pagehide', away);
  window.__anglPick = away;
  document.documentElement.append(layer);
  layer.showPopover?.();
});

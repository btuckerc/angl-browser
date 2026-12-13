import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

function inject(name, context) {
  let notify;
  const targets = new Map();
  context.MutationObserver = class {
    constructor(callback) { notify = callback; }
    observe(target, options) { targets.set(target, options); }
    disconnect() { targets.clear(); }
  };
  context.window = context.top = context;
  runInNewContext(readFileSync(new URL('../Resources/web/inject/' + name + '.js', import.meta.url), 'utf8'), context);
  return { targets, notify };
}

test('fullscreen ignores captions, follows reparenting, and exits on ancestor removal', async () => {
  class Element extends EventTarget {
    isConnected = true;
    requestFullscreen() { assert.fail('unexpected fallback'); }
    getRootNode() { return document; }
    hasAttribute() { return false; }
    setAttribute() {}
    removeAttribute() {}
    showPopover() {}
    hidePopover() {}
    matches() { return true; }
  }
  class Document extends EventTarget {
    head = { appendChild() {} };
    createElement() { return {}; }
    get fullscreenElement() { return null; }
  }
  const document = new Document(), player = new Element();
  const gate = [];
  document.addEventListener('angl-fullscreen', e => {
    const [action, id] = e.detail.split(':');
    gate.push(action);
    document.dispatchEvent(new CustomEvent('angl-fullscreen-done', { detail: 'ok:' + id }));
  });
  const { targets, notify } = inject('fullscreen', {
    Element, Document, document, Event, CustomEvent, HTMLElement: Element, HTMLDialogElement: class {},
  });
  const parent = { parentNode: document };
  player.parentNode = parent;
  await player.requestFullscreen();
  assert.equal(document.fullscreenElement, player);
  assert.deepEqual([...targets.keys()], [parent, document]);
  assert.ok([...targets.values()].every(x => x.childList && !x.subtree));
  const wrapper = { parentNode: document };
  parent.parentNode = wrapper;
  notify([{ removedNodes: [parent] }]);
  assert.ok(targets.has(wrapper));
  player.isConnected = false;
  notify([{ removedNodes: [wrapper] }]);
  assert.equal(document.fullscreenElement, null);
  assert.equal(targets.size, 0);
  assert.deepEqual(gate, ['enter', 'exit']);
});

test('sign-in observer sleeps during playback and search, and detects a delayed sign-in form', () => {
  const fields = [], reports = [], events = new Map();
  let pending;
  class HTMLInputElement {
    constructor(name, type = 'text') { this.name = name; this.type = type; fields.push(this); }
    isConnected = true;
    get value() { return this.text || ''; }
    set value(value) { this.text = value; }
    getAttribute() { return null; }
    closest() { return null; }
    getBoundingClientRect() { return { x: 1, y: 1, width: 120, height: 40 }; }
  }
  const register = (name, fn) => events.set(name, fn);
  const document = {
    visibilityState: 'visible', addEventListener: register, querySelectorAll: () => fields,
  };
  const { targets, notify } = inject('passwords', {
    document, HTMLInputElement, location: new URL('https://example.test'), addEventListener: register,
    getComputedStyle: () => ({ opacity: 1 }), setTimeout(fn) { pending = fn; return 1; }, clearTimeout() { pending = null; },
    webkit: { messageHandlers: { anglPasswords: { postMessage: m => reports.push(m.kind) } } },
  });
  const fire = name => events.get(name)({ target: document.activeElement });
  assert.equal(targets.size, 0);
  document.activeElement = new HTMLInputElement('search_query');
  fire('focusin');
  assert.equal(targets.size, 0);
  document.activeElement = new HTMLInputElement('username');
  fire('focusin');
  assert.ok(targets.has(document));
  document.activeElement.value = 'x'; fire('input');
  assert.equal(targets.size, 0);
  document.activeElement.value = ''; fire('input');
  assert.ok(targets.has(document));
  document.visibilityState = 'hidden'; fire('visibilitychange');
  assert.equal(targets.size, 0);
  document.visibilityState = 'visible'; fire('visibilitychange'); pending();
  assert.ok(targets.has(document));
  new HTMLInputElement('password', 'password');
  notify(); pending();
  assert.deepEqual(reports, ['user']);
  assert.equal(targets.size, 0);
});

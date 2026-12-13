import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

const script = readFileSync(new URL('../Resources/web/inject/twitch-emotes.js', import.meta.url), 'utf8');
const wave = { wave: { url1x: 'wave.png', url2x: 'wave2.png' } };
const element = (parentElement, texts = []) => ({
  isConnected: true, nodeType: 1, parentElement, texts, hasAttribute: () => false, classList: { contains: () => false },
});

function chat({ headerID = null, hidden = false, list = element(), clockStep = 0 } = {}) {
  const requests = [], scans = [], frames = new Map();
  let visibility, mutation, poll, observing, frameID = 0, now = 0, heightReads = 0;
  const location = { hostname: 'www.twitch.tv', pathname: '/sample', href: 'https://www.twitch.tv/sample' };
  const document = {
    hidden,
    createElement: () => ({ dataset: {}, style: {} }),
    createDocumentFragment: () => ({ children: [], append(item) { this.children.push(item); } }),
    querySelector(selector) {
      if (!selector.includes('chat-scrollable-area')) return { getAttribute: () => headerID };
      if (list) list.querySelector = () => { heightReads++; return null; };
      return list;
    },
    addEventListener(name, callback) { if (name === 'visibilitychange') visibility = callback; },
    createNodeIterator(root) {
      scans.push(root);
      const texts = root.texts.values();
      return { nextNode: () => texts.next().value };
    },
  };
  const handler = { postMessage({ channel, id }) {
    return new Promise(resolve => { requests.push({ channel, id, resolve }); });
  } };
  runInNewContext(script, {
    location, document, NodeFilter: {}, window: { webkit: { messageHandlers: { anglTwitchEmotes: handler } } },
    MutationObserver: class {
      constructor(callback) { mutation = callback; }
      observe() { observing = true; }
      disconnect() { observing = false; }
    },
    performance: { now() { return now += clockStep; } },
    setInterval(fn) { poll = fn; return 1; }, clearInterval() { poll = null; },
    requestAnimationFrame(fn) { frames.set(++frameID, fn); return frameID; },
    cancelAnimationFrame(id) { frames.delete(id); },
  });
  return {
    location, requests, scans, frames,
    get list() { return list; }, get observing() { return observing; }, get polling() { return !!poll; },
    get heightReads() { return heightReads; },
    mount(next, id = null) { headerID = id; if (list) list.isConnected = false; list = next; },
    tick() { poll(); },
    hide(value) { document.hidden = value; visibility(); },
    async reply(index = 0, map = wave) {
      requests[index].resolve(map);
      await new Promise(resolve => setImmediate(resolve));
    },
    add(...addedNodes) { mutation([{ addedNodes }]); },
    render() {
      assert.equal(frames.size, 1);
      const [[id, fn]] = frames;
      frames.delete(id); fn();
    },
  };
}

function message(nodeValue = 'wave', excluded = false) {
  return {
    isConnected: true, nodeValue, parentElement: { closest: () => excluded },
    replaceWith(fragment) { this.inserted = fragment.children; this.isConnected = false; },
  };
}

test('Twitch pauses while hidden and scans once on return, skipping its own images', async () => {
  const c = chat({ hidden: true });
  assert.equal(c.requests.length, 0);
  c.hide(false);
  assert.ok(!c.observing && c.polling && !c.frames.size);
  c.hide(true);
  await c.reply();
  assert.ok(!c.observing && !c.polling && !c.frames.size);
  c.hide(false);
  assert.ok(c.observing && c.polling && c.frames.size);
  c.hide(true);
  assert.equal(c.frames.size, 0);
  c.hide(false);
  c.render();
  assert.deepEqual(c.scans, [c.list]);
  assert.equal(c.requests.length, 1);
  c.add({ nodeType: 1, hasAttribute: () => true });
  assert.equal(c.frames.size, 0);
  c.add(element(c.list));
  assert.equal(c.frames.size, 1);
});

test('skip providers until chat exists and skip observation for an empty map', async () => {
  const c = chat({ list: null });
  c.tick(); c.tick();
  assert.equal(c.requests.length, 0);
  c.mount(element()); c.tick(); c.tick();
  await c.reply(0, {});
  c.tick();
  assert.equal(c.requests.length, 1);
  assert.ok(!c.observing && !c.frames.size);
});

test('same channel retains its map and rapid A → B → A ignores stale replies', async () => {
  const c = chat();
  c.location.pathname = '/other'; c.tick();
  c.location.pathname = '/sample'; c.tick();
  c.location.href += '?volume=50'; c.tick();
  assert.deepEqual(c.requests.map(r => r.channel), ['sample', 'other', 'sample']);
  await c.reply(0); await c.reply(1);
  assert.ok(!c.observing && !c.frames.size);
  await c.reply(2);
  c.mount(element());
  c.render(); c.render();
  assert.deepEqual(c.scans, [c.list]);
  assert.equal(c.requests.length, 3);
});

test('coalesce nested mutations, preserve text and avoid measuring ordinary messages', async () => {
  const c = chat();
  await c.reply(); c.render();
  const plain = message('constructor toString hello');
  plain.parentElement.closest = () => assert.fail('unnecessary ancestor lookup');
  c.add(element(c.list, [plain]));
  c.render();
  assert.equal(c.heightReads, 0);
  const valid = message('hi  wave\nwave'), link = message('wave', true);
  const root = element(c.list, [valid, link]);
  c.add(root, element(root, [valid]), root);
  c.render();
  assert.deepEqual(c.scans.slice(-1), [root]);
  assert.equal(c.heightReads, 1);
  assert.equal(link.inserted, undefined);
  assert.equal(valid.inserted.map(x => x.alt ?? x).join(''), valid.nodeValue);
  assert.equal(valid.inserted.length, 4);
  assert.equal(valid.inserted.filter(x => x.dataset?.anglEmote === 'wave').length, 2);
});

test('yield on a large backlog, release work on hide, and resume with the current list', async () => {
  const old = Array.from({length: 500}, () => message());
  const c = chat({ list: element(null, old), clockStep: 3 });
  await c.reply();
  c.render();
  assert.equal(old.filter(m => m.inserted).length, 8);
  c.hide(true);
  const fresh = message();
  c.mount(element(null, [fresh]));
  c.hide(false); c.render();
  assert.equal(old.filter(m => m.inserted).length, 8);
  assert.ok(fresh.inserted);
  assert.equal(c.frames.size, 0);
});

test('bound work even with coarse clocks and drain a burst in order', async () => {
  const rows = Array.from({length: 230}, () => message());
  const c = chat({ list: element(null, rows) });
  await c.reply(); c.render();
  assert.equal(rows.filter(m => m.inserted).length, 96);
  assert.ok(rows[95].inserted && !rows[96].inserted);
  c.render(); c.render();
  assert.ok(rows.every(m => m.inserted));
  assert.equal(c.frames.size, 0);
  assert.equal(c.heightReads, 3);
});

test('a queued frame on a new channel ignores the previous chat header', async () => {
  const c = chat({ headerID: '111' });
  await c.reply(); c.render();
  c.add(element(c.list));
  c.location.pathname = '/bob';
  c.render();
  c.mount(element(), '222'); c.tick();
  assert.deepEqual(c.requests.map(r => [r.channel, r.id]), [['sample', '111'], ['bob', null]]);
  await c.reply(1); c.render();
  assert.equal(c.scans.at(-1), c.list);
});

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

function fixture(script) {
  const media = [], events = [], listeners = new Map();
  let scans = 0;
  class HTMLMediaElement extends EventTarget {
    isConnected = true;
    ownerDocument = document;
    paused = true;
    ended = false;
    volume = 0.8;
    muted = false;
  }
  function addEventListener(type, fn) { listeners.set(type, fn); }
  const document = {
    readyState: 'complete', addEventListener,
    removeEventListener: type => listeners.delete(type),
    querySelectorAll() { scans++; return media.filter(m => m.isConnected && m.ownerDocument === document); },
  };
  const page = {
    document, HTMLMediaElement, addEventListener, CustomEvent, dispatchEvent() {},
    webkit: { messageHandlers: { anglStatus: { postMessage: message => events.push(message) } } },
  };
  page.window = page;
  const source = readFileSync(new URL('../Resources/web/inject/' + script + '.js', import.meta.url), 'utf8');
  runInNewContext(source.replace('__ANGL_FACTOR__', '1').replace('__ANGL_MUTED__', 'false'), page);
  function create() { const m = new HTMLMediaElement(); media.push(m); return m; }
  function emit(type, target = page) { listeners.get(type)?.({ type, target }); }
  return { create, emit, events, page, get scans() { return scans; } };
}

test('a main stream protects its frame without rescanning for every preview', () => {
  const f = fixture('status');
  const stream = f.create();
  stream.paused = false;
  f.emit('play', stream);
  for (let i = 0; i < 100; i++) {
    const card = f.create();
    card.paused = false;
    f.emit('play', card);
    card.paused = true;
    f.emit('pause', card);
    f.emit('emptied', card);
  }
  assert.equal(f.scans, 0);
  stream.paused = true;
  f.emit('pause', stream);
  assert.equal(f.scans, 1);
  assert.deepEqual(f.events.map(e => e.playing), [true, false]);
});

test('a second player, removal, page cache restoration and frame teardown keep accurate state', () => {
  const f = fixture('status'), a = f.create(), b = f.create();
  a.paused = b.paused = false;
  f.emit('play', a);
  f.emit('play', b);
  a.ended = true;
  f.emit('ended', a);
  assert.equal(f.events.length, 1);
  f.emit('pagehide');
  assert.ok(f.events.at(-1).gone);
  f.emit('pageshow');
  b.isConnected = false;
  f.emit('emptied', a);
  assert.deepEqual(f.events.map(e => e.playing), [true, false, true, false]);
  assert.equal(new Set(f.events.map(e => e.frame)).size, 1);
});

test('redundant volume updates leave media alone and changes cover newly discovered media', () => {
  const f = fixture('volume'), a = f.create();
  const set = f.page.__anglVolume.set;
  set(1, false);
  assert.equal(f.scans, 0);
  set(0.5, false);
  assert.equal(f.scans, 1);
  const adopted = f.create();
  set(0.5, false);
  assert.equal(adopted.volume, 0.4);
  assert.equal(a.volume, 0.4);
  const b = f.create();
  f.emit('play', b);
  assert.equal(b.volume, 0.4);
  set(1, true);
  assert.equal(b.muted, true);
  set(1, false);
  assert.equal(a.volume, 0.8);
  assert.equal(b.muted, false);
});

test('a player adopted by another document no longer keeps the old frame active', () => {
  const f = fixture('status'), a = f.create(), b = f.create();
  a.paused = false;
  f.emit('play', a);
  a.ownerDocument = {};
  f.emit('pause', b);
  assert.deepEqual(f.events.map(e => e.playing), [true, false]);
});

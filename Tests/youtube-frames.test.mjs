import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

const script = readFileSync(new URL('../Resources/web/inject/youtube-frames.js', import.meta.url), 'utf8');
const thumb = id => `https://i.ytimg.com/vi/${id}/hq720.jpg?sqp=1`;
const frame = (id, size = 'sd2') => `https://i.ytimg.com/vi_webp/${id}/${size}.webp`;
const attr = (target, attributeName) => ({ type: 'attributes', target, attributeName });
const insert = (...addedNodes) => ({ type: 'childList', addedNodes });

function events() {
  const listeners = new Map();
  return {
    listeners,
    addEventListener(name, callback) { listeners.set(name, callback); },
    removeEventListener(name, callback) { if (listeners.get(name) === callback) listeners.delete(name); },
    emit(name, details = {}) { listeners.get(name)?.({ currentTarget: this, ...details }); },
  };
}
function element(tagName, attrs = {}) {
  return {
    ...events(), tagName, style: {}, nodeType: 1, naturalWidth: 640,
    hasAttribute: key => key in attrs,
    getAttribute: key => attrs[key],
    removeAttribute: key => delete attrs[key],
    get src() { return attrs.src ?? ''; },
    set src(value) { attrs.src = value; },
  };
}
function page() {
  let callback, button;
  const root = { ...element('HTML'), append(host) { host.isConnected = true; } };
  const document = {
    ...events(), documentElement: root, baseURI: 'https://www.youtube.com/', hidden: false,
    createElement(name) {
      if (name === 'button') return button = element('BUTTON');
      return { attachShadow: () => ({ append() {} }), remove() { this.isConnected = false; } };
    },
  };
  const context = {
    ...events(), document, URL, location: new URL(document.baseURI), devicePixelRatio: 2,
    MutationObserver: class {
      constructor(fn) { callback = fn; }
      observe() {}
      disconnect() { callback = null; }
    },
  };
  context.window = context.top = context;
  runInNewContext(script, context);
  return {
    ...context, get button() { return button; },
    mutate(...records) { callback(records); },
    hide(hidden) { document.hidden = hidden; document.emit('visibilitychange'); },
  };
}

test('YouTube hover work only exists over a card, uses cached bounds and stops when hidden', () => {
  const p = page(), img = element('IMG', { src: thumb('sky') });
  p.mutate(insert(img));
  assert.equal(img.src, frame('sky'));
  assert.deepEqual([...p.listeners.keys()], ['pointerover']);
  let layouts = 0;
  const box = {
    querySelector: () => img,
    getBoundingClientRect() { layouts++; return { left: 0, top: 0, right: 80, bottom: 60 }; },
  };
  const hover = () => p.emit('pointerover', { target: { closest: () => box } });
  hover();
  assert.equal(p.button.textContent, 'Original');
  p.button.emit('click', { preventDefault() {}, stopPropagation() {} });
  assert.equal(img.src, thumb('sky') + '&angl-original');
  assert.equal(p.button.textContent, 'Frame');
  for (let x = 0; x < 80; x++) p.emit('pointermove', { clientX: x, clientY: 10 });
  assert.equal(layouts, 1);
  assert.equal(p.button.style.display, 'block');
  p.emit('pointermove', { clientX: 81, clientY: 10 });
  assert.equal(p.button.style.display, 'none');
  assert.deepEqual([...p.listeners.keys()], ['pointerover']);
  hover();
  p.emit('scroll');
  assert.deepEqual([...p.listeners.keys()], ['pointerover']);
  hover();
  p.hide(true);
  assert.equal(p.listeners.size, 0);
  img.src = thumb('river');
  p.mutate(attr(img, 'src'));
  assert.equal(img.src, frame('river'));
  p.hide(false);
  hover();
  p.anglYouTubeFrames.stop();
  assert.equal(img.src, thumb('river'));
  assert.equal(img.listeners.size + p.listeners.size + p.document.listeners.size, 0);
});

test('one picture check per batch, including source insertion and fallback to the marked original', () => {
  const p = page(), img = element('IMG', { src: 'data:,' });
  const original = thumb('cards') + '#photo';
  const source = element('SOURCE', { srcset: `${original} 2x` });
  let reads = 0;
  img.parentElement = source.parentElement = {
    tagName: 'PICTURE', getElementsByTagName: () => [img],
    querySelectorAll() { reads++; return source.hasAttribute('srcset') ? [source] : []; },
  };
  p.mutate(insert(source), insert(img), attr(source, 'srcset'), attr(img, 'src'));
  assert.equal(reads, 2); // Read the candidates once, then remove the responsive sources once.
  assert.equal(img.src, frame('cards'));
  assert.equal(img.style.objectFit, 'cover');
  img.emit('error');
  assert.equal(img.src, frame('cards', 'hq2'));
  img.naturalWidth = 120;
  img.emit('load');
  assert.equal(img.src, thumb('cards') + '&angl-original#photo');
  p.anglYouTubeFrames.stop();
  assert.equal(img.src, original);
});

test('long feeds evict old outcomes while recently failed thumbnails avoid retries', () => {
  const p = page();
  for (let i = 0; i < 513; i++) {
    const img = element('IMG', { src: thumb(i) });
    p.mutate(insert(img));
    img.emit('error');
    img.emit('error');
  }
  const recent = element('IMG', { src: thumb(512) }), oldest = element('IMG', { src: thumb(0) });
  p.mutate(insert(recent, oldest));
  assert.equal(recent.src, thumb(512) + '&angl-original');
  assert.equal(oldest.src, frame(0));
});

test('responsive thumbnails skip marked and unrelated sources and recover on card reuse', () => {
  const p = page();
  const img = element('IMG', {
    src: 'https://example.org/placeholder.jpg',
    srcset: `${thumb('original')}&angl-original 1x, ${thumb('alternate')} 2x`,
  });
  p.mutate(insert(img));
  assert.equal(img.src, frame('alternate'));
  assert.equal(img.hasAttribute('srcset'), false);
  img.src = 'https://i.ytimg.com/vi/next/hqdefault.jpg';
  p.mutate(attr(img, 'src'));
  assert.equal(img.src, frame('next', 'mq2'));
  p.anglYouTubeFrames.stop();
  assert.equal(img.src, 'https://i.ytimg.com/vi/next/hqdefault.jpg');
});

test('hidden pages still mark blocked posters, leaving live thumbnails alone', () => {
  const p = page();
  p.hide(true);
  const poster = element('DIV');
  poster.style.backgroundImage = `url("${thumb('poster')}")`;
  const live = thumb('show').replace('hq720', 'hq720_live');
  const img = element('IMG', { src: live });
  p.mutate(attr(poster, 'style'), insert(img));
  assert.equal(poster.style.backgroundImage, `url("${thumb('poster')}&angl-original")`);
  assert.equal(img.src, live);
});

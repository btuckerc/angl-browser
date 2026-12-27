import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

const source = readFileSync(new URL('../Resources/web/inject/youtube-resize.js', import.meta.url), 'utf8');

function fixture(watch) {
  const calls = [], listeners = [];
  const element = watch ? { polymerController: watch(calls) } : null;
  const page = {
    innerWidth: 1000, innerHeight: 800,
    document: { querySelector: name => name === 'ytd-watch-flexy' ? element : null },
    addEventListener: (event, fn) => { assert.ok(['resize', 'anglresize'].includes(event)); listeners.push(fn); },
  };
  page.window = page;
  const inject = () => runInNewContext(source, page);
  inject();
  return { page, calls, listeners, inject, resize(w) { page.innerWidth = w; listeners.forEach(fn => fn()); } };
}

const youtube = calls => ({
  windowSize_: { width: 1000, height: 800, kept: 1 },
  onWindowResized_(size, now) { calls.push([{ ...size }, now]); this.windowSize_ = size; },
});

test('YouTube takes a new width at once, and only once however often it is told', () => {
  const f = fixture(youtube);
  f.resize(1176);
  f.resize(1176);
  assert.deepEqual(f.calls, [[{ width: 1176, height: 800, kept: 1 }, true]]);
});

test('a page without the player, or a changed YouTube, is left alone', () => {
  fixture().resize(1176);
  const renamed = fixture(calls => ({ windowSize_: { width: 1000, height: 800 }, other() { calls.push(1); } }));
  renamed.resize(1176);
  const reshaped = fixture(calls => ({ windowSize_: '1000x800', onWindowResized_() { calls.push(1); } }));
  reshaped.resize(1176);
  assert.equal(renamed.calls.length + reshaped.calls.length, 0);
});

test('an error in YouTube\'s code stays there, and injecting twice listens once to each', () => {
  const f = fixture(() => ({ windowSize_: { width: 1, height: 1 }, onWindowResized_() { throw new Error('changed'); } }));
  f.inject();
  assert.equal(f.listeners.length, 2);
  f.resize(1176);
});

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { runInNewContext } from 'node:vm';

const source = readFileSync(new URL('../Resources/web/inject/youtube-quality.js', import.meta.url), 'utf8');

function fixture(quality = 'hd1080') {
  const calls = [], video = { localName: 'video' };
  const player = {
    id: 'first', current: 'small', levels: ['hd2160', 'hd1080', 'hd720'],
    contains: target => target === video,
    getVideoData() { return { video_id: this.id }; },
    getAvailableQualityLevels() { return this.levels; },
    getPlaybackQuality() { return this.current; },
    setPlaybackQualityRange(min, max) { calls.push(['range', min, max]); this.current = min; },
    setPlaybackQuality(level) { calls.push(['direct', level]); this.current = level; },
  };
  let listener;
  const document = {
    getElementById: id => id === 'movie_player' ? player : null,
    addEventListener(event, fn, capture) {
      assert.equal(event, 'playing');
      assert.equal(capture, true);
      assert.equal(listener, undefined);
      listener = fn;
    },
  };
  const window = {};
  const inject = () => runInNewContext(source.replace('__ANGL_YT_QUALITY__', quality), { window, document });
  inject();
  inject();
  return { player, calls, listener, play: (target = video) => listener({ target }) };
}

test('Auto does not hook playback and unrelated previews leave the main player alone', () => {
  assert.equal(fixture('auto').listener, undefined);
  const { player, play, calls } = fixture();
  play({ localName: 'video' });
  player.contains = () => true;
  play({ localName: 'audio' });
  assert.deepEqual(calls, []);
});

test('a player with a range setter only can retry after a transient error', () => {
  const { player, play, calls } = fixture();
  const original = player.setPlaybackQualityRange;
  player.setPlaybackQuality = undefined;
  player.setPlaybackQualityRange = () => { throw Error('not ready'); };
  play();
  player.setPlaybackQualityRange = original;
  play();
  play();
  assert.deepEqual(calls, [['range', 'hd1080', 'hd1080']]);
});

test('one range change per video, preserving a manual override after a rebuffer or resume', () => {
  const { player, play, calls } = fixture();
  play();
  player.current = 'hd720';
  play();
  assert.equal(player.current, 'hd720');
  player.id = 'second';
  player.levels = ['auto', 'future', 'hd720', 'large'];
  play();
  assert.deepEqual(calls, [['range', 'hd1080', 'hd1080'], ['range', 'hd720', 'hd720']]);
});

test('a delayed range change still counts if the direct fallback throws', async () => {
  const { player, calls, play } = fixture();
  player.setPlaybackQualityRange = (...args) => calls.push(['range', ...args]);
  player.setPlaybackQuality = () => { throw Error('not supported'); };
  play();
  await Promise.resolve();
  player.current = 'hd1080';
  player.current = 'hd720'; // Later, the viewer changes it manually.
  play();
  assert.deepEqual(calls, [['range', 'hd1080', 'hd1080']]);
});

test('keep a fixed preference at a matching level and fall back if the range does not switch', async () => {
  const { player, play, calls } = fixture('highres');
  player.setPlaybackQualityRange = (...args) => calls.push(['range', ...args]);
  player.current = 'hd2160';
  play();
  player.id = 'second';
  player.current = 'hd720';
  play();
  await Promise.resolve();
  assert.deepEqual(calls, [['range', 'hd2160', 'hd2160'], ['range', 'hd2160', 'hd2160'], ['direct', 'hd2160']]);
});

test('wait for a usable player and use the direct setter if range support is missing or throws', () => {
  for (const range of [undefined, () => { throw Error('unavailable'); }]) {
    const { player, play, calls } = fixture('hd720');
    player.setPlaybackQualityRange = range;
    player.levels = undefined;
    play();
    player.levels = ['auto', 'unknown'];
    play();
    assert.deepEqual(calls, []);
    player.levels = ['hd1080', 'hd720'];
    play();
    assert.deepEqual(calls, [['direct', 'hd720']]);
  }
});

test('a pre-roll sharing the content ID cannot consume the preferred quality', () => {
  const { player, calls, play } = fixture();
  player.classList = { contains: name => name === 'ad-showing' };
  player.levels = ['medium'];
  play();
  assert.deepEqual(calls, []);
  player.classList = { contains: () => false };
  player.levels = ['hd1080', 'hd720'];
  play();
  assert.deepEqual(calls, [['range', 'hd1080', 'hd1080']]);
});

test('queued quality changes, a manual selection and source replacement cancel the direct fallback', async () => {
  for (const change of ['matched', 'manual', 'replaced']) {
    const { calls, player, play } = fixture();
    player.setPlaybackQualityRange = q => {
      calls.push(['range', q]);
      if (change === 'matched') queueMicrotask(() => { player.current = q; });
    };
    play();
    if (change === 'manual') player.current = 'hd720';
    if (change === 'replaced') player.id = 'second';
    await Promise.resolve();
    assert.deepEqual(calls, [['range', 'hd1080']]);
    assert.equal(player.current, { matched: 'hd1080', manual: 'hd720', replaced: 'small' }[change]);
  }
});

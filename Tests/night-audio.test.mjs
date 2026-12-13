// Run with node --test Tests/night-audio.test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";

const script = readFileSync(new URL("../Resources/web/inject/night-audio.js", import.meta.url), "utf8");

function playback(packetCount = 240) {
  const listeners = new Map(), pending = new Map(), scheduled = [];
  let now = 0, decoded = 0, context;
  function later(fn, ms) {
    const key = {};
    pending.set(key, { fn, at: now + ms });
    return key;
  }
  function advance(ms) {
    const until = now + ms;
    while (pending.size) {
      const [key, job] = [...pending].sort((a, b) => a[1].at - b[1].at)[0];
      if (job.at > until) break;
      pending.delete(key);
      now = job.at;
      job.fn();
    }
    now = until;
  }
  class AudioNode {
    gain = { cancelScheduledValues() {}, setValueAtTime() {}, linearRampToValueAtTime() {} };
    offset = {};
    playbackRate = {};
    connect() {}
    disconnect() {}
    start(t, offset) {
      if (this.buffer) {
        const end = t + (this.buffer.duration - offset) / this.playbackRate.value;
        scheduled.push({ start: t, end });
        this.stop(end);
      }
    }
    stop(t) {
      pending.delete(this.end);
      this.end = later(() => this.onended?.(), t * 1000 - now);
    }
  }
  class AudioContext extends EventTarget {
    constructor() { super(); context = this; }
    state = "running";
    suspend() { this.state = "suspended"; }
    async resume() { this.state = "running"; }
    sampleRate = 48000;
    get currentTime() { return now / 1000; }
    createGain() { return new AudioNode(); }
    createConstantSource() { return new AudioNode(); }
    createBufferSource() { return new AudioNode(); }
    createBuffer(channels, frames, rate) {
      return { duration: frames / rate, sampleRate: rate, getChannelData: () => new Float32Array(frames) };
    }
  }
  class HTMLMediaElement {
    nativeVolume = 0.65;
    get volume() { return this.nativeVolume; }
    set volume(v) { this.nativeVolume = v; }
    get currentTime() { return now / 1000; }
    playbackRate = 1;
    readyState = 4;
    audioTracks = [{ enabled: true }];
    srcObject = {};
  }
  class SourceBuffer {
    get timestampOffset() {}
    get mode() {}
    get appendWindowStart() {}
    get appendWindowEnd() {}
  }
  class AudioDecoder {
    static async isConfigSupported() { return { supported: true }; }
    constructor({ output }) { this.output = output; }
    configure() { this.state = "configured"; }
    reset() { this.state = "unconfigured"; }
    close() { this.state = "closed"; }
    decode({ timestamp }) {
      decoded++;
      this.output({ timestamp, numberOfFrames: 1024, numberOfChannels: 2, sampleRate: 48000, copyTo() {}, close() {} });
    }
  }
  const page = {
    HTMLMediaElement, SourceBuffer, MediaSource: class {}, AudioContext, AudioDecoder,
    EncodedAudioChunk: class { constructor(chunk) { return chunk; } },
    DynamicsCompressorNode: AudioNode, URL: {}, document: {}, Event, dispatchEvent() {},
    addEventListener: (type, listener) => listeners.set(type, listener),
    performance: { now: () => now }, setTimeout: later, clearTimeout: key => pending.delete(key),
    setInterval(fn, ms) {
      const handle = {};
      function repeat() { fn(); if (!handle.cancelled) handle.id = later(repeat, ms); }
      handle.id = later(repeat, ms);
      return handle;
    },
    clearInterval(handle) { handle.cancelled = true; pending.delete(handle.id); },
  };
  page.window = page;
  // Supply packets after demux, keeping the real media listeners, scheduler and volume accessor.
  runInNewContext(script.replace("const feeds =", "const feeds = window.feeds =").replace("const wrap =", "window.Feed = Feed; const wrap ="), page);
  const video = new HTMLMediaElement();
  const config = { codec: "mp4a.40.2", sampleRate: 48000, numberOfChannels: 2 };
  const frames = Array.from({ length: packetCount }, (_, i) => ({ config, t: i * 1024 / 48000 }));
  const feed = { config, frames, changedFrom: Infinity, settle() { this.changedFrom = Infinity; } };
  page.feeds.set(video.srcObject, new Set([feed]));
  const emit = type => listeners.get(type)({ type, target: video });
  return { video, emit, advance, feed, scheduled, Feed: page.Feed, get decoded() { return decoded; }, get context() { return context; } };
}

test("the last source ending restores native audio before the next scheduler tick", async () => {
  const { video, emit, advance } = playback(48); // 1024 ms of mirrored audio
  emit("playing");
  await Promise.resolve();
  advance(1000);
  assert.ok(video.nativeVolume < 1e-5, "compressed copy took over");
  advance(80);
  assert.equal(video.nativeVolume, 0.65);
});

for (const delay of [0, 100]) {
  test(`buffering ${delay ? "after" : "during"} takeover leaves native audio available`, async () => {
    const { video, emit, advance } = playback();
    emit("playing");
    await Promise.resolve(); // decoder support check
    advance(250 + delay);
    if (delay) assert.ok(video.nativeVolume < 1e-5, "compressed copy took over");
    video.readyState = 2;
    emit("waiting");
    assert.equal(video.nativeVolume, 0.65);
    advance(1500);
    assert.equal(video.nativeVolume, 0.65);
    video.readyState = 4;
    emit("playing");
    advance(500);
    assert.ok(video.nativeVolume < 1e-5, "compressed copy resumed");
    emit("anglnightaudiooff");
    assert.equal(video.nativeVolume, 0.65);
  });
}

test("a resync releases the original audio while waiting for enough replacement packets", async () => {
  const { video, emit, advance, feed } = playback();
  emit("playing");
  await Promise.resolve();
  advance(350);
  assert.ok(video.nativeVolume < 1e-5);
  video.volume = 0.4;
  feed.changedFrom = 0;
  feed.changedTo = 2;
  feed.frames = [feed.frames[23]]; // A lone packet cannot start a new decoder run.
  advance(150);
  assert.equal(video.nativeVolume, 0.4);
});

test("an interrupted audio clock restores volume without waiting for another tick", async () => {
  const page = playback();
  page.emit("playing");
  await Promise.resolve();
  page.advance(350);
  assert.ok(page.video.nativeVolume < 1e-5);
  page.context.state = "interrupted";
  page.context.dispatchEvent(new Event("statechange"));
  assert.equal(page.video.nativeVolume, 0.65);
});

for (const silence of ['muted', 'volume']) {
  test('silent previews start no audio clock and recover on ' + silence + ' change', async () => {
    const p = playback();
    p.video[silence] = silence === 'muted' ? true : 0;
    p.emit('playing');
    assert.equal(p.context, undefined);
    p.video[silence] = silence === 'muted' ? false : 0.65;
    p.emit('volumechange');
    await Promise.resolve();
    p.advance(500);
    assert.ok(p.video.nativeVolume < 1e-5);
    p.video.paused = true;
    p.emit('pause');
    p.advance(500);
    assert.equal(p.context.state, 'suspended');
    assert.equal(p.video.nativeVolume, 0.65);
    p.video.paused = false;
    p.emit('playing');
    p.advance(500);
    assert.ok(p.video.nativeVolume < 1e-5);
  });
}

for (const key of ['muted', 'volume']) {
  test('an active stream stops decoding on ' + key + ' silence and resumes on demand', async () => {
    const p = playback(1000);
    p.emit('playing');
    await Promise.resolve();
    p.advance(500);
    assert.ok(p.decoded > 0);
    p.video[key] = key === 'muted' ? true : 0;
    p.emit('volumechange');
    const count = p.decoded;
    p.advance(10000);
    assert.equal(p.decoded, count);
    assert.equal(p.context.state, 'suspended');
    p.video[key] = key === 'muted' ? false : 0.65;
    p.emit('volumechange');
    p.advance(500);
    assert.ok(p.decoded > count);
    assert.ok(p.video.nativeVolume < 1e-5);
  });
}

test('live packet eviction retains five minutes and removes only the requested half-open interval', () => {
  const { Feed } = playback();
  const f = new Feed('audio/mp4');
  const original = f.frames;
  f.pending = Array.from({length: 15101}, (_, i) => ({ t: i / 50 }));
  f.commit();
  assert.equal(f.frames, original);
  assert.equal(f.frames[0].t, 2);
  assert.equal(f.frames.length, 15001);
  f.remove(0, 2);
  assert.equal(f.changedFrom, Infinity);
  f.remove(3, 4);
  assert.equal(f.frames[49].t, 2.98);
  assert.equal(f.frames[50].t, 4);
  assert.equal(f.frames, original);
  assert.equal(f.changedFrom, 3);
  assert.equal(f.changedTo, 4);
});

test('quick mute and unmute during handoff leave the stream audible', async () => {
  const p = playback();
  p.emit('playing');
  await Promise.resolve();
  p.advance(500);
  p.video.muted = true;
  p.emit('volumechange');
  p.advance(5);
  p.video.muted = false;
  p.emit('volumechange');
  assert.equal(p.video.nativeVolume, 0.65);
  p.advance(500);
  assert.ok(p.video.nativeVolume < 1e-5);
  assert.equal(p.video.volume, 0.65);
});

test("cold codec support starts the copy promptly but never after pausing", async () => {
  for (const paused of [false, true]) {
    const p = playback();
    p.emit("playing");
    if (paused) { p.video.paused = true; p.emit("pause"); }
    await Promise.resolve();
    p.advance(40);
    assert.equal(p.video.nativeVolume < 1e-5, !paused);
    if (paused) assert.equal(p.decoded, 0);
  }
});

test("a shallow live buffer stays native until the copy can sustain playback", async () => {
  const p = playback();
  const packets = p.feed.frames;
  p.feed.frames = packets.slice(0, 5);
  p.emit("playing");
  await Promise.resolve();
  for (let i = 1; i <= 100; i++) {
    p.advance(25);
    p.feed.frames = packets.filter(f => f.t < i * 0.025 + 0.1);
    assert.equal(p.video.nativeVolume, 0.65);
  }
  assert.equal(p.decoded, 0);
  p.feed.frames = packets;
  p.advance(350);
  assert.ok(p.video.nativeVolume < 1e-5);
});

test("a hole in the mirrored stream never leaves native sound turned down without a copy", async () => {
  for (const start of [0.5, 0.7]) {
    const p = playback();
    const packets = p.feed.frames;
    const supply = time => {
      p.feed.frames = packets.filter(f => f.t < start + time || f.t > 1.5);
    };
    supply(0);
    p.emit("playing");
    await Promise.resolve();
    for (let i = 1; i <= 100; i++) {
      p.advance(25);
      const now = i * 0.025;
      if (start > 0.5) supply(now);
      if (p.video.nativeVolume < 1e-5) {
        assert.ok(p.scheduled.some(s => s.start <= now && now < s.end), "missing copy at " + now);
      }
    }
    assert.ok(p.video.nativeVolume < 1e-5, "compression resumes beyond the gap");
  }
});

// YouTube thumbnails show a frame from the video instead of the uploader's image.
// YouTube renders three stills per video (hq1/hq2/hq3, mq2, sd2, hq720_2); they are its
// own picks (measured at 25–39 %, not 50 %), not the midpoint. We use the middle one, the
// same files Clickbait Remover and DeArrow's fallback use. A hover button swaps back.
// Main frame only, like angl's "angl-youtube-frames" rule list (top-frame loads).
(() => {
  // angl also runs this in an open page when the setting turns on, and stops it when it turns off.
  if (window.top !== window || !/^(www\.|m\.)?youtube\.com$/.test(location.hostname) || window.anglYouTubeFrames) return;

  // Uploader thumbnails, with A/B-test variants (_custom_N). Live (_live), Shorts (oar*) and
  // stills already in use (hq1…) don't match, so they stay as they are.
  const THUMB = /^https?:\/\/i\d?\.ytimg\.com\/vi(?:_webp)?\/([^/]+)\/(hq720|maxresdefault|sddefault|hqdefault|mqdefault)(?:_custom_\d+)?\.[a-z]+(?:[?#]|$)/i;
  // WebKit starts fetching an img's first source before this script sees it, so the rule list
  // blocks the resized card thumbnails (?sqp=) THUMB matches. The query marker exempts the
  // originals put back here; every THUMB match in an img or an inline CSS background is either
  // swapped or marked.
  const MARK = 'angl-original';
  const MARKED = /[?&]angl-original(?:[=&]|$)/;
  const split = url => { const h = url.indexOf('#'); return h < 0 ? [url, ''] : [url.slice(0, h), url.slice(h)]; };
  const isMarked = url => url.includes(MARK) && MARKED.test(split(url)[0]);
  const marked = url => { const [base, fragment] = split(url); return `${base}${base.includes('?') ? '&' : '?'}${MARK}${fragment}`; };
  const LARGE = new Set(['hq720', 'maxresdefault', 'sddefault']);
  // [file, width of the video picture, letterboxed 4:3]. YouTube asks for 720 px cards (hq720)
  // and 336 px sidebar ones (hqdefault) on a 2× screen, half that at 1×; the first still tried
  // is the smallest within 85 % of that. sd2 scaled to 720 px scores a median 38.8 dB PSNR
  // against hq720_2 at half its bytes and a third of its decoded memory, so hq720_2 isn't used.
  // Of 570 videos, all stills were there (507), none (28), all but hq720_2 (20), or all but
  // hq720_2 and sd2 (15): mq2 and hq2 come together, so only a missing sd2 is worth a second
  // request (a 404) before the original.
  const MQ2 = ['mq2', 320, false], HQ2 = ['hq2', 480, true], SD2 = ['sd2', 640, true];
  const ladders = [[MQ2], [HQ2], [SD2, HQ2]];
  const firstStill = large => {
    const need = (large ? 720 : 336) * Math.min(devicePixelRatio || 1, 2) / 2 * 0.85;
    const i = ladders.findIndex(([[, width]]) => width >= need);
    return i < 0 ? ladders.length - 1 : i;
  };
  const frameURL = (id, file) => `https://i.ytimg.com/vi_webp/${id}/${file}.webp`;

  const state = new WeakMap(); // img → { source, original (marked), id, steps, key, step, frame, showing, fit, failed }
  const known = new Map();   // `${id}|${first still}` → working step, or -1 when none loads
  // An infinite feed shouldn't retain a key for every video ever scrolled past.
  const remember = (key, step) => {
    known.set(key, step);
    if (known.size > 512) known.delete(known.keys().next().value);
  };
  const listening = new WeakSet();
  // Every img ever taken over, weakly, so stop() also reaches cards YouTube has detached to reuse.
  const owned = new Set();
  let prune = 1000;
  let host = null, button = null, hovered = null, rect = null; // the hover button

  // Every URL the img may load: srcset and a <picture>'s sources win over src, and the browser
  // picks among their candidates by density, so a thumbnail anywhere there counts. Taking the
  // img over drops the responsive sources.
  const sourcesOf = img => img.parentElement?.tagName === 'PICTURE' ? img.parentElement.querySelectorAll(':scope > source[srcset]') : [];
  const candidates = img => {
    const urls = [];
    const add = set => {
      for (const part of set.split(',')) {
        const url = part.trim().split(/\s+/)[0];
        if (url) try { urls.push(new URL(url, document.baseURI).href); } catch (_) {}
      }
    };
    for (const source of sourcesOf(img)) add(source.getAttribute('srcset'));
    if (img.hasAttribute('srcset')) add(img.getAttribute('srcset'));
    if (img.hasAttribute('src')) urls.push(img.src);
    return urls;
  };
  const show = (img, url) => {
    for (const source of sourcesOf(img)) source.removeAttribute('srcset');
    if (img.hasAttribute('srcset')) img.removeAttribute('srcset');
    img.src = url;
  };
  const setFrame = (img, s) => {
    const [file, , boxed] = s.steps[s.step];
    s.frame = frameURL(s.id, file);
    s.showing = 'frame';
    // A 4:3 still holds 16:9 video between bars; cover in a 16:9 box crops exactly the bars.
    img.style.objectFit = boxed ? 'cover' : s.fit;
    show(img, s.frame);
  };
  const setOriginal = (img, s) => {
    s.showing = 'original';
    img.style.objectFit = s.fit;
    show(img, s.original);
  };
  // Setting turned off: the uploader's image, unmarked so a later start takes it over again.
  const restore = (img, s) => {
    state.delete(img);
    img.style.objectFit = s.fit;
    show(img, s.source);
  };

  // No still loads: the uploader's image, marked; the state stays so stop() can unmark it.
  const failed = img => {
    const s = state.get(img);
    if (!s || s.showing !== 'frame') return;
    if (++s.step < s.steps.length) { setFrame(img, s); return; }
    remember(s.key, -1);
    s.failed = true;
    setOriginal(img, s);
    if (hovered === img) hide();
  };
  // On the img itself: events of detached imgs don't reach the document.
  const onLoad = e => {
    const img = e.currentTarget;
    const s = state.get(img);
    if (!s || s.showing !== 'frame' || s.frame !== img.src) return;
    if (img.naturalWidth <= 120) failed(img);
    else remember(s.key, s.step);
  };
  const onError = e => {
    const img = e.currentTarget;
    if (state.get(img)?.frame === img.src) failed(img);
  };

  const check = (img, seen) => {
    if (seen) {
      if (seen.has(img)) return;
      seen.add(img);
    }
    // Most images have a single src. Skip candidate parsing and allocation for those,
    // especially when the observer reports our own replacement.
    const urls = img.hasAttribute('srcset') || img.parentElement?.tagName === 'PICTURE' ? candidates(img) : null;
    const firstURL = urls ? urls[0] : img.src;
    if (!firstURL) return;
    const single = !urls || urls.length === 1;
    const s = state.get(img);
    if (s && single && firstURL === s.frame) {
      // Its load may have failed while detached and unobserved.
      if (img.complete && img.naturalWidth <= 120) failed(img);
      return;
    }
    if (single && isMarked(firstURL)) return;
    if (s) {
      if (hovered === img) hide();
      img.style.objectFit = s.fit;
      state.delete(img);
    }
    const src = single ? firstURL : urls.find(url => THUMB.test(url) && !isMarked(url));
    const m = src && THUMB.exec(src);
    if (!m) return;
    const first = firstStill(LARGE.has(m[2].toLowerCase()));
    const key = `${m[1]}|${first}`;
    const step = known.get(key);
    if (!listening.has(img)) {
      listening.add(img);
      img.addEventListener('load', onLoad);
      img.addEventListener('error', onError);
      owned.add(new WeakRef(img));
      if (owned.size >= prune) {
        for (const ref of owned) if (!ref.deref()) owned.delete(ref);
        prune = Math.max(1000, owned.size * 2);
      }
    }
    const next = { source: src, original: marked(src), id: m[1], steps: ladders[first], key, step: Math.max(step ?? 0, 0), frame: '', showing: 'frame', fit: img.style.objectFit, failed: false };
    state.set(img, next);
    if (step === -1) { next.failed = true; setOriginal(img, next); }
    else setFrame(img, next);
  };
  // CSS backgrounds (the masthead ad's player poster) can't take a still: the uploader's image,
  // marked so the rule list lets it through.
  const URLS = /url\((["']?)(.*?)\1\)/g;
  const checkBackground = el => {
    const bg = el.style.backgroundImage;
    if (!bg || !bg.includes('ytimg.com/vi')) return;
    const next = bg.replace(URLS, (all, q, url) => (THUMB.test(url) && !isMarked(url) ? `url("${marked(url)}")` : all));
    if (next !== bg) el.style.backgroundImage = next;
  };
  const BACKGROUND = '[style*="ytimg.com/vi"]';
  const pictureImgs = source => (source.parentElement?.tagName === 'PICTURE' ? source.parentElement.getElementsByTagName('img') : []);

  const scan = (node, seen) => {
    if (node.nodeType !== 1) return;
    if (node.tagName === 'IMG') { check(node, seen); return; }
    if (node.tagName === 'SOURCE') { for (const img of pictureImgs(node)) check(img, seen); return; }
    if (node.hasAttribute('style')) checkBackground(node);
    if (!node.firstElementChild) return;
    for (const img of node.getElementsByTagName('img')) check(img, seen);
    for (const el of node.querySelectorAll(BACKGROUND)) checkBackground(el);
  };
  const observer = new MutationObserver(records => {
    // A single inserted card can also report its picture sources and src changes.
    // Read the final sources once per image. Avoid sets for single and style-only batches.
    let seen;
    for (const r of records) {
      if (r.type === 'attributes') {
        const t = r.target;
        if (r.attributeName === 'style') { checkBackground(t); continue; }
        if (records.length > 1) seen ??= new Set();
        if (t.tagName === 'IMG') check(t, seen);
        else if (t.tagName === 'SOURCE') for (const img of pictureImgs(t)) check(img, seen);
      }
      else for (const n of r.addedNodes) {
        if (n.nodeType !== 1) continue;
        if (records.length > 1) seen ??= new Set();
        scan(n, seen);
      }
    }
  });
  observer.observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['src', 'srcset', 'style'] });
  if (document.documentElement) scan(document.documentElement);

  // One floating button, outside YouTube's components, over the hovered thumbnail.
  const BOX = 'yt-thumbnail-view-model, ytd-thumbnail, ytd-playlist-thumbnail, ytm-thumbnail-cover, a';
  const build = () => {
    host = document.createElement('angl-youtube-frame');
    const root = host.attachShadow({ mode: 'closed' });
    // Built node by node: assigning innerHTML on YouTube pages throws.
    const style = document.createElement('style');
    style.textContent = `
      button { position: fixed; z-index: 2147483647; display: none; margin: 0; padding: 3px 7px;
        font: 500 12px/16px Roboto, system-ui, sans-serif; color: #fff; background: rgba(0,0,0,.72);
        border: 0; border-radius: 4px; cursor: pointer; }
      button:hover { background: rgba(0,0,0,.88); }`;
    button = document.createElement('button');
    button.type = 'button';
    root.append(style, button);
    button.addEventListener('click', e => {
      e.preventDefault(); e.stopPropagation();
      const s = hovered && state.get(hovered);
      if (!s || s.failed) { hide(); return; }
      if (s.showing === 'frame') setOriginal(hovered, s); else setFrame(hovered, s);
      button.textContent = s.showing === 'frame' ? 'Original' : 'Frame';
    });
    document.documentElement.append(host);
  };
  const passive = { capture: true, passive: true };
  const hide = () => {
    if (!hovered) return;
    hovered = null;
    rect = null;
    button.style.display = 'none';
    removeEventListener('pointermove', move, passive);
    removeEventListener('scroll', hide, passive);
    removeEventListener('blur', hide);
  };
  const place = (img, box) => {
    if (!host || !host.isConnected) build();
    if (!hovered) {
      addEventListener('pointermove', move, passive);
      addEventListener('scroll', hide, passive);
      addEventListener('blur', hide);
    }
    hovered = img;
    rect = box.getBoundingClientRect();
    button.textContent = state.get(img).showing === 'frame' ? 'Original' : 'Frame';
    button.style.left = `${rect.left + 6}px`;
    button.style.top = `${rect.top + 6}px`;
    button.style.display = 'block';
  };
  const over = e => {
    if (e.target === host) return;
    const box = e.target.closest?.(BOX);
    const img = box && (box.tagName === 'IMG' ? box : box.querySelector('img'));
    if (img && img !== hovered && state.get(img)?.failed === false) place(img, box);
  };
  // YouTube's hover preview covers the thumbnail. Compare against the cached bounds
  // without requesting an animation frame or reading layout on every pointer move.
  const move = e => {
    const { clientX: x, clientY: y } = e;
    if (rect && (x < rect.left || x > rect.right || y < rect.top || y > rect.bottom)) hide();
  };
  // Keep observing blocked image URLs in background tabs. Only the hover UI can sleep.
  const visibility = () => {
    if (document.hidden) {
      hide();
      removeEventListener('pointerover', over, passive);
    } else addEventListener('pointerover', over, passive);
  };
  document.addEventListener('visibilitychange', visibility);
  visibility();

  window.anglYouTubeFrames = {
    // Setting turned off (the rule list is already gone): put the originals back and let go,
    // in detached imgs too (YouTube reattaches recycled cards later, after the observer stops).
    stop() {
      observer.disconnect();
      hide();
      document.removeEventListener('visibilitychange', visibility);
      removeEventListener('pointerover', over, passive);
      host?.remove();
      for (const ref of owned) {
        const img = ref.deref();
        if (!img) continue;
        img.removeEventListener('load', onLoad);
        img.removeEventListener('error', onError);
        const s = state.get(img);
        if (s) restore(img, s);
      }
      owned.clear();
      window.anglYouTubeFrames = undefined;
    },
  };
})();

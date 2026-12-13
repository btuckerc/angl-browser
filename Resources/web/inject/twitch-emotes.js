(() => {
  if (!/^(www\.|m\.)?twitch\.tv$/.test(location.hostname)) return;
  const channelFromURL = () => {
    const p = location.pathname.split('/').filter(Boolean);
    return p[0] === 'popout' ? p[1] : p[0];
  };
  let switched = false;
  let channel, path, list, map, observer, poll, request;
  let frame = 0, iterator, text;
  const queued = new Set();
  // A native emote's size (28px at 100%); badges, the other images in a chat line, are smaller.
  const nativeHeight = () => {
    const img = list.querySelector('[data-a-target="emote-name"] img, img.chat-line__message--emote');
    return img ? (img.getBoundingClientRect().height || img.height || 28) : 28;
  };
  // No provider requests on pages without chat. Identity matters on rapid A → B → A switches.
  const fetchMap = async () => {
    const token = request = {};
    try {
      // During client-side navigation Twitch changes the URL before replacing the header.
      // Trust the page ID only before the first channel switch, then resolve by login.
      const node = switched ? null : document.querySelector('[data-a-target="chat-room-header-label"], [data-a-target="chat-room-header"]');
      const id = node?.getAttribute('data-channel-id') || node?.getAttribute('data-a-channel-id') || null;
      const result = await window.webkit.messageHandlers.anglTwitchEmotes.postMessage({channel, id});
      if (token !== request || !result || !Object.keys(result).length) return;
      map = result;
      if (!document.hidden) tick();
    } catch (_) {}
  };
  const makeImg = (code, emote) => {
    const img = document.createElement('img');
    img.alt = code; img.title = code;
    img.loading = 'lazy'; img.decoding = 'async'; img.referrerPolicy = 'no-referrer';
    img.srcset = `${emote.url1x} 1x, ${emote.url2x} 2x`; img.src = emote.url1x;
    img.dataset.anglEmote = code; img.style.height = `${emoteHeight()}px`; img.style.width = 'auto'; img.style.verticalAlign = 'middle';
    return img;
  };
  const process = text => {
    const parts = text.nodeValue.split(/(\s+)/);
    // Most messages are plain text. Walk the ancestors only for actual matches.
    if (!parts.some(part => Object.hasOwn(map, part)) ||
        text.parentElement?.closest('a,button,input,textarea,[contenteditable="true"],img,[data-a-target="chat-message-username"],[data-a-target="chat-message-mention"],[data-a-target="emote-name"]')) return;
    const frag = document.createDocumentFragment();
    let previous = null, plain = '';
    for (const part of parts) {
      const e = Object.hasOwn(map, part) && map[part];
      // Append each run of ordinary text once instead of a DOM node for every word and space.
      if (!e) { plain += part; continue; }
      if (plain) { frag.append(plain); plain = ''; previous = null; }
      const img = makeImg(part, e);
      if (e.zeroWidth && previous) {
        const wrap = document.createElement('span'); wrap.className = 'angl-zero-emote';
        wrap.style.cssText = 'display:inline-block;position:relative;vertical-align:middle;line-height:1';
        previous.style.visibility = 'hidden'; wrap.append(previous);
        img.style.cssText += ';position:absolute;left:0;top:0'; wrap.append(img); frag.append(wrap); previous = wrap;
      } else { frag.append(img); previous = img; }
    }
    if (plain) frag.append(plain);
    text.replaceWith(frag);
  };
  // Measuring forces a layout, and every replaced text node dirties it again: measure once per frame.
  let height = 0;
  const emoteHeight = () => height || (height = nativeHeight());
  // Yield during a remount or a burst instead of building a text array for the entire
  // backlog. NodeIterator survives DOM removals. Advance before replacing the text.
  const flush = () => {
    frame = 0; height = 0;
    if (document.hidden) { detach(); return; }
    if (location.pathname !== path || !list?.isConnected) tick();
    if (!observer || frame) return; // A newly mounted list already scheduled its scan.
    const until = performance.now() + 2;
    let steps = 0;
    while (text || queued.size) {
      if (!text) {
        const root = queued.values().next().value;
        queued.delete(root);
        if (root.isConnected) {
          iterator = document.createNodeIterator(root, NodeFilter.SHOW_TEXT);
          text = iterator.nextNode();
        }
      }
      if (text) {
        const node = text;
        text = iterator.nextNode();
        if (node.isConnected) process(node);
      }
      if (!text) iterator = null;
      if (++steps % 8 === 0 && (steps >= 96 || performance.now() >= until)) break;
    }
    if (text || queued.size) frame = requestAnimationFrame(flush);
  };
  const enqueue = node => {
    if (queued.has(list) || document.hidden) return;
    // React often inserts a message and several of its children in the same batch.
    for (let p = node; p && p !== list; p = p.parentElement) if (queued.has(p)) return;
    if (queued.size >= 256) { queued.clear(); node = list; }
    queued.add(node);
    if (!frame) frame = requestAnimationFrame(flush);
  };
  const detach = () => {
    observer?.disconnect();
    if (frame) cancelAnimationFrame(frame);
    frame = 0; queued.clear();
    iterator = text = observer = list = null;
  };
  const tick = () => {
    if (location.pathname !== path) {
      const next = channelFromURL();
      if (path !== undefined && channel !== next) switched = true;
      path = location.pathname;
      if (next !== channel) {
        detach();
        channel = next; map = request = null;
      }
    }
    if (!channel) return;
    if (!list?.isConnected) {
      if (list) detach();
      list = document.querySelector('[data-a-target="chat-scrollable-area__message-container"], [data-test-selector="chat-scrollable-area__message-container"]');
    }
    if (!list || observer) return;
    if (!map) {
      if (!request) fetchMap();
      return;
    }
    observer = new MutationObserver(records => {
      for (const r of records) for (const n of r.addedNodes) {
        if (n.nodeType === 1 && !n.hasAttribute('data-angl-emote') && !n.classList.contains('angl-zero-emote')) enqueue(n);
      }
    });
    observer.observe(list, {childList: true, subtree: true});
    enqueue(list);
  };
  // Hidden WebKit tabs can suspend animation frames. Don't retain chat mutations or
  // detached messages until the next frame. Scan the current list once on return.
  const watch = () => {
    clearInterval(poll);
    if (document.hidden) { detach(); return; }
    tick();
    poll = setInterval(tick, 1000);
  };
  document.addEventListener('visibilitychange', watch);
  watch();
})();

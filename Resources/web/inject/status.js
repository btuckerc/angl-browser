// Runs in angl's isolated content world in every frame. Reports the link under the pointer
// (status line) and the link a context menu opened on (for "Open in …" menu items).
(() => {
  if (window.__anglStatus) return;
  window.__anglStatus = true;
  const post = (type, href) => {
    try {
      window.webkit.messageHandlers.anglStatus.postMessage({ type, href });
    } catch (_) {}
  };
  // A link may stand outside the shadow tree the node is in.
  const linkAt = (node) => {
    while (node) {
      const a = node.closest?.("a[href]");
      if (a) return a.href;
      // Not `.host` of any root: a page's <form name="host"> is document.host.
      const root = node.getRootNode();
      node = root instanceof ShadowRoot ? root.host : null;
    }
    return null;
  };
  let current = null;
  // Moves within a shadow tree end at its root, so the reader has its own watched. In other trees links go unreported.
  const watch = (root) => {
    root.addEventListener("mouseover", (e) => {
      const href = linkAt(e.target);
      if (href !== current) {
        current = href;
        post("hover", href);
      }
    }, true);
    root.addEventListener("mouseout", (e) => {
      if (current && !linkAt(e.relatedTarget)) {
        current = null;
        post("hover", null);
      }
    }, true);
  };
  watch(document);
  globalThis.__anglWatchLinks = watch;
  document.addEventListener("contextmenu", (e) => {
    try {
      window.webkit.messageHandlers.anglStatus.postMessage({
        type: "context", href: linkAt(e.composedPath()[0]), selection: String(getSelection() ?? "").trim().slice(0, 500),
      });
    } catch (_) {}
  }, true);
  // Writing in a longer field keeps the tab from being unloaded or archived with the text in it.
  document.addEventListener("input", function edited(e) {
    const field = e.composedPath()[0];
    if (!e.isTrusted || !(field instanceof HTMLTextAreaElement || field?.isContentEditable)) return;
    document.removeEventListener("input", edited, true);
    post("edited");
  }, true);
  // Playing media keeps a tab from being unloaded or archived. Each frame reports under its own id;
  // the app keeps one record per reporting frame and drops it when the frame goes away.
  const frame = Math.random().toString(36).slice(2);
  let playing = false;
  let reported = false;
  const sendMedia = (extra) => {
    try {
      window.webkit.messageHandlers.anglStatus.postMessage({ type: "media", frame, playing, ...extra });
    } catch (_) {}
  };
  // Cards and previews constantly change sources. One known playing element is
  // enough to keep a frame alive, and mustn't keep a detached player in memory.
  let witness;
  const active = (m) => m instanceof HTMLMediaElement && m.isConnected && m.ownerDocument === document && !m.paused && !m.ended;
  const check = (event) => {
    const previous = witness?.deref();
    if (active(previous)) return;
    let media = event.target;
    if (!active(media)) {
      if (!playing && event.type !== "pageshow") return;
      media = null;
      for (const element of document.querySelectorAll("audio, video")) {
        if (active(element)) { media = element; break; }
      }
    }
    witness = media ? new WeakRef(media) : undefined;
    const now = !!media;
    if (now === playing) return;
    playing = now;
    reported = true;
    sendMedia();
  };
  // emptied: load() or a new src resets a playing element without a pause event.
  ["play", "pause", "ended", "emptied"].forEach((event) => document.addEventListener(event, check, true));
  // Going away (or into the back/forward cache): drop the record. A cached page can come back with
  // its media already playing and no play event, so pageshow re-checks.
  addEventListener("pagehide", () => {
    witness = undefined;
    if (!reported) return;
    playing = false;
    reported = false;
    sendMedia({ gone: true });
  });
  addEventListener("pageshow", check);
})();

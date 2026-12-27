// YouTube watch pages, page world, main frame: when the page changes size (the sidebar opens or
// closes), YouTube works out its side column only 200 ms later, and the video changes size a second
// time. Asking its own code at once makes that one change; its later run finds nothing to do.
// A hidden page hears of no new size before it is shown again, too late for its first picture: angl
// says so (`anglresize`) when it has given it one.
(() => {
  if (window.__anglYouTubeResize) return;
  window.__anglYouTubeResize = true;
  let laidOut = `${innerWidth}x${innerHeight}`;
  const fit = () => {
    const now = `${innerWidth}x${innerHeight}`;
    if (now === laidOut) return;
    laidOut = now;
    try {
      const page = document.querySelector('ytd-watch-flexy');
      const watch = page?.polymerController ?? page?.inst ?? page;
      const size = watch?.windowSize_;
      // Only while YouTube's code looks as it did when this was written.
      if (typeof watch?.onWindowResized_ !== 'function' || typeof size?.width !== 'number' || typeof size.height !== 'number') return;
      watch.onWindowResized_({ ...size, width: innerWidth, height: innerHeight }, true);
    } catch { /* YouTube does it itself, a moment later. */ }
  };
  addEventListener('resize', fit);
  addEventListener('anglresize', fit);
})();

// YouTube quality, page world, main frame: when a video starts playing, the player gets the
// preferred quality (content.youtubeQuality), capped at what the video has, as if picked in its
// quality menu. Once per video, so a quality chosen by hand afterwards stays.
(() => {
  if (window.__anglYouTubeQuality) return;
  window.__anglYouTubeQuality = true;
  const want = '__ANGL_YT_QUALITY__';
  const order = ['tiny', 'small', 'medium', 'large', 'hd720', 'hd1080', 'hd1440', 'hd2160', 'hd2880', 'highres'];
  const cap = order.indexOf(want);
  if (cap < 0) return;
  let done = '';
  const inAd = player => player.classList?.contains('ad-showing') || player.classList?.contains('ad-interrupting');
  const apply = (e) => {
    if (e.target.localName !== 'video') return;
    const player = document.getElementById('movie_player');
    if (!player?.contains(e.target) || inAd(player) || typeof player.getAvailableQualityLevels !== 'function') return;
    const id = player.getVideoData?.()?.video_id;
    if (!id || id === done) return;
    // Best first; 'auto' and unknown names don't count.
    const levels = player.getAvailableQualityLevels();
    if (!Array.isArray(levels)) return;
    const pick = levels.find((q) => { const i = order.indexOf(q); return i >= 0 && i <= cap; });
    const range = typeof player.setPlaybackQualityRange === 'function';
    const direct = typeof player.setPlaybackQuality === 'function';
    if (!pick || (!range && !direct)) return;
    done = id;
    let rangeAccepted = false;
    // Keep the fixed range even if Auto happens to be at the preferred level.
    // Avoid asking for a second switch when the range already took effect.
    if (range) {
      try {
        player.setPlaybackQualityRange(pick, pick);
        rangeAccepted = true;
        if (!direct) return;
        const current = player.getPlaybackQuality?.();
        if (current === pick) return;
        // Give a queued range change one microtask to settle. Never chase a
        // different video or a quality choice made before the fallback runs.
        const video = e.target;
        Promise.resolve().then(() => {
          try {
            if (done !== id || document.getElementById('movie_player') !== player || !player.contains(video) ||
                inAd(player) || player.getVideoData?.()?.video_id !== id || player.getPlaybackQuality?.() !== current) return;
            player.setPlaybackQuality(pick);
          } catch { /* The range was already accepted. */ }
        });
        return;
      } catch {
        if (!direct) { done = ''; return; }
      }
    }
    // A successful range request may settle later, even if the direct setter throws.
    try { player.setPlaybackQuality(pick); } catch { if (!rangeAccepted) done = ''; }
  };
  // Media events don't bubble; capture sees every video's.
  document.addEventListener('playing', apply, true);
})();

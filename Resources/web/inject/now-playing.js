// Body of an async function in angl's world, run in each frame that has reported media: what the
// sidebar's player shows for this frame, or null. `action` 'toggle' plays or pauses it first.
const audible = (m) => !m.paused && !m.ended && !m.muted && m.volume > 0;
// Interface sounds and short previews aren't something to come back to. A live stream has no end.
const long = (m) => !(m.duration < 20);
const known = window.__anglNowPlaying?.deref();
const m = [...document.querySelectorAll('audio, video')].find((m) => audible(m) && long(m)) ?? (known?.isConnected && known.readyState > 0 ? known : null);
if (!m) return null;
window.__anglNowPlaying = new WeakRef(m);
if (action === 'toggle') { if (m.paused) await m.play(); else m.pause(); }
const about = navigator.mediaSession?.metadata;
return {
  title: String(about?.title ?? '').slice(0, 200), artist: String(about?.artist ?? '').slice(0, 200), paused: m.paused,
  video: m instanceof HTMLVideoElement && m.videoWidth > 0 && !m.disablePictureInPicture,
};

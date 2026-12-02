// A deck: one song on one audio element, through a fixed DJ channel strip in Web Audio.
//
//   element → trim (leveling) → low / mid / high EQ → high-pass → low-pass ─┬→ fader → master
//                                                                          └→ echo send → echo bus
//
// Everything that moves during a mix (fader, EQ, filters, echo send) is an AudioParam, so a whole mix
// is written into the audio clock in one go and plays out on the audio thread — on time even when the
// phone is locked and the app's own timers are asleep (that's what made mixes fail in CarPlay).
import { trackSrc } from '../analysis.js';

export const IOS = /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
export const SILENT = 'data:audio/wav;base64,UklGRigAAABXQVZFZm10IBIAAAABAAEARKwAAIhYAQACABAAAABkYXRhAgAAAAEA';
export const dbToLin = (db) => Math.pow(10, db / 20);
export const KILL = -30;              // dB: an EQ band "killed"
export const HP_OFF = 10, LP_OFF = 22000;

// a smooth curve between two values: lin, in (equal-power up), out (equal-power down), s (smoothstep), exp (for frequencies)
export function curve(from, to, shape = 'lin', n = 64) {
  const c = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const x = i / (n - 1);
    if (shape === 'exp') { c[i] = from * Math.pow(to / from, x); continue; }
    const s = shape === 'in' ? Math.sin((x * Math.PI) / 2) : shape === 'out' ? 1 - Math.cos((x * Math.PI) / 2) : shape === 's' ? x * x * (3 - 2 * x) : x;
    c[i] = from + (to - from) * s;
  }
  return c;
}
// write a change into the audio clock (falls back to a plain ramp if the browser refuses the curve)
export function glide(param, from, to, t0, dur, shape = 'lin') {
  if (dur <= 0.012) { param.setValueAtTime(from, t0); param.linearRampToValueAtTime(to, t0 + Math.max(0.005, dur)); return; }
  try { param.setValueCurveAtTime(curve(from, to, shape), t0, dur); } catch (e) {
    try { param.setValueAtTime(from, t0); (shape === 'exp' ? param.exponentialRampToValueAtTime : param.linearRampToValueAtTime).call(param, to, t0 + dur); } catch (e2) { /* */ }
  }
}
export function set(param, v, t) { try { param.setValueAtTime(v, t); } catch (e) { /* */ } }
export function clear(param, t, v = null) {
  try { param.cancelScheduledValues(t); } catch (e) { /* */ }
  if (v != null) { try { param.setValueAtTime(v, t); } catch (e) { param.value = v; } }
}

function mkEl(cors) {
  const el = new Audio();
  if (cors) el.crossOrigin = 'anonymous';
  el.preload = 'auto';
  el.preservesPitch = true;
  el.setAttribute('playsinline', '');
  el.setAttribute('webkit-playsinline', '');
  return el;
}

export class Deck {
  constructor(name) {
    this.name = name;
    this.track = null;
    this.token = 0;
    // two elements, both made (and unlocked by the first tap) up front: the normal one goes through the
    // channel strip; the plain one is only for a server that won't share its audio with Web Audio
    this.els = { fx: mkEl(true), raw: mkEl(false) };
    this.el = this.els.fx;
    this.raw = false;
    this.n = null;          // the channel strip's nodes
    this.wantStart = 0;
    this.attempt = 0;
    this._good = null;
  }
  get fx() { return !this.raw && !!this.n; }
  get playingNow() { return !this.el.paused && this.el.readyState >= 2; }

  build(ctx, out, echoIn) {
    if (this.n) return;
    const g = () => ctx.createGain(), bq = (type, f, q = 0.7) => { const b = ctx.createBiquadFilter(); b.type = type; b.frequency.value = f; b.Q.value = q; return b; };
    const n = {
      src: ctx.createMediaElementSource(this.els.fx),
      trim: g(),
      low: bq('lowshelf', 220), mid: bq('peaking', 1000, 0.8), high: bq('highshelf', 3800),
      hp: bq('highpass', HP_OFF, 0.7), lp: bq('lowpass', LP_OFF, 0.7),
      fader: g(), send: g(),
    };
    n.send.gain.value = 0;
    n.src.connect(n.trim).connect(n.low).connect(n.mid).connect(n.high).connect(n.hp).connect(n.lp);
    n.lp.connect(n.fader).connect(out);
    n.lp.connect(n.send).connect(echoIn);
    this.n = n;
    this.ctx = ctx;
  }
  // every knob back to neutral (fader to `fader`), cancelling anything still scheduled
  reset(fader = null, smooth = false) {
    if (!this.n) return;
    const n = this.n, t = this.ctx.currentTime;
    const put = (p, v) => { clear(p, t); if (smooth && Math.abs(p.value - v) > 0.01) { p.setValueAtTime(p.value, t); p.setTargetAtTime(v, t, 0.08); } else p.setValueAtTime(v, t); };
    put(n.low.gain, 0); put(n.mid.gain, 0); put(n.high.gain, 0);
    put(n.hp.frequency, HP_OFF); put(n.lp.frequency, LP_OFF); n.hp.Q.value = 0.7; n.lp.Q.value = 0.7;
    put(n.send.gain, 0);
    if (fader != null) put(n.fader.gain, fader);
    this.el.preservesPitch = true;
  }
  setFader(v) {
    if (this.n) { clear(this.n.fader.gain, this.ctx.currentTime, v); return; }
    this.el.volume = Math.max(0, Math.min(1, v));
  }
  // a quick, click-free move of the fader, in the audio clock
  fadeTo(v, dur = 0.05, shape = 'lin') {
    if (!this.n) { this.el.volume = Math.max(0, Math.min(1, v)); return; }
    const p = this.n.fader.gain, t = this.ctx.currentTime;
    const from = p.value;
    clear(p, t, from);
    glide(p, from, v, t + 0.003, dur, shape);
  }
  // plain element (no Web Audio): only for servers that refuse cross-origin audio
  use(raw) {
    if (this.raw === raw) return;
    try { this.el.pause(); } catch (e) { /* */ }
    this.raw = raw;
    this.el = raw ? this.els.raw : this.els.fx;
  }
  load(track, at = 0, src = null) {
    this.token++;
    if (!src) this.attempt = 0;
    if (this._good?.id !== track?.id) this._good = null;
    this.track = track;
    this.loadedAt = performance.now();
    const el = this.el;
    for (const e of Object.values(this.els)) if (e !== el) { e._tail = false; try { e.pause(); } catch (er) { /* */ } }
    el._tail = false;
    el.playbackRate = 1; el.defaultPlaybackRate = 1; el.preservesPitch = true;
    el.src = (src || trackSrc(track)) + (at > 0.05 ? `#t=${at.toFixed(3)}` : '');
    el.load();
    this.wantStart = at;
    if (at > 0.05) {
      const tok = this.token;
      el.addEventListener('loadedmetadata', () => { if (tok === this.token && Math.abs(el.currentTime - at) > 0.25) { try { el.currentTime = at; } catch (e) { /* */ } } }, { once: true });
    }
  }
  // the song is done with this deck. iPhone: never empty a player right after it played — that's what
  // made iOS think the music ended (CarPlay "paused", the next song not starting). It's already silent;
  // it's just paused a moment later, and keeps its source until the deck is needed again.
  release(delay = IOS ? 2500 : 300) {
    this.token++;
    this.track = null;
    const el = this.el, tok = this.token;
    el._tail = true;
    setTimeout(() => { if (el._tail && this.token === tok) { el._tail = false; try { el.pause(); } catch (e) { /* */ } } }, delay);
  }
  unload() {
    this.token++;
    this.track = null;
    for (const e of Object.values(this.els)) { e._tail = false; try { e.pause(); } catch (er) { /* */ } }
    if (!IOS) { this.el.removeAttribute('src'); try { this.el.load(); } catch (e) { /* */ } }
  }
}

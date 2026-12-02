// The mixer: turns a plan into knob moves on both decks, written into the audio clock all at once.
// After `schedule()` nothing in a mix depends on the app's timers (which iOS slows to a crawl when the
// phone is locked or in CarPlay): fades, EQ swaps, filter sweeps and the echo all happen on the audio
// thread, exactly on the bar. The app only keeps the two songs' beats locked (small speed nudges).
import { KILL, HP_OFF, LP_OFF, glide, set, clear, curve } from './deck.js';

const clamp = (v, a, b) => Math.max(a, Math.min(b, v));

// where the next song should be when this song is at `aPos`
export const expectedB = (p, aPos) => p.bStart + (aPos - p.mixStart) * p.rate;

// how long after the move the mixer keeps its hands on the knobs (filters still opening, echo ringing)
export function tailOf(p) {
  if (p.kind === 'washout') return p.beat * 8;
  if (p.style === 'echo' || p.kind === 'riser' || p.kind === 'chop' || p.kind === 'brake') return p.beat * 4;
  return 0.15;
}

// eng: { ctx, echo: { delay, fb }, noise() } · A = deck playing now, B = the next song (already playing, silent)
// T0 = audio-clock time when A reaches p.mixStart
export function schedule(eng, p, A, B, T0) {
  const ctx = eng.ctx, a = A.n, b = B.n, D = Math.max(0.03, p.overlap), beat = p.beat || 0.5, TL = T0 + D;
  const now = ctx.currentTime;
  for (const n of [a, b]) for (const prm of [n.fader.gain, n.low.gain, n.mid.gain, n.high.gain, n.hp.frequency, n.lp.frequency, n.send.gain, n.hp.Q]) clear(prm, now, prm.value);
  // the next song waits at zero, already shaped for how it comes in
  set(b.fader.gain, 0, now);
  const at = (f) => T0 + D * f;
  switch (p.style === 'trick' ? p.kind : p.style) {
    case 'blend': {
      const sw = at(p.swapAt ?? 0.5), mid = at(p.midSwapAt ?? 0.5), keySafe = p.keySafe !== false;
      // in: next song rises under this one with no bass and soft highs (and soft mids when the keys clash)
      set(b.low.gain, KILL, now); set(b.high.gain, -9, now); set(b.mid.gain, keySafe ? 0 : -7, now);
      glide(b.fader.gain, 0, 0.92, T0, D * 0.3, 'in');
      glide(b.high.gain, -9, 0, T0 + D * 0.1, D * 0.4, 'lin');
      // the bass swap: one clean switch on the bar line (two basses at once is mud; both cut is a hole)
      glide(a.low.gain, 0, KILL, sw, 0.02); glide(b.low.gain, KILL, 0, sw, 0.02);
      // the mids (where the voices are) hand over when the next song starts singing
      glide(a.mid.gain, 0, p.vocalSwap ? -10 : -5, mid, beat, 'lin');
      if (!keySafe) glide(b.mid.gain, -7, 0, mid, beat, 'lin');
      // out: this song leaves over the second half, its low end and air going first
      glide(a.fader.gain, 1, 0.92, at(0.25), D * 0.05, 'lin');
      glide(a.fader.gain, 0.92, 0, at(0.55), D * 0.45, 'out');
      glide(a.high.gain, 0, -8, at(0.65), D * 0.35, 'lin');
      glide(a.hp.frequency, HP_OFF, 160, at(0.6), D * 0.4, 'exp');
      glide(b.fader.gain, 0.92, 1, at(0.7), D * 0.3, 'lin');
      break;
    }
    case 'filter': {
      // tempos too far apart to beat-match: this song is low-passed away while the next opens from a high-pass
      set(b.hp.frequency, 1400, now); set(b.low.gain, KILL, now);
      glide(a.lp.frequency, LP_OFF, 320, T0, D, 'exp');
      glide(a.fader.gain, 1, 0, at(0.4), D * 0.6, 'out');
      glide(b.fader.gain, 0, 1, T0, D * 0.6, 'in');
      glide(b.hp.frequency, 1400, HP_OFF, T0, D * 0.75, 'exp');
      glide(b.low.gain, KILL, 0, at(0.7), D * 0.15, 'lin');
      break;
    }
    case 'crossfade': glide(a.fader.gain, 1, 0, T0, D, 'out'); glide(b.fader.gain, 0, 1, T0, D, 'in'); break;
    case 'gapless': glide(a.fader.gain, 1, 0, T0, 0.03); glide(b.fader.gain, 0, 1, T0, 0.03); break;
    case 'echo': {
      // the last beats are thrown into a tempo-synced echo, the next song lands on the 1 as it rings out
      echoOut(eng, p, a, T0, TL, 0.9);
      glide(a.hp.frequency, HP_OFF, 320, T0, D, 'exp');
      slam(b, TL);
      break;
    }
    case 'riser': {
      // a noise riser climbs while this song thins out, then the drop
      riser(eng, T0, TL);
      glide(a.hp.frequency, HP_OFF, 900, T0, D, 'exp');
      glide(a.low.gain, 0, KILL, T0, D, 'lin');
      glide(a.fader.gain, 1, 0.85, T0, D, 'lin');
      echoOut(eng, p, a, TL - beat, TL, 0.6);
      slam(b, TL);
      break;
    }
    case 'chop': {
      // the beat is chopped tighter and tighter (¼ → ⅛ → 1/16) into the drop
      const steps = [];
      for (let k = 0; k < 2; k++) steps.push([beat, 0.6]);
      for (let k = 0; k < 2; k++) steps.push([beat / 2, 0.55]);
      for (let k = 0; k < 2; k++) steps.push([beat / 4, 0.5]);
      for (let k = 0; k < 4; k++) steps.push([beat / 8, 0.5]);
      let t = T0;
      for (const [len, on] of steps) { if (t + len > TL + 1e-3) break; set(a.fader.gain, 1, t); set(a.fader.gain, 0.0001, t + len * on); t += len; }
      set(a.fader.gain, 0, TL - 0.01);
      glide(a.hp.frequency, HP_OFF, 600, T0, D, 'exp');
      slam(b, TL);
      break;
    }
    case 'brake': {
      // vinyl brake: the record slows to a stop (the app slows the player; this is the safety fade)
      glide(a.fader.gain, 1, 0, T0 + D * 0.7, D * 0.3, 'out');
      slam(b, TL);
      break;
    }
    case 'washout': {
      // a resonant filter sweep washes this song away into an echo, the next song opens up out of it
      glide(a.hp.frequency, HP_OFF, 2600, T0, D, 'exp');
      glide(a.hp.Q, 0.7, 7, T0, D, 'lin');
      glide(a.send.gain, 0, 0.8, T0, D, 'lin');
      set(eng.echo.delay.delayTime, clamp(beat * 0.75, 0.05, 2.9), T0);
      clear(eng.echo.fb.gain, T0, 0.6);
      glide(eng.echo.fb.gain, 0.6, 0, TL + beat * 2, beat * 8, 'lin');
      glide(a.fader.gain, 1, 0, TL, 0.04);
      set(a.send.gain, 0, TL + 0.05);
      set(b.hp.frequency, 1600, now); set(b.low.gain, KILL, now);
      glide(b.fader.gain, 0, 1, TL - 0.01, 0.02);
      glide(b.hp.frequency, 1600, HP_OFF, TL, beat * 8, 'exp');
      glide(b.low.gain, KILL, 0, TL + beat * 4, 0.03);
      break;
    }
    default: glide(a.fader.gain, 1, 0, T0, D, 'out'); glide(b.fader.gain, 0, 1, T0, D, 'in');
  }
  return { T0, TL, TE: TL + tailOf(p) };
}
function slam(b, TL) { set(b.fader.gain, 0, TL - 0.012); b.fader.gain.linearRampToValueAtTime(1, TL); }
function echoOut(eng, p, a, from, TL, amt) {
  const e = eng.echo, beat = p.beat || 0.5;
  set(e.delay.delayTime, clamp(p.echoTime || beat * 0.75, 0.05, 2.9), from);
  clear(e.fb.gain, from, 0.55);
  glide(e.fb.gain, 0.55, 0, TL + beat * 2, beat * 10, 'lin');
  glide(a.send.gain, 0, amt, from, 0.01);
  glide(a.fader.gain, 1, 0, TL - 0.015, 0.015);
  set(a.send.gain, 0, TL + 0.02);
}
// white noise through a rising band-pass, getting louder: a riser
function riser(eng, T0, TL) {
  const ctx = eng.ctx;
  const src = ctx.createBufferSource(); src.buffer = eng.noise(); src.loop = true;
  const bp = ctx.createBiquadFilter(); bp.type = 'bandpass'; bp.Q.value = 1.2;
  const g = ctx.createGain(); g.gain.value = 0;
  src.connect(bp).connect(g).connect(eng.input);
  glide(bp.frequency, 350, 9000, T0, TL - T0, 'exp');
  try { g.gain.setValueCurveAtTime(curve(0.0001, 0.2, 'exp'), T0, TL - T0); } catch (e) { g.gain.linearRampToValueAtTime(0.2, TL); }
  g.gain.setValueAtTime(0.2, TL); g.gain.linearRampToValueAtTime(0, TL + 0.06);
  src.start(T0); src.stop(TL + 0.1);
  src.onended = () => { try { src.disconnect(); g.disconnect(); } catch (e) { /* */ } };
}

// keep the next song's beats on this song's beats: a silent jump while it's still inaudible, small speed
// nudges once you can hear it (a fraction of the error per second, so it never wobbles)
export function lockStep(p, A, B, audible) {
  const el = B.el;
  const exp = expectedB(p, A.el.currentTime || 0);
  if (el.paused) return false;
  if (el.seeking || el.readyState < 3) return false;
  const err = (el.currentTime || 0) - exp;
  if (Math.abs(err) > (audible ? 0.4 : 0.05)) {
    try { el.currentTime = Math.max(0, exp + (audible ? 0 : 0.03)); } catch (e) { /* */ }
    el.playbackRate = p.rate;
    return false;
  }
  // (errors under ~8 ms are noise in the clocks)
  const k = Math.abs(err) < 0.008 ? 0 : clamp(-err * 0.7, -0.045, 0.045);
  const r = p.rate * (1 + k);
  if (Math.abs(el.playbackRate - r) > 0.0004) el.playbackRate = r;
  return Math.abs(err) < 0.03;
}

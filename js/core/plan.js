// The DJ: decides HOW one song goes into the next.
//
// Like a DJ listening ahead, it lays out where this song could be left (where its music ends, where its
// outro starts, where a chorus ends) and where the next song could come in (its intro, its first big
// section, its drop), for blends of different lengths, and scores every combination:
//   · both songs on the same bar grid (tempo matched within a few %), the blend starting on a bar line
//   · the next song landing on a strong moment exactly when this one is gone
//   · energy that carries on (no hype song dropping into a ballad, no ballad jumping into a banger)
//   · keys that sit together for long blends, two vocals never singing over each other
//   · what the taste AI has learned you like
// The winner is a plan: positions in both songs + the move. The mixer plays it out in the audio clock.
import { library } from '../library.js';
import { settings } from '../settings.js';
import { keyCompat, findCue, titleEntry } from '../dj.js';
import { cachedLyrics } from '../lyrics.js';
import { brain } from '../dj-brain.js';

const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
// the same two songs always get the same dice (a plan worked out again when lyrics arrive doesn't flip)
function seeded(str) {
  let h = 1779033703 ^ str.length;
  for (let i = 0; i < str.length; i++) { h = Math.imul(h ^ str.charCodeAt(i), 3432918353); h = (h << 13) | (h >>> 19); }
  return () => { h = Math.imul(h ^ (h >>> 16), 2246822507); h = Math.imul(h ^ (h >>> 13), 3266489909); h ^= h >>> 16; return (h >>> 0) / 4294967296; };
}
const cap = (s) => s.charAt(0).toUpperCase() + s.slice(1);

// ---- what's known about a song ----
export function gridOf(t) {
  const a = library.analysis.get(t?.id);
  if (!a?.bpm || a.bpm < 50 || a.bpm > 220 || (a.bpmConf != null && a.bpmConf < 0.12)) return null;
  let bpm = a.bpm;
  const tb = library.bpmOf(t);
  if (tb && Math.abs(tb / bpm - 1) < 0.03) bpm = tb;
  const beat = 60 / bpm, bar = beat * 4;
  return { bpm, beat, bar, off: (((a.beatOffset || 0) % bar) + bar) % bar };
}
const barAt = (g, t, dir = 'near') => {
  const k = (t - g.off) / g.bar;
  const n = dir === 'up' ? Math.ceil(k - 1e-6) : dir === 'down' ? Math.floor(k + 1e-6) : Math.round(k);
  return g.off + n * g.bar;
};
export function meanLoud(a, t0, t1) {
  const L = a?.loud;
  if (!L?.length) return null;
  let s = 0, c = 0;
  for (let i = Math.max(0, Math.floor(t0 * 2)); i < Math.min(L.length, Math.ceil(t1 * 2)); i++) { s += L[i]; c++; }
  return c ? s / c : null;
}
// where the music really ends (before trailing silence / the quiet end of a fade-out)
function musicEnd(a, dur) {
  if (!a) return dur;
  let end = settings.get('skipSilence') && a.tailOut > dur * 0.5 ? Math.min(dur, a.tailOut) : dur;
  if (a.fadeOutStart && a.fadeOutStart > dur * 0.6 && a.fadeOutStart < end - 3) end = a.fadeOutStart + (end - a.fadeOutStart) * 0.55;
  return clamp(end, 1, dur);
}
// the first big, lasting rise in loudness in the first half: the drop
function findDrop(a, g) {
  const L = a?.loud;
  if (!L || L.length < 40 || !g) return null;
  const perBar = g.bar * 2;
  const mean = (i0, i1) => { let s = 0, c = 0; for (let i = Math.max(0, Math.floor(i0)); i < Math.min(L.length, Math.ceil(i1)); i++) { s += L[i]; c++; } return c ? s / c : 0; };
  let mx = 0; for (const v of L) if (v > mx) mx = v;
  const limit = Math.min(L.length * 0.5, 240);
  for (let i = Math.ceil(perBar * 4); i < limit; i++) {
    const before = mean(i - perBar * 8, i), after = mean(i, i + perBar * 4);
    if (after >= before * 1.35 && after >= mx * 0.6 && after - before >= 11) {
      let j = i, best = -1;
      for (let k = i; k < Math.min(L.length - 1, i + perBar * 4); k++) { const r = L[k + 1] - L[k]; if (r > best) { best = r; j = k + 1; } }
      const t = barAt(g, j / 2);
      return t > 6 ? t : null;
    }
  }
  return null;
}
// section boundaries on 4-bar lines: how much louder/quieter the next 8 s are than the last 8 s
function sections(a, g, from, to) {
  const out = [];
  if (!a?.loud || !g) return out;
  for (let t = barAt(g, from, 'up'); t <= to; t += g.bar * 4) {
    const before = meanLoud(a, t - 8, t), after = meanLoud(a, t, t + 8);
    if (before == null || after == null) continue;
    out.push({ t, delta: after - before, before, after });
  }
  return out;
}
// where the singing is (synced lyrics): [[start, end], …]
function vocalSpans(t) {
  const lyr = cachedLyrics(t);
  if (!lyr?.synced) return null;
  const L = lyr.lines, out = [];
  for (let i = 0; i < L.length; i++) {
    if (!L[i].text) continue;
    const next = L[i + 1]?.t ?? L[i].t + 4;
    out.push([L[i].t, Math.min(next, L[i].t + 6)]);
  }
  return out.length ? out : null;
}
const sungIn = (spans, t0, t1) => spans ? spans.reduce((s, [x, y]) => s + Math.max(0, Math.min(y, t1) - Math.max(x, t0)), 0) : 0;

// how each style of set behaves
const STYLE = {
  dj:     { beats: [16, 32], exit: { end: 3, outro: 2.6, chorus: 0, phrase: -9 }, enter: { intro: 3, section: 0.8, drop: 1 }, early: 0.8 },
  smooth: { beats: [32, 16], exit: { end: 2.6, outro: 2.8, chorus: 0.8, phrase: -1 }, enter: { intro: 3, section: 0.8, drop: 0.6 }, early: 0.72 },
  club:   { beats: [16, 32], exit: { end: 1.4, outro: 2.2, chorus: 2.4, phrase: 0.8 }, enter: { intro: 2.2, section: 1.3, drop: 2 }, early: 0.6 },
  hype:   { beats: [16, 8], exit: { end: 0.4, outro: 1.2, chorus: 3, phrase: 1.1 }, enter: { intro: 0.5, section: 2.4, drop: 3.4 }, early: 0.55 },
  wild:   { beats: [16, 8], exit: { end: 0.4, outro: 1.2, chorus: 2.8, phrase: 1.1 }, enter: { intro: 0.8, section: 2.2, drop: 3 }, early: 0.55 },
};
const MOVES = {
  blend: 'Blend', filter: 'Filter fade', crossfade: 'Crossfade', gapless: 'Gapless', echo: 'Echo out',
  riser: 'Riser into the drop', chop: 'Chop out', brake: 'Vinyl brake', washout: 'Filter washout', cut: 'Cut on the 1',
};

// opts: { durA, durB, floor, level (null | smooth | club | hype | wild), fx (can shape sound), bg (phone locked),
//         album (next track on the same album), recent (kinds of the last mixes), n (mixes so far in the set) }
export function planMix(A, B, opts) {
  const { durA, durB = B.duration || 240, floor = 0, level = null, fx = true, bg = false, album = false, recent = [], n = 0 } = opts;
  const rnd = seeded(`${A.id}>${B.id}>${opts.salt || ''}`), trickRoll = rnd();
  const mode = settings.get('transition');
  const aA = library.analysis.get(A.id), aB = library.analysis.get(B.id);
  const base = { aId: A.id, bId: B.id, aRate: 1, rate: 1, stems: null };
  const leadB = settings.get('skipSilence') && aB?.leadIn ? Math.max(0, aB.leadIn - 0.05) : 0;
  const endA = musicEnd(aA, durA);

  // ---- plain modes ----
  const gapless = () => {
    const at = Math.max(floor, (settings.get('skipSilence') && mode !== 'off' ? endA : durA) - 0.04);
    return { ...base, style: 'gapless', label: 'Gapless', mixStart: Math.min(at, durA - 0.04), mixEnd: durA, overlap: 0.04, bStart: mode === 'off' ? 0 : leadB, beats: 0 };
  };
  if (mode === 'off' || album || !durA) return gapless();
  if (mode === 'crossfade' || !fx) {
    const ov = clamp(settings.get('crossfadeSec') || 6, 1, 15);
    const end = Math.max(floor + ov, endA);
    if (end > durA) return gapless();
    return { ...base, style: 'crossfade', label: `Crossfade · ${ov}s`, mixStart: end - ov, mixEnd: end, overlap: ov, bStart: leadB, beats: 0 };
  }

  const S = STYLE[level] || STYLE.dj;
  const gA = gridOf(A), gB = gridOf(B);
  // tempo: matched by playing the next song a little faster/slower (pitch kept); half/double time lines up too
  let rate = 0, fold = 1;
  if (gA && gB) {
    let r = gA.bpm / gB.bpm;
    if (r > 1.45) { fold = 2; r /= 2; } else if (r < 0.69) { fold = 0.5; r *= 2; }
    const max = level ? 0.08 : clamp((settings.get('tempoMatchMax') || 5) / 100, 0.01, 0.12);
    if (settings.get('beatMatch') !== false && Math.abs(r - 1) <= (settings.get('tempoMatch') === false ? 0.012 : max)) rate = r;
  }
  const kc = aA?.camelot && aB?.camelot ? keyCompat(aA.camelot, aB.camelot) : null;
  const vA = vocalSpans(A), vB = vocalSpans(B);
  const eSongA = meanLoud(aA, 0, durA);

  // ---- where the next song can come in ----
  const enters = [];
  const beatIn = gB ? Math.max(0, barAt(gB, leadB, 'up') - (barAt(gB, leadB, 'up') - leadB > gB.bar * 0.6 ? gB.bar : 0)) : leadB;
  enters.push({ kind: 'intro', at: Math.max(leadB, beatIn), land: null });
  const drop = findDrop(aB, gB);
  if (drop && drop < durB * 0.5) enters.push({ kind: 'drop', land: drop });
  if (gB && aB?.loud) {
    let mx = 0; for (const v of aB.loud) if (v > mx) mx = v;
    const sec = sections(aB, gB, Math.max(8, leadB + gB.bar * 4), Math.min(durB * 0.45, 120)).find((s) => s.after >= mx * 0.72 && s.delta >= 6);
    if (sec && (!drop || Math.abs(sec.t - drop) > gB.bar * 2)) enters.push({ kind: 'section', land: sec.t });
  }
  // word play: this song sings the next song's title — the next song comes in right on it
  const wp = settings.get('djStyle') !== 'beats' && !level ? findCue(A, B) : null;

  // ---- where this song can be left (each is where the mix ENDS) ----
  const exits = [{ kind: 'end', t: gA ? barAt(gA, endA, 'down') : endA }];
  if (gA && aA?.loud) {
    const secs = sections(aA, gA, durA * 0.5, endA - gA.bar);
    // outro: the last time the energy falls away for good → blend over it (the mix STARTS there)
    const outro = [...secs].reverse().find((s) => s.delta <= -9 && s.t > durA * 0.6 && meanLoud(aA, s.t, endA) < (eSongA || 50) * 0.85);
    if (outro) exits.push({ kind: 'outro', start: outro.t });
    // the end of a big section (a chorus) — where a DJ leaves before the song repeats itself
    for (const s of secs) if (s.delta <= -7 && s.before >= (eSongA || 50) * 0.95 && s.t >= durA * S.early) exits.push({ kind: 'chorus', t: s.t });
    for (let t = barAt(gA, durA * S.early, 'up'); t < endA - gA.bar * 4; t += gA.bar * 8) exits.push({ kind: 'phrase', t });
  }

  const recentKinds = recent.slice(-3);
  const cands = [];
  const tryOne = (style, ex, en, beats, extra = {}) => {
    const beatA = gA ? gA.beat : 0.5;
    const r = rate || 1;
    // length of the move in this song's time
    const len = style === 'blend' ? beats * beatA : style === 'filter' ? clamp(beats * beatA, 6, 12) : extra.len;
    let mixStart, mixEnd;
    if (ex.start != null) { mixStart = ex.start; mixEnd = ex.start + len; } else { mixEnd = ex.t; mixStart = ex.t - len; }
    if (mixEnd > endA + 0.5 || mixEnd > durA - 0.3) return;
    if (mixStart < floor || mixStart < 8) return;
    // the next song: where it is when the move starts (it lands at `land` when the move ends)
    let bStart, land;
    if (en.land != null) { land = en.land; bStart = land - len * r; } else { bStart = en.at; land = bStart + len * r; }
    if (style === 'blend' && bStart < leadB - 0.1) return;           // a blend needs the next song's music from the start
    if (style !== 'trick' && bStart < -len * r * 0.6) return;   // (a trick keeps the next song silent until it lands)
    if (land > durB * 0.55) return;
    let s = (S.exit[ex.kind] ?? 0) + (S.enter[en.kind] ?? 0);
    const frac = mixEnd / durA;
    if (frac < S.early) s -= (S.early - frac) * 12;
    if (!level || level === 'smooth') s += frac * 1.5;
    // energy carries on
    const eBefore = meanLoud(aA, mixStart - 12, mixStart), eLand = meanLoud(aB, land, land + 12);
    if (eBefore != null && eLand != null) {
      const d = eLand - eBefore;
      if (level === 'hype' || level === 'wild' || level === 'club') { s -= Math.max(0, -d - 5) / 4; s -= Math.max(0, d - 28) / 10; } else s -= Math.abs(d) / 12;
    }
    if (style === 'blend') {
      // the next song should have music under the blend (not near-silence), and keys matter more the longer it is
      const eIn = meanLoud(aB, Math.max(0, bStart), land);
      if (eIn != null && eIn < 14) s -= 2;
      if (kc != null) s += (kc - 0.62) * 2.4 * (beats / 16);
      s -= Math.abs(r - 1) * 14;
      if (beats === S.beats[0]) s += 0.6;
      // two vocals at once: the mixer swaps the mids, but it's still better avoided
      if (vA && vB) {
        let both = 0;
        const step = len / 16;
        for (let k = 0; k < 16; k++) { const ta = mixStart + k * step, tb = bStart + k * step * r; if (sungIn(vA, ta, ta + step) > step * 0.5 && sungIn(vB, tb, tb + step * r) > step * r * 0.5) both += step; }
        s -= both * 0.35;
      }
    }
    if (extra.bonus) s += extra.bonus;
    if (level && recentKinds.includes(extra.kind || style) && (extra.kind || style) !== 'blend') s -= 1.5;
    try {
      s += brain.bonus('mix', brain.mixFeatures({
        energyGap: eBefore != null && eLand != null ? eLand - eBefore : null, leaveStrong: ex.kind === 'chorus',
        enterSection: en.kind === 'section', enterLand: en.kind === 'drop', enterIntro: en.kind === 'intro', exitFrac: frac,
        beats: style === 'blend' ? beats : 0, stretch: Math.abs(r - 1), keyFit: kc, kind: extra.kind || style, level: level || 'dj', club: level === 'club',
      }), 3);
    } catch (e) { /* */ }
    if (level) s += rnd() * 0.7;
    cands.push({ s, style, ex, en, beats, len, mixStart, mixEnd, bStart, land, ...extra });
  };

  if (rate) {
    for (const ex of exits) for (const en of enters) for (const beats of S.beats) tryOne('blend', ex, en, beats);
    // Wild (and now and then Hype): a trick instead of a blend — never early in the set, never twice
    // in a row, and only where it fits (a riser needs a drop to land on, a brake needs a phone that's awake)
    const sinceTrick = (() => { let k = 0; for (let i = recent.length - 1; i >= 0 && ['blend', 'filter', 'crossfade', 'gapless'].includes(recent[i]); i--) k++; return k; })();
    const trickOk = (level === 'wild' && n >= 2 && sinceTrick >= 2) || (level === 'hype' && n >= 3 && sinceTrick >= 3);
    const force = opts.force;
    if ((trickOk && gA && trickRoll < (level === 'wild' ? 0.45 : 0.2)) || (force && gA)) {
      const lands = enters.map((e) => ({ ...e, land: e.land ?? e.at }));
      const moves = [
        ['echo', gA.beat * 2, 1.2], ['riser', gA.bar * 2, enters.some((e) => e.kind === 'drop' || e.kind === 'section') ? 1.6 : -9], ['chop', gA.bar, 1],
        ['washout', gA.bar * 2, 1], ['brake', gA.beat * 2, bg ? -9 : 0.8],
      ];
      for (const [kind, len, bonus] of moves) {
        const lean = Math.log(Math.max(0.2, brain.kindLean?.(kind) ?? 1));
        if (!force || force === kind) for (const ex of exits) if (ex.kind === 'chorus' || ex.kind === 'phrase' || ex.kind === 'end') for (const en of lands) tryOne('trick', ex, en, 0, { kind, len, bonus: bonus + lean + (force ? 50 : 3.5) });
      }
    }
  } else {
    // tempos too far apart (or not known yet): no beat-matching — a DJ would filter-fade, or echo out
    // and drop the next song on a strong moment
    const hard = level === 'club' || level === 'hype' || level === 'wild';
    for (const ex of exits) for (const en of enters) {
      if (hard && gA) tryOne('trick', ex, { ...en, land: en.land ?? en.at }, 0, { kind: 'echo', len: gA.beat * 2, bonus: 0.6 });
      tryOne('filter', ex, en, 16);
    }
  }
  if (wp && wp.phraseEnd > floor + 2 && wp.phraseEnd < durA - 2) {
    const te = titleEntry(B);
    const land = te != null ? Math.max(leadB, te - 0.15) : (drop || enters[0].at);
    const beat = gA ? gA.beat : 0.5;
    cands.push({ s: 99, style: 'trick', kind: 'echo', mixStart: wp.phraseEnd - beat, mixEnd: wp.phraseEnd, len: beat, bStart: land - beat, land, ex: { kind: 'cue' }, en: { kind: 'title' }, cue: wp });
  }

  if (!cands.length) {
    // nothing musical fits (unknown songs, or you jumped close to the end): a clean crossfade at the end
    const ov = clamp(Math.min(8, (durA - Math.max(floor, 1)) * 0.6), 0.5, 8);
    const end = Math.min(durA - 0.1, Math.max(floor + ov, endA));
    if (end - ov < floor - 0.01 || ov < 0.6) return { ...gapless(), mixStart: Math.max(0, Math.min(durA - 0.3, Math.max(floor, endA - 0.04))) };
    return { ...base, style: 'crossfade', label: level ? `Cook It Up · ${cap(level)} · Crossfade` : 'Crossfade', mixStart: end - ov, mixEnd: end, overlap: ov, bStart: leadB, beats: 0 };
  }
  cands.sort((x, y) => y.s - x.s);
  const c = cands[0];
  const kind = c.style === 'trick' ? c.kind : c.style;
  const r = c.style === 'blend' || (c.style === 'trick' && rate) ? (rate || 1) : 1;
  const beat = gA ? gA.beat : 0.5;
  const p = {
    ...base, style: c.style === 'trick' ? (kind === 'echo' ? 'echo' : 'trick') : c.style, kind, rate: r,
    mixStart: c.mixStart, mixEnd: c.mixEnd, overlap: c.mixEnd - c.mixStart, bStart: c.bStart, land: c.land,
    beat, beats: c.beats || Math.round((c.mixEnd - c.mixStart) / beat), keyFit: kc, keySafe: kc == null || kc >= 0.6,
    enterLand: c.en.kind === 'drop', enterSection: c.en.kind === 'section', enterIntro: c.en.kind === 'intro', exitKind: c.ex.kind,
    level, score: c.s, fold,
  };
  if (c.cue) { p.cue = c.cue; p.type = 'wordplay'; p.echoTime = beat * 0.75; }
  if (p.style === 'echo') p.echoTime = beat * 0.75;
  // blends: the basses swap on the bar line nearest the middle; the mids swap when the next song starts singing
  if (p.style === 'blend') {
    const bars = Math.max(1, Math.round(p.beats / 4));
    p.swapAt = Math.max(1, Math.round(bars / 2)) / bars;
    let mid = 0.5;
    if (vB) { const first = vB.find(([x, y]) => y > c.bStart + 0.5 && x < c.land); if (first) mid = clamp((first[0] - c.bStart) / r / p.overlap, 0.2, 0.75); }
    p.midSwapAt = Math.round(mid * p.beats) / Math.max(1, p.beats);
    p.vocalSwap = !!(vA && vB);
  }
  const lead = level ? `Cook It Up · ${cap(level)}` : p.type === 'wordplay' ? 'Word play' : 'DJ mix';
  const move = p.style === 'blend' ? `${p.beats >= 32 ? 'Long blend' : 'Blend'} · ${p.beats} beats` : p.type === 'wordplay' ? `“${c.cue.phrase}”` : MOVES[kind] || kind;
  const into = p.enterLand ? ' → drop' : p.enterSection ? ' → chorus' : '';
  const tempo = Math.abs(r - 1) > 0.004 ? ` · ${r > 1 ? '+' : ''}${((r - 1) * 100).toFixed(1)}%` : '';
  p.label = `${lead} · ${move}${into}${tempo}`;
  return p;
}

// DJ Cook It Up: the crate (your library, shuffled, a mood or a journey) and how the next song is picked —
// like a DJ digging through the crate for the one that mixes best with what's playing.
import { settings } from '../settings.js';
import { library } from '../library.js';
import { clamp } from '../util.js';
import { keyCompat } from '../dj.js';
import { getLyrics, cachedLyrics } from '../lyrics.js';
import { brain } from '../dj-brain.js';
import { onlineBpm, onlineBpmCached } from '../bpm-online.js';
import { vibeFit, prepare as plexPrepare, prepareMany as plexPrepareMany, soundsLike } from '../plex-vibe.js';
import { moodOf, moodTarget, moodScore, moodFit, lyricThemeFit } from '../mood.js';
import { soundSim } from '../sound-ai.js';
import { IOS } from './deck.js';

// genres a DJ happily moves between (the set can drift, but never lurches across the map)
export const GENRE_NEAR = {
hiphop: ['rnb', 'afro', 'electronic', 'latin'], rnb: ['hiphop', 'pop', 'afro', 'jazz'], pop: ['rnb', 'electronic', 'indie', 'kpop', 'latin'],
electronic: ['pop', 'hiphop', 'afro'], latin: ['afro', 'pop', 'hiphop'], afro: ['latin', 'hiphop', 'rnb', 'electronic'],
rock: ['indie', 'metal', 'folk'], indie: ['rock', 'pop', 'folk', 'electronic'], metal: ['rock'], folk: ['indie', 'country', 'rock'],
country: ['folk', 'rock'], jazz: ['rnb', 'classical'], classical: ['jazz', 'soundtrack'], soundtrack: ['classical'], kpop: ['pop', 'electronic'], gospel: ['rnb'],
};

export function cookItUp(eng, pool = null, { keepCurrent = false, name = 'DJ Cook It Up', moods = null, journey = 10 } = {}) {
  let all = (pool || [...library.tracks.values()].filter((t) => library.visible(t))).filter((t) => (t.duration || 200) > 45);
  if (!all.length) return false;
  for (let i = all.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [all[i], all[j]] = [all[j], all[i]]; }
  eng.cookMoods = moods?.length ? moods.slice(0, 2) : null;
  eng.cookJourney = journey;
  if (eng.cookMoods?.length === 1 && all.length > 30) {
    // one mood: the set plays from the songs that fit it best (the top ~2/3)
    const m = eng.cookMoods[0];
    all = all.map((t) => [t, moodFit(t, m)]).sort((a, b) => b[1] - a[1]).slice(0, Math.max(30, Math.round(all.length * 0.65))).map(([t]) => t);
    for (let i = all.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [all[i], all[j]] = [all[j], all[i]]; }
  }
  if (!keepCurrent && eng.cookMoods) {
    // the first song is right in the starting mood
    const m = eng.cookMoods[0];
    const top = all.slice(0, 200).map((t, i) => [i, moodFit(t, m) + (library.likes.has(t.id) ? 0.1 : 0)]).sort((a, b) => b[1] - a[1]).slice(0, 8);
    const pickI = top[Math.floor(Math.random() * top.length)]?.[0] ?? 0;
    if (pickI > 0) all.unshift(...all.splice(pickI, 1));
  } else if (!keepCurrent) {
    // start somewhere it knows sounds good: a liked / often-played song from the crate
    const fav = all.findIndex((t) => library.likes.has(t.id) || (library.stats[t.id]?.p || 0) >= 3);
    if (fav > 0 && fav < 80) all.unshift(...all.splice(fav, 1));
  }
  const cur = keepCurrent && eng.track;
  if (cur) all = [cur, ...all.filter((t) => t.id !== cur.id)];
  // Cook It Up only applies to this queue: your normal DJ settings aren't touched
  if (settings.get('transition') !== 'smart') { eng._cookPrevTransition = settings.get('transition'); settings.set('transition', 'smart'); }
  eng.cookSalt = Math.random().toString(36).slice(2);
  plexPrepare(all[0]); plexPrepareMany(all.slice(1, 40));
  eng.cookHist = []; eng.cookHistLong = []; eng._cookPicked = new Set(); eng._userNext = new Set(); eng._cookN = 0;
  (async () => { for (const t of all.slice(1, 60)) { if (!eng.cookMode) break; if (!library.bpmOf(t)) await onlineBpm(t).catch(() => 0); } })();
  if (cur && eng.playing) {
    // keep the song that's playing; the set continues from it
    eng.queue = all.slice(0, 400).map((t) => t.id); eng.index = 0; eng.origQueue = null;
    eng.context = { type: 'cook', name }; eng.invalidateNext(); eng.emit('queue'); eng.saveNow();
  } else eng.playTracks(all.slice(0, 400), 0, { context: { type: 'cook', name } });
  return true;
}

export function cookPickNext(eng) {
  const i = eng.index + 1;
  if (i >= eng.queue.length || eng.repeat === 'one' || eng._userNext?.has(eng.queue[i])) return;
  const cur = eng.cur.track;
  if (!cur) return;
  const tempo = (t) => library.bpmOf(t) || onlineBpmCached(t) || 0;
  // a song's energy: measured when it has been (its loudness curve), otherwise worked out from what's
  // known about it (genre, tempo, lyrics, the sound AI) — so an unmeasured ballad can't sneak in after
  // a banger just because nobody measured it
  const energyM = (t) => { const L = library.analysis.get(t.id)?.loud; if (!L?.length) return null; let s2 = 0; for (const v of L) s2 += v; return s2 / L.length; };
  const energyEst = (t) => { const m = moodOf(t); if (!m) return null; return 38 + 48 * (Math.max(m.party, m.hype) * 0.65 + (1 - m.chill) * 0.35); };
  const energy = (t) => energyM(t) ?? energyEst(t);
  const bA = tempo(cur), kA = library.analysis.get(cur.id)?.camelot, fA = cur.genreFamily, eA = energy(cur), yA = +cur.year || 0;
  // a set breathes: energy rises and falls in a slow wave, a few points per song — never a hard drop
  // or a ballad straight into a banger
  eng._cookN = (eng._cookN || 0) + 1;
  // (it mostly holds or climbs — hype goes into hype; only every so often a small breather)
  // a mood (or a journey from one mood to another) sets where the energy goes instead
  const mt = eng.cookMoods ? moodTarget(eng.cookMoods, eng._cookN, eng.cookJourney || 10) : null;
  const mCur = mt ? moodOf(cur) : null;
  const target = eA == null ? null : mt?.energy != null ? (eA * 0.4 + mt.energy * 0.6) + 2 * Math.cos(eng._cookN / 3) : eA + 2 + 3 * Math.cos(eng._cookN / 3);
  const recent = eng.queue.slice(Math.max(0, eng.index - 5), eng.index + 1).map((id) => library.track(id)).filter(Boolean);
  const recentArtists = new Set(recent.map((t) => t.artist)), recentAlbums = new Set(recent.map((t) => t.albumId));
  let best = -1, bestS = -Infinity, bestF = null;
  const aCur = library.analysis.get(cur.id);
  // (songs Plex's audio AI says sound like this one are candidates wherever they are in the set)
  const extra = new Set();
  const like = new Set(soundsLike(cur));
  if (like.size) for (let j = i + 40; j < eng.queue.length; j++) if (like.has(eng.queue[j]) && !eng._cookPicked.has(eng.queue[j])) extra.add(j);
  const lookup = [];
  const idxs = []; for (let j = i; j < Math.min(eng.queue.length, i + 40); j++) idxs.push(j); idxs.push(...extra);
  for (const j of idxs) {
    const t = library.track(eng.queue[j]);
    if (!t || eng._userNext?.has(t.id)) continue;
    let sc = Math.random() * 0.8;
    // what your Plex server knows about how they feel: its audio AI's "sounds like" list, similar
    // artists, shared styles (Phonk, Trap…), and moods (dark / brooding never straight into party)
    const vf = vibeFit(cur, t);
    sc += vf.score;
    // and the vibe in general: a big change in mood between two songs in a row is a jump
    const mc0 = moodOf(cur), mc1 = moodOf(t);
    if (mc0 && mc1 && !mt) { let dist = 0; for (const k in mc1) dist += Math.abs(mc1[k] - (mc0[k] ?? 0.5)); sc -= Math.max(0, dist - 0.9) * 2.5; }
    // tempo the DJ can match without anyone noticing
    const bB = tempo(t);
    if (bA && bB) {
      let r = bB / bA, folded = false; if (r > 1.4) { r /= 2; folded = true; } else if (r < 0.7) { r *= 2; folded = true; }
      const d = Math.abs(r - 1);
      // 70 and 140 BPM line up on the beat — but a slow jam into a double-time banger is still a jump:
      // only fine when both FEEL alike (same energy)
      if (folded) { const ga = energy(cur), gb = energy(t); sc -= ga != null && gb != null && Math.abs(gb - ga) > 8 ? 4 : 1; }
      sc += d <= 0.015 ? 4.5 : d <= 0.04 ? 3.8 : d <= 0.08 ? 2.6 : (!IOS && d <= 0.12) ? 0.5 : -6; // (beat-matchable within 8%: the tempo gets bent to fit; beyond that it can't lock — avoid it)
    } else if (!bB && lookup.length < 10) lookup.push(t);
    // keys that sit together
    const kB = library.analysis.get(t.id)?.camelot;
    if (kA && kB) { const kc = keyCompat(kA, kB); sc += kc >= 0.85 ? 3.2 : kc >= 0.6 ? 1 : -3.5; } // (in key = the songs sound related)
    else if (kA) sc -= 0.4; // a song whose key we know beats a gamble
    // same vibe: genre, era
    const fB = t.genreFamily;
    if (fA && fB) sc += fA === fB ? 2.5 : GENRE_NEAR[fA]?.includes(fB) ? 0.6 : -2;
    const yB = +t.year || 0;
    if (yA && yB) sc += Math.abs(yA - yB) <= 3 ? 0.5 : Math.abs(yA - yB) > 15 ? -0.5 : 0;
    // energy flow
    const eB = energy(t), measured = energyM(t) != null && energyM(cur) != null;
    if (target != null && eB != null) {
      sc -= Math.abs(eB - target) / 6;
      if (eB < eA - 8) sc -= 2.5 + (eA - 8 - eB) / 4;
      // never a big jump in one step, up OR down (a mood journey gets there a song at a time)
      const jump = Math.abs(eB - eA);
      if (jump > 13) sc -= (measured ? 4 : 2.5) + (jump - 13) / 2;
    } else if (eA != null) sc -= 0.8; // unknown energy is a gamble
    // variety: not the same artist or album again so soon
    if (t.artist === cur.artist) sc -= 3; else if (recentArtists.has(t.artist)) sc -= 1.5;
    if (recentAlbums.has(t.albumId)) sc -= 1;
    // songs it knows you like: liked, played a lot, not skipped
    const st = library.stats[t.id];
    if (library.likes.has(t.id)) sc += 1.4;
    if (st?.p) sc += Math.min(1.2, Math.log2(1 + st.p) * 0.35);
    if (st?.k) sc -= Math.min(2.5, st.k * (st.p ? 0.4 : 0.8));
    // a song we know everything about (tempo, key, energy, where it sings) mixes best
    const aT = library.analysis.get(t.id);
    if (aT?.bpm) sc += 1;
    // the sound AI: songs that SOUND like they belong together (its fingerprint), and the same mood —
    // a party song into a party song, never a sad ballad straight after an aggressive banger
    const sim = soundSim(aCur, aT), mA = aCur?.ai, mB = aT?.ai;
    if (sim != null) sc += clamp((sim - 0.78) * 12, -2.5, 2.5);
    if (mA && mB) {
      if (mA.party != null && mB.party != null) sc -= Math.abs(mA.party - mB.party) * 2;
      if (mA.dance != null && mB.dance != null) sc -= Math.abs(mA.dance - mB.dance) * 1.5;
      if (mA.aggr != null && mB.aggr != null) sc -= Math.abs(mA.aggr - mB.aggr) * 1.5;
      if (mA.relax != null && mB.relax != null) sc -= Math.abs(mA.relax - mB.relax) * 1;
    }
    // the mood: fits where the set is heading right now — and never a jump: a little at a time
    if (mt) {
      sc += (moodScore(t, mt) - 0.5) * 7;
      const mB = moodOf(t);
      if (mCur && mB) { let dist = 0; for (const k in mB) dist += Math.abs(mB[k] - (mCur[k] ?? 0.5)); sc -= Math.max(0, dist - 0.8) * 2.2; }
    }
    // lyrics about the same things (love into love, the club into the club)
    const lt = lyricThemeFit(cur, t);
    if (lt != null) sc += lt * 2.2;
    // the taste AI: what it has learned you think makes a good next song
    let r2 = bA && bB ? bB / bA : 0; if (r2 > 1.4) r2 /= 2; else if (r2 && r2 < 0.7) r2 *= 2;
    const pf = brain.pickFeatures({
      tempoGap: r2 ? Math.abs(r2 - 1) : null, keyFit: kA && kB ? keyCompat(kA, kB) : null,
      energyGap: eA != null && eB != null ? eB - eA : null, energyDrop: eA != null && eB != null && eB < eA ? eA - eB : 0,
      sameGenre: fA && fB && fA === fB, nearGenre: fA && fB && GENRE_NEAR[fA]?.includes(fB), yearGap: yA && yB ? Math.abs(yA - yB) : null,
      sameArtist: t.artist === cur.artist, liked: library.likes.has(t.id), plays: st?.p, skips: st?.k,
      soundSim: sim, partyGap: mA && mB ? (mB.party ?? 0) - (mA.party ?? 0) : null, danceGap: mA && mB ? (mB.dance ?? 0) - (mA.dance ?? 0) : null,
      moodGap: mA && mB ? (mB.happy ?? 0) - (mA.happy ?? 0) : null, voiceGap: mA && mB ? (mB.voice ?? 0) - (mA.voice ?? 0) : null,
      level: settings.get('cookLevel') || 'smooth',
    });
    sc += brain.bonus('pick', pf, 4);
    if (sc > bestS) { bestS = sc; best = j; bestF = pf; }
  }
  // tempos for songs nobody has measured yet are looked up online, so the next picks are better
  for (const t of lookup) onlineBpm(t).catch(() => {});
  if (best > i) { const [id] = eng.queue.splice(best, 1); eng.queue.splice(i, 0, id); eng.emit('queue'); }
  if (best >= i) eng._pickF = { id: eng.queue[i], f: bestF };
  // the next few likely songs' lyrics are fetched now, so themes and lyric links can be used
  for (let j = i; j < Math.min(eng.queue.length, i + 4); j++) { const t2 = library.track(eng.queue[j]); if (t2 && !cachedLyrics(t2)) getLyrics(t2).catch(() => {}); }
}

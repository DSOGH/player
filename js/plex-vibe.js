// Plex vibe — what your own Plex server already knows about how songs FEEL, used by the DJ.
//
//  • Sonically similar tracks: Plex's sonic analysis (Plex Pass, "Sonic analysis" on in the server's
//    library settings) is a neural network that has listened to your whole library — it can say which
//    of your songs sound like this one, and how close (the same data as Plexamp's radios).
//  • Artists: similar artists, styles (Horrorcore, Phonk, Trap, Neo-Soul…) and moods (Dark, Brooding,
//    Party/Celebratory, Playful…) from Plex's metadata.
// Read straight from your server — free, instant, nothing leaves it. Cached on the phone.
// If a server doesn't have something (no Plex Pass, no sonic analysis), that part is simply skipped.
import { plex } from './plex.js';
import { library } from './library.js';
import * as db from './db.js';
import { dlog } from './diag.js';

const DAY = 86400000;
const near = new Map();    // track key → Map(track key → distance 0…1)
const artists = new Map(); // artist key → { similar:Set(name), styles:Set, moods:Set, name }
const asked = new Set();
let sonicOff = false;      // the server has no sonic analysis: stop asking

// moods Plex/AllMusic use, sorted into two camps that don't mix (a dark brooding song into a party song)
const DARK = /dark|brood|menac|ominous|gloom|bleak|nihil|paranoid|somber|sombre|tense|anguish|angst|melanchol|cold|eerie|haunting|hypnotic|druggy|sleazy|aggressive|hostile|angry|fiery|volatile|confrontational|depressing|desperate|spooky/;
const BRIGHT = /party|celebrat|playful|fun|happy|cheerful|joyous|exuberant|euphoric|carefree|bouncy|lively|boister|summery|sunny|upbeat|confident|swagger|cocky|flashy|sexy|sensual|romantic|warm|sweet|light|whimsical|rollicking|feel.?good|triumphant/;

const withTimeout = (p, ms = 6000) => Promise.race([p, new Promise((_, r) => setTimeout(() => r(new Error('timeout')), ms))]);

// the artist's Plex key for a song (stored at sync; older libraries: looked up once)
async function artistKey(t) {
  if (t.plex?.artist) return t.plex.artist;
  try {
    const mc = await withTimeout(plex.api(`/library/metadata/${t.plex.key}`));
    const k = String(mc.Metadata?.[0]?.grandparentRatingKey || '');
    if (k) t.plex.artist = k;
    return k;
  } catch (e) { return ''; }
}

async function loadArtist(k) {
  if (!k || artists.has(k)) return artists.get(k);
  const cached = await db.kv.get('pvA:' + k).catch(() => null);
  if (cached && Date.now() - cached.at < 30 * DAY) {
    const v = { name: cached.name, similar: new Set(cached.similar), styles: new Set(cached.styles), moods: new Set(cached.moods) };
    artists.set(k, v); return v;
  }
  try {
    const m = (await withTimeout(plex.api(`/library/metadata/${k}`))).Metadata?.[0];
    if (!m) return null;
    const tags = (x) => (x || []).map((g) => String(g.tag || '').toLowerCase()).filter(Boolean);
    const v = { name: String(m.title || '').toLowerCase(), similar: new Set(tags(m.Similar)), styles: new Set([...tags(m.Style), ...tags(m.Genre)]), moods: new Set(tags(m.Mood)) };
    artists.set(k, v);
    db.kv.set('pvA:' + k, { at: Date.now(), name: v.name, similar: [...v.similar], styles: [...v.styles], moods: [...v.moods] }).catch(() => {});
    return v;
  } catch (e) { return null; }
}

async function loadNear(t) {
  const k = t.plex.key;
  if (near.has(k)) return near.get(k);
  const cached = await db.kv.get('pvN:' + k).catch(() => null);
  if (cached && Date.now() - cached.at < 14 * DAY) { const m = new Map(cached.n); near.set(k, m); return m; }
  if (sonicOff) return null;
  try {
    const mc = await withTimeout(plex.api(`/library/metadata/${k}/nearest`, { limit: 80, maxDistance: 0.4 }), 8000);
    const list = mc.Metadata || [];
    const m = new Map(list.map((x) => [String(x.ratingKey), x.distance != null ? +x.distance : 0.2]));
    near.set(k, m);
    db.kv.set('pvN:' + k, { at: Date.now(), n: [...m] }).catch(() => {});
    if (!list.length) dlog('plex-sonic-empty', { song: t.title });
    return m;
  } catch (e) {
    // (404 / 400: no sonic analysis on this server — don't keep asking)
    if (/responded with 40[04]|HTTP 40[04]/.test(e.message || '')) { sonicOff = true; dlog('plex-sonic-off', { why: e.message }); }
    return null;
  }
}

// fetch what Plex knows about a song (and its artist) — call ahead of time; the DJ reads it instantly
export function prepare(t) {
  if (!t?.plex?.key || !plex.connected || asked.has(t.id)) return;
  asked.add(t.id);
  (async () => { await loadNear(t); const ak = await artistKey(t); if (ak) await loadArtist(ak); })().catch(() => {});
}
export function prepareMany(list) { for (const t of list.slice(0, 30)) prepare(t); }

const camp = (moods) => {
  let d = 0, b = 0;
  for (const m of moods) { if (DARK.test(m)) d++; if (BRIGHT.test(m)) b++; }
  return d + b ? (b - d) / (d + b) : null; // -1 dark … +1 bright
};
// how a candidate next song fits the playing one, by Plex's knowledge: a score to ADD (≈ -4…+5),
// plus a few words on why (for the DJ booth). 0 when Plex knows nothing about either.
export function vibeFit(cur, cand) {
  if (!cur?.plex || !cand?.plex) return { score: 0, why: null, known: false };
  let score = 0, why = null, known = false;
  // Plex's audio AI: is it on this song's "sounds like" list, and how close?
  const n = near.get(cur.plex.key);
  if (n && n.size) {
    known = true;
    const d = n.get(cand.plex.key);
    if (d != null) { score += 2 + 3 * Math.max(0, 1 - d / 0.4); why = `Plex hears them as alike (${Math.round((1 - d) * 100)}%)`; }
    else score -= 1.5; // Plex compared the whole library and didn't list it
  }
  const A = artists.get(cur.plex.artist || ''), B = artists.get(cand.plex.artist || '');
  if (A && B) {
    known = true;
    if (cur.plex.artist === cand.plex.artist) score += 0.5;
    else if (A.similar.has(B.name) || B.similar.has(A.name)) { score += 2.5; why = why || 'similar artists'; }
    // styles in common (Horrorcore, Phonk, Trap…)
    let common = 0; for (const s of A.styles) if (B.styles.has(s)) common++;
    const styleFit = A.styles.size && B.styles.size ? common / Math.min(A.styles.size, B.styles.size) : null;
    if (styleFit != null) score += (styleFit - 0.3) * 2.5;
    // mood: dark/brooding vs party/playful never meet head-on
    const ca = camp(A.moods), cb = camp(B.moods);
    if (ca != null && cb != null) {
      const gap = Math.abs(ca - cb);
      if (gap > 1.2) { score -= 4; why = why || 'opposite moods'; } else if (gap > 0.7) score -= 1.5; else score += 0.8;
    }
  }
  return { score, why, known };
}
// the songs Plex says sound like this one (track ids), closest first
export function soundsLike(t) {
  const n = t?.plex && near.get(t.plex.key);
  if (!n) return [];
  const byKey = keyIndex();
  return [...n.entries()].sort((a, b) => a[1] - b[1]).map(([k]) => byKey.get(k)).filter(Boolean);
}
let idx = null, idxSize = 0;
function keyIndex() {
  if (idx && idxSize === library.tracks.size) return idx;
  idx = new Map(); idxSize = library.tracks.size;
  for (const t of library.tracks.values()) if (t.plex?.key) idx.set(t.plex.key, t.id);
  return idx;
}
// artist darkness for the mood model (-1 dark … +1 bright), null when unknown
export function artistCamp(t) { const A = t?.plex && artists.get(t.plex.artist || ''); return A ? camp(A.moods) : null; }

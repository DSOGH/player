// The player: queue, transport, the next song, mixes, recovery, lock screen / CarPlay.
//
// How it stays smooth:
//  · Two decks. The next song is downloaded whole and parked on the other deck long before it's needed,
//    so a skip just switches decks (no waiting on the server) and a mix starts the instant it's due.
//  · A skip starts the new song first and only then lets the old one go — there's never a moment with
//    nothing playing, so iOS never decides the music stopped (CarPlay / lock screen stay alive).
//  · A mix is written into the audio clock the moment both songs are running (see mixer.js), so it
//    plays out on the bar even when the phone is locked and the app's timers barely run.
//  · Every deck always goes through Web Audio (no switching players mid-song — that's what made songs
//    suddenly loud after locking the phone).
//  · One recovery path: a stalled or broken stream is reopened at the spot it reached, never at 0.
import { settings, EQ_FREQS, EQ_PRESETS } from '../settings.js';
import { library } from '../library.js';
import { dlog } from '../diag.js';
import { analyze, prefetchTrack, trackSrc, isAnalyzed, verifyBpm, holdBackground, backgroundHeld, isCached, setBusyCheck, hearWithAI } from '../analysis.js';
import { Emitter, shuffleArr, clamp } from '../util.js';
import * as db from '../db.js';
import { artUrl, lockScreenArtwork } from '../art.js';
import { keyCompat } from '../dj.js';
import { getLyrics } from '../lyrics.js';
import { plex } from '../plex.js';
import { brain } from '../dj-brain.js';
import { prepare as plexPrepare, prepareMany as plexPrepareMany } from '../plex-vibe.js';
import { soundAI } from '../sound-ai.js';
import { Deck, IOS, SILENT, dbToLin, clear } from './deck.js';
import { planMix, meanLoud } from './plan.js';
import { schedule, lockStep, expectedB } from './mixer.js';
import { cookItUp as cookCrate, cookPickNext } from './picker.js';

class Player extends Emitter {
  constructor() {
    super();
    this.decks = [new Deck('A'), new Deck('B')];
    this.ai = 0;
    this.queue = [];
    this.index = -1;
    this.origQueue = null;
    this.shuffle = false;
    this.repeat = 'off';
    this.context = null;
    this.ctx = null;
    this.plan = null;
    this.upcoming = null;
    this.transition = null;
    this.errors = 0;
    this.sleepAt = 0;
    this.sleepEndOfTrack = false;
    this.volume = 1;
    this.playing = false;
    this.buffering = false;
    this.autoplayFrom = -1;
    this.cookHist = [];
    this._cookN = 0;
    this._aheadRun = 0;
    this.decks.forEach((d) => this.wire(d));
    if (typeof document !== 'undefined') document.addEventListener('visibilitychange', () => { try { this.onVisibility(); } catch (e) { console.warn(e); } });
    this.tickTimer = setInterval(() => { try { this.tick(); } catch (e) { console.warn('tick', e); } }, 200);
    settings.on('change', (k) => this.onSetting(k));
    library.on('analysis', (id) => this.onAnalysis(id));
    soundAI.setBusy(() => !!this.transition || this.hidden);
    library.on('liked', (id, on) => { const p = brain.pending; if (on && p && !p.done && p.toId === id) { brain.rate(true, 'like'); this.emit('mix-rate', false); } });
    setBusyCheck(() => this.playing && (performance.now() - (this._changedAt || 0) < 3000 || (this.cur.el.readyState < 2 && !this.cur.el.paused)));
    plex.on?.('connection', () => { this._corsOk = undefined; });
    this.saveState = this.debouncedSave();
  }

  // ---------- basics ----------
  get cur() { return this.decks[this.ai]; }
  get other() { return this.decks[1 - this.ai]; }
  get track() { return this.cur.track; }
  get enhanced() { return !!this.ctx; }
  get hidden() { return typeof document !== 'undefined' && document.visibilityState === 'hidden'; }
  get bgMode() { return IOS && this.hidden; }
  get cookMode() { return this.context?.type === 'cook'; }
  get duration() { return this.durationOf(this.cur); }
  durationOf(d) { const x = d.el.duration; return isFinite(x) && x > 0 ? x : d.track?.duration || 0; }
  // a smooth clock for the screen (the element's own position moves in jumpy steps on some phones)
  get currentTime() {
    const d = this.cur;
    if (this._seekTo != null && this._seekDeck === d && performance.now() - this._seekAt < 8000) {
      const off = Math.abs((d.el.currentTime || 0) - this._seekTo) > 1.5;
      if (d.el.seeking || performance.now() - this._seekAt < 250 || d.el.readyState < 2 || (off && performance.now() - this._seekAt < 6000)) return this._seekTo;
    }
    const ct = d.el.currentTime || 0, now = performance.now(), r = d.el.playbackRate || 1;
    const m = this._pm;
    if (!m || m.d !== d || m.tok !== d.token || !this.playing || d.el.paused || d.el.seeking) { this._pm = { d, tok: d.token, pos: ct, at: now, r, ct }; return ct; }
    let pred = m.pos + ((now - m.at) / 1000) * m.r;
    if (Math.abs(r - m.r) > 0.0005) { m.pos = pred; m.at = now; m.r = r; }
    if (ct !== m.ct) {
      m.ct = ct; m.ctAt = now;
      const err = ct - pred;
      if (Math.abs(err) > 0.35) { m.pos = ct; m.at = now; pred = ct; } else { m.pos = pred + err * 0.2; m.at = now; pred = m.pos; }
    } else if (now - (m.ctAt || m.at) > 450) { m.pos = Math.min(pred, ct + 0.3); m.at = now; pred = m.pos; }
    return Math.max(0, Math.min(pred, this.duration || Infinity));
  }
  audible() {
    if (!this.analyser || this.ctx?.state !== 'running') return false;
    const buf = this._audBuf || (this._audBuf = new Float32Array(512));
    this.analyser.getFloatTimeDomainData(buf);
    let pk = 0; for (let i = 0; i < buf.length; i++) { const v = Math.abs(buf[i]); if (v > pk) pk = v; }
    return pk > 0.004;
  }

  // ---------- sound engine ----------
  ensureGraph() {
    if (this.ctx || settings.get('engine') !== 'enhanced') return;
    const AC = window.AudioContext || window.webkitAudioContext;
    if (!AC) return;
    try {
      const ctx = new AC({ latencyHint: 'playback' });
      this.ctx = ctx;
      this.input = ctx.createGain();
      this.eq = EQ_FREQS.map((f, i) => { const b = ctx.createBiquadFilter(); b.type = i === 0 ? 'lowshelf' : i === EQ_FREQS.length - 1 ? 'highshelf' : 'peaking'; b.frequency.value = f; b.Q.value = 1.1; return b; });
      this.eqPre = ctx.createGain();
      this.limiter = ctx.createDynamicsCompressor();
      Object.assign(this.limiter, {});
      this.limiter.threshold.value = -1; this.limiter.knee.value = 0; this.limiter.ratio.value = 20; this.limiter.attack.value = 0.002; this.limiter.release.value = 0.12;
      this.volNode = ctx.createGain();
      this.analyser = ctx.createAnalyser(); this.analyser.fftSize = 2048; this.analyser.smoothingTimeConstant = 0.8;
      // echo bus (echo outs, washouts): a delay with darkened feedback
      const delay = ctx.createDelay(3), fb = ctx.createGain(), tone = ctx.createBiquadFilter(), ein = ctx.createGain();
      tone.type = 'lowpass'; tone.frequency.value = 3200; fb.gain.value = 0; delay.delayTime.value = 0.375;
      ein.connect(delay); delay.connect(tone).connect(fb).connect(delay); tone.connect(this.input);
      this.echo = { in: ein, delay, fb, tone };
      for (const d of this.decks) { try { d.build(ctx, this.input, ein); } catch (e) { console.warn('deck', e); d.use(true); } }
      this.rewire(); this.applyEq(); this.applyMono();
      this.volNode.gain.value = this.volume * this.volume;
      for (const d of this.decks) { d.els.fx.volume = 1; if (d.track) this.applyDeckGain(d); }
      ctx.addEventListener?.('statechange', () => {
        this.emit('state');
        if (this.playing && ctx.state !== 'running' && ctx.state !== 'closed') { dlog('audio-asleep', { state: ctx.state, song: this.track?.title }); this.resume(); }
      });
    } catch (e) { console.warn('Web Audio unavailable, using simple engine', e); this.ctx = null; }
  }
  noise() {
    if (!this._noise) { const n = this.ctx.sampleRate * 2, b = this.ctx.createBuffer(1, n, this.ctx.sampleRate), c = b.getChannelData(0); for (let i = 0; i < n; i++) c[i] = Math.random() * 2 - 1; this._noise = b; }
    return this._noise;
  }
  rewire() {
    if (!this.ctx) return;
    const chain = [this.input];
    for (const n of [this.input, ...this.eq, this.eqPre, this.limiter, this.volNode, this.analyser]) { try { n.disconnect(); } catch (e) { /* */ } }
    if (settings.get('eqOn')) chain.push(this.eqPre, ...this.eq);
    if (settings.get('limiter')) chain.push(this.limiter);
    chain.push(this.volNode, this.analyser);
    for (let i = 0; i < chain.length - 1; i++) chain[i].connect(chain[i + 1]);
    this.analyser.connect(this.ctx.destination);
  }
  applyEq() {
    if (!this.ctx) return;
    const preset = settings.get('eqPreset');
    const bands = preset === 'custom' || !EQ_PRESETS[preset] ? settings.get('eqBands') : EQ_PRESETS[preset];
    const t = this.ctx.currentTime;
    bands.forEach((g, i) => this.eq[i].gain.setTargetAtTime(g, t, 0.05));
    this.eqPre.gain.setTargetAtTime(dbToLin(-Math.max(0, ...bands) * 0.6), t, 0.05);
  }
  applyMono() {
    if (!this.ctx) return;
    const mono = settings.get('mono');
    this.input.channelCount = mono ? 1 : 2;
    this.input.channelCountMode = mono ? 'explicit' : 'max';
    this.input.channelInterpretation = 'speakers';
  }
  // iPhone can leave this hanging (after CarPlay, Siri, a call): never wait on it — keep nudging instead
  resume() {
    if (!this.ctx || this.ctx.state === 'running' || this.ctx.state === 'closed') return Promise.resolve();
    const p = this.ctx.resume().catch(() => {});
    if (!this._nudging) {
      this._nudging = true;
      let n = 0;
      const nudge = () => { if (!this.ctx || this.ctx.state === 'running' || ++n > 30 || !this.playing) { this._nudging = false; return; } this.ctx.resume().catch(() => {}); setTimeout(nudge, 700); };
      setTimeout(nudge, 700);
    }
    return Promise.race([p, new Promise((r) => setTimeout(r, 600))]);
  }

  // ---------- loudness ----------
  isAlbumContext(t) {
    if (this.context?.type === 'album' && !this.shuffle) return true;
    const prev = library.track(this.queue[this.index - 1]), nxt = library.track(this.queue[this.index + 1]);
    return (prev && prev.albumId === t.albumId) || (nxt && nxt.albumId === t.albumId);
  }
  gainDbFor(t) {
    const mode = settings.get('leveling');
    if (!t || mode === 'off') return 0;
    const album = mode === 'album' || (mode === 'smart' && this.isAlbumContext(t));
    let g = album ? (t.rgAlbum ?? t.rgTrack) : (t.rgTrack ?? t.rgAlbum);
    let peak = album ? (t.rgAlbumPeak ?? t.rgTrackPeak) : (t.rgTrackPeak ?? t.rgAlbumPeak);
    if (g === undefined && settings.get('autoLevel')) {
      const an = library.analysis.get(t.id);
      if (an?.loudnessDb) { g = clamp(-16 - an.loudnessDb, -14, 8); peak = dbToLin(an.peakDb); }
    }
    if (g === undefined) return 0;
    g += settings.get('levelPreamp');
    if (!settings.get('limiter') && peak > 0) g = Math.min(g, -20 * Math.log10(peak));
    return clamp(g, -24, 12);
  }
  applyDeckGain(d, smooth = false) {
    const g = dbToLin(this.gainDbFor(d.track));
    if (d.fx) { const p = d.n.trim.gain; if (smooth) p.setTargetAtTime(g, this.ctx.currentTime, 0.4); else { clear(p, this.ctx.currentTime, g); } } else d.els.raw.volume = clamp(Math.min(1, g) * this.volume, 0, 1);
  }
  setVolume(v) {
    this.volume = clamp(v, 0, 1);
    if (this.ctx) this.volNode.gain.setTargetAtTime(this.volume * this.volume, this.ctx.currentTime, 0.03);
    this.decks.forEach((d) => { if (!d.fx && d.track) this.applyDeckGain(d); });
    db.kv.set('volume', this.volume);
    this.emit('volume', this.volume);
  }

  // ---------- decks ----------
  rawFor(t) { return settings.get('engine') !== 'enhanced' || !(window.AudioContext || window.webkitAudioContext) || !!(t?.plex && this.plexNoCors); }
  loadDeck(d, t, at = 0, src = null) {
    const raw = this.rawFor(t);
    if (d.raw !== raw) d.use(raw);
    if (d.fx) d.reset(0);
    d.load(t, at, src);
    this.applyDeckGain(d);
  }
  // iOS lets an element start by itself later only if it was started inside a tap once
  unlockDecks() {
    try { if (navigator.audioSession) navigator.audioSession.type = 'playback'; } catch (e) { /* */ }
    const waits = [];
    for (const d of this.decks) for (const el of Object.values(d.els)) {
      if (el._unlocked) continue;
      el._unlocked = true;
      if (el === d.el && d.track) continue;
      if (el.getAttribute('src') && el.getAttribute('src') !== SILENT) continue;
      try {
        el.src = SILENT; el.muted = true;
        const p = el.play();
        if (p) waits.push(p.then(() => { if (el.getAttribute('src') === SILENT) { el.pause(); el.removeAttribute('src'); el.load(); } el.muted = false; })
          .catch((e) => { el.muted = false; if (e.name === 'NotAllowedError') el._unlocked = false; }));
      } catch (e) { el.muted = false; el._unlocked = false; }
    }
    if (waits.length) Promise.allSettled(waits).then(() => { if (this.playing && this.track) { this.updateMediaSession(); } });
  }
  wire(d) {
    for (const el of Object.values(d.els)) {
      const mine = () => el === d.el;
      const isCur = () => mine() && d === this.cur;
      // locked phone: the app's timers crawl, but the players' progress events keep coming — they drive the mixes
      el.addEventListener('timeupdate', () => {
        if (!mine() || !this.hidden) return;
        const n = performance.now();
        if (n - (this._bgTick || 0) > 240) { this._bgTick = n; try { this.tick(); } catch (e) { /* */ } }
      });
      el.addEventListener('canplay', () => {
        if (!isCur() || !this.playing || !el.paused || this._pausing || this.transition || performance.now() - d.loadedAt < 50) return;
        el.play().then(() => dlog('started-when-ready', { song: d.track?.title })).catch(() => {});
      });
      el.addEventListener('ended', () => {
        if (!mine()) return;
        if (this.transition?.from === d) { this.endTransition(); return; }
        if (d !== this.cur || this.transition) return;
        // a stream that "ends" long before the song does (slow connection) is reopened at that spot once
        const t = d.track, full = t?.duration || 0, pos = this.resumePos(d);
        if (t && full > 20 && pos > 1 && pos < full - 6 && d._earlyEnd !== d.token) {
          dlog('early-end', { song: t.title, pos, full });
          d.load(t, pos); d._earlyEnd = d.token; this.applyDeckGain(d); d.setFader(1);
          if (this.playing) el.play().catch(() => {});
          return;
        }
        this.onEnded();
      });
      el.addEventListener('error', () => { if (mine() && d.track && el.getAttribute('src') !== SILENT) this.recover(d, el.error); });
      el.addEventListener('playing', () => {
        if (!isCur()) return;
        this.errors = 0;
        this.setBuffering(false);
        if (this.playing) { try { navigator.mediaSession.playbackState = 'playing'; } catch (e) { /* */ } }
        this.updateMediaSession();
      });
      el.addEventListener('seeked', () => {
        if (!mine()) return;
        if (this._seekDeck === d) this._seekTo = null;
        if (d === this.cur) { this.emit('time'); this.updatePosition(); this.setBuffering(false); }
      });
      el.addEventListener('seeking', () => { if (isCur()) this.setBuffering(true); });
      el.addEventListener('waiting', () => {
        if (!isCur()) return;
        this.setBuffering(true);
        if (this.playing && !el.seeking && (el.currentTime || 0) > 1.5 && performance.now() - d.loadedAt > 2000) {
          const now = performance.now();
          this._starve = (this._starve || []).filter((x) => now - x < 30000); this._starve.push(now);
          holdBackground(this._starve.length > 1 ? 45000 : 20000);
          dlog('stutter', { song: d.track?.title, at: el.currentTime, rs: el.readyState, n: this._starve.length });
        }
      });
      el.addEventListener('pause', () => {
        // paused by the phone (another app took the audio, headphones out…) — not by you
        if (!isCur() || !this.playing || this.transition || this._pausing || el.ended || !d.track || el.seeking) return;
        const now = performance.now();
        if (now - d.loadedAt < 1500 || now - (this._seekAt || 0) < 1500) return;
        // right after a mix / skip, iOS sometimes pauses the new song as the old player is put away: start it again
        if (now - (this._changedAt || 0) < 8000 && (this._kick || 0) < 3) {
          this._kick = (this._kick || 0) + 1;
          dlog('resume-after-change', { song: d.track?.title, at: el.currentTime, n: this._kick });
          this.resume(); el.play().catch(() => {});
          return;
        }
        this.playing = false;
        this.disarm();
        this.emit('state'); this.updatePosition();
      });
      el.addEventListener('play', () => { if (isCur() && !this.playing) { this.playing = true; this.emit('state'); } });
      el.addEventListener('durationchange', () => {
        if (!isCur()) return;
        if (d.track && isFinite(el.duration) && Math.abs((d.track.duration || 0) - el.duration) > 1) { d.track.duration = el.duration; db.put('tracks', d.track); }
        this.emit('time');
      });
    }
  }
  setBuffering(b) { if (this.buffering !== b) { this.buffering = b; this.emit('buffering', b); } }

  // ---------- transport ----------
  async play() {
    this.unlockDecks();
    this.ensureGraph();
    this.resume();
    if (!this.cur.track) { if (this.index >= 0) return this.playIndex(this.index); return; }
    this.playing = true;
    const d = this.cur;
    if (settings.get('smartResume') && this._pausedAt && Date.now() - this._pausedAt > 10 * 60000 && d.el.currentTime > 8) { try { d.el.currentTime -= 3; } catch (e) { /* */ } }
    this._pausedAt = 0;
    const soft = settings.get('pauseFade') && d.fx;
    d.setFader(soft ? 0 : 1);
    this.emit('state');
    try {
      await d.el.play();
      if (soft && d === this.cur) d.fadeTo(1, 0.25, 'in');
    } catch (e) {
      d.setFader(1);
      if (e.name === 'NotAllowedError') { this.playing = false; this.emit('state'); }
    }
    this.updatePosition();
  }
  async pause() {
    this.playing = false;
    this._pausedAt = Date.now();
    if (this.transition) this.endTransition(true);
    this.disarm();
    this.emit('state');
    const d = this.cur;
    this._pausing = true;
    if (settings.get('pauseFade') && d.fx && !d.el.paused) { d.fadeTo(0, 0.18); await new Promise((r) => setTimeout(r, 190)); }
    if (!this.playing) for (const x of this.decks) for (const e of Object.values(x.els)) { e._tail = false; try { e.pause(); } catch (er) { /* */ } }
    this._pausing = false;
    this.updatePosition();
    this.saveState();
  }
  toggle() { return this.playing ? this.pause() : this.play(); }
  next() {
    if (this.track && this.currentTime < 30 && !this.transition) library.noteSkip(this.track.id);
    // a skip is the clearest answer the taste AI gets: during the mix = bad mix; right after = bad pick
    const pen = brain.pending;
    if (pen && !pen.done && this.track?.id === pen.toId) {
      const since = Date.now() - (pen.endAt || Date.now());
      const how = this.transition ? 'skip-during' : since < 25000 ? 'skip-soon' : this.currentTime < (this.duration || 1e9) * 0.5 ? 'skip-later' : null;
      if (how) { brain.rate(false, how); this.emit('mix-rate', false); }
    }
    const i = this.index + 1 < this.queue.length ? this.index + 1 : this.nextIndex(false);
    if (i < 0) { this.pause(); this.seek(0); return; }
    // Cook It Up: a skip lands where the DJ was going to bring the next song in
    let startAt = 0;
    if (this.cookMode) {
      const p = this.plan;
      if (p && p.bId === this.queue[i] && p.bStart > 0.5) startAt = p.bStart;
      else startAt = Math.max(0, (library.analysis.get(this.queue[i])?.leadIn || 0) - 0.05);
    }
    this.playIndex(i, { startAt });
  }
  prev() {
    if (this.currentTime > settings.get('prevRestarts') || this.index <= 0) { this.seek(0); return; }
    this.playIndex(this.index - 1);
  }
  jumpTo(i) { this.playIndex(i); }

  // Start song i. The new song always goes on the other deck and starts BEFORE the old one is let go:
  // instant when it's already parked there (the usual case), and never a silent gap for iOS to notice.
  playIndex(i, { startAt = 0, autoplay = true } = {}) {
    if (i < 0 || i >= this.queue.length) return;
    const t = library.track(this.queue[i]);
    if (!t) { this.queue.splice(i, 1); return this.playIndex(Math.min(i, this.queue.length - 1), { startAt: 0, autoplay }); }
    if (autoplay) { this.unlockDecks(); this.ensureGraph(); this.resume(); if (!t.demo) holdBackground(3000, { abort: false }); }
    if (this.transition) this.endTransition(true);
    const old = this.cur, d = this.other;
    const parked = d.track === t && !d.el.error;
    const warm = parked && !d.el.paused && d.el.readyState >= 3;          // already running silently (about to mix)
    this.disarm(!warm);
    this.notePlayed(old);
    this.plan = null; this.upcoming = null; this.emit('plan', null);
    this.index = i;
    this._seekTo = null; this._pm = null; this._glide = null;
    if (!parked) this.loadDeck(d, t, startAt);
    else {
      if (d.fx) d.reset(0); else d.setFader(0);
      d.el.playbackRate = 1;
      if (!warm && Math.abs((d.el.currentTime || 0) - startAt) > 0.3) { try { d.el.currentTime = startAt; } catch (e) { /* */ } }
    }
    this.ai = 1 - this.ai;
    const oldTrack = old.track;
    if (!autoplay) {
      this.playing = false;
      if (oldTrack) { old.setFader(0); old.release(0); }
      d.setFader(1);
      this.afterTrackChange();
      return;
    }
    this.playing = true;
    // the old song dips out right away, but its player keeps running (silently) until the new one plays
    if (oldTrack && !old.el.paused) { if (old.fx) old.fadeTo(0, 0.06); else if (!IOS) old.el.volume = 0; else old.el.pause(); }
    const tok = d.token;
    let done = false;
    const go = () => {
      if (done || d.token !== tok || d !== this.cur) return;
      done = true;
      if (d.fx) d.fadeTo(1, 0.04, 'in'); else this.applyDeckGain(d);
      if (old.track === oldTrack && old !== this.cur) old.release();
      this.updateMediaSession();
    };
    if (warm) go();
    else {
      d.el.addEventListener('playing', go, { once: true });
      setTimeout(() => { if (!d.el.paused && (d.el.currentTime || 0) > 0) go(); }, 1200);
      setTimeout(() => { if (!done && d.token === tok && old.track === oldTrack && old !== this.cur) old.release(0); }, 8000);
    }
    d.el.play().catch((e) => {
      if (e.name !== 'NotAllowedError' || d.token !== tok) return;
      // locked phone refused a new player: take the song over on the player that was running
      if (this.hidden && oldTrack && old.track === oldTrack) { dlog('start-refused-bg', { song: t.title }); this.takeOver(old, t, startAt); return; }
      if (!this.hidden) { this.playing = false; this.emit('state'); }
    });
    if (startAt > 0.5) { this._seekTo = startAt; this._seekAt = performance.now(); this._seekDeck = d; }
    this.afterTrackChange();
  }
  // last resort on a locked iPhone: the next song continues on the player that iOS already lets play
  takeOver(d, t, at) {
    this.cur.token++; this.cur.track = null;
    this.ai = this.decks.indexOf(d);
    this.loadDeck(d, t, at);
    d.setFader(1);
    d.el.play().catch(() => {});
    this.afterTrackChange();
  }
  afterTrackChange(transitionPlan = null) {
    const t = this.track;
    this._changedAt = performance.now(); this._kick = 0;
    this.emit('track', t, transitionPlan);
    this.emit('state');
    this.emit('queue');
    this.updateMediaSession();
    this.saveState();
    this.scheduleAnalysis(t);
  }
  onEnded() {
    const d = this.cur;
    this.notePlayed(d);
    if (this.sleepEndOfTrack) { this.sleepEndOfTrack = false; this.playing = false; this.emit('state'); this.emit('sleep'); return; }
    const i = this.upcoming?.index ?? this.nextIndex(true);
    if (i < 0) { this.playing = false; this.emit('state'); this.emit('ended'); return; }
    this.playIndex(i, { startAt: this.plan?.bId === this.queue[i] ? Math.max(0, this.plan.bStart || 0) : 0 });
  }
  notePlayed(d) {
    if (!d?.track) return;
    if ((d.el.currentTime || 0) >= Math.min(30, this.durationOf(d) * 0.5)) library.recordPlay(d.track.id);
  }

  seek(t) {
    if (this.transition) this.endTransition(true);
    const d = this.cur;
    if (!d.track) return;
    const to = clamp(t, 0, Math.max(0, this.duration - 0.25));
    this._seekTo = to; this._seekAt = performance.now(); this._seekDeck = d; this._seekRetried = false;
    this.disarm();
    if (this._glide) { this._glide = null; d.el.playbackRate = 1; }
    if (Math.abs(d.el.playbackRate - 1) > 0.001) d.el.playbackRate = 1;
    // jumped past where the mix was going to be: a new mix point further on (Hear it keeps its spot)
    const p = this.plan;
    if (p && !p._locked && this.upcoming && to > p.mixStart - 3) this.computePlan({ force: true, floor: to + 6 });
    if (p?._locked && to > p.mixStart) p._locked = false;
    const jump = () => { try { d.el.currentTime = to; } catch (e) { d.el.addEventListener('loadedmetadata', () => { try { d.el.currentTime = to; } catch (er) { /* */ } }, { once: true }); } };
    if (d.fx && this.playing && !d.el.paused && !this.hidden) {
      // a 25 ms dip around the jump: no click (locked phone: straight jump — its timers can't be trusted)
      const tok = d.token, my = (this._seekN = (this._seekN || 0) + 1);
      d.fadeTo(0, 0.025);
      setTimeout(() => {
        if (d.token !== tok || my !== this._seekN) return;
        jump();
        const back = () => { if (d.token === tok && my === this._seekN && d === this.cur) d.fadeTo(1, 0.08, 'in'); };
        if (!d.el.seeking) setTimeout(back, 30); else d.el.addEventListener('seeked', () => setTimeout(back, 30), { once: true });
        setTimeout(back, 1500);
      }, 28);
    } else jump();
    if (this.playing && d.el.paused) d.el.play().catch(() => {});
    this.emit('time'); this.updatePosition(); this.saveState();
  }
  // "Hear it": both songs measured, the mix point fixed, then a jump to 6 s before it
  async hearMix() {
    if (this.transition) return null;
    if (!this.upcoming) this.prepareNext();
    const nx = this.upcoming, A = this.cur.track;
    if (!nx || !A) return null;
    const need = this.wantsAnalysis() ? [A, nx.track].filter((t) => !isAnalyzed(t) && !t.demo) : [];
    if (need.length) {
      this.emit('hear-wait', true);
      await Promise.race([Promise.all(need.map((t) => analyze(t, { urgent: true }).catch(() => null))), new Promise((r) => setTimeout(r, 12000))]);
      this.emit('hear-wait', false);
      if (this.upcoming !== nx || this.cur.track !== A || this.transition) return null;
    }
    let p = this.plan;
    if (!p || p.bId !== nx.track.id || need.length) { this.computePlan({ force: true, floor: 0 }); p = this.plan; }
    if (!p) return null;
    p._locked = true;
    this.loadNext();
    this.seek(Math.max(0, p.mixStart - 6));
    return p;
  }

  // ---------- queue ----------
  playTracks(tracks, start = 0, { context = null, shuffle = null } = {}) {
    if (this.cookMode && context?.type !== 'cook' && this._cookPrevTransition) { settings.set('transition', this._cookPrevTransition); this._cookPrevTransition = null; }
    if (!tracks.length) return;
    this.queue = tracks.map((t) => t.id);
    this.context = context;
    this.origQueue = null;
    this.autoplayFrom = -1;
    this.shuffle = false;
    let idx = start;
    if (shuffle) {
      this.shuffle = true;
      this.origQueue = this.queue.slice();
      const first = start >= 0 && shuffle !== true ? this.queue[start] : null;
      const rest = this.queue.filter((id, i) => !(first && i === start));
      const ordered = this.orderShuffle(rest.map((id) => library.track(id)), first ? library.track(first) : null).map((t) => t.id);
      this.queue = first ? [first, ...ordered] : ordered;
      idx = 0;
    }
    this.playIndex(Math.max(0, idx));
    this.emit('queue');
  }
  orderShuffle(tracks, first) { return settings.get('shuffleMode') === 'flow' ? library.flowOrder(shuffleArr(tracks), first) : shuffleArr(tracks); }
  toggleShuffle() {
    const cur = this.queue[this.index];
    if (!this.shuffle) {
      this.origQueue = this.queue.slice();
      const rest = this.queue.filter((id, i) => i !== this.index).map((id) => library.track(id)).filter(Boolean);
      this.queue = [cur, ...this.orderShuffle(rest, library.track(cur)).map((t) => t.id)].filter(Boolean);
      this.index = cur ? 0 : -1;
      this.shuffle = true;
    } else {
      const orig = this.origQueue || this.queue;
      const extra = this.queue.filter((id) => !orig.includes(id));
      this.queue = [...orig, ...extra];
      this.index = Math.max(0, this.queue.indexOf(cur));
      this.shuffle = false; this.origQueue = null;
    }
    this.invalidateNext();
    this.emit('queue'); this.emit('state'); this.saveState();
  }
  cycleRepeat() { this.repeat = { off: 'all', all: 'one', one: 'off' }[this.repeat]; this.invalidateNext(); this.emit('state'); this.saveState(); }
  playNext(tracks) {
    const ids = tracks.map((t) => t.id);
    if (this.index < 0) return this.playTracks(tracks, 0);
    this.queue.splice(this.index + 1, 0, ...ids);
    if (this.origQueue) this.origQueue.push(...ids);
    (this._userNext ||= new Set()); ids.forEach((id) => this._userNext.add(id));
    this.invalidateNext(); this.emit('queue'); this.saveState();
  }
  addToQueue(tracks) {
    const ids = tracks.map((t) => t.id);
    if (this.index < 0) return this.playTracks(tracks, 0);
    this.queue.push(...ids);
    if (this.origQueue) this.origQueue.push(...ids);
    this.invalidateNext(); this.emit('queue'); this.saveState();
  }
  removeAt(i) {
    if (i === this.index || i < 0 || i >= this.queue.length) return;
    const [id] = this.queue.splice(i, 1);
    if (i < this.index) this.index--;
    if (this.origQueue) { const k = this.origQueue.indexOf(id); if (k >= 0) this.origQueue.splice(k, 1); }
    this.invalidateNext(); this.emit('queue'); this.saveState();
  }
  move(from, to) {
    if (from === to) return;
    const [id] = this.queue.splice(from, 1);
    this.queue.splice(to, 0, id);
    if (from === this.index) this.index = to;
    else if (from < this.index && to >= this.index) this.index--;
    else if (from > this.index && to <= this.index) this.index++;
    this.invalidateNext(); this.emit('queue'); this.saveState();
  }
  setUpNext(tracks) {
    this.queue = [...this.queue.slice(0, this.index + 1), ...tracks.map((t) => t.id)];
    this.origQueue = null; this.shuffle = false; this.autoplayFrom = -1;
    this.invalidateNext(); this.emit('queue'); this.emit('state'); this.saveState();
  }
  clearUpNext() { this.queue = this.queue.slice(0, this.index + 1); this.origQueue = null; this.invalidateNext(); this.emit('queue'); this.saveState(); }
  upNext() { return this.queue.slice(this.index + 1).map((id) => library.track(id)).filter(Boolean); }
  nextIndex(auto) {
    if (auto && this.repeat === 'one') return this.index;
    if (this.index + 1 < this.queue.length) return this.index + 1;
    if (this.repeat === 'all' && this.queue.length) return 0;
    if (auto && settings.get('autoplay') && library.size > 1) {
      const more = library.radioFrom(this.track, new Set(this.queue.slice(-200)), 25);
      if (more.length) {
        if (this.autoplayFrom < 0) this.autoplayFrom = this.queue.length;
        this.queue.push(...more.map((t) => t.id));
        this.emit('queue');
        return this.index + 1;
      }
    }
    return -1;
  }
  cookItUp(pool = null, opts = {}) { return cookCrate(this, pool, opts); }
  cookPickNext() { return cookPickNext(this); }

  // ---------- the next song ----------
  prepareNext() {
    if (this.upcoming || this.transition || this.sleepEndOfTrack || !this.track) return;
    if (this.cookMode && !this._cookPicked?.has(this.index)) { (this._cookPicked ||= new Set()).add(this.index); try { cookPickNext(this); } catch (e) { console.warn('pick', e); } }
    const i = this.nextIndex(true);
    if (i < 0) return;
    const t = library.track(this.queue[i]);
    if (!t || t.id === this.failedNext) return;
    this.upcoming = { index: i, track: t };
    this.computePlan();
    // the whole next song comes down now (one download — measuring reuses it), then waits on the other deck
    const ready = () => { if (this.upcoming?.track === t) this.loadNext(); };
    if (t.demo || isCached(t)) ready();
    else prefetchTrack(t, { next: true }).then(ready, ready);
    if (this.wantsAnalysis() && !isAnalyzed(t) && !t.demo) analyze(t).then(() => { if (this.upcoming?.track === t && !this.transition) this.computePlan(); }).catch(() => {});
    if (settings.get('transition') === 'smart' && settings.get('vocalAware') !== false) {
      Promise.all([getLyrics(this.track), getLyrics(t)]).then(() => { if (this.upcoming?.track === t && !this.transition) this.computePlan(); }).catch(() => {});
    }
  }
  loadNext() {
    const nx = this.upcoming, B = this.other, p = this.plan;
    if (!nx || this.transition || B.track === nx.track || B === this.cur) return;
    const at = p ? Math.max(0, expectedB(p, p.mixStart - 6)) : 0;
    this.loadDeck(B, nx.track, at);
    B.setFader(0);
  }
  computePlan({ force = false, floor = null } = {}) {
    if (!this.upcoming || this.transition) return;
    const A = this.cur.track, B = this.upcoming.track;
    if (!A || !B) return;
    const was = this.plan, now = this.cur.el.currentTime || 0;
    // a mix that's armed, that you asked to hear, or that's coming in the next 15 s is never moved under you
    if (!force && was && was.aId === A.id && was.bId === B.id && (was._locked || was._armed || (was.mixStart > now && was.mixStart - now < 15))) return;
    if (was?._armed) this.disarm();
    const level = this.cookMode ? (settings.get('cookLevel') || 'smooth') : null;
    const shape = !!this.ctx && !this.rawFor(A) && !this.rawFor(B) && this.cur.fx;
    const p = planMix(A, B, {
      durA: this.durationOf(this.cur) || A.duration, durB: B.duration, floor: floor ?? (this.playing && now > 1 ? now + 6 : 0), level,
      fx: shape, bg: this.bgMode,
      // (iPhone without Web Audio can't fade at all: songs just follow each other)
      album: (!shape && IOS) || (!this.cookMode && settings.get('gaplessAlbums') && this.isContinuation(A, B)), recent: this.cookHist.slice(-4), n: this._cookN || 0, force: this._forceKind, salt: this.cookSalt,
    });
    if (was?._locked && was.bId === B.id) p._locked = true;
    this.plan = p;
    dlog('plan', { from: A.title, to: B.title, label: p.label, at: Math.round(p.mixStart), bAt: Math.round(p.bStart) });
    this.emit('plan', p);
  }
  isContinuation(A, B) {
    if (!A || !B || A.albumId !== B.albumId) return false;
    const da = A.disc || 1, dbb = B.disc || 1;
    return (dbb === da && B.track === A.track + 1) || (dbb === da + 1 && B.track === 1);
  }
  cancelNext() {
    this.disarm();
    this.plan = null;
    this.upcoming = null;
    this.emit('plan', null);
  }
  invalidateNext() { if (!this.transition) this.cancelNext(); }

  // ---------- mixing ----------
  // get the next song running silently on its spot a few seconds before the mix (the beat lock lines it up)
  arm(p) {
    const A = this.cur, B = this.other, nx = this.upcoming;
    if (B.track !== nx.track) this.loadNext();
    if (B.track !== nx.track) return;
    if (Math.abs(A.el.playbackRate - 1) > 0.001) { this._glide = null; A.el.playbackRate = 1; }
    B.reset(0);
    B.el.playbackRate = p.rate; B.el.preservesPitch = true;
    p._armed = true; p._armAt = performance.now(); p._sched = null;
    const e = expectedB(p, A.el.currentTime || 0);
    if (e >= -0.1) { try { B.el.currentTime = Math.max(0, e + 0.03); } catch (er) { /* */ } B.el.play().catch((er) => dlog('arm-refused', { song: nx.track.title, err: er.name })); }
    dlog('arm', { to: nx.track.title, label: p.label, in: +(p.mixStart - A.el.currentTime).toFixed(2), rs: B.el.readyState });
  }
  // un-arm: the next song stops and waits, both decks back to normal
  disarm(stopB = true) {
    const p = this.plan;
    if (!p?._armed) return;
    p._armed = false; p._sched = null;
    const A = this.cur, B = this.other;
    if (stopB) { try { B.el.pause(); } catch (e) { /* */ } }
    if (B.fx) B.reset(0); else B.setFader(0);
    if (A.fx) A.reset(1, true);
    if (this.echo) clear(this.echo.fb.gain, this.ctx.currentTime, 0);
  }
  mixTick(t) {
    const p = this.plan, A = this.cur, B = this.other;
    if (!p || !this.upcoming || !this.playing || A.el.paused) return;
    if (B.track !== this.upcoming.track && (t > p.mixStart - 45 || this.hidden)) this.loadNext();
    if (!p._armed) {
      if (t >= p.mixStart - (this.hidden ? 9 : 5) && t < p.mixStart + 0.3) this.arm(p);
      return;
    }
    const fx = A.fx && B.fx && this.ctx;
    if (B.el.paused) {
      const e = expectedB(p, t);
      // (the start is timed: a timer for the exact moment, the tick as a backup)
      if (e < -0.06 && e > -1.2 && !B._timed) { B._timed = setTimeout(() => { B._timed = null; if (this.plan === p && p._armed && B.el.paused) this.mixTick(this.cur.el.currentTime || 0); }, Math.max(0, (-e / p.rate) * 1000 - 40)); }
      if (e >= -0.08 && !B._starting) { B._starting = true; try { if (Math.abs(B.el.currentTime - Math.max(0, e)) > 0.05) B.el.currentTime = Math.max(0, e + 0.03); } catch (er) { /* */ } B.el.play().catch(() => {}).finally(() => { B._starting = false; }); }
    } else lockStep(p, A, B, false);
    const bRunning = !B.el.paused && B.el.readyState >= 3;
    // (the next song starts later than the move itself: echo outs etc. keep it silent until it lands)
    const bLater = expectedB(p, t) < 0 && B.track === this.upcoming.track && B.el.readyState >= 2;
    if (fx && (bRunning || bLater) && this.ctx.state === 'running') {
      const T0 = this.ctx.currentTime + (p.mixStart - t);
      // (written once; rewritten if this song's clock and the audio clock drift apart — a stalled stream)
      if (!p._sched && T0 > this.ctx.currentTime + 0.02) p._sched = schedule(this, p, A, B, T0);
      else if (p._sched && Math.abs(p._sched.T0 - T0) > 0.25 && T0 > this.ctx.currentTime + 0.05) { dlog('mix-resched', { off: +(p._sched.T0 - T0).toFixed(2) }); p._sched = schedule(this, p, A, B, T0); }
    }
    if (t >= p.mixStart - 0.03 && (p._sched || (!fx && bRunning))) { this.startTransition(p); return; }
    // written, but the next song isn't there when it should be: undo (this song carries on) and try again later
    if (p._sched && !bRunning && expectedB(p, t) > 0.4) { dlog('mix-abort', { to: this.upcoming.track.title }); this.disarm(); if (this.durationOf(A) - t > 10) this.computePlan({ force: true, floor: t + 3 }); return; }
    // the next song never got going: try again a little later in the song (or let this one end into it)
    if (t >= p.mixStart + 0.7 && !p._sched) {
      dlog('mix-missed', { to: this.upcoming.track.title, b: B.el.readyState, paused: B.el.paused, ctx: this.ctx?.state });
      this.disarm();
      if (this.durationOf(A) - t > 10) this.computePlan({ force: true, floor: t + 3 });
    }
  }
  startTransition(p) {
    const A = this.cur, B = this.other, nx = this.upcoming;
    this.transition = { from: A, to: B, plan: p, at: performance.now(), total: p.overlap * 1000, sched: p._sched, raw: !p._sched };
    if (!p._sched) { this.transition.t0 = performance.now(); if (B.el.paused) B.el.play().catch(() => {}); }
    if (p.kind === 'brake') this.brake(A, p.overlap);
    this.notePlayed(A);
    this.ai = 1 - this.ai;
    this.index = nx.index;
    this.upcoming = null; this.plan = null;
    this._seekTo = null; this._pm = null;
    if (this.cookMode) this.cookHist.push(p.kind || p.style);
    dlog('mix', { to: B.track?.title, label: p.label, bAt: +(B.el.currentTime || 0).toFixed(2), exp: +p.bStart.toFixed(2) });
    this.emit('transition', true);
    this.afterTrackChange(p);
    this.rememberMix(A, B, p);
  }
  transTick() {
    const tr = this.transition, p = tr.plan, A = tr.from, B = tr.to;
    const aPos = A.el.currentTime || 0;
    // (an echo out / riser / chop: the next song starts right as it lands)
    if (B.el.paused && !B._starting && (p.kind === 'brake' || expectedB(p, aPos) >= -0.08 || (tr.sched && this.ctx.currentTime >= tr.sched.TL - 0.1))) {
      B._starting = true;
      const e = Math.max(0, expectedB(p, aPos));
      try { if (Math.abs(B.el.currentTime - e) > 0.05) B.el.currentTime = e; } catch (er) { /* */ }
      B.el.play().catch(() => {}).finally(() => { B._starting = false; });
    }
    if (p.kind !== 'brake' && !A.el.paused && aPos < p.mixEnd + 0.05) lockStep(p, A, B, true);
    if (tr.raw) {
      // no Web Audio (simple engine): the fade is done by hand
      const k = clamp((performance.now() - tr.t0) / Math.max(1, tr.total), 0, 1);
      A.el.volume = clamp((1 - k) * this.volume, 0, 1); B.el.volume = clamp(k * this.volume, 0, 1);
      if (k >= 1) this.endTransition();
      return;
    }
    if (this.ctx.currentTime >= tr.sched.TE || A.el.ended || !A.track) this.endTransition();
    else if (B.el.paused && this.ctx.currentTime >= tr.sched.TL + 1) { dlog('mix-b-late', { song: B.track?.title }); this.endTransition(true); }
  }
  endTransition(now = false) {
    const tr = this.transition;
    if (!tr) return;
    this.transition = null;
    if (brain.pending && !brain.pending.endAt) brain.pending.endAt = Date.now();
    const { from, to, plan: p } = tr;
    clearInterval(this._brakeT);
    if (from !== this.cur) { if (from.fx) from.reset(0); else from.el.volume = 0; from.release(); }
    if (to === this.cur) {
      if (to.fx) to.reset(1, true); else this.applyDeckGain(to);
      if (Math.abs((p.rate || 1) - 1) > 0.002 && !now) this._glide = { d: to, from: to.el.playbackRate, t0: performance.now(), ms: Math.max(6000, (p.beat || 0.5) * 32 * 1000) };
      else to.el.playbackRate = 1;
    }
    if (now && this.echo) this.echo.fb.gain.setTargetAtTime(0, this.ctx.currentTime, 0.1);
    dlog('mix-done', { song: to?.track?.title, at: +(to?.el.currentTime || 0).toFixed(1), playing: !to?.el.paused });
    this._changedAt = performance.now(); this._kick = 0;
    this.emit('transition', false);
    this.updatePosition();
  }
  // vinyl brake: the record slows to a stop (pitch drops with it)
  brake(d, sec) {
    const el = d.el, t0 = performance.now();
    el.preservesPitch = false; el.webkitPreservesPitch = false;
    clearInterval(this._brakeT);
    this._brakeT = setInterval(() => {
      const k = Math.min(1, (performance.now() - t0) / (sec * 1000));
      try { el.playbackRate = Math.max(0.08, 1 - k * k * 0.92); } catch (e) { /* */ }
      if (k >= 1) clearInterval(this._brakeT);
    }, 25);
  }
  // after a tempo-matched mix the song eases back to its own speed (too slowly to hear)
  glideTick() {
    const g = this._glide;
    if (!g) return;
    if (g.d !== this.cur || this.transition) { this._glide = null; return; }
    const k = clamp((performance.now() - g.t0) / g.ms, 0, 1);
    const r = g.from + (1 - g.from) * (k * k * (3 - 2 * k));
    if (Math.abs(g.d.el.playbackRate - r) > 0.0005 || k >= 1) g.d.el.playbackRate = k >= 1 ? 1 : r;
    if (k >= 1) { this._glide = null; this.updatePosition(); }
  }

  // ---------- the clock ----------
  tick() {
    const d = this.cur;
    if (!d.track) return;
    const el = d.el;
    if (!el.paused && el.readyState >= 3 && !el.seeking && (el.currentTime || 0) > 0.5) d._good = { id: d.track.id, pos: el.currentTime, at: performance.now() };
    this.checkSeek(d);
    this.checkStall(d);
    if (this.playing && this.ctx && this.ctx.state !== 'running' && this.ctx.state !== 'closed' && performance.now() - (this._wakeAt || 0) > 1000) { this._wakeAt = performance.now(); this.resume(); }
    this.syncPlayState(d);
    this.emit('time');
    const nowMs = performance.now();
    if (this.playing && !el.paused) {
      if (nowMs - (this._posAt || 0) > 1000 || Math.abs((el.playbackRate || 1) - (this._posRate || 1)) > 0.004) { this._posAt = nowMs; this._posRate = el.playbackRate || 1; this.updatePosition(); }
      const dt = Math.min(1, (nowMs - (this._lastTick || nowMs)) / 1000);
      this._lastTick = nowMs;
      if (dt > 0) library.addListening(dt, d.track.id);
    } else this._lastTick = 0;
    if (this.sleepAt && Date.now() >= this.sleepAt) {
      this.sleepAt = 0;
      if (d.fx) d.fadeTo(0, 8, 'lin'); else d.el.volume = 0;
      setTimeout(() => { this.pause(); this.emit('sleep'); }, 8000);
      return;
    }
    if (this.transition) { this.transTick(); return; }
    this.glideTick();
    if (!this.playing || el.paused) return;
    const t = el.currentTime || 0;
    // the next song and its mix are worked out 3 s into every song: skips, Hear it and the mix are all instant
    if (!this.upcoming && (t > 3 || this.duration - t < 60)) this.prepareNext();
    if (this.plan) this.mixTick(t);
    if (Math.floor(t) % 5 === 0) this.saveState();
  }
  // the screen always matches what you hear
  syncPlayState(d) {
    const el = d.el;
    const moving = !el.paused && (el.currentTime || 0) > (this._lastCt ?? -1) + 0.05;
    this._lastCt = el.currentTime || 0;
    if (this._pausing || el.seeking || this.transition || performance.now() - d.loadedAt < 1500) { this._stuck = 0; return; }
    if (!this.playing && moving) { this.playing = true; this.emit('state'); this.updateMediaSession(); this._stuck = 0; } else if (this.playing && el.paused && !el.ended && !d.recovering) {
      if (performance.now() - (this._changedAt || 0) < 8000 && (this._kick || 0) < 3) { this._kick = (this._kick || 0) + 1; dlog('resume-after-change', { song: d.track?.title, n: this._kick }); this.resume(); el.play().catch(() => {}); return; }
      if ((this._stuck = (this._stuck || 0) + 1) >= 10) { this._stuck = 0; this.playing = false; this.emit('state'); this.updatePosition(); }
    } else this._stuck = 0;
  }

  // ---------- recovery ----------
  resumePos(d) {
    const ct = d.el.currentTime || 0;
    const good = d._good && d._good.id === d.track?.id ? d._good : null;
    if (this._seekDeck === d && this._seekTo != null && (!good || good.at < this._seekAt)) return this._seekTo;
    return Math.max(ct, good?.pos || 0) || d.wantStart || 0;
  }
  reopenAt(d, at, src = null) {
    const t = d.track;
    if (!t) return;
    this.disarm();
    this._seekTo = at; this._seekAt = performance.now(); this._seekDeck = d; this._pm = null;
    d.load(t, at, src || (d.el.currentSrc || '').split('#')[0] || null);
    this.applyDeckGain(d);
    if (d.fx) { d.setFader(0); d.el.addEventListener('playing', () => { if (d === this.cur && d.track === t) d.fadeTo(1, 0.12, 'in'); }, { once: true }); setTimeout(() => { if (d === this.cur && d.track === t && d.fx && d.n.fader.gain.value < 0.5) d.fadeTo(1, 0.12); }, 3000); }
    if (this.playing) d.el.play().catch(() => {});
    this.emit('time'); this.updatePosition();
  }
  // nothing coming in for 10 s while it should be playing: reopen the song at that spot (once per spot)
  checkStall(d) {
    const el = d.el;
    if (!this.playing || el.paused || this.transition || !d.track || d.track.demo || d.recovering) { this._stall = null; return; }
    const ct = el.currentTime || 0, now = performance.now();
    if (!this._stall || this._stall.d !== d || Math.abs(this._stall.ct - ct) > 0.05) { this._stall = { d, ct, at: now }; return; }
    if (now - this._stall.at < 10000 || (el.readyState >= 3 && !el.seeking) || this._stall.done === ct) return;
    this._stall.done = ct; this._stall.at = now;
    dlog('stall-reopen', { song: d.track?.title, ct, rs: el.readyState });
    this.reopenAt(d, this.resumePos(d));
  }
  checkSeek(d) {
    if (this._seekTo == null || this._seekDeck !== d) return;
    const age = performance.now() - this._seekAt, el = d.el;
    if (Math.abs(el.currentTime - this._seekTo) < 1 || age > 15000 || (!el.seeking && el.readyState >= 3 && age > 3000)) { if (age > 250) this._seekTo = null; return; }
    if (el.seeking && !this._seekRetried && this.playing && age > 6000 && el.readyState < 2) { this._seekRetried = true; this.reopenAt(d, this._seekTo); this._seekRetried = true; }
  }
  async corsOk(url) {
    if (this._corsOk !== undefined) return this._corsOk;
    try {
      const r = await fetch(url, { headers: { Range: 'bytes=0-1' }, mode: 'cors', cache: 'no-store', signal: AbortSignal.timeout(6000) });
      try { r.body?.cancel(); } catch (e) { /* */ }
      this._corsOk = true;
    } catch (e) {
      if (e.name === 'TimeoutError' || navigator.onLine === false) return true;
      this._corsOk = false;
    }
    return this._corsOk;
  }
  // A song failed to load: 1. re-find the Plex server  2. plain playback if the server blocks Web Audio
  // 3. a converted MP3 from Plex  4. skip, with one message
  async recover(d, err) {
    if (!d.track || d.recovering) return;
    d.recovering = true;
    try {
      const t = d.track, pos = this.resumePos(d), wasCur = d === this.cur, at = d.attempt || 0;
      dlog('error', { song: t?.title, code: err?.code, pos, attempt: at, cur: wasCur });
      const retry = (stage, src, raw = d.raw) => {
        if (raw !== d.raw) d.use(raw);
        if (d.fx) d.reset(wasCur ? 1 : 0);
        d.load(t, pos, src); d.attempt = stage;
        this.applyDeckGain(d);
        if (wasCur) { d.setFader(1); if (this.playing) d.el.play().catch(() => {}); } else d.setFader(0);
      };
      if (t.plex && plex.connected) {
        if (at < 1) {
          if (wasCur) this.setBuffering(true);
          const changed = await plex.reconnect();
          if (d.track !== t) return;
          if (changed) { retry(1, plex.partUrl(t)); return; }
        }
        if (at < 2 && !d.raw && err?.code !== 1 && !(await this.corsOk(plex.partUrl(t)))) {
          if (d.track !== t) return;
          this.plexNoCors = true;
          retry(2, plex.partUrl(t), true);
          this.emit('fallback');
          return;
        }
        if (at < 3) { retry(3, plex.transcodeUrl(t)); return; }
      } else if (at < 1 && !t.demo && navigator.onLine !== false) { retry(1, trackSrc(t)); return; }
      if (!wasCur) { if (this.upcoming?.track === t && !this.transition) { this.failedNext = t.id; this.cancelNext(); } return; }
      this.errors++;
      this.emit('error', t, err);
      if (this.errors <= 4 && this.index + 1 < this.queue.length) setTimeout(() => { if (this.cur.track === t) this.playIndex(this.index + 1); }, 600);
      else { this.playing = false; this.emit('state'); }
    } finally { d.recovering = false; }
  }

  // ---------- measuring ----------
  scheduleAnalysis(t) {
    clearTimeout(this._anTimer);
    if (this._anCtl && this._anFor !== t?.id && this._anFor !== this.upcoming?.track?.id) { this._anCtl.abort(); this._anCtl = null; }
    if (!t) return;
    if (!this.wantsAnalysis() || isAnalyzed(t)) { this.warmAhead(t); return; }
    const go = () => {
      if (this.track !== t) return;
      const el = this.cur.el;
      if (this.playing && (el.paused || el.readyState < 3 || backgroundHeld())) { this._anTimer = setTimeout(go, 1500); return; }
      this._anCtl = new AbortController(); this._anFor = t.id;
      analyze(t, { signal: this._anCtl.signal }).then(() => this.warmAhead(t), () => {});
    };
    this._anTimer = setTimeout(go, 1200);
  }
  // the next songs in the queue are measured while this one plays, so every mix has real beats
  warmAhead(t) {
    const run = ++this._aheadRun;
    if (isAnalyzed(t)) setTimeout(() => { if (this.track === t) verifyBpm(t, { reanalyze: false }); }, 4000);
    if (this.cookMode) { plexPrepare(t); const up = []; for (let k = 1; k <= 30; k++) { const n = library.track(this.queue[this.index + k]); if (n) up.push(n); } plexPrepareMany(up); }
    setTimeout(() => { if (this.track !== t || this.hidden) return; for (let k = 0; k <= 2; k++) { const n = library.track(this.queue[this.index + k]); if (n) hearWithAI(n); } }, 5000);
    if (!this.wantsAnalysis()) return;
    (async () => {
      for (let k = 1, seen = 0; k <= 8 && seen < (this.cookMode ? 4 : 2); k++) {
        if (run !== this._aheadRun || this.track !== t) return;
        const n = library.track(this.queue[this.index + k]);
        if (!n) break;
        seen++;
        if (isAnalyzed(n) || n.demo) continue;
        for (let w = 0; w < 40 && (this.transition || this.cur.el.readyState < 3); w++) await new Promise((r) => setTimeout(r, 1500));
        if (run !== this._aheadRun || this.track !== t) return;
        await analyze(n).catch(() => null);
        if (this.upcoming?.track === n && !this.transition) this.computePlan();
      }
    })();
  }
  wantsAnalysis() {
    const s = settings.v;
    return s.bpmDetect === 'auto' || s.transition === 'smart' || (s.skipSilence && s.transition !== 'off') || (s.autoLevel && s.leveling !== 'off');
  }
  onAnalysis(id) {
    if (this.track?.id === id) { this.applyDeckGain(this.cur, true); if (this.upcoming) this.computePlan(); }
    if (this.upcoming?.track.id === id) { if (this.other.track?.id === id) this.applyDeckGain(this.other); this.computePlan(); }
    this.emit('analysis', id);
  }
  onSetting(k) {
    if (['eqOn', 'limiter'].includes(k)) { this.rewire(); this.decks.forEach((d) => d.track && this.applyDeckGain(d, true)); }
    if (['eqPreset', 'eqBands', 'eqOn'].includes(k)) this.applyEq();
    if (k === 'mono') this.applyMono();
    if (k === 'lockButtons' || k === 'seekStep') this.applyLockButtons();
    if (['leveling', 'levelPreamp', 'autoLevel', 'limiter', '*'].includes(k)) this.decks.forEach((d) => d.track && this.applyDeckGain(d, true));
    if (['transition', 'crossfadeSec', 'fadeCurve', 'gaplessAlbums', 'skipSilence', 'beatMatch', 'tempoMatch', 'tempoMatchMax', 'djStyle', 'cookLevel', 'harmonicMix', 'djEffects', '*'].includes(k)) {
      if (this.upcoming && !this.transition) this.computePlan({ force: true });
      if (this.track && this.wantsAnalysis() && !isAnalyzed(this.track)) analyze(this.track).catch(() => {});
    }
  }
  setSleep(v) {
    this.sleepAt = 0; this.sleepEndOfTrack = false;
    if (v === 'track') { this.sleepEndOfTrack = true; this.invalidateNext(); } else if (v) this.sleepAt = Date.now() + v * 60000;
    this.emit('sleep-set');
  }
  onVisibility() {
    if (this.hidden) {
      if (this.upcoming?.track) prefetchTrack(this.upcoming.track, { next: true });
      if (IOS) holdBackground(3600000);
      try { if (navigator.audioSession) navigator.audioSession.type = 'playback'; } catch (e) { /* */ }
      this.resume();
      dlog('screen-off', { song: this.track?.title, audio: this.ctx?.state, playing: this.playing });
    } else {
      holdBackground(0, { release: true });
      this.resume();
      dlog('screen-on', { song: this.track?.title, audio: this.ctx?.state });
    }
  }

  // ---------- the taste AI ----------
  rememberMix(A, B, p) {
    try {
      const ta = A.track, tb = B.track;
      if (!ta || !tb || p.style === 'gapless') return;
      const aA = library.analysis.get(ta.id), aB = library.analysis.get(tb.id);
      const durA = this.durationOf(A) || ta.duration || 1;
      const eA = meanLoud(aA, p.mixStart, p.mixStart + 8), eB = meanLoud(aB, p.bStart, p.bStart + 8);
      const mixF = brain.mixFeatures({
        energyGap: eA != null && eB != null ? eB - eA : null, leaveStrong: p.exitKind === 'chorus',
        enterSection: !!p.enterSection, enterLand: !!p.enterLand, enterIntro: !!p.enterIntro, exitFrac: p.mixStart / durA,
        beats: p.style === 'blend' ? p.beats : 0, stretch: Math.abs((p.rate || 1) - 1),
        keyFit: aA?.camelot && aB?.camelot ? keyCompat(aA.camelot, aB.camelot) : null, kind: p.kind || p.style, keySafe: p.keySafe, level: p.level || 'dj', club: p.level === 'club',
      });
      const pickF = this._pickF?.id === tb.id ? this._pickF.f : null;
      brain.mixStarted({ from: ta.title, to: tb.title, toId: tb.id, pickF, mixF, label: p.label });
      if (brain.pending) brain.pending.toId = tb.id;
      this.emit('mix-rate', true);
    } catch (e) { /* learning never gets in the way of the music */ }
  }
  rateMix(good) { const ok = brain.rate(good, 'thumb'); this.emit('mix-rate', false); return ok; }

  // ---------- lock screen / CarPlay ----------
  updateMediaSession() {
    if (!('mediaSession' in navigator)) return;
    const t = this.track;
    if (!t) return;
    const abs = (u) => new URL(u, location.href).href;
    const meta = (artwork) => new MediaMetadata({ title: t.title || 'Unknown song', artist: t.artist || '', album: t.album || '', artwork });
    const cached = this._lockArt?.id === t.artId ? this._lockArt.art : null;
    const direct = t.artId ? [512, 1024].map((sz) => ({ src: abs(artUrl(t.artId, sz)), sizes: `${sz}x${sz}`, type: 'image/jpeg' })) : [{ src: abs('./icons/icon-512.png'), sizes: '512x512', type: 'image/png' }];
    const ms = navigator.mediaSession;
    if (this._msFor !== t || !ms.metadata) { ms.metadata = meta(cached || direct); this._msFor = t; }
    if (t.artId && !cached && this._artReq !== t.artId) {
      this._artReq = t.artId;
      lockScreenArtwork(t.artId).then((art) => { if (!art || this.track !== t) return; this._lockArt = { id: t.artId, art }; ms.metadata = meta(art); });
    }
    document.title = `${t.title} · ${t.artist}`;
    if (!this._msWired) {
      this._msWired = true;
      const set = (a, f) => { try { ms.setActionHandler(a, f); } catch (e) { /* unsupported */ } };
      set('play', () => this.play());
      set('pause', () => this.pause());
      set('stop', () => this.pause());
      set('seekto', (e) => this.seek(e.seekTime));
      this.applyLockButtons();
    }
    this.updatePosition();
  }
  applyLockButtons() {
    if (!('mediaSession' in navigator)) return;
    const ms = navigator.mediaSession;
    const set = (a, f) => { try { ms.setActionHandler(a, f); } catch (e) { /* unsupported */ } };
    const step = settings.get('seekStep') || 15;
    if (settings.get('lockButtons') === 'seek') {
      set('previoustrack', null); set('nexttrack', null);
      set('seekbackward', (e) => this.seek(this.currentTime - (e.seekOffset || step)));
      set('seekforward', (e) => this.seek(this.currentTime + (e.seekOffset || step)));
    } else {
      set('seekbackward', null); set('seekforward', null);
      set('previoustrack', () => this.prev());
      set('nexttrack', () => this.next());
    }
  }
  updatePosition() {
    if (!('mediaSession' in navigator)) return;
    navigator.mediaSession.playbackState = this.playing ? 'playing' : 'paused';
    const dur = this.duration;
    if (dur && navigator.mediaSession.setPositionState) {
      try { navigator.mediaSession.setPositionState({ duration: dur, position: clamp(this.currentTime, 0, dur), playbackRate: this.cur.el.playbackRate || 1 }); } catch (e) { /* */ }
    }
  }

  // ---------- saved between visits ----------
  saveNow() {
    return db.kv.set('state', { queue: this.queue, index: this.index, pos: this.currentTime, shuffle: this.shuffle, repeat: this.repeat, origQueue: this.origQueue, context: this.context });
  }
  debouncedSave() { let t; return () => { clearTimeout(t); t = setTimeout(() => this.saveNow(), 400); }; }
  async restore() {
    const v = await db.kv.get('volume');
    if (typeof v === 'number') this.volume = v;
    if (!settings.get('resumeSession')) return;
    const s = await db.kv.get('state');
    if (!s || !s.queue?.length) return;
    this.queue = s.queue.filter((id) => library.track(id));
    if (!this.queue.length) return;
    this.index = clamp(this.queue.indexOf(s.queue[s.index]), 0, this.queue.length - 1);
    this.shuffle = !!s.shuffle;
    this.repeat = s.repeat || 'off';
    this.origQueue = s.origQueue;
    this.context = s.context;
    const t = library.track(this.queue[this.index]);
    this.loadDeck(this.cur, t, s.pos || 0);
    this.cur.setFader(1);
    this.emit('track', t);
    this.emit('queue');
    this.emit('state');
    this.updateMediaSession();
  }
}

export const engine = new Player();

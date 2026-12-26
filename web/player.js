'use strict';
/* The player: today's list, everything they have liked, the catalogue, and the song playing. One read (/api/home)
   brings the whole shelf; pages are drawn from it here, so moving around never waits for the server. */
const $ = (s, el = document) => el.querySelector(s), $$ = (s, el = document) => [...el.querySelectorAll(s)];
const esc = (s) => String(s ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));
const mmss = (s) => { s = Math.max(0, Math.round(s || 0)); return `${s / 60 | 0}:${String(s % 60).padStart(2, '0')}`; };
const phone = matchMedia('(max-width: 699px)'), calm = matchMedia('(prefers-reduced-motion: reduce)');
const keep = { get: (k, d) => { try { return JSON.parse(localStorage.getItem(`zyp:${k}`)) ?? d; } catch { return d; } }, set: (k, v) => { try { localStorage.setItem(`zyp:${k}`, JSON.stringify(v)); } catch { /* full or private */ } } };
const I = {
  plus: '<svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg>',
  play: '<svg class="f" viewBox="0 0 24 24"><path d="M7.5 4.8c0-.9 1-1.5 1.8-1l11 7.1c.7.5.7 1.6 0 2.1l-11 7.2c-.8.5-1.8-.1-1.8-1z"/></svg>',
  pause: '<svg class="f" viewBox="0 0 24 24"><rect x="6" y="4.5" width="4.2" height="15" rx="1.3"/><rect x="13.8" y="4.5" width="4.2" height="15" rx="1.3"/></svg>',
  next: '<svg class="f" viewBox="0 0 24 24"><path d="M5 5.6c0-.8.9-1.3 1.6-.8l9 6.3c.6.4.6 1.3 0 1.7l-9 6.4c-.7.5-1.6 0-1.6-.8z"/><rect x="17" y="4.8" width="2.6" height="14.4" rx="1.2"/></svg>',
  prev: '<svg class="f" viewBox="0 0 24 24"><path d="M19 5.6c0-.8-.9-1.3-1.6-.8l-9 6.3c-.6.4-.6 1.3 0 1.7l9 6.4c.7.5 1.6 0 1.6-.8z"/><rect x="4.4" y="4.8" width="2.6" height="14.4" rx="1.2"/></svg>',
  heart: '<svg viewBox="0 0 24 24"><path d="M12 20s-7.5-4.6-7.5-10.2A4.3 4.3 0 0 1 12 7a4.3 4.3 0 0 1 7.5 2.8C19.5 15.4 12 20 12 20z"/></svg>',
  mix: '<svg viewBox="0 0 24 24"><path d="M4 7h3.5c4 0 5 10 9 10H20M4 17h3.5c1.5 0 2.6-1.4 3.5-3M13 10c.9-1.6 2-3 3.5-3H20M17.5 4.5 20 7l-2.5 2.5M17.5 14.5 20 17l-2.5 2.5"/></svg>',
  find: '<svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="6.5"/><path d="M16 16l4 4"/></svg>',
  day: '<svg viewBox="0 0 24 24"><rect x="4" y="5.5" width="16" height="14.5" rx="2.5"/><path d="M4 10h16M8.5 3.5v4M15.5 3.5v4"/></svg>',
  lib: '<svg viewBox="0 0 24 24"><path d="M5 4.5v15M9.5 4.5v15M14 5l4.5 14.2"/></svg>',
  wall: '<svg viewBox="0 0 24 24"><rect x="4.5" y="4.5" width="6" height="6" rx="1"/><rect x="13.5" y="4.5" width="6" height="6" rx="1"/><rect x="4.5" y="13.5" width="6" height="6" rx="1"/><rect x="13.5" y="13.5" width="6" height="6" rx="1"/></svg>',
  list: '<svg viewBox="0 0 24 24"><path d="M4.5 6.5h15M4.5 12h15M4.5 17.5h15"/></svg>',
  full: '<svg viewBox="0 0 24 24"><path d="M14 4.5h5.5V10M10 19.5H4.5V14M19.5 4.5 13.5 10.5M4.5 19.5l6-6"/></svg>',
  small: '<svg viewBox="0 0 24 24"><path d="M19.5 9.5H14.5V4.5M4.5 14.5h5v5M14.5 9.5l5.5-5.5M9.5 14.5 4 20"/></svg>',
  down: '<svg viewBox="0 0 24 24"><path d="M5.5 9l6.5 6.5L18.5 9"/></svg>',
  out: '<svg viewBox="0 0 24 24"><path d="M13 5h6v6M19 5l-8 8M17 14v4.5H5.5V7H10"/></svg>',
  loop: '<svg viewBox="0 0 24 24"><path d="M5 11V9.500A3.500 3.500 0 0 1 8.500 6H19M16 3l3 3-3 3M19 13v1.500a3.500 3.500 0 0 1-3.500 3.500H5M8 21l-3-3 3-3"/></svg>',
  l: '<svg viewBox="0 0 24 24"><path d="M14.5 6 8.5 12l6 6"/></svg>', r: '<svg viewBox="0 0 24 24"><path d="M9.5 6l6 6-6 6"/></svg>',
  no: '<svg viewBox="0 0 24 24"><path d="M6.5 6.5l11 11M17.5 6.5l-11 11"/></svg>',
  me: '<svg viewBox="0 0 24 24"><circle cx="12" cy="8.3" r="3.8"/><path d="M4.8 20c.8-6.4 13.600-6.400 14.400 0"/></svg>',
  dots: '<svg viewBox="0 0 24 24"><path d="M5.500 12h.01M12 12h.01M18.500 12h.01" stroke-width="2.600"/></svg>',
  talk: '<svg viewBox="0 0 24 24"><path d="M6 19.500v-2.900C1.600 12 5 4.800 12 4.800s10 13.200 0 13.200c-1.600 0-2.700-.1-3.600-.4-1 .9-1.800 1.500-2.400 1.900z"/></svg>',
};
const TONGUES = [['cmn', '国语'], ['yue', '粤语'], ['ko', '韩语'], ['ja', '日语'], ['en', '英语'], ['instrumental', '纯音乐']];
const root = document.documentElement; let UID = root.dataset.uid || '';

async function api(path, q, body) {
  const r = await fetch(`/api/${path}${q ? `?${new URLSearchParams(q)}` : ''}`, { method: body ? 'POST' : 'GET', headers: { 'x-zhiyin-uid': UID, ...(body && { 'content-type': 'application/json' }) }, body: body && JSON.stringify(body) });
  if (r.status === 401) { if (UID) location.href = '/login'; throw new Error('login'); }
  if (r.status === 409 && (await r.clone().json().catch(() => ({}))).detail === 'account-changed') { location.reload(); throw new Error('account'); }
  const d = await r.json().catch(() => ({}));
  if (!r.ok) throw Object.assign(new Error(typeof d.detail === 'string' ? d.detail : ''), { status: r.status });
  return d;
}

/* ---------- the shelf ---------- */
let DB, M = new Map(), mine = [], byKey = new Map(), hidden = new Set(), likes = new Map(), kinds = new Map();
const out = (s) => hidden.has(s.v), liked = (s) => likes.get(s.v) ?? (s.k === 'mine' || s.k === 'like');

const stock = async () => { const d = await api('home'); fill(d); keep.set('shelf', { uid: UID, lang: LANG, d }); };
// what the last visit read is drawn at once; the new reading takes its place when it comes
const last = () => { const k = keep.get('shelf'); if (k?.uid !== UID || k.lang !== LANG || !k.d?.songs?.length) return false; fill(k.d); return true; };
function fill(d) {
  DB = d; M = new Map(); byKey = new Map(); mine = []; hidden = new Set(d.no); likes = new Map(); kinds = new Map(d.today); stock.at = Date.now();
  const lent = d.me?.sample; if (lent) kinds = new Map();   // the sample's songs are nobody's likes to the person looking
  for (const s0 of d.songs) {
    const s = { ...s0 };      // what is kept stays as it was read
    if (lent) { s.k = 'new'; delete s.at; delete s.why; }
    if (s.z) { const b = atob(s.z), x = new Int8Array(b.length); let n = 0; for (let i = 0; i < b.length; i++) { x[i] = b.charCodeAt(i); n += x[i] * x[i]; } s.z = x; s.zn = Math.sqrt(n) || 1; }
    s.l ||= []; M.set(s.v, s);
    if (!liked(s)) continue;
    const k = keyOf(s); if (byKey.has(k)) continue;
    mine.push(s); byKey.set(k, s);
  }
  mine.sort((a, b) => (b.at || '').localeCompare(a.at || ''));
}
// a song from the catalogue: theirs if they already like it, under whatever video
function take(s) {
  const have = M.get(s.v) || byKey.get(keyOf(s));
  if (have) return have;
  s.l ||= []; M.set(s.v, s); return s;
}
// "世界の秘密 - Sekai no Himitsu", "Best Part (feat. H.E.R.)": the name, and what stands beside it quietly
function name(s) {
  if (s._n) return s._n;
  let x = s.t, side = [];
  const ro = x.match(/^(.*[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af].*?) - ([\x20-\x7e’]+)$/);
  if (ro) x = ro[1];
  x = x.replace(/\s*[(（[]([^()（）[\]]+)[)）\]]/g, (m, y, i) => { if (!i) return m; side.push(y.replace(/^(feat\.?|ft\.?|with)\s*/i, 'feat. ')); return ''; });
  const bare = x.match(/\s(?:feat|ft)\.?\s*(\S.*)$/i);
  if (bare?.index > 0) { side.unshift(`feat. ${bare[1]}`); x = x.slice(0, bare.index); }
  return (s._n = [x.trim() || s.t, side.join(' · ')]);
}
// one song under two videos is one song; its live version or remix is another
const keyOf = (s) => { const [n, v] = name(s); return `${n}|${v.split(' · ').filter((x) => x && !x.startsWith('feat.')).join('')}|${s.a[0]?.[0] || ''}`.toLowerCase().replace(/\s+/g, ''); };
// what the server's text.fold does, but for Traditional characters, which it answers for (/api/catalog/fold)
const fold = (s) => s.normalize('NFKC').toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');
const folded = async (q) => (/[\u3400-\u9fff]/.test(q) ? (await api('catalog/fold', { q }).catch(() => null))?.q : '') || fold(q);
const has = (s, f) => (s.s ||= fold(s.t) + '|' + s.a.map((a) => fold(a[0])).join('|')).split('|').some((x) => x.includes(f));

/* ---------- songs as the page shows them ---------- */
const title = (s) => { const [a, b] = name(s); return esc(a) + (b ? `<em>${esc(b)}</em>` : ''); };
const who = (s) => s.a.filter((a) => a[0]).slice(0, 2).map(([n, id]) => `<a href="#/artist/${esc(id) || `~${encodeURIComponent(n)}`}">${esc(n)}</a>`).join(LANG === 'en' ? ', ' : '、');
const alb = (s) => (s.al ? (s.al[1] ? `<a href="#/album/${esc(s.al[1])}">${esc(s.al[0])}</a>` : esc(s.al[0])) : '');
const src = (s, n) => (s.c || '').replaceAll('{s}', n);
const pic = (url, n) => esc((url || '').replaceAll('{s}', n).replace(/=w\d+-h\d+/, `=w${n}-h${n}`));
const cover = (s, n = 120, eager) => `<span class="cv"><img referrerpolicy="no-referrer" src="${esc(src(s, n))}" alt="" ${eager ? '' : 'loading="lazy"'} decoding="async">`;
const poor = (im) => { if (im.dataset.x || !im.src.includes('ytimg')) return; im.dataset.x = 1; im.classList.add('z'); im.src = im.src.replace('hq720', 'hqdefault'); };
document.addEventListener('error', (e) => { if (e.target.tagName === 'IMG') poor(e.target); }, true);
document.addEventListener('load', (e) => { const im = e.target; if (im.tagName === 'IMG' && im.src.includes('ytimg') && im.naturalWidth <= 120) poor(im); }, true);
const EQ = '<span class="eq"><span><b></b><b></b><b></b></span></span></span>';
const hrt = (s) => `<button class="hrt ${liked(s) ? 'on' : ''}" data-like="${s.v}" aria-label="${liked(s) ? t('不再喜欢') : t('喜欢')}">${I.heart}</button>`;
const tagOf = (k) => (k === 'new' ? `<span class="tag">${t('新')}</span>` : k === 'again' ? `<span class="tag">${t('再听')}</span>` : '<span></span>');
const row = (s, i, { wide, kind, no } = {}) => `<div class="row" tabindex="0" data-v="${s.v}" data-i="${i}">${no ? `<span class="no num">${no}</span>` : cover(s) + EQ}<div style="min-width:0"><div class="t">${title(s)}</div><div class="a">${who(s)}</div></div>${wide ? `<div class="al">${s.al && name({ t: s.al[0] })[0] !== name(s)[0] ? alb(s) : ''}</div>` : ''}${tagOf(kind)}${hrt(s)}<span class="d"><span>${s.d ? mmss(s.d) : ''}</span><button data-more="${s.v}" aria-label="${t('更多')}">${I.dots}</button></span></div>`;
const card = (s, i, label = '') => `<div class="card" tabindex="0" data-v="${s.v}" data-i="${i}">${label ? `<div class="lb">${label}</div>` : ''}${cover(s, 400)}<span class="pl">${I.play}</span>${EQ}<div class="t">${title(s)}</div><div class="a">${who(s)}</div></div>`;
const face = (a) => `<a class="card round" href="#/artist/${esc(a.id)}"><span class="cv"><img referrerpolicy="no-referrer" src="${pic(a.thumb, 400)}" alt="" loading="lazy"></span><div class="t">${esc(a.name)}</div></a>`;

/* a block of songs plays in the order it is shown; `lists` lets a click find its queue and who asked for it */
let lists = [];
function block(songs, html, attr = '', from = 'pick') { lists.push(Object.assign([...songs], { from, mix: songs.mix })); return `<div data-list="${lists.length - 1}" ${attr}>${html}</div>`; }
const rows = (songs, o = {}) => block(o.all || songs, songs.map((s, i) => row(s, i, { ...o, kind: o.tags && kinds.get(s.v), no: o.no && i + 1 })).join(''), `class="rows ${o.two ? 'two' : ''} ${o.wide ? 'wide' : ''}" ${o.r ? `style="--r:${o.r}"` : ''}`, o.from);
const shelf = (songs, label) => block(songs, songs.map((s, i) => card(s, i, label?.(s))).join(''), 'class="shelf"');
const arrows = () => `<div class="ar"><button data-ar="-1" aria-label="${t('往左')}">${I.l}</button><button data-ar="1" aria-label="${t('往右')}">${I.r}</button></div>`;
const sec = (h, body, more = '') => (body ? `<section class="sec"><header><h2>${h}</h2>${more}</header>${body}</section>` : '');
const strip = (h, songs, label) => (songs.length ? sec(h, shelf(songs, label), arrows()) : '');
const btn = (what, label, icon = I.play, pri = 1) => `<button class="btn ${pri ? 'pri' : ''}" ${what}>${icon}${label}</button>`;

/* ---------- an order worth listening to: not a shuffle ---------- */
const near = (a, b) => { if (!a?.z || !b?.z || a.z.length !== b.z.length) return .1; let s = 0; for (let i = 0; i < a.z.length; i++) s += a.z[i] * b.z[i]; return s / a.zn / b.zn; };
const DAY = 864e5, day = (iso) => { const [y, m, d] = (iso || '').split('-').map(Number); return y ? new Date(y, (m || 1) - 1, d || 1) : null; };
const days = (iso) => (iso ? (Date.now() - day(iso)) / DAY : 400);
function mix(songs, first, most = 60) {
  const left = songs.filter((s) => s !== first && !out(s)), done = first ? [first] : [];
  while (left.length && done.length < most) {
    const prev = done.at(-1), last = done.slice(-8).map((s) => s.a[0]?.[0]);
    let best = 0, bv = -9;
    // a long list is sampled; a short one is looked through, or the only other artist left could be missed
    for (let k = 0; k < 46 && k < left.length; k++) {
      const i = left.length > 46 ? Math.random() * left.length | 0 : k, s = left[i];
      const w = 1.3 * near(prev, s) + .5 * Math.min(1, days(s.last) / 60) + .12 * Math.min(6, s.n || 0) + .5 * Math.random() - 2 * last.includes(s.a[0]?.[0]) - 2 * (!!prev && last.at(-1) === s.a[0]?.[0]);
      if (w > bv) { bv = w; best = i; }
    }
    done.push(left.splice(best, 1)[0]);
  }
  return done;
}
// one kind of music: theirs, with a new song every fourth
const kindMix = (own, fresh) => { const m = mix(own), f = mix(fresh, null, 20); let k = 0; return [...m.flatMap((s, i) => (i % 4 === 2 && f[k] ? [s, f[k++]] : [s])), ...f.slice(k)]; };

/* ---------- pages ---------- */
const loc = { 'zh-Hans': 'zh-CN', 'zh-Hant': 'zh-HK', en: 'en' }[LANG], when = (o) => new Intl.DateTimeFormat(loc, o);
const span = (secs) => { const m = Math.round(secs / 60), h = m / 60 | 0; return h ? t('{h} 小时 {m} 分钟', { h, m: m % 60 }) : t('{n} 分钟', { n: m }); };
const count = (n) => t('{n} 首', { n });
const seeded = (seed) => () => ((seed = (seed * 1664525 + 1013904223) >>> 0) / 4294967296);
const songsToday = () => DB.today.map(([v]) => M.get(v)).filter(Boolean);

function today(all) {
  if (guest() && !all) return door();
  const songs = songsToday(), d0 = day(DB.date), y = d0.getFullYear(), fresh = songs.filter((s) => kinds.get(s.v) === 'new').length;
  const head = `<div class="top"><h1>${when({ month: 'long', day: 'numeric' }).format(d0)}<span>${when({ weekday: 'long' }).format(d0)}</span></h1><button class="acct" data-acct aria-label="${t('账号')}">${I.me}</button></div>
    ${guest() ? '' : stateLine()}${songs.length ? `<p class="sub">${guest() ? t('示例听众的今天') : t('{n} 首，{span}，{k} 首新的', { n: songs.length, span: span(songs.reduce((n, s) => n + (s.d || 230), 0)), k: fresh })}</p>
    <div class="acts">${btn('data-play', t('播放'))}${DB.pid ? `<a class="btn" href="https://music.youtube.com/playlist?list=${DB.pid}" target="_blank" rel="noopener">${I.out}${t('在 YouTube Music 里听')}</a>` : ytm()}</div>` : ''}`;
  if (!songs.length) return { html: head + (busy() ? '' : `<p class="none">${t('今天的歌单没有排出来')}</p><div class="acts"><button class="btn" data-renew>${t('再试一次')}</button></div>`) };
  if (all) return { html: head + rows(songs, { wide: 1, tags: !guest(), from: 'station' }) };
  const n = phone.matches ? 6 : innerWidth >= 1700 ? 12 : 10;
  const first = rows(songs.slice(0, n), { two: 1, tags: 1, from: 'station', all: songs, r: innerWidth >= 1700 ? 4 : 5 });
  // the like made nearest this day in each earlier year
  const then = [];
  for (let yy = y - 1; yy >= 2010; yy--) {
    const t0 = new Date(yy, d0.getMonth(), d0.getDate()), off = (s) => Math.abs(day(s.at) - t0) / DAY, far = (s) => off(s) - 3.5 * Math.min(6, s.n || 0) - 7 * (s.ty === 'ATV');
    const c = mine.filter((s) => s.at && off(s) < 20 && s.d < 480 && !out(s)).sort((a, b) => far(a) - far(b));
    if (c[0]) then.push(c[0]);
  }
  const luck = seeded(y * 400 + d0.getMonth() * 31 + d0.getDate());
  const quiet = mine.filter((s) => s.ty === 'ATV' && days(s.at) > 500 && days(s.last) > 150 && !kinds.has(s.v) && !out(s)).map((s) => [luck() + .06 * Math.min(6, s.n || 0), s]).sort((a, b) => b[0] - a[0]).slice(0, 14).map((x) => x[1]);
  const love = new Map(); for (const s of mine) love.set(s.a[0]?.[0], (love.get(s.a[0]?.[0]) || 0) + 1);
  const since = y - (d0.getMonth() < 2);
  const released = [...M.values()].filter((s) => s.k === 'new' && !liked(s) && !out(s) && s.y >= since && love.has(s.a[0]?.[0])).sort((a, b) => love.get(b.a[0][0]) - love.get(a.a[0][0])).slice(0, 14);
  return { html: head + first + (songs.length > n ? `<p class="rest"><a href="#/today">${t('全部 {n} 首', { n: songs.length })}</a></p>` : '')
    + strip(t('往年的这几天，你喜欢上的'), then, (s) => { const a = day(s.at); return `${a.getFullYear()}<small>${when({ month: 'long', day: 'numeric' }).format(a)}</small>`; })
    + strip(t('有一阵没听了'), quiet) + strip(t('你喜欢的歌手，今年的新歌'), released) };
}

const ytm = (n) => btn('data-ytm', t('在 YouTube Music 里听'), I.out, 0) + (n && ME().writes_back ? btn(`data-keep="${esc(n)}"`, t('存成歌单'), I.plus, 0) : '');
// a list opened in YouTube Music, where a locked phone and a car can play it
const listed = (n) => (page.mix ? page.mix() : page.play || lists.find(Boolean) || []).slice(0, n);
async function toYTM() {
  const l = listed(50); if (!l.length) return;
  const w = window.open('', '_blank'); if (w) w.opener = null;
  try { const { url } = await api('queue-link', null, { vids: l.map((s) => s.v) }); if (w) w.location.replace(url); else location.href = url; } catch { w?.close(); toast(t('YouTube 没有回应，再试一次')); }
}

// the same songs as a private playlist of their own, for those who let Zhiyin write to YouTube
async function keepList(b) {
  const l = listed(30); if (!l.length) return; b.disabled = true;
  try { const r = await api('playlist', null, { name: b.dataset.keep, vids: l.map((s) => s.v) }); toast(t('已存成「知音 · {name}」', { name: b.dataset.keep }), [t('打开'), () => open(r.url, '_blank', 'noopener')]); } catch (x) { toast(x.message || t('YouTube 没有回应，再试一次')); }
  b.disabled = false;
}

const L = { lang: '', sort: 'at', view: 'wall', q: '', ...keep.get('lib', {}), q: '' };
function music() {
  const has = new Set(mine.map((s) => s.g)), chips = [['', '全部'], ...TONGUES.filter(([k]) => has.has(k))].map(([k, n]) => `<button class="chip ${L.lang === k ? 'on' : ''}" data-tongue="${k}">${t(n)}</button>`).join('');
  const sorts = [['at', t('按时间')], ['a', t('按歌手')], ['n', t('常听')]].map(([k, n]) => `<button class="chip ${L.sort === k ? 'on' : ''}" data-sort="${k}">${n}</button>`).join('');
  const kindsRow = phone.matches ? `<div class="shelf kindsrow">${kindTiles(400)}</div>` : '';
  return { cls: 'lib', html: `<h1>${t('我的音乐')}<span class="num" id="cnt"></span></h1>${kindsRow}
    <div class="acts" style="margin-bottom:6px">${btn('data-play', t('播放'))}${btn('data-mix', t('随机'), I.mix, 0)}<span class="sp"></span><span class="srt">${sorts}</span><span class="vw">${[['wall', t('封面')], ['list', t('列表')]].map(([k, n]) => `<button class="icb ${L.view === k ? 'on' : ''}" data-view="${k}" aria-label="${n}">${I[k]}</button>`).join('')}</span></div>
    <div class="bar" id="bar"><label class="find">${I.find}<input id="lq" placeholder="${t('在这里找')}" value="${esc(L.q)}" autocomplete="off" spellcheck="false"></label>${chips}</div>
    <div id="lib"></div><div class="years" id="years"></div>`, after: fillMusic };
}
async function fillMusic() {
  const me = (fillMusic.n = (fillMusic.n || 0) + 1), q = L.q.trim() ? await folded(L.q) : '';
  if (!$('#lib') || me !== fillMusic.n) return;
  let songs = mine.filter((s) => (!L.lang || s.g === L.lang) && (!q || has(s, q))), groups;
  if (L.sort === 'at') groups = Map.groupBy(songs, (s) => (s.at || '').slice(0, 7));
  else if (L.sort === 'a') {
    const by = [...Map.groupBy(songs, (s) => s.a[0]?.[0] || '')];
    groups = new Map([...by.filter((x) => x[1].length > 1).sort((a, b) => b[1].length - a[1].length), [t('只喜欢过一首的歌手'), by.filter((x) => x[1].length === 1).flatMap((x) => x[1])]]);
  } else groups = new Map([['', songs.filter((s) => s.n > 0).sort((a, b) => b.n - a.n)]]);
  const flat = [...groups.values()].flat(); lists = [Object.assign(flat, { from: 'pick' })]; let i = 0;
  const head = (k) => (L.sort === 'at' && k ? when({ year: 'numeric', month: 'long' }).format(day(k)) : esc(k));
  $('#lib').innerHTML = flat.length ? `<div data-list="0">${[...groups].filter((g) => g[1].length).map(([k, ss]) => `<section class="month" data-y="${esc(k.slice(0, 4))}">${k ? `<h3>${head(k)}<small>${count(ss.length)}</small></h3>` : ''}<div class="${L.view === 'wall' ? 'wall' : 'rows wide'}">${ss.map((s) => (L.view === 'wall' ? card(s, i++) : row(s, i++, { wide: 1 }))).join('')}</div></section>`).join('')}</div>`
    : `<p class="none">${L.q.trim() ? `${t('你的歌里没有这个。')}<a class="lnk" href="#/search/${encodeURIComponent(L.q)}">${t('到 YouTube Music 里找')}</a>` : t('这里还没有歌')}</p>`;
  $('#cnt').textContent = count(flat.length);
  const ys = L.sort === 'at' && flat.length > 60 ? [...new Set([...groups.keys()].map((k) => k.slice(0, 4)))].filter(Boolean) : [];
  $('#years').innerHTML = ys.map((y) => `<button data-year="${y}">${y}</button>`).join('');
  mark(); onScroll();
}

const kindTiles = (n) => DB.lanes.map((l) => {
  const own = mine.filter((s) => s.l.includes(l.k)), top = own.filter((s) => s.l[0] === l.k && s.ty === 'ATV').sort((a, b) => (b.n || 0) - (a.n || 0))[0] || own[0];
  return n > 200 ? `<a class="card" href="#/kind/${l.k}">${top ? `${cover(top, n)}</span>` : '<span class="cv"></span>'}<div class="t">${esc(l.n)}</div><div class="a">${count(own.length)}</div></a>`
    : `<a class="kind" data-go="kind/${l.k}" href="#/kind/${l.k}">${top ? `${cover(top, n, 1)}</span>` : '<span class="cv"></span>'}<span><b>${esc(l.n)}</b><small class="num">${count(own.length)}</small></span></a>`;
}).join('');

function kind(key) {
  const l = DB.lanes.find((x) => x.k === key);
  if (!l) return today();
  const own = mine.filter((s) => s.l.includes(key)), waiting = [...M.values()].filter((s) => s.k === 'new' && !liked(s) && !out(s) && s.l.includes(key) && !s.n).sort((a, b) => (b.f || 0) - (a.f || 0));
  const seen = new Set(), top = waiting.filter((s) => !seen.has(s.a[0]?.[0]) && seen.add(s.a[0]?.[0])).slice(0, 14);
  page.mix = () => kindMix(own, top);
  const more = async () => {
    if (top.length >= 12) return; const h = here, r = await api('near', { lane: key, skip: top.map((s) => s.v).join(',') }).catch(() => null);
    if (!r || here !== h) return; top.push(...r.songs.map(take).filter((s) => !liked(s) && !out(s) && !top.includes(s)).slice(0, 16 - top.length));
    $('#met').innerHTML = strip(t('你还没听过的'), top); mark();
  };
  return { after: () => { more(); }, html: `<h1>${esc(l.n)}</h1><p class="sub">${esc(l.w)}</p><div class="acts">${btn('data-mix', t('播放'))}${ytm(l.n)}</div>${noteHTML(l)}<div id="met">${strip(t('你还没听过的'), top)}</div>`
    + sec(t('你的 {n} 首', { n: own.length }), block(own, own.map((s, i) => card(s, i)).join(''), 'class="wall"')) };
}

/* ---------- finding, and asking in words ---------- */
let sq = '', sT, sN = 0;
const asks = { all: [], on: null, bad: null };
function search(q) {
  sq = q || '';
  return { html: `<label class="big">${I.find}<input id="q" value="${esc(sq)}" placeholder="${t('歌名、歌手，或者一句话')}" autocomplete="off" spellcheck="false" enterkeyhint="search"></label><div id="hits"></div>`,
    after: () => { const i = $('#q'); if (!phone.matches) { i.focus(); i.setSelectionRange(99, 99); } hits(sq); if (!asks.read && !guest()) readAsks().then(() => { if (!sq && $('#hits')) hits(''); }); } };
}
const readAsks = async () => { const r = await api('asks').catch(() => null); if (r) { asks.read = 1; asks.all = r.asks.map((a) => ({ ...a, songs: a.songs.map(take) })); } return r; };
const quad = (songs) => `<span class="cv quad">${songs.slice(0, 4).map((s) => `<img referrerpolicy="no-referrer" src="${esc(src(s, 120))}" alt="" loading="lazy">`).join('')}</span>`;
const making = () => (asks.on ? `<div class="askrow busy">${'<span class="cv ico"><span class="eq on"><span><b></b><b></b><b></b></span></span></span>'}<span><b>${t('正在排「{q}」', { q: esc(asks.on) })}</b><small>${t('大约一分钟，可以先去听别的')}</small></span></div>` : '');
const askRow = (q) => (asks.on ? making() : `<button class="askrow" data-ask="${esc(q)}"><span class="cv ico">${I.talk}</span><span><b>${t('按这句话排一张歌单')}</b><small>${asks.bad ? esc(asks.bad) : `「${esc(q)}」`}</small></span></button>`);
async function hits(q) {
  q = q.trim(); const n = ++sN, box = $('#hits'); clearTimeout(sT);
  if (!q) { // what they asked for before, and what they came back to most
    const top = mine.filter((s) => s.n > 0).sort((a, b) => b.n - a.n).slice(0, 10); lists = [];
    box.innerHTML = making() + (asks.all.length ? sec(t('你说过的'), `<div class="asked">${asks.all.slice(0, asks.every ? 999 : 6).map((a) => `<a class="askrow" href="#/asked/${a.id}">${quad(a.songs)}<span><b>${esc(a.name)}</b><small>${a.q === a.name ? count(a.songs.length) : esc(a.q)}</small></span></a>`).join('')}</div>${asks.all.length > 6 && !asks.every ? `<p class="rest"><button data-every>${t('全部 {n} 张', { n: asks.all.length })}</button></p>` : ''}`) : '')
      + (top.length ? sec(t('你放得最多的'), rows(top, { two: 1, from: 'find' })) : ''); if (!box.innerHTML) box.innerHTML = names(); return mark();
  }
  const f = await folded(q); if (n !== sN) return;
  const own = f ? mine.filter((s) => has(s, f)).sort((a, b) => (b.s.startsWith(f) - a.s.startsWith(f)) || (b.n || 0) - (a.n || 0)) : [];
  const draw = (r) => {
    lists = [];
    const ours = new Set(own.map((s) => s.v)), more = r?.songs ? r.songs.map(take).filter((s) => !ours.has(s.v)).slice(0, 14) : [];
    box.innerHTML = (own.length ? sec(t('你的'), rows(own.slice(0, 8), { two: own.length > 3, all: own, from: 'find' })) : '')
      + (q.length > 3 && own.length < 4 ? askRow(q) : '')
      + (r?.artists?.length ? sec(t('歌手'), `<div class="shelf">${r.artists.map(face).join('')}</div>`) : '') + (more.length ? sec('YouTube Music', rows(more, { wide: 1, from: 'find' })) : '')
      + (r?.failed ? `<p class="none">${t('现在连不上，只能找到你自己的歌。')}</p>` : r && !own.length && !more.length && !r.artists.length ? `<p class="none">${t('没有找到。换个写法，或者只写歌手名试试。')}</p>` : ''); mark();
  };
  draw(null);
  sT = setTimeout(async () => { const r = await api('catalog/search', { q }).catch(() => ({ failed: 1 })); if (n === sN && $('#hits')) draw(r); }, 260);
}
async function ask(q) {
  if (asks.on || !(await begin())) return;
  asks.on = q; asks.bad = null; hits(sq);
  try {
    await api('ask', null, { q });
    for (let k = 0; k < 150; k++) {
      await new Promise((r) => setTimeout(r, 2000));
      const r = await readAsks();
      if (!r || r.running) continue;
      const made = asks.all.find((a) => a.q === q); asks.on = null;
      if (!made) { asks.bad = r.error || t('没有排出来，换个说法再试'); break; }
      if (here.startsWith('search')) location.hash = `#/asked/${made.id}`; else toast(t('「{q}」排好了', { q: made.name }), [t('去听'), () => { location.hash = `#/asked/${made.id}`; }]);
      return;
    }
  } catch (e) { asks.bad = e.message || t('没有连上，稍后再试'); }
  asks.on = null; if ($('#hits')) hits(sq);
}
async function asked(id) {
  if (!asks.read) await readAsks();
  const a = asks.all.find((x) => x.id === id);
  if (!a) return search('');
  return { html: `<h1>${esc(a.name)}</h1>${a.q === a.name ? '' : `<p class="sub">${esc(a.q)}</p>`}<div class="acts">${btn('data-play', t('播放'))}${ytm(a.name)}</div>${rows(a.songs, { wide: 1, from: 'ask' })}` };
}

async function artistPage(id) {
  if (id.startsWith('~')) {
    const n = decodeURIComponent(id.slice(1)), r = await api('catalog/search', { q: n });
    if (!r.artists[0]) return search(n);
    id = r.artists[0].id;
  }
  let a; try { a = await api('catalog/artist', { id }); } catch (e) { if (e.status !== 404) throw e; return { html: `<p class="none">${t('YouTube Music 里没有这位的歌手页')}</p>` }; }
  const all = a.songs.map(take), own = mine.filter((s) => s.a.some((x) => x[1] === id || x[0] === a.name)).sort((x, y) => (y.n || 0) - (x.n || 0) || (y.at || '').localeCompare(x.at || ''));
  const ours = new Set(own.map((s) => s.v)), rest = all.filter((s) => !ours.has(s.v));
  const rel = (k, h) => { const r = a.releases.filter((x) => (x.kind === 'albums') === (k === 'albums')); return r.length ? sec(h, `<div class="shelf">${r.map((x) => `<a class="card" href="#/album/${esc(x.id)}"><span class="cv"><img referrerpolicy="no-referrer" src="${pic(x.thumb, 400)}" alt="" loading="lazy"></span><div class="t">${esc(x.title)}</div><div class="a num">${esc(x.year || '')}</div></a>`).join('')}</div>`, arrows()) : ''; };
  page.play = [...own, ...rest]; page.rest = rest;
  return { html: `<div class="hero who"><span class="cv"><img referrerpolicy="no-referrer" src="${pic(a.thumb, 600)}" alt=""></span><div><h1>${esc(a.name)}</h1><p class="sub">${own.length ? t('你喜欢 {n} 首', { n: own.length }) : t('你还没有喜欢过')}</p><div class="acts">${btn('data-play', t('播放'))}</div></div></div>`
    + (own.length ? sec(t('你喜欢的'), rows(own, { two: own.length > 3, r: Math.min(5, Math.ceil(own.length / 2)) })) : '')
    + (rest.length ? sec(own.length ? t('你还没喜欢过的') : t('大家听得最多的'), `<div id="most">${rows(rest.slice(0, 10), { wide: 1, all: rest })}</div>${rest.length > 10 ? `<p class="rest"><button data-rest>${t('全部 {n} 首', { n: rest.length })}</button></p>` : ''}`) : '')
    + rel('albums', t('专辑')) + rel('singles', t('单曲'))
    + (a.related.length ? sec(t('相近的歌手'), `<div class="shelf">${a.related.map(face).join('')}</div>`, arrows()) : '') };
}
async function albumPage(id) {
  const a = await api('catalog/album', { id }), songs = a.songs.map(take), s = songs[0], n = songs.filter(liked).length;
  if (!s) return { html: `<h1>${esc(a.title)}</h1><p class="none">${t('这张专辑在你那里都放不了')}</p>` };
  const sub = [who(s), a.year].filter(Boolean).join(LANG === 'en' ? ', ' : '，');
  return { html: `<div class="hero">${cover(s, 600)}</span><div><h1>${esc(a.title)}</h1><p class="sub">${sub}</p><p class="sub few">${n ? t('{n} 首，你喜欢 {k} 首', { n: songs.length, k: n }) : count(songs.length)}</p><div class="acts">${btn('data-play', t('播放'))}</div></div></div><div style="margin-top:26px">${rows(songs, { no: 1 })}</div>` };
}

/* ---------- getting around ---------- */
const pos = {}, page = {}; let here = '';
async function go() {
  const h = location.hash.slice(2) || '', [p, ...r] = h.split('/'), arg = r.join('/'), main = $('#main');
  if (!h && !guest() && !busy()) { // nothing to make a list from yet: the first thing is a few songs
    if (go.fresh) await refill().catch(() => {});
    if (!mine.length && !DB.today.length) { history.replaceState(null, '', '#/start'); return go(); }
  }
  pos[here] = main.scrollTop; const back = go.back; go.back = false; here = h; lists = []; delete page.play; delete page.mix; delete page.rest; menu();
  const slow = ['artist', 'album', 'asked', 'hidden'].includes(p);
  if (slow) setTimeout(() => { if (here === h && main.dataset.for !== `x${h}`) main.innerHTML = '<div class="wait"></div>'; }, 300);
  let v;
  try { v = p === 'music' ? music() : p === 'kind' ? kind(arg) : p === 'search' ? search(decodeURIComponent(arg)) : p === 'artist' ? await artistPage(arg) : p === 'album' ? await albumPage(arg) : p === 'asked' ? await asked(arg) : p === 'start' ? start() : p === 'youtube' ? youtube() : p === 'settings' && !guest() ? settings() : p === 'hidden' && !guest() ? await hiddenPage() : today(p === 'today'); }
  catch { v = { html: `<p class="none">${t('这一页没有读出来')}</p><div class="acts"><button class="btn" data-again>${t('再试一次')}</button></div>` }; }
  if (here !== h) return;
  main.dataset.for = `x${h}`; main.innerHTML = `<div class="page ${v.cls || ''}">${v.html}</div>`; await v.after?.();
  main.scrollTop = back ? pos[h] || 0 : 0;
  $$('[data-go]').forEach((a) => { const on = a.dataset.go === (p === 'kind' ? h : p === 'today' ? '' : p === 'asked' ? 'search' : ['music', 'search', ''].includes(p) ? p : '-'); a.classList.toggle('on', on); a.toggleAttribute('aria-current', on); });
  mark(); onScroll();
}
addEventListener('popstate', () => { go.back = true; }); addEventListener('hashchange', go);
function chrome() {
  const nav = [['', guest() ? t('开始') : t('今天'), guest() ? I.heart : I.day], !guest() && ['music', t('我的音乐'), I.lib], ['search', t('搜索'), I.find]].filter(Boolean);
  $('#rail').ariaLabel = $('#tabs').ariaLabel = t('知音'); $('#now').ariaLabel = t('正在播放');
  $('#rail').innerHTML = `<a class="brand" href="#/"><svg viewBox="8 26 84 52" aria-hidden="true"><path d="M14 70 C21 70 26 36 37 36 C48 36 49 70 61 70 C75 70 86 62 86 49 C86 37 77 30 67 33"/><circle cx="69" cy="52" r="7"/></svg><span>${t('知音')}</span></a>`
    + nav.map(([k, n, i]) => `<a class="go" data-go="${k}" href="#/${k}">${i}<span>${n}</span></a>`).join('')
    + `<div class="kinds">${guest() ? '' : kindTiles(120)}</div><button class="go" data-acct>${I.me}<span>${guest() ? t('登录') : t('账号')}</span></button>`;
  $('#tabs').innerHTML = nav.map(([k, n, i]) => `<a data-go="${k}" href="#/${k}">${i}<span>${n}</span></a>`).join('');
}
function onScroll() {
  const m = $('#main'); $('#bar')?.classList.toggle('stuck', m.scrollTop > 110);
  if ($('#years')?.children.length) {
    const top = m.getBoundingClientRect().top + 140; let y = '';
    for (const s of $$('.month', m)) { if (s.getBoundingClientRect().top > top) break; y = s.dataset.y; }
    $('#years').classList.toggle('on', !phone.matches || m.scrollTop > 260);
    $$('#years button').forEach((b, i) => b.classList.toggle('on', y ? b.dataset.year === y : !i));
  }
}
$('#main').addEventListener('scroll', () => { cancelAnimationFrame(onScroll.r); onScroll.r = requestAnimationFrame(onScroll); menu(); }, { passive: true });

/* a small menu beside what was pressed; on a phone it comes from the bottom */
function menu(items, at) {
  const el = $('#menu'); if (!items) { el.hidden = true; return; }
  el.innerHTML = items.filter(Boolean).map((x, i) => (x === '-' ? '<hr>' : x.href ? `<a role="menuitem" href="${esc(x.href)}" ${x.out ? 'target="_blank" rel="noopener"' : ''}>${esc(x.t)}</a>` : `<button role="menuitem" data-m="${i}" ${x.on ? 'class="on"' : ''}>${esc(x.t)}</button>`)).join('');
  el.hidden = false; menu.items = items.filter(Boolean);
  el.style.cssText = ''; place(el, at);
  $('a,button', el)?.focus({ preventScroll: true });
}
// nothing may lie on YouTube's player: a menu that would goes beside it, or under it, or over the dock on a phone
function place(el, at) {
  const a = $('.art').getBoundingClientRect(), shown = a.width > 0 && a.height > 0, full = document.body.classList.contains('full'), st = el.style;
  if (phone.matches) {
    if (!shown) return;
    if (full) { st.maxHeight = `${innerHeight - a.bottom - 20}px`; st.setProperty('--from', `${a.bottom}px`); return; }
    const top = $('#now').getBoundingClientRect().top; st.bottom = `${innerHeight - top + 8}px`; st.maxHeight = `${top - 24}px`; st.setProperty('--to', `${innerHeight - top}px`); return;
  }
  const { width: w, height: h } = el.getBoundingClientRect(), x = Math.max(8, Math.min(at.x, innerWidth - w - 8)), y = at.y + h > innerHeight - 8 ? Math.max(8, at.y - h - (at.up || 0)) : at.y;
  const clear = ([l, t]) => l >= 8 && t >= 8 && l + w <= innerWidth - 8 && t + h <= innerHeight - 8 && (!shown || l + w <= a.left || l >= a.right || t + h <= a.top || t >= a.bottom);
  const spot = [[x, y], [a.left - w - 8, y], [x, a.bottom + 8], [a.right + 8, y], [x, a.top - h - 8]].find(clear);
  if (spot || !shown) { [st.left, st.top] = (spot || [x, y]).map((n) => `${n}px`); return; }
  st.left = `${x}px`; st.top = `${a.bottom + 8}px`; st.maxHeight = `${innerHeight - a.bottom - 16}px`;
}
const songMenu = (s, at) => menu([
  { t: t('下一首放'), do: () => putNext(s) },
  { t: liked(s) ? t('不再喜欢') : t('喜欢'), do: () => like(s.v) }, '-',
  ...s.a.filter((a) => a[0]).slice(0, 2).map(([n, id]) => ({ t: n, href: `#/artist/${esc(id) || `~${encodeURIComponent(n)}`}` })),
  s.al?.[1] && { t: t('专辑：{s}', { s: s.al[0] }), href: `#/album/${esc(s.al[1])}` },
  { t: t('在 YouTube Music 里打开'), href: `https://music.youtube.com/watch?v=${s.v}`, out: 1 },
  { t: t('复制链接'), do: () => navigator.clipboard.writeText(`https://music.youtube.com/watch?v=${s.v}`).then(() => toast(t('已复制'))) }, '-',
  { t: t('不想听'), do: () => dismiss(s) },
  !guest() && !liked(s) && s.a[0]?.[0] && { t: t('不再推荐 {a}', { a: s.a[0][0] }), do: () => noArtist(s) },
], at);
const acctMenu = (at) => menu(guest() ? guestMenu() : [{ t: t('你的耳朵'), href: '/ear' }, { t: t('设置'), href: '#/settings' }, UID === 'owner' && { t: t('后台'), href: '/admin' }], at);

/* ---------- playing ---------- */
const Q = { list: [], i: 0 }; let yt, ready, want, playing = false, tab = 'ly', heard = null, fails = 0, begun = false, bySrc = 'station';
const cur = () => Q.list[Q.i], clockNow = () => yt?.getCurrentTime?.() || 0, lengthNow = () => yt?.getDuration?.() || cur()?.d || 0;
function play(list, i = 0, from = list.from || 'pick') {
  const s = list[i]; if (!s) return;
  close('stop'); Q.list = list.filter((x) => x === s || !out(x)); Q.i = Math.max(0, Q.list.indexOf(s)); fails = 0; bySrc = from; load(true);
}
function load(on = true, at = 0) {
  const s = cur(); if (!s) return;
  if (ready) yt[on ? 'loadVideoById' : 'cueVideoById'](s.v, at); else want = [s, on, at];
  if (on) setPlaying(true);
  const box = $('.art'); box.classList.toggle('v', !!s.ty && s.ty !== 'ATV' && src(s, 1).includes('ytimg')); $('.yt').classList.remove('up');
  const im = $('#pic'); delete im.dataset.x; im.classList.remove('z'); im.src = src(s, 800); light(s);
  $('#mt').innerHTML = `<div class="t">${title(s)}</div><div class="who">${who(s)}${s.al ? (LANG === 'en' ? ', ' : '，') + alb(s) : ''}</div>`;
  $('#mh').outerHTML = hrt(s).replace('class="hrt', 'id="mh" class="hrt');
  $('#why').textContent = liked(s) ? '' : s.why || ''; $('#why').hidden = liked(s) || !s.why;
  $('#fill').style.width = `${s.d ? at / s.d * 100 : 0}%`; $('#t0').textContent = mmss(at); $('#t1').textContent = s.d ? mmss(s.d) : '';
  document.title = begun || on ? `${name(s)[0]} · ${s.a[0]?.[0] || ''}` : t('知音');
  if ('mediaSession' in navigator) navigator.mediaSession.metadata = new MediaMetadata({ title: name(s)[0], artist: s.a.map((a) => a[0]).join('、'), album: s.al?.[0] || '', artwork: [{ src: src(s, 600), sizes: '600x600' }] });
  mark(); under(); words(s); if (Q.list.length - Q.i <= 4) reach(s);
}
// new songs near the one playing, fetched before the list runs out
async function reach(s) {
  if (reach.on || Q.far?.length > 5) return; reach.on = 1;
  const r = await api('near', { vid: s.v, skip: Q.list.slice(-80).map((x) => x.v).join(',') }).catch(() => null); reach.on = 0;
  if (r) Q.far = r.songs.map(take).filter((x) => !liked(x) && !out(x));
}
function step(n, from = n > 0 ? 'next' : 'prev') {
  if (n < 0 && (clockNow() > 5 || !Q.i)) { log(cur(), 'replay'); return yt?.seekTo?.(0, true); }
  if (from === 'auto') close('done'); else close(clockNow() >= Math.min(30, (lengthNow() || 60) / 2) ? 'left' : 'skip');
  if (from !== 'auto') fails = 0;
  if (Q.i + n >= Q.list.length) { // the list ran out: go on with songs of theirs that sit near the last one
    const last = cur(), used = new Set(Q.list.map((s) => s.v)), lane = last.l[0], close = mine.filter((s) => !used.has(s.v) && (!lane || s.l.includes(lane)));
    const own = mix(close.length > 20 ? close : mine.filter((s) => !used.has(s.v)), last, 26).slice(1), far = (Q.far || []).filter((s) => !used.has(s.v)); Q.far = null;
    Q.list.push(...own.flatMap((s, i) => (i % 3 === 1 && far.length ? [s, far.shift()] : [s])), ...(own.length < 20 ? far : []));
  }
  if (Q.i + n >= Q.list.length) return setPlaying(false);
  Q.i = Math.max(0, Q.i + n); bySrc = from; load(true);
}
function ended() { if (!Q.loop) return step(1, 'auto'); close('done'); bySrc = 'loop'; yt.seekTo(0, true); yt.playVideo(); }
// what comes next in a new order, each song still near the one before it
function shuffle() {
  const now = cur(), was = [...Q.list], head = was.slice(0, Q.i + 1), rest = was.slice(Q.i + 1); if (rest.length < 2) return;
  Q.list = [...head, ...mix(rest, now, 999).slice(1)]; under(); toast(t('后面的换了个顺序'), [t('撤销'), () => { if (cur() === now) { Q.list = was; under(); } }]);
}
function toggle() { if (!ready || !cur()) return; if (playing) yt.pauseVideo(); else yt.playVideo(); setPlaying(!playing); }
function setPlaying(p) { if (playing === p && $('#pp').dataset.p === String(p)) return; playing = p; document.body.classList.toggle('playing', p); if (p) document.body.classList.remove('idle'); $('#pp').innerHTML = p ? I.pause : I.play; $('#pp').dataset.p = p; $('#pp').ariaLabel = p ? t('暂停') : t('播放'); if ('mediaSession' in navigator) navigator.mediaSession.playbackState = p ? 'playing' : 'paused'; }
function putNext(s) { if (!Q.list.length) return play([s]); const now = cur(); Q.list = Q.list.filter((x) => x !== s || x === now); Q.i = Q.list.indexOf(now); if (s !== now) Q.list.splice(Q.i + 1, 0, s); toast(t('下一首放《{s}》', { s: name(s)[0] })); under(); }
/* The same, said of any song in a list: it leaves what is coming too. */
function dismiss(s) {
  if (s === cur()) return refuse();
  const now = cur(), was = [...Q.list], own = liked(s), put = (l) => { Q.list = l; Q.i = Math.max(0, l.indexOf(now)); under(); };
  hide(s, true); if (was.includes(s)) put(was.filter((x) => x !== s));
  toast(own ? t('《{s}》先不放了', { s: name(s)[0] }) : t('《{s}》不再推荐', { s: name(s)[0] }), [t('撤销'), () => { hide(s, false); if (was.includes(s) && cur() === now) put(was); }]);
}
function refuse() {
  const s = cur(), at = Q.i, was = [...Q.list], own = liked(s); if (!s) return;
  hide(s, true); step(1); const now = cur(); Q.list = Q.list.filter((x, i) => i <= at || x !== s); Q.i = Q.list.indexOf(now);
  toast(own ? t('《{s}》先不放了', { s: name(s)[0] }) : t('《{s}》不再推荐', { s: name(s)[0] }), [t('撤销'), () => { hide(s, false); play(was, at); }]);
}
function light(s) { const a = $$('#light img'), n = a.find((x) => !x.classList.contains('on')) || a[0]; n.onload = () => a.forEach((x) => x.classList.toggle('on', x === n)); n.src = src(s, 250); }
function mark() { const v = begun ? cur()?.v : null; $$('[data-v]').forEach((e) => e.classList.toggle('cur', e.dataset.v === v && !(e.closest('#under') && +e.dataset.i !== Q.i))); }

/* what YouTube says about a song it won't play: leave out the others that will fail for the same reason, and stop
   when it refuses everything on this network */
async function broke(code) {
  const s = cur(); heard = null; fails++;
  const told = !guest() && [100, 101, 150].includes(code) ? api('play', null, { vid: s.v, ev: 'error', title: s.t, artist: s.a[0]?.[0], code }).then((r) => {
    const gone = new Set(r.drop || []); if (!gone.size) return;
    const now = cur(); Q.list = Q.list.filter((x, i) => i <= Q.i || !gone.has(x.v)); Q.i = Q.list.indexOf(now);
  }).catch(() => {}) : null;
  if (fails > 4) { setPlaying(false); return toast(t('YouTube 现在不给你的网络放歌，换个网络再试'), [t('再试一次'), () => { fails = 0; step(1, 'auto'); }]); }
  if (playing) toast(t('《{s}》在你那里放不了，换下一首', { s: name(s)[0] }));
  await Promise.race([told, new Promise((r) => setTimeout(r, told ? 2500 : 900))]);
  if (cur() !== s) return;
  if (Q.i + 1 < Q.list.length) { Q.i++; bySrc = 'auto'; load(playing); } else setPlaying(false);
}

/* the log the picks learn from: a start, and how it ended */
function log(s, ev, more = {}) {
  if (!s) return;
  if (guest()) { if (ev === 'start' && !log.told) { log.told = 1; api('event', null, { name: 'sample_play' }).catch(() => {}); } return; }
  const body = { vid: s.v, lane: s.l[0] || null, ev, pos: Math.round(clockNow()), title: s.t, artist: s.a[0]?.[0] || '', dur: Math.round(lengthNow()) || null, vis: document.visibilityState, ...more };
  fetch('/api/play', { method: 'POST', keepalive: true, headers: { 'content-type': 'application/json', 'x-zhiyin-uid': UID }, body: JSON.stringify(body) }).catch(() => {});
}
function open() { const s = cur(); if (heard === s) return; close('stop'); heard = s; log(s, 'start', { pos: 0, src: bySrc, fit: s.f ?? null, ...(liked(s) && { kind: 'fav' }) }); bySrc = 'resume'; }
function close(ev) { if (!heard) return; const s = heard; heard = null; log(s, ev, ev === 'done' ? { pos: Math.round(lengthNow()) } : {}); }
addEventListener('pagehide', () => { close('stop'); save(); });

// the list and the place in it are still there after the page is opened again
function save() { if (begun && cur()) keep.set('q', { at: Date.now(), i: Math.min(Q.i, 20), t: Math.round(clockNow()), list: Q.list.slice(Math.max(0, Q.i - 20), Q.i + 40).map(({ z, zn, _n, ...s }) => s) }); }

/* ---------- likes and "not this" ---------- */
function word(s, action) { return { vid: s.v, action, title: s.t, artist: s.a[0]?.[0] || '', artist_id: s.a[0]?.[1] || null, lane: s.l[0] || null }; }
async function tell(path, body, undo) { if (guest()) return; try { await api(path, null, body); } catch (e) { if (e.message !== 'login') { undo(); toast(t('没有连上，稍后再试')); } } }
function setLike(s, on) {
  likes.set(s.v, on); mine = mine.filter((x) => x !== s);
  if (on) { s.at ||= DB.date; mine.push(s); mine.sort((a, b) => (b.at || '').localeCompare(a.at || '')); byKey.set(keyOf(s), s); }
  $$(`[data-like="${s.v}"]`).forEach((b) => { b.classList.toggle('on', on); b.ariaLabel = on ? t('不再喜欢') : t('喜欢'); });
  if (s === cur()) { $('#why').hidden = on || !s.why; $('#why').textContent = s.why || ''; }
}
async function like(v) {
  const s = M.get(v) || Q.list.find((x) => x.v === v);
  if (guest()) { // the first heart makes an account, and from here on the page is theirs
    if (!(await begin())) return;
    await api('feedback', null, word(s, 'like')).catch(() => toast(t('没有连上，稍后再试'))); await renew(true); setLike(M.get(v) || s, true);
    if (here.startsWith('start')) grow(s); else toast(t('记下了。今天的歌单会从你喜欢的歌里排'), [t('再挑几首'), () => { location.hash = '#/start'; }]);
    return;
  }
  const on = !liked(s); setLike(s, on); if (ME().status !== 'ready') go.fresh = 1; if ($('#pick')) grow(on && s);
  tell(s.k === 'mine' ? 'unlike' : 'feedback', s.k === 'mine' ? { vid: v, back: on } : word(s, on ? 'like' : 'undo'), () => setLike(s, !on));
}
function hide(s, on) {
  hidden[on ? 'add' : 'delete'](s.v);
  tell(liked(s) ? 'mine/hush' : 'feedback', liked(s) ? { vid: s.v, days: on ? 90 : 0 } : word(s, on ? 'dislike' : 'undo'), () => hidden[on ? 'delete' : 'add'](s.v));
}
function toast(msg, act) { const e = $('#toast'); e.textContent = msg; if (act) { const b = document.createElement('button'); b.textContent = act[0]; b.onclick = () => { act[1](); e.classList.remove('on'); }; e.append(b); } e.classList.add('on'); clearTimeout(toast.t); toast.t = setTimeout(() => e.classList.remove('on'), act ? 7000 : 2800); }

/* ---------- words, and what comes next ---------- */
let LY = null, lineAt = -1, handsOff = 0;
async function words(s) {
  LY = null; lineAt = -1; if (tab === 'ly') under();
  const r = await api('lyrics', { vid: s.v, t: s.t, a: s.a.map((a) => a[0]).join('|'), al: s.al?.[0] || '', d: s.d || 0 }).catch(() => ({}));
  if (cur() !== s) return; LY = r.found ? { ...r, synced: r.lines.some((l) => l.t > 0) } : { lines: [] }; if (tab === 'ly') under();
}
function under() {
  const el = $('#under'); $$('.seg [data-tab]').forEach((b) => { b.classList.toggle('on', b.dataset.tab === tab); b.ariaPressed = b.dataset.tab === tab; });
  el.classList.toggle('plain', tab === 'ly' && !!LY && !LY.synced);
  if (tab === 'q') { lists[99] = Q.list; el.innerHTML = `<div data-list="99">${Q.list.slice(Q.i, Q.i + 40).map((s, k) => row(s, Q.i + k)).join('')}</div>`; el.scrollTop = 0; return mark(); }
  el.innerHTML = !LY ? '' : !LY.lines.length ? `<p class="quiet">${t('这首没有找到歌词')}</p>` : LY.lines.map((l, i) => `<div class="ly" data-ly="${i}">${esc(l.x) || '♪'}${l.tr ? `<small>${esc(l.tr)}</small>` : ''}</div>`).join('');
  el.scrollTop = 0; lineAt = -1; tick();
}
for (const ev of ['wheel', 'touchmove']) $('#now').addEventListener(ev, () => { handsOff = Date.now() + 3500; }, { passive: true });
function tick() {
  if (!ready || !cur()) return; const x = clockNow(), d = lengthNow();
  if (d && !tick.drag && begun) { $('#fill').style.width = `${Math.min(100, x / d * 100)}%`; $('#t0').textContent = mmss(x); $('#t1').textContent = mmss(d); }
  if (tab !== 'ly' || !LY?.synced) return;
  let i = -1; for (let k = 0; k < LY.lines.length && LY.lines[k].t <= x + .25; k++) i = k;
  if (i === lineAt) return; lineAt = i; const el = $('#under'), all = $$('.ly', el); all.forEach((e, k) => e.classList.toggle('on', k === i));
  if (all[i] && Date.now() > handsOff) el.scrollTo({ top: all[i].offsetTop - el.offsetTop - el.clientHeight * (document.body.classList.contains('full') && !phone.matches ? .42 : .3), behavior: calm.matches ? 'auto' : 'smooth' });
}
setInterval(tick, 200); setInterval(() => { if (playing) save(); }, 8000);

function player() {
  $('#now').innerHTML = `<div class="deck"><div class="art"><img referrerpolicy="no-referrer" id="pic" alt=""><div class="yt"><div id="yt"></div></div></div>
    <div class="meta"><div id="mt" style="min-width:0"></div><button id="mh"></button></div><p class="why" id="why" hidden></p>
    <div class="seek" id="seek" role="slider" tabindex="0" aria-label="${t('进度')}"><div><i id="fill"></i></div></div><div class="tm"><span id="t0"></span><span id="t1"></span></div>
    <div class="ctl"><button class="side l" id="no" aria-label="${t('不想听这首')}">${I.no}</button><button class="prev" data-step="-1" aria-label="${t('上一首')}">${I.prev}</button><button class="p" id="pp" aria-label="${t('播放')}">${I.play}</button><button data-step="1" aria-label="${t('下一首')}">${I.next}</button><button class="side" id="fs" aria-label="${t('放大')}">${phone.matches ? I.down : I.full}</button></div></div>
    <div class="seg"><button data-tab="ly" class="on">${t('歌词')}</button><button data-tab="q">${t('接下来')}</button><span class="sp"></span><button class="icb" id="mixq" aria-label="${t('后面的换个顺序')}">${I.mix}</button><button class="icb" id="loop" aria-pressed="false" aria-label="${t('单曲循环')}">${I.loop}</button></div><div class="under" id="under"></div>`;
  window.onYouTubeIframeAPIReady = () => { yt = new YT.Player('yt', { width: '100%', height: '100%', playerVars: { controls: 0, disablekb: 1, fs: 0, iv_load_policy: 3, playsinline: 1, rel: 0, origin: location.origin },
    events: { onReady() { ready = true; if (noYT) { noYT = false; document.body.classList.remove('noyt'); if (guest() && !here) go(); } if (want) { const [s, on, at] = want; want = null; if (cur()?.v === s.v) yt[on ? 'loadVideoById' : 'cueVideoById'](s.v, at); } },
      onStateChange(e) { const S = YT.PlayerState; if (e.data === S.PLAYING) { fails = 0; begun = true; setPlaying(true); $('.yt').classList.add('up'); open(); mark(); document.title = `${name(cur())[0]} · ${cur().a[0]?.[0] || ''}`; } else if (e.data === S.PAUSED) setTimeout(() => { if (yt.getPlayerState() === S.PAUSED) { setPlaying(false); save(); } }, 300); else if (e.data === S.ENDED) ended(); },
      onError: (e) => broke(e.data) } }); };
  const j = document.createElement('script'); j.src = 'https://www.youtube.com/iframe_api'; const down = () => { if (ready || noYT) return; noYT = true; api('event', null, { name: 'yt_down' }).catch(() => {}); document.body.classList.toggle('noyt', guest()); if (guest()) { if (!here) go(); } else toast(t('连不上 YouTube，歌放不出来')); };
  j.onerror = down; setTimeout(down, 9000); document.head.append(j);
  const sk = $('#seek'), to = (e) => { const r = sk.getBoundingClientRect(); return Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)); };
  sk.addEventListener('pointerdown', (e) => { sk.setPointerCapture(e.pointerId); tick.drag = true; const mv = (x) => { $('#fill').style.width = `${to(x) * 100}%`; $('#t0').textContent = mmss(to(x) * lengthNow()); }; mv(e); sk.onpointermove = mv; sk.onpointerup = sk.onpointercancel = (x) => { sk.onpointermove = null; tick.drag = false; if (x.type === 'pointerup') yt?.seekTo?.(to(x) * lengthNow(), true); }; });
  sk.addEventListener('keydown', (e) => { const n = { ArrowRight: 5, ArrowLeft: -5 }[e.key]; if (n) { e.stopPropagation(); yt?.seekTo?.(Math.max(0, clockNow() + n), true); } });
  if ('mediaSession' in navigator) for (const [k, f] of [['play', toggle], ['pause', toggle], ['nexttrack', () => step(1)], ['previoustrack', () => step(-1)], ['seekto', (d) => yt?.seekTo?.(d.seekTime, true)]]) try { navigator.mediaSession.setActionHandler(k, f); } catch { /* not in this browser */ }
}
function full(on = !document.body.classList.contains('full')) {
  const f = () => { document.body.classList.toggle('full', on); $('#fs').innerHTML = phone.matches ? I.down : on ? I.small : I.full; $('#fs').ariaLabel = on ? t('缩小') : t('放大'); if (on && !phone.matches) tab = 'ly'; under(); lineAt = -1; tick(); };
  document.startViewTransition && !calm.matches ? document.startViewTransition(f) : f();
}

/* ---------- hands ---------- */
const near0 = (b) => { const r = b.getBoundingClientRect(); return { x: r.left, y: r.bottom + 4, up: r.height + 8 }; };
document.addEventListener('click', (e) => {
  const c = (s) => e.target.closest(s); let b;
  if (!c('#menu') && !$('#menu').hidden) { menu(); if (phone.matches) return; }
  if ((b = c('[data-m]'))) { const x = menu.items[b.dataset.m]; menu(); return x.do(); }
  if (c('#menu a')) return menu();
  if ((b = c('[data-acct]'))) return acctMenu(near0(b));
  if ((b = c('[data-more]'))) return songMenu(M.get(b.dataset.more), near0(b));
  if ((b = c('[data-like]'))) { e.preventDefault(); return like(b.dataset.like); }
  if ((b = c('[data-note]'))) { $('#note').innerHTML = noteForm(DB.lanes.find((x) => x.k === b.dataset.note)); return $('#note textarea').focus(); }
  if (c('[data-how]')) { how = !how; return redraw(); }
  if ((b = c('[data-name]'))) { if (!$('#pick')) { location.hash = `#/search/${encodeURIComponent(b.dataset.name)}`; return; } pq = $('#pick').value = b.dataset.name; return picks(pq); }
  if ((b = c('[data-set]'))) return setting[b.dataset.set](b).catch((x) => { if (x.message !== 'login') toast(x.message || t('没有连上，稍后再试')); });
  if ((b = c('button[data-lang]'))) return setLang(b.dataset.lang); if ((b = c('[data-back]'))) return putBack(b);
  if (c('[data-retry]')) return api('setup', null, {}).then(() => renew(true)).catch((x) => toast(x.message || t('没有连上，稍后再试')));
  if (c('[data-renew]')) return renew(true); if (c('[data-ytm]')) return toYTM(); if ((b = c('[data-keep]'))) return keepList(b); if (c('[data-every]')) { asks.every = 1; return hits(''); }
  if (c('[data-rest]')) { c('.rest').remove(); $('#most').innerHTML = rows(page.rest, { wide: 1 }); return mark(); }
  if (c('#mixq')) return shuffle(); if ((b = c('#loop'))) { Q.loop = !Q.loop; b.classList.toggle('on', Q.loop); b.ariaPressed = Q.loop; return; }
  if (c('a')) { if (c('#now') && document.body.classList.contains('full')) full(false); return; }
  if ((b = c('[data-ask]'))) return ask(b.dataset.ask);
  if (c('[data-again]')) return go();
  if ((b = c('[data-ar]'))) { const s = b.closest('.sec').querySelector('.shelf'); return s.scrollBy({ left: b.dataset.ar * s.clientWidth * .8, behavior: 'smooth' }); }
  if ((b = c('[data-step]'))) return step(+b.dataset.step);
  if (c('#pp')) return toggle(); if (c('#fs')) return full(); if (c('#no')) return refuse();
  if ((b = c('[data-tab]'))) { tab = b.dataset.tab; return under(); }
  if ((b = c('[data-ly]')) && LY?.synced) { handsOff = 0; return yt.seekTo(LY.lines[b.dataset.ly].t, true); }
  const set = (k, a) => { L[k] = b.dataset[a]; keep.set('lib', { sort: L.sort, view: L.view }); $$(`[data-${a}]`).forEach((x) => x.classList.toggle('on', x === b)); return fillMusic(); };
  if ((b = c('[data-tongue]'))) { $('#main').scrollTop = Math.min($('#main').scrollTop, 120); return set('lang', 'tongue'); }
  if ((b = c('[data-sort]'))) return set('sort', 'sort'); if ((b = c('[data-view]'))) return set('view', 'view');
  if ((b = c('[data-year]'))) return $('#main').scrollTo({ top: $(`.month[data-y="${b.dataset.year}"]`).offsetTop - 70 });
  if (c('[data-play]')) { const l = page.play || lists.find(Boolean); return l && play(l, 0, 'station'); }
  if (c('[data-mix]')) { const l = page.mix ? page.mix() : mix(lists.find(Boolean) || []); return play(l, 0, 'station'); }
  if ((b = c('[data-v]'))) { const l = lists[b.closest('[data-list]').dataset.list]; if (begun && b.dataset.v === cur()?.v && !b.closest('#under')) return toggle(); return play(l, +b.dataset.i); }
  if (phone.matches && !document.body.classList.contains('full') && c('#now')) full(true);
});
document.addEventListener('contextmenu', (e) => { const b = e.target.closest('[data-v]'); if (!b || e.target.closest('a')) return; e.preventDefault(); songMenu(M.get(b.dataset.v), { x: e.clientX, y: e.clientY }); });
let held; // a long press on iPhone, which sends no contextmenu
document.addEventListener('touchstart', (e) => { const b = e.target.closest('[data-v]'); clearTimeout(held); if (b) held = setTimeout(() => { songMenu(M.get(b.dataset.v), {}); document.addEventListener('click', (x) => { x.stopPropagation(); x.preventDefault(); }, { capture: true, once: true }); }, 480); }, { passive: true });
for (const ev of ['touchmove', 'touchend', 'touchcancel']) document.addEventListener(ev, () => clearTimeout(held), { passive: true });
document.addEventListener('input', (e) => {
  if (e.target.id === 'lq') { L.q = e.target.value; clearTimeout(fillMusic.t); fillMusic.t = setTimeout(fillMusic, 90); }
  if (e.target.id === 'pick') { pq = e.target.value; picks(pq); }
  if (e.target.name === 'link') bringing = e.target.value;
  if (e.target.id === 'q') { sq = e.target.value; asks.bad = null; history.replaceState(null, '', `#/search/${encodeURIComponent(sq)}`); here = location.hash.slice(2); hits(sq); }
});
document.addEventListener('submit', (e) => { if (e.target.id === 'bring') { e.preventDefault(); bring(e.target); } if (e.target.id === 'nf') { e.preventDefault(); saveNote(e.target); } if (e.target.id === 'invite') { e.preventDefault(); inviteOne(e.target); } });
document.addEventListener('keydown', (e) => {
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  if (!$('#menu').hidden) { const all = $$('#menu a, #menu button'), i = all.indexOf(document.activeElement), n = { ArrowDown: 1, ArrowUp: -1 }[e.key]; if (n) { e.preventDefault(); return all[(i + n + all.length) % all.length].focus(); } if (e.key === 'Escape') return menu(); return; }
  if (e.target.matches('textarea')) return; if (e.target.matches('input')) { if (e.key === 'Escape') e.target.blur(); if (e.key === 'Enter' && e.target.id === 'q') { const r = $('#hits .row, #hits [data-ask]'); if (r) { r.click(); e.target.blur(); } } return; }
  const on = e.target.closest?.('[data-v]');
  if (e.key === 'Enter' && on === e.target && on) { e.preventDefault(); return on.click(); }
  if (e.key === ' ' && !e.target.matches('button')) { e.preventDefault(); toggle(); } else if (e.key === '/') { e.preventDefault(); location.hash = '#/search'; }
  else if (e.key === 'f') full(); else if (e.key === 'Escape') full(false); else if (e.key === 'l' && cur()) like(cur().v); else if (e.key === 'ArrowRight') step(1); else if (e.key === 'ArrowLeft') step(-1);
});

/* ---------- a page left open moves to the new day by itself ---------- */
async function refill() {
  await stock(); const kept = (l) => l && Object.assign(l.map((s) => M.get(s.v) || (M.set(s.v, s), s)), { from: l.from, mix: l.mix });
  lists = lists.map(kept); Q.list = kept(Q.list); if (heard) heard = kept([heard])[0]; go.fresh = 0;
}
async function renew(all) {
  const was = DB.date, ids = DB.today.map((x) => x[0]).join(), y = $('#main').scrollTop; try { await refill(); } catch { return; }
  chrome(); if (busy()) watch(); const same = DB.today.map((x) => x[0]).join() === ids;
  if (DB.date !== was || (!here && !(all && same && mine.length > 60))) { await go(); $('#main').scrollTop = y; } else if (all && here === 'music') fillMusic(); else if (!here && $('.state')) $('.state').outerHTML = stateLine(); else $$('[data-go]').forEach((a) => a.classList.toggle('on', a.dataset.go === here));
  if (!begun && (DB.date !== was || !Q.list.length || all)) { Q.list = songsToday(); Q.i = 0; load(false); }
}
document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible' && DB && Date.now() - stock.at > 18e5) renew(); });

(async () => {
  document.title = t('知音');
  const old = UID && last(); fromGoogle();
  if (!old) try { await stock(); } catch (e) { if (['login', 'account'].includes(e.message)) return; $('#main').innerHTML = `<div class="page"><p class="none">${t('没有连上知音')}</p><div class="acts"><button class="btn" onclick="location.reload()">${t('再试一次')}</button></div></div>`; return; }
  chrome(); player(); document.body.classList.toggle('idle', guest()); await go();
  const q = keep.get('q');
  if (q && Date.now() - q.at < 12 * 36e5 && q.list[q.i]) { Q.list = q.list.map((s) => M.get(s.v) || (M.set(s.v, s), s)); Q.i = q.i; load(false, q.t); } else { Q.list = songsToday(); Q.i = 0; if (Q.list.length) load(false); }
  if (old) renew(); else if (busy()) watch();
})();

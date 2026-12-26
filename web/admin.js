'use strict';
const $ = (s, r = document) => r.querySelector(s), $$ = (s, r = document) => [...r.querySelectorAll(s)];
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const num = (n) => Math.round(n).toLocaleString('en-US'), usd = (n) => `$${n >= 100 ? num(n) : n.toFixed(2)}`;
const pct = (a, b) => (b && !a ? '0%' : b ? `${a / b >= .1 ? Math.round(100 * a / b) : (100 * a / b).toFixed(1)}%` : '');
const size = (b) => (b > 1e9 ? `${(b / 1e9).toFixed(1)} GB` : `${Math.round(b / 1e6)} MB`);
const DAY = 864e5, at = (d) => new Date(`${d}T00:00:00`), iso = (t) => { const x = new Date(t); return `${x.getFullYear()}-${String(x.getMonth() + 1).padStart(2, '0')}-${String(x.getDate()).padStart(2, '0')}`; };
const addDay = (d, n) => { const x = at(d); x.setDate(x.getDate() + n); return iso(x); }, apart = (a, b) => Math.round((at(b) - at(a)) / DAY);
const md = (d) => (d ? `${+d.slice(5, 7)} 月 ${+d.slice(8)} 日` : ''), wd = (d) => '日一二三四五六'[at(d).getDay()];
const ago = (ts) => { const s = Date.now() / 1000 - ts; return !ts ? '从来没有' : s < 90 ? '刚刚' : s < 5400 ? `${Math.round(s / 60)} 分钟前` : s < 129600 ? `${Math.round(s / 3600)} 小时前` : `${Math.round(s / 86400)} 天前`; };
const sum = (a, f = (x) => x) => a.reduce((n, x) => n + f(x), 0);
const keep = { get: (k, d) => { try { return JSON.parse(localStorage.getItem(`zya:${k}`)) ?? d; } catch { return d; } }, set: (k, v) => localStorage.setItem(`zya:${k}`, JSON.stringify(v)) };

// each page keeps its own stretch of time: a month for what changes daily, everything for the few who listen
const spans = { '': 30, people: 0, picks: 0, costs: 30, ...keep.get('spans', {}) };
let D = null, range = 30, src = null, step = 'visit', folkBy = 'day', who = keep.get('who', 'me'), rateBy = 'like', only = null, answer = null;

const SRC = { direct: '直接打开', zhihu: '知乎', github: 'GitHub', qr: '唱片上的二维码', vs: '好友对比', card: '分享出去的唱片', other: '其他', '': '没记下来源', reddit: 'Reddit', 'google.com': 'Google 搜索', 'zhuanlan.zhihu.com': '知乎专栏', 'zhihu.com': '知乎', 'link.zhihu.com': '知乎' };
const srcName = (r) => D.refs[r] || SRC[r] || (/^zh-/.test(r) ? `知乎 ${r.slice(3)}` : r);
const STEPS = [
  { k: 'visit', t: '打开', ev: ['visit'], why: { yt_down: '连不上 YouTube' } },
  { k: 'try', t: '动手试', ev: ['card_made', 'sample_play', 'join_start'], parts: { card_made: '画出唱片', sample_play: '试听示例', join_start: '点了用 Google 加入' },
    why: { card_private: '歌单没公开', card_few: '歌单太短', card_song: '贴的是一首歌', card_link: '贴的不是歌单', card_upstream: '歌单读不出来' } },
  { k: 'join', t: '注册', ev: ['join_ok'], why: { join_full: '那时名额满了', join_noscope: '没允许读 YouTube', join_cancel: '在 Google 页面取消', inapp: '在微信等应用里打开' } },
  { k: 'ready', t: '拿到电台', ev: ['ready'], why: { thin: '喜欢太少', setup_error: '准备时出错', no_channel: '没有 YouTube 频道' } },
  { k: 'back', t: '隔天还来听', ev: null, why: {} },
];
const PAGES = [['', '概览'], ['people', '听众'], ['picks', '推荐'], ['costs', '花费'], ['run', '运行'], ['ask', '自己查']];

const api = async (path, body) => {
  const r = await fetch(path, body ? { method: 'POST', headers: { 'content-type': 'application/json', 'x-zhiyin-uid': 'owner' }, body: JSON.stringify(body) } : {});
  if (r.status === 401 || r.status === 404) { location.href = '/login'; throw new Error('login'); }
  const d = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(typeof d.detail === 'string' && d.detail !== 'server' ? d.detail : '服务器没有回应');
  return d;
};
let toastT;
const toast = (msg, act) => {
  const el = $('#toast'); clearTimeout(toastT);
  el.innerHTML = `<span>${esc(msg)}</span>${act ? `<button>${esc(act[0])}</button>` : ''}`; el.hidden = false;
  if (act) $('button', el).onclick = () => { el.hidden = true; act[1](); };
  toastT = setTimeout(() => { el.hidden = true; }, act ? 7000 : 3500);
};

/* ---------- time ---------- */
const first = () => D.events[0]?.[0] || D.today;
const span = () => (range ? [addDay(D.today, 1 - range), D.today] : [first(), D.today]);
const within = (d, [a, b] = span()) => d >= a && d <= b;
const before = () => { const [a] = span(); return range && addDay(a, -range) >= first() ? [addDay(a, -range), addDay(a, -1)] : null; };
const days = ([a, b] = span()) => { const out = []; for (let d = a; d <= b; d = addDay(d, 1)) out.push(d); return out; };
const ranges = () => `<div class="seg" role="group" aria-label="时间">${[[7, '7 天'], [30, '30 天'], [90, '90 天'], [0, '全部']].map(([v, t]) => `<button data-range="${v}" aria-pressed="${range === v}">${t}</button>`).join('')}</div>`;
const seg = (name, now, opts) => `<div class="seg" role="group">${opts.map(([v, t]) => `<button data-set="${name}:${v}" aria-pressed="${now === v}">${t}</button>`).join('')}</div>`;

/* ---------- counting ---------- */
const listenDays = (p) => Object.keys(p.days).filter((d) => p.days[d][0] > 0).sort();
const others = () => D.people.filter((p) => p.no);
// [day, source, n] of a step; coming back is a listener's second day of listening
const rowsOf = (k) => {
  if (k === 'back') return others().map((p) => [listenDays(p)[1], p.ref, 1]).filter((r) => r[0]);
  const ev = STEPS.find((s) => s.k === k)?.ev || [k];
  return D.events.filter((e) => ev.includes(e[1])).map((e) => [e[0], e[2], e[3]]);
};
const count = (k, sp = span(), s = src) => sum(rowsOf(k).filter((r) => within(r[0], sp) && (s === null || r[1] === s)), (r) => r[2]);

/* ---------- marks ---------- */
const nice = (m) => { if (m <= 4) return Math.max(1, Math.ceil(m)); const p = 10 ** Math.floor(Math.log10(m)); return [1, 2, 2.5, 5, 10].map((x) => x * p).find((x) => x >= m); };
const bar = (x, y, w, h, r = 3) => { r = Math.min(r, h, w / 2); return `M${x} ${y + h}V${y + r}Q${x} ${y} ${x + r} ${y}H${x + w - r}Q${x + w} ${y} ${x + w} ${y + r}V${y + h}Z`; };
// columns over time: rows [{d, parts: [[colour, n]], tip}]; marks [{d, t}]
function columns(el, rows, { h = Math.max(200, Math.min(380, innerHeight - 550)), marks = [], fmt = num, label = (d) => `${+d.slice(5, 7)}/${+d.slice(8)}` } = {}) {
  const w = el.clientWidth, L = 40, B = 22, T = marks.length ? 26 : 10, H = h - B - T, max = nice(Math.max(...rows.map((r) => sum(r.parts, (p) => p[1])), 0) || 1);
  const slot = (w - L) / rows.length, bw = Math.max(1.5, Math.min(24, slot - Math.max(1.5, slot * .28))), x = (i) => L + slot * i + (slot - bw) / 2, y = (v) => T + H - H * v / max;
  let s = `<svg width="${w}" height="${h}" role="img">`;
  for (const v of [0, max / 2, max]) if (fmt !== num || Number.isInteger(v)) s += `<line x1="${L}" x2="${w}" y1="${y(v)}" y2="${y(v)}" stroke="rgba(255,255,255,${v ? .07 : .2})"/><text x="${L - 8}" y="${y(v) + 4}" text-anchor="end">${fmt(v)}</text>`;
  rows.forEach((r, i) => {
    let base = 0; const parts = r.parts.filter((p) => p[1] > 0);
    parts.forEach(([c, n], j) => { const y1 = y(base + n), y0 = y(base); base += n; const gap = j ? 1.5 : 0; const hh = Math.max(1, y0 - y1 - gap); s += j === parts.length - 1 ? `<path d="${bar(x(i), y1, bw, hh)}" fill="${c}"/>` : `<rect x="${x(i)}" y="${y1}" width="${bw}" height="${hh}" fill="${c}"/>`; });
  });
  const every = Math.ceil(rows.length / Math.max(2, Math.floor((w - L) / 74)));
  rows.forEach((r, i) => { if ((rows.length - 1 - i) % every === 0) s += `<text x="${Math.min(x(i) + bw / 2, w - 14)}" y="${h - 5}" text-anchor="middle">${label(r.d)}</text>`; });
  let lastX = -1e9;
  for (const m of marks) { const i = rows.findIndex((r) => r.d === m.d); if (i < 0) continue; const mx = x(i) + bw / 2, tw = m.t.length * 11.5 + 14, end = mx + tw > w; if (mx - lastX < (end ? tw : 8)) continue; lastX = end ? mx : mx + tw; s += `<line x1="${mx}" x2="${mx}" y1="8" y2="${T + H}" stroke="rgba(255,255,255,.28)"/><text x="${mx + (end ? -6 : 6)}" y="16" text-anchor="${end ? 'end' : 'start'}">${esc(m.t)}</text>`; }
  rows.forEach((r, i) => { s += `<rect x="${L + slot * i}" y="0" width="${slot}" height="${T + H}" fill="transparent" data-tip="${esc(r.tip)}"/>`; });
  el.innerHTML = `${s}</svg>`;
}
const later = [];   // charts are drawn once their box has a width
const draw = (fn) => { const id = `v${later.length}`; later.push([id, fn]); return `<div id="${id}"></div>`; };

/* ---------- overview ---------- */
const TODO = {
  waiting: (t) => [t.n, '人以前登记了等位，现在不用等了', t.from === t.to ? `${md(t.from)}登记的，还不知道已经能进了` : `${md(t.from)}到 ${md(t.to)}登记的，还不知道已经能进了`, [['letters', '写信告诉他们', 1], ['told', '已经告诉了']]],
  stuck: (t) => [t.nos.length, '个账号的第一次准备没有完成，人回来时会自动接着做', `${t.nos.map((n) => `${n} 号`).join('、')}，最早的在 ${md(t.from)}注册`, [['retry', '全部再试一次', 1], ['see:people', '看看是谁']]],
  mute: (t) => [t.n, '首歌这周放不出来，比放出来的还多', `${t.nos.map((n) => (n ? `${n} 号` : '你自己')).join('、')}遇到的，是当地没有版权，或者 YouTube 拒绝了他们的网络`, [['see:people', '看看']]],
  daily: (t) => ['', '今天的歌单还没写进 YouTube Music', t.last ? `上一次成功是 ${md(t.last)}` : '还没有成功过', [['see:run', '看看']]],
  pool: (t) => [pct(t.spent, t.of), '的本月 Claude 预算已经用掉', `${usd(t.spent)}，上限 ${usd(t.of)}。用到九成之后，等着的回答换成便宜的模型，新电台和口味分析往后排`, [['see:costs', '看看花在哪']]],
  worker: (t) => [t.wanted, '首歌在等你的 Mac 去听', t.seen ? `Mac 上的助手 ${md(t.seen)}之后就没有来过` : 'Mac 上的助手还没有来过', [['see:run', '看看']]],
  disk: (t) => [size(t.free), '，服务器的硬盘只剩这么多', '', [['see:run', '看看']]],
};
function overview() {
  const pv = before(), vals = STEPS.map((s) => count(s.k)), blind = src !== null;
  const todo = D.todos.map((t) => { const [n, a, b, acts] = TODO[t.kind](t); return `<li><span class="big">${n}</span><div class="w"><b>${esc(a)}</b><span>${esc(b)}</span></div><div class="acts">${acts.map(([k, l, m]) => `<button class="${m ? 'btn' : 'tb'}" data-act="${k}" data-key="${esc(t.key)}">${l}</button>`).join('')}<button class="tb" data-act="later" data-key="${esc(t.key)}">先放着</button></div></li>`; }).join('');
  const lost = (s) => {
    const l = Object.entries(s.why).map(([k, t]) => [t, count(k)]);
    if (s.k === 'back') for (const [k, name] of [[3, '首歌当地放不了'], [4, '首歌被 YouTube 拒绝']]) l.push([name, sum(others(), (p) => sum(Object.entries(p.days).filter(([d]) => within(d)), ([, v]) => v[k] || 0))]);
    return l.filter((x) => x[1]).sort((a, b) => b[1] - a[1]).slice(0, 3).map(([t, n]) => `<li><b>${num(n)}</b><span>${t}</span></li>`).join('');
  };
  const steps = STEPS.map((s, i) => `<div class="step"${s.k === step ? ' data-on' : ''}><button data-step="${s.k}" aria-pressed="${s.k === step}"><div class="l">${s.t}</div><div class="v">${blind && s.k === 'back' ? '–' : num(vals[i])}</div><div class="hb"><i style="width:${100 * vals[i] / Math.max(...vals, 1)}%"></i></div><div class="k">${blind && s.k === 'back' ? '分不出来源' : pv ? `上期 ${num(count(s.k, pv))}` : i ? `${pct(vals[i], vals[0])}` : '&nbsp;'}</div></button><ul>${blind && s.k === 'back' ? '' : lost(s)}</ul></div>`).join('');
  const S = STEPS.find((s) => s.k === step), rows = rowsOf(step), by = {};
  for (const [d, r, n] of rows) if (within(d)) by[r] = (by[r] || 0) + n;
  const list = Object.entries(by).sort((a, b) => b[1] - a[1]), top = list[0]?.[1] || 1;
  const shown = list.slice(0, 9); if (src !== null && !shown.some((x) => x[0] === src)) shown.push([src, by[src] || 0]);
  const sources = shown.map(([r, n]) => `<li${r === src ? ' data-on' : ''}><button data-src="${esc(r)}" aria-pressed="${r === src}"><span class="t">${esc(srcName(r))}</span><span class="n">${num(n)}</span><span class="track"><i style="width:${100 * n / top}%"></i></span></button><button class="edit" data-name="${esc(r)}">改名</button></li>`).join('');
  return `<div class="head"><h1>概览</h1>${src !== null ? `<button class="chip" data-src="${esc(src)}" aria-label="取消筛选">${esc(srcName(src))} ×</button>` : ''}${ranges()}</div>
  ${todo ? `<section class="todo" aria-label="要你处理的"><ul>${todo}</ul></section>` : ''}
  <section class="path" aria-label="从打开到留下">${steps}<svg id="river" aria-hidden="true"></svg></section>
  <div class="two"><section class="sec"><div class="sh"><h2>${S.t} <small>${rows.length ? '每天' : ''}</small></h2>${S.parts ? `<span class="key">${Object.entries(S.parts).map(([k, t]) => `<span>${t} ${num(count(k))}</span>`).join('')}</span>` : ''}</div>${draw((el) => byDay(el, rows))}</section>
  <section class="sec"><div class="sh"><h2>从哪里来</h2>${list.length > 9 ? `<span class="q">${list.length} 个来源</span>` : ''}</div>${step === 'back' ? '<p class="none">来源只记 30 天，隔天还来的人分不出来。</p>' : list.length ? `<ul class="list bars">${sources}</ul>` : '<p class="none">这段时间没有。</p>'}</section></div>`;
}
function byDay(el, rows) {
  const all = {}, one = {}; for (const [d, r, n] of rows) { all[d] = (all[d] || 0) + n; if (r === src) one[d] = (one[d] || 0) + n; }
  const ds = days(), wide = ds.length > 120, key = (d) => (wide ? addDay(d, -((at(d).getDay() + 6) % 7)) : d), g = new Map();
  for (const d of ds) { const k = key(d), v = g.get(k) || [0, 0]; v[0] += all[d] || 0; v[1] += one[d] || 0; g.set(k, v); }
  const marks = [];
  if (step === 'visit') { const seen = new Set(), tot = {}; for (const [, r, n] of rows) tot[r] = (tot[r] || 0) + n; for (const [d, r] of rows) { if (seen.has(r)) continue; seen.add(r); if (r && r !== 'direct' && r !== 'other' && tot[r] >= 40 && within(d) && d > first()) marks.push({ d: key(d), t: srcName(r) }); } }
  if (D.seen) { const d = key(iso(D.seen * 1000)); if (d < D.today) marks.push({ d, t: '你上次来看' }); }
  columns(el, [...g].map(([d, [a, b]]) => ({ d, parts: src !== null ? [['var(--c1)', b], ['var(--ctx-2)', a - b]] : [['var(--c1)', a]],
    tip: `<b>${md(d)}${wide ? '起一周' : ` 周${wd(d)}`}</b><br>${src !== null ? `${esc(srcName(src))} ${num(b)}<br><span>全部 ${num(a)}</span>` : num(a)}` })), { marks: marks.sort((a, b) => (a.d < b.d ? -1 : 1)) });
}
function river() {
  const el = $('#river'); if (!el || !el.clientWidth) return;
  const w = el.clientWidth, H = 72, vals = STEPS.map((s) => (src !== null && s.k === 'back' ? 0 : count(s.k))), max = Math.max(...vals, 1), cw = w / 5, hh = vals.map((v) => (v ? Math.max(1.5, H * Math.min(1, v / max)) : 0));
  let s = '';
  vals.forEach((v, i) => {
    if (!v) return; const x = cw * i, a = hh[i], b = hh[i + 1] ?? a, flat = cw * .5, e = i === 4 ? w : x + cw, m = (x + flat + e) / 2, on = STEPS[i].k === step;
    s += `<path fill="${on ? 'var(--c1)' : 'var(--ctx)'}" d="M${x} ${H - a}H${x + flat}C${m} ${H - a} ${m} ${H - b} ${e - 2} ${H - b}V${H}H${x}Z"/>`;
  });
  el.setAttribute('viewBox', `0 0 ${w} ${H}`); el.innerHTML = s;
}

/* ---------- people ---------- */
const DOOR = { youtube: 'YouTube', 163: '网易云', qq: 'QQ 音乐', none: '没有歌单' };
const nameOf = (p) => (p.no ? p.name || `${p.no} 号` : '你');
const stateOf = (p) => (p.google === 'revoked' ? '收回了授权' : p.status === 'ready' ? '' : p.status === 'thin' ? '喜欢太少' : p.issue === 'nochannel' ? '没有 YouTube 频道' : p.status === 'error' ? '准备失败' : p.status === 'new' ? (p.forgot ? '30 天读不到喜欢，已清空' : '还没开始') : '准备中');
function people(no) {
  const sel = D.people.find((p) => String(p.no) === no), ls = (p) => listenDays(p);
  const ppl = [...D.people].sort((a, b) => (ls(b).at(-1) || '').localeCompare(ls(a).at(-1) || '') || b.since.localeCompare(a.since));
  const heard = ppl.filter((p) => ls(p).length), quiet = ppl.filter((p) => !ls(p).length), wk = addDay(D.today, -6);
  const all = others(), back = all.filter((p) => ls(p).length > 1).length;
  const row = (p) => `<button class="fr" data-no="${p.no}" aria-expanded="${sel === p}"><span class="who"><b>${esc(nameOf(p))}</b><span>${p.no ? DOOR[p.door] : ''}${p.no && p.phone ? '，手机' : ''}</span></span><span class="cells" data-cells="${p.no}"></span><span class="tot">${ls(p).length} 天</span></button>`;
  return `<div class="head"><h1>听众</h1>${seg('folkBy', folkBy, [['day', '按日期'], ['age', '按注册后第几天']])}${folkBy === 'day' ? ranges() : ''}</div>
  <div class="${sel ? 'two' : ''}"><div class="folk"><section class="sec"><div class="sh"><h2>听过歌的 ${heard.length} 个账号 <small>${back} 个隔天还来，最近 7 天有 ${all.filter((p) => ls(p).some((d) => d >= wk)).length} 个在听</small></h2>
    <span class="key"><span><i style="background:var(--c1);border-radius:50%"></i>那天听的歌，越大越多</span><span><i style="box-shadow:inset 0 0 0 1.5px var(--bad);border-radius:50%"></i>一首都没放出来</span></span></div>
    <div class="fr axis"><span></span><span class="cells" data-axis></span><span></span></div>${heard.map(row).join('')}</section>
    <section class="sec"><div class="sh"><h2>还没听过的 ${quiet.length} 个</h2></div>${quiet.map((p) => `<button class="fr" data-no="${p.no}" aria-expanded="${sel === p}"><span class="who"><b>${esc(nameOf(p))}</b><span>${p.no ? DOOR[p.door] : ''}${p.no && p.phone ? '，手机' : ''}</span></span><span class="sub">${esc(stateOf(p) || (p.status === 'ready' ? '电台准备好了，没有点开' : ''))}</span><span class="tot">${md(p.since).replace(/ /g, '')}</span></button>`).join('')}</section>
    <form class="find" data-find><input type="text" name="q" inputmode="email" autocomplete="off" placeholder="有人来信问自己的账号？填对方的邮箱，找到是几号"></form></div>
  ${sel ? person(sel) : ''}</div>`;
}
function cells() {
  const boxes = $$('[data-cells]'); if (!boxes.length) return;
  const w = boxes[0].clientWidth, age = folkBy === 'age', ds = age ? null : days(), n = age ? Math.max(14, ...others().map((p) => Math.max(0, ...listenDays(p).map((d) => apart(p.since, d))) + 1)) : ds.length;
  const slot = w / n, R = Math.min(9.5, Math.max(3.2, slot / 2 + 1.2)), x = (i) => slot * (i + .5), big = Math.max(...D.people.flatMap((p) => Object.values(p.days).map((v) => v[0])), 1);
  const every = Math.ceil(n / Math.max(2, Math.floor(w / 70)));
  $('[data-axis]').innerHTML = `<svg width="${w}" height="20">${Array.from({ length: n }, (_, i) => i).filter((i) => (age ? i % every === 0 : (n - 1 - i) % every === 0)).map((i) => `<text x="${Math.min(Math.max(x(i), 14), w - 14)}" y="12" text-anchor="middle">${age ? (i ? `第 ${i + 1} 天` : '注册') : `${+ds[i].slice(5, 7)}/${+ds[i].slice(8)}`}</text>`).join('')}</svg>`;
  for (const b of boxes) {
    const p = D.people.find((q) => String(q.no) === b.dataset.cells); let s = `<line x1="0" x2="${w}" y1="12" y2="12" stroke="rgba(255,255,255,.06)"/>`;
    const j = age ? -1 : ds.indexOf(p.since); if (j >= 0) s += `<line x1="${x(j)}" x2="${x(j)}" y1="6" y2="18" stroke="rgba(255,255,255,.45)"/>`;
    for (const [d, v] of Object.entries(p.days)) {
      const i = age ? apart(p.since, d) : ds.indexOf(d); if (i < 0 || i >= n || !(v[0] || v[3] || v[4])) continue;
      const tip = `<b>${esc(nameOf(p))}，${md(d)}</b><br>听了 ${v[0]} 首，听完 ${v[1]}${v[2] ? `，喜欢 ${v[2]}` : ''}${v[3] ? `<br><span>${v[3]} 首当地放不了</span>` : ''}${v[4] ? `<br><span>${v[4]} 首被 YouTube 拒绝，多半是网络的事</span>` : ''}`;
      s += v[0] ? `<circle cx="${x(i)}" cy="12" r="${Math.max(2.2, R * Math.sqrt(v[0] / big))}" fill="var(--c1)" stroke="var(--bg)" stroke-width="1" data-tip="${esc(tip)}"/>` : `<circle cx="${x(i)}" cy="12" r="4" fill="none" stroke="var(--bad)" stroke-width="1.5" data-tip="${esc(tip)}"/>`;
    }
    b.innerHTML = `<svg width="${w}" height="24">${s}</svg>`;
  }
}
function person(p) {
  const v = Object.values(p.days), t = (i) => sum(v, (x) => x[i]), l = listenDays(p), st = p.steps;
  const facts = [['来自', DOOR[p.door]], ['喜欢的歌', p.likes ? num(p.likes) : ''], ['注册', md(p.since)], ['最近打开', md(p.last)], ['第一期电台', p.status === 'ready' || st.includes('ready') ? '拿到了' : stateOf(p)], ['听歌', l.length ? `${l.length} 天，${num(t(0))} 首` : '还没有'],
    ['听完', t(0) ? pct(t(1), t(0)) : ''], ['点了喜欢', t(2) ? num(t(2)) : ''], ['当地放不了', t(3) ? `${num(t(3))} 首` : ''], ['被 YouTube 拒绝', t(4) ? `${num(t(4))} 首` : ''], ['语言', { en: 'English', 'zh-Hans': '简体', 'zh-Hant': '繁體' }[p.lang]], ['来源', p.ref ? srcName(p.ref) : ''], ['花了 Claude', p.usd ? usd(p.usd) : ''],
    ['失败', p.fails ? `${p.fails} 次${p.why ? `，${p.why}` : ''}` : '']].filter((f) => f[1]);
  return `<aside class="panel"><h2>${esc(nameOf(p))} <small>${esc(stateOf(p))}</small></h2><dl>${facts.map(([a, b]) => `<dt>${a}</dt><dd>${esc(b)}</dd>`).join('')}</dl>
  <div class="acts">${p.no && p.status === 'error' && p.google !== 'revoked' ? `<button class="btn" data-act="retry" data-nos="${p.no}">再试一次</button>` : ''}${p.no ? `<button class="tb" data-act="delete" data-nos="${p.no}">删除这个账号</button>` : ''}<button class="tb" data-no="${p.no}">收起</button></div></aside>`;
}

/* ---------- the picks ---------- */
const OUT = [['like', '喜欢', 'var(--like)'], ['good', '听完，没表态', 'var(--c1)'], ['partial', '中途离开', 'var(--ctx)'], ['early', '10 秒内切掉', 'var(--c2)'], ['unknown', '没记到结局', 'var(--ctx-2)']];
const fate = (s) => (s.like ? 'like' : s.nope || s.out === 'early' ? 'early' : s.out);
const FACTS = [
  ['编辑打的分', (s) => (s.probe ? '对照的歌' : s.fit == null ? null : s.fit >= .9 ? '0.9 以上' : s.fit >= .8 ? '0.8 到 0.9' : s.fit >= .7 ? '0.7 到 0.8' : s.fit > 0 ? '0.7 以下' : null), ['0.9 以上', '0.8 到 0.9', '0.7 到 0.8', '0.7 以下', '对照的歌']],
  ['歌手熟不熟', (s) => ({ 0: '没听过', 1: '喜欢过', 2: '听说过' }[s.fam]), ['喜欢过', '听说过', '没听过']],
  ['怎么开始放的', (s) => (s.src ? (['pick', 'ask', 'next', 'station', 'find'].includes(s.src) ? '自己点的' : '自动接着放') : null), ['自己点的', '自动接着放']],
  ['在电台里的位置', (s) => (s.slot == null ? null : s.slot < 0 ? '候补' : s.slot < 3 ? '前 3 首' : '第 4 首以后'), ['前 3 首', '第 4 首以后', '候补']],
  ['电台', (s) => s.lane || null, null],
];
const RATE = { like: ['喜欢', (s) => s.like], again: ['隔天又听', (s) => s.again], good: ['听完', (s) => s.out === 'good', (s) => s.out !== 'unknown'] };
const wilson = (k, n) => { const z = 1.64, p = k / n, d = 1 + z * z / n, c = (p + z * z / (2 * n)) / d, m = z * Math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d; return [Math.max(0, c - m), Math.min(1, c + m)]; };
function picks() {
  const known = D.songs.filter((s) => within(s.d) && (who === 'all' || (who === 'me') === !s.p) && s.out !== 'error'), f = RATE[rateBy];
  const sel = only ? FACTS[only[0]] : null, set = sel ? known.filter((s) => sel[1](s) === only[1]) : known;
  const seen = f[2] ? known.filter(f[2]) : known, rate = (a) => sum(a, (s) => +!!f[1](s)) / (a.length || 1), base = rate(seen);
  const groups = FACTS.map(([t, key, order], i) => {
    const g = {}; for (const s of seen) { const k = key(s); if (k) (g[k] ||= []).push(s); }
    const ks = (order || Object.keys(g).sort((a, b) => rate(g[b]) - rate(g[a]))).filter((k) => g[k]?.length); if (ks.length < 2) return '';
    const hi = Math.max(.1, base * 1.2, ...ks.map((k) => Math.min(wilson(rate(g[k]) * g[k].length, g[k].length)[1], rate(g[k]) * 2 + .1)));
    return `<section class="fact"><h2>${t}</h2>${ks.map((k) => { const n = g[k].length, r = rate(g[k]), [a, b] = wilson(r * n, n), X = (v) => `${Math.min(100, 100 * v / hi).toFixed(1)}%`; return `<button class="dot" data-only="${i}:${esc(k)}" aria-pressed="${only?.[0] === i && only[1] === k}" data-tip="${esc(`<b>${esc(k)}</b><br>${n} 首里${f[0]} ${Math.round(r * n)} 首<br><span>真实比例多半在 ${pct(a, 1)} 到 ${pct(b, 1)}</span>`)}"><span class="t">${esc(k)}</span><svg width="100%" height="16"><line x1="${X(base)}" x2="${X(base)}" y1="-6" y2="22" stroke="rgba(255,255,255,.2)"/><line x1="${X(a)}" x2="${X(b)}" y1="8" y2="8" stroke="var(--ctx)" stroke-width="2"/><circle cx="${X(r)}" cy="8" r="4.5" fill="var(--c1)"/></svg><span class="r">${pct(r, 1) } <small>${n}</small></span></button>`; }).join('')}</section>`;
  }).join('');
  const mine = set.filter((s) => !s.p).sort((a, b) => b.d.localeCompare(a.d)), more = keep.more || 40;
  return `<div class="head"><h1>推荐</h1>${only ? `<button class="chip" data-only="${only[0]}:${esc(only[1])}" aria-label="取消筛选">${esc(only[1])} ×</button>` : ''}${seg('who', who, [['all', '所有听众'], ['me', '只看我'], ['others', '除了我']])}${ranges()}</div>
  ${known.length ? `<section class="sec"><div class="sh"><h2>${num(set.length)} 首推荐，第一次听到时的结局 <small>${set.length ? `喜欢 ${pct(sum(set, (s) => +s.like), set.length) }，隔天又听 ${pct(sum(set, (s) => +s.again), set.length)}` : ''}</small></h2><span class="key">${OUT.map(([, t, c], i) => `<span><i ${who === 'me' ? `class="k${i + 1}"` : `style="background:${c}"`}></i>${t}</span>`).join('')}</span></div>${draw((el) => (who === 'me' ? wall(el, set) : fates(el, set)))}</section>
  <section class="sec"><div class="sh"><h2>什么样的歌更容易${f[0] === '听完' ? '被听完' : f[0] === '喜欢' ? '被喜欢' : '再听一次'} <small>竖线是平均，横线是误差范围</small></h2>${seg('rateBy', rateBy, Object.entries(RATE).map(([k, v]) => [k, v[0]]))}</div><div class="facts">${groups}</div></section>
  ${mine.length ? `<section class="sec"><div class="sh"><h2>你听到的 ${mine.length} 首${only ? `：${esc(only[1])}` : ''}</h2></div><div class="wide"><table><thead><tr><th colspan="2">歌</th><th>结局</th><th class="hide-s">电台</th><th class="r hide-s">打分</th><th class="r">第一次听</th></tr></thead><tbody>${mine.slice(0, more).map((s) => { const o = OUT.find((x) => x[0] === fate(s)); return `<tr class="song"><td style="width:50px"><span class="cc"><img class="c" loading="lazy" referrerpolicy="no-referrer" src="${cover(s.vid)}" alt=""></span></td><td><a class="t" href="https://music.youtube.com/watch?v=${esc(s.vid)}" target="_blank" rel="noopener">${esc(s.t || s.vid)}</a><span class="a sub" style="display:block">${esc(s.a)}</span></td><td><span class="o"><i style="background:${o[2]}"></i>${s.nope ? '不想听' : o[1]}${s.again ? '，隔天又听' : ''}</span></td><td class="s hide-s">${esc(s.lane)}</td><td class="r hide-s">${s.fit ? s.fit.toFixed(2) : ''}</td><td class="r s">${md(s.d)}</td></tr>`; }).join('')}</tbody></table></div>${mine.length > more ? '<button class="tb" data-more>再看 100 首</button>' : ''}</section>` : ''}` : '<p class="none">这段时间没有人听到新推荐。选「全部」看以前的。</p>'}`;
}
const cover = (v) => `https://i.ytimg.com/vi/${esc(v)}/default.jpg`;
function wall(el, set) {
  const mon = (d) => addDay(d, -((at(d).getDay() + 6) % 7)), wk = range !== 7, g = new Map(days().map((d) => [wk ? mon(d) : d, []]));
  for (const s of set) g.get(wk ? mon(s.d) : s.d)?.push(s);
  const slim = innerWidth <= 640, cw = slim ? el.clientWidth - 44 : el.clientWidth / g.size - 10, H = 290, most = Math.max(...[...g.values()].map((a) => a.length), 1);
  let z = slim ? (cw - 24) / 9 : Math.min(48, cw); while (!slim && z > 9 && Math.ceil(most / Math.max(1, Math.floor((cw + 3) / (z + 3)))) * (z + 3) > H) z -= .5;
  const rank = { like: 0, good: 1, partial: 2, early: 3, unknown: 4 }, every = Math.ceil(48 / (cw + 10)), list = slim ? [...g].filter(([, a]) => a.length).reverse() : [...g];
  el.innerHTML = `<div class="wall">${list.map(([d, a], i) => `<div style="padding-right:10px"><div class="col">${a.sort((x, y) => rank[fate(x)] - rank[fate(y)]).map((s) => `<a class="${fate(s)}" style="width:${z}px;height:${z}px" href="https://music.youtube.com/watch?v=${esc(s.vid)}" target="_blank" rel="noopener" data-tip="${esc(`<b>${esc(s.t || s.vid)}</b><br>${esc(s.a)}<br><span>${s.nope ? '不想听' : OUT[rank[fate(s)]][1]}${s.again ? '，隔天又听' : ''}${s.lane ? `，${esc(s.lane)}` : ''}</span>`)}"><img loading="lazy" referrerpolicy="no-referrer" src="${cover(s.vid)}" alt=""></a>`).join('')}</div><time>${(g.size - 1 - i) % every ? '&nbsp;' : `${+d.slice(5, 7)}/${+d.slice(8)}`}</time></div>`).join('')}</div>`;
}
function fates(el, set) {
  const mon = (d) => addDay(d, -((at(d).getDay() + 6) % 7)), wk = range !== 7, g = new Map();
  for (const d of days()) { const k = wk ? mon(d) : d; if (!g.has(k)) g.set(k, { like: 0, good: 0, partial: 0, early: 0, unknown: 0 }); }
  for (const s of set) { const r = g.get(wk ? mon(s.d) : s.d); if (r) r[fate(s)]++; }
  columns(el, [...g].map(([d, r]) => ({ d, parts: OUT.map(([k, , c]) => [c, r[k]]), tip: `<b>${md(d)}${wk ? '起一周' : ''}</b><br>${OUT.map(([k, t]) => `${t} ${r[k]}`).join('<br>')}` })));
}

/* ---------- costs ---------- */
const PAYER = [['me', '你自己', 'var(--c1)'], ['folk', '听众的电台', 'var(--c2)'], ['cards', '给访客的唱片起名', 'var(--c3)'], ['eval', '算法测试', 'var(--ctx)']];
const payer = (w) => (w === 0 ? 'me' : w === 'cards' ? 'cards' : w === 'eval' ? 'eval' : 'folk');
function costs() {
  const inn = D.costs.filter((c) => within(c[0])), tot = (a) => sum(a, (c) => c[4]), P = D.health.pool, firsts = D.costs.filter((c) => c[2] === 'key:first'), got = count('ready', [first(), D.today], null);
  const rows = PAYER.map(([k, t, c]) => { const a = inn.filter((x) => payer(x[1]) === k), z = D.costs.filter((x) => payer(x[1]) === k); return z.length ? `<tr><td><span class="o"><i style="background:${c}"></i>${t}</span></td><td class="r">${num(sum(a, (x) => x[3]))}</td><td class="r">${usd(tot(a))}</td><td class="r s">${usd(tot(z))}</td></tr>` : ''; }).join('');
  const per = {}; for (const c of inn) if (payer(c[1]) === 'folk') per[c[1]] = (per[c[1]] || 0) + c[4];
  const top = Object.entries(per).sort((a, b) => b[1] - a[1]).slice(0, 8);
  return `<div class="head"><h1>花费</h1>${ranges()}</div>
  <div class="two"><div><section class="sec"><div class="sh"><h2>${usd(tot(inn))} <small>这段时间的 Claude 用量，按 API 价格算</small></h2><span class="key">${PAYER.filter(([k]) => inn.some((x) => payer(x[1]) === k)).map(([, t, c]) => `<span><i style="background:${c}"></i>${t}</span>`).join('')}</span></div>${draw(spend)}</section>
  <section class="sec"><table><thead><tr><th>用在哪</th><th class="r">次数</th><th class="r">这段时间</th><th class="r">到现在</th></tr></thead><tbody>${rows}</tbody></table></section></div>
  <div>${P.key ? `<section class="sec"><div class="sh"><h2>近 30 天的预算</h2></div><p>${usd(P.spent)}<span class="sub">，上限 ${usd(P.of)}</span></p><div class="meter" style="margin-top:10px"><i style="width:${Math.min(100, 100 * P.spent / P.of)}%"></i></div></section>` : ''}
  ${got && firsts.length ? `<section class="sec"><div class="sh"><h2>带进一个人</h2></div><p>${usd(tot(firsts) / got)}<span class="sub">，从注册到拿到第一期电台的平均花费，失败的也算在内</span></p></section>` : ''}
  ${top.length ? `<section class="sec"><div class="sh"><h2>花得最多的听众</h2></div><ul class="list bars">${top.map(([n, v]) => `<li><${n === 'gone' ? 'div class="row"' : `button data-go="people/${n}"`}><span class="t">${n === 'gone' ? '已经删掉的账号' : esc(nameOf(D.people.find((p) => String(p.no) === n) || { no: n }))}</span><span class="n">${usd(v)}</span><span class="track"><i style="width:${100 * v / top[0][1]}%"></i></span></${n === 'gone' ? 'div' : 'button'}></li>`).join('')}</ul></section>` : ''}</div></div>`;
}
function spend(el) {
  const wide = days().length > 120, key = (d) => (wide ? addDay(d, -((at(d).getDay() + 6) % 7)) : d), g = new Map(days().map((d) => [key(d), {}]));
  for (const c of D.costs) if (within(c[0])) { const r = g.get(key(c[0])), k = payer(c[1]); r[k] = (r[k] || 0) + c[4]; }
  columns(el, [...g].map(([d, r]) => ({ d, parts: PAYER.map(([k, , c]) => [c, r[k] || 0]), tip: `<b>${md(d)}</b><br>${PAYER.filter(([k]) => r[k]).map(([k, t]) => `${t} ${usd(r[k])}`).join('<br>') || '没有用'}` })), { fmt: (v) => (v ? `$${+v.toFixed(2)}` : '0') });
}

/* ---------- the machinery ---------- */
const JOB = { setup: '第一次准备', refresh: '挑新电台', sync: '读新的喜欢', label: '给口味起名', daily: '写每日歌单', retell: '换语言', ask: '点歌', portrait: '写画像', profile: '重新了解口味' };
const PLACE = (p) => JOB[p] || p;
function run() {
  const h = D.health, w = h.worker, dl = h.daily, got = dl.days.at(-1), strip = [];
  if (dl.days.length) for (let i = 13; i >= 0; i--) { const d = addDay(D.today, -i), x = dl.days.find((y) => y.d === d); if (d >= dl.days[0].d) strip.push(`<i class="${x?.at ? 'y' : 'x'}" data-tip="${esc(`<b>${md(d)}</b><br>${x?.at ? `${x.n} 首` : '没有写成'}`)}"></i>`); }
  const row = (t, body) => `<section class="run"><h2>${t}</h2><div>${body}</div></section>`, st = (a, b = '', bad) => `<div class="st"><span class="${bad ? 'bad' : ''}">${a}</span><span class="sub">${b}</span></div>`, meter = (a, b) => `<div class="meter"><i style="width:${Math.min(100, 100 * a / b)}%"></i></div>`;
  const tr = h.troubles.filter((t) => t.day >= addDay(D.today, -29));
  return `<div class="head"><h1>运行</h1></div>
  ${row('每日歌单', !dl.on ? st('没有开') : st(got?.at && got.d === D.today ? `今天的 ${got.n} 首写好了` : '今天的还没有写', got?.at ? ago(got.at) : '', !(got?.at && got.d === D.today) && new Date().getHours() >= 9) + `<div class="strip">${strip.join('')}</div>`)}
  ${row('Mac 上的助手', st(w.online ? '在线' : `${ago(w.seen)}来过`, w.wanted ? `${num(w.wanted)} 首歌等着它听` : '没有歌在等它'))}
  ${row('YouTube 配额', st(`今天用了 ${num(h.quota.used)}`, `每天 ${num(h.quota.of)}，下午 4 点清零（夏令时 3 点）`, h.quota.used > h.quota.of * .9) + meter(h.quota.used, h.quota.of))}
  ${row('加入', st(h.seats.open ? '谁都能进' : '只有邀请才能进') + (h.seats.open && h.seats.left !== null ? st(`还能再有 ${h.seats.left} 人连接 YouTube`, `Google 审核通过之前一共 ${h.seats.of} 人；连不了的人照样能用歌单或者直接挑歌开始`) + meter(h.seats.of - h.seats.left, h.seats.of) : ''))}
  ${row('喜欢写回 YouTube', st(h.outbox.waiting ? `${num(h.outbox.waiting)} 个还没写回去` : '都写回去了', `写成 ${num(h.outbox.sent)} 个${h.outbox.failed ? `，失败 ${num(h.outbox.failed)} 个` : ''}`))}
  ${row('服务器', st(`硬盘剩 ${size(h.store.free)}`, `一共 ${size(h.store.total)}，知音的数据库 ${size(h.store.db)}`, h.store.free < 3e9) + meter(h.store.total - h.store.free, h.store.total))}
  ${row('存着的', st(`${num(h.store.vectors)} 首歌的声音`, `${num(h.store.cards)} 张分享出去的唱片，被打开过 ${num(h.store.views)} 次`))}
  ${h.jobs.length ? row('重启之后的任务', `<table><tbody>${[...h.jobs].sort((a, b) => b.started - a.started).slice(0, 12).map((j) => `<tr><td>${esc(PLACE(j.kind))}</td><td class="s">${j.no === null ? '' : j.no ? `${j.no} 号` : '你'}</td><td class="${j.failed ? 'bad' : 's'}">${j.running ? '正在做' : j.failed ? '失败' : `用了 ${Math.max(1, Math.round((j.ended || j.started) - j.started))} 秒`}</td><td class="r s">${ago(j.started)}</td></tr>`).join('')}</tbody></table>`) : ''}
  ${row('出过的错', tr.length ? `<div class="wide"><table><tbody>${tr.map((t) => `<tr><td>${esc(PLACE(t.place))}</td><td class="s">${esc(t.what)}</td><td class="r">${t.n} 次</td><td class="r s">${md(t.day)}</td></tr>`).join('')}</tbody></table></div>` : st(h.since > addDay(D.today, -29) ? `从 ${md(h.since)}开始记，还没有` : '最近 30 天没有'))}`;
}

/* ---------- questions ---------- */
const READY = [
  ['每周注册和拿到电台的人', 'line', `select date(day, 'weekday 0', '-6 days') 周, sum(iif(step='join_ok', n, 0)) 注册, sum(iif(step='ready', n, 0)) 拿到电台 from visits group by 1 order by 1`],
  ['哪些来源带来了注册', 'bar', `select source 来源, sum(iif(step='join_ok', n, 0)) 注册, sum(iif(step='visit', n, 0)) 打开 from visits group by 1 having 注册 > 0 order by 2 desc`],
  ['几点听歌最多', 'bar', `select hour 钟点, count(*) 歌 from listens group by 1 order by 1`],
  ['每个账号听了几天', 'none', `select no 编号, count(distinct day) 天数, count(*) 歌, sum(heard) 听完, min(day) 第一天, max(day) 最后一天 from listens group by 1 order by 2 desc, 3 desc`],
  ['我听完了却没点喜欢的歌', 'none', `select title 歌, artist 歌手, station 电台, score 打分, day 第一次听 from picks where no=0 and outcome='good' and liked=0 and refused=0 order by score desc`],
  ['我的电台哪个最准', 'bar', `select station 电台, round(100.0*avg(liked), 1) 喜欢率, count(*) 听到 from picks where no=0 and station!='' group by 1 having count(*) >= 5 order by 2 desc`],
];
function questions() {
  const mine = keep.get('asked', []), a = answer;
  return `<div class="head"><h1>自己查</h1></div>
  <form class="askbox" data-ask><input type="text" name="q" maxlength="500" autocomplete="off" placeholder="想知道什么，直接写。比如：从知乎来的人，画出唱片以后有多少注册了" value="${esc(a?.q || '')}"><button class="btn main"${a?.busy ? ' disabled' : ''}>${a?.busy ? '在查' : '查'}</button></form>
  <div class="ready">${READY.map(([t], i) => `<button data-ready="${i}">${t}</button>`).join('')}${mine.map((m, i) => `<button data-mine="${i}">${esc(m.title)}</button><button class="x" data-drop="${i}" aria-label="删掉「${esc(m.title)}」">×</button>`).join('')}</div>
  ${a?.err ? `<p class="none">${esc(a.err)}</p>` : ''}${a?.cols ? result(a) : ''}
  ${a?.sql ? `<details${a.err ? ' open' : ''}><summary>看查询，或者自己改</summary><textarea spellcheck="false" id="sql">${esc(a.sql)}</textarea><button class="btn" data-run>运行</button></details>` : ''}`;
}
function result(a) {
  const isN = a.cols.map((_, i) => a.rows.length && a.rows.every((r) => r[i] === null || typeof r[i] === 'number')), v = isN.findIndex((x, i) => x && i), chart = v > 0 && a.rows.length > 1 && a.chart !== 'none', cell = (x, i) => (x === null ? '' : i === 0 && a.cols[0].includes('来源') ? srcName(x) : typeof x === 'number' ? (Number.isInteger(x) ? num(x) : +x.toFixed(3)) : x);
  let c = '';
  if (chart && a.chart === 'line' || chart && /钟点|小时/.test(a.cols[0])) c = draw((el) => columns(el, a.rows.map((r) => ({ d: String(r[0]), parts: [['var(--c1)', r[v] || 0]], tip: `<b>${esc(r[0])}</b><br>${a.cols.slice(1).map((n, i) => `${esc(n)} ${esc(cell(r[i + 1], i + 1))}`).join('<br>')}` })), { label: (d) => (/^\d{4}-\d\d-\d\d$/.test(d) ? `${+d.slice(5, 7)}/${+d.slice(8)}` : d), fmt: (x) => (Number.isInteger(x) ? num(x) : +x.toFixed(2)) }));
  else if (chart) { const m = Math.max(...a.rows.map((r) => r[v] || 0), 1e-9); c = `<ul class="list bars" style="max-width:560px">${a.rows.slice(0, 20).map((r) => `<li><div class="row"><span class="t">${esc(cell(r[0], 0))}</span><span class="n">${esc(cell(r[v], v))}</span><span class="track"><i style="background:var(--c1);width:${100 * (r[v] || 0) / m}%"></i></span></div></li>`).join('')}</ul>`; }
  return `<section class="sec"><div class="sh"><h2>${esc(a.title || '结果')} <small>${esc([chart && a.cols.length > 2 ? `图里是「${a.cols[v]}」` : '', a.note].filter(Boolean).join('。'))}</small></h2><button class="tb" data-csv>下载 CSV</button>${a.kept ? '' : '<button class="tb" data-keep>存下来</button>'}</div>${c}</section>
  <section class="sec wide">${a.rows.length ? `<table><thead><tr>${a.cols.map((n, i) => `<th class="${isN[i] ? 'r' : ''}">${esc(n)}</th>`).join('')}</tr></thead><tbody>${a.rows.map((r) => `<tr>${r.map((x, i) => `<td class="${isN[i] ? 'r' : ''}">${esc(cell(x, i))}</td>`).join('')}</tr>`).join('')}</tbody></table>${a.more ? '<p class="none">只显示前 200 行。</p>' : ''}` : '<p class="none">没有符合的数据。</p>'}</section>`;
}
async function query(q, body) {
  answer = { ...q, busy: true }; render();
  try { answer = { ...q, ...(await api('/api/admin/ask', body)), busy: false }; } catch (e) { answer = { ...q, err: e.message }; }
  render();
}

/* ---------- frame ---------- */
const MARK = '<svg viewBox="8 26 84 52" aria-hidden="true"><path d="M14 70 C21 70 26 36 37 36 C48 36 49 70 61 70 C75 70 86 62 86 49 C86 37 77 30 67 33"/><circle cx="69" cy="52" r="7" fill="#E9A55B" stroke="none"/></svg>';
const here = () => location.hash.slice(1).split('/');
let shown = null;
function render() {
  const [pg, arg] = here(), P = PAGES.some((p) => p[0] === pg) ? pg : '', main = $('#main'), top = main.scrollTop;
  range = spans[P] ?? 30;
  $('#nav').innerHTML = `<a class="brand" href="/">${MARK}<span>知音</span></a>${PAGES.map(([k, t]) => `<a href="#${k}"${k === P ? ' aria-current="page"' : ''}>${t}${!k && D.todos.length ? `<b>${D.todos.length}</b>` : ''}</a>`).join('')}`;
  document.title = `${PAGES.find((p) => p[0] === P)[1]} · 知音后台`;
  const f = document.activeElement?.closest?.('#main [data-step], #main [data-src], #main [data-range], #main [data-set], #main [data-no], #main [data-only]'), key = f && Object.entries(f.dataset)[0];
  later.length = 0;
  main.innerHTML = { '': overview, people: () => people(arg), picks, costs, run, ask: questions }[P]();
  for (const [id, fn] of later) fn($(`#${id}`));
  river(); cells(); $('#tip').hidden = true;
  main.scrollTop = shown === P ? top : 0; shown = P;
  if (key) $$(`#main [data-${key[0]}]`).find((e) => e.dataset[key[0]] === key[1])?.focus({ preventScroll: true });
}
const load = async () => { D = await api('/api/admin'); for (const p of D.people) p.days ||= {}; render(); };
const go = (h) => { if (location.hash.slice(1) === h) render(); else location.hash = h; };

const act = {
  async later(b) { const key = b.dataset.key, was = D.todos; D.todos = was.filter((t) => t.key !== key); render(); await api('/api/admin/do', { what: 'later', key }); toast('先放着，有变化时再提醒', ['撤销', async () => { await api('/api/admin/do', { what: 'undo_later', key }); D.todos = was; render(); }]); },
  async letters(b) {
    const { letters } = await api('/api/admin/do', { what: 'letters' }), T = {
      'zh-Hans': ['知音不用等位了', '你之前在知音登记过，当时名额满了。现在不用等了，用登记时的同一个 Google 账号登录就能直接开始：\n\nhttps://zhiyin.billpwchan.art/\n\n不想再收到知音的信，回一句就好。'],
      'zh-Hant': ['知音不用等位了', '你之前在知音登記過，當時名額滿了。現在不用等了，用登記時的同一個 Google 帳戶登入就能直接開始：\n\nhttps://zhiyin.billpwchan.art/\n\n不想再收到知音的信，回一句就好。'],
      en: ['Zhiyin is open to everyone now', 'You signed up for Zhiyin when it was full. There is no waiting any more: sign in with the same Google account and you can start right away.\n\nhttps://zhiyin.billpwchan.art/\n\nIf you would rather not hear from Zhiyin again, just reply and say so.'] };
    if (!letters.length) return toast('没有人留下邮箱');
    const NAME = { 'zh-Hans': '简体', 'zh-Hant': '繁體', en: 'English' }, box = b.parentElement;
    b.outerHTML = letters.map((l) => { const [t, m] = T[l.lang]; return `<a class="btn mail" target="_blank" href="mailto:?bcc=${l.to.map(encodeURIComponent).join(',')}&subject=${encodeURIComponent(t)}&body=${encodeURIComponent(m)}">${letters.length > 1 ? `${NAME[l.lang]} ${l.to.length} 人` : `打开草稿，${l.to.length} 人`}</a>`; }).join(' ');
    $('a', box).focus();
  },
  async told() { await api('/api/admin/do', { what: 'told' }); await load(); },
  async retry(b) { const nos = b.dataset.nos ? [+b.dataset.nos] : D.todos.find((t) => t.key === b.dataset.key).nos, r = await api('/api/admin/do', { what: 'retry', nos }); toast(r.started ? `${r.started} 个开始重新准备，几分钟后有结果` : '这些账号现在读不到喜欢，重试不了'); await load(); },
  async delete(b) {
    if (!b.dataset.sure) { b.dataset.sure = 1; b.textContent = '再按一次就删，找不回来'; b.classList.add('btn', 'bad'); b.classList.remove('tb'); setTimeout(() => { if (b.isConnected) render(); }, 5000); return; }
    await api('/api/admin/do', { what: 'delete', nos: [+b.dataset.nos] }); toast('删掉了'); location.hash = 'people'; await load();
  },
};
const SET = { folkBy: (v) => { folkBy = v; }, who: (v) => { who = v; keep.set('who', v); }, rateBy: (v) => { rateBy = v; } };
document.addEventListener('click', async (e) => {
  const b = e.target.closest('button'); if (!b || b.closest('#toast')) return; const d = b.dataset;
  if (d.range !== undefined) { spans[shown] = +d.range; keep.set('spans', spans); render(); }
  else if (d.set) { const [k, v] = d.set.split(':'); SET[k](v); render(); }
  else if (d.step) { step = d.step; render(); }
  else if (d.src !== undefined) { src = src === d.src ? null : d.src; render(); }
  else if (d.no !== undefined) go(here()[1] === d.no ? 'people' : `people/${d.no}`);
  else if (d.go) go(d.go);
  else if (d.only) { const i = d.only.indexOf(':'), v = [+d.only.slice(0, i), d.only.slice(i + 1)]; only = only && only[0] === v[0] && only[1] === v[1] ? null : v; render(); }
  else if (d.more !== undefined) { keep.more = (keep.more || 40) + 100; render(); }
  else if (d.name !== undefined) { const li = b.closest('li'); li.innerHTML = `<form data-rename="${esc(d.name)}"><input type="text" maxlength="40" value="${esc(srcName(d.name))}" aria-label="这个来源叫什么"></form>`; const i = $('input', li); i.focus(); i.select(); i.onblur = () => render(); }
  else if (d.ready !== undefined) { const [title, chart, sql] = READY[+d.ready]; query({ title, chart, sql, kept: true }, { sql }); }
  else if (d.mine !== undefined) { const m = keep.get('asked', [])[+d.mine]; query({ ...m, kept: true }, { sql: m.sql }); }
  else if (d.drop !== undefined) { const l = keep.get('asked', []); l.splice(+d.drop, 1); keep.set('asked', l); render(); }
  else if (d.keep !== undefined) { const { title, chart, sql } = answer; keep.set('asked', [...keep.get('asked', []), { title: title || '我的查询', chart, sql }]); answer.kept = true; render(); }
  else if (d.run !== undefined) { const sql = $('#sql').value; query({ ...answer, err: null, note: '', sql, kept: false, title: answer.title }, { sql }); }
  else if (d.csv !== undefined) { const q = (x) => (/[",\n]/.test(x ?? '') ? `"${String(x).replace(/"/g, '""')}"` : x ?? ''), a = document.createElement('a'); a.href = URL.createObjectURL(new Blob([`\ufeff${[answer.cols, ...answer.rows].map((r) => r.map(q).join(',')).join('\n')}`], { type: 'text/csv' })); a.download = `${answer.title || '结果'}.csv`; a.click(); URL.revokeObjectURL(a.href); }
  else if (d.act) { const [k, v] = d.act.split(':'); if (k === 'see') return go(v); if (k !== 'delete') b.disabled = true; try { await act[k](b); } catch (err) { toast(err.message); } b.disabled = false; }
});
document.addEventListener('submit', async (e) => {
  e.preventDefault(); const f = e.target;
  try {
    if (f.dataset.rename !== undefined) { const i = $('input', f); i.onblur = null; D.refs = (await api('/api/admin/do', { what: 'name', key: f.dataset.rename, text: i.value })).refs; render(); }
    else if (f.dataset.ask !== undefined) { const q = f.q.value.trim(); if (q) query({ q }, { q }); }
    else if (f.dataset.find !== undefined && f.q.value.trim()) { const { no } = await api('/api/admin/do', { what: 'find', text: f.q.value }); no ? go(`people/${no}`) : toast(no === 0 ? '这是你自己的' : '没有用这个邮箱的账号'); }
  } catch (err) { toast(err.message); }
});
const tipAt = (e, x, y) => { const el = $('#tip'), t = e?.dataset.tip; if (!t) { el.hidden = true; return; } el.innerHTML = t; el.hidden = false; const r = el.getBoundingClientRect(); el.style.left = `${Math.max(8, Math.min(x + 14, innerWidth - r.width - 8))}px`; el.style.top = `${y - r.height - 12 < 8 ? y + 18 : y - r.height - 12}px`; };
document.addEventListener('pointermove', (e) => tipAt(e.target.closest?.('[data-tip]'), e.clientX, e.clientY));
document.addEventListener('pointerleave', () => tipAt());
$('#main').addEventListener('scroll', () => tipAt(), { passive: true });
document.addEventListener('keydown', (e) => { if (e.key === 'Escape') { if (document.activeElement?.closest('[data-rename]')) return render(); if (only || src !== null) { only = src = null; render(); } else if (here()[1]) go('people'); } });
addEventListener('hashchange', render);
let rz; addEventListener('resize', () => { clearTimeout(rz); rz = setTimeout(render, 80); });
document.addEventListener('visibilitychange', () => { if (!document.hidden && D && Date.now() / 1000 - D.now > 300 && !answer?.busy) load().catch(() => {}); });
load().catch((e) => { if (e.message !== 'login') $('#main').innerHTML = `<p class="none">${esc(e.message)}。<button class="btn" onclick="location.reload()">再试一次</button></p>`; });

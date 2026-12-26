'use strict';
/* Who is listening: somebody new, somebody whose songs are being read in, and what a listener may change.
   Loaded before player.js, whose helpers these pages use when they are drawn. */
const ME = () => DB?.me || {}, guest = () => !!ME().sample, ways = () => ME().ways || {}, appName = (a) => (a === 'qq' ? t('QQ 音乐') : t('网易云音乐'));
const ENOUGH = 20;   // likes it takes to tell apart the kinds of music somebody listens to (server.MIN_LIKES)
let noYT = false, bringing = '', bringBad = '', how = false;

/* ---------- somebody new ---------- */
const G_LOGO = '<svg class="g" viewBox="0 0 48 48" aria-hidden="true"><path fill="#EA4335" d="M24 9.5c3.5 0 6.6 1.2 9.1 3.6l6.8-6.8C35.8 2.4 30.3 0 24 0 14.6 0 6.6 5.4 2.7 13.3l7.9 6.2C12.5 13.6 17.8 9.5 24 9.5z"/><path fill="#4285F4" d="M46.1 24.5c0-1.6-.1-3.1-.4-4.5H24v9h12.4c-.5 2.9-2.2 5.3-4.6 6.9l7.4 5.8c4.3-4 6.9-9.9 6.9-17.2z"/><path fill="#FBBC05" d="M10.5 28.5c-.5-1.4-.8-2.9-.8-4.5s.3-3.1.8-4.5l-7.9-6.2C1 16.6 0 20.2 0 24s1 7.4 2.7 10.7l7.8-6.2z"/><path fill="#34A853" d="M24 48c6.5 0 11.9-2.1 15.9-5.8l-7.4-5.8c-2.1 1.4-4.8 2.3-8.5 2.3-6.2 0-11.5-4.1-13.4-9.9l-7.9 6.2C6.6 42.6 14.6 48 24 48z"/></svg>';
const HOW = () => [[t('网易云音乐'), [t('在「我的」里点开「我喜欢的音乐」'), t('点分享，选「复制链接」')]], [t('QQ 音乐'), [t('在「我的」里点头像，进入个人主页'), t('点右上角「···」，再点分享，选「复制链接」')]]];
// the box for a list: on a network without YouTube nothing here can play, and what is left is the record Claude draws
function bringHTML() {
  const card = noYT && guest();
  return `<form class="bring" id="bring" autocomplete="off"><input name="link" type="text" inputmode="url" enterkeyhint="go" spellcheck="false" placeholder="${t('贴一份网易云或 QQ 音乐的歌单链接')}" aria-label="${t('网易云或 QQ 音乐的歌单链接')}" value="${esc(bringing)}"><button class="btn pri" ${bringHTML.busy ? 'disabled' : ''}>${bringHTML.busy ? t('正在读…') : card ? t('锐评一下') : t('开始听')}</button></form>
    ${bringBad ? `<p class="bad" role="alert">${esc(bringBad)}</p>` : ''}
    <p class="fine"><button class="lnk" data-how aria-expanded="${how}">${t('链接在哪里复制')}</button></p>
    ${how ? `<dl class="how">${HOW().map(([a, xs]) => `<dt>${a}</dt><dd>${xs.join(LANG === 'en' ? ', then ' : '，')}</dd>`).join('')}<dt>${t('别的歌单')}</dt><dd>${t('任何一份公开的歌单也可以')}</dd></dl>` : ''}`;
}
const ytWay = (pri) => (ways().youtube && !ME().google?.connected ? `<a class="btn ${pri ? 'pri' : ''}" href="#/youtube">${G_LOGO}${t('用 YouTube Music 里的喜欢')}</a>` : '');
const pickWay = (pri) => `<a class="btn ${pri ? 'pri' : ''}" href="#/start">${I.heart}${t('直接挑几首歌')}</a>`;
const CLAUDE = () => `<p class="fine">${t('歌名、歌手和喜欢的时间会发给 Anthropic 的 Claude 来挑歌。')} <a class="lnk" href="/privacy">${t('知音怎么用你的数据')}</a></p>`;
// a reader of simplified Chinese most likely keeps their songs in NetEase or QQ Music, others in YouTube Music
function waysHTML(pick = true) {
  if (!ways().open && guest()) return `<p class="sub">${t('现在只能通过朋友的邀请加入')}</p>`;
  const zh = LANG === 'zh-Hans', yt = ytWay(!zh), others = noYT ? '' : `<div class="acts">${yt}${pick ? pickWay(!zh && !yt) : ''}</div>`;
  return `<div class="ways" id="ways">${zh ? bringHTML() + others : others + bringHTML()}${CLAUDE()}</div>`;
}
function door() {
  const songs = songsToday(), n = phone.matches ? 6 : 10;
  return { cls: 'door', html: `<div class="top"><h1>${t('从你喜欢过的歌开始')}</h1><button class="acct" data-acct aria-label="${t('账号')}">${I.me}</button></div>
    <p class="sub">${t('每天给你排一张歌单：有你喜欢的，也有你没听过、多半会喜欢的。')}</p>${waysHTML()}
    ${noYT ? `<p class="none">${t('你的网络打不开 YouTube，歌放不出来。贴上歌单，Claude 还是可以锐评一句，再把它画成一张唱片。')}</p>`
      : `<p class="aside"><a class="lnk" href="/card">${t('只想让 Claude 锐评一下歌单')}</a></p>${sec(t('先听听一位示例听众的今天'), rows(songs.slice(0, n), { two: 1, from: 'station', all: songs, r: 5 }), `<div class="more">${btn('data-play', t('播放'), I.play, 0)}</div>`)}${songs.length > n ? `<p class="rest"><a href="#/today">${t('全部 {n} 首', { n: songs.length })}</a></p>` : ''}`}` };
}
async function bring(form) {
  const link = form.link.value.trim(); bringing = link; bringBad = '';
  if (!link) return form.link.focus();
  if (noYT && guest()) { location.href = `/card?ne=${encodeURIComponent(link)}`; return; }
  bringHTML.busy = 1; redraw();
  try { await api(guest() ? 'card/follow' : 'netease', null, { link }); bringing = ''; bringHTML.busy = 0; if (guest()) location.href = '/'; else { await renew(true); location.hash = '#/'; } } catch (e) { bringHTML.busy = 0; bringBad = e.message || t('没有连上，稍后再试'); redraw(); }
}
const redraw = () => { const w = $('#ways'); if (w) { w.outerHTML = waysHTML(!here.startsWith('start')); if (!bringHTML.busy) $('#bring input')?.focus({ preventScroll: true }); } else if ($('#bring')) go(); };

/* Google's own page warns about an app it hasn't finished reviewing: said here first */
function youtube() {
  return { cls: 'narrow', html: `<h1>${t('连上 YouTube Music')}</h1><p class="sub">${t('知音会读你点过的赞，从里面认出歌来。')}</p>
    ${ME().google?.verified ? '' : `<p class="sub">${t('Google 会先提示「尚未验证此应用」，因为知音还在 Google 的审核中：点「高级」，再点「转至…（不安全）」；下一页记得勾上 YouTube。')}</p>`}
    <div class="acts"><a class="btn pri" href="/auth/google/start?mode=${guest() ? 'join' : 'connect'}">${G_LOGO}${t('用 Google 继续')}</a></div>${CLAUDE()}` };
}

/* An account made without signing up: it lives in this browser until it is tied to something */
async function begin() { return guest() ? (begin.on ||= make().finally(() => { begin.on = null; })) : true; }   // two quick hearts, one account
async function make() {
  if (!ways().open) { toast(t('现在只能通过朋友的邀请加入')); return false; }
  try { UID = root.dataset.uid = (await api('start', null, {})).uid || ''; DB.me = { ...ME(), sample: false, uid: UID, status: 'new' }; return true; } catch (e) { toast(e.message || t('没有连上，稍后再试')); return false; }
}

/* ---------- picking a few songs to begin with ---------- */
const NAMES = { 'zh-Hans': ['周杰伦', '陈奕迅', '王菲', '孙燕姿', '林俊杰', '陶喆', '毛不易', 'Taylor Swift'], 'zh-Hant': ['張國榮', '陳奕迅', '王菲', '林憶蓮', '方大同', '五月天', '盧廣仲', 'Taylor Swift'], en: ['Taylor Swift', 'The Weeknd', 'Frank Ocean', 'Adele', 'Fujii Kaze', 'IU', 'Radiohead', 'Norah Jones'] };
const names = () => `<div class="chips">${NAMES[LANG].map((x) => `<button class="chip" data-name="${esc(x)}">${esc(x)}</button>`).join('')}</div>`;
let pq = '', pN = 0, pT, seed = null;
function start() {
  return { cls: 'start', html: `<h1>${t('挑几首你喜欢的歌')}</h1><p class="sub" id="pn"></p>
    <label class="big" style="margin-top:20px">${I.find}<input id="pick" value="${esc(pq)}" placeholder="${t('歌名或者歌手')}" autocomplete="off" spellcheck="false" enterkeyhint="search"></label>
    <div id="hits"></div>${ME().status === 'new' || !mine.length ? `<section class="sec" id="other"><header><h2>${t('或者把喜欢过的歌带过来')}</h2></header>${waysHTML(false)}</section>` : ''}`, after: () => { if (!phone.matches) $('#pick').focus(); picks(pq); } };
}
function told() {
  const n = mine.length, e = $('#pn'); if (!e) return;
  e.innerHTML = !n ? t('点歌名右边的心。一首就能开始，挑得越多，排得越准。') : `${t('挑了 {n} 首。', { n })}${n >= ENOUGH ? '' : (LANG === 'en' ? ' ' : '') + t('满 {m} 首，知音会分出你听的几种音乐，每周再为每一种挑新歌。', { m: ENOUGH })} <a class="lnk" href="#/">${t('去听今天的歌单')}</a>`;
}
async function picks(q) {
  q = q.trim(); told(); const n = ++pN, box = $('#hits'); clearTimeout(pT);
  const show = (h, songs) => { lists = []; box.innerHTML = songs.length ? sec(h, rows(songs, { wide: 1, from: 'find' })) : ''; mark(); };
  if (!q) {
    const s = seed || mine[0];
    if (!s) { box.innerHTML = names(); return; }
    const r = await api('near', { vid: s.v }).catch(() => ({ songs: [] }));
    if (n === pN && $('#pick')) show(t('和你挑的歌相近的'), r.songs.map(take).filter((x) => !liked(x) && !out(x)).slice(0, 16));
    return;
  }
  pT = setTimeout(async () => {
    const r = await api('catalog/search', { q }).catch(() => null); if (n !== pN || !$('#pick')) return;
    if (!r) { box.innerHTML = `<p class="none">${t('没有连上，稍后再试')}</p>`; return; }
    const all = r.songs.map(take);
    if (r.artists.length && fold(r.artists[0].name) === fold(q)) { const a = await api('catalog/artist', { id: r.artists[0].id }).catch(() => null); if (n !== pN) return; if (a?.songs.length) return show(esc(a.name), a.songs.map(take).slice(0, 40)); }
    if (all.length) show(t('找到的歌'), all); else box.innerHTML = `<p class="none">${t('没有找到。换个写法，或者只写歌手名试试。')}</p>`;
  }, 260);
}

// what they just picked brings songs near it to the end of the list, which never moves under their finger
async function grow(s) {
  told(); if (!s) return; seed = s; if (pq.trim()) return;
  const l = lists[0], box = $('#hits .rows'); if (!l || !box) return picks('');
  const r = await api('near', { vid: s.v, skip: l.map((x) => x.v).join(',') }).catch(() => null); if (!r || lists[0] !== l || !box.isConnected) return;
  const more = r.songs.map(take).filter((x) => !liked(x) && !out(x) && !l.includes(x)).slice(0, 8), k = l.length;
  l.push(...more); box.insertAdjacentHTML('beforeend', more.map((x, i) => row(x, k + i, { wide: 1 })).join('')); mark();
}

/* ---------- where a first run has got to, said in one line on Today ---------- */
function stateLine() {
  const m = ME(), g = m.google || {}, p = m.progress, line = (s, act = '', bar) => `<div class="state">${bar == null ? '' : `<i style="--p:${bar}"></i>`}<p>${s}${act}</p></div>`;
  if (g.error === 'revoked') return line(t('YouTube 的连接断了，你在那边新点的喜欢读不到。'), `<a class="lnk" href="/auth/google/start">${t('重新连接')}</a>`);
  if (m.setup_issue === 'nochannel') return line(t('这个 Google 账号还没有 YouTube 频道，所以读不到喜欢。在 YouTube 上用它点一个赞就会有，之后回来再试。'), `<button class="lnk" data-retry>${t('再试一次')}</button>`);
  if (m.setup_issue === 'nolikes') return line(t('你的 YouTube 里没有点过赞的歌。'), `<a class="lnk" href="#/start">${t('在这里挑几首')}</a>`);
  if (m.waiting) return line(esc(m.waiting));
  if (m.status === 'importing') return line(p ? t('正在认出你的歌，{d} / {n}。认出来的已经可以听了。', { d: p[0], n: p[1] }) : t('正在读你喜欢过的歌'), '', p ? p[0] / p[1] : 0);
  if (m.status === 'building') return line(t('正在分出你听的几种音乐。几分钟后，今天的歌单会按它们重新排一遍。'));
  if (m.remake) return line(t('新歌单的几种音乐还在排队做，做好之前先听原来的。'));
  if (m.status === 'thin' && mine.length) return line(t('喜欢的歌满 {m} 首，知音会分出你听的几种音乐，每周再为每一种挑新歌。现在有 {n} 首。', { m: ENOUGH, n: mine.length }), `<a class="lnk" href="#/start">${t('再挑几首')}</a>`);
  return '';
}
const busy = () => ME().waiting || ['importing', 'building'].includes(ME().status);
// while it runs the page fills in as songs are found, without taking anybody away from what they are looking at
async function watch() {
  if (watch.on) return; watch.on = 1; let had = ME().progress?.[0] || 0, st = ME().status, k = 0;
  while (busy() || (k && k < 2)) {
    await new Promise((r) => setTimeout(r, document.visibilityState === 'visible' ? 2500 : 15000));
    const r = await api('me').catch(() => null); if (!r) continue;
    const now = r.me.progress?.[0] || 0, moved = r.me.status !== st, more = now >= had + (had < 50 ? 8 : 50) || (now < had && now);
    DB.me = r.me; if (moved || more) { had = now; st = r.me.status; await renew(true); } else { const e = $('.state'); if (e) e.outerHTML = stateLine(); }
    k = busy() ? 1 : k + 1;
  }
  watch.on = 0;
}

/* ---------- settings: only what a listener changes ---------- */
let link1 = '', invited = null, sure = '';
const setRow = (h, small, act = '', more = '') => `<li><div><b>${h}</b>${small ? `<small>${small}</small>` : ''}${more}</div>${act}</li>`;
function settings() {
  const m = ME(), g = m.google || {}, ne = m.netease, ls = m.last_sync || {}, sy = m.sync || {}, li = [], ac = [], other = m.elsewhere ? (LANG === 'en' ? ' ' : '') + t('连上以后，别的设备要用 Google 重新登录。') : '';
  if (ne) li.push(setRow(appName(ne.app), [ne.n ? t('{n} 首喜欢', { n: ne.n }) : t('正在读'), ne.unmatched ? t('{n} 首在 YouTube Music 上找不到', { n: ne.unmatched }) : '', t('新点的喜欢会自动加进来')].filter(Boolean).join(LANG === 'en' ? ', ' : '，'), `<button class="tb" data-set="drop">${sure === 'drop' ? t('再点一次，这些歌就移走') : t('不再用这份')}</button>`));
  if (g.connected && g.error !== 'revoked') {
    li.push(setRow('YouTube Music', [esc(g.email || ''), t('新点的喜欢会自动加进来')].filter(Boolean).join(LANG === 'en' ? ', ' : '，'), `<button class="tb" data-set="unlink">${sure === 'unlink' ? t('再点一次就断开') : t('断开')}</button>`));
    li.push(setRow(t('同步喜欢'), t('在这里点的喜欢，也加到 YouTube Music') + (!m.writes_back ? (LANG === 'en' ? '. ' : '。') + t('打开时 Google 会再问你一次') : sy.pending ? (LANG === 'en' ? '. ' : '。') + t('还有 {n} 首没写过去，会自己接着写', { n: sy.pending }) : ''), `<button class="sw" role="switch" data-set="write" aria-checked="${!!m.sync_likes}" aria-label="${t('同步喜欢')}"></button>`));
  } else if (g.configured) li.push(setRow('YouTube Music', g.error === 'revoked' ? t('连接断了') : g.room ? t('读你点过的赞') + (other && `${LANG === 'en' ? '. ' : '。'}${other}`) : t('知音还在 Google 的审核中，通过之后就能连'), g.error === 'revoked' || g.connected ? `<a class="tb" href="/auth/google/start">${t('重新连接')}</a>` : g.room ? `<a class="tb" href="#/youtube">${t('连接')}</a>` : ''));
  li.push(setRow(ne ? t('换一份网易云或 QQ 音乐的歌单') : t('网易云或 QQ 音乐的歌单'), '', '', bringHTML()));
  li.push(setRow(t('播放记录和收藏的歌单'), t('常听的、收藏过的不会再当新歌推荐'), `<a class="tb" href="/ear">${t('去添加')}</a>`));
  if (m.auth) {
    if (g.signed) ac.push(setRow(t('在别的设备上听'), t('用 {e} 登录，就是这个账号', { e: esc(g.email || 'Google') })));
    else {
      if (g.configured) ac.push(setRow(t('用 Google 登录'), t('现在这个账号只在这个浏览器里。连上 Google，换设备、清了浏览器也回得来。') + other, `<a class="tb" href="/auth/google/start?mode=keep">${t('连上')}</a>`));
      ac.push(setRow(t('在别的设备上听'), t('做一个 14 天内有效的登录链接，发给自己'), `<button class="tb" data-set="device">${t('做一个')}</button>`, link1 ? `<span class="link"><input readonly value="${esc(link1)}" aria-label="${t('链接')}"><button class="tb" data-set="copy">${t('复制')}</button></span>` : ''));
    }
    // a server that isn't open to everybody: its owner lets people in one by one
    if (m.owner && !ways().open) ac.push(setRow(t('邀请朋友'), '', '', `<form class="link" id="invite"><input name="who" maxlength="20" required placeholder="${t('朋友的名字')}" aria-label="${t('朋友的名字')}"><button class="tb">${t('做一个链接')}</button></form>${invited ? `<span class="link"><input readonly value="${esc(invited.url)}" aria-label="${t('链接')}"><button class="tb" data-set="copy">${t('复制')}</button></span><small>${t('把链接发给{name}，{n} 天内有效', { name: esc(invited.name), n: invited.days })}</small>` : ''}`));
    ac.push(setRow(t('退出登录'), g.signed ? '' : t('没有连 Google 的账号，退出后只能用登录链接回来'), `<button class="tb" data-set="out">${sure === 'out' ? t('再点一次就退出') : t('退出')}</button>`));
    if (!m.owner) ac.push(setRow(t('删除账号'), t('喜欢、歌单和播放记录都会删掉，找不回来'), `<button class="tb danger" data-set="delete">${sure === 'delete' ? t('再点一次就删除') : t('删除')}</button>`));
  }
  const lang = `<div class="chips">${Object.entries(LANGS).map(([k, n]) => `<button class="chip ${k === (m.lang_to || LANG) ? 'on' : ''}" lang="${k}" data-lang="${k}">${n}</button>`).join('')}</div>${m.lang_to ? `<p class="fine">${t('正在准备{lang}版，好了会自动换过去', { lang: LANGS[m.lang_to] })}</p>` : ''}`;
  return { cls: 'narrow set', html: `<h1>${t('设置')}</h1>${sec(t('你的歌从哪里来'), `<ul>${li.join('')}</ul>`)}${sec(t('推荐'), `<ul>${setRow(t('不再推荐的歌和歌手'), '', `<a class="tb" href="#/hidden">${t('看看')}</a>`)}</ul>`)}${sec(t('语言'), lang)}${ac.length ? sec(t('账号'), `<ul>${ac.join('')}</ul>`) : ''}
    <p class="fine"><a class="lnk" href="/privacy">${t('知音怎么用你的数据')}</a> <a class="lnk" href="/about">${t('知音是什么')}</a></p>` };
}
const twice = (k) => { if (sure === k) { sure = ''; return true; } sure = k; go(); clearTimeout(twice.t); twice.t = setTimeout(() => { sure = ''; if (here === 'settings') go(); }, 5000); return false; };
const setting = {
  async drop() { if (!twice('drop')) return; await api('netease/drop', null, {}); await renew(true); go(); },
  async unlink() { if (!twice('unlink')) return; await api('account/disconnect', null, {}); await renew(true); go(); },
  async write() { const r = await api('account/sync-likes', null, { on: !ME().sync_likes }); if (r.grant) { location.href = r.grant; return; } DB.me = r; go(); },
  async device() { link1 = (await api('account/device', null, {})).url; go(); },
  async copy(b) { await navigator.clipboard.writeText(b.previousElementSibling.value).catch(() => { b.previousElementSibling.select(); }); toast(t('已复制')); },
  async out() { if (!ME().google?.signed && !twice('out')) return; await fetch('/auth/logout', { method: 'POST' }); forget(); location.href = '/'; },
  async delete() { if (!twice('delete')) return; await api('account/delete', null, {}); forget(); location.href = '/'; },
};
async function inviteOne(f) {
  const name = f.who.value.trim(); if (!name) return;
  try { invited = { name, ...await api('invite', null, { name }) }; go(); } catch (x) { toast(x.message || t('没有连上，稍后再试')); }
}
const forget = () => { for (const k of ['shelf', 'q']) try { localStorage.removeItem(`zyp:${k}`); } catch { /* private */ } };
// text Claude wrote is put into the new language first, and then the whole page turns over at once
async function setLang(k) {
  if (guest()) { location.href = `/lang?to=${k}&back=${encodeURIComponent(`/${location.hash}`)}`; return; }
  if (k === (ME().lang_to || LANG)) return;
  const r = await api('account/lang', null, { lang: k }); DB.me = r.me; if (here === 'settings') go();
  for (let n = 0; n < 90 && ME().lang === LANG && ME().lang_to; n++) { await new Promise((x) => setTimeout(x, 2000)); const m = await api('me').catch(() => null); if (m) DB.me = m.me; }
  if (ME().lang !== LANG) location.reload();
}

/* ---------- their own words for one kind of music: its picks follow them ---------- */
const noteHTML = (l) => (guest() ? '' : `<div id="note">${l.o ? `<p class="fine">${t('你说过：{s}', { s: esc(l.o) })}<button class="lnk" data-note="${l.k}">${t('改一下')}</button></p>` : `<p class="fine"><button class="lnk" data-note="${l.k}">${t('想多听什么、少听什么')}</button></p>`}</div>`);
const noteForm = (l) => `<form class="bring" id="nf" data-k="${l.k}"><textarea name="note" rows="2" maxlength="300" placeholder="${t('比如：少点 trap 鼓点，多点九十年代的')}">${esc(l.o || '')}</textarea><button class="btn">${t('保存')}</button></form>`;
async function saveNote(f) {
  const l = DB.lanes.find((x) => x.k === f.dataset.k), note = f.note.value.trim(); f.querySelector('button').disabled = true;
  try { await api('settings/lane', null, { key: l.k, note }); } catch { f.querySelector('button').disabled = false; return toast(t('没有连上，稍后再试')); }
  const same = (l.o || '') === note; l.o = note; if (here === `kind/${l.k}`) $('#note').outerHTML = noteHTML(l); if (same) return;
  const now = await api('refresh', null, { lanes: [l.k] }).then(() => 1, () => 0); toast(now ? t('记下了，几分钟后换上照这句话挑的歌') : t('记下了，下次挑歌会照着来'));
  for (let n = 0; now && n < 150; n++) { await new Promise((r) => setTimeout(r, 4000)); const r = await api('jobs').catch(() => null); if (r && !r.refresh?.running) { await stockAgain(l.k); break; } }
}
const stockAgain = async (k) => { await refill().catch(() => {}); if (here === `kind/${k}`) go(); };

/* ---------- what they turned away ---------- */
async function hiddenPage() {
  const r = await api('hidden'), one = (s, act) => `<div class="row plainrow" data-v="${s.v}" data-i="0">${cover(s)}</span><div style="min-width:0"><div class="t">${title(s)}</div><div class="a">${who(s)}</div></div><button class="tb" data-back="${s.v}" data-act="${act}">${t('放回来')}</button></div>`;
  for (const s of [...r.songs, ...r.resting]) take(s);
  const part = (h, songs, act) => (songs.length ? sec(h, block(songs, songs.map((s) => one(s, act)).join(''), 'class="rows"')) : '');
  return { cls: 'narrow', html: `<h1>${t('不再推荐的')}</h1>${r.songs.length + r.artists.length + r.resting.length ? '' : `<p class="sub">${t('还没有。听到不想听的，点播放器左边的叉，它就会在这里。')}</p>`}
    ${r.artists.length ? sec(t('歌手'), `<div class="rows">${r.artists.map((a) => `<div class="row plainrow"><span></span><div style="min-width:0"><div class="t"><a href="#/artist/${esc(a.id) || `~${encodeURIComponent(a.name)}`}">${esc(a.name)}</a></div></div><button class="tb" data-back="${a.v}" data-act="undo">${t('放回来')}</button></div>`).join('')}</div>`) : ''}
    ${part(t('歌'), r.songs, 'undo')}${part(t('你喜欢的，先歇一阵'), r.resting, 'rest')}` };
}
async function putBack(b) {
  const v = b.dataset.back; b.disabled = true;
  try { await (b.dataset.act === 'rest' ? api('mine/hush', null, { vid: v, days: 0 }) : api('feedback', null, { vid: v, action: 'undo' })); } catch { b.disabled = false; toast(t('没有连上，稍后再试')); return; }
  hidden.delete(v); b.closest('.row').remove();
}
function noArtist(s) {
  const [n, id] = s.a[0], theirs = [...M.values()].filter((x) => !liked(x) && x.a.some((a) => a[0] === n)), now = cur();
  tell('feedback', { ...word(s, 'dislike'), scope: 'artist' }, () => theirs.forEach((x) => hidden.delete(x.v)));
  theirs.forEach((x) => hidden.add(x.v)); if (Q.list.length) { Q.list = Q.list.filter((x) => x === now || !out(x)); Q.i = Math.max(0, Q.list.indexOf(now)); under(); }
  toast(t('不再推荐 {a} 的歌', { a: n }), [t('撤销'), () => { theirs.forEach((x) => hidden.delete(x.v)); tell('feedback', word(s, 'undo'), () => {}); }]);
}

/* what came of a trip to Google */
function fromGoogle() {
  const q = new URLSearchParams(location.search), g = q.get('google'); if (!g) return;
  history.replaceState(null, '', location.pathname + location.hash);
  const m = { cancelled: t('没有连接，可以再试一次'), noscope: t('Google 那一步没有勾上 YouTube，读不到你的喜欢。可以再连一次，或者直接挑几首歌'), taken: t('这个 Google 账号连着你的另一个知音账号。想回到那边，先在设置里退出，再用 Google 登录'), back: t('回到你原来的账号了，刚才点的喜欢也带过来了'), stale: t('等太久了，再连一次'), kept: t('连上了。以后在哪里都能用这个 Google 账号登录') }[g];
  if (m) setTimeout(() => toast(m, null, 7000), 400);
}
const guestMenu = () => [ways().google && { t: t('登录'), href: '/auth/google/start?mode=login' }, { t: t('知音是什么'), href: '/about' }, { t: t('知音怎么用你的数据'), href: '/privacy' }, '-',
  ...Object.entries(LANGS).map(([k, n]) => ({ t: n, on: k === LANG, do: () => setLang(k) }))];

import asyncio
import base64
import contextlib
import contextvars
import datetime as dt
import functools
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import shutil
import sqlite3
import threading
import time
import traceback
import weakref
from contextlib import asynccontextmanager
from typing import Annotated, Literal
from html import escape
from urllib.parse import quote, urlsplit
from zoneinfo import ZoneInfo

import httpx
import segno
from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, RedirectResponse, Response
from starlette.concurrency import run_in_threadpool
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from . import (accounts, admin, ask, audio, candidates, cards, daily, ear, edition, google, i18n, library, llm, lyrics, netease, profile,
               quality, rotation, settings, shelf, signals, store, where, ytm)
from .text import display_title, fold, is_version

WEB = store.ROOT / "web"
# On the server every request needs a session; on the Mac everything is the owner's, as before accounts.
AUTH = os.environ.get("ZHIYIN_AUTH") == "1"
WORKER_TOKEN = os.environ.get("ZHIYIN_WORKER_TOKEN", "")
MIN_LIKES = 20          # fewer liked songs than this can't define listening lanes yet: the rest of the app works from one
LIKE_SYNC_H = 6
# Anybody may join. The one wall is Google's: while it hasn't verified the app, 100 people in the project's lifetime can
# let it read their YouTube. This many places are given out; past them (and with a NetEase or QQ Music list, or a few
# songs picked here, at any time) people come in just the same. 0 keeps the server invite-only.
SEATS = int(os.environ.get("ZHIYIN_SEATS", 0))
VERIFIED = os.environ.get("ZHIYIN_GOOGLE_VERIFIED") == "1"
SAMPLE_DIR = store.ROOT / "demo"
SAMPLE_GETS = ("/api/home", "/api/near", "/api/state", "/api/mine", "/api/ear", "/api/jobs", "/api/img", "/api/more", "/api/lyrics",
               "/api/catalog/search", "/api/catalog/fold", "/api/catalog/artist", "/api/catalog/album")
# Signed-out visitors reach YouTube and the lyrics sites through the server's one address, which every listener shares.
# What isn't cached is counted per ten minutes: (for one address, for all visitors together). The first is more than
# anybody listening gets through, the second is most of what YouTube Music is asked at all (ytm.RATE). A listener has
# twice a visitor's share, and all the listeners behind one address five times.
SAMPLE_FETCHES = {"img": (1500, 10000), "lyrics": (200, 2000), "more": (100, 600), "near": (100, 600), "search": (200, 1200),
                  "artist": (100, 600), "album": (150, 900)}
# Of those, how many are looked up at once: for one listener or visitor, for one address. The next ones wait their turn
# without holding a thread, so somebody asking for fifty things at a time only makes themselves wait.
AT_ONCE, AT_ONCE_ADDRESS = 4, 12
# A QQ Music card's covers pass through uncached, one per album: each visitor's record gets its own allowance
PASS_PER_IP = 3000


_rates: dict[str, dict[str, list[float]]] = {}


def _within(what: str, who: str, most: int, span: float) -> bool:
    """Counts one more of `what` by `who`; False once there were `most` within `span` seconds. These stand between the
    server and a script: set each far past anything a person does, remembering that a school or a phone network can
    put hundreds of people behind one address."""
    now, seen = time.time(), _rates.setdefault(what, {})
    if len(seen) > 5000:   # forget addresses gone quiet
        for k in [k for k, v in seen.items() if not v or now - v[-1] > span]:
            seen.pop(k, None)
    mine = seen[who] = [t for t in seen.get(who, []) if now - t < span]
    if len(mine) >= most:
        return False
    mine.append(now)
    return True


def _ip(request: Request) -> str:
    host = request.client.host if request.client else ""
    if ":" in host:   # a household has a whole IPv6 network to itself, and each phone in it many addresses
        with contextlib.suppress(ValueError):
            ip = ipaddress.IPv6Address(host.split("%")[0])
            return str(ip.ipv4_mapped or ipaddress.ip_network(f"{ip}/64", strict=False))
    return host


_turns: "weakref.WeakValueDictionary[str, asyncio.Semaphore]" = weakref.WeakValueDictionary()


@asynccontextmanager
async def _in_turn(*who: tuple[str, int]):
    """A few at once for each of `who`; they are let go of when nobody waits on them."""
    sems = []
    for k, n in who:
        if (s := _turns.get(k)) is None:
            s = _turns[k] = asyncio.Semaphore(n)
        sems.append(s)
    async with contextlib.AsyncExitStack() as stack:
        for s in sems:
            await stack.enter_async_context(s)
        yield


def _fetches(path: str, q) -> str | None:
    """What this request would have to look up elsewhere, or None when the answer is at hand."""
    kind = path.rsplit("/", 1)[1]
    if path not in SAMPLE_GETS or kind not in SAMPLE_FETCHES:
        return None
    if kind == "img" and ytm.cover_cached(q.get("u", "")):
        return None
    if kind == "lyrics" and q.get("t") and re.fullmatch(VID, q.get("vid", "")) and lyrics.cached(q["vid"]):
        return None
    if (kind == "search" and ytm.cached("search", f"songs:{q.get('q', '').strip()}") is not None
            or kind == "artist" and ytm.cached("artistall", q.get("id", "")) or kind == "album" and ytm.cached("album", q.get("id", ""))):
        return None
    return "pass" if kind == "img" and ytm.passed(q.get("u", "")) else kind


def _may_fetch(kind: str, ip: str, uid: str | None = None) -> bool:
    if kind == "pass":
        return _within("pass", ip, PASS_PER_IP, 600)
    one, everybody = SAMPLE_FETCHES[kind]
    if uid == store.OWNER:
        return True
    if uid:
        return _within(kind, uid, 2 * one, 600) and _within(f"{kind}@", ip, 5 * one, 600)
    return _within(kind, ip, one, 600) and _within(kind, "*", everybody, 600)


def _install_sample() -> bool:
    """The sample listener ships in demo/: English at the top, its Chinese rewrite in demo/zh-Hans."""
    if not (SAMPLE_DIR / "profile.json").exists():
        return False
    for uid, src in ((store.SAMPLE, SAMPLE_DIR), (store.SAMPLE_ZH, SAMPLE_DIR / "zh-Hans")):
        d = store.USERS / uid
        d.mkdir(parents=True, exist_ok=True)
        for f in ("library.json", "tags.json", "profile.json", "edition.json", "ident.json"):
            p = src / f if (src / f).exists() else SAMPLE_DIR / f
            (d / f).write_bytes(p.read_bytes())
    return True


SAMPLE_ON = [False]


def _behind(fn):
    ytm.behind.set(True)
    fn()


@asynccontextmanager
async def _lifespan(_app):
    i18n.migrate()
    SAMPLE_ON[0] = AUTH and _install_sample()
    for fn in (_scheduler, _outbox_loop):
        threading.Thread(target=_behind, args=(fn,), daemon=True).start()
    yield


app = FastAPI(lifespan=_lifespan)
app.mount("/static", StaticFiles(directory=WEB), name="static")

OPEN = ("/login", "/privacy", "/about", "/lang", "/i/", "/auth/google/", "/auth/app", "/healthz", "/static/", "/api/worker/", "/c/",
        "/api/card/", "/api/start", "/api/queue-link", "/player")
# A YouTube video id. It names cache files, so nothing else gets through.
VID = r"^[A-Za-z0-9_-]{1,64}$"
Vid = Annotated[str, Field(pattern=VID)]


def _same_site(request: Request) -> bool:
    if site := request.headers.get("sec-fetch-site"):
        return site in ("same-origin", "none")
    origin = request.headers.get("origin")   # browsers from before that header still say where a form was sent from
    return not origin or origin.split("://")[-1] in (request.headers.get("host"), google.public_url().split("://")[-1])


@app.middleware("http")
async def _who(request: Request, call_next):
    if request.url.path.startswith("/api/worker/") and not _worker_ok(request):
        return JSONResponse({"detail": "worker token"}, 403)   # before FastAPI reads a body
    if request.method != "GET" and not _same_site(request):
        # SameSite=Lax still sends the cookie from sibling subdomains of the same site
        return JSONResponse({"detail": "cross-site"}, 403)
    if not AUTH:
        return await call_next(request)
    uid = accounts.session_uid(request.cookies.get(accounts.COOKIE))
    if uid is None:
        if request.url.path.startswith(OPEN) or request.url.path == "/api/event":
            return await call_next(request)
        path = request.url.path
        if SAMPLE_ON[0] and request.method == "GET" and (path in ("/", "/card", "/ear") or path in SAMPLE_GETS):
            # Someone not signed in tries the app as the sample listener, read-only, in their browser's language.
            ip = _ip(request)
            if (what := await run_in_threadpool(_fetches, path, request.query_params)) and not _may_fetch(what, ip):
                return JSONResponse({"detail": "busy"}, 429)
            lang = i18n.from_request(request)
            tu = store._uid.set(store.SAMPLE if lang == "en" else store.SAMPLE_ZH)
            tl = i18n.reader.set(lang)
            try:
                ytm.whose.set(ip)
                if what:
                    async with _in_turn((ip, AT_ONCE_ADDRESS), ("visitors", 2 * AT_ONCE_ADDRESS)):
                        return await call_next(request)
                return await call_next(request)
            finally:
                store._uid.reset(tu)
                i18n.reader.reset(tl)
        if request.url.path.startswith("/api/"):
            return JSONResponse({"detail": i18n.tr("需要重新登录", i18n.from_request(request))}, 401)
        return RedirectResponse("/login", 303)
    # A page belongs to the account it was opened as. After signing in as someone else in another tab, the old tab
    # must not keep writing likes, plays or "不要" into the new account: its requests are refused and it reloads.
    page = request.headers.get("x-zhiyin-uid")
    if request.url.path.startswith("/api/") and (page != uid if page else request.method != "GET"):
        # a write without the header comes from a page loaded before this rule existed, which can't tell either
        return JSONResponse({"detail": "account-changed"}, 409)
    token = store._uid.set(uid)
    ytm.whose.set(_ip(request))
    try:
        if request.method == "GET" and (what := await run_in_threadpool(_fetches, request.url.path, request.query_params)):
            ip = _ip(request)
            if not _may_fetch(what, ip, uid):
                return JSONResponse({"detail": "busy"}, 429)
            async with _in_turn((uid, AT_ONCE), (ip, AT_ONCE_ADDRESS)):
                return await call_next(request)
        return await call_next(request)
    finally:
        store._uid.reset(token)


@app.exception_handler(Exception)
async def _broke(request: Request, e: Exception):
    route = request.scope.get("route")
    await run_in_threadpool(store.trouble, getattr(route, "path", "page"), e)
    return JSONResponse({"detail": "server"}, 500)


@app.get("/healthz")
async def healthz():   # answered without a worker thread, so it says the server is there also when all of them are busy
    return Response("zhiyin-ok", media_type="text/plain")


# ---------- background jobs: one slot per listener and kind ----------
# A request for songs must not wait behind the daily build. Builds (profile, edition) run one at a time across
# listeners, because each holds Claude processes and the server has little memory.
_jobs: dict[tuple[str, str], dict] = {}
_job_lock = threading.Lock()
# Listeners' stations are built side by side, a few at a time; the editor calls themselves are rationed in llm.
HEAVY_AT_ONCE = max(1, int(os.environ.get("ZHIYIN_HEAVY", 2)))
HEAVY = {"setup"}   # a first run; editions ration their own gathering in edition.GATHER
# First runs wait in the order they asked, and each one waiting is told its place and roughly how long.
_line: list[dict] = []
# Everything else, for all listeners together: what somebody asked for or is looking at, and what is made overnight
# (an edition can wait hours for its batch). Each holds a few threads, and the container has 256.
JOBS_AT_ONCE, SLOW_AT_ONCE = 12, 24
SLOW = {"refresh", "daily", "shelf"}
_rest: list[dict] = []
_slow: list[dict] = []
_line_lock = threading.RLock()
SETUP_SECS = 600   # until a first run on this server has been timed


def _enter(j: dict, uid: str) -> None:
    """A job waits as data and gets a thread when its turn comes, so a crowd waiting costs the server nothing."""
    with _line_lock:
        line, at = _line if j["kind"] in HEAVY else _slow if j["kind"] in SLOW else _rest, None
        if line is _line:
            # The first of every address goes before anybody's second: a script making accounts waits behind the others.
            j["from"] = accounts.prefs(uid).get("at") or uid
            nth = j["nth"] = sum(x.get("from") == j["from"] for x in line)
            at = next((i for i, x in enumerate(line) if x.get("wait") and x.get("nth", 0) > nth), None)
        elif j["kind"] == "ask":   # somebody is looking at the page for it
            at = next((i for i, x in enumerate(line) if x.get("wait") and x["kind"] != "ask"), None)
        line.insert(len(line) if at is None else at, j)
    _go_on()


def _go_on() -> None:
    with _line_lock:
        for line, room in ((_line, HEAVY_AT_ONCE), (_rest, JOBS_AT_ONCE), (_slow, SLOW_AT_ONCE)):
            for j in line[:room]:   # those running stand first
                if not j.get("wait"):
                    continue
                try:
                    threading.Thread(target=j["run"], daemon=True).start()
                except RuntimeError:   # no thread to be had now: it keeps its place, and the next to finish tries again
                    traceback.print_exc()
                    return
                j["wait"], j["started"] = False, time.time()


def _leave_line(j: dict) -> None:
    with _line_lock:
        for line in (_line, _rest, _slow):
            line[:] = [x for x in line if x is not j]
    _go_on()


def _waiting(j: dict) -> str:
    """What somebody waiting for their first run is told: their place, and roughly how long."""
    with _line_lock:
        ahead = next((i for i, x in enumerate(_line) if x is j), 0)   # by identity: two listeners' jobs can be equal dicts
    turns = ahead - HEAVY_AT_ONCE + 1   # first runs that must end before this one starts
    mins = max(1, round(turns * store.kv_get("setup_secs", SETUP_SECS) / HEAVY_AT_ONCE / 60))
    return i18n.tr("排队中：前面还有 {n} 位，大约 {m} 分钟后开始", n=ahead, m=mins)


EDITION_DAYS = 7   # a new edition a week (the owner's call, 2026-10-27), at FRESH_HOUR of that day
ACTIVE_DAYS = 14   # a listener away longer gets the next edition when they come back, not every week meanwhile
FRESH_HOUR = 5


def _start(kind: str, fn):
    uid = store.uid()
    with _job_lock:
        j = _jobs.get((uid, kind))
        if j and j["running"]:
            raise HTTPException(409, "busy")
        j = _jobs[(uid, kind)] = {"kind": kind, "running": True, "wait": True, "error": None, "result": None, "started": time.time(),
                                  "msg": "", "step": 0}

    def log(msg, step=None):
        j["msg"] = msg
        if step is not None:
            j["step"] = step

    def run():
        ytm.behind.set(kind != "ask")
        ytm.whose.set(uid)
        if kind != "retell":   # what it writes stays in one language if the listener switches meanwhile
            i18n.pin()
        try:
            if uid in accounts.deleted:
                return
            t0 = time.time()
            j["result"] = fn(log)
            if kind in HEAVY and (j["result"] or {}).get("songs", 0) >= MIN_LIKES:   # a too-thin library ends early: not a timing
                try:
                    s = store.kv_get("setup_secs", SETUP_SECS)
                    store.kv_set("setup_secs", round(s * 0.7 + (time.time() - t0) * 0.3))
                except sqlite3.Error:
                    traceback.print_exc()
            if kind != "retell":
                _catch_up(log)
        except Exception as e:
            traceback.print_exc()
            store.trouble(kind, e)
            j["error"] = e.args[0] if e.args and isinstance(e.args[0], i18n.Msg) else str(e)
        finally:
            try:
                if uid in accounts.deleted:   # deleted while this ran: what it wrote since goes as well
                    accounts.delete(uid)
            except Exception:   # noqa: BLE001
                traceback.print_exc()
            finally:
                j["running"] = False
                j["ended"] = time.time()
                _leave_line(j)

    ctx = contextvars.copy_context()
    j["run"] = lambda: ctx.run(run)
    _enter(j, uid)
    return j


def _catch_up(log):
    """A listener who switched language while a job wrote reads what it wrote in the new one as soon as it shows."""
    was = i18n.of()
    i18n.repin()
    now = i18n.of()
    if i18n.family(was) == i18n.family(now) or not i18n.missing(now) or llm.unavailable():
        return
    try:
        i18n.fill(log, now)
    except Exception:   # noqa: BLE001 - the next visit fills it in
        traceback.print_exc()


def _job_view(kind: str) -> dict | None:
    j = _jobs.get((store.uid(), kind))
    if not j:
        return None
    if j.get("wait"):
        _go_on()   # should no thread have been free when its turn came
    return {"kind": kind, "running": j["running"], "error": i18n.again(j["error"]), "msg": _waiting(j) if j.get("wait") and kind in HEAVY else i18n.again(j["msg"]),
            "step": j["step"], "started": j["started"], "ended": j.get("ended")}


def _quota_reset() -> str:
    """YouTube Data API quotas reset at midnight Pacific time, shown in the server's local time."""
    now = dt.datetime.now(ZoneInfo("America/Los_Angeles"))
    at = (now + dt.timedelta(days=1)).replace(hour=0, minute=0, second=0, microsecond=0).astimezone()
    day = "今天 {hm}" if at.date() == dt.datetime.now().date() else "明天 {hm}"
    return i18n.tr(day, hm=f"{at.hour}:{at:%M}")


def _edition_stale(ed: dict | None) -> bool:
    if not ed:
        return True
    created = dt.datetime.fromtimestamp(max(ed["created"], ed.get("checked", 0)))
    due = (created + dt.timedelta(days=EDITION_DAYS)).replace(hour=FRESH_HOUR, minute=0, second=0, microsecond=0)
    return dt.datetime.now() >= due


def _auto_refresh(ed: dict | None):
    if not store.read_json(store.PROFILE) or not _edition_stale(ed) or llm.unavailable():
        return
    j = _jobs.get((store.uid(), "refresh"))
    if j and (j["running"] or time.time() - j.get("ended", 0) < 1800):
        return
    # Only the stations played from get new songs: the others still hold songs not yet heard, and rebuilding them
    # would spend the editor on picks nobody listens to.
    only = None
    if ed and ed.get("lang", "zh-Hans") == i18n.of() and {l["key"] for l in ed["lanes"]} >= {
            l["key"] for l in (store.read_json(store.PROFILE) or {}).get("lanes", []) if settings.lane_view(l)["enabled"]}:
        only = edition.played_since(ed)
        if daily.on(accounts.get()) and daily.low():
            only = None   # the daily playlist plays from every station, where the page can't see it
        elif not only:
            store.write_json(store.EDITION, {**ed, "checked": store.now()})
            return
    try:
        _start("refresh", lambda log: edition.build(log=log, only=only) and None)
        accounts.set_prefs(store.uid(), refilled=time.time())
    except HTTPException:
        pass


LOW_PICKS = 6    # a kind of music with fewer songs left to meet than this gets new ones before the week is out
REFILL_H = 20


def _top_up(ed: dict | None) -> None:
    """Somebody who listens a lot shouldn't wait for next week's edition: the kinds they have nearly used up are picked
    again, once a day at most."""
    if not ed or not store.read_json(store.PROFILE) or time.time() - accounts.prefs().get("refilled", 0) < REFILL_H * 3600 or llm.unavailable():
        return
    con, uid = store.db(), store.uid()
    met = {r["vid"] for r in con.execute("select vid from plays where uid=? and test=0 union select vid from feedback where uid=?", (uid, uid))}
    low = {l["key"] for l in ed["lanes"] if sum(p["vid"] not in met for p in l["picks"] + l.get("reserve", [])) < LOW_PICKS}
    if not low:
        return
    try:
        _start("refresh", lambda log: edition.build(log=log, only=low) and None)
        accounts.set_prefs(uid, refilled=time.time())
    except HTTPException:
        pass


def _read_signals(log) -> None:
    """Dislikes, followed channels and own playlists, read with the likes (at most daily). Never fails the read."""
    try:
        sig = signals.read_youtube(log=log)
        if audio.REMOTE and sig.get("disliked"):   # so a refused sound can keep its near-copies out
            audio.ensure([{"vid": d["vid"], "title": d["title"], "artists": [d["artist"]]} for d in sig["disliked"][:100]], log=log)
    except Exception:
        traceback.print_exc()


def _app_likes(uid: str | None = None) -> str | None:
    """The NetEase or QQ Music likes this listener's stations come from instead of YouTube's (a link
    `library.app_likes` reads; the prefs key is NetEase's because it came first)."""
    return (accounts.prefs(uid).get("netease") or {}).get("link")


def _youtube(uid: str | None = None) -> bool:
    """Whether their likes on YouTube can be read."""
    return google.configured() and google.connected(uid or store.uid())


def _can_read(u: dict) -> bool:
    """Whether their likes are kept somewhere that can be read again."""
    return bool((u["prefs"].get("netease") or {}).get("link")) or _youtube(u["id"])


def _hearts_stay(uid: str) -> bool:
    """Songs they like here don't come back from YouTube by themselves: nothing writes them there."""
    return not (_youtube(uid) and google.writes_back(uid) and accounts.prefs(uid).get("sync_likes") is not False)


def _read_likes(log, glimpsed=None, got: dict | None = None) -> dict:
    """Their likes, from each place they keep them: NetEase or QQ Music, YouTube, and the hearts given here."""
    uid, ne, r = store.uid(), _app_likes(), {}
    if ne:
        r = library.sync_from_app(ne, log=log, glimpsed=glimpsed, got=got)
        if _app_likes() == ne:
            # the list itself from now on, not the share text or short link it was found through
            accounts.set_prefs(uid, netease={"link": library.app_link(r["key"]), "key": r["key"], "n": r["videos"], "unmatched": r["unmatched"]})
        else:   # they stopped using it, or chose another, while it was being read
            library.drop(library.app_of(ne))
            return _read_likes(log, glimpsed)
    if _youtube(uid):
        try:
            g = library.sync_from_google(log=log, glimpsed=None if ne else glimpsed)
            accounts.set_prefs(uid, yt_read=time.time())
            r = {**g, "added": g["added"] + r.get("added", 0), "first": g["first"] or r.get("first", False)} if r else g
        except Exception:
            if not ne:
                raise
            traceback.print_exc()   # the other half of their likes still counts
            library.settle()
    if _hearts_stay(uid):
        r["added"] = r.get("added", 0) + library.adopt()
    if ne and _youtube(uid) and r.get("first") and not store.read_json(store.PROFILE):
        library.rerank()
    r["songs"] = sum(1 for t in library.load() if not t["long"])
    if ne or _youtube(uid):
        signals.read_lists(log=log, force=r.get("first", False))
    return r


def _sync_likes(log):
    r = _read_likes(log)
    accounts.set_prefs(store.uid(), synced=time.time(), last_sync=r)   # the read worked, whatever follows
    if _youtube():
        _read_signals(log)
    if profile.absorb_new(log=log) and audio.REMOTE:   # also likes a re-read took in while the listener was away
        audio.ensure([t for t in library.load() if not t["long"]], log=log)
    where.facts([t["vid"] for t in library.load() if not t["long"]])   # so the page needn't wait to know
    log(i18n.tr("新增 {n} 首", n=r["added"]) if r["added"] else i18n.tr("没有新的喜欢"))
    return r


def _auto_sync():
    u = accounts.get()
    if not (u and u["status"] == "ready"):   # (with no list to read, the hearts given here still join the stations)
        return
    if time.time() - u["prefs"].get("synced", 0) < LIKE_SYNC_H * 3600:
        return
    if _sync_waits(u["id"]):
        return
    try:
        _start("sync", _sync_likes)
    except HTTPException:
        pass


def _sync_waits(uid: str) -> bool:
    """A read of the likes is running, or failed less than SYNC_RETRY_H ago: each try pages through every like."""
    j = _jobs.get((uid, "sync"))
    return bool(j and (j["running"] or (j.get("error") and time.time() - j.get("ended", 0) < SYNC_RETRY_H * 3600)))


SYNC_RETRY_H = 6


def _reread_likes(log):
    """YouTube's rules: likes kept from its API are refreshed (or deleted) within 30 days. A listener who has been
    away gets the list re-read and nothing else; the new likes join their stations when they come back. NetEase
    likes are re-read on the same clock."""
    r = _read_likes(log)
    accounts.set_prefs(store.uid(), synced=time.time(), last_sync=r)
    if _youtube():
        _read_signals(log)
    return r


def _daily(log):
    """Yesterday's likes first, so today's playlist knows them; a read that fails doesn't cost them the playlist."""
    if time.time() - accounts.prefs().get("synced", 0) > 3 * 3600 and not _sync_waits(store.uid()):
        try:
            _sync_likes(log)
        except (google.Revoked, google.NotConnected):
            raise
        except Exception:   # noqa: BLE001
            traceback.print_exc()
    return daily.write(log)


def _daily_due(u: dict) -> bool:
    j = _jobs.get((u["id"], "daily"))
    return (daily.on(u) and u["status"] == "ready" and google.writes_back(u["id"]) and u["prefs"].get("google_error") != "revoked"
            and not (j and (j["running"] or time.time() - j.get("ended", 0) < 3000)) and daily.due())


def _look_again(log):
    """A library too small for stations, read again while its listener is around: once it holds enough likes, the
    first run goes on by itself instead of waiting for them to come back and ask."""
    r = _reread_likes(log)
    return _setup(log) if r["songs"] >= MIN_LIKES else r


REREAD_DAYS = 25
KEEP_DAYS = 30
FORGET_DAYS = 28    # unread this long and it goes; a hold below adds at most HOLD_DAYS, so nothing outlives KEEP_DAYS
HOLD_DAYS = 2
# Everything made from what YouTube's API returned for one listener. Their feedback, plays and asks are their own.
FROM_YOUTUBE = ("LIBRARY", "GLIMPSE", "TAGS", "PROFILE", "PROFILES", "EDITION", "IDENT", "SIGNALS", "IMPLICIT", "TRANSLATIONS")


def _last_read(u: dict) -> float:
    return u["prefs"].get("synced") or u["created"] or time.time()


def _from_youtube(uid: str) -> bool:
    """Whether anything kept for this listener was returned by YouTube's API."""
    d = store.USERS / uid
    lib = store.read_json(d / store._PER_USER["LIBRARY"]) or {}
    return bool(lib.get("google_since") or any(t.get("source") == "google" for t in lib.get("tracks", []))
                or (d / store._PER_USER["GLIMPSE"]).exists() and "netease" not in accounts.prefs(uid))


def _unread_too_long(u: dict) -> bool:
    # YouTube's rule, for what its API returned. Public NetEase and QQ Music lists and songs picked here have none.
    # Local imports belong to their operator; OAuth-derived libraries follow the same retention rule for everyone.
    if (u["id"] == store.OWNER and not u.get("google_sub")) or not _from_youtube(u["id"]):
        return False
    if any(j["running"] for (uid, _), j in list(_jobs.items()) if uid == u["id"]):
        return False   # a slow read may be about to land; deleting under it would leave its files behind
    return time.time() - _yt_read(u) > FORGET_DAYS * 86400


def _yt_read(u: dict) -> float:
    """When YouTube was last read for them, kept apart from other sources' reads (accounts older than that: theirs)."""
    if not (at := u["prefs"].get("yt_read")):
        accounts.set_prefs(u["id"], yt_read=(at := _last_read(u)))
    return at


def _forget_youtube(uid: str) -> None:
    """What YouTube returned for this listener couldn't be read again within 30 days (access taken away, the
    connection dropped, or every read failing): it is deleted, with everything worked out from it. The account stays,
    and so do likes from elsewhere, which their stations are then made from again when they come back."""
    print(f"zhiyin: likes of {uid} not re-read in {KEEP_DAYS} days, deleting what was read from YouTube", flush=True)
    google.disconnect(uid)
    with store.as_user(uid):
        library.drop("google")
        left = len(library.load())
    for k in FROM_YOUTUBE:
        if k == "LIBRARY" and left:
            continue
        f = store.USERS / uid / store._PER_USER[k]
        if f.is_dir():
            shutil.rmtree(f)
        else:
            f.unlink(missing_ok=True)
    # Keep the listener's own requests, but remove recommendations derived from the expired Google library.
    requests = store.read_json(store.USERS / uid / store._PER_USER["ASKS"])
    if isinstance(requests, list):
        store.write_json(store.USERS / uid / store._PER_USER["ASKS"], [
            {**{k: q[k] for k in ("q", "created", "lang") if k in q}, "picks": []} for q in requests
        ])
    cards.drop(uid)
    for k, v in store.kv_like(f"unliked:{uid}:"):
        if v.get("source") == "google":   # that they took a like back is theirs; the song it was isn't
            store.kv_set(k, {"at": v.get("at") or time.time()})
    today = store.USERS / uid / store._PER_USER["DAILY"]
    if pid := (store.read_json(today) or {}).get("pid"):   # the playlist made for them is still in their YouTube
        store.write_json(today, {"pid": pid, "days": []})
    else:
        today.unlink(missing_ok=True)
    accounts.set_status(uid, "error" if left else "new")   # (a first run starts by itself when they are back)
    accounts.set_prefs(uid, synced=None, last_sync=None, setup_fails=None, setup_issue=None, google_error=None,
                       ref=None, counted=None, yt_read=None, forgot=time.time())


FORGET_GRACE_DAYS = 3   # rollout grace for libraries still inside the 30-day limit


def _forget_stale(users: list[dict]) -> set[str]:
    stale = [u for u in users if _unread_too_long(u)]
    # Neither rollout grace nor a broad outage may extend the maximum retention period.
    expired = [u for u in stale if time.time() - _yt_read(u) >= KEEP_DAYS * 86400]
    forgotten = {u["id"] for u in expired}
    for u in expired:
        _forget_youtube(u["id"])
    stale = [u for u in stale if u["id"] not in forgotten]
    if not (start := store.kv_get("forget_from")):
        store.kv_set("forget_from", start := time.time() + FORGET_GRACE_DAYS * 86400)
    if time.time() < start:
        for u in stale:
            print(f"zhiyin: likes of {u['id']} not re-read in {KEEP_DAYS} days; deleted from "
                  f"{time.strftime('%Y-%m-%d %H:%M', time.localtime(start))} unless a read works first", flush=True)
        return forgotten
    listeners = sum(1 for u in users if u.get("google_sub"))
    if len(stale) > 3 and len(stale) > listeners / 4:
        # many at once means reading is broken for everyone (a changed OAuth client, Google down), not that they left:
        # hold off a little for the operator to fix it, never past KEEP_DAYS
        held = store.kv_get("forget_held") or time.time()
        store.kv_set("forget_held", held)
        if time.time() - held < HOLD_DAYS * 86400:
            print(f"zhiyin: {len(stale)} of {listeners} listeners not re-read in {FORGET_DAYS} days; deleting from "
                  f"{time.strftime('%Y-%m-%d %H:%M', time.localtime(held + HOLD_DAYS * 86400))} unless the Google "
                  "connection is fixed first", flush=True)
            return forgotten
    store.kv_set("forget_held", None)
    for u in stale:
        _forget_youtube(u["id"])
    return forgotten | {u["id"] for u in stale}


def _scheduler():
    while True:
        users = accounts.users()
        try:
            cards.sweep_tmp()
            ytm.sweep_covers()
            cards.sweep_vs()
        except Exception:
            traceback.print_exc()
        try:
            gone = _forget_stale(users)
            google.sweep_videos()
            where.sweep()
            accounts.sweep_places(KEEP_DAYS)
            _go_on()
            for u in users:
                if u["prefs"].get("ref") and time.time() - (u["created"] or 0) > KEEP_DAYS * 86400:
                    accounts.set_prefs(u["id"], ref=None)   # where someone came from is only kept for the counts
        except Exception:
            traceback.print_exc()
            gone = set()
        for u in users:
            if u["id"] in gone:
                continue
            try:
                with store.as_user(u["id"]):
                    j = _jobs.get((u["id"], "setup")) or {}
                    around = time.time() - (u["last_seen"] or 0) < ACTIVE_DAYS * 86400
                    readable = _can_read(u) and (u["prefs"].get("google_error") != "revoked" or bool(_app_likes(u["id"])))
                    if j.get("running"):
                        continue
                    if u["status"] in ("importing", "building"):
                        _start("setup", _setup)   # the server restarted in the middle of a first run
                        continue
                    if around:
                        _resume(u)
                        if u["status"] == "thin" and readable and time.time() - _last_read(u) > LIKE_SYNC_H * 3600:
                            _start("setup", _look_again)
                    if _daily_due(u):
                        _start("daily", _daily)
                    # (a daily playlist is listened to where the page can't see it)
                    if u["status"] == "ready" and (daily.on(u) or around):
                        with llm.background():
                            _auto_refresh(store.read_json(store.EDITION))
                        _auto_sync()
                    elif (u["status"] in ("ready", "thin", "error") and readable and _from_youtube(u["id"]) and not _sync_waits(u["id"])
                          and time.time() - _yt_read(u) > REREAD_DAYS * 86400):
                        _start("sync", _reread_likes)
                    if around and u["prefs"].get("player"):
                        _start("shelf", _shelf)
            except HTTPException:
                pass   # one is under way
            except Exception:
                traceback.print_exc()
        time.sleep(1800)


def _resume(u: dict, back: bool = False) -> None:
    """A first run that didn't get through goes on: soon after a failure, then at longer and longer intervals, for as
    long as its listener is around. One that only lacked Claude isn't counted as failed. `back`: they are here now."""
    if u["status"] in ("new", "thin"):   # they were waiting for their first run when the server restarted
        if u["prefs"].get("synced") or not (_can_read(u) or sum(1 for t in library.load() if not t["long"]) >= MIN_LIKES):
            return
    elif u["status"] != "error":
        return
    if not (_can_read(u) or library.load()) or u["prefs"].get("google_error") == "revoked" and not _app_likes(u["id"]):
        return
    fails, j = u["prefs"].get("setup_fails", 0), _jobs.get((u["id"], "setup")) or {}
    wait = min(7 * 86400, 1800 * 2 ** min(fails, 12))
    if j.get("running") or time.time() - max(j.get("ended", 0), u["prefs"].get("setup_ended", 0)) < (min(wait, 3600) if back else wait):
        return
    with llm.first_run():
        llm.first_run_songs((u["prefs"].get("last_sync") or {}).get("songs", 0))
        if llm.unavailable(u["id"]) or not llm.first_room(u["id"]):
            return
    try:
        _start("setup", _setup)
    except HTTPException:
        pass


def _shelf(log):
    """What the players need beyond the stations: uploads' own titles, what YouTube Music knows of today's songs, and,
    for the phone app, which Apple Music song each one is."""
    lib = [t for t in library.load() if not t["long"]]
    if not llm.unavailable():
        shelf.tidy(lib, log)
    day = [t for s in shelf.today()["songs"] if (t := shelf._quiet(ytm.track, s["vid"]))]
    if store.uid() == store.OWNER or accounts.prefs().get("phone"):
        ed = store.read_json(store.EDITION) or {"lanes": []}
        shelf.match_apple(day + [p for l in ed["lanes"] for p in l["picks"]] + lib, budget=300)


def _label(log):
    with llm.waited():
        name = profile.label()
    if not name:
        raise RuntimeError("no likes to name yet")
    if not store.read_json(store.IDENT):
        _milestone("named")
    store.write_json(store.IDENT, {"label": name, "lang": i18n.of(), "built": store.now()})


def _want_label():
    """Start naming the listener's taste if it has no name yet (one in the other language is translated, not replaced).
    Never in the way of anything."""
    if store.is_sample() or (store.read_json(store.IDENT) or {}).get("label") or llm.unavailable():
        return
    j = _jobs.get((store.uid(), "label"))
    if j and (j["running"] or (j["error"] and time.time() - j.get("ended", 0) < 1800)):
        return
    try:
        _start("label", _label)
    except HTTPException:
        pass


def _setup(log, got: dict | None = None):
    """First run for a listener who just connected Google (or gave their NetEase or QQ Music likes; `got` is that list if it
    was just read): read likes, learn the lanes, pick the first stations. Their record is drawn from the likes as
    soon as those are read, and named a few seconds later."""
    with llm.first_run():
        return _first_setup(log, got)


def _first_setup(log, got: dict | None = None):
    uid = store.uid()
    accounts.set_status(uid, "importing")
    try:
        ne = _app_likes()
        if ne or _youtube(uid):
            log(i18n.tr("读取你在 QQ 音乐喜欢的歌" if ne and library.app_of(ne) == "qq" else "读取你在网易云喜欢的歌") if ne
                else i18n.tr("读取你在 YouTube 点过的喜欢"), step=1)

        def glimpsed():
            _milestone("first_disc")
            _want_label()
        r = _read_likes(log, glimpsed=glimpsed, got=got)
        of = _app_likes()
        accounts.set_prefs(uid, synced=time.time(), last_sync=r)
        llm.first_run_songs(r["songs"])
        remake = accounts.prefs(uid).get("remake")
        if r["songs"] < MIN_LIKES:
            if remake:
                for k in ("PROFILE", "EDITION", "IDENT"):
                    store.USERS.joinpath(uid, store._PER_USER[k]).unlink(missing_ok=True)
                accounts.set_prefs(uid, remake=None)
            accounts.set_status(uid, "thin" if r["songs"] else "new")
            accounts.set_prefs(uid, setup_fails=None, setup_issue=None if r["songs"] or not _can_read(accounts.get(uid)) else "nolikes")
            _milestone("thin")
            return r
        accounts.set_status(uid, "building")
        if not llm.first_room(uid):
            raise llm.NoClaude(i18n.tr("今天的 Claude 预算用完了"))
        if _youtube(uid):
            _read_signals(log)
        if audio.REMOTE:
            audio.ensure([t for t in library.load() if not t["long"]], log=log)
        log(i18n.tr("了解你的口味"), step=2)
        if store.read_json(store.PROFILE) and not remake:
            profile.absorb_new(log=log)   # a retry: the stations are there, only the edition failed
        else:
            profile.build(log=log)
            accounts.set_prefs(uid, remake=None)
        log(i18n.tr("挑第一期电台"), step=3)
        edition.build(log=log)
        if _app_likes() != of:   # another list took this one's place meanwhile: these stations aren't theirs any more
            accounts.set_prefs(uid, remake=True)
            return _first_setup(log)
        accounts.set_status(uid, "ready")
        accounts.set_prefs(uid, setup_fails=0, setup_issue=None, setup_error=None)
        _milestone("ready")
        return r
    except Exception as e:
        accounts.set_status(uid, "error")
        nochannel = isinstance(e, google.NoChannel)
        accounts.set_prefs(uid, setup_fails=accounts.prefs(uid).get("setup_fails", 0) + (not isinstance(e, llm.NoClaude)), setup_ended=time.time(),
                           setup_issue="nochannel" if nochannel else None, setup_error=type(e).__name__)
        _milestone("no_channel" if nochannel else "setup_error")
        raise


# ---------- likes written back to YouTube Music ----------
_wake = threading.Event()


def _queue_rate(vid: str, rating: str) -> str:
    uid = store.uid()
    if not (google.configured() and google.connected(uid)):
        return "none"
    if not google.writes_back(uid):
        return "read-only"
    if accounts.prefs(uid).get("sync_likes") is False:
        return "off"
    con = store.db()
    con.execute("delete from outbox where uid=? and vid=? and op='rate' and done is null", (uid, vid))
    con.execute("insert into outbox(uid, op, vid, arg, created) values (?, 'rate', ?, ?, ?)", (uid, vid, rating, time.time()))
    con.commit()
    _wake.set()
    return "queued"


def _backfill_likes() -> int:
    """Likes made in Zhiyin before YouTube Music was connected go across once it is."""
    uid = store.uid()
    if accounts.prefs(uid).get("sync_likes") is False or not google.writes_back(uid):
        return 0
    con = store.db()
    sent = {r["vid"] for r in con.execute("select vid from outbox where uid=? and op='rate'", (uid,))}
    todo = [r["vid"] for r in con.execute("select vid from feedback where uid=? and action='like' order by ts", (uid,))
            if r["vid"] not in sent]
    con.executemany("insert into outbox(uid, op, vid, arg, created) values (?, 'rate', ?, 'like', ?)",
                    [(uid, v, time.time()) for v in todo])
    con.commit()
    _wake.set()
    return len(todo)


def _outbox_loop():
    while True:
        _wake.wait(60)
        _wake.clear()
        con = store.db()
        rows = con.execute("select * from outbox where done is null and coalesce(next_try, 0) < ? order by id limit 30",
                           (time.time(),)).fetchall()
        for r in rows:
            later, done, err = None, None, None
            try:
                if not google.can_write():
                    raise google.QuotaExceeded()
                if r["op"] == "rate":
                    google.rate(r["uid"], r["vid"], r["arg"])
                done = time.time()
            except (google.Revoked, google.NotConnected):
                later, err = time.time() + 6 * 3600, "reconnect"
            except google.QuotaExceeded:
                later, err = time.time() + 3600, "quota"
            except httpx.HTTPStatusError as e:
                if e.response.status_code in (400, 404):
                    done, err = time.time(), f"http {e.response.status_code}"
                else:
                    later, err = time.time() + 60 * 2 ** min(r["tries"], 8), f"http {e.response.status_code}"
            except httpx.HTTPError as e:
                later, err = time.time() + 60 * 2 ** min(r["tries"], 8), type(e).__name__
            con.execute("update outbox set done=?, next_try=?, error=?, tries=tries+? where id=?",
                        (done, later, err, 0 if done else 1, r["id"]))
            con.commit()


def _sync_view(uid: str) -> dict:
    con = store.db()
    pending = con.execute("select count(*) n, max(error) e from outbox where uid=? and done is null", (uid,)).fetchone()
    synced = con.execute("select count(*) n from outbox where uid=? and done is not null and error is null", (uid,)).fetchone()
    return {"pending": pending["n"], "error": pending["e"], "done": synced["n"]}


def _joining() -> bool:
    """Whether anybody may make an account here. Listeners who join run on the operator's API key, so without one a
    server is for its owner and the people they invite."""
    return bool(AUTH and SEATS) and not (llm.HOSTED and not llm.API_KEY)


def _yt_places() -> int | None:
    """How many more people Google will let connect YouTube before it has verified the app; None once it has. Its count
    never goes down, so neither does ours: an account deleted here still used its place."""
    if VERIFIED:
        return None
    if (n := store.kv_get("yt_granted")) is None:
        had = [u["id"] for u in accounts.users() if u.get("google_sub")]
        for uid in had:   # connecting again takes no second place
            accounts.set_prefs(uid, yt=True)
        store.kv_set("yt_granted", n := len(had))
    return max(0, SEATS - n)


def _yt_granted(uid: str) -> None:
    if not accounts.prefs(uid).get("yt"):
        _yt_places()
        store.kv_set("yt_granted", store.kv_get("yt_granted", 0) + 1)
        accounts.set_prefs(uid, yt=True)


def _yt_open() -> bool:
    return google.configured() and _yt_places() != 0


def _ways() -> dict:
    """How somebody new can begin, and what signing in with Google is good for here."""
    return {"open": _joining(), "google": google.configured(), "youtube": _yt_open(), "verified": VERIFIED}


def _me() -> dict:
    if store.is_sample():
        return {"uid": store.uid(), "sample": True, "name": "", "owner": False, "status": "ready",
                "auth": AUTH, "lang": i18n.of(), "google": {"configured": google.configured(), "connected": False, "verified": VERIFIED},
                "ways": _ways(), "sync": {}, "claude": None}
    u = accounts.get() or {"id": store.uid(), "name": "", "status": "ready", "prefs": {}, "email": None}
    ok = google.configured() and google.connected(u["id"])
    ne = u["prefs"].get("netease")
    return {"uid": u["id"], "name": u["name"], "owner": u["id"] == store.OWNER, "status": u["status"], "auth": AUTH,
            "lang": i18n.of(u["id"]), "lang_to": u["prefs"].get("lang_to"),
            "google": {"configured": google.configured(), "connected": ok, "email": u.get("email"),
                       "signed": bool(u.get("google_sub")), "error": u["prefs"].get("google_error"), "verified": VERIFIED,
                       "room": ok or _yt_open()},
            "ways": _ways(), "songs": sum(1 for t in library.load() if not t["long"]), "progress": library.progress(), "setup_issue": u["prefs"].get("setup_issue"),
            "waiting": _waiting(j) if (j := _jobs.get((u["id"], "setup"))) and j.get("wait") else None,
            "remake": bool(u["prefs"].get("remake")), "elsewhere": bool(AUTH and not u.get("google_sub") and accounts.sessions(u["id"]) > 1),
            "sync_likes": u["prefs"].get("sync_likes", True) and (not ok or google.writes_back(u["id"])),
            "writes_back": ok and google.writes_back(u["id"]), "sync": _sync_view(u["id"]),
            "synced": u["prefs"].get("synced"), "last_sync": u["prefs"].get("last_sync"),
            "netease": ne and {**ne, "app": library.app_of(ne["link"])},
            "worker": audio.worker_online() if audio.REMOTE else None,
            "claude": llm.view(u["id"]) if AUTH else None}


# ---------- sign-in ----------
# What a link to the site shows when it is pasted into a chat or a post
OG_TITLE = "知音：每天一张歌单，从你喜欢过的歌里来"
OG_TEXT = "有你喜欢的，也有你没听过、多半会喜欢的。贴一份网易云或 QQ 音乐的歌单，连上 YouTube Music，或者挑几首歌，就能开始。"
CARD_TITLE = "让 Claude 锐评你的网易云、QQ 音乐歌单"
CARD_TEXT = "贴一个网易云或 QQ 音乐的歌单链接，出一张你的唱片：Claude 给你的口味起个名字，再锐评一句。"


def _vs_words(d: dict, lang: str) -> tuple[str, str]:
    """What a link from a friend says before it is opened: their record's name and line, and what is being asked."""
    name = i18n.typeset(d.get("label"), lang) or i18n.tr("我的知音唱片", lang)
    title = (i18n.tr("「{l}」，大众度 {p}%。你比 TA 更小众吗？", lang, l=name, p=d["pop"]) if d.get("pop") is not None
             else i18n.tr("「{l}」。你的歌单会叫什么？来比比", lang, l=name))
    roast = i18n.tr("「{r}」", lang, r=i18n.typeset(d["roast"], lang)) if d.get("roast") else ""
    return title, roast + i18n.tr("贴上你的网易云或 QQ 音乐歌单，和 TA 的并排比一比。", lang)


def _og(lang: str, card: bool = False, peer: dict | None = None) -> str:
    from html import escape
    base = google.public_url()
    title, text = (escape(v) for v in (_vs_words(peer, lang) if peer else
                                       [i18n.tr(v, lang) for v in ((CARD_TITLE, CARD_TEXT) if card else (OG_TITLE, OG_TEXT))]))
    img = f"og-card-{lang}.png" if card else f"og-{lang}.png"
    return (f'<meta name="description" content="{text}">\n'
            f'<meta property="og:type" content="website">\n<meta property="og:site_name" content="{escape(i18n.tr("知音", lang))}">\n'
            f'<meta property="og:title" content="{title}">\n<meta property="og:description" content="{text}">\n'
            f'<meta property="og:url" content="{base}/{"card" if card else ""}">\n<meta property="og:image" content="{base}/static/{img}">\n'
            f'<meta property="og:image:width" content="1200">\n<meta property="og:image:height" content="630">\n'
            f'<meta name="twitter:card" content="summary_large_image">\n')


# no-transform: a CDN in front must not rewrite the pages (Cloudflare would inject its analytics script, which the
# privacy page says the site doesn't have)
HTML_CACHE = "no-store, no-transform"


def _page(name: str, lang: str, card: bool = False, peer: dict | None = None) -> str:
    from html import escape
    html = (WEB / name).read_text(encoding="utf-8")
    for f in ("style.css", "i18n.js", "app.js", "player.css", "account.js", "player.js"):
        html = html.replace(f"/static/{f}", f"/static/{f}?v={int((WEB / f).stat().st_mtime)}")
    # pages are written in Simplified Chinese; the language decided here is the one the page starts in
    return html.replace('<html lang="zh-Hans">', f'<html lang="{lang}" data-lang="{lang}">').replace(
        "<title>知音</title>", f"<title>{escape(_vs_words(peer, lang)[0] if peer else i18n.tr(CARD_TITLE, lang)) + ' · ' if card else ''}{i18n.tr('知音', lang)}</title>").replace(
        "</head>", _og(lang, card, peer) + "</head>", 1)


# Where a visitor came from: ?ref= or utm_source on the link, else the site that sent them. Kept in a cookie for a
# month so a join days later still counts for the post that brought them.
_BOT = re.compile(r"bot|crawl|spider|preview|facebookexternalhit|whatsapp|telegram|slack|discord|embedly|skype|headless", re.I)


def _browser(request: Request) -> bool:
    """A person's browser, going by what it calls itself: every one of them says Mozilla. Monitors and scripts don't
    (our own uptime check opened the page 144 times a day and was counted as readers until 2026-12-26)."""
    ua = request.headers.get("user-agent", "")
    return ua.startswith("Mozilla/") and not _BOT.search(ua)


def _ref_from(request: Request) -> str:
    q = request.query_params.get("ref") or request.query_params.get("utm_source")
    if not q:
        try:
            host = (urlsplit(request.headers.get("referer", "")).hostname or "").removeprefix("www.")
        except ValueError:
            host = ""
        q = host if host and host != urlsplit(google.public_url()).hostname else "direct"
    return re.sub(r"[^a-z0-9._-]", "", q.lower())[:40] or "direct"


def _ref_cookie(request: Request) -> str:
    return re.sub(r"[^a-z0-9._-]", "", request.cookies.get("zy_r", ""))[:40]


# Google refuses to sign anyone in inside an app's own browser (403 disallowed_useragent), which is where links from
# WeChat, Zhihu, LINE or Instagram open. Android marks every such web view with "wv"; iOS ones are known by name only,
# since a home-screen web app has no "Safari" in its user agent either and Google lets that one sign in.
_INAPP = (("wechat", r"MicroMessenger|WeChat"), ("wecom", r"wxwork"), ("zhihu", r"ZhihuHybrid|osee2unifiedRelease"),
          ("weibo", r"Weibo"), ("qq", r"\bQQ/"), ("xhs", r"XiaoHongShu|xhsdiscover"), ("douyin", r"aweme|BytedanceWebview"),
          ("bili", r"BiliApp"), ("dingtalk", r"DingTalk"), ("lark", r"\bLark/|Feishu"), ("line", r"\bLine/"),
          ("instagram", r"Instagram"), ("facebook", r"FBAN|FBAV|FB_IAB"), ("threads", r"Barcelona"),
          ("tiktok", r"musical_ly|TikTok"), ("kakao", r"KAKAOTALK"), ("app", r"; wv\)"))


def _inapp(request: Request) -> str | None:
    ua = request.headers.get("user-agent", "")
    return next((k for k, pat in _INAPP if re.search(pat, ua)), None)


def _ref_of_user() -> str:
    return accounts.prefs(store.uid()).get("ref", "") if not store.is_sample() else ""


def _milestone(name: str) -> None:
    """A step of a listener's first run, counted once however many times it is retried."""
    p = accounts.prefs(store.uid())
    if name in p.get("counted", []):
        return
    store.count(name, p.get("ref", ""))
    accounts.set_prefs(store.uid(), counted=[*p.get("counted", []), name])


class Event(BaseModel):
    name: Annotated[str, Field(pattern=r"^(sample_play|share_open|share_send|share_save|share_copy|share_hold|vs_made|yt_down)$")]


@app.post("/api/event")
def event(b: Event, request: Request):
    uid = accounts.session_uid(request.cookies.get(accounts.COOKIE)) if AUTH else None
    store.count(b.name, accounts.prefs(uid).get("ref", "") if uid else _ref_cookie(request))
    return {"ok": True}


# ---------- cards: a record from someone's public NetEase or QQ Music likes, and any card shared by link ----------
CARD_WHY = {
    "link": "这不像网易云或 QQ 音乐的主页、歌单链接。在 App 里点分享，选「复制链接」再贴过来",
    ("song", "163"): "这是一首歌的链接。要的是整份喜欢：在网易云打开「我喜欢的音乐」，点分享，复制链接贴过来",
    ("song", "qq"): "这是一首歌的链接。要的是整份喜欢：在 QQ 音乐点头像进主页，右上角「···」点分享，复制链接贴过来",
    ("private", "163"): "这份「我喜欢的音乐」只有你自己看得到。在网易云点左上角 ≡ →「设置」→「消息和隐私」→「个人主页隐私设置」，把「我喜欢的音乐」改成公开，再贴一次；或者贴一份公开歌单的链接",
    ("private", "qq"): "你的「喜欢」只有自己看得到。在 QQ 音乐点头像进主页，右上角「···」→「访问设置」，打开「喜欢」再贴一次；或者贴一份公开歌单的链接",
    "few": "这份歌单里没有读得到的歌，换一份再试",
    ("upstream", "163"): "网易云那边没有回应，过一会儿再试",
    ("upstream", "qq"): "QQ 音乐那边没有回应，过一会儿再试",
    ("page", "163"): "要的是主页链接：在网易云点「我的」，点头像进主页，右上角「···」点分享，复制链接贴过来",
    ("page", "qq"): "要的是主页链接：在 QQ 音乐点头像进主页，右上角「···」点分享，复制链接贴过来",
}


CARD_ID = r"^[A-Za-z0-9]{6,12}$"


def _why(e: netease.Unreadable, lang: str) -> str:
    return i18n.tr(CARD_WHY.get((e.why, e.app)) or CARD_WHY[e.why], lang, n=e.n)


class CardReq(BaseModel):
    link: Annotated[str, Field(max_length=2000)]
    again: bool = False
    year: bool = False   # only the songs liked this year (cards.the_year)


@app.post("/api/card/make")
def card_make(b: CardReq, request: Request):
    lang = i18n.from_request(request)
    ref = _ref_cookie(request)
    if not _within("card", _ip(request), *cards.MAKES):
        raise HTTPException(429, i18n.tr("现在有点忙，过一会儿再试", lang))
    if not b.year:   # the year is a second look at a record already counted
        store.count("card_try", ref)
    tl = i18n.reader.set(lang)
    try:
        rec = cards.make(b.link, lang, b.again, b.year)
    except netease.Unreadable as e:
        store.count(f"card_{e.why}", ref)
        raise HTTPException(422, _why(e, lang)) from None
    finally:
        i18n.reader.reset(tl)
    if b.year:
        store.count("card_year", ref)
    else:
        store.count("card_made", ref)
        if rec["label"]:
            store.count("card_named", ref)
    return _for_reader(rec, lang)


def _own_card() -> dict:
    """What a signed-in listener's own card says, read here rather than taken from the page."""
    rec = ear.build()
    if not rec["label"] or not rec["songs"]:
        raise HTTPException(409, i18n.tr("名字还没起好，等一下再分享"))
    n = sum(1 for t in library.load() if not t["long"])
    # the portrait's headline sits under the name on the card, as on the page
    prof = store.read_json(store.PROFILE) or {}
    po = prof.get("portrait") or {}
    line = i18n.translated(po.get("headline") or None, po.get("lang") or prof.get("lang", "zh-Hans"), i18n.of())
    return {"label": rec["label"], "n": n, "since": int(rec["span"][0]), "lang": i18n.of(), "line": line}


@app.post("/api/card/share")
async def card_share(request: Request, token: str = ""):
    """The card as the page drew it (a 1080x1440 JPEG) gets its own link. Without an account, only a card this
    server named moments ago can be shared, once."""
    img = await request.body()
    if not cards.valid_image(img):
        raise HTTPException(400, "image")
    uid = accounts.session_uid(request.cookies.get(accounts.COOKIE)) if AUTH else store.OWNER
    if uid and not token:
        if cards.shares_today(uid) >= cards.SHARES_A_DAY:
            raise HTTPException(429, i18n.tr("现在有点忙，过一会儿再试"))
        c = await run_in_threadpool(_own_card)
        nonce = None
    else:
        d = cards.unsign(token)
        if not d or not d.get("nonce") or cards.used(d["nonce"]):
            raise HTTPException(403, i18n.tr("这张唱片过期了，重新做一张再分享", i18n.from_request(request)))
        if not _within("share", _ip(request), cards.SHARES_A_DAY, 86400):
            raise HTTPException(429, i18n.tr("现在有点忙，过一会儿再试", d["lang"]))
        c, nonce, uid = d, d["nonce"], None
    out = cards.save(img, c["label"], c["lang"], c["n"], c["since"], uid, nonce, c.get("roast") or None, c.get("pop"),
                     c.get("line"), c.get("year"))
    store.count("card_shared", _ref_of_user() if uid else _ref_cookie(request))
    return {"url": f"{google.public_url()}/c/{out['id']}", **out}


@functools.lru_cache(maxsize=256)
def _qr(url: str) -> list[str]:
    return ["".join("1" if v else "0" for v in row) for row in segno.make(url, error="m", micro=False).matrix]


@app.get("/api/card/qr")
def card_qr():
    """The way back to the maker as a QR code's modules: every card carries it, for apps where a link in a picture
    can't be tapped."""
    url = f"{google.public_url()}/card?ref=qr"
    return JSONResponse({"url": url, "rows": _qr(url)}, headers={"Cache-Control": "public, max-age=86400"})


class VsReq(BaseModel):
    token: Annotated[str, Field(max_length=4000)]
    qr: bool = False


@app.post("/api/card/vs")
def card_vs(b: VsReq, request: Request):
    """A link for one friend: it shows this card's name, roast and numbers and asks for theirs, to set side by side.
    `qr`: the same as the code drawn on the picture, so whoever scans it meets the card they are looking at."""
    vid = cards.vs_keep(b.token)
    if not vid:
        raise HTTPException(403, i18n.tr("这张唱片过期了，重新做一张再分享", i18n.from_request(request)))
    if b.qr:
        url = f"{google.public_url()}/card?ref=qr&vs={vid}"
        return {"url": url, "rows": _qr(url)}
    store.count("vs_make", _ref_cookie(request))
    return {"url": f"{google.public_url()}/card?ref=vs&vs={vid}"}


@app.get("/api/card/vs/{vid}")
def card_vs_read(vid: str, request: Request):
    d = cards.vs_get(vid)
    if not d:
        raise HTTPException(404)
    store.count("vs_open", _ref_cookie(request))
    return d


TMP_ID = r"^[A-Za-z0-9]{16}$"


@app.post("/api/card/tmp")
async def card_tmp(request: Request):
    """The picture behind a plain https address for two hours. In-app browsers (WeChat on Android) won't let a blob:
    or data: image be long-pressed and saved; one with an address they will."""
    img = await request.body()
    if not cards.valid_image(img):
        raise HTTPException(400, "image")
    if not _within("tmp", _ip(request), *cards.MAKES):
        raise HTTPException(429, i18n.tr("现在有点忙，过一会儿再试", i18n.from_request(request)))
    return {"url": f"/c/t/{await run_in_threadpool(cards.keep_tmp, img)}.jpg"}


@app.get("/c/t/{tid}.jpg")
def card_tmp_image(tid: str):
    p = cards.TMP / f"{tid}.jpg"
    if not re.fullmatch(TMP_ID, tid) or not p.exists() or time.time() - p.stat().st_mtime > cards.TMP_S:
        raise HTTPException(404)
    return FileResponse(p, media_type="image/jpeg", headers={"Cache-Control": "private, max-age=7200",
                                                             "X-Robots-Tag": "noindex"})


class CardDel(BaseModel):
    id: Annotated[str, Field(pattern=CARD_ID)]
    key: Annotated[str, Field(max_length=64)] = ""


@app.post("/api/card/delete")
def card_delete(b: CardDel, request: Request):
    uid = accounts.session_uid(request.cookies.get(accounts.COOKIE)) if AUTH else store.OWNER
    if not cards.remove(b.id, b.key or None, uid):
        raise HTTPException(404, "card")
    return {"ok": True}


@app.get("/card")
def card_maker(request: Request, vs: str = ""):
    return _app_page(request, "index.html", card=True, peer=cards.vs_get(vs) if vs else None)


@app.get("/c/{cid}.jpg")
def card_image(cid: str):
    if not re.fullmatch(CARD_ID, cid) or not (cards.DIR / f"{cid}.jpg").exists():
        raise HTTPException(404)
    return FileResponse(cards.DIR / f"{cid}.jpg", media_type="image/jpeg", headers={"Cache-Control": "public, max-age=86400"})


@app.get("/c/{cid}")
def card_page(cid: str, request: Request):
    c = cards.get(cid) if re.fullmatch(CARD_ID, cid) else None
    # link previews (WeChat, Zhihu) fetch without a language and show the page title: the card's own language then
    lang = c["lang"] if c and c["lang"] and not request.headers.get("accept-language") else i18n.from_request(request)
    base = google.public_url()
    if c:
        cl = c["lang"] or lang
        title = i18n.typeset(c["label"], cl) or i18n.tr("我的知音唱片", cl)   # as the card itself shows it
        if c.get("year"):
            title = i18n.tr("我的 {y}：{l}", cl, y=c["year"], l=title)
        text = (f'{i18n.tr("「{r}」", cl, r=i18n.typeset(c["roast"], cl))}{i18n.tr("让 Claude 也锐评一下你的歌单。", cl)}' if c.get("roast")
                else i18n.tr("{y} 年喜欢了 {n} 首，每一圈是一个月。做一张你自己的。", cl, n=c["n"], y=c["year"]) if c.get("year")
                else i18n.tr("{n} 首喜欢，{y} 年至今，每一圈是一年。做一张你自己的。", cl, n=c["n"], y=c["since"]) if c["since"]
                else i18n.tr("{n} 首喜欢，每一圈是一年。做一张你自己的。", cl, n=c["n"]))
        if c.get("line") and not c.get("roast"):
            text = i18n.tr("「{r}」", cl, r=i18n.typeset(c["line"], cl)) + text
        og = (f'<meta name="description" content="{escape(text)}">\n<meta property="og:type" content="website">\n'
              f'<meta property="og:site_name" content="{escape(i18n.tr("知音", cl))}">\n'
              f'<meta property="og:title" content="{escape(title)}">\n<meta property="og:description" content="{escape(text)}">\n'
              f'<meta property="og:url" content="{base}/c/{cid}">\n<meta property="og:image" content="{base}/c/{cid}.jpg">\n'
              f'<meta property="og:image:width" content="1080">\n<meta property="og:image:height" content="1440">\n'
              f'<meta name="twitter:card" content="summary_large_image">\n')
    html = (WEB / "card.html").read_text(encoding="utf-8")
    html = re.sub(r"<!--lang:([\w-]+)-->(.*?)<!--/lang-->", lambda m: m.group(2) if m.group(1) == lang else "", html, flags=re.S)
    html = re.sub(r"<!--card-->(.*?)<!--/card-->", lambda m: m.group(1) if c else "", html, flags=re.S)
    html = re.sub(r"<!--gone-->(.*?)<!--/gone-->", lambda m: "" if c else m.group(1), html, flags=re.S)
    html = html.replace("/static/style.css", f"/static/style.css?v={int((WEB / 'style.css').stat().st_mtime)}")
    html = html.replace('<html lang="zh-Hans">', f'<html lang="{lang}">')
    if c:
        html = html.replace("</head>", og + "</head>", 1).replace("__ID__", cid).replace("__TITLE__", escape(title))
    html = html.replace("__PAGETITLE__", escape(f"{c['label']} · {i18n.tr('知音', lang)}" if c and c["label"] else i18n.tr("知音", lang)))
    r = HTMLResponse(html, status_code=200 if c else 404, headers={"Cache-Control": HTML_CACHE})
    if c and _browser(request):
        cards.seen(cid)
        if not request.cookies.get("zy_r"):
            store.count("visit", "card")
            r.set_cookie("zy_r", "card", max_age=30 * 86400, httponly=True, samesite="lax", secure=base.startswith("https"))
        store.count("card_view", _ref_cookie(request) or "card")
    return r


def _gate(mode: str, request: Request, **ctx) -> HTMLResponse:
    html = _page("gate.html", i18n.from_request(request))
    data = {"mode": mode, **_ways(), "sample": SAMPLE_ON[0], **ctx}
    import json
    html = html.replace("__GATE__", json.dumps(data, ensure_ascii=False).replace("<", "\\u003c"))
    return HTMLResponse(html, headers={"Cache-Control": HTML_CACHE, "Referrer-Policy": "same-origin"})


def _signed_in(resp: Response, uid: str, request: Request) -> Response:
    if not accounts.prefs(uid).get("lang"):
        accounts.set_prefs(uid, lang=i18n.from_request(request))
    if (c := request.cookies.get("zy_app")) and "location" in resp.headers:   # they came from the phone app: back to it
        resp.headers["location"] = f"/auth/app?c={quote(c, safe='')}"
        resp.delete_cookie("zy_app")
        resp.set_cookie("zy_app_ok", c, max_age=120, httponly=True, samesite="lax", secure=google.public_url().startswith("https"))
    tok = accounts.new_session(uid, request.headers.get("user-agent", ""))
    resp.set_cookie(accounts.COOKIE, tok, max_age=accounts.SESSION_DAYS * 86400, httponly=True, samesite="lax",
                    secure=google.public_url().startswith("https"))
    return resp


@app.get("/about")
def about(request: Request):
    return _doc_page(request, "about.html")


@app.get("/privacy")
def privacy(request: Request):
    return _doc_page(request, "privacy.html")


CDN = os.environ.get("ZHIYIN_CDN", "")   # the service in front of the site, if any, named on the privacy page


def _doc_page(request: Request, name: str) -> HTMLResponse:
    uid = accounts.session_uid(request.cookies.get(accounts.COOKIE)) if AUTH else store.OWNER
    lang = i18n.of(uid) if uid else i18n.from_request(request)
    html = _page(name, lang)
    # one block per language: <!--lang:xx--> … <!--/lang-->
    html = re.sub(r"<!--lang:([\w-]+)-->(.*?)<!--/lang-->", lambda m: m.group(2) if m.group(1) == lang else "", html, flags=re.S)
    html = re.sub(r"<!--cdn-->(.*?)<!--/cdn-->", lambda m: m.group(1).replace("{cdn}", escape(CDN)) if CDN else "",
                  html, flags=re.S)
    html = html.replace("{youtube_write_scope}", escape(google.WRITE_SCOPE.rsplit("/", 1)[-1]))
    return HTMLResponse(html, headers={"Cache-Control": HTML_CACHE})


@app.get("/lang")
def pick_lang(request: Request, to: str = "", back: str = "/login"):
    """The language picker on pages shown before signing in."""
    r = RedirectResponse(back if back.startswith("/") and not back.startswith("//") else "/login", 303)
    r.set_cookie(i18n.COOKIE, i18n.norm(to) or "en", max_age=365 * 86400, samesite="lax",
                 secure=google.public_url().startswith("https"))
    return r


@app.get("/login")
def login(request: Request, e: str = ""):
    if AUTH and accounts.session_uid(request.cookies.get(accounts.COOKIE)):
        return RedirectResponse("/", 303)
    return _gate("login", request, error=e)


@app.get("/i/{token}")
def invite_link(token: str, request: Request):
    """A link that opens an account: a friend's invitation, or one a listener made for another of their devices. Anybody
    can send one, so opening it changes nothing: the page says whose account it is, and a press opens it."""
    uid = accounts.redeem(token)
    if not uid:
        return _gate("login", request, error="expired")
    if (accounts.get(uid) or {}).get("google_sub") and google.configured():
        # once a listener is tied to a Google account, a forwarded or leaked link no longer opens it
        return RedirectResponse("/auth/google/start?mode=login", 303)
    cur = accounts.session_uid(request.cookies.get(accounts.COOKIE))
    if cur == uid:
        return RedirectResponse("/", 303)
    with store.as_user(uid):
        n = sum(1 for t in library.load() if not t["long"])
    mine = accounts.get(cur) if cur else None
    it = accounts.get(uid) or {}
    return _gate("switch", request, name=it.get("name") or "", n=n, used=bool(n or it.get("last_seen")), here=bool(mine), token=token,
                 me=(mine or {}).get("name") or "", only=bool(mine and not mine.get("google_sub")))


@app.post("/i/{token}")
def invite_open(token: str, request: Request):
    uid = accounts.redeem(token)
    if not uid or (accounts.get(uid) or {}).get("google_sub") and google.configured():
        return RedirectResponse(f"/i/{quote(token, safe='')}", 303)
    return _signed_in(RedirectResponse("/", 303), uid, request)


@app.post("/auth/logout")
def logout(request: Request):
    accounts.end_session(request.cookies.get(accounts.COOKIE))
    r = JSONResponse({"ok": True})
    r.delete_cookie(accounts.COOKIE)
    return r


# The phone app signs in through the system's browser sheet, where the listener may already be signed in here. It gets
# back a code that works once, for two minutes, and only with the secret whose hash it sent when it opened the sheet.
# Any app may open that sheet, and somebody else may be holding the phone: unless they signed in for it just now, the
# page says whose account it is and waits for a press.
CHALLENGE = r"^[A-Za-z0-9_-]{43}$"


@app.get("/auth/app")
def app_door(request: Request, c: Annotated[str, Query(pattern=CHALLENGE)]):
    uid = accounts.session_uid(request.cookies.get(accounts.COOKIE)) if AUTH else store.OWNER
    if not uid:
        r = RedirectResponse("/login", 303)
        r.set_cookie("zy_app", c, max_age=900, httponly=True, samesite="lax", secure=google.public_url().startswith("https"))
        return r
    if request.cookies.get("zy_app_ok") == c:
        r = _app_code(uid, c)
        r.delete_cookie("zy_app_ok")
        return r
    return _gate("app", request, me=(accounts.get(uid) or {}).get("name") or "", c=c)


@app.post("/auth/app")
def app_yes(request: Request, c: Annotated[str, Query(pattern=CHALLENGE)], other: bool = False):
    uid = accounts.session_uid(request.cookies.get(accounts.COOKIE)) if AUTH else store.OWNER
    if uid and not other:
        return _app_code(uid, c)
    accounts.end_session(request.cookies.get(accounts.COOKIE))   # another account: sign in again, for the app
    r = RedirectResponse("/login", 303)
    r.delete_cookie(accounts.COOKIE)
    r.set_cookie("zy_app", c, max_age=900, httponly=True, samesite="lax", secure=google.public_url().startswith("https"))
    return r


def _app_code(uid: str, c: str) -> Response:
    code = secrets.token_urlsafe(24)
    con = store.db()
    con.execute("delete from kv where k like 'app:%' and json_extract(v, '$.t') < ?", (time.time() - 120,))
    con.commit()
    store.kv_set(f"app:{code}", {"uid": uid, "c": c, "t": time.time()})
    return RedirectResponse(f"zhiyin://in?code={code}", 303)


class AppCode(BaseModel):
    code: str = Field(max_length=64)
    v: str = Field(min_length=43, max_length=128)


@app.post("/auth/app/token")
def app_token(b: AppCode, request: Request):
    st = store.kv_get(f"app:{b.code}")
    con = store.db()
    con.execute("delete from kv where k=?", (f"app:{b.code}",))
    con.commit()
    want = base64.urlsafe_b64encode(hashlib.sha256(b.v.encode()).digest()).rstrip(b"=").decode()
    if not st or time.time() - st["t"] > 120 or not secrets.compare_digest(want, st["c"]):
        raise HTTPException(400, "code")
    accounts.set_prefs(st["uid"], phone=True)   # their songs are looked up on Apple Music from now on
    return {"token": accounts.new_session(st["uid"], request.headers.get("user-agent", "")), "uid": st["uid"]}


def _new_account(request: Request, name: str = "", lang: str | None = None) -> str:
    ref = _ref_cookie(request)
    uid = accounts.create(name)
    accounts.set_prefs(uid, joined=True, at=cards.scramble(_ip(request)), lang=lang or i18n.from_request(request), sync_likes=False, ref=ref)
    store.count("join_ok", ref)
    return uid


def _cookie(r: Response, k: str, v: str, age: int) -> None:
    r.set_cookie(k, v, max_age=age, httponly=True, samesite="lax", secure=google.public_url().startswith("https"))


@app.get("/auth/google/start")
def google_start(request: Request, mode: Literal["connect", "join", "login", "keep"] = "connect", write: int = 0):
    """connect: let a listener's account read their YouTube (write=1: and put likes there).
    join: somebody new, in one step, whose YouTube is read when they allow it and there is still a place for it.
    login: Google says who they are, and nothing else is asked; keep: the same, to tie an account made without Google
    to one, so it can be opened anywhere."""
    if not google.configured():
        raise HTTPException(503, i18n.tr("Google 登录还没配置", i18n.from_request(request)))
    uid = accounts.session_uid(request.cookies.get(accounts.COOKIE)) if AUTH else store.OWNER
    in_app = _inapp(request)
    if in_app:   # on to a real browser
        go = request.url.path + (f"?{request.url.query}" if request.url.query else "")
        if in_app == "line":   # LINE opens a link in the phone's own browser when asked to
            return RedirectResponse(go + ("&" if "?" in go else "?") + "openExternalBrowser=1", 303)
        store.count("inapp", _ref_cookie(request) or _ref_from(request))
        return _gate("outside", request, app=in_app, url=google.public_url().rstrip("/") + go)
    if mode == "join" and uid:
        mode = "connect"
    elif mode in ("connect", "keep") and not uid:
        return RedirectResponse("/login", 303)
    elif mode == "join" and not _joining():
        mode = "login"
    if mode == "join":
        store.count("join_start", _ref_cookie(request))
    has = uid is not None and bool(accounts.prefs(uid).get("yt") or google.connected(uid))
    if mode == "connect" and not (has or _yt_open()):
        mode = "keep"
    youtube = mode == "connect" or mode == "join" and _yt_open()
    asked_write = bool(write)
    # Someone who already reads and writes keeps both: include_granted_scopes only adds.
    write = asked_write or (uid is not None and google.writes_back(uid))
    state = secrets.token_urlsafe(24)
    verifier, challenge = google.pkce()
    con = store.db()
    con.execute("delete from kv where (k like 'oauth:%' or k like 'carry:%') and json_extract(v, '$.t') < ?", (time.time() - 900,))
    con.commit()
    store.kv_set(f"oauth:{state}", {"v": verifier, "mode": mode, "youtube": youtube, "uid": uid, "t": time.time(),
                                    "lang": i18n.from_request(request), "write_on": asked_write})
    hint = (accounts.get(uid) or {}).get("email") if uid else None
    lang = i18n.of(uid) if uid else i18n.from_request(request)
    r = RedirectResponse(google.auth_url(state, challenge, youtube, hint, write=write, lang=lang), 303)
    _cookie(r, "zy_o", state, 900)
    return r


@app.get("/auth/google/callback")
def google_callback(request: Request, state: str = "", code: str = "", error: str = ""):
    st = store.kv_get(f"oauth:{state}") if state else None
    if not st or request.cookies.get("zy_o") != state or time.time() - st["t"] > 900:
        return RedirectResponse("/?google=stale", 303)
    con = store.db()
    con.execute("delete from kv where k=?", (f"oauth:{state}",))
    con.commit()
    mode, here = st["mode"], st["uid"]
    if error or not code:
        if mode == "join":
            store.count("join_cancel", _ref_cookie(request))
        return RedirectResponse("/?google=cancelled" if here or mode == "join" else "/login?e=cancelled", 303)
    tok = google.exchange(code, st["v"])
    c = google.claims(tok["id_token"])
    owner_of = accounts.by_google(c["sub"])
    if here:
        if owner_of and owner_of != here:
            if not _only_hearts(here):
                return RedirectResponse("/?google=taken", 303)
            t = secrets.token_urlsafe(24)
            store.kv_set(f"carry:{t}", {"new": here, "old": owner_of, "t": time.time()})
            return RedirectResponse(f"/auth/google/carry?t={t}", 303)
        uid = here
        if not (accounts.get(uid) or {}).get("google_sub"):
            accounts.only_here(uid, request.cookies.get(accounts.COOKIE))
    else:
        uid = owner_of
        if not uid:
            if not _joining():
                return RedirectResponse("/login?e=unknown", 303)
            w = con.execute("select src from waitlist where sub=?", (c["sub"],)).fetchone()
            uid = _new_account(request, c.get("name", ""), st.get("lang"))
            con.execute("delete from waitlist where sub=?", (c["sub"],))
            con.commit()
            if w and w["src"]:   # they waited for a place once, with the list they came with
                accounts.link_google(uid, c["sub"], c.get("email", ""), c.get("name", ""))
                _use_app(uid, w["src"])
                return _signed_in(RedirectResponse("/", 303), uid, request)
    accounts.link_google(uid, c["sub"], c.get("email", ""), c.get("name", ""))
    said = ""
    if st["youtube"] and google.has_youtube(tok):
        google.save_tokens(uid, tok)
        _yt_granted(uid)
        accounts.set_prefs(uid, google_error=None)
        if google.writes_back(uid) and st.get("write_on"):
            accounts.set_prefs(uid, sync_likes=True)
        con.execute("update outbox set next_try=null where uid=? and done is null", (uid,))
        con.commit()
        _wake.set()
        _read_now(uid)
    elif st["youtube"]:   # Google's page lets people untick it: they are in, and begin another way
        if mode == "join":
            store.count("join_noscope", _ref_cookie(request))
        said = "?google=noscope"
    elif mode == "keep":
        said = "?google=kept"
    r = RedirectResponse(f"/{said}", 303)
    return r if here else _signed_in(r, uid, request)


def _hearts(uid: str) -> int:
    return store.db().execute("select count(*) from feedback where uid=? and action='like'", (uid,)).fetchone()[0]


def _only_hearts(uid: str) -> bool:
    """An account begun by picking songs and nothing more: all there is to it can go along to another."""
    u, d = accounts.get(uid), store.USERS / uid
    return bool(u and not u.get("google_sub") and not u["prefs"].get("netease") and not u["prefs"].get("pages")
                and not any((d / store._PER_USER[k]).exists() for k in ("PROFILE", "ASKS", "SETTINGS", "HISTORY", "ARCHIVE")))


@app.get("/auth/google/carry")
def google_carry(request: Request, t: Annotated[str, Query(max_length=64)]):
    """Somebody with an account picked a few songs on another device before signing in, and then signed in with the
    Google account of the first. Whether those come along is asked, not guessed: the browser may be shared."""
    st = store.kv_get(f"carry:{t}")
    here = accounts.session_uid(request.cookies.get(accounts.COOKIE))
    old = accounts.get(st["old"]) if st else None
    if not old or st["new"] != here or time.time() - st["t"] > 900:
        return RedirectResponse("/", 303)
    with store.as_user(old["id"]):
        n = sum(1 for x in library.load() if not x["long"])
    return _gate("carry", request, name=old.get("name") or "", n=n, k=_hearts(here), t=t)


@app.post("/auth/google/carry")
def google_carry_yes(request: Request, t: Annotated[str, Query(max_length=64)]):
    st = store.kv_get(f"carry:{t}")
    here = accounts.session_uid(request.cookies.get(accounts.COOKIE))
    if not st or st["new"] != here or time.time() - st["t"] > 900 or not accounts.get(st["old"]) or not _only_hearts(here):
        return RedirectResponse("/", 303)
    con = store.db()
    con.execute("delete from kv where k=?", (f"carry:{t}",))
    con.commit()
    _carry(here, st["old"])
    return _signed_in(RedirectResponse("/?google=back", 303), st["old"], request)


def _carry(new: str, old: str) -> None:
    """The hearts, refusals and plays of one account become another's, and the empty one goes. Said about the same
    song twice, the later word counts."""
    con = store.db()
    newer = ("select a.vid from feedback a join feedback b on a.vid=b.vid and b.uid=? where a.uid=? group by a.vid having max(a.ts) {} max(b.ts)")
    con.execute(f"delete from feedback where uid=? and vid in ({newer.format('<=')})", (new, old, new))
    con.execute(f"delete from feedback where uid=? and vid in ({newer.format('>')})", (old, old, new))
    con.execute("delete from kv where k in (select 'unliked:' || ? || ':' || vid from feedback where uid=? and action='like')", (old, new))
    for t in ("feedback", "plays", "shown"):
        con.execute(f"update {t} set uid=? where uid=?", (old, new))
    con.commit()
    accounts.delete(new)
    with store.as_user(old):
        _backfill_likes()
        _start_hearts()


def _read_now(uid: str) -> None:
    """A place their likes are kept was just connected."""
    with store.as_user(uid):
        _backfill_likes()
        try:
            if store.read_json(store.PROFILE) and accounts.get(uid)["status"] == "ready":
                _start("sync", _sync_likes)
            else:
                _start("setup", _setup)
        except HTTPException:
            pass


@app.get("/")
def front(request: Request):
    return _app_page(request, "player.html")


@app.get("/ear")
def ear_page(request: Request):
    """The record of their likes, what their ears are like, and what else they gave us to read."""
    return _app_page(request, "index.html")


def _app_page(request: Request, name: str, card: bool = False, peer: dict | None = None) -> HTMLResponse:
    if not store.is_sample() and not accounts.prefs(store.uid()).get("lang"):
        accounts.set_prefs(store.uid(), lang=i18n.from_request(request))   # a new listener starts in their browser's language
    # YouTube's embed player rejects requests without a Referer (error 153); keep the default
    # strict-origin-when-cross-origin policy and never send no-referrer.
    # the NetEase card is for Chinese readers: a link preview (no language sent) shows it in Chinese
    lang = "zh-Hans" if card and not request.headers.get("accept-language") else i18n.of()
    if peer and not request.headers.get("accept-language"):
        lang = peer.get("lang") or lang      # a chat fetching the preview: the language the friend's record is in
    html = _page(name, lang, card, peer)
    if name == "player.html":
        html = html.replace('data-lang=', f'data-uid="{"" if store.is_sample() else store.uid()}" data-lang=', 1)
    r = HTMLResponse(html, headers={"Referrer-Policy": "strict-origin-when-cross-origin", "Cache-Control": HTML_CACHE})
    if store.is_sample() and not request.cookies.get("zy_r") and _browser(request):
        ref = _ref_from(request)
        store.count("visit", ref)
        r.set_cookie("zy_r", ref, max_age=30 * 86400, httponly=True, samesite="lax", secure=google.public_url().startswith("https"))
    return r


def _back() -> None:
    """What a listener's coming back sets going: newer likes, new songs, a first run that didn't get through, text
    still in the language they left."""
    u = accounts.get()
    if (accounts.prefs() or {}).get("lang_to") and not (_jobs.get((store.uid(), "retell")) or {}).get("running"):
        try:   # a switch whose job was lost (the server restarted): take it up again
            _start("retell", _settle)
        except HTTPException:
            pass
    if u is None or u["status"] == "ready":
        ed = store.read_json(store.EDITION)
        _auto_refresh(ed)
        _top_up(ed)
        _auto_sync()
        if behind := i18n.missing():
            _auto_settle(behind)
    else:
        _resume(u, back=True)


@app.get("/api/state")
def state():
    prof = store.read_json(store.PROFILE) or {}
    lib = store.read_json(store.LIBRARY) or {}
    tracks = lib.get("tracks", [])
    con = store.db()
    fb = [dict(r) for r in con.execute("select vid, action, scope, lane, reason, title, artist, ts from feedback where uid=? "
                                       "order by ts desc limit 200", (store.uid(),))]
    lanes = []
    assign = prof.get("assign", {})
    counts = {}
    for v in assign.values():
        if v:
            counts[v[0]] = counts.get(v[0], 0) + 1
    for l in prof.get("lanes", []):
        lv = settings.lane_view(l)
        lanes.append({k: lv[k] for k in ("key", "name", "english", "blurb", "when", "sound", "langs", "energy",
                                         "core_artists", "avoid", "discovery", "enabled", "note")} | {"size": counts.get(l["key"], 0)})
    timeline = []
    for t in tracks:
        if t["long"]:
            continue
        lane = (assign.get(t["vid"]) or ["none"])[0]
        timeline.append([t["rank"], (t.get("liked_est") or "")[:7], lane, t["title"],
                         t["artists"][0]["name"] if t["artists"] else ""])
    ed = _here(store.read_json(store.EDITION))
    asks = store.read_json(store.ASKS) or []
    behind = {} if store.is_sample() else i18n.missing()
    if not store.is_sample():
        _back()
    out = {
        "portrait": prof.get("portrait"), "lanes": lanes, "focus": prof.get("focus"),
        "set_aside": [{"what": s["what"], "n": len(s["ranks"]), "why": s["why"]} for s in prof.get("set_aside", [])],
        "profile_built": prof.get("built"), "edition": ed,
        "asks": asks, "feedback": fb, "timeline": timeline, "not_me": _not_me_view(tracks),
        "library": {"songs": sum(1 for t in tracks if not t["long"]), "mixes": sum(1 for t in tracks if t["long"]),
                    "synced": lib.get("synced"), "source": tracks[0]["source"] if tracks else None},
        "me": _me(), "jobs": jobs(), "owner_name": "" if store.is_sample() else (accounts.get(store.OWNER) or {}).get("name") or "",
        "stale_lang": bool(behind),   # Claude's text not all in the reader's language yet: the card leaves it off
    }
    # Claude's text in the reader's language (from the translations table when written in the other) and script
    rl, pl = i18n.of(), prof.get("lang", "zh-Hans")
    for k in ("portrait", "lanes", "focus", "set_aside"):
        out[k] = i18n.convert_tree(out[k], (out[k] or {}).get("lang") or pl if k == "portrait" else pl, rl)
    out["edition"] = i18n.convert_tree(ed, (ed or {}).get("lang", "zh-Hans"), rl)
    # editions before 10-27 copied the profile's script into a station's name and lines under the reader's label
    for l in (out["edition"] or {}).get("lanes", []) + [x for x in [(out["edition"] or {}).get("focus")] if x]:
        for k in ("name", "blurb", "when"):
            if k in l:
                l[k] = i18n.localize(l[k], pl, rl)
    out["asks"] = [i18n.convert_tree(a, a.get("lang", "zh-Hans"), rl) for a in out["asks"]]
    # after the translations are found: they are of the reasons as written
    edition.ground([p for l in (out["edition"] or {}).get("lanes", []) for p in l["picks"] + l.get("reserve", [])]
                   + [p for a in out["asks"] for p in a["picks"]])
    for k in ("portrait", "lanes", "focus", "set_aside", "edition", "asks", "feedback", "not_me"):
        out[k] = _for_reader(out[k], rl)
    for row in timeline:
        title, names, _, _ = i18n.song(row[3], [row[4]], None, rl)
        row[3:] = [title, names[0]]
    out["timeline"] = timeline
    return out


def _for_reader(obj, lang: str | None = None):
    """A copy of what goes back to the page, its songs and text as the reader sees them (i18n.for_reader)."""
    return i18n.for_reader(json.loads(json.dumps(obj, ensure_ascii=False)), lang or i18n.of()) if obj is not None else None


def _not_me_view(tracks: list[dict]) -> dict:
    songs = settings.not_me()[0]
    named = {}
    for t in tracks:
        if t["artists"]:
            named.setdefault(fold(t["artists"][0]["name"]), t["artists"][0]["name"])
    listed = [{"vid": t["vid"] if t["vid"] in songs else t["ll"], "title": t["title"],
               "artist": t["artists"][0]["name"] if t["artists"] else ""}
              for t in tracks if t["vid"] in songs or t.get("ll") in songs]
    meta = (store.read_json(store.IMPLICIT) or {}).get("meta", {})   # songs played often, never liked, set aside
    have = {x["vid"] for x in listed}
    listed += [{"vid": v, "title": meta[v]["title"], "artist": (meta[v].get("artists") or [{"name": ""}])[0]["name"],
                "played": True} for v in songs if v in meta and v not in have]
    return {"songs": listed,   # an artist's key is as stored, so taking it back finds it
            "artists": [{"key": a, "artist": named.get(fold(a), a)} for a in settings.load()["not_me"].get("artists", [])]}


class NotMe(BaseModel):
    vid: Vid | None = None
    artist: str | None = Field(None, max_length=200)
    key: str | None = Field(None, max_length=200)   # an artist as stored (folded), to put back
    on: bool = True


@app.post("/api/notme")
def not_me(b: NotMe):
    """A like that isn't the listener's taste: it stays liked, but stops seeding stations and speaking for them."""
    settings.set_not_me(vid=b.vid, artist=fold(b.artist) if b.artist else b.key, on=b.on)
    return {"ok": True, "not_me": _for_reader(_not_me_view([t for t in library.load() if not t["long"]]))}


@app.get("/api/mine")
def mine():
    """The listener's own likes, with how much each is wanted and when it is next due, for the stations to play
    between the new songs (rotation.py)."""
    return _for_reader(rotation.view())


@app.get("/api/find")
def find(q: Annotated[str, Query(max_length=80)] = ""):
    """Their own likes matching what they typed in the ask box, to play one now."""
    assign = (store.read_json(store.PROFILE) or {}).get("assign", {})
    out = []
    for t in library.find(q, 12):
        if (ytm.cached("song", t["vid"]) or {}).get("embed") is False:
            continue   # YouTube won't play it in the page
        out.append({"vid": t["vid"], "title": t["title"], "artists": t["artists"][:3], "album": t.get("album"), "dur": t.get("dur"),
                    "type": t.get("type"), "thumb": (ytm.cached("track", t["vid"]) or {}).get("thumb"),
                    "at": (t.get("liked_est") or "")[:7] or None, "real": t.get("source") in ("google", "163") or bool(t.get("dated")),
                    "lanes": assign.get(t["vid"], []), "long": t.get("long", False)})
    return _for_reader({"songs": out[:8]})


class Hush(BaseModel):
    vid: Vid
    days: float = Field(rotation.HUSH_D, ge=0, le=365)


@app.post("/api/mine/hush")
def mine_hush(b: Hush):
    """One of their likes kept out of the stations for a while ("not for a while"); 0 days lets it back."""
    rotation.hush(b.vid, b.days)
    return {"ok": True}


@app.get("/api/ear")
def ear_view():
    out = ear.build()
    if out["songs"]:
        _want_label()
    nm = settings.not_me()
    out["loves"] = [{k: r.get(k) for k in ("vid", "title", "artists", "thumb", "dur", "days", "plays", "why", "lane")}
                    for r in signals.loves() if not settings.is_not_me(r, nm)][:60]
    h = signals.history()
    out["history"] = {"at": h["at"], "span": h.get("span"), "entries": h.get("entries"), "songs": len(h.get("songs", {}))} if h else None
    a = signals.archive()
    pages = a.get("pages") or [{"key": a.get("key", ""), "same": False}]
    out["archive"] = {"apps": list(dict.fromkeys(p["key"].split(":")[0] for p in pages)), "lists": len(a["lists"]),
                      "albums": sum(x.get("kind") == "album" for x in a["lists"]), "songs": len(a["songs"]),
                      "added": len(accounts.prefs().get("pages") or []), "own": any(p.get("same") for p in pages)} if a.get("songs") else None
    out["pages_max"] = MAX_PAGES
    return _for_reader(out)


@app.post("/api/ear/label")
def ear_relabel():
    """Another name for the listener's taste, when the one they got doesn't sound like them."""
    _start("label", _label)
    return jobs()


@app.get("/api/jobs")
def jobs():
    return {k: _job_view(k) for k in ("refresh", "ask", "sync", "setup", "retell", "label", "history", "lists")}


class RefreshReq(BaseModel):
    lanes: list[str] | None = None   # just these stations; the rest keep the songs not yet heard


@app.post("/api/refresh")
def refresh(body: RefreshReq | None = None):
    only = set(body.lanes) if body and body.lanes else None
    if llm.unavailable():   # new picks come when there is room for them; what plays meanwhile doesn't wait for that
        raise HTTPException(503, i18n.tr("现在有点忙，过一会儿再试"))
    _start("refresh", lambda log: edition.build(log=log, only=only) and None)
    return jobs()


class Ask(BaseModel):
    q: str


ASKS_PER_DAY = 200   # from one address, whoever's accounts they are


@app.post("/api/ask")
def ask_(body: Ask, request: Request):
    q = body.q.strip()
    if not q:
        raise HTTPException(400, "empty")
    if store.uid() != store.OWNER and not _within("ask", _ip(request), ASKS_PER_DAY, 86400):
        raise HTTPException(429, i18n.tr("现在有点忙，过一会儿再试"))
    _start("ask", lambda log: ask.run(q, log=log) and None)
    return jobs()


class AskDel(BaseModel):
    created: float | None = None   # None: all of them


@app.post("/api/ask/delete")
def ask_delete(b: AskDel):
    keep = [a for a in store.read_json(store.ASKS) or [] if b.created is not None and a.get("created") != b.created]
    store.write_json(store.ASKS, keep)
    rl = i18n.of()
    return {"asks": _for_reader([i18n.convert_tree(a, a.get("lang", "zh-Hans"), rl) for a in keep], rl)}


class Feedback(BaseModel):
    vid: Vid
    action: Literal["like", "dislike", "known", "undo"]
    scope: Literal["song", "artist"] = "song"
    lane: str | None = Field(None, max_length=80)
    reason: str | None = Field(None, max_length=500)
    title: str | None = Field(None, max_length=500)
    artist: str | None = Field(None, max_length=500)
    artist_id: str | None = Field(None, pattern=r"^[A-Za-z0-9_-]{0,128}$")


@app.post("/api/feedback")
def feedback(f: Feedback):
    con = store.db()
    prev = con.execute("select action from feedback where uid=? and vid=?", (store.uid(), f.vid)).fetchone()
    con.execute("delete from feedback where uid=? and vid=?", (store.uid(), f.vid))
    if f.action != "undo":
        con.execute("insert into feedback (vid, action, lane, scope, reason, title, artist, artist_id, ts, uid) "
                    "values (?,?,?,?,?,?,?,?,?,?)",
                    (f.vid, f.action, f.lane, f.scope, f.reason, f.title, f.artist, f.artist_id, store.now(), store.uid()))
    if f.action == "like":
        con.execute("delete from kv where k=?", (f"unliked:{store.uid()}:{f.vid}",))
    con.commit()
    sync = None
    # "不要" stays here: a dislike on YouTube would also steer YouTube's own recommendations.
    if f.action == "like":
        sync = _queue_rate(f.vid, "like")
        _start_hearts()
    elif prev and prev["action"] == "like":
        library.unheart(f.vid)
        sync = _queue_rate(f.vid, "none")
    return {"ok": True, "sync": sync}


def _start_hearts() -> None:
    """A song liked here is looked up, and for a listener whose likes live here it joins the library; with enough of
    them their first stations are made without being asked for."""
    uid = store.uid()

    def job(log):
        for r in store.db().execute("select vid from feedback where uid=? and action='like' order by ts desc limit 5", (uid,)).fetchall():
            shelf._quiet(ytm.track, r["vid"])
        u = accounts.get(uid)
        if not u or _can_read(u) or store.read_json(store.PROFILE) or not library.adopt():
            return
        n = sum(1 for t in library.load() if not t["long"])
        if n >= MIN_LIKES:
            _start("setup", _setup)
        elif u["status"] == "new":
            accounts.set_status(uid, "thin")
    try:
        _start("hearts", job)
    except HTTPException:
        pass   # the one running, or the next, takes it in


class Play(BaseModel):
    vid: Vid
    lane: str | None = Field(None, max_length=80)
    # start; how it ended: skip (Next before the half-minute mark), stop (left that early another way: a station, a
    # song from the list, a comparison, the page closing), left (after the mark), done, error (YouTube wouldn't play
    # it); along the way: replay (back to its start), away (the page went to the background, a checkpoint)
    ev: Literal["start", "skip", "stop", "left", "done", "error", "replay", "away"] = "start"
    pos: float = Field(0, ge=0, le=86400)
    dur: float | None = Field(None, ge=0, le=86400)
    # who chose the song: auto (the one before ended), next, prev, pick (from the list), station, ask, ear, compare,
    # loop (the same song again, on repeat)
    src: Literal["auto", "next", "prev", "pick", "station", "ask", "ear", "compare", "resume", "find", "loop"] | None = None
    idle: float | None = Field(None, ge=0)   # seconds since anyone touched the page
    vis: Literal["visible", "hidden"] | None = None
    test: bool = False   # a check run by the operator, kept out of every count
    fit: float | None = Field(None, ge=0, le=1)   # what the page showed with the song (start only)
    slot: int | None = Field(None, ge=-1, le=200)
    fam: int | None = Field(None, ge=0, le=2)
    probe: Literal["low", "graph"] | None = None
    code: int | None = Field(None, ge=0, le=999)   # YouTube's reason, with an error
    via: Literal["youtube", "apple"] | None = None   # what sounded it: the phone app has two players
    kind: Literal["fav", "again"] | None = None   # one of their own likes, woven in between new songs (rotation.py)
    title: str | None = Field(None, max_length=300)
    artist: str | None = Field(None, max_length=200)


@app.post("/api/play")
def play(p: Play):
    con = store.db()
    con.execute("insert into plays (vid, lane, ts, ev, pos, uid, title, artist, src, dur, idle, vis, test, fit, slot, fam, probe, kind, code, via)"
                " values (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (p.vid, p.lane, store.now(), p.ev, p.pos, store.uid(), p.title, p.artist, p.src, p.dur, p.idle, p.vis,
                 int(p.test), p.fit, p.slot, p.fam, p.probe, p.kind, p.code, p.via))
    con.commit()
    if p.ev == "error" and not p.test:
        return {"ok": True, "drop": _wont_play()}
    return {"ok": True}


def _here(ed: dict | None) -> dict | None:
    """The edition without the songs YouTube won't play where this listener is, as far as is known now."""
    if not ed or store.is_sample():
        return ed
    at = where.places(fetch=False)
    lanes = [{**l, **{k: where.sift(l[k], fetch=False, at=at) for k in ("picks", "reserve") if l.get(k)}} for l in ed["lanes"]]
    return {**ed, "lanes": lanes}


THIN = 4   # a station with fewer songs left than this gets new ones


def _wont_play() -> list[str]:
    """A song just failed. The others waiting that will fail for the same reason, so the page can take them out
    before the listener meets them one by one; a station left nearly empty is filled again."""
    ed = store.read_json(store.EDITION) or {"lanes": []}
    at = where.places()
    drop, thin = [], set()
    for l in ed["lanes"]:
        songs = l["picks"] + l.get("reserve", [])
        left = {s["vid"] for s in where.sift(songs, at=at)}
        drop += [s["vid"] for s in songs if s["vid"] not in left]
        if len(left) < min(THIN, len(songs)):
            thin.add(l["key"])
    mine = [t for t in library.load() if not t["long"]]
    left = {t["vid"] for t in where.sift(mine, fetch=False, at=at, own=True)}
    drop += [t["vid"] for t in mine if t["vid"] not in left]
    p = accounts.prefs()
    if thin and not llm.unavailable() and time.time() - p.get("refilled", 0) > REFILL_H * 3600:
        try:
            _start("refresh", lambda log: edition.build(log=log, only=thin) and None)
            accounts.set_prefs(store.uid(), refilled=time.time())
        except HTTPException:
            pass
    return drop


class HistoryReq(BaseModel):
    # per song: [vid, plays, days, first day, last day, recency-weighted days, title, artist], made in the browser
    songs: list[list[str | int | float]] = Field(max_length=30000)
    span: list[str] = Field(max_length=2)
    entries: int = Field(ge=0)


@app.post("/api/history")
def history_import(h: HistoryReq):
    """A YouTube Music history the listener exported with Google Takeout. The page reads the file and sends only
    what is listed above for songs played at least twice; the file itself is never uploaded."""
    rows = []
    for s in h.songs:
        if len(s) != 8 or not re.fullmatch(r"[A-Za-z0-9_-]{11}", str(s[0])):
            continue
        vid, n, days, first, last, rw, title, artist = s
        try:
            rows.append([vid, int(n), int(days), str(first)[:10], str(last)[:10], float(rw), str(title)[:200], str(artist)[:120]])
        except (TypeError, ValueError):
            continue
    out = signals.save_history(rows, [str(x)[:10] for x in h.span], h.entries)
    if store.read_json(store.PROFILE):
        try:
            _start("history", lambda log: {"loves": len(signals.refresh(store.read_json(store.PROFILE), log))})
        except HTTPException:
            pass
    return {"ok": True, "songs": len(out["songs"]), "jobs": jobs()}


MAX_PAGES = 10


class PageReq(BaseModel):
    link: Annotated[str, Field(max_length=2000)]


@app.post("/api/lists")
def lists_add(b: PageReq):
    """A NetEase or QQ Music profile of theirs, for the lists they keep there: the profile reads them, and their songs
    are never recommended as new (signals.read_lists)."""
    if store.is_sample():
        raise HTTPException(403)
    try:
        page = library.page_of(b.link)
    except netease.Unreadable as e:
        raise HTTPException(422, _why(e, i18n.of())) from None
    if page == library.app_page():
        raise HTTPException(409, i18n.tr("这是你的喜欢来自的主页，上面的歌单已经读进来了"))
    uid = store.uid()
    accounts.set_prefs(uid, pages=[*[p for p in accounts.prefs(uid).get("pages") or [] if p != page], page][-MAX_PAGES:])
    _start("lists", lambda log: _read_pages(log, page))
    return {"jobs": jobs()}


@app.post("/api/lists/delete")
def lists_delete():
    """The pages they added are forgotten, with their lists; the rest of the page their likes come from stays."""
    accounts.set_prefs(store.uid(), pages=[])
    _start("lists", _read_pages)
    return {"jobs": jobs()}


def _read_pages(log, added: str | None = None) -> dict:
    """Every page they keep lists on, read again, then the portrait written again with them. A page just added that
    can't be read, or shows nobody any list, is taken off again."""
    uid = store.uid()
    try:
        got = signals.read_lists(log, force=True, strict=True)
        if added and not next((p["lists"] for p in got.get("pages", []) if p["link"] == added), 0):
            raise ValueError(i18n.tr("这个主页上没有别人看得到的歌单"))
    except Exception as e:
        if added:
            accounts.set_prefs(uid, pages=[p for p in accounts.prefs(uid).get("pages") or [] if p != added])
        if isinstance(e, netease.Unreadable):
            raise ValueError(_why(e, i18n.of())) from None
        raise
    if store.read_json(store.PROFILE) and not llm.unavailable():
        log(i18n.tr("按这些歌单重写口味描述"))
        try:
            profile.rewrite_portrait()
        except Exception:   # noqa: BLE001 - the lists count from now on; the portrait catches up at the next rebuild
            traceback.print_exc()
    return {"lists": len(got.get("lists", [])), "songs": len(got.get("songs", []))}


@app.post("/api/history/delete")
def history_delete():
    signals.forget_history()
    if store.read_json(store.PROFILE):
        try:
            _start("history", lambda log: {"loves": len(signals.refresh(store.read_json(store.PROFILE), log))})
        except HTTPException:
            pass
    return {"ok": True, "jobs": jobs()}


@app.get("/api/quality")
def quality_view(days: int = Query(14, ge=1, le=365)):
    prof = store.read_json(store.PROFILE) or {}
    pl, rl = prof.get("lang", "zh-Hans"), i18n.of()
    return {**quality.report(days), "names": {l["key"]: i18n.typeset(i18n.localize(l["name"], pl, rl), rl) for l in prof.get("lanes", [])}}


class LaneSetting(BaseModel):
    key: str
    enabled: bool | None = None
    note: str | None = Field(None, max_length=300)   # their own words for the station, read by its screen and editor


@app.post("/api/settings/lane")
def lane_setting(s: LaneSetting):
    cur = settings.load()
    o = cur["lanes"].setdefault(s.key, {})
    if s.enabled is not None:
        o["enabled"] = s.enabled
    if s.note is not None:
        o["note"] = " ".join(s.note.split())
    settings.save(cur)
    return {"ok": True}


class PlaylistReq(BaseModel):
    name: str
    vids: list[Vid]


@app.post("/api/playlist")
def playlist(p: PlaylistReq):
    uid = store.uid()
    if not (google.configured() and google.connected(uid)):
        raise HTTPException(400, i18n.tr("先在设置里连接 YouTube Music"))
    if not google.writes_back(uid):
        raise HTTPException(400, i18n.tr("先在设置里打开「同步喜欢」，知音才能往 YouTube 写歌单"))
    vids = list(dict.fromkeys(p.vids))[:30]
    now, lang = dt.datetime.now(), i18n.of()
    date = now.strftime("%b %-d") if lang == "en" else f"{now.month}月{now.day}日"
    title = i18n.tr("知音 · {name} · {date}", name=p.name, date=date)
    try:
        pid = google.create_playlist(uid, title, i18n.tr("知音挑的歌"), vids)
    except google.QuotaExceeded:
        raise HTTPException(429, i18n.tr("YouTube 今天不收新歌单了，{at} 后再存", at=_quota_reset()))
    except (google.Revoked, google.NotConnected):
        raise HTTPException(401, i18n.tr("YouTube Music 的连接失效了，在设置里重新连接"))
    except httpx.HTTPError as e:
        raise HTTPException(502, i18n.tr("YouTube 拒绝了请求：{e}", e=e))
    return {"url": f"https://music.youtube.com/playlist?list={pid}", "title": title}


@app.post("/api/setup")
def setup():
    u = accounts.get()
    if not u or u["status"] not in ("thin", "error", "new") or not (_can_read(u) or library.load()):
        raise HTTPException(400, i18n.tr("现在不需要重新准备"))
    _start("setup", _setup)
    return jobs()


@app.post("/api/sync")
def sync():
    if not _can_read(accounts.get() or {"id": store.uid(), "prefs": {}}):
        raise HTTPException(400, i18n.tr("还没连接 YouTube Music"))
    _start("sync", _sync_likes)
    return jobs()


@app.get("/api/warmup")
def warmup():
    """Something to listen to in the first minutes, before the stations exist: radios from the newest likes."""
    nm = settings.not_me()
    tracks = [t for t in library.load() if not t["long"] and t["type"] in ("ATV", "OMV") and not settings.is_not_me(t, nm)][:3]
    mine = set()
    if not tracks and _app_likes():
        # still matching: the newest few likes, found on YouTube Music the same way (the import reuses the lookups)
        for x in (store.read_json(store.GLIMPSE) or {}).get("songs", [])[:8]:
            h = library.match_app({"title": x["title"], "artists": [{"name": x["artist"]}], "dur": x["dur"],
                                   "ne_ar": x.get("ne_ar", []), "source": x.get("source")})
            if h and h["type"] in ("ATV", "OMV"):
                tracks.append(h)
                if len(tracks) == 3:
                    break
    elif not tracks and google.configured() and google.connected():
        # Still importing: the first page of likes is enough to start.
        items = google.likes(store.uid(), pages=1)
        mine = {it["vid"] for it in items}
        info = google.videos(store.uid(), [it["vid"] for it in items[:12]])
        tracks = [{"vid": it["vid"], "title": info[it["vid"]]["title"], "artists": [{"name": info[it["vid"]]["channel"]}]}
                  for it in items[:12] if info.get(it["vid"], {}).get("cat") == google.MUSIC_CATEGORY
                  and info[it["vid"]]["dur"] <= 600][:3]
    known = candidates.Known(library.load(), {})
    radios = [ytm.radio(t["vid"])["tracks"] for t in tracks]
    out, seen = [], set()
    for i in range(50):
        for r in radios:
            if i < len(r):
                t = r[i]
                if (t["vid"] in seen or t["vid"] in mine or t["type"] == "UGC" or not (90 <= (t["dur"] or 0) <= 600)
                        or is_version(t["title"]) or known.reject(t)):
                    continue
                seen.add(t["vid"])
                fam = known.artist_familiarity(t["artists"])
                out.append(edition._public({**t, "familiar": fam, "knows": None if fam else known.artist_known(t["artists"]),
                                            "fit": 0, "sources": ["radio"], "via": []}))
    return _for_reader({"name": i18n.tr("先听着"), "sub": i18n.tr("从你最近的喜欢出发"), "tracks": out[:30],
                        "seeds": [display_title(t["title"], t["artists"]) for t in tracks]})


class Toggle(BaseModel):
    on: bool


_lang_lock = threading.Lock()   # a switch asked for and one taking effect don't overwrite each other


class LangReq(BaseModel):
    lang: str


@app.post("/api/account/lang")
def account_lang(b: LangReq):
    """A switch happens at once when nothing Claude wrote needs putting into the new language; otherwise the page stays
    in the old one until all of it is (_settle, a few seconds), then turns over whole: never half in each."""
    lang = i18n.norm(b.lang)
    if not lang:
        raise HTTPException(400, "lang")
    uid = store.uid()
    with _lang_lock:
        if lang == i18n.of():
            accounts.set_prefs(uid, lang_to=None)   # back to the one in use: a switch still being prepared is off
            later = False
        elif later := bool(i18n.missing(lang)) and not llm.unavailable():
            accounts.set_prefs(uid, lang_to=lang)
        else:
            accounts.set_prefs(uid, lang=lang, lang_to=None)
    if later:
        try:
            _start("retell", _settle)
        except HTTPException:
            pass   # already filling: it takes up lang_to when it ends
    js = jobs()   # before _me(): a fill ending between the two would otherwise look finished with the switch still waiting
    r = JSONResponse({"me": _me(), "jobs": js})
    r.set_cookie(i18n.COOKIE, lang, max_age=365 * 86400, samesite="lax", secure=google.public_url().startswith("https"))
    return r


def _settle(log):
    """Fill the translations the listener's language (or the one they are switching to) lacks; a switch waiting on them
    then happens, also when Claude failed (the rest is filled in later), so a choice is never left hanging."""
    uid = store.uid()
    while True:
        p = accounts.prefs(uid) or {}
        to = p.get("lang_to") or p.get("lang") or i18n.of()
        try:
            out, err = i18n.fill(log, to), None
            for _ in range(2):   # a build that ended meanwhile wrote more in the old language
                if not set(i18n.missing(to)) - set(out["left"]):
                    break
                out = i18n.fill(log, to)
        except Exception as e:   # noqa: BLE001 - raised below once nothing else is waiting
            out, err = None, e
        with _lang_lock:
            if (accounts.prefs(uid) or {}).get("lang_to") == to:
                accounts.set_prefs(uid, lang=to, lang_to=None)
            p = accounts.prefs(uid) or {}
        if (p.get("lang_to") or p.get("lang")) == to:   # else they picked another meanwhile: that one next
            if err:
                raise err
            return out


def _auto_settle(behind: dict):
    """Text written in the language a build started in, after the listener switched, or left untranslated when Claude
    failed: filled in on their next visit. After a failure, or lines Claude twice left out, it waits an hour."""
    uid = store.uid()
    if any(j["running"] for (u, _), j in list(_jobs.items()) if u == uid):   # its _catch_up fills it in as it ends
        return
    j = _jobs.get((uid, "retell"))
    if j and time.time() - j.get("ended", 0) < 3600 and (j["error"] or set(behind) <= set((j["result"] or {}).get("left", []))) \
            or llm.unavailable():
        return
    try:
        _start("retell", _settle)
    except HTTPException:
        pass


@app.post("/api/account/sync-likes")
def account_sync_likes(t: Toggle):
    if t.on and google.connected() and not google.writes_back():
        return {**_me(), "grant": "/auth/google/start?mode=connect&write=1"}   # Google asks once more, for writing
    accounts.set_prefs(store.uid(), sync_likes=t.on)
    if t.on:
        _backfill_likes()
    return _me()


@app.post("/api/account/device")
def account_device():
    """A sign-in link for another device of the same listener, until they sign in with Google."""
    if (accounts.get() or {}).get("google_sub"):
        raise HTTPException(409, i18n.tr("用同一个 Google 账号登录就行"))
    tok = accounts.invite((accounts.get() or {}).get("name") or "", uid=store.uid())
    return {"url": f"{google.public_url()}/i/{tok}", "days": accounts.INVITE_DAYS}


@app.post("/api/account/disconnect")
def account_disconnect():
    google.disconnect(store.uid())
    return _me()


@app.post("/api/account/delete")
def account_delete(request: Request):
    uid = store.uid()
    if uid == store.OWNER:
        raise HTTPException(400, i18n.tr("主人的数据不能在这里删"))
    google.disconnect(uid)
    accounts.delete(uid)
    r = JSONResponse({"ok": True})
    r.delete_cookie(accounts.COOKIE)
    return r


class LinkReq(BaseModel):
    link: Annotated[str, Field(max_length=2000)]
    token: Annotated[str, Field(max_length=2000)] = ""


def _read_app(link: str, lang: str) -> dict:
    try:
        return library.app_likes(link)
    except netease.Unreadable as e:
        raise HTTPException(422, _why(e, lang)) from None


def _use_app(uid: str, link: str, got: dict | None = None) -> None:
    """This listener's NetEase or QQ Music likes count from now on. Another list of the same kind takes the place of
    the one before; what they like on YouTube or liked here stays."""
    was = (accounts.prefs(uid).get("netease") or {}).get("link")
    with store.as_user(uid):
        if was and was != link:
            library.drop(library.app_of(was))
        accounts.set_prefs(uid, netease={"link": link, **({"key": got["key"]} if got else {})}, setup_fails=None, setup_issue=None)
        if was and was != link and store.read_json(store.PROFILE):
            accounts.set_prefs(uid, remake=True)   # the stations were made from the other list: they play on until there are new ones
        try:
            if store.read_json(store.PROFILE) and not accounts.prefs(uid).get("remake"):
                _start("sync", _sync_likes)
            else:
                _start("setup", lambda log: _setup(log, got))
        except HTTPException:
            accounts.set_status(uid, "building")   # what runs now doesn't know of it: it starts again when that ends


@app.post("/api/netease")
def app_use(b: LinkReq):
    """A listener's NetEase or QQ Music likes, next to whatever they have here already."""
    u = accounts.get()
    if store.is_sample() or not u:
        raise HTTPException(403)
    got = _read_app(b.link, i18n.of())
    _use_app(u["id"], library.app_link(got["key"]), got)
    return {"me": _me(), "jobs": jobs()}


@app.post("/api/netease/drop")
def app_drop():
    """The NetEase or QQ Music list stops counting, and its songs leave."""
    uid, ne = store.uid(), _app_likes()
    if ne:
        accounts.set_prefs(uid, netease=None, remake=None)
        library.drop(library.app_of(ne))
        if accounts.get(uid)["status"] == "error" and store.read_json(store.PROFILE):
            accounts.set_status(uid, "ready")   # the stations there go on, with what is left to learn from
        try:
            if accounts.prefs(uid).get("pages"):   # the other lists on that profile are no longer theirs to count
                _start("lists", _read_pages)
            else:
                signals.read_lists()
            if _youtube(uid) and store.read_json(store.PROFILE):   # what was liked in both places comes back from there
                _start("sync", _sync_likes)
        except HTTPException:
            pass
    return {"me": _me()}


LINK_JOINS_PER_DAY = 100   # each may cost a dollar or two of Claude; the pool is the real ceiling
STARTS_PER_DAY = 500       # an account with nothing in it costs nothing


@app.post("/api/card/follow")
def card_follow(b: LinkReq, request: Request):
    """From a NetEase or QQ Music list to an account. The link is the way in: no Google, which most listeners of these
    apps can't reach or don't have. This browser's session is how they come back, and a Google account or a link for
    another device, whenever they want one."""
    lang = i18n.from_request(request)
    if AUTH and accounts.session_uid(request.cookies.get(accounts.COOKIE)):
        app_use(b)
        return {"go": "/"}
    if not _joining():
        raise HTTPException(403, i18n.tr("现在只能通过朋友的邀请加入", lang))
    got = _read_app(b.link, lang)
    if not _within("join", _ip(request), LINK_JOINS_PER_DAY, 86400):
        raise HTTPException(429, i18n.tr("现在有点忙，过一会儿再试", lang))
    store.count(f"join_{got['key'].split(':')[0]}", _ref_cookie(request))
    uid = _new_account(request)
    _use_app(uid, library.app_link(got["key"]), got)
    return _signed_in(JSONResponse({"go": "/"}), uid, request)


@app.post("/api/start")
def start_bare(request: Request):
    """An account with nothing in it: it begins with the songs they like here."""
    if AUTH and accounts.session_uid(request.cookies.get(accounts.COOKIE)):
        return {"ok": True}
    lang = i18n.from_request(request)
    if not _joining():
        raise HTTPException(403, i18n.tr("现在只能通过朋友的邀请加入", lang))
    if not _within("start", _ip(request), STARTS_PER_DAY, 86400):
        raise HTTPException(429, i18n.tr("现在有点忙，过一会儿再试", lang))
    store.count("join_here", _ref_cookie(request))
    uid = _new_account(request)
    return _signed_in(JSONResponse({"ok": True, "uid": uid}), uid, request)


class InviteReq(BaseModel):
    name: str = ""


def _owner_only():
    if store.uid() != store.OWNER:
        raise HTTPException(403, i18n.tr("只有主人可以邀请"))


@app.post("/api/invite")
def invite(body: InviteReq):
    _owner_only()
    if not llm.API_KEY:
        raise HTTPException(409, i18n.tr("先在服务器上配置 Claude API key：你的 Claude 订阅只能你自己用"))
    name = body.name.strip()[:20]
    if not name:
        raise HTTPException(400, i18n.tr("写个名字"))
    tok = accounts.invite(name)
    return {"url": f"{google.public_url()}/i/{tok}", "days": accounts.INVITE_DAYS}


@app.get("/api/users")
def users():
    _owner_only()
    out = []
    for u in accounts.users():
        if u["id"] == store.OWNER:
            continue
        with store.as_user(u["id"]):
            lib = store.read_json(store.LIBRARY) or {}
        out.append({"name": u["name"], "status": u["status"], "last_seen": u["last_seen"], "created": u["created"],
                    "songs": sum(1 for t in lib.get("tracks", []) if not t["long"]), "usd7": llm.spent(u["id"])})
    return {"users": out}


# ---------- the operator's back office (admin.py): to anybody else it isn't there ----------
def _back_office():
    if store.is_sample() or store.uid() != store.OWNER:
        raise HTTPException(404)


@app.get("/admin")
def admin_page():
    _back_office()
    html = (WEB / "admin.html").read_text(encoding="utf-8")
    for f in ("admin.css", "admin.js"):
        html = html.replace(f"/static/{f}", f"/static/{f}?v={int((WEB / f).stat().st_mtime)}")
    return HTMLResponse(html, headers={"Cache-Control": "no-store", "X-Robots-Tag": "noindex"})


@app.get("/player")
def player_page():
    return RedirectResponse("/", 303)   # where the front page was tried out first


@app.get("/api/admin")
def admin_data():
    _back_office()
    jobs_ = [{"uid": uid, "kind": kind, "running": j["running"], "started": j["started"], "ended": j.get("ended"), "failed": bool(j["error"])}
             for (uid, kind), j in list(_jobs.items())]
    return JSONResponse(admin.everything({"of": SEATS, "left": _yt_places(), "open": _joining()}, jobs_),
                        headers={"Cache-Control": "no-store"})


class AdminAsk(BaseModel):
    q: Annotated[str, Field(max_length=500)] = ""
    sql: Annotated[str, Field(max_length=4000)] = ""


@app.post("/api/admin/ask")
def admin_ask(b: AdminAsk):
    _back_office()
    try:
        return admin.run_sql(b.sql) if b.sql.strip() else admin.ask(b.q.strip())
    except (sqlite3.Error, ValueError) as e:
        raise HTTPException(422, f"这条查询跑不通：{e}") from None
    except RuntimeError as e:
        raise HTTPException(503, str(e)) from None


class AdminDo(BaseModel):
    what: Literal["later", "undo_later", "name", "retry", "letters", "told", "find", "delete"]
    key: Annotated[str, Field(max_length=200)] = ""
    text: Annotated[str, Field(max_length=200)] = ""
    nos: Annotated[list[int], Field(max_length=100)] = []


@app.post("/api/admin/do")
def admin_do(b: AdminDo):
    _back_office()
    if b.what in ("later", "undo_later"):
        admin.later(b.key, b.what == "later")
    elif b.what == "name":
        return {"refs": admin.name_source(b.key, b.text)}
    elif b.what == "letters":
        return {"letters": admin.letters()}
    elif b.what == "told":
        store.kv_set("admin:told", time.time())
    elif b.what == "find":
        return {"no": admin.find(b.text)}
    elif b.what == "retry":
        started = 0
        for no in b.nos:
            uid = admin.uid_of(no)
            u = accounts.get(uid) if uid and uid != store.OWNER else None
            if not u or u["status"] != "error" or not _can_read(u):
                continue
            accounts.set_prefs(uid, setup_fails=0)
            with store.as_user(uid):
                try:
                    _start("setup", _setup)
                    started += 1
                except HTTPException:
                    pass   # one is under way
        return {"started": started}
    elif b.what == "delete":
        uid = admin.uid_of(b.nos[0]) if len(b.nos) == 1 else None
        if not uid or uid == store.OWNER:
            raise HTTPException(404)
        google.disconnect(uid)
        accounts.delete(uid)
    return {"ok": True}


def _worker_ok(request: Request) -> bool:
    return bool(WORKER_TOKEN) and hmac.compare_digest(request.headers.get("x-worker-token", ""), WORKER_TOKEN)


def _worker(request: Request):
    if not _worker_ok(request):
        raise HTTPException(403, "worker token")


@app.get("/api/worker/wanted")
def worker_wanted(request: Request, limit: int = 150):
    _worker(request)
    return audio.wanted(limit)


@app.get("/api/worker/llm")
def worker_llm(request: Request, wait: float = 25, have: str | None = None):
    """The owner's Claude calls, for a server without a Claude login of its own (long poll)."""
    _worker(request)
    return llm.take(min(max(wait, 0), 25), None if have is None else set(filter(None, have.split(","))))


class WorkerAnswer(BaseModel):
    data: dict | None = None
    usd: float = Field(0, ge=0, le=50, allow_inf_nan=False)
    tok: list[Annotated[int, Field(ge=0, le=10_000_000)]] | None = Field(None, min_length=4, max_length=4)
    error: str | None = None


@app.post("/api/worker/llm/{jid}")
def worker_llm_answer(request: Request, jid: str, body: WorkerAnswer):
    _worker(request)
    if body.error is not None or body.data is None:
        llm.answer(jid, {"error": body.error or "empty answer from the worker", "usd": body.usd})
    else:
        llm.answer(jid, {"data": body.data, "usd": body.usd, "tok": body.tok})
    return {"ok": True}


class WorkerResult(BaseModel):
    audio: list[dict]
    text: list[dict] = []


@app.post("/api/worker/result")
def worker_result(request: Request, body: WorkerResult):
    _worker(request)
    n = audio.accept(body.audio, body.text)

    def redo():
        for u in accounts.users():
            with store.as_user(u["id"]):
                try:
                    edition.redecorate()
                except Exception:
                    traceback.print_exc()
    if n:
        threading.Thread(target=redo, daemon=True).start()
    return {"ok": True, "vectors": n}


class QueueReq(BaseModel):
    vids: list[Vid]


@app.post("/api/queue-link")
def queue_link(q: QueueReq, request: Request):
    """Anonymous temporary playlist: youtube.com/watch_videos answers 303 with a TLGG list id that
    music.youtube.com also plays (and offers to save). No account access needed."""
    import httpx
    from urllib.parse import parse_qs, urlparse
    if not _within("queue", _ip(request), 200, 3600):
        raise HTTPException(429, i18n.tr("现在有点忙，过一会儿再试", i18n.from_request(request)))
    vids = q.vids[:50]
    r = httpx.get("https://www.youtube.com/watch_videos", params={"video_ids": ",".join(vids)},
                  follow_redirects=False, timeout=15)
    lst = parse_qs(urlparse(r.headers.get("location", "")).query).get("list", [None])[0]
    if not lst:
        raise HTTPException(502, i18n.tr("YouTube 没有返回临时播放列表"))
    return {"url": f"https://music.youtube.com/watch?v={vids[0]}&list={lst}"}


@app.get("/api/img")
def img(u: str):
    """Same-origin copy of a cover so the page can read its pixels for the ambient colour."""
    import httpx
    try:
        data = ytm.cover_bytes(u)
    except ValueError:
        raise HTTPException(400, "host")
    except httpx.HTTPStatusError as e:
        raise HTTPException(404 if e.response.status_code == 404 else 502, "img")
    except httpx.HTTPError:
        raise HTTPException(502, "img")
    kind = "image/webp" if data[8:12] == b"WEBP" else "image/png" if data[:4] == b"\x89PNG" else "image/jpeg"
    return Response(data, media_type=kind, headers={"Cache-Control": "max-age=2592000, immutable"})


@app.get("/api/more")
def more(vid: Annotated[str, Query(pattern=VID)], exclude: str = ""):
    """Keep going from one song: its YouTube Music radio, minus what the listener has or has refused."""
    prof = store.read_json(store.PROFILE) or {}
    known = candidates.Known(library.load(), prof)
    skip = set(filter(None, exclude.split(",")))
    r = ytm.radio(vid)
    src = r["tracks"][0] if r["tracks"] and r["tracks"][0]["vid"] == vid else None
    via = display_title(src["title"], src["artists"]) if src else ""
    out = []
    for t in r["tracks"]:
        if t["vid"] == vid or t["vid"] in skip or not (90 <= (t["dur"] or 0) <= 600) or is_version(t["title"]):
            continue
        if known.reject(t) not in (None, "shown"):
            continue
        fam = known.artist_familiarity(t["artists"])
        out.append(edition._public({**t, "familiar": fam, "knows": None if fam else known.artist_known(t["artists"]),
                                    "fit": 0, "sources": ["radio"], "via": [],
                                    "reason": i18n.tr("沿着〈{s}〉的电台继续", s=via) if via else ""}))
        if len(out) >= 25:
            break
    return _for_reader({"tracks": where.sift(out)[:15]})


_sample_home: dict[tuple, tuple[float, dict]] = {}


@app.get("/api/home")
def home():
    """Everything a player shows (shelf.py): the library, today's list, the kinds, the songs waiting to be met."""
    if store.is_sample():
        k = (store.uid(), i18n.of(), time.strftime("%Y-%m-%d"))
        if k not in _sample_home or time.time() - _sample_home[k][0] > 1800:
            for old in [x for x in _sample_home if x[2] != k[2]]:
                del _sample_home[old]
            _sample_home[k] = time.time(), shelf.home()
        return {**_sample_home[k][1], "me": _me()}
    if not (accounts.prefs() or {}).get("player"):
        accounts.set_prefs(store.uid(), player=True)   # from now on their songs are matched in the background
    _back()
    return {**shelf.home(), "me": _me(), "job": _job_view("setup")}


@app.get("/api/me")
def me():
    """Who is listening and how far their first run has got, for the page to ask often."""
    return {"me": _me(), "job": _job_view("setup"), "jobs": jobs()}


@app.get("/api/near")
def near(lane: Annotated[str, Query(max_length=80)] = "", vid: Annotated[str, Query(pattern=r"^[A-Za-z0-9_-]{0,64}$")] = "", skip: Annotated[str, Query(max_length=8000)] = ""):
    """Songs they haven't got, near one kind of music or one song."""
    return {"songs": shelf.near(lane or None, vid or None, [v for v in skip.split(",") if v])}


@app.get("/api/hidden")
def hidden():
    """What they turned away, to take back (feedback "undo", mine/hush 0)."""
    return shelf.refused()


Id = Annotated[str, Query(pattern=r"^[A-Za-z0-9_-]{4,64}$")]


@app.get("/api/catalog/search")
def catalog_search(q: Annotated[str, Query(min_length=1, max_length=120)]):
    return shelf.search(q.strip())


@app.get("/api/catalog/fold")
def catalog_fold(q: Annotated[str, Query(max_length=120)]):
    """A search as the shelf's own keys are written, Traditional characters included."""
    return {"q": fold(q)}


@app.get("/api/catalog/artist")
def catalog_artist(id: Id):
    if not (a := shelf.artist(id)):
        raise HTTPException(404, "artist")
    return a


@app.get("/api/catalog/album")
def catalog_album(id: Id):
    if not (a := shelf.album(id)):
        raise HTTPException(404, "album")
    return a


@app.get("/api/asks")
def asks():
    j = _jobs.get((store.uid(), "ask")) or {}
    return {"asks": shelf.asks(), "running": bool(j.get("running")), "error": j.get("error") or None}


class Unlike(BaseModel):
    vid: Vid
    back: bool = False   # they changed their mind


@app.post("/api/unlike")
def unlike(b: Unlike):
    """One of the likes they came with, taken back; it goes from YouTube too when writing there is on."""
    con, uid = store.db(), store.uid()
    if b.back:
        rec = store.kv_get(f"unliked:{uid}:{b.vid}")
        rec = rec if rec and rec.get("vid") else None
        with library.LOCK:
            if rec and all(t["vid"] != rec["vid"] for t in library.load()):
                lib = library.load()
                put = {k: v for k, v in rec.items() if k not in ("at", "half")}
                if any(t["rank"] == put["rank"] for t in lib):   # a newer like was given its place
                    put["rank"] = min(t["rank"] for t in lib) - 1
                library.save(sorted([*lib, put], key=lambda t: t["rank"]))
        con.execute("delete from kv where k=?", (f"unliked:{uid}:{b.vid}",))
        con.execute("delete from feedback where uid=? and vid=? and action='known'", (uid, b.vid))
        con.commit()
        return {"ok": bool(rec), "sync": _queue_rate(rec.get("ll") or b.vid, "like") if rec else None}
    if not (rec := shelf.unlike(b.vid)):
        raise HTTPException(404, "song")
    store.kv_set(f"unliked:{uid}:{b.vid}", {**rec, "at": time.time()})
    con.execute("delete from feedback where uid=? and vid=?", (uid, b.vid))
    con.execute("insert into feedback(vid, action, scope, title, artist, ts, uid) values (?, 'known', 'song', ?, ?, ?, ?)",
                (b.vid, rec["title"], rec["artists"][0]["name"] if rec["artists"] else "", store.now(), uid))
    con.commit()
    return {"ok": True, "sync": _queue_rate(rec.get("ll") or b.vid, "none")}


@app.get("/api/lyrics")
def lyrics_(vid: Annotated[str, Query(pattern=VID)], t: str = "", a: str = "", al: str = "", d: float = 0):
    if not t:
        tr = ytm.track(vid) or {}
        t, a, al, d = tr.get("title", ""), "|".join(x["name"] for x in tr.get("artists", [])), (tr.get("album") or {}).get("name", ""), tr.get("dur") or 0
    res = lyrics.get(vid, display_title(t, []), [x for x in a.split("|") if x], al, d)
    lang = i18n.of()
    to = "en" if lang == "en" else "zh"
    return {**lyrics.for_reader(res, lang), "source": i18n.tr(res["source"], lang) if res.get("source") else None,
            "translating": lyrics.translate_later(vid, to) or f"{vid}:{to}" in lyrics._tr_running,
            "stage": lyrics.stage(res), "staging": lyrics.stage_later(vid) or vid in lyrics._stage_running}

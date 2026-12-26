"""Today's list, and the same list as a playlist in the listener's own YouTube Music, its songs changed every morning.

It plays where the web page can't: a locked phone, the car, offline. Thirty songs, about two hours: songs they have
never played, a few met before that get another hearing, and their own likes around them, in an order where each song
sounds close to the last. YouTube tells an app nothing about what was played there, so two things they can do in
YouTube Music are read back the next morning: a like, and taking a song out of the playlist, which means "not again".
Deleting the playlist itself turns this off."""
import random
import re
import time
from collections import Counter

import httpx

from . import accounts, audio, candidates, google, i18n, library, quality, rotation, store, where, ytm
from .text import fold, is_version, song_key

N_NEW, N_AGAIN, N_MINE = 8, 5, 17
MIN_FIT = 0.75        # of 270 picks heard first in the app, those the editor rated 0.70-0.75 were liked 1 time in 24
HEARINGS = 3          # a new song comes this many times in all, then not again unless it is liked
GAPS_D = (3, 9)       # days before its second and its third time
MINE_REST_D = 12      # a like doesn't come back within this many mornings
MIN_VIEWS = 20_000    # below this a video is as likely filler or somebody's upload as the artist's own release
KEEP_DAYS = 90
LOW = 70              # fewer never-played songs than this left (a week takes 56): the next edition looks everywhere
HOUR = 5
DAY = 86400


def on(u: dict) -> bool:
    return bool(u["prefs"].get("daily"))


def load() -> dict:
    return store.read_json(store.DAILY) or {"pid": None, "days": []}


def due(now: float | None = None) -> bool:
    t = time.localtime(now or time.time())
    days = load()["days"]
    return t.tm_hour >= HOUR and not (days and days[-1]["date"] == time.strftime("%Y-%m-%d", t) and days[-1].get("done"))


def _views(s) -> float:
    m = re.match(r"([\d.,]+)\s*([KMB萬万億亿]?)", str(s or "").replace(",", ""))
    if not m or not m[1].strip("."):
        return 0.0
    return float(m[1]) * {"": 1, "K": 1e3, "M": 1e6, "B": 1e9, "萬": 1e4, "万": 1e4, "億": 1e8, "亿": 1e8}[m[2]]


def low() -> bool:
    return len(pools(time.time())[0]) < LOW


def _song(v: str, kind: str, **more) -> dict | None:
    m = ytm.cached("track", v)
    if not m or not m.get("artists"):
        return None
    return {"vid": v, "title": m["title"], "artists": m["artists"][:3], "kind": kind, "views": _views(m.get("views")),
            "type": m.get("type"), "dur": m.get("dur") or 0, **more}


def _sound(s: dict) -> bool:
    """A release worth playing where nobody is looking: the label's own audio track, or a video enough people know."""
    return (s["type"] == "ATV" or s["views"] >= MIN_VIEWS) and (not s["dur"] or 60 < s["dur"] < 600)


def _met(days: list[dict]) -> dict[str, list[str]]:
    """Every song a morning brought as new, with the dates it was in the playlist."""
    out = {}
    for d in days:
        for s in d["songs"]:
            if s["kind"] != "mine":
                out.setdefault(s["vid"], []).append(d["date"])
    return out


def _ago(date: str, now: float) -> float:
    return (now - time.mktime(time.strptime(date, "%Y-%m-%d"))) / DAY


def _edition() -> list[dict]:
    """The songs in the stations now, as they were picked."""
    ed = store.read_json(store.EDITION) or {"lanes": []}
    return [{**p, "kind": "new", "lane": l["key"], "views": 0} for l in ed["lanes"] for p in l["picks"]]


def nearby(n: int, seeds: list[dict] | None = None, skip=(), langs: list[str] | None = None, rng: random.Random | None = None) -> list[dict]:
    """Songs they haven't got that YouTube Music plays after theirs, those that come up after several of them first.
    What there is before Claude has read a listener's taste, and when a kind of music has run out of picks."""
    rng = rng or random.Random(f"{store.uid()}|{time.strftime('%Y-%m-%d')}")
    known = candidates.Known(library.load(), store.read_json(store.PROFILE) or {"lanes": []})
    known.just_shown = set()
    if seeds is None:   # the newest few, and a few from anywhere
        own = [t for t in sorted(library.load(), key=lambda t: t["rank"]) if not t["long"] and t["type"] in ("ATV", "OMV", "UGC")]
        seeds = own[:3] + rng.sample(own[3:], min(4, len(own[3:])))

    def after(t):
        try:
            return ytm.radio(t["vid"])["tracks"]
        except Exception:   # noqa: BLE001 - a song YouTube has no radio for: the others bring enough
            return []
    with store.Pool(4) as ex:
        radios = list(ex.map(after, seeds))
    skip, got = set(skip) | {t["vid"] for t in seeds}, {}
    for r in radios:
        for pos, t in enumerate(r[1:]):
            if (t["vid"] in skip or not t["artists"] or t["type"] not in ("ATV", "OMV") or not 90 <= (t["dur"] or 200) <= 600 or is_version(t["title"])
                    or known.reject(t) or (langs and not candidates._lang_ok(t, langs))):
                continue
            c = got.setdefault(t["vid"], {**t, "kind": "new", "lane": None, "near": 0.0})
            c["near"] += 1 / (1 + pos / 12)
    out, seen = [], set()
    for t in sorted(where.sift(list(got.values())), key=lambda t: -t["near"] - .5 * rng.random()):
        a, key = _artist(t), song_key(t["title"])
        if a in seen or key in seen:
            continue
        seen |= {a, key}
        out.append({**t, "fit": MIN_FIT, "views": 0})
        if len(out) >= n:
            break
    return out


def pools(now: float) -> tuple[list[dict], list[dict], list[dict]]:
    """What a morning can choose from, best first: never played, met before without a verdict, their own likes."""
    if store.is_sample():   # nobody's: the stations it came with, and its likes
        return sorted(_edition(), key=lambda s: -s["fit"]), [], [{**t, "kind": "mine", "lane": (t["lanes"] or [None])[0]} for t in rotation.songs()]
    con, uid, days = store.db(), store.uid(), load()["days"]
    met = _met(days)
    names = {(fold(s["artist"].split(", ")[0]), song_key(s["title"])) for d in days for s in d["songs"]}
    prof = store.read_json(store.PROFILE) or {"lanes": []}
    known = candidates.Known(library.load(), prof)
    known.just_shown = set()   # those wait in the app's stations; here they are as good as any
    said = {r["vid"] for r in con.execute("select vid from feedback where uid=?", (uid,))}
    played = {r["vid"] for r in con.execute("select distinct vid from plays where uid=? and test=0", (uid,))}
    fits = {}
    for r in con.execute("select vid, lane, max(fit) fit from shown where uid=? and fit is not null group by vid", (uid,)):
        if r["fit"] >= MIN_FIT and r["vid"] not in said:
            fits[r["vid"]] = (r["fit"], r["lane"])
    new = []
    for v, (fit, lane) in fits.items():
        s = None if v in met or v in played else _song(v, "new", fit=fit, lane=lane)
        if s and _sound(s) and not known.reject(s) and (_artist(s), song_key(s["title"])) not in names:
            new.append(s)
    again = []
    for v, dates in met.items():
        if v in said or v in known.vids or len(dates) >= HEARINGS or _ago(dates[-1], now) < GAPS_D[len(dates) - 1]:
            continue
        s = _song(v, "again", fit=fits.get(v, (MIN_FIT, None))[0] + .1, lane=fits.get(v, (0, None))[1])
        if s:
            again.append(s)
    for x in quality.first_listens(0):   # heard through in the app without a verdict: worth a second hearing
        v = x["vid"]
        if x["out"] != "good" or v in said or v in met or v in known.vids or now - x["ts"] < GAPS_D[0] * DAY:
            continue
        s = _song(v, "again", fit=x["fit"] or fits.get(v, (.7, None))[0], lane=x["lane"])
        if s and _sound(s):
            again.append(s)
    recent = {s["vid"] for d in days if _ago(d["date"], now) < MINE_REST_D for s in d["songs"]}
    mine = [{**t, "kind": "mine", "lane": (t["lanes"] or [None])[0]} for t in rotation.songs()
            if t["due"] <= now and t["vid"] not in recent and 60 < (t["dur"] or 200) < 600]
    at = where.places()
    new, again, mine = (where.sift(x, at=at, own=x is mine) for x in (new, again, mine))
    return sorted(new, key=lambda s: -s["fit"]), sorted(again, key=lambda s: -s["fit"]), mine


def _artist(s: dict) -> str:
    return fold(s["artists"][0]["name"])


def take(pool: list[dict], n: int, worth, lanes: Counter | None = None) -> list[dict]:
    """The n worth most, one per artist, no kind of music filling the morning."""
    out, seen, by = [], set(), Counter()
    for s in sorted(pool, key=lambda s: -worth(s)):
        key = song_key(s["title"])
        if len(out) >= n:
            break
        if _artist(s) in seen or key in seen or (lanes is not None and by[s["lane"]] >= lanes[s["lane"]]):
            continue
        out.append(s)
        seen |= {_artist(s), key}
        by[s["lane"]] += 1
    return out


def slots(n_new: int, n_again: int, n_mine: int) -> list[str]:
    """Where each kind goes: likes open the morning, and songs that aren't theirs yet never stand side by side while
    there are likes to put between them."""
    other = n_new + n_again
    kinds, a, b = [], n_new, n_again
    for i in range(other):   # the two kinds spread evenly among themselves
        if a and (not b or a * (n_again + 1) >= b * (n_new + 1)):
            kinds.append("new")
            a -= 1
        else:
            kinds.append("again")
            b -= 1
    out = ["mine"] * min(2, n_mine)
    left = n_mine - len(out)
    for i, k in enumerate(kinds):
        out.append(k)
        share = round(left / (other - i))
        out += ["mine"] * share
        left -= share
    return out + ["mine"] * left


def arrange(new: list[dict], again: list[dict], mine: list[dict], n_mine: int, want) -> list[dict]:
    """The order: each song close in sound to the one before, a like chosen also for the new song it leads into."""
    V = audio.vectors([s["vid"] for s in new + again + mine])
    near = lambda a, b: float(V[a["vid"]] @ V[b["vid"]]) if a and b and a["vid"] in V and b["vid"] in V else .4   # noqa: E731
    left = {"new": list(new), "again": list(again), "mine": list(mine)}
    plan, out, ahead = slots(len(new), len(again), min(n_mine, len(mine))), [], {}

    def best(kind, prev, nxt=None):
        last = [_artist(s) for s in out[-6:]] + ([_artist(nxt)] if nxt else [])
        s = max(left[kind], key=lambda s: 2.2 * near(prev, s) + (1.6 * near(s, nxt) if nxt else 0) + want(s)
                - 1.5 * (_artist(s) in last))
        left[kind].remove(s)
        return s
    for i, kind in enumerate(plan):
        prev = out[-1] if out else None
        if i in ahead:
            out.append(ahead[i])
        elif not left[kind]:
            continue
        elif kind == "mine" and i + 1 < len(plan) and plan[i + 1] != "mine" and left[plan[i + 1]]:
            ahead[i + 1] = best(plan[i + 1], prev)
            out.append(best("mine", prev, ahead[i + 1]))
        else:
            out.append(best(kind, prev))
    return out


def choose(now: float | None = None) -> list[dict]:
    """A morning's list. It is full for everybody: what the editor picked first, and where there is little or nothing
    of that yet, songs that play next to theirs."""
    now = now or time.time()
    rng = random.Random(f"{store.uid()}|{time.strftime('%Y-%m-%d', time.localtime(now))}")
    new, again, mine = pools(now)
    luck = {s["vid"]: rng.random() for s in new + again + mine}
    recent = Counter(t["lanes"][0] for t in sorted((t for t in mine if t["lanes"] and t["at"]), key=lambda t: t["at"])[-150:])
    lanes = Counter({l: 1 + round(N_NEW * n / max(1, sum(recent.values()))) for l, n in recent.items()})
    pick = take(new, N_NEW, lambda s: s["fit"] + .06 * luck[s["vid"]], Counter({l: lanes[l] or 1 for l in {s["lane"] for s in new}}))
    names = {_artist(s) for s in pick}
    back = take([s for s in again if _artist(s) not in names], N_AGAIN, lambda s: s["fit"] + .08 * luck[s["vid"]])
    # their own: mostly what they want now, and a few they haven't met in a long while
    if any(s["lanes"] for s in mine):
        mine = [s for s in mine if s["lanes"] or s["want"] > .5]
    pool = take(mine, 90, lambda s: s["want"] + .5 * luck[s["vid"]] + .12 * bool(s["again"]))
    short = max(N_NEW - len(pick), N_NEW + N_AGAIN + N_MINE - len(pick) - len(back) - len(pool))
    if short > 0 and not store.is_sample():
        met = {s["vid"] for d in load()["days"] for s in d["songs"]}
        far = [s for s in nearby(short + len(names), skip=met, rng=rng) if _artist(s) not in names][:short]
        luck |= {s["vid"]: rng.random() for s in far}
        pick += far
    n_mine = N_MINE + max(0, N_NEW - len(pick)) + (N_AGAIN - len(back))
    return arrange(pick, back, pool, n_mine, lambda s: s.get("want", 0) * .5 + .25 * luck[s["vid"]])


def _retry(fn, *a):
    """YouTube refuses one of two quick edits to a playlist now and then (409, 5xx): the same call works a moment later."""
    for i in range(5):
        try:
            return fn(*a)
        except httpx.HTTPStatusError as e:
            if e.response.status_code not in (409, 429, 500, 502, 503) or i == 4:
                raise
            time.sleep(2 ** i)


def _taken_out(last: dict, there: set[str]) -> list[dict]:
    """Songs that were seen in the last playlist and are gone from it. Most of them gone is the playlist emptied, not
    a verdict."""
    gone = [s for s in last["songs"] if s.get("in") and s["vid"] not in there]
    return gone if len(gone) <= len(last["songs"]) / 2 else []


def _learn(gone: list[dict]) -> None:
    con, uid = store.db(), store.uid()
    for s in gone:
        if s["kind"] == "mine":
            rotation.hush(s["vid"], rotation.HUSH_D)
        elif not con.execute("select 1 from feedback where uid=? and vid=?", (uid, s["vid"])).fetchone():
            con.execute("insert into feedback(vid, action, lane, title, artist, ts, uid) values (?, 'dislike', ?, ?, ?, ?, ?)",
                        (s["vid"], s.get("lane"), s["title"], s["artist"], time.time(), uid))
    con.commit()


def fared() -> list[dict]:
    """How each morning's songs that weren't theirs did: the only measure there is of listening outside the page."""
    likes = {t["vid"] for t in library.load()}
    said = {r["vid"]: r["action"] for r in store.db().execute("select vid, action from feedback where uid=?", (store.uid(),))}
    out = []
    for d in load()["days"]:
        new = [s["vid"] for s in d["songs"] if s["kind"] != "mine"]
        out.append({"date": d["date"], "songs": len(d["songs"]), "new": len(new),
                    "liked": sum(v in likes or said.get(v) == "like" for v in new),
                    "out": sum(said.get(v) == "dislike" for v in new)})
    return out


def write(log=print) -> dict:
    """Changes the playlist to today's songs. Safe to run again after a failure halfway: what is already in stays."""
    uid, st = store.uid(), load()
    today = time.strftime("%Y-%m-%d")
    title, about = i18n.tr("知音 · 今天"), i18n.tr("每天早上五点换一批。喜欢的点个赞，不想听的从歌单里移除，第二天就会照着调整。")
    items = []
    if st["pid"]:
        try:
            items = google.playlist_items(uid, st["pid"])
        except httpx.HTTPStatusError as e:
            if e.response.status_code != 404:
                raise
            accounts.set_prefs(uid, daily=None)   # they deleted it
            store.write_json(store.DAILY, {**st, "pid": None})
            return {"off": True}
    if not st["days"] or st["days"][-1]["date"] != today:
        if st["days"] and st["days"][-1].get("done"):
            _learn(_taken_out(st["days"][-1], {x["vid"] for x in items}))
        songs = [{"vid": s["vid"], "title": s["title"], "artist": ", ".join(a["name"] for a in s["artists"][:2]),
                  "kind": s["kind"], "lane": s.get("lane"), "fit": s.get("fit")} for s in choose()]
        if len(songs) < 10:
            raise RuntimeError("too few songs for a playlist today")
        st["days"] = [d for d in st["days"] if _ago(d["date"], time.time()) < KEEP_DAYS] + [{"date": today, "songs": songs}]
        store.write_json(store.DAILY, st)
    day = st["days"][-1]
    want = [s["vid"] for s in day["songs"]]
    there = {x["vid"] for x in items}
    add, drop = [v for v in want if v not in there], [x for x in items if x["vid"] not in set(want)]
    if not google.can_write(50 * (len(add) + len(drop) + (not st["pid"]))):
        raise google.QuotaExceeded()
    if not st["pid"]:
        st["pid"] = google.new_playlist(uid, title, about)
        store.write_json(store.DAILY, st)
    for v in add:   # first in, then out: a failure halfway leaves a longer playlist, never an empty one
        try:
            _retry(google.add_to_playlist, uid, st["pid"], v)
        except httpx.HTTPStatusError as e:
            if e.response.status_code not in (400, 403, 404):
                raise
            log(f"not addable: {v}")   # gone from YouTube since it was picked
            day["songs"] = [s for s in day["songs"] if s["vid"] != v]
    for x in drop:
        _retry(google.remove_from_playlist, uid, x["id"])
    now_in = {x["vid"] for x in google.playlist_items(uid, st["pid"])}
    for s in day["songs"]:
        s["in"] = s["vid"] in now_in   # only a song seen there can later be missing because they took it out
    day["done"] = time.time()
    store.write_json(store.DAILY, st)
    log(f"{len(day['songs'])} songs in https://music.youtube.com/playlist?list={st['pid']}")
    return {"songs": len(day["songs"])}

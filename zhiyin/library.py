import bisect
import datetime as dt
import re
import threading
import time
import unicodedata

from . import i18n, netease, qqmusic, store, ytm
from .text import display_title, dur_s, fold, song_key

MV = {"A": "ATV", "O": "OMV", "U": "UGC", "S": "OFFICIAL_SOURCE_MUSIC"}
LONG_MIX_S = 600


def _record(rank, vid, mvt, title, artists, album, dur, source):
    d = dur_s(dur) if isinstance(dur, str) else (dur or 0)
    return {"rank": rank, "vid": vid, "type": mvt, "title": title, "artists": artists, "album": album,
            "dur": d, "long": d > LONG_MIX_S, "source": source}


def import_snapshot(path) -> list[dict]:
    """TSV exported from the liked-songs page in the browser: rank, vid, type, title, artists, album, duration."""
    out = []
    for line in open(path, encoding="utf-8"):
        p = line.rstrip("\n").split("\t")
        if len(p) < 7 or not p[1]:
            continue
        rank, vid, mv, title, arts, alb, dur = p[:7]
        artists = []
        if arts.startswith("~"):
            artists = [{"name": arts[1:], "id": None}]
        else:
            for a in arts.split(";"):
                name, _, aid = a.rpartition("@")
                artists.append({"name": name, "id": aid or None})
        album = None
        if alb:
            n, _, aid = alb.rpartition("@")
            album = {"name": n, "id": aid or None}
        out.append(_record(int(rank), vid, MV.get(mv, mv or "UNKNOWN"), title, artists, album, dur, "snapshot"))
    return out


def sync_from_account() -> list[dict]:
    """Needs data/browser.json (ytmusicapi browser auth the user sets up themselves)."""
    yt = ytm.client(auth=True)
    res = yt.get_liked_songs(limit=None)
    out = []
    for i, t in enumerate(res.get("tracks", [])):
        if not t.get("videoId"):
            continue
        artists = [{"name": a["name"], "id": a.get("id")} for a in (t.get("artists") or [])]
        album = {"name": t["album"]["name"], "id": t["album"].get("id")} if t.get("album") else None
        out.append(_record(i, t["videoId"], (t.get("videoType") or "").replace("MUSIC_VIDEO_TYPE_", ""),
                           t["title"], artists, album, t.get("duration_seconds") or t.get("duration"), "account"))
    return out


PARTIAL_N = 25   # songs matched between one look at a first import and the next


LOCK = threading.RLock()   # around reading the library, changing it and writing it back


def _taken_back(since: float = 0) -> tuple[dict, dict, dict]:
    """The likes they took back here, by video, by song and by NetEase id, each with when: where a song came from may
    still say it is liked, and that is no reason to bring it back."""
    uid = store.uid()
    vids, songs, nes = {}, {}, {}
    said = {r[0]: r for r in store.db().execute("select vid, action, max(ts) from feedback where uid=? group by vid", (uid,))}
    for k, v in store.kv_like(f"unliked:{uid}:"):
        vid = k.rsplit(":", 1)[1]
        _, action, ts = said.get(vid, (vid, None, None))
        if action == "like":
            continue   # and liked again
        if (at := v.get("at") or ts or time.time()) < since:
            continue
        for x in (vid, v.get("vid"), v.get("ll"), v.get("mv")):
            if x:
                vids[x] = at
        if v.get("artists"):
            songs[(song_key(v["title"]), fold(v["artists"][0]["name"]))] = at
        if v.get("ne"):
            nes[v["ne"]] = at
    return vids, songs, nes


def _meanwhile(was: list[dict], recs: list[dict], began: float) -> list[dict]:
    """A read takes minutes. What they liked, or took back, here while it ran counts too: `was` is the library it
    began with, `recs` the one it ends with."""
    now = _whole().get("tracks", [])
    then, still = {t["vid"] for t in was}, {t["vid"] for t in now}
    vids, songs, _ = _taken_back(began)

    def key(t):
        return song_key(t["title"]), fold(t["artists"][0]["name"]) if t["artists"] else ""
    out = [t for t in recs if (t["vid"] in still if t["vid"] in then else not {t["vid"], t.get("ll")} & vids.keys() and key(t) not in songs)]
    have, keys = {t[k] for t in out for k in ("vid", "mv", "ll") if t.get(k)}, {key(t) for t in out}
    return out + [t for t in now if t["vid"] not in then and t["vid"] not in have and key(t) not in keys]


class _Growing:
    """A first import shows itself as it goes: the songs matched so far can be played while the rest are looked up.
    They are marked `half`, so that one cut off is read again from the start (what was looked up is cached) and nothing
    that was in the library before it is touched."""

    def __init__(self, on: bool, lib: dict, total: int):
        self.on, self.lib, self.total, self.n, self.got, self.began = on, lib, total, 0, {}, time.time()

    def add(self, i: int, rec: dict | None) -> None:
        self.n += 1
        if rec:
            self.got[i] = rec
        if self.on and (self.n % PARTIAL_N == 0 or self.n == 8):
            seen, recs = set(), []
            for _, r in sorted(self.got.copy().items()):
                if r["vid"] not in seen:
                    seen.add(r["vid"])
                    recs.append({**r, "rank": len(recs), "half": True})
            with LOCK:
                gone = _taken_back(self.began)[0]
                store.write_json(store.LIBRARY, {**self.lib, "tracks": [r for r in recs if r["vid"] not in gone] + _whole().get("tracks", []),
                                                 "partial": [self.n, self.total]})


def _whole() -> dict:
    """The library as last read to the end: without what an import cut off halfway had found."""
    lib = store.read_json(store.LIBRARY) or {}
    if lib.pop("partial", None):
        lib["tracks"] = [t for t in lib["tracks"] if not t.get("half")]
    return lib


def settle() -> None:
    """A read that was cut off, and isn't tried again at once, leaves nothing half done behind."""
    with LOCK:
        if (store.read_json(store.LIBRARY) or {}).get("partial"):
            store.write_json(store.LIBRARY, _whole())


def progress() -> list[int] | None:
    """[looked up, in all] while a first import runs."""
    return (store.read_json(store.LIBRARY) or {}).get("partial")


def _about(vid: str) -> dict | None:
    """What YouTube Music knows of a song somebody liked. A video that is gone is still a song they liked, and one
    that can't be looked up now mustn't hold up the others."""
    try:
        return ytm.track(vid)
    except Exception:   # noqa: BLE001
        return ytm.cached("track", vid)


def adopt() -> int:
    """Songs they liked here become part of the library, for whoever's likes don't come back from YouTube by
    themselves: from then on they count like any other like."""
    lib = _whole()
    recs = lib.get("tracks", [])
    have = {t[k] for t in recs for k in ("vid", "mv", "ll") if t.get(k)}
    keys = {(song_key(t["title"]), fold(t["artists"][0]["name"]) if t["artists"] else "") for t in recs}
    added = []
    for r in store.db().execute("select vid, title, artist, artist_id, ts from feedback where uid=? and action='like' order by ts desc", (store.uid(),)):
        if r["vid"] in have:
            continue
        t = _about(r["vid"]) or {"title": r["title"] or "", "artists": [{"name": r["artist"], "id": r["artist_id"]}] if r["artist"] else [], "type": "UGC"}
        key = (song_key(t["title"]), fold(t["artists"][0]["name"]) if t["artists"] else "")
        if not t["title"] or key in keys:
            continue
        keys.add(key)
        added.append({**_record(0, r["vid"], t["type"] or "UGC", t["title"], t["artists"], t.get("album"), t.get("dur"), "here"),
                      "liked_est": time.strftime("%Y-%m-%d", time.localtime(r["ts"]))})
    if not added:
        return 0
    with LOCK:   # one may have been taken back while the others were looked up, or put in by the heart given after it
        still = {r["vid"] for r in store.db().execute("select vid from feedback where uid=? and action='like'", (store.uid(),))}
        lib = _whole()
        recs = lib.get("tracks", [])
        have = {t[k] for t in recs for k in ("vid", "mv", "ll") if t.get(k)}
        added = [r for r in added if r["vid"] in still and r["vid"] not in have]
        base = min((t["rank"] for t in recs), default=len(added))
        for j, r in enumerate(added):
            r["rank"] = base - len(added) + j
        if added:
            store.write_json(store.LIBRARY, {**lib, "synced": lib.get("synced") or store.now(), "tracks": sorted(added + recs, key=lambda t: t["rank"])})
    return len(added)


def unheart(vid: str) -> bool:
    """A heart given here is taken back: the song leaves again, unless another place says they like it."""
    with LOCK:
        lib = store.read_json(store.LIBRARY) or {}
        keep = [t for t in lib.get("tracks", []) if t.get("source") != "here" or vid not in (t["vid"], t.get("mv"), t.get("ll"))]
        if gone := len(keep) < len(lib.get("tracks", [])):
            store.write_json(store.LIBRARY, {**lib, "tracks": keep})
    return gone


def drop(source: str) -> int:
    """Every song that came from one place leaves (their YouTube connection ended, or can't be read any more), and what
    was noted about reading it. A song liked in two places is only kept once, under the first: when that one leaves,
    YouTube's likes are gone through from the beginning next time (`google_all`)."""
    with LOCK:
        lib = _whole()
        if not lib:
            return 0
        keep = [t for t in lib.get("tracks", []) if t.get("source") != source]
        n = len(lib.get("tracks", [])) - len(keep)
        notes = ("google_since", "google_all") if source == "google" else ("source", "netease", "unmatched")
        out = {**{k: v for k, v in lib.items() if k not in notes}, "tracks": keep}
        if source != "google" and out.get("google_since"):
            out["google_all"] = True
        store.write_json(store.LIBRARY, out)
        return n


def rerank() -> None:
    """Newest first by when each was liked, after likes from a second place joined in bulk. Only before a new profile
    is made: ranks are how a profile names songs."""
    lib = _whole()
    recs = sorted(lib.get("tracks", []), key=lambda t: t["rank"])
    recs.sort(key=lambda t: t.get("liked_est") or "", reverse=True)
    store.write_json(store.LIBRARY, {**lib, "tracks": [{**t, "rank": i} for i, t in enumerate(recs)]})


def counterpart(title: str, names: list[str], dur: int) -> dict | None:
    """The audio track of the same recording, when YouTube Music has one."""
    from .lyrics import _score
    best = (0.0, None)
    for h in ytm.search(f"{names[0] if names else ''} {title}", "songs", 6):
        if h.get("type") != "ATV" or (dur and h.get("dur") and h["dur"] > dur + 4):
            continue
        sc = _score(title, names, 0, h["title"], ", ".join(a["name"] for a in h["artists"]), 0)
        if sc > best[0]:
            best = (sc, h)
    return best[1] if best[0] >= 0.85 else None


def _channel_artist(channel: str) -> str:
    for tail in (" - Topic", " - 主題", "VEVO", " Official", " official"):
        channel = channel.removesuffix(tail)
    return channel.strip()


def _from_like(item: dict, info: dict) -> dict | None:
    """One liked video as a library record, preferring the audio track of the same recording."""
    channel = info.get("channel") or item["channel"]
    artist = _channel_artist(channel)
    raw = info.get("title") or item["title"]
    title = display_title(raw, [{"name": artist}])
    dur = info.get("dur") or 0
    if not channel.endswith((" - Topic", " - 主題")):
        h = counterpart(title, [artist], dur)
        if h:
            return {**_record(0, h["vid"], "ATV", h["title"], h["artists"], h.get("album"), h.get("dur") or dur, "google"),
                    "ll": item["vid"], "mv": item["vid"]}
    t = ytm.track(item["vid"])
    if t:
        return {**_record(0, item["vid"], t["type"] or "UGC", t["title"], t["artists"], t.get("album"), t.get("dur") or dur,
                          "google"), "ll": item["vid"]}
    return _as_listed(item, info)


def _as_listed(item: dict, info: dict) -> dict:
    """A liked video by what YouTube's list says of it alone."""
    artist = _channel_artist(info.get("channel") or item["channel"])
    title = display_title(info.get("title") or item["title"], [{"name": artist}])
    return {**_record(0, item["vid"], "UGC", title, [{"name": artist, "id": None}], None, info.get("dur") or 0, "google"), "ll": item["vid"]}


def date_likes(recs: list[dict], items: list[dict]) -> int:
    """When each song was liked, for a library that came in without dates. YouTube's list says when each video was
    liked, but about half the songs are in it under another video. Both are in the order of liking, so a song not
    found in it was liked between the nearest ones that are. Checked on songs whose date is known (December 2026):
    off by 2 days in the middle case, 7 at the 90th percentile."""
    at = {}
    for it in items:
        try:
            at[it["vid"]] = dt.datetime.fromisoformat(it["at"].replace("Z", "+00:00")).timestamp()
        except (AttributeError, ValueError):
            continue
    recs = sorted(recs, key=lambda t: t["rank"])
    found = [(i, at.get(t.get("ll")) or at.get(t["vid"])) for i, t in enumerate(recs)]
    found = [(i, a) for i, a in found if a]
    # a song liked again sits elsewhere in one of the two lists: keep the longest run on which they agree
    tails, last, prev = [], [], [None] * len(found)
    for k, (_, a) in enumerate(found):
        p = bisect.bisect_right(tails, -a)
        tails[p:p + 1] = [-a]
        last[p:p + 1] = [k]
        prev[k] = last[p - 1] if p else None
    chain, k = [], last[-1] if last else None
    while k is not None:
        chain.append(found[k])
        k = prev[k]
    chain.reverse()
    if len(chain) < max(20, len(recs) // 5):
        return 0   # too few in common to say anything
    n, (first, newest), (end, oldest) = 0, chain[0], chain[-1]
    for i, t in enumerate(recs):
        if t.get("source") != "snapshot":
            continue
        k = bisect.bisect_right(chain, i, key=lambda x: x[0])
        if i <= first:
            when = newest
        elif i >= end:
            when = oldest
        else:
            (i0, a0), (i1, a1) = chain[k - 1], chain[k]
            when = a0 + (a1 - a0) * (i - i0) / (i1 - i0)
        day = time.strftime("%Y-%m-%d", time.gmtime(when))
        n += t.get("liked_est") != day
        t["liked_est"], t["dated"] = day, True   # good to about a week, so a month can be shown
    return n


def sync_from_google(log=print, glimpsed=None) -> dict:
    """Merge the listener's liked videos into the library. Ranks never move: rank orders likes (lower is newer) and
    is also how the taste profile names them, so new likes get ranks below the current newest.

    On the first import, the liked videos as YouTube lists them are written out at once (store.GLIMPSE), before the
    minutes it takes to match each one to its song, so the record can be drawn while that runs; then `glimpsed()`."""
    from . import google
    uid = store.uid()
    lib = _whole()
    recs = lib.get("tracks", [])
    first = not lib.get("google_since") and not any(t.get("source") in ("google", "snapshot", "account") for t in recs)
    items = google.likes(uid, log=log)
    ll_ids = {it["vid"] for it in items}
    have_ids = {t[k] for t in recs for k in ("vid", "mv", "ll") if t.get(k)}
    have_keys = {(song_key(t["title"]), fold(t["artists"][0]["name"]) if t["artists"] else "") for t in recs}
    # A library imported another way only takes likes made after it was taken; older entries are already in it,
    # often under another video of the same song.
    since = 0 if lib.pop("google_all", None) or first else lib.get("google_since") or lib.get("synced") or 0

    def liked_ts(it):
        try:
            return dt.datetime.fromisoformat(it["at"].replace("Z", "+00:00")).timestamp()
        except (AttributeError, ValueError):
            return 0
    vids, titles, _ = _taken_back()
    new = [it for it in items if it["vid"] not in have_ids and liked_ts(it) > max(since - 86400, vids.get(it["vid"], -86400))]
    log(i18n.tr("查看 {n} 个新喜欢的视频是不是歌", n=len(new)))
    info = google.videos(uid, [it["vid"] for it in new])
    music = [it for it in new if info.get(it["vid"], {}).get("cat") == google.MUSIC_CATEGORY
             and not info[it["vid"]].get("live")]
    if first:
        songs = []
        for it in music:
            v = info[it["vid"]]
            if v["dur"] > LONG_MIX_S:
                continue
            artist = _channel_artist(v["channel"] or it["channel"])
            songs.append({"vid": it["vid"], "title": display_title(v["title"] or it["title"], [{"name": artist}]),
                          "artist": artist, "at": (it["at"] or "")[:10], "dur": v["dur"]})
        store.write_json(store.GLIMPSE, {"at": store.now(), "songs": songs})
        if glimpsed:
            glimpsed()
    grow, failed = _Growing(first, lib, len(music)), []

    def resolve(x):
        i, it = x
        try:
            r = _from_like(it, info[it["vid"]])
        except Exception as e:   # noqa: BLE001 - one song YouTube Music didn't answer for goes in as YouTube has it
            failed.append(e)
            if len(failed) > max(5, len(music) // 10):
                raise
            r = _as_listed(it, info[it["vid"]])
        grow.add(i, r and {**r, "liked_est": (it["at"] or "")[:10] or None})
        if grow.n % 20 == 0:
            log(i18n.tr("整理歌曲 {d} / {n}", d=grow.n, n=len(music)))
        return r
    with store.Pool(6) as ex:
        resolved = list(ex.map(resolve, enumerate(music)))
    added = []
    for it, r in zip(music, resolved):
        key = (song_key(r["title"]), fold(r["artists"][0]["name"]) if r["artists"] else "")
        back = max(vids.get(r["vid"], 0), titles.get(key, 0))   # taken back here, and when
        if r["vid"] in have_ids or key in have_keys or back and liked_ts(it) <= back:
            continue
        have_ids.add(r["vid"])
        have_keys.add(key)
        r["liked_est"] = (it["at"] or "")[:10] or None
        added.append(r)
    base = min((t["rank"] for t in recs), default=len(added))
    for j, r in enumerate(added):  # added is newest first
        r["rank"] = base - len(added) + j
    removed = [t for t in recs if t.get("source") == "google" and t.get("ll") and t["ll"] not in ll_ids]
    gone = {id(t) for t in removed}
    was, recs = recs, added + [t for t in recs if id(t) not in gone]
    recs.sort(key=lambda t: t["rank"])
    date_likes(recs, items)
    with LOCK:
        recs = sorted(_meanwhile(was, recs, grow.began), key=lambda t: t["rank"])
        store.write_json(store.LIBRARY, {**lib, "synced": store.now(), "google_since": store.now(), "tracks": recs})
    store.GLIMPSE.unlink(missing_ok=True)   # only for drawing the record before the library existed; not kept
    return {"videos": len(items), "added": len(added), "removed": len(removed),
            "songs": sum(1 for t in recs if not t["long"]), "first": first}


_HAN_NAME = re.compile(r"[\u3400-\u9fff]{2,4}")
_BRACKETED = re.compile(r"[(（]([^()（）]+)[)）]")
_KANA_HANGUL = re.compile(r"[\u3040-\u30ff\uac00-\ud7af]")


def _script(s: str) -> str:
    """Hangul, kana, Chinese characters or Latin: 太妍 and 태연 are one singer in two scripts, not a cover."""
    for name, rx in (("hangul", r"[\uac00-\ud7af]"), ("kana", r"[\u3040-\u30ff]"), ("han", r"[\u3400-\u9fff]")):
        if re.search(rx, s):
            return name
    return "latin"


def _bare(s: str) -> str:
    return "".join(c for c in unicodedata.normalize("NFKD", s or "") if not unicodedata.combining(c))


def _pinyin(names: list[str]) -> list[str]:
    """A Chinese name the way YouTube Music often spells it: pinyin, family name first or last (宋冬野 Song Dongye,
    李荣浩 Ronghao Li)."""
    from pypinyin import lazy_pinyin
    out = []
    for n in names:
        if _HAN_NAME.fullmatch(n):
            p = lazy_pinyin(n)
            out += [" ".join(p), " ".join(p[1:] + p[:1])]
    return out


# Likes kept in a Chinese app instead of YouTube. NetEase came first, so what was already stored and linked keeps its
# name for either app: prefs["netease"], a song's ne / ne_ar / ne_title / ne_artists / ne_score, ?ne= and src=163.
APPS = {"163": netease, "qq": qqmusic}


def app_of(link: str) -> str:
    """Which app a pasted (or kept) link belongs to: QQ Music's own hosts, else NetEase, which says if it isn't."""
    return "qq" if qqmusic.ours(link) else "163"


def app_likes(link: str, card: bool = False) -> dict:
    """The songs of a pasted NetEase or QQ Music link; `card`: as many as it shows, from another list if need be."""
    return APPS[app_of(link)].likes(link, card)


def page_of(link: str) -> str:
    """The NetEase or QQ Music profile a pasted link points to, as the link `page_lists` reads."""
    if app_of(link) == "qq":
        kind, ref = qqmusic.parse(link)
        if kind != "user":
            raise netease.Unreadable("page", app="qq")
        return qqmusic.link_of(f"qq:u:{ref}")
    kind, uid = netease.parse(link)
    if kind != "user":
        raise netease.Unreadable("page")
    return f"https://music.163.com/user/home?id={uid}"


def page_lists(page: str, likes: bool = True) -> dict:
    """Every list on a profile (`page_of`): their own, and the ones they keep (`lists` of either app)."""
    if app_of(page) == "qq":
        return qqmusic.lists(page, likes)
    return netease.lists(netease.parse(page)[1], likes)


def app_page() -> str | None:
    """The profile an app listener's likes come from, as `page_of` gives it. None for likes from YouTube or from a
    playlist: the other lists of whoever made a playlist say nothing about the listener."""
    lib = store.read_json(store.LIBRARY) or {}
    ne = lib.get("netease") or {}
    if lib.get("source") == "qq" and (ne.get("key") or "").startswith("qq:u:"):
        return app_link(ne["key"])
    if lib.get("source") == "163" and ne.get("user"):
        return f"https://music.163.com/user/home?id={ne['user']}"
    return None


def app_link(key: str) -> str:
    """The link to read again for a list read before (`key` from either app's likes)."""
    return APPS[key.split(":", 1)[0]].link_of(key)


def _aliases(t: dict, n: int) -> list[str]:
    """Other names the app a like came from knows its first n artists by."""
    look = qqmusic.aliases if t.get("source") == "qq" else netease.aliases
    return [x for a in t.get("ne_ar", [])[:n] for x in look(a)]


def match_app(t: dict) -> dict | None:
    """The YouTube Music song for a NetEase or QQ Music like: the same title and length, by the same artist. YouTube
    Music often writes a Chinese or Japanese artist's name in Latin letters (陈奕迅 / Eason Chan, 宋冬野 / Song
    Dongye), so a name in the other script is checked against its pinyin and the other names the app knows them by;
    a different name in the same script is someone's cover."""
    from .lyrics import DUR_TOL, VERSION, _artist_sim, _sim
    names = [a["name"] for a in t["artists"]]
    names += [x for n in names for x in qqmusic.name_parts(n)]   # 华莎 (화사): YouTube Music may go by either
    alias = None
    for pos, h in enumerate(ytm.search(f"{names[0] if names else ''} {t['title']}", "songs", 6)):
        if t["dur"] and h.get("dur") and abs(h["dur"] - t["dur"]) > DUR_TOL:
            continue
        if VERSION.search(h["title"]) and not VERSION.search(t["title"]):
            continue
        cand = ", ".join(a["name"] for a in h["artists"])
        # "默 - Mo", "Sofia" for "Sofía", "My Love (그날에 우리)": YouTube Music glosses titles, drops accents and
        # puts a Korean title in brackets after an English one
        if not cand or max(_sim(t["title"], h["title"]),
                           _sim(_bare(t["title"]), _bare(display_title(h["title"], h["artists"]))),
                           *(_sim(t["title"], p) for p in _BRACKETED.findall(h["title"]))) < 0.9:
            continue
        if _artist_sim(names, cand) >= 0.6:
            return h
        if _script(cand) == _script(" ".join(names)):
            continue
        if _artist_sim(_pinyin(names), cand) >= 0.9:
            return h
        if alias is None:
            alias = _aliases(t, 2)
        if alias and _artist_sim(alias, cand) >= 0.6:
            return h
        # QQ Music writes Korean and Japanese singers in Chinese (太妍 / TAEYEON, 李闰珉 / Yiruma) and knows them by
        # their Hangul name: near the top of a search that named the song, its title at its length is that recording
        if pos < 3 and t["dur"] and h.get("dur") and abs(h["dur"] - t["dur"]) <= 1.5 and (
                _KANA_HANGUL.search(t["title"]) or any(_KANA_HANGUL.search(a) for a in alias)):
            return h
    return None


def sync_from_app(link: str, log=print, glimpsed=None, got: dict | None = None) -> dict:
    """The listener's NetEase or QQ Music likes, as YouTube Music songs: the stations are built and played from
    YouTube's catalogue. A like with no match there is kept aside (`unmatched`) so it is never recommended back to
    them. Ranks never move, as in sync_from_google; a song they unliked in the app leaves."""
    lib = _whole()
    recs = lib.get("tracks", [])
    first = not any(t.get("ne") for t in recs)
    got = got or app_likes(link)
    app = got["key"].split(":", 1)[0]
    ne_tracks = got["tracks"]
    if first:
        store.write_json(store.GLIMPSE, {"at": store.now(), "songs": [
            {"vid": t["vid"], "title": t["title"], "artist": t["artists"][0]["name"] if t["artists"] else "",
             "at": t["liked_est"] or "", "dur": t["dur"], "ne": t["ne"], "ne_ar": t["ne_ar"], "source": t["source"],
             "released": t.get("released")}
            for t in ne_tracks]})
        if glimpsed:
            glimpsed()
    have = {t["ne"] for t in recs if t.get("ne")}
    vids, songs, nes = _taken_back()

    def back(t, at):   # taken back here, and not liked again in the app since (it says the day, no more)
        return at and (t["liked_est"] or "") <= time.strftime("%Y-%m-%d", time.localtime(at))
    todo = [t for t in ne_tracks if t["ne"] not in have and not back(t, nes.get(t["ne"]))]
    log(i18n.tr("在 YouTube Music 上找 {n} 首歌", n=len(todo)))
    grow, failed = _Growing(first, lib, len(todo)), []

    def record(t, h):
        r = _record(0, h["vid"], h["type"] or "ATV", h["title"], h["artists"], h.get("album"), h.get("dur") or t["dur"], app)
        return {**r, "liked_est": t["liked_est"], "ne": t["ne"], "ne_title": t["title"],
                "ne_artists": [a["name"] for a in t["artists"]], "released": t.get("released")}

    def find(x):
        i, t = x
        try:
            h = match_app(t)
        except Exception as e:   # noqa: BLE001 - one song YouTube Music didn't answer for is looked up again next time
            failed.append(e)
            if len(failed) > max(5, len(todo) // 10):
                raise   # it isn't one song: nothing is answering
            h = None
        # kept aside under every name of its artist, so YouTube Music's spelling of it is recognised too
        aka = [] if h else _aliases(t, 1)
        grow.add(i, record(t, h) if h else None)
        if grow.n % 20 == 0:
            log(i18n.tr("整理歌曲 {d} / {n}", d=grow.n, n=len(todo)))
        return h, aka
    with store.Pool(6) as ex:
        found = list(ex.map(find, enumerate(todo)))
    have_ids = {t[k] for t in recs for k in ("vid", "mv", "ll") if t.get(k)}
    elsewhere = {(song_key(t["title"]), fold(t["artists"][0]["name"])) for t in recs if not t.get("ne") and t["artists"]}
    added, unmatched = [], []
    for t, (h, aka) in zip(todo, found):
        if not h:
            unmatched.append({"ne": t["ne"], "title": t["title"], "artists": [a["name"] for a in t["artists"]] + aka,
                              "liked_est": t["liked_est"]})
            continue
        if back(t, vids.get(h["vid"]) or h["artists"] and songs.get((song_key(h["title"]), fold(h["artists"][0]["name"])))):
            continue
        if h["vid"] in have_ids:
            continue   # a second entry in the app for the same recording (a re-release, a duplicate upload)
        if h["artists"] and (song_key(h["title"]), fold(h["artists"][0]["name"])) in elsewhere:
            continue   # liked on YouTube or here too
        have_ids.add(h["vid"])
        added.append(record(t, h))
    base = min((t["rank"] for t in recs), default=len(added))
    for j, r in enumerate(added):  # added is newest first
        r["rank"] = base - len(added) + j
    now_ids = {t["ne"] for t in ne_tracks}
    removed = [t for t in recs if t.get("ne") and t["ne"] not in now_ids]
    gone = {id(t) for t in removed}
    was, recs = recs, added + [t for t in recs if id(t) not in gone]
    scores = netease.ranking(got.get("owner")) if app == "163" else {}   # QQ Music shows nobody what anyone plays most
    for t in recs:
        t["ne_score"] = scores.get(t.get("ne"))
    with LOCK:
        recs = sorted(_meanwhile(was, recs, grow.began), key=lambda t: t["rank"])
        store.write_json(store.LIBRARY, {**lib, "synced": store.now(), "source": app, "tracks": recs, "unmatched": unmatched,
                                         "netease": {"key": got["key"], "total": got["total"], "user": got.get("user")}})
    store.GLIMPSE.unlink(missing_ok=True)
    return {"videos": got["total"], "added": len(added), "removed": len(removed), "unmatched": len(unmatched),
            "songs": sum(1 for t in recs if not t["long"]), "first": first, "key": got["key"]}


def unmatched() -> list[dict]:
    """Likes in the app with no YouTube Music match: not in the library, but already theirs."""
    return (store.read_json(store.LIBRARY) or {}).get("unmatched", [])


def save(records: list[dict]) -> None:
    lib = store.read_json(store.LIBRARY) or {}
    store.write_json(store.LIBRARY, {**lib, "synced": store.now(), "tracks": records})


def load() -> list[dict]:
    return (store.read_json(store.LIBRARY) or {}).get("tracks", [])


def find(q: str, n: int = 8) -> list[dict]:
    """Their own likes matching what they typed, word by word, in title, artist or album and in either Chinese
    script. Songs come before fancams and AI covers; then a title that starts with it, a singer who is it, a title
    that holds it; then the newest likes."""
    words = [w for w in (fold(i18n.convert(x, "zh-Hant", "zh-Hans")) for x in (q or "").split()) if w]
    if not words:
        return []
    zh = lambda s: fold(i18n.convert(s, "zh-Hant", "zh-Hans"))   # noqa: E731
    kinds = {v: x.get("kind") for v, x in (store.read_json(store.TAGS) or {}).items()}
    hits = []
    for t in load():
        title, artists = zh(t["title"]), [zh(a["name"]) for a in t["artists"]]
        rest = "".join(artists) + zh((t.get("album") or {}).get("name") or "")
        if all(w in title or w in rest for w in words):
            w = words[0]
            tier = 0 if title.startswith(w) else 1 if any(a.startswith(w) for a in artists) else 2 if w in title else 3
            hits.append((kinds.get(t["vid"]) in ("novelty", "clip"), tier, t["rank"], t))
    hits.sort(key=lambda h: h[:3])
    return [h[3] for h in hits[:n]]


def estimate_like_dates(records: list[dict]) -> None:
    """YouTube Music hides when a song was liked. A like can't precede the upload it points at, so the running
    2nd-newest upload date among older likes is a lower bound. Album-track (ATV) uploads are skipped because
    labels re-upload them years later and YouTube silently swaps the liked video to the new upload."""
    import heapq
    top: list[str] = []
    for t in sorted(records, key=lambda t: -t["rank"]):
        d = ytm.song(t["vid"]).get("date")
        t["uploaded"] = d
        if d and t["type"] != "ATV":
            heapq.heappush(top, d)
            if len(top) > 2:
                heapq.heappop(top)
        t["liked_est"] = top[0] if top else None

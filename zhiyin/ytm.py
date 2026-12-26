import contextvars
import hashlib
import json
import os
import re
import secrets
import threading
import time
from collections import Counter
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

import httpx
from ytmusicapi import YTMusic

from . import accounts, i18n, store
from .text import dur_s

_local = threading.local()
_lock = threading.Lock()
RATE = 4        # requests a second across all threads, over any while: YouTube starts returning 429s on more
BURST = 8       # what a page somebody is looking at may ask for at once, out of what wasn't used just before
_bucket = [float(BURST), 0.0]   # what is left of it, and when that was counted
# work nobody is looking at (stations, first runs, a morning's playlists) runs with this set, and lets a click go first
behind: contextvars.ContextVar[bool] = contextvars.ContextVar("behind", default=False)
# the address or listener a lookup is for: when several want one, they take turns, however many each of them wants
whose: contextvars.ContextVar[str] = contextvars.ContextVar("whose", default="")
_turns = threading.Condition(_lock)
_waiting: Counter = Counter()        # (whose, behind) -> lookups waiting now
_served: dict[tuple, float] = {}     # -> when they last had one
_pages_in_a_row = [0]

DAY = 86400


# Titles and artist names are read the way YouTube Music shows them in this interface language (zh_TW shows Chinese
# artists in Chinese, and Adele as 愛黛兒, so somebody reading in English gets English); the region decides what is available. An empty region lets YouTube go
# by the requesting IP.
LANGUAGE = os.environ.get("ZHIYIN_YT_LANGUAGE", "en")
REGION = os.environ.get("ZHIYIN_YT_REGION", "")


def _lang() -> str:
    if LANGUAGE == "en":
        return LANGUAGE
    key = (store.uid(), i18n.reader.get(), i18n._pinned.get(), accounts.changes)
    was = getattr(_local, "lang", None)   # a page asks once for every song on it
    if not was or was[0] != key or time.time() - was[1] > 1:
        was = _local.lang = (key, time.time(), i18n.of())
    return "en" if was[2] == "en" else LANGUAGE


def _in(key: str) -> str:
    """The cache's key for something read in the listener's language."""
    return key if _lang() == LANGUAGE else f"{key}|{_lang()}"


def client(auth: bool = False, lang: str | None = None) -> YTMusic:
    """ytmusicapi's search and artist-page parsers only work reliably in English (zh_TW artist search returns
    nothing), so those calls use lang="en"."""
    if auth:
        if not store.AUTH.exists():
            raise RuntimeError("YouTube Music auth not set up: run `uv run zhiyin auth` first")
        return YTMusic(str(store.AUTH), language=LANGUAGE, location=REGION)
    lang = lang or _lang()
    key = f"yt_{lang}"
    yt = getattr(_local, key, None)
    if yt is None:
        yt = YTMusic(language=lang, location=REGION)
        setattr(_local, key, yt)
    return yt


def _pace():
    """Wait for a turn. A page takes what the bucket holds, and pages of several people take turns. Background work
    draws only from a full one, so it keeps to the same rate and leaves the burst to pages; after ten seconds it takes
    what they leave, or one in four when they leave nothing."""
    began, me = time.monotonic(), (whose.get(), behind.get())
    with _turns:
        _waiting[me] += 1
        try:
            while True:
                now = time.monotonic()
                _bucket[0] = min(float(BURST), _bucket[0] + (now - _bucket[1]) * RATE)
                _bucket[1] = now
                need = BURST if me[1] and now - began < 10 else 1
                pages = [w for w in _waiting if not w[1] and w != me]
                if _bucket[0] >= need:
                    if not pages or (_pages_in_a_row[0] >= 3 if me[1] else all(_served.get(w, 0) >= _served.get(me, 0) for w in pages)):
                        _bucket[0] -= 1
                        _pages_in_a_row[0] = 0 if me[1] else _pages_in_a_row[0] + 1
                        if len(_served) > 2000:
                            for w in sorted(_served, key=_served.get)[:1000]:
                                del _served[w]
                        _served[me] = now
                        return
                    _turns.wait(.05)   # somebody who had one longer ago goes first
                else:
                    _turns.wait((need - _bucket[0]) / RATE)
        finally:
            _waiting[me] -= 1
            if not _waiting[me]:
                del _waiting[me]
            _turns.notify_all()


def _cached(kind: str, key: str, ttl: float, fn):
    h = hashlib.sha1(key.encode()).hexdigest()[:16]
    path = store.CACHE / kind / f"{h}.json"
    if path.exists() and time.time() - path.stat().st_mtime < ttl:
        return json.loads(path.read_text())
    for attempt in range(3):
        try:
            _pace()
            data = fn()
            break
        except Exception:  # ytmusicapi raises plain Exceptions for HTTP errors
            if attempt == 2:
                if path.exists():
                    return json.loads(path.read_text())
                raise
            time.sleep(2 ** (attempt + 1))
    path.parent.mkdir(parents=True, exist_ok=True)
    store.write_json(path, data)
    return data


_FEAT_ZH = re.compile(r"[(（]合作演出[：:]\s*((?:[^()（）]|[(（][^()（）]*[)）])*)[)）]")


def plain_title(title: str) -> str:
    """zh_TW YouTube Music writes "(feat. X、Y)" as "(合作演出：X、Y)", "(合作演出：X和Y)" or "(合作演出：아이유(IU))"."""
    def feat(m):   # 和 only beside Latin letters: between Chinese names it may be part of one (和田光司)
        return "(feat. " + re.sub(r"(?<=[A-Za-z0-9.)])\s*和\s*(?=[A-Za-z0-9(])", " & ", m.group(1).replace("、", ", ")) + ")"
    return _FEAT_ZH.sub(feat, title or "")


def _track(t: dict) -> dict | None:
    vid = t.get("videoId")
    if not vid:
        return None
    arts = [{"name": a.get("name"), "id": a.get("id")} for a in (t.get("artists") or []) if a.get("name")]
    alb = t.get("album")
    thumbs = t.get("thumbnail") or t.get("thumbnails") or []
    year = t.get("year")
    views = t.get("views")
    # Watch-playlist results put the release year in "views" for album tracks ("2006年" / "2006").
    v = views.rstrip("年") if isinstance(views, str) else ""
    if not year and v.isdigit() and 1900 < int(v) < 2100:
        year, views = v, None
    return {
        "vid": vid,
        "title": plain_title(t.get("title")),
        "artists": arts,
        "album": {"name": alb.get("name"), "id": alb.get("id")} if isinstance(alb, dict) and alb.get("name") else None,
        "type": (t.get("videoType") or "").replace("MUSIC_VIDEO_TYPE_", ""),
        "dur": t.get("duration_seconds") or dur_s(t.get("length") or t.get("duration")),
        "year": int(year) if str(year or "").isdigit() else None,
        "views": views,
        "thumb": thumbs[-1]["url"] if thumbs else None,
    }


def radio(vid: str, limit: int = 50) -> dict:
    def fn():
        wp = client().get_watch_playlist(videoId=vid, radio=True, limit=limit)
        return {"related": wp.get("related"), "tracks": [x for x in (_track(t) for t in wp.get("tracks", [])) if x]}
    return _cached("radio", _in(vid), 7 * DAY, fn)


def related(browse_id: str) -> dict:
    def fn():
        out = {"songs": [], "artists": []}
        try:
            sections = client().get_song_related(browse_id)
        except KeyError:  # "no related content" message instead of sections
            return out
        for sec in sections:
            contents = sec.get("contents")
            if not isinstance(contents, list):
                continue
            for c in contents:
                if c.get("videoId"):
                    t = _track(c)
                    if t:
                        out["songs"].append(t)
                elif c.get("browseId", "").startswith("UC") and not c.get("playlistId"):
                    out["artists"].append({"name": c.get("title"), "id": c["browseId"]})
        return out
    return _cached("related", _in(browse_id), 14 * DAY, fn)


def artist(channel_id: str) -> dict:
    def fn():
        try:
            a = client(lang="en").get_artist(channel_id)
        except (KeyError, IndexError, TypeError):  # uploader channels (playlists, covers) have no artist page
            return {"name": None, "id": channel_id, "songs": [], "related": [], "releases": [], "subscribers": None, "thumb": None}
        songs = [x for x in (_track(t) for t in (a.get("songs") or {}).get("results", [])) if x]
        rel = [{"name": r.get("title"), "id": r.get("browseId")} for r in (a.get("related") or {}).get("results", [])]
        releases = []
        for k in ("singles", "albums"):
            for r in (a.get(k) or {}).get("results", []):
                releases.append({"kind": k, "title": r.get("title"), "id": r.get("browseId"), "year": r.get("year")})
        thumbs = a.get("thumbnails") or []
        return {"name": a.get("name"), "id": channel_id, "songs": songs, "related": rel, "releases": releases,
                "subscribers": a.get("subscribers"), "thumb": thumbs[-1]["url"] if thumbs else None}
    return _cached("artist", channel_id, 3 * DAY, fn)


def artist_all(channel_id: str) -> dict:
    """Everything on an artist's page: the songs people play most (a hundred, not the five it opens with) and
    every record, newest first, each with its sleeve."""
    def fn():
        y = client()
        a = client(lang="en").get_artist(channel_id)
        songs = []
        if pid := (a.get("songs") or {}).get("browseId"):
            songs = _quiet(lambda: y.get_playlist(pid, limit=100)["tracks"]) or []
        releases = []
        for k in ("albums", "singles"):
            sec = a.get(k) or {}
            got = (_quiet(y.get_artist_albums, sec["browseId"], sec["params"]) if sec.get("params") else None) or sec.get("results", [])
            for r in got:
                th = r.get("thumbnails") or []
                releases.append({"kind": k, "title": r.get("title"), "id": r.get("browseId"), "year": r.get("year"), "thumb": th[-1]["url"] if th else None})
        return {"songs": [x for x in (_track(t) for t in songs or (a.get("songs") or {}).get("results", [])) if x], "releases": releases}
    return _cached("artistall", _in(channel_id), 3 * DAY, fn)


def album(browse_id: str) -> dict:
    def fn():
        a = client().get_album(browse_id)
        thumbs = a.get("thumbnails") or []
        tracks = []
        for t in a.get("tracks", []):
            x = _track(t)
            if x:
                x["album"] = {"name": a.get("title"), "id": browse_id}
                x["year"] = int(a["year"]) if str(a.get("year") or "").isdigit() else None
                x["thumb"] = thumbs[-1]["url"] if thumbs else x["thumb"]
                if not x["artists"]:
                    x["artists"] = [{"name": r.get("name"), "id": r.get("id")} for r in (a.get("artists") or [])]
                tracks.append(x)
        return {"title": a.get("title"), "year": a.get("year"), "type": a.get("type"), "tracks": tracks}
    return _cached("album", _in(browse_id), 30 * DAY, fn)


def _face(thumbs: list | None) -> str | None:
    """An artist's picture from a search result, at the size their own page has it."""
    return re.sub(r"=w\d+-h\d+", "=w544-h544", thumbs[-1]["url"]) if thumbs else None


def search(query: str, kind: str = "songs", limit: int = 10) -> list:
    def fn():
        res = client(lang="en").search(query, filter=kind, limit=limit)
        if kind == "artists":
            return [{"name": r.get("artist"), "id": r.get("browseId"), "thumb": _face(r.get("thumbnails"))} for r in res if r.get("browseId")]
        return [x for x in (_track(r) for r in res) if x]
    return _cached("search", f"{kind}:{query}", 14 * DAY, fn)


def playlists(query: str, limit: int = 6) -> list[dict]:
    """Listener-made playlists matching a scene or a pair of artists."""
    def fn():
        res = client(lang="en").search(query, filter="community_playlists", limit=limit)
        out = []
        for r in res:
            pid = r.get("browseId") or r.get("playlistId")
            if pid:
                out.append({"id": pid, "title": r.get("title"), "count": r.get("itemCount")})
        return out
    return _cached("plsearch", query, 14 * DAY, fn)


def playlist(pid: str, limit: int = 150) -> dict:
    def fn():
        try:
            p = client().get_playlist(pid, limit=limit)
        except Exception:
            return {"title": None, "tracks": []}
        return {"title": p.get("title"), "tracks": [x for x in (_track(t) for t in p.get("tracks") or []) if x]}
    return _cached("playlist", _in(pid), 7 * DAY, fn)


def song(vid: str) -> dict:
    def fn():
        s = client().get_song(vid)
        mf = (s.get("microformat") or {}).get("microformatDataRenderer") or {}
        vd = s.get("videoDetails") or {}
        ps = s.get("playabilityStatus") or {}
        return {"vid": vid, "date": (mf.get("publishDate") or mf.get("uploadDate") or "")[:10],
                "views": int(vd.get("viewCount") or 0), "dur": int(vd.get("lengthSeconds") or 0),
                "embed": ps.get("playableInEmbed"), "status": ps.get("status"), "author": vd.get("author")}
    return _cached("song", vid, 90 * DAY, fn)


def track(vid: str) -> dict | None:
    """The track as the listener's own app shows it (original-language title and artist names)."""
    def fn():
        wp = client().get_watch_playlist(videoId=vid, limit=1)
        ts = [x for x in (_track(t) for t in wp.get("tracks", [])) if x and x["vid"] == vid]
        return ts[0] if ts else None
    return _cached("track", _in(vid), 90 * DAY, fn)


def cached(kind: str, key: str) -> dict | None:
    """What song(), track() and the like last fetched, from the cache only, never the network: None if never. Read in
    the listener's language when there is one, else as it was read for somebody else: a name in the other script is
    better than a song that isn't there."""
    keys = dict.fromkeys((_in(key), key, f"{key}|en")) if kind in ("track", "album", "artistall") else (key,)
    for k in keys:
        try:
            return json.loads((store.CACHE / kind / f"{hashlib.sha1(k.encode()).hexdigest()[:16]}.json").read_text())
        except (OSError, ValueError):
            continue
    return None


COVER_HOSTS = ("i.ytimg.com", "lh3.googleusercontent.com", "yt3.googleusercontent.com", "yt3.ggpht.com", "y.gtimg.cn")
# Covers on a card made without an account: QQ Music's CDN won't let the page read their pixels, so they pass through
# here, and aren't kept, so the server holds no trace of whose likes they came from.
PASS_HOSTS = ("y.gtimg.cn",)
_PASS = re.compile(r"https://y\.gtimg\.cn/music/photo_new/T002R\d{2,4}x\d{2,4}M000[0-9A-Za-z]{6,24}\.jpg")
COVER_MAX = 2 << 20


def passed(u: str) -> bool:
    """A QQ Music album cover, exactly as the page asks for one: nothing else is fetched on its behalf."""
    return bool(_PASS.fullmatch(u or ""))


def cover_url(t: dict, size: int = 120) -> str:
    """Same rule as the page's cover(): album art at the requested size, else the video thumbnail."""
    u = t.get("thumb") or ""
    if "googleusercontent" in u or "ggpht" in u:
        return re.sub(r"=s\d+", f"=s{size}", re.sub(r"=w\d+-h\d+", f"=w{size}-h{size}", u))
    return u or f"https://i.ytimg.com/vi/{t['vid']}/mqdefault.jpg"


IMG_BYTES = int(os.environ.get("ZHIYIN_IMG_CACHE_MB", 1500)) << 20


_SIZED = re.compile(r"=(?:w(\d+)-h(\d+)|s(\d+))((?:-[\w-]*)?)$")
SIZES = (60, 120, 180, 226, 300, 400, 544, 600, 800, 1080, 1200)


def _sized(m: re.Match) -> str:
    def up(n):
        return next((s for s in SIZES if s >= int(n)), SIZES[-1])
    size = f"=s{up(m[3])}" if m[3] else f"=w{up(m[1])}-h{up(m[2])}"
    return size + "".join(f"-{f}" for f in ("p", "s", "c", "k", "no", "l90", "rj") if f in m[4].split("-"))


def _plain(u: str) -> str:
    """One address for one picture in a few sizes: YouTube's crop (sqp, rs) stays, anything else after the ? is dropped."""
    p = urlsplit(_SIZED.sub(_sized, u.split("#")[0]) if "googleusercontent" in u or "ggpht" in u else u)
    keep = [(k, v) for k, v in parse_qsl(p.query) if p.hostname == "i.ytimg.com" and k in ("sqp", "rs")]
    return urlunsplit(("https", p.hostname or "", p.path, urlencode(keep), ""))


def _cover_path(u: str):
    return store.CACHE / "img" / hashlib.sha1(u.encode()).hexdigest()


def _cover_at(u: str):
    """Where a cover is kept, as it is asked for now or as it was before addresses were made plain."""
    return next((f for f in (_cover_path(_plain(u)), _cover_path(u)) if f.exists()), None)


def cover_cached(u: str) -> bool:
    return _cover_at(u) is not None


_unswept, _sweeping = [0], threading.Lock()


def sweep_covers() -> int:
    """Covers past IMG_BYTES in all: those nobody has looked at for longest go, down to four fifths of it."""
    files = []
    for f in (store.CACHE / "img").glob("*"):
        try:
            st = f.stat()
            files.append((st.st_mtime, st.st_size, f))
        except FileNotFoundError:
            continue
    total, n = sum(x[1] for x in files), 0
    if total <= IMG_BYTES:
        return 0
    for _, size, f in sorted(files, key=lambda x: x[0]):
        if total <= IMG_BYTES * .8:
            break
        f.unlink(missing_ok=True)
        total, n = total - size, n + 1
    return n


def _fetch_cover(u: str, follow: bool = True) -> bytes:
    data = b""
    with httpx.stream("GET", u, timeout=15, follow_redirects=follow) as r:
        r.raise_for_status()
        if r.status_code != 200:
            raise ValueError("status")
        for chunk in r.iter_bytes():
            data += chunk
            if len(data) > COVER_MAX:
                raise ValueError("size")
    return data


def cover_bytes(u: str) -> bytes:
    from urllib.parse import urlparse
    host = urlparse(u).hostname
    if host not in COVER_HOSTS:
        raise ValueError("host")
    if host in PASS_HOSTS:
        if not passed(u):
            raise ValueError("path")
        return _fetch_cover(u, follow=False)
    return cover_file(u).read_bytes()


def cover_file(u: str):
    from urllib.parse import urlparse
    if urlparse(u).hostname not in COVER_HOSTS or urlparse(u).hostname in PASS_HOSTS:
        raise ValueError("host")
    if f := _cover_at(u):
        if time.time() - f.stat().st_mtime > DAY:
            f.touch()   # looked at today: the last to go when room is needed
        return f
    f = _cover_path(_plain(u))
    f.parent.mkdir(parents=True, exist_ok=True)
    tmp = f.with_name(f"{f.name}.{secrets.token_hex(4)}")
    tmp.write_bytes(data := _fetch_cover(_plain(u)))
    tmp.replace(f)
    _unswept[0] += len(data)
    if _unswept[0] > IMG_BYTES / 8 and _sweeping.acquire(blocking=False):   # room is made as it fills, not only when the scheduler comes round
        try:
            _unswept[0] = 0
            sweep_covers()
        finally:
            _sweeping.release()
    return f


def warm_covers(tracks: list[dict], size: int = 120) -> None:
    with store.Pool(8) as ex:
        list(ex.map(lambda t: _quiet(cover_file, cover_url(t, size)), tracks))


def _quiet(fn, *a):
    try:
        return fn(*a)
    except Exception:
        return None

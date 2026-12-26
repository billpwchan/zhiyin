"""Everything a player shows, in one read: the listener's whole library, today's list, their kinds of music and the
songs waiting to be met, compact enough to keep on a phone. The catalogue (search, artists, albums) is read as needed.
Also which Apple Music song each one is, so a phone can play it with the screen off (YouTube allows no player that does)."""
import re
import time
from collections import Counter

from . import audio, daily, edition, i18n, library, llm, rotation, signals, store, taste, where, ytm
from .text import fold

TIDY_MODEL = "sonnet"
TIDY_N = 60
APPLE_KEEP_D = 120
APPLE_MISS_D = 21   # a song missing from Apple's catalogue is looked for again after this


# ---------- names ----------

TIDY_SYSTEM = """You clean up the titles of music uploads. For each numbered upload (video title | channel) give the
song's own title and its main performer, exactly as the record writes them in the upload's own language and script:
no channel names, no "MV", "official", "lyrics", "HD", years or hashtags, no translated gloss beside the original.
Keep what tells one recording from another, in brackets after the title: (Live), (Acoustic), (Cover), (Remix).
A cover's performer is whoever sings it here. If you can't tell, return the upload's title and channel unchanged."""
TIDY_SCHEMA = {"type": "object", "additionalProperties": False, "required": ["songs"], "properties": {"songs": {"type": "array", "items": {
    "type": "object", "additionalProperties": False, "required": ["i", "title", "artist"],
    "properties": {"i": {"type": "integer"}, "title": {"type": "string"}, "artist": {"type": "string"}}}}}}


def _db():
    con = store.db()
    con.execute("create table if not exists tidy(vid text primary key, title text, artist text, src text)")
    con.execute("create table if not exists apple(vid text primary key, id text, art text, album text, ms integer, ts real)")
    return con


def _all(con, table: str, vids: list[str]) -> dict:
    out = {}
    for i in range(0, len(vids), 500):
        part = vids[i:i + 500]
        out |= {r["vid"]: r for r in con.execute(f"select * from {table} where vid in ({','.join('?' * len(part))})", part)}
    return out


def _messy(t: dict) -> bool:
    return t.get("type") != "ATV"


def tidy(tracks: list[dict], log=print) -> int:
    """Uploads carry whatever their uploader typed ("【MV】周杰倫 晴天 高清"). Each is read once, for everybody."""
    con = _db()
    todo = [t for t in tracks if _messy(t)]
    have = _all(con, "tidy", [t["vid"] for t in todo])
    todo = [t for t in todo if t["vid"] not in have or have[t["vid"]]["src"] != t["title"]]
    n = 0
    for i in range(0, len(todo), TIDY_N):
        part = todo[i:i + TIDY_N]
        lines = "\n".join(f"{k}. {t['title']} | {', '.join(a['name'] for a in t['artists'][:2])}" for k, t in enumerate(part))
        for x in llm.call(lines, TIDY_SYSTEM, TIDY_SCHEMA, model=TIDY_MODEL, effort="low")["songs"]:
            if 0 <= x["i"] < len(part) and x["title"].strip():
                t = part[x["i"]]
                con.execute("insert or replace into tidy values (?,?,?,?)", (t["vid"], x["title"].strip(), x["artist"].strip(), t["title"]))
                n += 1
        con.commit()
    if n:
        log(i18n.tr("理好了 {n} 个上传视频的歌名", n=n))
    return n


# ---------- the shelf ----------

def _cover(vid: str, thumb: str | None, art: str | None) -> str:
    """An address with {s} where the size goes. Uploads only have a video still; Apple's sleeve is better when known."""
    if thumb and "googleusercontent" in thumb:
        return re.sub(r"=s\d+.*$", "=s{s}", re.sub(r"=w\d+-h\d+", "=w{s}-h{s}", thumb))
    return art or f"https://i.ytimg.com/vi/{vid}/hq720.jpg"


def _row(t: dict, lang: str, tidied=None, apple=None, **more) -> dict:
    title, artists = t["title"], [{"name": a["name"], "id": a.get("id")} for a in t["artists"][:3]]
    if tidied and tidied["src"] == title:
        title = tidied["title"]
        if tidied["artist"] and fold(tidied["artist"]) not in {fold(a["name"]) for a in artists}:
            artists = [{"name": tidied["artist"], "id": None}]
    meta = ytm.cached("track", t["vid"]) or {}
    x = i18n.for_reader({"vid": t["vid"], "title": title, "artists": artists, "album": t.get("album") or meta.get("album")}, lang)
    r = {"v": t["vid"], "t": x["title"], "a": [[a["name"], a["id"]] for a in x["artists"]], "d": t.get("dur") or meta.get("dur") or 0,
         "c": _cover(t["vid"], t.get("thumb") or meta.get("thumb"), apple["art"] if apple else None), "ty": t.get("type") or "",
         "s": "|".join(dict.fromkeys([fold(x["title"]), fold(title), *(fold(a["name"]) for a in artists + x["artists"])]))}
    al = x.get("album") or {}
    if al.get("name"):
        r["al"] = [al["name"], al.get("id")]
    if y := t.get("year") or meta.get("year"):
        r["y"] = int(y) if str(y).isdigit() else None
    if apple and apple["id"]:
        r["am"] = apple["id"]
    return r | {k: v for k, v in more.items() if v not in (None, "", [])}


def today() -> dict:
    """Today's list. The owner's is written into YouTube Music at five; anybody else's is made when they first look."""
    st, date = daily.load(), time.strftime("%Y-%m-%d")
    last = st["days"][-1] if st["days"] else None
    if last and (last["date"] == date or st["pid"]):
        return {"date": last["date"], "pid": st["pid"], "songs": last["songs"]}
    songs = [{"vid": s["vid"], "title": s["title"], "artist": ", ".join(a["name"] for a in s["artists"][:2]), "kind": s["kind"],
              "lane": s.get("lane"), "fit": s.get("fit")} for s in daily.choose()]
    if songs:
        st["days"] = [d for d in st["days"] if daily._ago(d["date"], time.time()) < daily.KEEP_DAYS] + [{"date": date, "songs": songs}]
        store.write_json(store.DAILY, st)
    return {"date": date, "pid": None, "songs": songs}


def home(lang: str | None = None) -> dict:
    con, uid, lang = _db(), store.uid(), lang or i18n.of()
    prof = store.read_json(store.PROFILE) or {}
    assign, tags = prof.get("assign", {}), store.read_json(store.TAGS) or {}
    lib = [t for t in library.load() if not t["long"] and (tags.get(t["vid"]) or {}).get("kind") not in ("clip", "novelty")]
    ed = store.read_json(store.EDITION) or {"lanes": []}
    ed = i18n.convert_tree(ed, ed.get("lang", "zh-Hans"), lang)
    edition.ground([p for l in ed["lanes"] for p in l["picks"] + l.get("reserve", [])])
    why = {p["vid"]: p.get("reason") for l in ed["lanes"] for p in l["picks"] + l.get("reserve", [])}
    now, mine = today(), {t["vid"] for t in lib}
    fresh, _, _ = daily.pools(time.time())
    word = {r["vid"]: r for r in con.execute("select vid, action, lane, ts from feedback where uid=?", (uid,))}
    said = {v: r["action"] for v, r in word.items()}

    heard, last = Counter(), {}
    for r in con.execute("select vid, ts from plays where uid=? and ev='start' and test=0", (uid,)):
        heard[r["vid"]] += 1
        last[r["vid"]] = max(last.get(r["vid"], ""), time.strftime("%Y-%m-%d", time.localtime(r["ts"])))
    for v, h in signals.history().get("songs", {}).items():
        heard[v] += h.get("n") or 0
        last[v] = max(last.get(v, ""), (h.get("last") or "")[:10])

    new = {s["vid"]: s for s in fresh if s["vid"] not in mine}
    for s in now["songs"]:
        if s["vid"] not in mine and s["vid"] not in new and (x := daily._song(s["vid"], s["kind"], lane=s.get("lane"), fit=s.get("fit"))):
            new[s["vid"]] = x
    for v, r in word.items():   # liked here and not in YouTube's list yet (or ever, where writing there is off)
        if r["action"] == "like" and v not in mine and v not in new and (x := daily._song(v, "like", lane=r["lane"])):
            new[v] = x
    vids = [t["vid"] for t in lib] + list(new)
    clean, apple = _all(con, "tidy", vids), _all(con, "apple", vids)
    songs = [_row(t, lang, clean.get(t["vid"]), apple.get(t["vid"]), k="mine", at=t.get("liked_est") or "", l=[x for x in assign.get(t["vid"], []) if x != "none"],
                  g=(tags.get(t["vid"]) or {}).get("lang"), n=heard[t["vid"]] or None, last=last.get(t["vid"])) for t in lib]
    songs += [_row(t, lang, clean.get(v), apple.get(v), k="like" if said.get(v) == "like" else "new",
                   at=time.strftime("%Y-%m-%d", time.localtime(word[v]["ts"])) if said.get(v) == "like" else None, l=[t["lane"]] if t.get("lane") else [],
                   f=round(t["fit"], 2) if t.get("fit") else None, n=heard[v] or None, last=last.get(v), why=why.get(v)) for v, t in new.items()]
    try:
        tst = taste.Taste(library.load(), prof)
        near = [{"vid": s["v"]} for s in songs]
        edition.sound_tags(near, tst)
        for s, x in zip(songs, near):
            if x.get("v"):
                s["z"] = x["v"]
    except Exception:   # noqa: BLE001 - no vectors yet: the player then orders without sound
        pass
    pl = prof.get("lang", "zh-Hans")
    lanes = [{"k": l["key"], "n": i18n.localize(l["name"], pl, lang), "w": i18n.localize(l.get("when") or "", pl, lang)}
             for l in prof.get("lanes", [])]
    at = where.places(fetch=False)
    return {"date": now["date"], "pid": now["pid"], "today": [[s["vid"], s["kind"]] for s in now["songs"]], "lanes": lanes, "songs": songs,
            "no": list({v for v, a in said.items() if a == "dislike"} | rotation.resting()), "country": at[0] if len(at) == 1 else None}


# ---------- the catalogue ----------

def _out(tracks: list[dict], lang: str) -> list[dict]:
    apple = _all(_db(), "apple", [t["vid"] for t in tracks])
    return [_row(t, lang, None, apple.get(t["vid"])) for t in where.sift(tracks, own=True)]


def _quiet(fn, *a, other=None):
    try:
        return fn(*a)
    except Exception:   # noqa: BLE001 - YouTube's parser breaks on odd pages; the rest of the page still works
        return other


def search(q: str, lang: str | None = None) -> dict:
    lang = lang or i18n.of()
    with store.Pool(2) as ex:
        songs, artists = ex.submit(_quiet, ytm.search, q, "songs", 20, other=[]), ex.submit(_quiet, ytm.search, q, "artists", 6, other=[])
        songs, artists = songs.result(), artists.result()[:6]
    with store.Pool(4) as ex:
        pages = list(ex.map(lambda a: _quiet(ytm.artist, a["id"], other={}), artists[:4]))
    return {"songs": _out(songs, lang), "artists": [_face(p, lang) for p in pages if p.get("name")]}


def _face(a: dict, lang: str) -> dict:
    name = i18n.for_reader({"title": "", "vid": "", "artists": [a["name"]]}, lang)["artists"][0]
    return {"id": a["id"], "name": re.sub(r"^(.*[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af].*?) - [\x20-\x7e]+$", r"\1", name), "thumb": a.get("thumb") or ""}


def artist(cid: str, lang: str | None = None) -> dict | None:
    lang = lang or i18n.of()
    a = ytm.artist(cid)
    if not a.get("name"):
        return None

    def sleeve(r):
        al = _quiet(ytm.album, r["id"], other={}) or {}
        return {"id": r["id"], "kind": r["kind"], "title": i18n.for_reader({"vid": "", "title": r["title"], "artists": []}, lang)["title"],
                "year": str(r.get("year") or ""), "thumb": al["tracks"][0]["thumb"]} if al.get("tracks") else None
    with store.Pool(6) as ex:
        releases = [x for x in ex.map(sleeve, a["releases"][:18]) if x and x["thumb"]]
        near = [x for x in ex.map(lambda r: _quiet(ytm.artist, r["id"], other={}), a["related"][:10]) if x.get("name")]
    songs, have = list(a["songs"]), {t["vid"] for t in a["songs"]}
    # the artist's page lists five; a search by name brings the rest of what people play
    songs += [t for t in _quiet(ytm.search, a["name"], "songs", 40, other=[]) if t["vid"] not in have and any(x.get("id") == cid for x in t["artists"])]
    return _face(a, lang) | {"songs": _out(songs[:24], lang), "releases": releases, "related": [_face(x, lang) for x in near]}


def album(aid: str, lang: str | None = None) -> dict | None:
    lang = lang or i18n.of()
    a = _quiet(ytm.album, aid)
    if not a or not a["tracks"]:
        return None
    return {"id": aid, "title": i18n.for_reader({"vid": "", "title": a["title"] or "", "artists": []}, lang)["title"], "year": str(a.get("year") or ""),
            "songs": _out(a["tracks"], lang)}


def asks(lang: str | None = None) -> list[dict]:
    """The lists they asked for in words, newest first."""
    lang = lang or i18n.of()
    got = [i18n.convert_tree(a, a.get("lang", "zh-Hans"), lang) for a in store.read_json(store.ASKS) or []]
    edition.ground([p for a in got for p in a["picks"]])
    apple = _all(_db(), "apple", [p["vid"] for a in got for p in a["picks"]])
    return [{"id": str(a["created"]), "q": a["q"], "name": a.get("intent") or a["q"],
             "songs": [_row(p, lang, None, apple.get(p["vid"]), k="new", f=p.get("fit"), why=p.get("reason")) for p in a["picks"]]} for a in got]


def unlike(vid: str) -> dict | None:
    """Takes a song out of their likes here; the server then tells YouTube. Returns the record, to put back."""
    lib = library.load()
    rec = next((t for t in lib if vid in (t["vid"], t.get("ll"))), None)
    if rec:
        library.save([t for t in lib if t is not rec])
    return rec


# ---------- the same songs on Apple Music ----------

BACKING = re.compile(r"karaoke|カラオケ|オルゴール|오르골|반주|노래방|伴奏|instrumental|backing track|made famous|originally performed|in the style of", re.I)


def find_apple(t: dict) -> dict | None:
    """The recording in Apple's catalogue, by the matcher the previews use (audio._best)."""
    names = [a["name"] if isinstance(a, dict) else a for a in t["artists"]]
    want = {**t, "artists": names}
    for term in audio._queries(want)[:1]:
        for country in ("HK", "US"):
            d = audio._get("https://itunes.apple.com/search", {"term": term, "country": country, "media": "music", "entity": "song", "limit": 10}, audio._itunes) or {}
            got = [{"title": x.get("trackName"), "artist": x.get("artistName", ""), "dur": (x.get("trackTimeMillis") or 0) / 1000, "x": x}
                   for x in d.get("results") or [] if x.get("trackId") and x.get("isStreamable") is not False
                   and (BACKING.search(t["title"]) or not BACKING.search(f"{x.get('trackName')} {x.get('collectionName')} {x.get('artistName')}"))]
            sc, it = audio._best(want, got)
            if sc >= audio.MIN_MATCH:
                x = it["x"]
                return {"id": str(x["trackId"]), "art": (x.get("artworkUrl100") or "").replace("100x100bb", "{s}x{s}bb"), "album": x.get("collectionName") or "",
                        "ms": x.get("trackTimeMillis") or 0}
    return None


def match_apple(tracks: list[dict], budget: int = 40) -> int:
    """Look up what isn't known yet, a few at a time: Apple's search takes about twenty questions a minute."""
    con, now = _db(), time.time()
    have, clean = _all(con, "apple", [t["vid"] for t in tracks]), _all(con, "tidy", [t["vid"] for t in tracks])
    todo = [t for t in tracks if t["vid"] not in have or now - have[t["vid"]]["ts"] > 86400 * (APPLE_KEEP_D if have[t["vid"]]["id"] else APPLE_MISS_D)]
    n = 0
    for t in todo[:budget]:
        c = clean.get(t["vid"])
        if c and c["src"] == t["title"]:
            t = {**t, "title": c["title"], "artists": [c["artist"] or t["artists"][0]["name"]] if t["artists"] or c["artist"] else []}
        try:
            got = find_apple(t) or {}
        except audio.Unavailable:
            break
        con.execute("insert or replace into apple values (?,?,?,?,?,?)", (t["vid"], got.get("id"), got.get("art"), got.get("album"), got.get("ms"), now))
        con.commit()
        n += 1
    return n


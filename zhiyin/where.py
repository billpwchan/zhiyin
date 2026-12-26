"""Where a song can be played.

YouTube plays a record in some countries and not in others, and nothing about the song says so until it fails in the
listener's face: in the first two months 459 songs did, up to 25 in a row, and not one of them had been checked.
YouTube's API knows each song's countries. It doesn't know the listener's, and their address on this site says little
(many reach YouTube through another country, and YouTube goes by that one), so it is read off what did and didn't
play for them."""
import time
import traceback

from . import google, store

KEEP_D = 30   # YouTube's rule for anything kept from its API
RECENT_D = 120   # people move, and change the way they reach YouTube; the newest 400 plays count
# The countries a listener is placed in, likeliest first when what failed fits several. YouTube counts many of the
# addresses its Chinese listeners come through as mainland China, where half the catalogue isn't licensed.
COUNTRIES = ("CN", "HK", "TW", "US", "JP", "SG", "MY", "KR", "GB", "CA", "AU", "DE", "FR", "NL", "TH", "VN", "ID", "PH", "IN", "NZ", "MO")
WIDE = ("HK", "TW", "US", "JP", "SG", "MY", "KR", "GB", "CA", "AU")   # before anything failed: most of these must play it


def _db():
    con = store.db()
    con.execute("create table if not exists playable(vid text primary key, allowed text, blocked text, gone integer, ts real)")
    return con


def facts(vids, fetch: bool = True) -> dict[str, dict]:
    """Per video: {"gone", "allowed" (only these countries) or "blocked" (all but these)}. Public facts about the
    video, asked with the operator's own connection; what can't be asked now is left out."""
    con, vids = _db(), list(dict.fromkeys(vids))
    out = {}
    for i in range(0, len(vids), 500):
        part = vids[i:i + 500]
        for r in con.execute(f"select * from playable where ts>? and vid in ({','.join('?' * len(part))})", (time.time() - KEEP_D * 86400, *part)):
            out[r["vid"]] = {"gone": bool(r["gone"]), "allowed": set(r["allowed"].split()) if r["allowed"] is not None else None,
                             "blocked": set((r["blocked"] or "").split())}
    todo = [v for v in vids if v not in out] if fetch else []
    if not todo or not (google.configured() and google.connected(store.OWNER)):
        return out
    try:
        for i in range(0, len(todo), 50):
            part = todo[i:i + 50]
            got = {x["id"]: x for x in google._call(store.OWNER, "GET", "videos", 1, params={
                "part": "status,contentDetails", "id": ",".join(part), "maxResults": 50}).json().get("items", [])}
            for v in part:
                x = got.get(v)
                reg = (x or {}).get("contentDetails", {}).get("regionRestriction") or {}
                f = {"gone": not x or x.get("status", {}).get("embeddable") is False,
                     "allowed": set(reg["allowed"]) if "allowed" in reg else None, "blocked": set(reg.get("blocked", []))}
                out[v] = f
                con.execute("insert or replace into playable values (?, ?, ?, ?, ?)", (
                    v, " ".join(sorted(f["allowed"])) if f["allowed"] is not None else None, " ".join(sorted(f["blocked"])), int(f["gone"]), time.time()))
            con.commit()
    except Exception as e:   # not knowing must never cost anyone their stations
        traceback.print_exc()
        store.trouble("where", e)
    return out


def shut(f: dict, country: str) -> bool:
    return country not in f["allowed"] if f["allowed"] is not None else country in f["blocked"]


def places(uid: str | None = None, fetch: bool = True) -> tuple[str, ...]:
    """The countries YouTube may take this listener to be in, from the songs that failed and the songs that played:
    one when the failures say so, several when only what played says anything, none when nothing does."""
    rows = store.db().execute("select vid, ev from plays where uid=? and ts>? and test=0 and ev in ('error', 'done') and coalesce(via, '')<>'apple' order by ts desc limit 400",
                              (uid or store.uid(), time.time() - RECENT_D * 86400)).fetchall()
    bad, good = ([v for v in dict.fromkeys(r["vid"] for r in rows if r["ev"] == ev)][:n] for ev, n in (("error", 50), ("done", 100)))
    if not bad and not good:
        return ()
    f = facts(bad + good, fetch)
    bad = [f[v] for v in bad if v in f and not f[v]["gone"]]   # (with the ones no country bars: then it isn't the place)
    good = [f[v] for v in good if v in f and (f[v]["allowed"] is not None or f[v]["blocked"])]

    def share(fs, c):
        return sum(shut(x, c) for x in fs) / len(fs) if fs else 0.0
    if bad:
        best = max(COUNTRIES, key=lambda c: (share(bad, c) - 2 * share(good, c), -COUNTRIES.index(c)))
        if share(bad, best) >= .9 and share(good, best) <= .2:
            return (best,)
    fits = tuple(c for c in COUNTRIES if share(good, c) <= .05)
    return fits if len(good) >= 3 and len(fits) < len(COUNTRIES) else ()


def plays(f: dict | None, at: tuple[str, ...], own: bool = False) -> bool:
    """Whether a song will play for a listener in one of these countries. With nothing known of the place, a song new
    to them has to play in most, and one of their own likes is trusted."""
    if f is None:
        return True
    if f["gone"]:
        return False
    if own and len(at) != 1:
        return True
    at = at or WIDE
    return sum(shut(f, c) for c in at) <= len(at) / 2 if len(at) > 1 else not shut(f, at[0])


def sift(songs: list[dict], fetch: bool = True, at: tuple[str, ...] | None = None, own: bool = False) -> list[dict]:
    """The songs that will play for this listener."""
    if not songs:
        return songs
    f = facts([s["vid"] for s in songs], fetch)
    at = places(fetch=fetch) if at is None else at
    return [s for s in songs if plays(f.get(s["vid"]), at, own)]


def refused(uid: str | None = None) -> set[str]:
    """Songs that failed for this listener and will again. At times YouTube refuses an address everything (one
    listener's 275 songs in two evenings, most of which played for them the next day), which says nothing about the
    songs: a failure counts when the song is gone or barred where they are, when it came on two days, or when nothing
    is known of the song (`sweep` sees to it that something is, wherever YouTube can be asked)."""
    uid = uid or store.uid()
    days = {r["vid"]: r["n"] for r in store.db().execute(
        "select vid, count(distinct date(ts, 'unixepoch', 'localtime')) n from plays where uid=? and ev='error' and test=0 "
        "and vid not in (select vid from plays where uid=? and ev in ('done', 'left')) group by vid", (uid, uid))}
    if not days:
        return set()
    f, at = facts(days, False), places(uid, False)
    return {v for v, n in days.items() if n > 1 or v not in f or f[v]["gone"] or (len(at) == 1 and shut(f[v], at[0]))}


def sweep() -> None:
    con = _db()
    con.execute("delete from playable where ts<?", (time.time() - KEEP_D * 86400,))
    con.commit()
    # what failed is kept known: it says where a listener is, and which failures were the song's own
    facts([r["vid"] for r in con.execute("select distinct vid from plays where ev='error' and test=0")])


"""The operator's back office (`/admin`): what needs them, how people come in and where they stop, who comes back,
whether the picks are any good, what it costs, and whether the machinery runs.

Only the owner's account opens it; to everyone else it doesn't exist. It is about counts, never about a person's
taste: other listeners appear under a number, without name, address or a single song title (docs/privacy.md). Song
titles appear for the owner's own listening only."""
import datetime as dt
import json
import os
import re
import shutil
import sqlite3
import time
from collections import defaultdict

from . import accounts, daily, google, i18n, llm, quality, signals, store, where

HEARD = 2   # songs heard through in a day that make it a day of listening, not a look around
STUCK_TRIES = 3   # the scheduler gives a first run this many goes (server._scheduler)


def _day(ts: float | None) -> str | None:
    return dt.datetime.fromtimestamp(ts).strftime("%Y-%m-%d") if ts else None


def numbers(users: list[dict]) -> dict[str, int]:
    """A lasting number for every listener, so "No. 12" is the same person next month. The owner is 0."""
    nos = store.kv_get("admin:nos", {})
    new = [u["id"] for u in users if u["id"] != store.OWNER and u["id"] not in nos]
    if new:
        top = max(nos.values(), default=0)
        nos.update({uid: top + i for i, uid in enumerate(new, 1)})
        store.kv_set("admin:nos", nos)
    return {**nos, store.OWNER: 0}


def _door(u: dict) -> str:
    ne = u["prefs"].get("netease")
    if ne:
        return "qq" if "qq" in json.dumps(ne) else "163"
    return "youtube" if u.get("google_sub") else "none"


def people(users: list[dict], nos: dict[str, int]) -> list[dict]:
    con = store.db()
    # (a name the owner typed on an invitation; one that came from Google isn't shown)
    invited = {r["uid"]: r["name"] for r in con.execute("select i.uid, i.name from invites i join users u on u.id=i.uid "
                                                        "where json_extract(u.prefs, '$.joined') is null and u.google_sub is null")}
    usd = {r[0]: r[1] for r in con.execute("select uid, sum(usd) from usage group by uid")}
    phone = {r["uid"] for r in con.execute("select uid, ua from sessions") if re.search(r"iPhone|Android|Mobile", r["ua"] or "")}
    liked = defaultdict(lambda: defaultdict(int))
    for r in con.execute("select uid, ts from feedback where action='like'"):
        liked[r["uid"]][_day(r["ts"])] += 1
    failed, turned = defaultdict(lambda: defaultdict(int)), defaultdict(lambda: defaultdict(int))
    songs = {}   # per listener, the ones that will never play for them; any other failure is YouTube refusing their network
    for r in con.execute("select uid, vid, ts from plays where ev='error' and test=0"):
        if r["uid"] not in songs:
            songs[r["uid"]] = where.refused(r["uid"])
        (failed if r["vid"] in songs[r["uid"]] else turned)[r["uid"]][_day(r["ts"])] += 1
    out = []
    for u in users:
        uid, p = u["id"], u["prefs"]
        days = defaultdict(lambda: [0, 0, 0, 0, 0])   # started, heard through, liked, barred or gone, refused with the network
        for x in signals.listens(uid):
            if x["end"] == "error":
                continue
            d = days[_day(x["ts"])]
            d[0] += 1
            d[1] += signals.full(x)
        for i, src in ((2, liked[uid]), (3, failed[uid]), (4, turned[uid])):
            for d, n in src.items():
                days[d][i] = n
        out.append({"no": nos[uid], "name": invited.get(uid) or "", "since": _day(u["created"]), "last": _day(u["last_seen"]),
                    "status": u["status"], "door": _door(u), "lang": p.get("lang"), "ref": p.get("ref") or "",
                    "steps": p.get("counted", []), "fails": p.get("setup_fails", 0), "issue": p.get("setup_issue"),
                    "why": p.get("setup_error"), "google": p.get("google_error"),
                    "likes": (p.get("last_sync") or {}).get("songs", 0), "usd": round(usd.get(uid, 0), 3),
                    "phone": uid in phone, "forgot": bool(p.get("forgot")), "daily": bool(p.get("daily")), "days": dict(days)})
    return out


def songs(users: list[dict], nos: dict[str, int]) -> list[dict]:
    """Every recommended song the first time it played, and whether it was played again on a later day. Titles for the
    owner's own only."""
    out = []
    for u in users:
        uid = u["id"]
        later, titles, lanes = defaultdict(set), {}, {}
        for x in signals.listens(uid):
            if signals.full(x):
                later[x["vid"]].add(_day(x["ts"]))
        if uid == store.OWNER:
            titles = {r["vid"]: (r["title"], r["artist"]) for r in
                      store.db().execute("select vid, title, artist from plays where uid=? and title is not null", (uid,))}
            with store.as_user(uid):
                lanes = {x["key"]: x["name"] for x in i18n.for_reader(store.read_json(store.PROFILE) or {}, "zh-Hans").get("lanes", [])}
        for x in quality.first_listens(0, uid):
            d = _day(x["ts"])
            s = {"p": nos[uid], "d": d, "out": x["out"], "like": x["like"], "nope": x["nope"], "fit": x["fit"],
                 "fam": x["fam"], "slot": x["slot"], "probe": x["probe"], "src": x["src"], "again": any(y > d for y in later[x["vid"]])}
            if uid == store.OWNER:
                t = titles.get(x["vid"], ("", ""))
                s |= {"vid": x["vid"], "t": t[0], "a": t[1], "lane": lanes.get(x["lane"]) or ""}
            out.append(s)
    return out


def costs(nos: dict[str, int]) -> list[list]:
    """[day, who (a listener's number, "cards", "eval" or "gone"), source, calls, usd]"""
    return [[r["day"], nos.get(r["uid"], r["uid"] if r["uid"] in ("cards", "eval") else "gone"), r["source"], r["calls"], round(r["usd"], 4)]
            for r in store.db().execute("select * from usage order by day")]


def _waiting() -> dict:
    rows = store.db().execute("select ts, lang, src from waitlist where admitted is null order by ts").fetchall()
    return {"n": len(rows), "from": _day(rows[0]["ts"]) if rows else None, "to": _day(rows[-1]["ts"]) if rows else None,
            "apps": sum(1 for r in rows if r["src"]), "told": store.kv_get("admin:told")}


def health(seats: dict, jobs: list[dict]) -> dict:
    con = store.db()
    one = lambda q: con.execute(q).fetchone()[0]   # noqa: E731
    disk = shutil.disk_usage(store.DB)
    if not (since := store.kv_get("admin:troubles_from")):
        store.kv_set("admin:troubles_from", since := dt.date.today().isoformat())
    seen = max(llm._seen[0], store.kv_get("worker_seen", 0))
    with store.as_user(store.OWNER):
        dl = daily.load()
        dl = {"on": daily.on(accounts.get()), "days": [{"d": x["date"], "n": len(x["songs"]), "at": x.get("done")} for x in dl["days"][-14:]]}
    return {
        "worker": {"seen": seen, "online": llm.worker_online(), "wanted": one("select count(*) from audio_wanted") if _has("audio_wanted") else 0},
        "quota": {"used": google.quota_used(), "of": google.DAILY_QUOTA},
        "daily": dl, "seats": seats, "jobs": jobs,
        "outbox": {"waiting": one("select count(*) from outbox where done is null"),
                   "failed": one("select count(*) from outbox where error is not null"), "sent": one("select count(*) from outbox where done is not null and error is null")},
        "pool": {"spent": round(llm.pool_spent(30), 2), "of": llm.POOL_USD, "key": bool(llm.API_KEY)},
        "store": {"db": os.path.getsize(store.DB), "free": disk.free, "total": disk.total,
                  "vectors": one("select count(*) from audio") if _has("audio") else 0,
                  "cards": one("select count(*) from cards"), "views": one("select coalesce(sum(views), 0) from cards")},
        "since": since, "troubles": [dict(r) for r in con.execute("select day, place, what, n, last from troubles order by last desc limit 60")],
    }


def _has(table: str) -> bool:
    return bool(store.db().execute("select 1 from sqlite_master where type='table' and name=?", (table,)).fetchone())


def todos(folk: list[dict], h: dict, waiting: dict) -> list[dict]:
    """What the owner would act on, each with a key that changes when the matter does, so "later" lasts until then."""
    out = []
    if waiting["n"] and h["seats"]["open"] and (waiting["told"] or 0) < (_ts(waiting["to"]) or 0):
        out.append({"kind": "waiting", "key": f"waiting:{waiting['n']}:{waiting['to']}", **waiting})
    stuck = [p for p in folk if p["status"] == "error" and p["fails"] >= STUCK_TRIES and p["issue"] != "nochannel" and p["google"] != "revoked"]
    if stuck:
        out.append({"kind": "stuck", "key": "stuck:" + ",".join(f"{p['no']}x{p['fails']}" for p in stuck),
                    "nos": [p["no"] for p in stuck], "from": min(p["since"] for p in stuck)})
    week = (dt.date.today() - dt.timedelta(days=7)).isoformat()
    mute = [(p["no"], sum(v[3] + v[4] for d, v in p["days"].items() if d >= week), sum(v[0] for d, v in p["days"].items() if d >= week)) for p in folk]
    if mute := [m for m in mute if m[1] >= 10 and m[1] > m[2]]:
        out.append({"kind": "mute", "key": "mute:" + ",".join(f"{a}x{b}" for a, b, _ in mute), "nos": [m[0] for m in mute], "n": sum(m[1] for m in mute)})
    days = h["daily"]["days"]
    if h["daily"]["on"] and dt.datetime.now().hour >= 9 and (not days or days[-1]["d"] != dt.date.today().isoformat() or not days[-1]["at"]):
        out.append({"kind": "daily", "key": f"daily:{dt.date.today()}", "last": next((d["d"] for d in reversed(days) if d["at"]), None)})
    if h["pool"]["key"] and h["pool"]["spent"] > h["pool"]["of"] * .8:
        out.append({"kind": "pool", "key": f"pool:{dt.date.today():%Y-%m}", **h["pool"]})
    if h["worker"]["wanted"] and time.time() - (h["worker"]["seen"] or 0) > 2 * 86400:
        out.append({"kind": "worker", "key": f"worker:{_day(h['worker']['seen'])}", "seen": _day(h["worker"]["seen"]), "wanted": h["worker"]["wanted"]})
    if h["store"]["free"] < 3e9:
        out.append({"kind": "disk", "key": "disk", "free": h["store"]["free"]})
    hidden = store.kv_get("admin:later", [])
    return [t for t in out if t["key"] not in hidden]


def _ts(day: str | None) -> float | None:
    return dt.datetime.fromisoformat(day).timestamp() if day else None


def look() -> float | None:
    """When the owner last looked, for the mark on the charts. A page left open or opened twice is one look."""
    last, before = store.kv_get("admin:seen") or [None, None]
    if not last or time.time() - last > 3600:
        last, before = time.time(), last
    store.kv_set("admin:seen", [time.time(), before])
    return before


def everything(seats: dict, jobs: list[dict]) -> dict:
    users = accounts.users()
    nos = numbers(users)
    folk, waiting = people(users, nos), _waiting()
    for j in jobs:
        j["no"] = nos.get(j.pop("uid"), None)
    h = health(seats, jobs)
    return {"now": store.now(), "today": dt.date.today().isoformat(), "seen": look(),
            "events": [list(r) for r in store.db().execute("select day, name, ref, n from events order by day")],
            "refs": store.kv_get("admin:refs", {}), "people": folk, "songs": songs(users, nos), "costs": costs(nos),
            "waiting": waiting, "health": h, "todos": todos(folk, h, waiting)}


# ---------- questions of the owner's own ----------
TABLES = """create table visits(day text, step text, source text, n integer);
-- daily counts of what happened on the site. step: visit 打开网站, yt_down 连不上 YouTube, sample_play 试听示例, card_try 贴歌单链接,
-- card_made 画出唱片, card_year 又画了只看今年的一张, card_private 歌单没公开, card_few 歌单太少, join_start 点了用 Google 加入, join_here 没带歌单、直接挑歌开始, join_ok 注册, join_full 名额满 (2026-12-27 起不再有),
-- join_noscope 注册了但没给 YouTube 权限, first_disc 出了唱片, named 口味起了名字, thin 喜欢太少, ready 拿到第一期电台, setup_error 准备失败,
-- share_open 打开分享, vs_make 做好友对比. source: where the visitor came from (direct 直接打开; zhihu and every zh-… are 知乎, each zh-… one answer there; qr the code on a record)
create table people(no integer, joined text, last_seen text, door text, lang text, status text, likes integer, usd real, phone integer);
-- one row per account; no 0 is the owner. door: youtube, 163, qq, none. status: ready, thin 喜欢太少, error 准备失败, new
create table listens(no integer, day text, hour integer, weekday integer, seconds real, length real, ended text, heard integer,
  started text, own integer, recommended integer);
-- one row per song played. weekday 0 is Monday. ended: done, skip, left, stop, or null (never said). heard 1: to 80% or the end.
-- started: auto 自动接着放, pick, next, station, resume, ask. own 1: one of the listener's own likes
create table picks(no integer, day text, outcome text, liked integer, refused integer, score real, artist_known integer, place integer,
  again integer, title text, artist text, station text);
-- one row per recommended song, the first time it was heard. outcome: good, partial, early, unknown. score: the editor's confidence, 0 to 1.
-- artist_known: 0 new, 1 liked, 2 known. again 1: heard through on a later day too. title, artist and station only for no 0
create table costs(day text, who text, source text, calls integer, usd real);
-- who: a listener's no as text, 'cards' (naming visitors' records) or 'eval'"""

ASK_SYSTEM = f"""You turn the site owner's question into one SQLite SELECT over these tables. Days are YYYY-MM-DD, Hong Kong time.

{TABLES}

Answer with: sql (one SELECT, at most 200 rows, column names in the language of the question, short, no underscores), title (what the
table shows, a plain noun phrase in the language of the question, at most 16 characters, no verdict), chart ("line" when the first column is a day,
week or month, "bar" when it is a category or hour with one number to compare, else "none"). Weeks are named by their Monday:
date(day, 'weekday 0', '-6 days'). Days, hours and weekdays go in their own order, everything else largest first. If the data can't answer it, write the closest query that can and say so in note (one sentence), else note is ""."""
ASK_SCHEMA = {"type": "object", "properties": {"sql": {"type": "string"}, "title": {"type": "string"},
                                               "chart": {"type": "string", "enum": ["line", "bar", "none"]}, "note": {"type": "string"}},
              "required": ["sql", "title", "chart", "note"]}


def _copy() -> sqlite3.Connection:
    """A throwaway database in memory with the same facts and nobody's identity: whatever a question does, it does here."""
    users = accounts.users()
    nos = numbers(users)
    con = sqlite3.connect(":memory:")
    con.executescript(TABLES)
    con.executemany("insert into visits values (?,?,?,?)", [
        (r["day"], r["name"], r["ref"], r["n"]) for r in store.db().execute("select * from events where name!='monitor'")])
    con.executemany("insert into people values (?,?,?,?,?,?,?,?,?)", [
        (p["no"], p["since"], p["last"], p["door"], p["lang"], p["status"], p["likes"], p["usd"], int(p["phone"])) for p in people(users, nos)])
    for u in users:
        shown = {r["vid"] for r in store.db().execute("select distinct vid from shown where uid=?", (u["id"],))}
        rows = []
        for x in signals.listens(u["id"]):
            t = dt.datetime.fromtimestamp(x["ts"])
            rows.append((nos[u["id"]], t.strftime("%Y-%m-%d"), t.hour, t.weekday(), x["pos"], x["dur"], x["end"], int(signals.full(x)),
                         x["src"], int(bool(x["kind"])), int(x["vid"] in shown)))
        con.executemany(f"insert into listens values ({','.join('?' * 11)})", rows)
    con.executemany(f"insert into picks values ({','.join('?' * 12)})", [
        (s["p"], s["d"], s["out"], int(s["like"]), int(s["nope"]), s["fit"], s["fam"], s["slot"], int(s["again"]), s.get("t"), s.get("a"), s.get("lane"))
        for s in songs(users, nos)])
    con.executemany("insert into costs values (?,?,?,?,?)", [(d, str(w), s, n, usd) for d, w, s, n, usd in costs(nos)])
    con.commit()
    con.execute("pragma query_only=1")
    con.set_authorizer(lambda act, *_: sqlite3.SQLITE_DENY if act in (sqlite3.SQLITE_ATTACH, sqlite3.SQLITE_PRAGMA) else sqlite3.SQLITE_OK)
    return con


def run_sql(sql: str, rows: int = 200) -> dict:
    con, until = _copy(), time.time() + 3
    con.set_progress_handler(lambda: time.time() > until, 10_000)   # a query that never ends ends here
    try:
        cur = con.execute(sql.strip().rstrip(";"))
        if not cur.description:
            raise ValueError("SELECT")
        got = cur.fetchmany(rows + 1)
        return {"cols": [c[0] for c in cur.description], "rows": [list(r) for r in got[:rows]], "more": len(got) > rows}
    finally:
        con.close()


def ask(q: str) -> dict:
    """A question in the owner's words, as a query and its answer. A query that doesn't run is mended once."""
    names = "; ".join(f"{k} = {v}" for k, v in store.kv_get("admin:refs", {}).items())
    prompt, tried = f"Today is {dt.date.today()}. Sources by name: {names or 'none'}.\n\n{q}", None
    for _ in range(2):
        a = llm.call(prompt, ASK_SYSTEM, ASK_SCHEMA, model="sonnet", timeout=120)
        try:
            return {**a, **run_sql(a["sql"])}
        except (sqlite3.Error, ValueError) as e:
            tried = e
            prompt += f"\n\nThis did not run ({e}); write it again:\n{a['sql']}"
    raise ValueError(str(tried))


# ---------- what the owner can do about it ----------
def uid_of(no: int) -> str | None:
    return next((uid for uid, n in numbers(accounts.users()).items() if n == no and accounts.get(uid)), None)


def later(key: str, on: bool = True) -> None:
    keys = [k for k in store.kv_get("admin:later", []) if k != key]
    store.kv_set("admin:later", ([*keys, key] if on else keys)[-200:])


def name_source(ref: str, name: str) -> dict:
    refs = store.kv_get("admin:refs", {})
    refs.pop(ref, None)
    if name.strip():
        refs[ref] = name.strip()[:40]
    store.kv_set("admin:refs", refs)
    return refs


def letters() -> list[dict]:
    """The people waiting for a place, for the owner's own mail program: addresses by language, asked for by a press."""
    by = defaultdict(list)
    for r in store.db().execute("select email, lang from waitlist where admitted is null and email like '%@%' order by ts"):
        by[r["lang"] if r["lang"] in ("en", "zh-Hant") else "zh-Hans"].append(r["email"])
    return [{"lang": k, "to": v} for k, v in by.items()]


def find(email: str) -> int | None:
    """Someone writes from an address about their account: which number is it?"""
    r = store.db().execute("select id from users where lower(email)=lower(?)", (email.strip(),)).fetchone()
    return numbers(accounts.users()).get(r["id"]) if r else None

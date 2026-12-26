"""Cards made without an account (from someone's public NetEase or QQ Music likes), and every card anyone chooses to
share by link.

A shared card is only the picture plus the few words its page shows (the name, the roast, how many likes, since when,
how mainstream). The likes it
was drawn from are never stored: the record goes back to the browser that asked for it and is gone from here."""
import base64
import hashlib
import hmac
import json
import re
import secrets
import struct
import time
from collections import Counter
from datetime import date, datetime

from . import ear, i18n, library, llm, netease, profile, store

DIR = store.DATA / "cards"
DIR.mkdir(parents=True, exist_ok=True)
TMP = DIR / "tmp"   # pictures given an address for a while so in-app browsers let them be saved
TMP.mkdir(exist_ok=True)
TMP_S = 2 * 3600
TMP_BYTES = 200_000_000   # all of them together; past it the oldest go first
VS_S = 30 * 86400   # how long a link to compare with a friend works
VS_ID = r"^[A-Za-z0-9_-]{10}$"
VS_KEEP = ("label", "roast", "pop", "n", "since", "lang", "year")
W, H = 1080, 1440
MAX_BYTES = 1_500_000
TOKEN_S = 86400
NAMES_A_DAY = 20     # new names for one playlist per day
MAKES = (200, 600)   # cards from one address per ten minutes: a whole school may share one
SHARES_A_DAY = 500   # links one account or address makes in a day
NAME_LINES = 600
MIN_POP = 20       # songs with a popularity before 大众度 means anything
MIN_YEAR = 10      # songs liked in one year before it makes a record of its own


VERDICT_SCHEMA = {"type": "object", "properties": {"label": {"type": "string"}, "roast": {"type": "string"}},
                  "required": ["label", "roast"]}
ROAST = """

Then write `roast`, @ROAST@ in @LANG@: what a friend with sharp ears would say out loud about this taste to make the
table laugh, the line they will screenshot and post.
- Hang it on something the list really shows: an artist they can't stop liking, a run of the same kind of song, a year
  they never left, how mainstream they are (大众度 below), the guilty pleasure sitting next to the serious stuff.
- Tease the music and the habit, never the person: nothing about looks, age, gender, love life, where they are from,
  money or mental health. Calling the songs emo is fine.
- One idea and one punchline. Don't stack several facts or recite the numbers; pick the one that lands.
- Funny over clever: spoken rhythm, plain words. No compliment dressed up as a roast, no "but deep down" turn, no
  advice, no question to the reader.
- Don't reuse the label's words. No emoji or hashtags."""
ROAST_MAX = {"zh-Hans": (99, 48), "zh-Hant": (99, 48), "en": (32, 999)}   # (words, characters) a card can hold
ROAST_LEN = {"zh-Hans": "one or two sentences, at most 40 Chinese characters",
             "zh-Hant": "one or two sentences, at most 40 Chinese characters",
             "en": "one or two sentences, at most 26 words"}


def scramble(s: str) -> str:
    """The same text always gives the same mark, which says nothing about it to anyone without this server's key."""
    return hmac.new(_key(), f"at:{s}".encode(), hashlib.sha256).hexdigest()[:16]


def _key() -> bytes:
    path = store.DATA / "card.key"
    if not path.exists():
        path.write_bytes(secrets.token_bytes(32))
        path.chmod(0o600)
    return path.read_bytes()


def sign(d: dict) -> str:
    body = base64.urlsafe_b64encode(json.dumps(d, ensure_ascii=False, separators=(",", ":")).encode()).decode().rstrip("=")
    mac = hmac.new(_key(), body.encode(), hashlib.sha256).hexdigest()[:32]
    return f"{body}.{mac}"


def unsign(token: str) -> dict | None:
    body, _, mac = (token or "").partition(".")
    if not body or not hmac.compare_digest(mac, hmac.new(_key(), body.encode(), hashlib.sha256).hexdigest()[:32]):
        return None
    try:
        d = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)))
    except ValueError:
        return None
    return d if d.get("exp", 0) > time.time() else None


def popularity(tracks: list[dict]) -> int | None:
    """大众度: the mean of NetEase's own 0-100 popularity over the likes (its hot chart is 100, a little-known indie
    list about 20, a typical listener's likes 70-80)."""
    pops = [t["pop"] for t in tracks if t.get("pop") is not None]
    return round(sum(pops) / len(pops)) if len(pops) >= MIN_POP else None


def the_year(today: date | None = None) -> tuple[int, bool]:
    """(the year a one-year record is about, whether it is over): this one, or until March the one just past."""
    d = today or datetime.now(netease.BEIJING).date()
    return (d.year - 1, True) if d.month < 3 else (d.year, False)


def _about(tracks: list[dict], total: int, dated: bool = True, year: int | None = None) -> str:
    """The numbers the roast may lean on, in the prompt's own words."""
    first = min((t["liked_est"] for t in tracks if t["liked_est"]), default="")[:4] if dated and not year else ""
    top = Counter(t["artists"][0]["name"] for t in tracks if t["artists"]).most_common(3)
    years = sorted(t["year"] for t in tracks if t["year"] > 1950)
    out = [f"{total} liked songs" + (f", the first liked in {first}" if first else "") + "."]
    if year:
        out.append(f"These are only the songs they liked in {year}: name and tease that year of their listening, not the "
                   "person's taste as a whole.")
    if (pop := popularity(tracks)) is not None:
        out.append(f"大众度 (mean NetEase popularity, 0-100; the hot chart scores 100, a little-known indie list about "
                   f"20, most people's likes 70-80): {pop}.")
    if len(years) >= 30:
        out.append(f"Half the songs came out in {years[(len(years) - 1) // 2]} or before.")
    if top:
        out.append("Most liked artists: " + ", ".join(f"{a} ({n})" for a, n in top) + ".")
    return " ".join(out)


def _short(text: str, lang: str, words: int, chars: int) -> bool:
    return len(text.split()) <= words if lang == "en" else len(text) <= chars


def _clip(roast: str, lang: str) -> str:
    """A roast that is still too long ends at its last full sentence that fits: the card has room for three lines."""
    words, chars = ROAST_MAX[lang]
    if _short(roast, lang, words, chars):
        return roast
    if lang == "en":
        head = " ".join(roast.split()[:words])
        cut = max(head.rfind(p) for p in ".!?")
    else:
        head = roast[:chars]
        cut = max(head.rfind(p) for p in "。！？")
    return head[:cut + 1] if cut > 0 else roast


SERVICE = {"163": "NetEase Cloud Music", "qq": "QQ Music"}


def verdict(tracks: list[dict], total: int, lang: str, model: str = "haiku", app: str = "163", year: int | None = None) -> tuple[str, str]:
    """(label, roast) for a card: the taste's name, and one line teasing it."""
    dated = app != "qq"   # QQ Music's like dates are only estimates: the roast must not count on them
    rows = profile.sample([((t["liked_est"] or "")[:7] if dated else (t.get("released") or "")[:4], t["title"],
                            ", ".join(a["name"] for a in t["artists"][:2])) for t in tracks], NAME_LINES)
    w = i18n.WRITE[lang]
    system = (profile.LABEL_SYSTEM + ROAST).replace("@ROWS@", profile.ROWS[dated]).replace("@LABEL@", w["label"]) \
        .replace("@LANG@", w["lang"]).replace("@SERVICE@", SERVICE[app]).replace("@ROAST@", ROAST_LEN[lang])
    prompt = "About them: " + _about(tracks, total, dated, year) + "\n\nTheir likes:\n" + "\n".join(" | ".join(r) for r in rows)
    label = roast = ""
    for _ in range(3):
        out = llm.call(prompt, system, VERDICT_SCHEMA, model=model, timeout=180, retries=1)
        label, roast = out["label"].strip().rstrip("。.!！"), out["roast"].strip()
        long = [f"\"{v}\" is too long: {rule}." for v, ok, rule in (
            (label, _short(label, lang, 7, 18), w["label"]), (roast, _short(roast, lang, ROAST_MAX[lang][0], ROAST_MAX[lang][1]), ROAST_LEN[lang]))
            if not ok]
        if not long:
            break
        prompt += "\n\n(" + " ".join(long) + ")"
    roast = _clip(roast, lang)
    if lang != "en":   # the script of the likes can leak in (粵語 for a Simplified reader)
        other = "zh-Hant" if lang == "zh-Hans" else "zh-Hans"
        label, roast = (i18n.zh_punct(i18n.convert(v, other, lang)) for v in (label, roast))
    return label, roast


def _verdict(tracks: list[dict], total: int, key: str, lang: str, again: bool, app: str, year: int | None = None) -> tuple[str | None, str | None, str | None]:
    """(label, roast, why there are none). A playlist read today keeps its verdict unless they ask for another."""
    k = hashlib.sha256(f"{key}|{lang}".encode()).hexdigest()[:24]
    today = time.strftime("%Y-%m-%d")
    con = store.db()
    row = con.execute("select label, roast, day, rolls from card_names where k=?", (k,)).fetchone()
    rolls = row["rolls"] if row and row["day"] == today else 0
    kept = (row["label"], row["roast"]) if row else (None, None)
    if row and row["label"] and row["roast"] and (not again or rolls >= NAMES_A_DAY):   # names kept before roasts get one
        return *kept, i18n.tr("今天换了好几次了，明天再换", lang) if again else None
    with store.as_user(store.CARDS):
        if llm.unavailable():
            return *kept, i18n.tr("现在起不了名字，唱片先画好了", lang)
        try:
            label, roast = verdict(tracks, total, lang, app=app, year=year)
        except llm.LLMError:
            return *kept, i18n.tr("起名字的时候出了点问题，再试一次", lang)
    con.execute("insert or replace into card_names(k, label, day, rolls, roast) values (?, ?, ?, ?, ?)",
                (k, label, today, rolls + 1, roast))
    con.execute("delete from card_names where day < ?", (time.strftime("%Y-%m-%d", time.localtime(time.time() - 7 * 86400)),))
    con.commit()
    return label, roast, None


def make(link: str, lang: str, again: bool = False, year: bool = False) -> dict:
    """The record of a pasted list; `year`: of the songs liked in the_year() alone, where the app says when (NetEase) and
    there are enough of them. "one" tells the page how many there are, so it can offer that record or say why not."""
    got = library.app_likes(link, card=True)
    tracks, total, key = got["tracks"], got["total"], got["key"]
    app = key.split(":", 1)[0]
    one = only = None
    if app == "163":
        y, over = the_year()
        mine = [t for t in tracks if (t["liked_est"] or "").startswith(f"{y}-")]
        one = {"year": y, "n": len(mine), "over": over, "few": len(mine) < MIN_YEAR}
        if year and not one["few"]:
            # the finished year is another record than the one drawn before it ended: it gets a name of its own
            tracks, total, key, only = [{**t, "rank": i} for i, t in enumerate(mine)], len(mine), f"{key}|{y}{'' if over else '-'}", y
    label, roast, why = _verdict(tracks, total, key, lang, again, app, only)
    rec = ear.from_tracks(tracks, lang, released=app == "qq", year=only)
    pop = popularity(tracks)
    if pop is not None:
        rec["facts"].insert(0, {"key": "pop", "lead": f"{pop}%",
                                "text": i18n.tr("大众度：你喜欢的歌在网易云的平均热度是 {p}，热歌榜是 100。", lang, p=pop), "vids": []})
    rec.update(list=library.app_link(got["key"]), label=label, roast=roast, pop=pop, n=total, source=app, one=one, year=only, why=why, via=got.get("via"),
               pics={t["vid"]: t["pic"] for t in tracks if t["pic"]})
    since = 0 if only or rec["dates"] == "released" else int(rec["span"][0])   # 0: no year their likes start from
    rec["token"] = sign({"label": label or "", "roast": roast or "", "pop": pop, "n": total, "since": since,
                         "lang": lang, "year": only, "exp": time.time() + TOKEN_S, "nonce": secrets.token_hex(8)})
    return rec


def vs_keep(token: str) -> str | None:
    """A card's name and numbers, kept for a friend to put theirs beside. The id comes from the card itself, so asking
    again gives the same link and one card is kept once."""
    d = unsign(token)
    if not d or not d.get("nonce"):
        return None
    vid = base64.urlsafe_b64encode(hmac.new(_key(), f"vs:{d['nonce']}".encode(), hashlib.sha256).digest()).decode()[:10]
    con = store.db()
    con.execute("insert or replace into kv(k, v) values (?, ?)",
                (f"vs:{vid}", json.dumps({k: d.get(k) for k in VS_KEEP} | {"t": time.time()}, ensure_ascii=False)))
    con.commit()
    return vid


def sweep_vs() -> None:
    con = store.db()
    con.execute("delete from kv where k like 'vs:%' and json_extract(v, '$.t') < ?", (time.time() - VS_S,))
    con.commit()


def vs_get(vid: str) -> dict | None:
    if not re.fullmatch(VS_ID, vid or ""):
        return None
    r = store.db().execute("select v from kv where k=?", (f"vs:{vid}",)).fetchone()
    d = json.loads(r["v"]) if r else None
    return {k: d.get(k) for k in VS_KEEP} if d and d["t"] > time.time() - VS_S else None


def sweep_tmp(room: int = 0) -> None:
    now = time.time()
    kept = []
    for p in TMP.glob("*.jpg"):
        try:
            st = p.stat()
        except FileNotFoundError:
            continue
        if now - st.st_mtime > TMP_S:
            p.unlink(missing_ok=True)
        else:
            kept.append((st.st_mtime, st.st_size, p))
    total = sum(size for _, size, _ in kept) + room
    for _, size, p in sorted(kept):
        if total <= TMP_BYTES:
            break
        p.unlink(missing_ok=True)
        total -= size


def keep_tmp(img: bytes) -> str:
    sweep_tmp(len(img))
    tid = secrets.token_hex(8)
    (TMP / f"{tid}.jpg").write_bytes(img)
    return tid


def jpeg_size(b: bytes) -> tuple[int, int] | None:
    """(width, height) from a baseline or progressive JPEG's frame header."""
    if b[:2] != b"\xff\xd8":
        return None
    i = 2
    while i + 9 < len(b):
        if b[i] != 0xFF:
            return None
        m = b[i + 1]
        if m in (0xD8, 0x01) or 0xD0 <= m <= 0xD7:
            i += 2
            continue
        seg = struct.unpack(">H", b[i + 2:i + 4])[0]
        if m in (0xC0, 0xC1, 0xC2):
            h, w = struct.unpack(">HH", b[i + 5:i + 9])
            return w, h
        i += 2 + seg
    return None


def valid_image(b: bytes) -> bool:
    return 0 < len(b) <= MAX_BYTES and jpeg_size(b) == (W, H)


def shares_today(who: str) -> int:
    since = time.time() - 86400
    return store.db().execute("select count(*) from cards where uid=? and created>?", (who, since)).fetchone()[0]


def save(img: bytes, label: str, lang: str, n: int, since: int, who: str | None, nonce: str | None,
         roast: str | None = None, pop: int | None = None, line: str | None = None, year: int | None = None) -> dict:
    cid = secrets.token_urlsafe(6).replace("-", "x").replace("_", "y")
    key = secrets.token_urlsafe(18)
    (DIR / f"{cid}.jpg").write_bytes(img)
    con = store.db()
    con.execute("insert into cards(id, created, label, lang, n, since, uid, del, nonce, roast, pop, line, year) "
                "values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (cid, time.time(), label, lang, n, since, who, hashlib.sha256(key.encode()).hexdigest(), nonce, roast, pop,
                 line, year))
    con.commit()
    return {"id": cid, "key": key}


def used(nonce: str) -> bool:
    return bool(store.db().execute("select 1 from cards where nonce=?", (nonce,)).fetchone())


def get(cid: str) -> dict | None:
    r = store.db().execute("select * from cards where id=?", (cid,)).fetchone()
    return dict(r) if r and (DIR / f"{cid}.jpg").exists() else None


def seen(cid: str) -> None:
    con = store.db()
    con.execute("update cards set views = views + 1 where id=?", (cid,))
    con.commit()


def remove(cid: str, key: str | None = None, uid: str | None = None, operator: bool = False) -> bool:
    c = get(cid)
    if not c:
        return False
    if not (operator or (key and hmac.compare_digest(c["del"], hashlib.sha256(key.encode()).hexdigest()))
            or (uid and c["uid"] == uid)):
        return False
    (DIR / f"{cid}.jpg").unlink(missing_ok=True)
    con = store.db()
    con.execute("delete from cards where id=?", (cid,))
    con.commit()
    return True


def drop(uid: str) -> None:
    """Every card an account shared comes down with the account."""
    for r in store.db().execute("select id from cards where uid=?", (uid,)).fetchall():
        remove(r["id"], uid=uid)


def listing(limit: int = 50) -> list[dict]:
    return [dict(r) for r in store.db().execute(
        "select id, created, label, lang, n, since, uid, views from cards order by created desc limit ?", (limit,))]

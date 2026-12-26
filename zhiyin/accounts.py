"""Who is listening. A friend joins through an invite link, which signs them in on that device; once they connect
Google they can sign in anywhere with it. Session and invite tokens are random and kept only as sha256."""
import hashlib
import json
import secrets
import shutil
import threading
import time

from . import cards, store

COOKIE = "zy"
SESSION_DAYS = 365
INVITE_DAYS = 14


def _h(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def get(uid: str | None = None) -> dict | None:
    r = store.db().execute("select * from users where id=?", (uid or store.uid(),)).fetchone()
    if not r:
        return None
    u = dict(r)
    u["prefs"] = json.loads(u.get("prefs") or "{}")
    u.pop("tokens", None)
    return u


def prefs(uid: str | None = None) -> dict:
    u = get(uid)
    return u["prefs"] if u else {}


_prefs_lock = threading.Lock()   # read, merge, write: two writers at once would each drop the other's keys


changes = 0   # counts them, for whoever remembers a preference for a moment


def set_prefs(uid: str, **kv) -> dict:
    global changes
    with _prefs_lock:
        p = {**(get(uid) or {}).get("prefs", {}), **kv}
        p = {k: v for k, v in p.items() if v is not None}
        con = store.db()
        con.execute("update users set prefs=? where id=?", (json.dumps(p, ensure_ascii=False), uid))
        con.commit()
        changes += 1
    return p


def set_status(uid: str, status: str) -> None:
    con = store.db()
    con.execute("update users set status=? where id=?", (status, uid))
    con.commit()


def users() -> list[dict]:
    return [get(r["id"]) for r in store.db().execute("select id from users order by created")]


def by_google(sub: str) -> str | None:
    r = store.db().execute("select id from users where google_sub=?", (sub,)).fetchone()
    return r["id"] if r else None


def link_google(uid: str, sub: str, email: str, name: str) -> None:
    con = store.db()
    con.execute("update users set google_sub=?, email=?, name=coalesce(nullif(name, ''), ?) where id=?", (sub, email, name, uid))
    con.commit()


def create(name: str) -> str:
    """Someone who joined on their own with Google, without an invite."""
    uid = "u" + secrets.token_hex(4)
    con = store.db()
    con.execute("insert into users(id, name, created, status) values (?, ?, ?, 'new')", (uid, name.strip(), time.time()))
    con.commit()
    return uid


def with_google() -> int:
    """Accounts tied to a Google account now."""
    return store.db().execute("select count(*) from users where google_sub is not null").fetchone()[0]


def invite(name: str, uid: str | None = None) -> str:
    """A new listener (or a sign-in link for an existing one, e.g. the owner on a new server)."""
    con = store.db()
    if uid is None:
        uid = "u" + secrets.token_hex(4)
        con.execute("insert into users(id, name, created, status) values (?, ?, ?, 'new')", (uid, name.strip(), time.time()))
    elif name.strip():
        con.execute("update users set name=? where id=? and coalesce(name, '')=''", (name.strip(), uid))
    token = secrets.token_urlsafe(18)
    con.execute("insert into invites values (?, ?, ?, ?, null)", (_h(token), uid, name.strip(), time.time()))
    con.commit()
    return token


def redeem(token: str) -> str | None:
    """Invite links stay valid for a fortnight so the friend can open them on a second device."""
    con = store.db()
    r = con.execute("select uid, created from invites where token=?", (_h(token),)).fetchone()
    if not r or time.time() - r["created"] > INVITE_DAYS * 86400 or not get(r["uid"]):
        return None
    con.execute("update invites set used=coalesce(used, ?) where token=?", (time.time(), _h(token)))
    con.commit()
    return r["uid"]


def new_session(uid: str, ua: str = "") -> str:
    token = secrets.token_urlsafe(32)
    con = store.db()
    con.execute("insert into sessions values (?, ?, ?, ?, ?)", (_h(token), uid, time.time(), time.time(), ua[:200]))
    con.execute("update users set last_seen=? where id=?", (time.time(), uid))
    con.commit()
    return token


def session_uid(token: str | None) -> str | None:
    if not token:
        return None
    con = store.db()
    r = con.execute("select uid, last_seen from sessions where id=?", (_h(token),)).fetchone()
    if not r or time.time() - r["last_seen"] > SESSION_DAYS * 86400:
        return None
    if time.time() - r["last_seen"] > 600:
        con.execute("update sessions set last_seen=? where id=?", (time.time(), _h(token)))
        con.execute("update users set last_seen=? where id=?", (time.time(), r["uid"]))
        con.commit()
    return r["uid"]


def end_session(token: str | None) -> None:
    if token:
        con = store.db()
        con.execute("delete from sessions where id=?", (_h(token),))
        con.commit()


def only_here(uid: str, token: str | None) -> None:
    """From when an account is tied to a Google account, that is how it is opened: links made for it before stop
    working, and so do the other browsers they opened, which may not all have been its owner's."""
    con = store.db()
    con.execute("delete from sessions where uid=? and id!=?", (uid, _h(token or "")))
    con.execute("delete from invites where uid=?", (uid,))
    con.commit()


deleted: set[str] = set()   # since this server started: a job still running for one of them must leave nothing behind


def _spent_by(uid: str, to: str, before: str = "9999") -> None:
    con = store.db()
    con.execute("insert into usage(uid, day, source, calls, usd, in_tok, out_tok, cw_tok, cr_tok) "
                "select ?, day, source, calls, usd, in_tok, out_tok, cw_tok, cr_tok from usage where uid=? and day<? "
                "on conflict(uid, day, source) do update set calls = calls + excluded.calls, usd = usd + excluded.usd, "
                "in_tok = in_tok + excluded.in_tok, out_tok = out_tok + excluded.out_tok, cw_tok = cw_tok + excluded.cw_tok, "
                "cr_tok = cr_tok + excluded.cr_tok", (to, uid, before))
    con.execute("delete from usage where uid=? and day<?", (uid, before))
    con.commit()


def sweep_places(days: int) -> None:
    """Where an account was made (scrambled) is only kept while it holds one address's spending together."""
    con = store.db()
    for r in con.execute("select id from users where json_extract(prefs, '$.at') is not null and created < ?", (time.time() - days * 86400,)).fetchall():
        set_prefs(r["id"], at=None)
    day = time.strftime("%Y-%m-%d", time.localtime(time.time() - days * 86400))
    for r in con.execute("select distinct uid from usage where uid like 'gone:%' and day<?", (day,)).fetchall():
        _spent_by(r["uid"], "gone", day)


def sessions(uid: str) -> int:
    return store.db().execute("select count(*) from sessions where uid=?", (uid,)).fetchone()[0]


def delete(uid: str) -> None:
    """Everything the listener left here: likes read from their account, feedback, history, tokens, sessions, shared cards."""
    if uid == store.OWNER:
        raise ValueError("the owner's data stays")
    deleted.add(uid)
    con = store.db()
    # what was spent stays spent: it goes on counting against everybody's budget, under nobody's name
    at = con.execute("select json_extract(prefs, '$.at') from users where id=?", (uid,)).fetchone()
    _spent_by(uid, f"gone:{at[0]}" if at and at[0] else "gone")
    for t in ("feedback", "shown", "plays", "outbox"):
        con.execute(f"delete from {t} where uid=?", (uid,))
    for t, col in (("sessions", "uid"), ("invites", "uid"), ("users", "id")):
        con.execute(f"delete from {t} where {col}=?", (uid,))
    con.execute("delete from kv where k like ?", (f"unliked:{uid}:%",))
    con.commit()
    cards.drop(uid)
    shutil.rmtree(store.USERS / uid, ignore_errors=True)

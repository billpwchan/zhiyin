import json
import time

import pytest
from fastapi.testclient import TestClient

from zhiyin import accounts, admin, server, store


@pytest.fixture
def folk(monkeypatch):
    con = store.db()
    for t in ("users", "plays", "feedback", "events", "usage", "waitlist", "kv", "shown", "troubles", "invites", "sessions"):
        con.execute(f"delete from {t}")
    con.execute("insert into users(id, name, created, status) values ('owner', '', ?, 'ready')", (time.time() - 40 * 86400,))
    con.commit()
    uid = accounts.create("Somebody Real")
    accounts.link_google(uid, "sub1", "someone@example.com", "Somebody Real")
    accounts.set_prefs(uid, joined=True, ref="zhihu", counted=["first_disc", "ready"])
    now = time.time()
    rows = [(v, "k", now - 3 * 86400 + i * 300, ev, pos, uid, "Their Secret Song", "Their Artist", "auto", 200, 0.8)
            for i, v in enumerate(("aaaaaaaaaaa", "bbbbbbbbbbb")) for ev, pos in (("start", 0), ("done", 200))]
    rows += [("ccccccccccc", "k", now - 100, "start", 0, "owner", "My Song", "My Artist", "pick", 200, 0.9),
             ("ccccccccccc", "k", now - 50, "done", 200, "owner", "My Song", "My Artist", "pick", 200, 0.9)]
    con.executemany("insert into plays(vid, lane, ts, ev, pos, uid, title, artist, src, dur, fit, slot) values (?,?,?,?,?,?,?,?,?,?,?,1)", rows)
    con.execute("insert into waitlist(sub, email, name, ts, lang) values ('s2', 'waiting@example.com', 'Waiting Person', ?, 'en')", (now,))
    con.commit()
    return uid


def test_shows_no_one_by_name_address_or_song(folk):
    d = json.dumps(admin.everything({"of": 9, "left": 3, "state": "open"}, []), ensure_ascii=False)
    for secret in ("Somebody", "example.com", "Waiting Person", "Their Secret Song", "Their Artist", folk):
        assert secret not in d
    assert "My Song" in d   # the owner's own listening is the owner's


def test_questions_run_on_a_copy_without_identities(folk):
    got = admin.run_sql("select title from picks where no=1")
    assert got["rows"] == [[None], [None]]
    assert admin.run_sql("select count(*) from people")["rows"] == [[2]]
    for bad in ("select email from users", "attach database '/tmp/x' as x", "insert into people(no) values (9)", "pragma query_only=0"):
        with pytest.raises(Exception):   # noqa: B017 - any refusal will do
            admin.run_sql(bad)


def test_an_endless_query_ends(folk):
    t0 = time.time()
    with pytest.raises(Exception):   # noqa: B017
        admin.run_sql("with recursive r(x) as (select 1 union all select x + 1 from r) select count(*) from r")
    assert time.time() - t0 < 10


def test_numbers_last(folk):
    n = admin.numbers(accounts.users())[folk]
    other = accounts.create("")
    accounts.delete(folk)
    assert admin.numbers(accounts.users())[other] == n + 1
    assert admin.uid_of(n) is None


def test_a_matter_put_off_returns_when_it_changes(folk):
    seats = {"of": 9, "left": 3, "state": "open"}
    t = next(x for x in admin.everything(seats, [])["todos"] if x["kind"] == "waiting")
    admin.later(t["key"])
    assert not [x for x in admin.everything(seats, [])["todos"] if x["kind"] == "waiting"]
    con = store.db()
    con.execute("insert into waitlist(sub, email, ts) values ('s3', 'b@example.com', ?)", (time.time(),))
    con.commit()
    assert [x for x in admin.everything(seats, [])["todos"] if x["kind"] == "waiting"]


def test_only_the_owner_finds_it(folk, monkeypatch):
    monkeypatch.setattr(server, "AUTH", True)
    c = TestClient(server.app)
    head = {"cookie": f"{accounts.COOKIE}={accounts.new_session(folk)}", "x-zhiyin-uid": folk}
    assert c.get("/admin", headers=head).status_code == 404
    assert c.get("/api/admin", headers=head).status_code == 404
    assert c.post("/api/admin/do", json={"what": "letters"}, headers=head).status_code == 404
    assert c.post("/api/admin/ask", json={"sql": "select 1"}, headers=head).status_code == 404
    assert c.get("/api/admin").status_code == 401
    mine = {"cookie": f"{accounts.COOKIE}={accounts.new_session('owner')}", "x-zhiyin-uid": "owner"}
    assert c.get("/api/admin", headers=mine).status_code == 200


def test_a_monitor_is_not_a_visitor(folk):
    def visits():
        return store.db().execute("select coalesce(sum(n), 0) from events where name='visit'").fetchone()[0]

    class R:
        def __init__(self, ua):
            self.headers = {"user-agent": ua}
    assert not server._browser(R("uptime-check (+https://github.com/x/uptime)"))
    assert not server._browser(R("curl/8.6.0"))
    assert not server._browser(R("Mozilla/5.0 (compatible; Googlebot/2.1)"))
    assert server._browser(R("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile Safari/604.1"))
    assert visits() == 0


def test_trouble_is_counted_without_its_message(folk):
    for _ in range(2):
        try:
            store.kv_get(object())
        except Exception as e:
            store.trouble("refresh", e)
    r = [dict(x) for x in store.db().execute("select * from troubles")]
    assert len(r) == 1 and r[0]["n"] == 2 and "store.py:" in r[0]["what"]


def test_what_the_owner_can_do(folk, monkeypatch):
    c = TestClient(server.app, headers={"x-zhiyin-uid": "owner"})
    do = lambda **b: c.post("/api/admin/do", json=b).json()   # noqa: E731
    no = admin.numbers(accounts.users())[folk]
    assert do(what="find", text=" Someone@Example.com ")["no"] == no and do(what="find", text="nobody@example.com")["no"] is None
    assert do(what="letters")["letters"] == [{"lang": "en", "to": ["waiting@example.com"]}]
    assert do(what="name", key="zh-1", text="a post")["refs"] == {"zh-1": "a post"} and do(what="name", key="zh-1")["refs"] == {}
    started = []
    monkeypatch.setattr(server, "_start", lambda kind, fn: started.append((kind, store.uid())))
    monkeypatch.setattr(server, "_can_read", lambda u: True)
    assert do(what="retry", nos=[no])["started"] == 0   # nothing wrong with it
    accounts.set_status(folk, "error")
    accounts.set_prefs(folk, setup_fails=3)
    assert do(what="retry", nos=[no, 0, 99])["started"] == 1 and started == [("setup", folk)]
    assert not accounts.prefs(folk).get("setup_fails")
    assert c.post("/api/admin/do", json={"what": "delete", "nos": [0]}).status_code == 404 and accounts.get("owner")
    do(what="delete", nos=[no])
    assert accounts.get(folk) is None


def test_a_question_whose_query_fails_is_mended_once(folk, monkeypatch):
    got = [{"sql": "select nope from people", "title": "x", "chart": "none", "note": ""},
           {"sql": "select count(*) 人 from people", "title": "账号", "chart": "none", "note": ""}]
    monkeypatch.setattr(admin.llm, "call", lambda *a, **k: got.pop(0))
    assert admin.ask("几个人")["rows"] == [[2]] and not got


def test_an_empty_last_look_does_not_shut_the_owner_out(folk):
    store.kv_set("admin:seen", None)
    assert admin.everything({"of": 9, "left": 3, "state": "open"}, [])["seen"] is not False

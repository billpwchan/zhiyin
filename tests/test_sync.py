import time
import pytest

from zhiyin import server, store


def test_likes_made_before_connecting_go_across_once(monkeypatch):
    from zhiyin import google
    monkeypatch.setattr(google, "writes_back", lambda uid=None: False)
    with store.as_user("u9"):
        assert server._backfill_likes() == 0     # joined read-only: nothing goes across until they allow writing
    monkeypatch.setattr(google, "writes_back", lambda uid=None: True)
    con = store.db()
    for vid in ("a", "b", "c"):
        con.execute("insert into feedback (vid, action, ts, uid) values (?, ?, 1, 'u9')", (vid, "dislike" if vid == "c" else "like"))
    con.execute("insert into outbox(uid, op, vid, arg, created) values ('u9', 'rate', 'a', 'like', 1)")
    con.commit()
    with store.as_user("u9"):
        assert server._backfill_likes() == 1
        assert server._backfill_likes() == 0
    queued = [r["vid"] for r in con.execute("select vid from outbox where uid='u9' order by id")]
    assert queued == ["a", "b"]


def test_a_link_stops_opening_an_account_tied_to_google(monkeypatch):
    from starlette.requests import Request
    from zhiyin import accounts, google
    monkeypatch.setattr(google, "configured", lambda: True)
    tok = accounts.invite("Ming")
    uid = accounts.redeem(tok)
    req = Request({"type": "http", "headers": []})
    assert "set-cookie" not in server.invite_link(tok, req).headers      # opening it only shows whose it is
    assert "set-cookie" in server.invite_open(tok, req).headers          # pressing the button signs in
    accounts.link_google(uid, "sub-1", "ming@example.com", "Ming")
    r = server.invite_link(tok, req)
    assert "set-cookie" not in r.headers and r.headers["location"] == "/auth/google/start?mode=login"
    assert "set-cookie" not in server.invite_open(tok, req).headers


def test_only_a_video_id_names_a_lyrics_file():
    from fastapi.testclient import TestClient
    from zhiyin import lyrics
    c = TestClient(server.app)
    for vid in ("../../users/owner/profile", "/data/google_client", "a.b"):
        assert c.get("/api/lyrics", params={"vid": vid, "t": "x"}).status_code == 422
    with pytest.raises(ValueError):
        lyrics.get("../x", "t", [])


def test_worker_routes_check_the_token_before_reading_a_body(monkeypatch):
    from fastapi.testclient import TestClient
    monkeypatch.setattr(server, "WORKER_TOKEN", "t")
    c = TestClient(server.app)
    assert c.post("/api/worker/result", content=b"{" * 1000).status_code == 403
    r = c.post("/api/worker/llm/x", headers={"x-worker-token": "t"}, json={"data": {}, "usd": -1e9})
    assert r.status_code == 422


def test_a_sibling_site_cannot_post():
    from fastapi.testclient import TestClient
    c = TestClient(server.app)
    assert c.post("/auth/logout", headers={"sec-fetch-site": "same-site"}).status_code == 403
    assert c.post("/auth/logout", headers={"sec-fetch-site": "same-origin"}).status_code == 200


def test_inviting_anyone_needs_an_api_key(monkeypatch):
    from fastapi import HTTPException
    from zhiyin import llm
    monkeypatch.setattr(llm, "API_KEY", False)
    with store.as_user(store.OWNER):
        with pytest.raises(HTTPException) as e:
            server.invite(server.InviteReq(name="Ming"))
    assert e.value.status_code == 409


def test_signing_in_asks_which_google_account_and_speaks_the_apps_language(monkeypatch):
    from urllib.parse import parse_qs, urlparse
    from zhiyin import google
    monkeypatch.setattr(google, "client", lambda: {"id": "c"})
    q = parse_qs(urlparse(google.auth_url("s", "x", False, "me@example.com")).query)
    assert q["login_hint"] == ["me@example.com"] and q["prompt"] == ["select_account"]
    assert parse_qs(urlparse(google.auth_url("s", "x", False)).query)["prompt"] == ["select_account"]
    assert parse_qs(urlparse(google.auth_url("s", "x", True, lang="zh-Hant")).query)["hl"] == ["zh-TW"]
    assert "hl" not in parse_qs(urlparse(google.auth_url("s", "x", True)).query)


def test_starting_a_sign_in_leaves_the_database_writable(monkeypatch):
    import sqlite3
    from fastapi.testclient import TestClient
    from zhiyin import google
    monkeypatch.setattr(google, "configured", lambda: True)
    monkeypatch.setattr(google, "client", lambda: {"id": "c"})
    c = TestClient(server.app)
    for _ in range(2):
        assert c.get("/auth/google/start", params={"mode": "login"}, follow_redirects=False).status_code == 303
    raw = sqlite3.connect(store.DB, timeout=1)
    raw.execute("insert or replace into kv values ('probe', '1')")
    raw.commit()


def test_a_tab_left_open_as_another_account_cannot_write(monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import accounts
    monkeypatch.setattr(server, "AUTH", True)
    a = accounts.redeem(accounts.invite("A"))
    b = accounts.redeem(accounts.invite("B"))
    c = TestClient(server.app)
    c.cookies.set(accounts.COOKIE, accounts.new_session(b))
    stale = c.post("/api/feedback", json={"vid": "abc", "action": "like"}, headers={"X-Zhiyin-Uid": a})
    assert stale.status_code == 409 and stale.json()["detail"] == "account-changed"
    assert store.db().execute("select count(*) from feedback where vid='abc'").fetchone()[0] == 0
    unmarked = c.post("/api/feedback", json={"vid": "abc", "action": "like"})
    assert unmarked.status_code == 409
    assert c.get("/api/jobs").status_code == 200
    ok = c.post("/api/feedback", json={"vid": "abc", "action": "like"}, headers={"X-Zhiyin-Uid": b})
    assert ok.status_code == 200
    assert store.db().execute("select uid from feedback where vid='abc'").fetchone()[0] == b


def test_a_refused_lyric_translation_is_not_shown(monkeypatch):
    import json
    import threading
    from zhiyin import llm, lyrics
    lines = [{"t": i, "x": f"歌詞の行 {i}"} for i in range(10)]
    lyrics._path("refused0001").write_text(json.dumps({"vid": "refused0001", "found": True, "lang": "ja", "lines": lines}))
    summary = "I can't translate these lyrics line by line because the song is copyrighted. Here is a summary instead."
    monkeypatch.setattr(llm, "unavailable", lambda: None)
    monkeypatch.setattr(llm, "call", lambda *a, **k: {"lines": [{"i": 0, "tr": summary}]})
    monkeypatch.setattr(threading, "Thread", lambda target, args, daemon: type("T", (), {"start": lambda s: target(*args)})())
    assert lyrics.translate_later("refused0001", "en")
    d = json.loads(lyrics._path("refused0001").read_text())
    assert d["tr_failed_en"] and not any(l.get("tr_en") for l in d["lines"])
    d["lines"][0]["tr_en"] = summary                     # what a reader already cached before this check got
    assert not any(l.get("tr") for l in lyrics.for_reader(d, "en")["lines"])


def test_section_headings_are_not_shown_as_lyrics():
    from zhiyin import lyrics
    xs = ["hook", "[Chorus]", "Pre-Chorus 2:", "副歌：", "So can you just trust me", "Intro to you", ""]
    d = {"found": True, "lines": [{"t": i, "x": x} for i, x in enumerate(xs)]}
    assert [l["x"] for l in lyrics.for_reader(d, "zh-Hans")["lines"]] == ["So can you just trust me", "Intro to you", ""]


def test_lyrics_with_nothing_to_translate_are_not_sent_again(monkeypatch):
    import json
    import threading
    from zhiyin import llm, lyrics
    lines = [{"t": i, "x": f"line {i}"} for i in range(6)]
    lyrics._path("same0000001").write_text(json.dumps({"vid": "same0000001", "found": True, "lang": "ja", "lines": lines}))
    calls = []
    monkeypatch.setattr(llm, "unavailable", lambda: None)
    monkeypatch.setattr(llm, "call", lambda *a, **k: calls.append(1) or {"lines": [{"i": i, "tr": f"line {i}"} for i in range(6)]})
    monkeypatch.setattr(threading, "Thread", lambda target, args, daemon: type("T", (), {"start": lambda s: target(*args)})())
    assert lyrics.translate_later("same0000001", "en")
    assert not lyrics.translate_later("same0000001", "en") and calls == [1]


def test_someone_not_signed_in_hears_the_sample_in_their_language_and_changes_nothing(monkeypatch):
    from fastapi.testclient import TestClient
    monkeypatch.setattr(server, "AUTH", True)
    monkeypatch.setattr(server, "SAMPLE_ON", [server._install_sample()])
    c = TestClient(server.app)
    en = c.get("/api/state", headers={"accept-language": "en-US"}).json()
    assert en["me"]["sample"] and en["me"]["uid"] == store.SAMPLE and en["edition"]["lanes"]
    tw = c.get("/api/state", headers={"accept-language": "zh-TW"}).json()
    assert tw["me"]["uid"] == store.SAMPLE_ZH and tw["me"]["lang"] == "zh-Hant" and not tw["stale_lang"]
    assert c.get("/", headers={"accept-language": "zh-TW"}).status_code == 200
    assert c.post("/api/feedback", json={"vid": "hp0KiJs0S5g", "action": "like"}).status_code == 401
    assert c.post("/api/refresh", json={}).status_code == 401
    assert c.get("/api/users").status_code == 401
    assert not (store.USERS / store.SAMPLE / "edition.json").read_text() == ""
    assert server._jobs.get((store.SAMPLE, "refresh")) is None     # looking never starts a build
    assert en["owner_name"] == ""

    # what signed-out visitors make the server fetch from YouTube is held, for one address and for all of them together
    from zhiyin import ytm
    monkeypatch.setattr(ytm, "radio", lambda vid, limit=50: {"tracks": []})
    monkeypatch.setattr(server, "SAMPLE_FETCHES", {**server.SAMPLE_FETCHES, "more": (2, 3)})
    monkeypatch.setattr(server, "_rates", {})
    assert [c.get("/api/more?vid=hp0KiJs0S5g").status_code for _ in range(3)] == [200, 200, 429]
    assert [server._may_fetch(server._fetches("/api/more", {}), ip) for ip in ("2.2.2.2", "2.2.2.2")] == [True, False]


def _join(c, monkeypatch, who, mode="join", scope=None, start=None):
    from urllib.parse import parse_qs, urlparse
    from zhiyin import google
    scope = scope or f"openid {google.YT_READ}"
    monkeypatch.setattr(google, "exchange", lambda code, v: {"id_token": who, "scope": scope,
                                                              "access_token": "a", "refresh_token": "r"})
    monkeypatch.setattr(google, "claims", lambda tok: {"sub": tok, "email": f"{tok}@example.com", "name": tok.title()})
    c.cookies.clear()                     # a stranger's browser
    r = c.get(start or f"/auth/google/start?mode={mode}", follow_redirects=False)
    loc = r.headers["location"]
    if mode == "join" and server._yt_open():
        assert "youtube.readonly" in loc and "%2Fyoutube+" not in loc and "%2Fyoutube&" not in loc   # read only
    else:
        assert "youtube" not in loc   # Google's hundred places are gone, or they only sign in: it says who they are
    state = parse_qs(urlparse(r.headers["location"]).query)["state"][0]
    c.cookies.clear()
    c.cookies.set("zy_o", state)
    return c.get(f"/auth/google/callback?state={state}&code=x", follow_redirects=False)


@pytest.fixture
def open_door(monkeypatch):
    """A server anybody may join, with a Google client and a key; `started` collects the jobs it would run."""
    from zhiyin import accounts, google, llm
    monkeypatch.setattr(server, "AUTH", True)
    monkeypatch.setattr(llm, "HOSTED", True)
    monkeypatch.setattr(llm, "API_KEY", True)
    monkeypatch.setattr(google, "client", lambda: {"id": "x", "secret": "y"})
    monkeypatch.setattr(server, "_rates", {})
    store.kv_set("yt_granted", None)
    monkeypatch.setattr(server, "SEATS", accounts.with_google() + 5)
    started = []
    monkeypatch.setattr(server, "_start", lambda kind, fn: started.append((store.uid(), kind)))
    return started


def test_anybody_joins_with_google_and_only_reading_youtube_has_a_limit(open_door, monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import accounts, google, llm
    c = TestClient(server.app)
    left = server._yt_places()
    r = _join(c, monkeypatch, "ann")
    assert r.status_code == 303 and r.headers["location"] == "/" and accounts.COOKIE in r.cookies
    uid = accounts.by_google("ann")
    assert open_door == [(uid, "setup")] and server._yt_places() == left - 1
    with store.as_user(uid):
        assert not google.writes_back() and server._queue_rate("hp0KiJs0S5g", "LIKE") == "read-only"
        assert server._me()["sync_likes"] is False

    # YouTube left unticked on Google's page: they are in all the same, and begin another way
    r = _join(c, monkeypatch, "eve", scope="openid email")
    assert r.headers["location"] == "/?google=noscope" and accounts.by_google("eve") and server._yt_places() == left - 1

    # Google's places are gone, and the month's money too: the door is as open as before
    monkeypatch.setattr(server, "SEATS", server.SEATS - server._yt_places())
    monkeypatch.setattr(llm, "pool_spent", lambda days: llm.POOL_USD)
    assert server._ways() == {"open": True, "google": True, "youtube": False, "verified": False}
    r = _join(c, monkeypatch, "bo", scope="openid email")
    assert r.headers["location"] == "/" and accounts.by_google("bo")

    n = len(accounts.users())
    assert _join(c, monkeypatch, "ann", mode="login", scope="openid email").headers["location"] == "/" and len(accounts.users()) == n   # back in
    accounts.delete(uid)
    assert server._yt_places() == 0     # Google's count never goes down, so an account deleted here gives no place back


def test_the_people_who_waited_for_a_place_walk_in_with_the_list_they_came_with(open_door, monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import accounts
    con, link = store.db(), "https://music.163.com/playlist?id=24381616"
    con.execute("insert into waitlist(sub, email, ts, src) values ('kai', 'kai@example.com', 1, ?)", (link,))
    con.commit()
    r = _join(TestClient(server.app), monkeypatch, "kai", mode="login", scope="openid email")
    uid = accounts.by_google("kai")
    assert r.headers["location"] == "/" and accounts.prefs(uid)["netease"]["link"] == link and open_door[-1] == (uid, "setup")
    assert con.execute("select count(*) from waitlist where sub='kai'").fetchone()[0] == 0


def test_an_account_without_google_ties_itself_to_one_later(open_door, monkeypatch):
    from urllib.parse import parse_qs, urlparse
    from fastapi.testclient import TestClient
    from zhiyin import accounts, google
    c = TestClient(server.app)
    uid = c.post("/api/start").json()["uid"]
    assert uid and accounts.COOKIE in c.cookies and accounts.get(uid)["status"] == "new"
    assert c.post("/api/start", headers={"X-Zhiyin-Uid": uid}).json() == {"ok": True}      # once is enough
    monkeypatch.setattr(google, "exchange", lambda code, v: {"id_token": "zoe", "scope": "openid email"})
    monkeypatch.setattr(google, "claims", lambda tok: {"sub": tok, "email": "zoe@example.com", "name": "Zoe"})
    r = c.get("/auth/google/start?mode=keep", follow_redirects=False)
    assert "youtube" not in r.headers["location"]
    r = c.get(f"/auth/google/callback?state={parse_qs(urlparse(r.headers['location']).query)['state'][0]}&code=x", follow_redirects=False)
    assert r.headers["location"] == "/?google=kept" and accounts.by_google("zoe") == uid
    with store.as_user(uid):
        me = server._me()
    assert me["google"]["signed"] and not me["google"]["connected"]


def test_songs_liked_here_are_a_library_and_enough_of_them_make_stations(open_door, monkeypatch):
    from zhiyin import accounts, library, ytm
    uid = accounts.create("")
    monkeypatch.setattr(ytm, "track", lambda v: {"vid": v, "title": f"Song {v}", "artists": [{"name": f"A{v}", "id": None}], "album": None,
                                                 "dur": 200, "type": "ATV", "thumb": None})
    jobs = {}
    monkeypatch.setattr(server, "_start", lambda kind, fn: jobs.__setitem__(kind, fn))
    with store.as_user(uid):
        def heart(k):
            server.feedback(server.Feedback(vid=f"v{k:010d}", action="like", title=f"Song {k}", artist=f"A{k}"))
            jobs["hearts"](lambda *a, **k: None)
        heart(0)
        assert accounts.get(uid)["status"] == "thin" and [t["source"] for t in library.load()] == ["here"] and "setup" not in jobs
        for k in range(1, server.MIN_LIKES):
            heart(k)
        assert len(library.load()) == server.MIN_LIKES and "setup" in jobs      # the first stations start by themselves
        assert not server._from_youtube(uid)                                   # nothing of it is YouTube's to take back


def test_guards_against_a_script_are_far_past_a_person(open_door):
    assert server._within("t", "a", 2, 60) and server._within("t", "a", 2, 60) and not server._within("t", "a", 2, 60)
    assert server._within("t", "b", 2, 60)       # another address isn't held up
    assert server.ASKS_PER_DAY >= 100 and server.LINK_JOINS_PER_DAY >= 100 and server.STARTS_PER_DAY >= 500


def test_no_one_can_join_a_server_without_an_api_key(monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import google, llm
    monkeypatch.setattr(server, "AUTH", True)
    monkeypatch.setattr(llm, "HOSTED", True)
    monkeypatch.setattr(llm, "API_KEY", False)
    monkeypatch.setattr(google, "client", lambda: {"id": "x", "secret": "y"})
    monkeypatch.setattr(server, "SEATS", 50)
    c = TestClient(server.app)
    assert not server._ways()["open"] and c.post("/api/start").status_code == 403
    r = c.get("/auth/google/start?mode=join", follow_redirects=False)
    assert "youtube" not in r.headers["location"]      # quietly a plain sign-in


def test_a_like_can_stop_speaking_for_your_taste_and_come_back(monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import accounts, settings
    from zhiyin.text import fold
    monkeypatch.setattr(server, "AUTH", True)
    uid = accounts.redeem(accounts.invite("N"))
    with store.as_user(uid):
        store.write_json(store.LIBRARY, {"source": "google", "synced": 1, "tracks": [
            {"rank": 0, "vid": "notme000001", "title": "Baby Shark", "artists": [{"name": "Pinkfong"}], "long": False, "source": "google"},
            {"rank": 1, "vid": "notme000002", "title": "Real Love", "artists": [{"name": "Someone"}], "long": False, "source": "google"}]})
    c = TestClient(server.app)
    c.cookies.set(accounts.COOKIE, accounts.new_session(uid))
    h = {"X-Zhiyin-Uid": uid}
    v = c.post("/api/notme", json={"vid": "notme000001", "on": True}, headers=h).json()["not_me"]
    assert v["songs"] == [{"vid": "notme000001", "title": "Baby Shark", "artist": "Pinkfong"}]
    v = c.post("/api/notme", json={"artist": "Pinkfong", "on": True}, headers=h).json()["not_me"]
    assert v["artists"] == [{"key": fold("Pinkfong"), "artist": "Pinkfong"}]
    assert c.get("/api/state", headers=h).json()["not_me"] == v
    c.post("/api/notme", json={"key": fold("Pinkfong"), "on": False}, headers=h)
    c.post("/api/notme", json={"vid": "notme000001", "on": False}, headers=h)
    with store.as_user(uid):
        assert settings.not_me() == (set(), set())


def test_a_taste_gets_a_new_name_as_often_as_they_like(monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import accounts, llm
    monkeypatch.setattr(server, "AUTH", True)
    monkeypatch.setattr(llm, "unavailable", lambda *a: None)
    started = []
    monkeypatch.setattr(server, "_start", lambda kind, fn: started.append(kind))
    uid = accounts.redeem(accounts.invite("R"))
    c = TestClient(server.app)
    c.cookies.set(accounts.COOKIE, accounts.new_session(uid))
    assert {c.post("/api/ear/label", json={}, headers={"X-Zhiyin-Uid": uid}).status_code for _ in range(12)} == {200}
    assert started == ["label"] * 12


def test_one_listeners_choices_never_reach_another(monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import accounts, settings
    monkeypatch.setattr(server, "AUTH", True)
    a1, a2, b = (accounts.redeem(accounts.invite(n)) for n in ("A1", "A2", "B1"))
    c = TestClient(server.app)
    # each the very first thing a listener does, so there is no settings file yet
    c.cookies.set(accounts.COOKIE, accounts.new_session(a1))
    assert c.post("/api/settings/lane", json={"key": "k", "enabled": False}, headers={"X-Zhiyin-Uid": a1}).status_code == 200
    c.cookies.set(accounts.COOKIE, accounts.new_session(a2))
    assert c.post("/api/notme", json={"artist": "Pinkfong", "on": True}, headers={"X-Zhiyin-Uid": a2}).status_code == 200
    assert settings.DEFAULT == {"lanes": {}, "never": [], "picks_per_lane": 8, "not_me": {"songs": [], "artists": []}}
    with store.as_user(b):
        assert settings.not_me() == (set(), set()) and settings.load()["lanes"] == {}


def test_a_new_listeners_record_has_its_full_shape_before_any_like_is_read(monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import accounts
    monkeypatch.setattr(server, "AUTH", True)
    monkeypatch.setattr(server, "_want_label", lambda: None)
    uid = accounts.redeem(accounts.invite("E1"))
    c = TestClient(server.app)
    c.cookies.set(accounts.COOKIE, accounts.new_session(uid))
    d = c.get("/api/ear", headers={"X-Zhiyin-Uid": uid}).json()
    assert d["songs"] == [] and d["facts"] == [] and d["eras"] == [] and d["sectors"] == [] and d["stage"] == "glimpse"


def test_a_rename_already_under_way_is_not_counted(monkeypatch):
    from fastapi import HTTPException
    from fastapi.testclient import TestClient
    from zhiyin import accounts, llm
    monkeypatch.setattr(server, "AUTH", True)
    monkeypatch.setattr(llm, "unavailable", lambda *a: None)

    def busy(kind, fn):
        raise HTTPException(409, "running")
    monkeypatch.setattr(server, "_start", busy)
    uid = accounts.redeem(accounts.invite("R2"))
    c = TestClient(server.app)
    c.cookies.set(accounts.COOKIE, accounts.new_session(uid))
    assert c.post("/api/ear/label", json={}, headers={"X-Zhiyin-Uid": uid}).status_code == 409
    assert not accounts.prefs(uid).get("label_rolls")
    with store.as_user(uid), pytest.raises(RuntimeError):
        server._label(print)   # no likes yet: no name, and the job counts as failed rather than done


def test_the_way_in_is_counted_by_where_people_came_from_never_who(monkeypatch):
    from fastapi.testclient import TestClient
    browser = {"user-agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Safari/605.1.15"}
    monkeypatch.setattr(server, "AUTH", True)
    monkeypatch.setattr(server, "SAMPLE_ON", [server._install_sample()])
    con = store.db()
    con.execute("delete from events")   # the data folder is shared by the whole run
    con.commit()
    c = TestClient(server.app, headers=browser)
    page = c.get("/?ref=Reddit", headers={"accept-language": "en-US"}).text
    assert 'property="og:image"' in page and "/static/og-en.png" in page and "a playlist every day" in page
    assert c.cookies.get("zy_r") == "reddit"
    c.get("/", headers={"accept-language": "en-US"})   # a second look from the same browser is not a new visit
    TestClient(server.app, headers=browser).get("/", headers={"referer": "https://www.threads.net/@x/post/1"})
    TestClient(server.app, headers=browser).get("/", headers={"user-agent": "Twitterbot/1.0"})   # a link preview is not a visit
    assert c.post("/api/event", json={"name": "sample_play"}).status_code == 200
    assert c.post("/api/event", json={"name": "anything"}).status_code == 422
    rows = {(r["name"], r["ref"]): r["n"] for r in store.db().execute("select name, ref, n from events")}
    assert rows == {("visit", "reddit"): 1, ("visit", "threads.net"): 1, ("sample_play", "reddit"): 1}
    assert [c[1] for c in store.db().execute("pragma table_info(events)")] == ["day", "name", "ref", "n"]


def test_first_runs_wait_in_order_and_are_told_their_place(monkeypatch):
    import threading
    from zhiyin import accounts
    monkeypatch.setattr(server, "HEAVY_AT_ONCE", 1)
    monkeypatch.setattr(server, "_line", [])
    uids, go, done = [accounts.create("") for _ in range(30)], threading.Event(), []

    def first_run(log):
        go.wait(5)
        done.append(store.uid())
        return {"songs": 0}
    before = threading.active_count()
    for u in uids:
        with store.as_user(u):
            server._start("setup", first_run)
    assert threading.active_count() == before + 1 and len(server._line) == 30   # the others wait without a thread each
    with store.as_user(uids[2]):
        assert "2" in server._job_view("setup")["msg"] and server._job_view("setup")["running"]   # one running, one waiting
    with store.as_user(uids[0]):
        assert not server._job_view("setup")["msg"]
    go.set()
    for _ in range(200):
        if not server._line:
            break
        time.sleep(0.01)
    assert done == uids and not server._line


def test_likes_not_read_again_in_30_days_are_deleted_but_the_account_stays(monkeypatch):
    from zhiyin import accounts, google
    monkeypatch.setattr(google, "disconnect", lambda uid: None)
    owner_prefs = accounts.prefs(store.OWNER)
    old, now = time.time() - 29 * 86400, time.time()
    gone = accounts.redeem(accounts.invite("Gone"))
    here = accounts.redeem(accounts.invite("Here"))
    for u in (gone, here):
        accounts.set_status(u, "ready")
    accounts.set_prefs(gone, synced=old, google_error="revoked", ref="x")
    accounts.set_prefs(here, synced=now - 3 * 86400)
    accounts.set_prefs(store.OWNER, synced=old)
    with store.as_user(gone):
        song = {"title": "t", "artists": [{"name": "x", "id": None}], "long": False}
        store.write_json(store.LIBRARY, {"tracks": [{**song, "vid": "a", "source": "google", "rank": 0}]})
        store.write_json(store.GLIMPSE, {"songs": []})
        store.write_json(store.ASKS, {"kept": True})
    with store.as_user(here):
        store.write_json(store.LIBRARY, {"tracks": [{**song, "vid": "b", "source": "google", "rank": 0}]})
    con = store.db()
    con.execute("insert into feedback (uid, vid, action, ts) values (?, 'a', 'like', 0)", (gone,))
    con.commit()
    try:
        users = [accounts.get(u) for u in (store.OWNER, gone, here)]
        store.kv_set("forget_from", None)
        assert server._forget_stale(users) == set()   # a server that just got this rule waits a few days first
        assert accounts.get(gone)["status"] == "ready"
        store.kv_set("forget_from", time.time() - 1)
        assert server._forget_stale(users) == {gone}
        u = accounts.get(gone)
        assert u and u["status"] == "new" and "synced" not in u["prefs"] and u["prefs"]["forgot"]
        with store.as_user(gone):
            assert not store.LIBRARY.exists() and not store.GLIMPSE.exists() and store.ASKS.exists()
        assert store.db().execute("select count(*) from feedback where uid=?", (gone,)).fetchone()[0] == 1
        assert accounts.get(here)["status"] == "ready"
        assert server._forget_stale([accounts.get(gone)]) == set()   # nothing left to forget: it is new again

        # most listeners unread at once is the connection breaking, not people leaving: nothing is deleted
        many = [accounts.redeem(accounts.invite(f"L{i}")) for i in range(4)]
        for m in many:
            accounts.set_status(m, "ready")
            accounts.set_prefs(m, synced=old)
            with store.as_user(m):
                store.write_json(store.LIBRARY, {"tracks": [{**song, "vid": "c", "source": "google", "rank": 0}]})
        assert server._forget_stale([accounts.get(m) for m in many + [here]]) == set()
        assert all(accounts.get(m)["status"] == "ready" for m in many)
    finally:
        accounts.set_prefs(store.OWNER, synced=owner_prefs.get("synced"))


def test_only_what_youtube_returned_has_a_30_day_life(monkeypatch):
    from zhiyin import accounts, google, library
    monkeypatch.setattr(google, "disconnect", lambda uid: None)
    song = {"title": "t", "artists": [{"name": "x", "id": None}], "long": False}
    uid, old = accounts.create(""), time.time() - 200 * 86400
    accounts.set_prefs(uid, synced=old, netease={"link": "https://music.163.com/playlist?id=9", "key": "163:9"})
    with store.as_user(uid):
        store.write_json(store.LIBRARY, {"tracks": [{**song, "vid": "n", "source": "163", "rank": 0}, {**song, "vid": "h", "source": "here", "rank": 1}]})
        assert not server._unread_too_long(accounts.get(uid))         # a public list and songs picked here stay
        store.write_json(store.LIBRARY, {"tracks": [{**song, "vid": "n", "source": "163", "rank": 0}, {**song, "vid": "g", "source": "google", "rank": 1}]})
        assert server._unread_too_long(accounts.get(uid))
        server._forget_youtube(uid)
        assert [t["vid"] for t in library.load()] == ["n"]            # only YouTube's part goes
    assert accounts.prefs(uid)["netease"]["key"] == "163:9" and accounts.get(uid)["status"] == "error"   # made again when they are back


def test_a_first_run_that_failed_goes_on_for_as_long_as_its_listener_is_around(open_door, monkeypatch):
    from zhiyin import accounts, llm
    monkeypatch.setattr(llm, "unavailable", lambda *a: None)
    uid = accounts.create("")
    accounts.set_prefs(uid, netease={"link": "x", "key": "163:9"}, setup_fails=9, setup_ended=time.time() - 3700)
    accounts.set_status(uid, "error")
    with store.as_user(uid):
        server._resume(accounts.get(uid))
        assert open_door == []                                       # nine failures: not every half hour
        server._resume(accounts.get(uid), back=True)
        assert open_door == [(uid, "setup")]                         # but at once when they come back
        monkeypatch.setattr(llm, "unavailable", lambda *a: "no")
        server._resume(accounts.get(uid), back=True)
        assert len(open_door) == 1


def test_a_failed_read_of_the_likes_waits_before_trying_again(monkeypatch):
    from zhiyin import accounts
    uid = accounts.redeem(accounts.invite("Retry"))
    monkeypatch.setitem(server._jobs, (uid, "sync"), {"running": False, "error": "quota", "ended": time.time() - 3600})
    assert server._sync_waits(uid)
    server._jobs[(uid, "sync")]["ended"] = time.time() - 7 * 3600
    assert not server._sync_waits(uid)
    server._jobs[(uid, "sync")] = {"running": False, "error": None, "ended": time.time()}
    assert not server._sync_waits(uid)   # a read that worked doesn't hold the next one back


def test_a_read_that_worked_counts_even_if_filing_the_new_likes_fails(monkeypatch):
    from zhiyin import accounts, library, profile
    uid = accounts.redeem(accounts.invite("Filed"))
    monkeypatch.setattr(library, "sync_from_google", lambda log=None: {"added": 3, "songs": 30})

    def no_claude(log=None):
        raise RuntimeError("Claude is out")
    monkeypatch.setattr(profile, "absorb_new", no_claude)
    with store.as_user(uid), pytest.raises(RuntimeError):
        server._sync_likes(lambda *a, **k: None)
    assert time.time() - accounts.prefs(uid)["synced"] < 5


def test_likes_a_reread_took_in_join_the_stations_on_the_next_sync(monkeypatch):
    from zhiyin import library, profile
    calls = []
    monkeypatch.setattr(library, "sync_from_google", lambda log=None: {"added": 0, "songs": 30})
    monkeypatch.setattr(profile, "absorb_new", lambda log=None: calls.append(1) or 0)
    server._sync_likes(lambda *a, **k: None)
    assert calls == [1]


def test_first_run_steps_count_once_however_often_it_is_retried():
    from zhiyin import accounts
    con = store.db()
    con.execute("delete from events")
    con.commit()
    uid = accounts.redeem(accounts.invite("Steps"))
    accounts.set_prefs(uid, ref="zhihu")
    with store.as_user(uid):
        for _ in range(3):
            server._milestone("setup_error")
        server._milestone("ready")
    rows = {(r["name"], r["ref"]): r["n"] for r in store.db().execute("select name, ref, n from events")}
    assert rows == {("setup_error", "zhihu"): 1, ("ready", "zhihu"): 1}


def test_made_up_sources_cannot_grow_the_counts_without_end():
    con = store.db()
    con.execute("delete from events")
    con.commit()
    for i in range(store.REFS_A_DAY + 5):
        store.count("visit", f"r{i}")
    refs = {r["ref"] for r in store.db().execute("select ref from events")}
    assert len(refs) == store.REFS_A_DAY + 1 and "other" in refs


def test_a_first_run_that_fails_leaves_the_line():
    from zhiyin import accounts
    uid = accounts.redeem(accounts.invite("Fails"))

    def boom(log):
        raise RuntimeError("nope")
    with store.as_user(uid):
        j = server._start("setup", boom)
    for _ in range(50):
        if not j["running"]:
            break
        time.sleep(0.05)
    assert not j["running"] and j["error"] == "nope" and not any(x is j for x in server._line)


def test_an_account_without_a_youtube_channel_is_told_what_to_do(monkeypatch):
    import httpx
    from zhiyin import accounts, google

    def refuse(uid, method, path, cost, **kw):
        r = httpx.Response(401, json={"error": {"errors": [{"reason": "youtubeSignupRequired"}]}},
                           request=httpx.Request(method, f"{google.API}/{path}"))
        r.raise_for_status()
    monkeypatch.setattr(google, "_call", refuse)
    monkeypatch.setattr(server, "_youtube", lambda uid=None: True)
    uid = accounts.redeem(accounts.invite("NoChannel"))
    with store.as_user(uid):
        with pytest.raises(google.NoChannel):
            server._setup(lambda *a, **k: None)
        me = server._me()
    assert me["status"] == "error" and me["setup_issue"] == "nochannel"


def test_what_zhiyin_is_and_does_with_google_data_reads_without_signing_in(monkeypatch):
    from fastapi.testclient import TestClient
    monkeypatch.setattr(server, "AUTH", True)
    c = TestClient(server.app)
    for lang, word in (("en-US", "youtube.readonly"), ("zh-TW", "唯讀"), ("zh-CN", "只读")):
        page = c.get("/about", headers={"accept-language": lang}).text
        assert word in page and 'href="/privacy"' in page and "<!--lang" not in page
    monkeypatch.setattr(server, "CDN", "")
    assert "{cdn}" not in c.get("/privacy").text and "Cloudflare" not in c.get("/privacy").text
    monkeypatch.setattr(server, "CDN", "Cloudflare")
    page = c.get("/privacy", headers={"accept-language": "en-US"}).text
    assert "<b>Cloudflare</b>" in page and "{cdn}" not in page and 'href="/about"' in page
    for path in ("/", "/about", "/privacy"):
        assert "no-transform" in c.get(path).headers["cache-control"]   # a CDN must not inject its analytics


def test_a_request_can_be_taken_off_the_list_one_or_all():
    from fastapi.testclient import TestClient
    with store.as_user(store.OWNER):
        store.write_json(store.ASKS, [{"created": 3.5, "q": "c", "picks": []}, {"created": 2.25, "q": "b", "picks": []},
                                      {"created": 1.0, "q": "a", "picks": []}])
    c = TestClient(server.app)
    assert [a["q"] for a in c.post("/api/ask/delete", json={"created": 2.25}).json()["asks"]] == ["c", "a"]
    assert c.post("/api/ask/delete", json={}).json()["asks"] == []


def test_a_station_keeps_their_words_and_can_be_repicked_alone(monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import edition, llm, settings
    c = TestClient(server.app)
    with store.as_user(store.OWNER):
        assert c.post("/api/settings/lane", json={"key": "jazz", "note": "  少点  trap 鼓点 "}).status_code == 200
        assert settings.lane_view({"key": "jazz"})["note"] == "少点 trap 鼓点"
    started = {}
    monkeypatch.setattr(llm, "unavailable", lambda *a: None)
    monkeypatch.setattr(server, "_start", lambda name, fn: started.update(name=name, fn=fn))
    monkeypatch.setattr(edition, "build", lambda log=None, only=None: started.update(only=only))
    c.post("/api/refresh", json={"lanes": ["jazz"]})
    started["fn"](print)
    assert started["only"] == {"jazz"}
    c.post("/api/refresh")
    started["fn"](print)
    assert started["only"] is None


def test_a_new_edition_comes_a_week_after_the_last_at_five(monkeypatch):
    import datetime as dt
    made = dt.datetime(2026, 10, 20, 9, 30)
    ed = {"created": made.timestamp()}

    class Now(dt.datetime):
        at = None

        @classmethod
        def now(cls, tz=None):
            return cls.at
    monkeypatch.setattr(server.dt, "datetime", Now)
    for at, stale in ((dt.datetime(2026, 10, 21, 6), False), (dt.datetime(2026, 10, 27, 4, 59), False),
                      (dt.datetime(2026, 10, 27, 5), True)):
        Now.at = at
        assert server._edition_stale(ed) is stale, at
    Now.at = dt.datetime(2026, 10, 28, 6)
    assert not server._edition_stale({**ed, "checked": dt.datetime(2026, 10, 27, 5, 30).timestamp()})   # nothing played: checked, wait another week
    assert server._edition_stale(None)


def test_only_the_owner_sees_who_else_listens(monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import accounts
    monkeypatch.setattr(server, "AUTH", True)
    friend = accounts.redeem(accounts.invite("Ming"))
    for uid in (friend,):
        c = TestClient(server.app)
        c.cookies.set(accounts.COOKIE, accounts.new_session(uid))
        assert c.get("/api/users").status_code == 403
        assert not c.get("/api/state").json()["me"]["owner"]   # the page shows the friends list only to the owner
    owner = TestClient(server.app)
    owner.cookies.set(accounts.COOKIE, accounts.new_session(store.OWNER))
    assert {u["name"] for u in owner.get("/api/users").json()["users"]} >= {"Ming"}


def _ne(i, title, artist, dur=200, ar=None):
    return {"vid": f"n{i}", "ne": i, "ne_ar": ar or [i * 10], "title": title, "artists": [{"name": artist}], "album": None,
            "dur": dur, "liked_est": f"2026-0{1 + i % 9}-01", "source": "163", "long": False, "pic": "", "year": 0, "pop": 50}


def _hit(vid, title, artist, dur=200, kind="ATV"):
    return {"vid": vid, "title": title, "artists": [{"name": artist, "id": f"UC{vid}"}], "album": None, "type": kind, "dur": dur}


def test_a_netease_like_is_found_on_youtube_music_by_title_length_and_artist_in_either_script(monkeypatch):
    from zhiyin import library, netease, ytm
    asked = []
    monkeypatch.setattr(netease, "aliases", lambda aid: asked.append(aid) or (["Eason Chan"] if aid == 10 else []))
    hits = {
        "陈奕迅 爱情转移": [_hit("cover0000a", "爱情转移", "陈影"),                 # the same script, another singer: a cover
                        _hit("karaoke00a", "愛情轉移 (Karaoke)", "Eason Chan"),
                        _hit("easonchan1", "愛情轉移", "Eason Chan")],            # NetEase knows him by this name too
        "许巍 曾经的你": [_hit("xuwei00000", "曾经的你 - The Way You Are", "Xu Wei", dur=230)],   # half a minute off
        "Charlie Puth LA Girls": [_hit("davidtort1", "LA Girls", "David Tort")],
        "五月天 拥抱": [_hit("mayday0001", "擁抱", "五月天", dur=203)],
        "宋冬野 斑马，斑马": [_hit("songdongye", "斑马，斑马", "Song Dongye")],     # pinyin, and no NetEase alias
        "那英 默": [_hit("nayingmo01", "默 - Mo", "Na Ying")],
        "Álvaro Soler Sofía": [_hit("alvarosofi", "Sofia", "Alvaro Soler")],
        "宋冬野 安和桥": [_hit("songdongy2", "安和桥", "Sun Yanzi")],
        "Urban Zakapa 그날에 우리": [_hit("zakapa0001", "My Love (그날에 우리)", "Urban Zakapa")],   # Korean in brackets
        "Khalil Fong 爱立刻": [_hit("khalilinst", "愛立刻 - Love Instantly", "Khalil Fong")],   # "Inst" in a word
        "Sia Alive": [_hit("sialive001", "Alive (Live)", "Sia"), _hit("siaalive01", "Alive", "Sia")],
    }
    monkeypatch.setattr(ytm, "search", lambda q, kind="songs", limit=10: hits.get(q, []))
    assert library.match_app(_ne(1, "爱情转移", "陈奕迅"))["vid"] == "easonchan1" and asked == [10]
    assert library.match_app(_ne(2, "曾经的你", "许巍")) is None
    assert library.match_app(_ne(3, "LA Girls", "Charlie Puth")) is None
    assert library.match_app(_ne(4, "拥抱", "五月天"))["vid"] == "mayday0001"
    assert library.match_app(_ne(5, "斑马，斑马", "宋冬野"))["vid"] == "songdongye"
    assert library.match_app(_ne(6, "默", "那英"))["vid"] == "nayingmo01"
    assert library.match_app(_ne(7, "Sofía", "Álvaro Soler"))["vid"] == "alvarosofi"
    assert library.match_app(_ne(8, "安和桥", "宋冬野")) is None   # another singer's pinyin
    assert library.match_app(_ne(9, "그날에 우리", "Urban Zakapa"))["vid"] == "zakapa0001"
    assert library.match_app(_ne(11, "爱立刻", "Khalil Fong"))["vid"] == "khalilinst"
    assert library.match_app(_ne(12, "Alive", "Sia"))["vid"] == "siaalive01"   # the live take is still someone else's


def test_netease_likes_become_the_library_and_an_unliked_song_leaves(monkeypatch):
    from zhiyin import accounts, candidates, library, netease
    uid = accounts.redeem(accounts.invite("Lin"))
    likes = [_ne(1, "爱情转移", "陈奕迅"), _ne(2, "孤岛", "思敏哥哥"), _ne(3, "拥抱", "五月天")]
    found = {1: _hit("easonchan1", "愛情轉移", "Eason Chan"), 3: _hit("mayday0001", "擁抱", "五月天")}
    monkeypatch.setattr(library, "match_app", lambda t: found.get(t["ne"]))
    monkeypatch.setattr(netease, "aliases", lambda aid: [])
    monkeypatch.setattr(netease, "ranking", lambda owner: {3: 100} if owner == 77 else {})

    def got():
        return {"key": "163:5", "owner": 77, "tracks": list(likes), "total": len(likes)}
    seen = []
    with store.as_user(uid):
        r = library.sync_from_app("x", log=lambda *a, **k: None, glimpsed=lambda: seen.append(store.read_json(store.GLIMPSE)), got=got())
        assert r["first"] and r["songs"] == 2 and r["unmatched"] == 1 and len(seen[0]["songs"]) == 3
        lib = library.load()
        assert [(t["vid"], t["rank"], t["ne_score"]) for t in lib] == [("easonchan1", 0, None), ("mayday0001", 1, 100)]
        assert lib[0]["liked_est"] == "2026-02-01" and lib[0]["source"] == "163" and not store.GLIMPSE.exists()
        known = candidates.Known(lib, {})
        # the one YouTube Music has under another name is already theirs, in either script
        assert known.reject({"vid": "other00001", "title": "孤島", "artists": [{"name": "思敏哥哥"}]}) == "same song"
        assert known.reject({"vid": "other00002", "title": "爱情转移 (Live)", "artists": [{"name": "陈奕迅"}]}) == "same song"

        likes[:] = [_ne(4, "红玫瑰", "陈奕迅"), likes[0], likes[1]]   # one new like; 拥抱 unliked on NetEase
        found[4] = _hit("easonchan2", "紅玫瑰", "Eason Chan")
        r = library.sync_from_app("x", log=lambda *a, **k: None, got=got())
        assert (r["added"], r["removed"], r["first"]) == (1, 1, False)
        assert [(t["vid"], t["rank"]) for t in library.load()] == [("easonchan2", -1), ("easonchan1", 0)]



def test_qq_music_likes_are_matched_with_qq_names_and_kept_without_a_ranking(monkeypatch):
    from zhiyin import accounts, library, netease, qqmusic, ytm
    uid = accounts.redeem(accounts.invite("Qi"))
    asked = []
    monkeypatch.setattr(qqmusic, "aliases", lambda mid: asked.append(mid) or (["Eason Chan"] if mid == "S1" else []))
    monkeypatch.setattr(netease, "aliases", lambda aid: pytest.fail("a QQ Music singer looked up on NetEase"))
    monkeypatch.setattr(netease, "ranking", lambda owner: pytest.fail("QQ Music has no ranking to read"))
    hits = {"陈奕迅 富士山下": [_hit("easonfuji1", "富士山下", "Eason Chan")],
            "华莎 (화사) Maria": [_hit("hwasamaria", "Maria", "화사")],
            "G.E.M.邓紫棋 光年之外": [_hit("gemlight01", "光年之外", "G.E.M.")]}
    monkeypatch.setattr(ytm, "search", lambda q, kind="songs", limit=10: hits.get(q, []))

    def qq(i, title, singer, mid):
        return {**_ne(i, title, singer, ar=[mid]), "vid": f"q{i}", "source": "qq", "pop": None, "released": "2009-04-14"}
    likes = [qq(1, "富士山下", "陈奕迅", "S1"), qq(2, "Maria", "华莎 (화사)", "S2"), qq(3, "光年之外", "G.E.M.邓紫棋", "S3"),
             qq(4, "某首独占", "某人", "S4")]
    assert library.match_app(likes[0])["vid"] == "easonfuji1" and asked == ["S1"]   # the name QQ Music gives him in English
    assert library.match_app(likes[1])["vid"] == "hwasamaria"                         # the name inside her QQ Music name
    with store.as_user(uid):
        r = library.sync_from_app("x", log=lambda *a, **k: None, got={"key": "qq:u:oK**", "owner": None, "tracks": likes, "total": 4})
        lib = library.load()
        assert r["unmatched"] == 1 and {t["source"] for t in lib} == {"qq"} and lib[0]["ne_score"] is None
        assert (store.read_json(store.LIBRARY) or {})["source"] == "qq"
        # the taste's name is asked from the year each song came out, not from like dates QQ Music never showed
        from zhiyin import llm, profile
        seen = {}
        monkeypatch.setattr(llm, "call", lambda prompt, system, schema, **k: seen.update(prompt=prompt, system=system) or {"label": "港乐"})
        accounts.set_prefs(uid, netease={"link": "https://y.qq.com/n/ryqq/playlist/7256912512"})
        assert profile.label() == "港乐"
        assert seen["prompt"].startswith("2009 | ") and "QQ Music doesn't show when a song was liked" in seen["system"]


def test_a_netease_or_qq_list_becomes_an_account_from_the_link_alone(open_door, monkeypatch):
    from fastapi.testclient import TestClient
    from zhiyin import accounts, google, llm, netease
    monkeypatch.setattr(google, "client", lambda: None)              # a server without Google takes app listeners all the same
    monkeypatch.setattr(llm, "pool_spent", lambda days: llm.POOL_USD)    # and money being short closes no door
    monkeypatch.setattr(server, "SEATS", 1)                          # nor do Google's places
    con = store.db()
    n = {k: con.execute("select coalesce(sum(n), 0) from events where name=?", (f"join_{k}",)).fetchone()[0] for k in ("163", "qq")}

    def likes(link):
        if "id=24381616" in link:
            return {"key": "163:24381616", "owner": 1, "tracks": [], "total": 30}
        if "encrypt_uin" in link:
            return {"key": "qq:u:oKcPoKoP7i4soz**", "owner": 1, "tracks": [], "total": 30}
        raise netease.Unreadable("link")
    monkeypatch.setattr(server.library, "app_likes", likes)
    share = "分享歌单: https://music.163.com/playlist?id=24381616&userid=1 (来自@网易云音乐)"
    c = TestClient(server.app)
    assert c.post("/api/card/follow", json={"link": "not a link"}).status_code == 422
    r = c.post("/api/card/follow", json={"link": share})
    assert r.json()["go"] == "/" and accounts.COOKIE in r.cookies    # no Google: this browser is the way back
    uid = accounts.session_uid(r.cookies[accounts.COOKIE])
    assert accounts.prefs(uid)["netease"] == {"link": "https://music.163.com/playlist?id=24381616", "key": "163:24381616"}
    assert open_door == [(uid, "setup")] and not accounts.get(uid)["google_sub"]
    with store.as_user(uid):
        assert server._can_read(accounts.get(uid)) and server.account_device()["url"].split("/i/")[1]

    # the same list from another browser is another listener: who keeps it is nobody's business here
    other = TestClient(server.app).post("/api/card/follow", json={"link": share})
    assert other.status_code == 200 and accounts.session_uid(other.cookies[accounts.COOKIE]) != uid
    r = TestClient(server.app).post("/api/card/follow", json={"link": "https://i.y.qq.com/n2/m/share/profile_v2/index.html?encrypt_uin=oKcPoKoP7i4soz**"})
    qq = accounts.session_uid(r.cookies[accounts.COOKIE])
    assert accounts.prefs(qq)["netease"]["key"] == "qq:u:oKcPoKoP7i4soz**"
    with store.as_user(qq):
        assert server._me()["netease"]["app"] == "qq"
    now = {k: con.execute("select sum(n) from events where name=?", (f"join_{k}",)).fetchone()[0] for k in ("163", "qq")}
    assert (now["163"] - n["163"], now["qq"] - n["qq"]) == (2, 1)


def test_a_listener_adds_replaces_and_drops_a_list_next_to_youtube(open_door, monkeypatch):
    from zhiyin import accounts, google, library, netease
    uid, song = accounts.create(""), {"title": "t", "artists": [{"name": "x", "id": None}], "long": False}
    monkeypatch.setattr(google, "connected", lambda u=None: True)      # reading YouTube is no reason to refuse a list
    monkeypatch.setattr(netease, "likes", lambda link, card=False: {"key": f"163:{link[-1]}", "owner": 1, "tracks": [], "total": 30})
    with store.as_user(uid):
        server.app_use(server.LinkReq(link="https://music.163.com/playlist?id=9"))
        assert accounts.prefs(uid)["netease"] == {"link": "https://music.163.com/playlist?id=9", "key": "163:9"} and open_door == [(uid, "setup")]
        store.write_json(store.LIBRARY, {"tracks": [{**song, "vid": "n", "source": "163", "rank": 0}, {**song, "vid": "g", "source": "google", "rank": 1}]})
        store.write_json(store.PROFILE, {"lanes": []})
        server.app_use(server.LinkReq(link="https://music.163.com/playlist?id=7"))     # another list takes its place
        assert [t["vid"] for t in library.load()] == ["g"] and len(open_door) == 2
        assert accounts.prefs(uid)["remake"] and store.PROFILE.exists()      # the stations there are play on until the new ones are made
        store.write_json(store.LIBRARY, {"tracks": [{**song, "vid": "n", "source": "163", "rank": 0}, {**song, "vid": "g", "source": "google", "rank": 1}]})
        server.app_drop()
        assert [t["vid"] for t in library.load()] == ["g"] and "netease" not in accounts.prefs(uid)


WECHAT_IOS = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 "
              "MicroMessenger/8.0.54(0x18003637) NetType/WIFI Language/zh_CN")
LINE_ANDROID = ("Mozilla/5.0 (Linux; Android 14; Pixel 8 Build/AP2A; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 "
                "Chrome/130.0.6723.58 Mobile Safari/537.36 Line/14.19.1")
SAFARI = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 "
          "Mobile/15E148 Safari/604.1")
HOME_SCREEN = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"


def test_inside_wechat_or_line_signing_in_moves_to_the_phones_browser(open_door):
    import json
    import re
    from fastapi.testclient import TestClient
    c = TestClient(server.app)

    def start(ua, path="/auth/google/start?mode=join"):
        return c.get(path, headers={"user-agent": ua}, follow_redirects=False)

    r = start(WECHAT_IOS)                                  # Google would answer 403 disallowed_useragent
    assert r.status_code == 200
    gate = json.loads(re.search(r"const G = (\{.*?\});", r.text).group(1))
    assert gate["mode"] == "outside" and gate["app"] == "wechat" and gate["url"].endswith("/auth/google/start?mode=join")
    for ua in (SAFARI, HOME_SCREEN):                       # a real browser, and a home-screen web app, go straight on
        assert "accounts.google.com" in start(ua).headers["location"]

    r = start(LINE_ANDROID)                                # LINE opens the phone's browser when asked to
    assert r.status_code == 303 and r.headers["location"] == "/auth/google/start?mode=join&openExternalBrowser=1"


def test_their_own_likes_are_found_in_either_script_by_title_singer_or_both():
    from zhiyin import library
    uid = "finder01"
    with store.as_user(uid):
        library.save([
            {"rank": 0, "vid": "aaaaaaaaaa1", "title": "愛情轉移", "artists": [{"name": "陳奕迅"}], "album": {"name": "認了吧"}, "dur": 260, "long": False},
            {"rank": 1, "vid": "aaaaaaaaaa2", "title": "富士山下", "artists": [{"name": "陳奕迅"}], "album": None, "dur": 259, "long": False},
            {"rank": 2, "vid": "aaaaaaaaaa3", "title": "Love Story", "artists": [{"name": "Taylor Swift"}], "album": None, "dur": 235, "long": False},
            {"rank": 3, "vid": "aaaaaaaaaa4", "title": "她說", "artists": [{"name": "林俊傑"}], "album": None, "dur": 320, "long": False},
        ])
        assert [t["vid"] for t in library.find("爱情")] == ["aaaaaaaaaa1"]                 # simplified finds traditional
        assert [t["vid"] for t in library.find("陈奕迅")] == ["aaaaaaaaaa1", "aaaaaaaaaa2"]   # a singer: newest first
        assert [t["vid"] for t in library.find("富士 陈奕迅")] == ["aaaaaaaaaa2"]            # every word must be there
        assert [t["vid"] for t in library.find("love")][0] == "aaaaaaaaaa3"                 # a title beats an album or a singer
        assert library.find("   ") == [] and library.find("周杰伦") == []


def test_a_library_too_small_for_stations_is_read_again_and_goes_on_by_itself(monkeypatch):
    calls = []
    monkeypatch.setattr(server, "_reread_likes", lambda log: calls.append("read") or {"songs": n})
    monkeypatch.setattr(server, "_setup", lambda log: calls.append("setup") or "built")
    n = server.MIN_LIKES - 1
    assert server._look_again(print) == {"songs": n} and calls == ["read"]
    n = server.MIN_LIKES
    assert server._look_again(print) == "built" and calls == ["read", "read", "setup"]


def test_old_lyrics_without_word_timing_are_looked_up_once_more_behind_the_scenes(monkeypatch):
    import json
    import threading
    from zhiyin import lyrics
    monkeypatch.setattr(threading, "Thread", lambda target, daemon: type("T", (), {"start": lambda s: target()})())
    old = {"vid": "oldlyric001", "found": True, "source": "LRCLIB", "words": False, "lines": [{"t": 1, "x": "a"}], "ts": lyrics.RECHECK_BEFORE - 60}
    for vid, words in (("oldlyric001", True), ("oldlyric002", False)):
        lyrics._path(vid).write_text(json.dumps({**old, "vid": vid}))
        found = {"vid": vid, "found": True, "source": "NetEase", "words": words, "lines": [{"t": 1, "x": "a", "w": [[1, 0.5, "a"]]}], "ts": 2e9}
        monkeypatch.setattr(lyrics, "resolve", lambda *a, f=found: f)
        assert lyrics.get(vid, "t", ["a"])["source"] == "LRCLIB"          # shown as it was, this once
    assert json.loads(lyrics._path("oldlyric001").read_text())["source"] == "NetEase"
    kept = json.loads(lyrics._path("oldlyric002").read_text())
    assert kept["source"] == "LRCLIB" and kept["rechecked"]
    monkeypatch.setattr(lyrics, "resolve", lambda *a: pytest.fail("looked up again"))
    lyrics.get("oldlyric002", "t", ["a"])                                  # once is enough


def test_a_singer_looked_up_while_their_names_are_being_saved_never_reads_a_half_written_file(monkeypatch):
    # 2026-10-31: a NetEase first run failed when one thread read the alias file another was still writing
    import pathlib
    import threading
    from zhiyin import netease
    real = pathlib.Path.write_text
    midway, go_on = threading.Event(), threading.Event()

    def write_text(self, data, *a, **kw):
        if self.parent == netease.ALIASES and not midway.is_set():
            real(self, "", *a, **kw)        # the file as a reader would find it halfway through
            midway.set()
            go_on.wait(5)
        return real(self, data, *a, **kw)

    monkeypatch.setattr(pathlib.Path, "write_text", write_text)
    monkeypatch.setattr(netease, "_get", lambda c, path, **p: {"code": 200, "data": {"artist": {"alias": [], "transNames": ["Eason Chan"]}}})
    (netease.ALIASES / "77.json").unlink(missing_ok=True)
    first = []
    t = threading.Thread(target=lambda: first.append(netease.aliases(77)))
    t.start()
    assert midway.wait(5)
    try:
        assert netease.aliases(77) == ["Eason Chan"]
    finally:
        go_on.set()
        t.join()
    assert first == [["Eason Chan"]] and netease.aliases(77) == ["Eason Chan"]


def test_a_korean_singer_qq_music_writes_in_chinese_is_found_under_their_own_name(monkeypatch):
    from zhiyin import library, qqmusic, ytm
    monkeypatch.setattr(qqmusic, "aliases", lambda mid: {"TY": ["태연"], "YR": ["이루마"]}.get(mid, []))

    def qq(i, title, artist, mid, dur):
        return {**_ne(i, title, artist, dur=dur, ar=[mid]), "source": "qq"}
    hits = {
        "太妍 Rain": [_hit("taeyeon001", "Rain", "TAEYEON", dur=223)],
        "太妍 I": [_hit("taeyeonhan", "I", "태연", dur=210)],                      # her Hangul name, from QQ Music
        "太妍 Fine": [_hit("taeyeonfar", "Fine", "TAEYEON", dur=212)],             # three seconds off: not proven
        "李闰珉 Loanna": [_hit(f"other0000{i}", f"Song {i}", "Someone") for i in range(3)]
                       + [_hit("yirumaloan", "Loanna", "Yiruma", dur=262)],       # too far down the search
        "金范洙 그댄 행복에 살텐데": [_hit("kimbumsoo1", "그댄 행복에 살텐데", "Kim Bum Soo", dur=311)],   # a Korean title
        "宋冬野 董小姐": [_hit("sunyanzi01", "董小姐", "Sun Yanzi", dur=200)],          # a Chinese singer's song by another
    }
    monkeypatch.setattr(ytm, "search", lambda q, kind="songs", limit=10: hits.get(q, []))
    assert library.match_app(qq(1, "Rain", "太妍", "TY", 222))["vid"] == "taeyeon001"
    assert library.match_app(qq(2, "I", "太妍", "TY", 210))["vid"] == "taeyeonhan"
    assert library.match_app(qq(3, "Fine", "太妍", "TY", 209)) is None
    assert library.match_app(qq(4, "Loanna", "李闰珉", "YR", 262)) is None
    assert library.match_app(qq(5, "그댄 행복에 살텐데", "金范洙", "KB", 310))["vid"] == "kimbumsoo1"
    assert library.match_app(qq(6, "董小姐", "宋冬野", "SD", 200)) is None


def _song(rows):
    return [{"t": float(t), "x": x} for t, x in rows]


def test_a_lyric_shows_its_chorus_where_lines_come_back_and_its_breaks_where_it_goes_quiet():
    from zhiyin import lyrics
    verse = ["走过你家门口", "灯还亮着", "我没敢停留", "风吹过街角"]
    chorus = ["如果那天我说出口", "你会不会回头", "我们会不会就此不同"]
    rows = [(10 + 4 * i, x) for i, x in enumerate(verse)] + [(26 + 4 * i, x) for i, x in enumerate(chorus)]
    rows += [(60 + 4 * i, x) for i, x in enumerate(["夏天过去了", "你搬去了远方", "信也少了", "我学会了等"])]
    rows += [(76 + 4 * i, x) for i, x in enumerate(chorus[:2] + ["我们会不会就此不一样"])]
    got = lyrics.structure(_song(rows))
    assert [s[2] for s in got["sec"]] == ["chorus", "break", "chorus"]
    # a last line that changes is left to Claude: code only claims the lines that come back
    assert got["sec"][0][:2] == [26.0, 34.0] and got["sec"][1] == [39.0, 60.0, "break"] and got["sec"][2][0] == 76.0
    assert got["heart"] == [] and got["by"] == "code"


def test_section_headings_written_by_the_source_are_taken_as_they_are():
    from zhiyin import lyrics
    rows = [(0, "[Verse]"), (1, "a line"), (4, "another one"), (8, "[Chorus]"), (9, "sing it loud"), (12, "sing it now"),
            (16, "[Bridge]"), (17, "once only"), (20, "[Chorus]"), (21, "sing it loud"), (24, "sing it now")]
    got = lyrics.structure(_song(rows))
    assert [(s[0], s[2]) for s in got["sec"]] == [(9.0, "chorus"), (17.0, "bridge"), (21.0, "chorus")]


def test_claude_names_the_sections_and_the_line_once_and_its_indices_are_checked(monkeypatch):
    import json
    import threading
    from zhiyin import llm, lyrics
    words = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth"]
    lines = _song([(5 * i, f"the {w} line") for i, w in enumerate(words)])
    lyrics._path("stage000001").write_text(json.dumps({"vid": "stage000001", "found": True, "lang": "en", "lines": lines}))
    calls = []
    monkeypatch.setattr(llm, "unavailable", lambda: None)
    monkeypatch.setattr(llm, "call", lambda *a, **k: calls.append(a[0]) or {"chorus": [[2, 3], [9, 12], [5]], "bridge": [[6, 6]], "heart": 7})
    monkeypatch.setattr(threading, "Thread", lambda target, args, daemon: type("T", (), {"start": lambda s: target(*args)})())
    assert lyrics.stage_later("stage000001")
    got = lyrics.stage(json.loads(lyrics._path("stage000001").read_text()))
    assert got["by"] == "AI" and got["sec"] == [[10.0, 20.0, "chorus"], [30.0, 35.0, "bridge"]] and got["heart"] == [35.0]
    assert "5\t25.0\tthe sixth line" in calls[0]
    assert not lyrics.stage_later("stage000001") and len(calls) == 1


# ---------- what an outside check of the open door found (2026-12-26) ----------

def _likes(n, src, at=0):
    return [{"rank": i, "vid": f"{src}{i:07d}xx", "mv": None, "ll": f"{src}{i:07d}xx", "type": "ATV", "title": f"{src} song {i}", "artists": [{"name": f"{src} singer {i}", "id": None}],
             "album": None, "dur": 200, "liked_est": "2025-01-01", "source": {"g": "google", "n": "163", "h": "here"}[src], "long": False,
             **({"ne": i + 1} if src == "n" else {})} for i in range(at, at + n)]


def _app_got(n, bad=()):
    return {"key": "163:9", "owner": 1, "user": None, "total": n, "via": None, "tracks": [
        {"rank": i, "vid": f"n{i + 1}", "ll": None, "title": f"n song {i}", "artists": [{"name": f"n singer {i}"}], "album": None, "dur": 200, "liked_est": "2025-02-01",
         "source": "163", "long": False, "pic": "", "year": 2020, "pop": 50, "ne": i + 1, "ne_ar": []} for i in range(n)]}


def test_a_list_cut_off_halfway_costs_none_of_the_likes_that_were_there(monkeypatch):
    from zhiyin import accounts, library
    monkeypatch.setattr(library.netease, "ranking", lambda owner: {})
    monkeypatch.setattr(library, "_aliases", lambda t, n: [])
    with store.as_user(accounts.create("half")):
        store.write_json(store.LIBRARY, {"tracks": _likes(60, "g") + [{**t, "source": "snapshot"} for t in _likes(5, "h", 900)], "google_since": 1.0})

        def match(t):
            if t["ne"] > 40:
                raise RuntimeError("the server was restarted")
            return {"vid": f"m{t['ne']:09d}x", "type": "ATV", "title": t["title"], "artists": t["artists"], "dur": 200}
        monkeypatch.setattr(library, "match_app", match)
        with pytest.raises(RuntimeError):
            library.sync_from_app("https://music.163.com/playlist?id=9", log=lambda *a, **k: None, got=_app_got(90))
        assert sum(t["source"] == "google" for t in library.load()) == 60 and any(t["source"] == "163" for t in library.load())   # playable meanwhile
        assert {t["source"] for t in library._whole()["tracks"]} == {"google", "snapshot"}
        # one song nobody answers for doesn't stop the rest
        monkeypatch.setattr(library, "match_app", lambda t: match({**t, "ne": 41 if t["ne"] == 7 else min(t["ne"], 40)}) and {
            "vid": f"m{t['ne']:09d}x", "type": "ATV", "title": t["title"], "artists": t["artists"], "dur": 200})
        r = library.sync_from_app("https://music.163.com/playlist?id=9", log=lambda *a, **k: None, got=_app_got(50))
        by = [t["source"] for t in library.load()]
        assert (by.count("google"), by.count("snapshot"), by.count("163"), r["unmatched"]) == (60, 5, 49, 1)
        assert not any(t.get("half") for t in library.load())


def test_leaving_one_place_leaves_the_likes_of_the_others(monkeypatch):
    from zhiyin import accounts, google, library
    with store.as_user(accounts.create("two")):
        store.write_json(store.LIBRARY, {"tracks": _likes(30, "g") + _likes(30, "n"), "google_since": time.time(), "source": "163",
                                         "netease": {"key": "163:9", "user": 5}, "unmatched": [{"ne": 1}]})
        assert library.app_page()
        assert library.drop("163") == 30
        lib = store.read_json(store.LIBRARY)
        assert library.app_page() is None and "unmatched" not in lib and len(lib["tracks"]) == 30   # its profile isn't read any more
        # YouTube's older likes, which had been kept under NetEase's name, are found again
        items = [{"vid": f"g{i:07d}xx", "at": "2020-01-01T00:00:00Z", "title": f"g song {i}", "channel": "c"} for i in range(60)]
        monkeypatch.setattr(google, "likes", lambda uid, log=None: items)
        monkeypatch.setattr(google, "videos", lambda uid, vids: {v: {"cat": google.MUSIC_CATEGORY, "dur": 200, "title": v, "channel": "c"} for v in vids})
        monkeypatch.setattr(library, "_from_like", lambda it, v: {**_likes(1, "g")[0], "vid": it["vid"], "ll": it["vid"], "title": it["title"], "artists": [{"name": it["vid"], "id": None}]})
        library.sync_from_google(log=lambda *a, **k: None)
        assert len(library.load()) == 60 and "google_all" not in store.read_json(store.LIBRARY)
        # and once nothing of YouTube's is left, nothing says there is
        library.drop("google")
        assert "google_since" not in store.read_json(store.LIBRARY) and not server._from_youtube(store.uid())
        store.write_json(store.LIBRARY, {"tracks": _likes(3, "h"), "google_since": 1.0})
        library.drop("google")
        assert not server._from_youtube(store.uid()) and len(library.load()) == 3


def test_a_heart_taken_back_is_gone_for_good():
    from fastapi.testclient import TestClient
    from zhiyin import accounts, library, ytm
    uid = accounts.create("undo")
    with store.as_user(uid):
        ytm._cached("track", ytm._in("heartheart1"), ytm.DAY, lambda: {"vid": "heartheart1", "title": "T", "artists": [{"name": "A", "id": "UCa"}], "type": "ATV", "dur": 200})
        server.feedback(server.Feedback(vid="heartheart1", action="like", title="T", artist="A"))
        library.adopt()
        assert [t["vid"] for t in library.load()] == ["heartheart1"]
        server.feedback(server.Feedback(vid="heartheart1", action="undo"))
        assert library.load() == [] and library.adopt() == 0
    c = TestClient(server.app)
    for bad in ({"artist_id": '"><img src=x onerror=alert(1)>'}, {"action": "x"}, {"scope": "all"}, {"lane": "x" * 200}):
        assert c.post("/api/feedback", json={"vid": "a", "action": "like", **bad}).status_code == 422


def test_two_hearts_at_once_put_a_song_in_once(monkeypatch):
    from zhiyin import accounts, library
    with store.as_user(accounts.create("twice")):
        c = store.db()
        c.execute("insert into feedback(ts, vid, title, artist, action, uid) values(?, 'heartheart2', 'T2', 'A', 'like', ?)", (time.time(), store.uid()))
        c.commit()
        nested = []

        def about(vid):   # while one looks the song up, the other goes all the way through
            if not nested:
                nested.append(1)
                assert library.adopt() == 1
            return {"title": "T2", "artists": [{"name": "A", "id": None}], "type": "ATV"}
        monkeypatch.setattr(library, "_about", about)
        assert library.adopt() == 0 and [t["vid"] for t in library.load()] == ["heartheart2"]


def test_what_youtube_said_is_gone_everywhere_after_the_deadline():
    from zhiyin import accounts
    uid = accounts.create("gone")
    with store.as_user(uid):
        store.write_json(store.LIBRARY, {"tracks": _likes(3, "g"), "google_since": 1.0})
        store.write_json(store.DAILY, {"days": [{"date": "2026-12-26", "songs": [{"vid": "g0000001xx", "title": "secret", "artist": "a", "kind": "mine"}]}]})
        store.kv_set(f"unliked:{uid}:g0000002xx", _likes(1, "g")[0])
    server._forget_youtube(uid)
    left = "".join(p.read_text() for p in (store.USERS / uid).rglob("*.json"))
    assert "secret" not in left and "g song" not in left and set(store.kv_get(f"unliked:{uid}:g0000002xx")) == {"at"}


def test_a_link_to_an_account_says_whose_it_is_and_waits_for_a_press(open_door):
    from fastapi.testclient import TestClient
    from zhiyin import accounts
    theirs = accounts.create("")
    with store.as_user(theirs):
        store.write_json(store.LIBRARY, {"tracks": _likes(3, "h")})
    link = f"/i/{accounts.invite('', theirs)}"
    c = TestClient(server.app, follow_redirects=False, headers={"accept-language": "zh-CN"})
    r = c.get(link + "?go=1")
    assert r.status_code == 200 and "set-cookie" not in r.headers and '"n": 3' in r.text
    for h in ({"sec-fetch-site": "cross-site"}, {"origin": "https://evil.example"}, {"origin": "null"}):
        assert c.post(link, headers=h).status_code == 403
    r = c.post(link, headers={"sec-fetch-site": "same-origin"})
    assert r.status_code == 303 and accounts.session_uid(r.cookies.get(accounts.COOKIE)) == theirs
    # tied to Google from this browser: the other ones, and the link, stop opening it
    here, there = accounts.new_session(theirs), accounts.new_session(theirs)
    accounts.only_here(theirs, here)
    assert accounts.session_uid(here) == theirs and accounts.session_uid(there) is None and accounts.redeem(link[3:]) is None


def test_hearts_given_before_signing_in_come_along_when_they_say_so(open_door):
    from fastapi.testclient import TestClient
    from zhiyin import accounts
    old, new = accounts.create("Old"), accounts.create("")
    con, now = store.db(), time.time()
    for u, v, what, at in ((old, "bothbothbo1", "like", 9), (new, "bothbothbo1", "like", 1), (new, "newnewnewn1", "like", 1),
                           (old, "turnedaway1", "dislike", 9), (new, "turnedaway1", "like", 1), (old, "latterword1", "like", 1), (new, "latterword1", "dislike", 9)):
        con.execute("insert into feedback(vid, action, scope, title, artist, ts, uid) values (?, ?, 'song', 't', 'a', ?, ?)", (v, what, now - at, u))
    con.commit()
    store.kv_set("carry:tok", {"new": new, "old": old, "t": now})
    stranger = TestClient(server.app, follow_redirects=False)
    assert stranger.post("/auth/google/carry?t=tok").headers["location"] == "/" and accounts.get(new)   # only from the browser that asked
    c = TestClient(server.app, follow_redirects=False)
    c.cookies.set(accounts.COOKIE, accounts.new_session(new))
    r = c.get("/auth/google/carry?t=tok")
    assert '"k": 3' in r.text and '"name": "Old"' in r.text and accounts.get(new)     # looking decides nothing
    r = c.post("/auth/google/carry?t=tok")
    assert r.headers["location"] == "/?google=back" and accounts.session_uid(r.cookies.get(accounts.COOKIE)) == old and accounts.get(new) is None
    assert dict(con.execute("select vid, action from feedback where uid=?", (old,)).fetchall()) == {
        "bothbothbo1": "like", "newnewnewn1": "like", "turnedaway1": "like", "latterword1": "like"}   # the later word counts
    # an account with more to it than hearts isn't folded into another
    for k in ("PROFILE", "ASKS", "HISTORY"):
        full = accounts.create("")
        with store.as_user(full):
            store.write_json(getattr(store, k), {})
        assert not server._only_hearts(full)
    page = accounts.create("")
    accounts.set_prefs(page, pages=["x"])
    assert not server._only_hearts(page) and server._only_hearts(accounts.create(""))


def test_accounts_made_in_a_row_from_one_address_leave_the_others_their_turn(monkeypatch):
    from zhiyin import accounts, llm
    monkeypatch.setattr(server, "_line", [])
    monkeypatch.setattr(server, "HEAVY_AT_ONCE", 0)
    bots, real = [accounts.create("") for _ in range(4)], accounts.create("")
    for u in bots:
        accounts.set_prefs(u, at="sixes")
    for u in (*bots, real):
        server._enter({"kind": "setup", "wait": True, "uid": u}, u)
    assert [x["uid"] for x in server._line] == [bots[0], real, *bots[1:]]
    # and together, whatever they do, they may spend only part of what everybody has
    monkeypatch.setattr(llm, "HOSTED", True)
    monkeypatch.setattr(llm, "API_KEY", "x")
    monkeypatch.setattr(llm, "KEYS", [])
    monkeypatch.setattr(llm, "_key", lambda: 0)
    con, today = store.db(), "date('now', 'localtime')"
    con.execute("delete from usage where source like 'key%'")
    for u, src in ((bots[0], "key"), (bots[1], "key:light"), (bots[2], "key:first")):
        con.execute(f"insert into usage(day, uid, source, calls, usd) values ({today}, ?, ?, 1, ?)", (u, src, llm.POOL_USD * llm.ADDRESS_DAY / 3))
    con.commit()
    assert llm.unavailable(bots[3]) and not llm.first_room(bots[3])
    with llm.waited():
        assert not llm.unavailable(bots[3])          # somebody waiting still gets an answer, from the lightest model
    with store.as_user(bots[3]), llm.first_run():
        assert not llm.unavailable(bots[3])          # and a first run under way is seen through
    assert not llm.unavailable(real) and llm.first_room(real)
    # deleting them gives nothing back, and leaves no name behind
    spent = llm.pool_spent(1)
    for u in bots[:3]:
        accounts.delete(u)
    assert llm.pool_spent(1) == pytest.approx(spent) and llm.unavailable(bots[3])
    assert {r[0] for r in con.execute("select uid from usage where source like 'key%'")} == {"gone:sixes"}
    con.execute("update usage set day='2020-01-01' where uid='gone:sixes'")
    con.execute("update users set created=1 where id=?", (bots[3],))
    con.commit()
    accounts.sweep_places(30)
    assert {r[0] for r in con.execute("select uid from usage where source like 'key%'")} == {"gone"} and not accounts.prefs(bots[3]).get("at")
    con.execute("insert into usage(day, uid, source, calls, usd) values (date('now', 'localtime'), ?, 'key:first', 1, ?)", (real, llm.POOL_USD * llm.FIRST_DAY))
    con.commit()
    assert not llm.first_room(accounts.create("")) and llm.first_room(store.OWNER)
    con.execute("delete from usage where source like 'key%'")
    con.commit()


def test_many_lookups_at_once_wait_for_each_other_and_not_for_a_thread():
    import asyncio
    now, most = [0], [0]

    async def one():
        async with server._in_turn(("somebody", 4), ("6.6.6.6", 12)):
            now[0] += 1
            most[0] = max(most[0], now[0])
            await asyncio.sleep(.002)
            now[0] -= 1

    async def all_():
        await asyncio.gather(*(one() for _ in range(40)))
    asyncio.run(all_())
    assert most[0] == 4 and now[0] == 0 and not len(server._turns)


def test_one_picture_is_kept_once_and_old_ones_make_room(monkeypatch, tmp_path):
    import os
    from zhiyin import ytm
    monkeypatch.setattr(store, "CACHE", tmp_path)
    monkeypatch.setattr(ytm, "_fetch_cover", lambda u, follow=True: b"x" * 1000)
    a = "https://i.ytimg.com/vi/abc/hq720.jpg"
    assert len({ytm.cover_file(f"{a}?vf={i}") for i in range(5)}) == 1
    g = "https://lh3.googleusercontent.com/abc"
    assert len({ytm.cover_file(f"{g}=w{n}-h{n}-l90-rj-dc{n}") for n in range(121, 181)}) == 1   # a few sizes, whatever is asked for
    assert ytm.cover_file(f"{a}?sqp=q&rs=r") != ytm.cover_file(a) and ytm.cover_cached(f"{a}#z")
    for i in range(20):
        f = ytm.cover_file(f"https://i.ytimg.com/vi/{i}/hq720.jpg")
        os.utime(f, (i, i))
    monkeypatch.setattr(ytm, "IMG_BYTES", 10_000)
    assert ytm.sweep_covers() == 15 and ytm.cover_cached(a) and not ytm.cover_cached("https://i.ytimg.com/vi/3/hq720.jpg")


def test_a_song_that_is_gone_holds_up_nobody_elses(monkeypatch):
    from zhiyin import accounts, library, ytm

    def track(vid):
        if vid == "deaddeadde1":
            raise RuntimeError("No content returned by the server")
        return {"vid": vid, "title": f"song {vid}", "artists": [{"name": vid, "id": None}], "type": "ATV", "dur": 200}
    monkeypatch.setattr(ytm, "track", track)
    con = store.db()
    with store.as_user(accounts.create("")):
        for i, v in enumerate(["deaddeadde1", *(f"livelive{j:03d}" for j in range(24))]):
            con.execute("insert into feedback(vid, action, scope, title, artist, ts, uid) values (?, 'like', 'song', ?, 'a', ?, ?)", (v, f"t{v}", time.time() - i, store.uid()))
        con.commit()
        assert library.adopt() == 25 and library.adopt() == 0
        assert next(t for t in library.load() if t["vid"] == "deaddeadde1")["title"] == "tdeaddeadde1"


def _yt(monkeypatch, n, during=None, fail=None):
    from zhiyin import google, library
    items = [{"vid": f"g{i:07d}xx", "at": "2020-01-01T00:00:00Z", "title": f"g song {i}", "channel": "c"} for i in range(n)]
    monkeypatch.setattr(google, "likes", lambda uid, log=None: items)
    monkeypatch.setattr(google, "videos", lambda uid, vids: {v: {"cat": google.MUSIC_CATEGORY, "dur": 200, "title": v, "channel": "c"} for v in vids})
    seen = []

    def one(it, v):
        seen.append(it["vid"])
        if during and len(seen) == n - 1:
            during()
        if fail and len(seen) > fail:
            raise RuntimeError("cut off")
        return {**_likes(1, "g")[0], "vid": it["vid"], "ll": it["vid"], "title": it["title"], "artists": [{"name": it["vid"], "id": None}]}
    monkeypatch.setattr(library, "_from_like", one)


def test_what_they_do_while_their_likes_are_read_counts(monkeypatch):
    from zhiyin import accounts, library
    uid = accounts.create("")
    with store.as_user(uid):
        store.write_json(store.LIBRARY, {"tracks": _likes(3, "h", 900)})

        def during():   # one heart taken back, one song that had just come in taken out, one new heart
            library.unheart("h0000901xx")
            assert server.unlike(server.Unlike(vid="g0000002xx"))["ok"]
            with library.LOCK:
                library.save([*library.load(), {**_likes(1, "h", 950)[0]}])
        _yt(monkeypatch, 40, during)
        library.sync_from_google(log=lambda *a, **k: None)
        got = {t["vid"] for t in library.load()}
        assert "h0000901xx" not in got and "g0000002xx" not in got and {"h0000900xx", "h0000902xx", "h0000950xx", "g0000003xx"} <= got and len(got) == 42
        # and reading everything again from the start doesn't bring it back either, until they want it
        lib = store.read_json(store.LIBRARY)
        store.write_json(store.LIBRARY, {**lib, "google_all": True})
        _yt(monkeypatch, 40)
        library.sync_from_google(log=lambda *a, **k: None)
        assert "g0000002xx" not in {t["vid"] for t in library.load()}
        assert server.unlike(server.Unlike(vid="g0000002xx", back=True))["ok"]
        library.sync_from_google(log=lambda *a, **k: None)
        back = next(t for t in library.load() if t["vid"] == "g0000002xx")
        assert "at" not in back and "half" not in back


def test_a_second_place_cut_off_halfway_leaves_nothing_half_done(monkeypatch):
    from zhiyin import accounts, google, library, signals
    uid = accounts.create("")
    accounts.set_prefs(uid, netease={"link": "https://music.163.com/playlist?id=9"})
    monkeypatch.setattr(server, "_youtube", lambda u=None: True)
    monkeypatch.setattr(google, "writes_back", lambda u=None: True)
    monkeypatch.setattr(signals, "read_lists", lambda **k: {})
    monkeypatch.setattr(library, "sync_from_app", lambda *a, **k: {"key": "163:9", "videos": 5, "unmatched": 0, "added": 0, "removed": 0, "first": False})
    with store.as_user(uid):
        store.write_json(store.LIBRARY, {"tracks": _likes(5, "n")})
        _yt(monkeypatch, 60, fail=25)
        server._read_likes(lambda *a, **k: None)
        assert [t["source"] for t in library.load()] == ["163"] * 5 and not library.progress()


def test_another_list_leaves_the_stations_playing_until_there_are_new_ones(monkeypatch):
    from zhiyin import accounts
    uid, ran = accounts.create(""), []
    accounts.set_prefs(uid, netease={"link": "https://music.163.com/playlist?id=1"})
    accounts.set_status(uid, "ready")
    monkeypatch.setattr(server, "_start", lambda kind, fn: ran.append(kind))
    with store.as_user(uid):
        store.write_json(store.PROFILE, {"lanes": [{"key": "a"}]})
        store.write_json(store.EDITION, {"lanes": []})
        server._use_app(uid, "https://music.163.com/playlist?id=2")
        assert ran == ["setup"] and store.PROFILE.exists() and store.EDITION.exists() and server._me()["remake"]


def test_a_job_still_running_for_a_deleted_account_leaves_nothing(monkeypatch):
    import threading
    from zhiyin import accounts
    uid, go = accounts.create(""), threading.Event()

    def slow(log):
        go.wait(5)
        store.write_json(store.LIBRARY, {"tracks": _likes(3, "g")})
    with store.as_user(uid):
        j = server._start("sync", slow)
    accounts.delete(uid)
    go.set()
    for _ in range(200):
        if not j["running"]:
            break
        time.sleep(0.01)
    assert not j["running"] and not (store.USERS / uid).exists()


def test_people_looking_at_pages_take_turns(monkeypatch):
    import threading
    from zhiyin import ytm
    monkeypatch.setattr(ytm, "RATE", 50)
    monkeypatch.setattr(ytm, "_bucket", [0.0, time.monotonic()])
    order = []

    def ask(who, n):
        ytm.whose.set(who)

        def one():
            ytm._pace()
            order.append(who)
        with store.Pool(n) as ex:
            list(ex.map(lambda _: one(), range(n)))
    crowd = threading.Thread(target=ask, args=("crowd", 60))
    crowd.start()
    while len(order) < 3:
        time.sleep(.001)
    one = threading.Thread(target=ask, args=("one", 3))
    one.start()
    while "one" not in order and not any(w == "one" for w, _ in list(ytm._waiting)):   # counted from when they wait,
        time.sleep(.001)                                                               # not from when a thread was asked for
    began = min(len(order), order.index("one") if "one" in order else len(order))
    one.join()
    crowd.join()
    assert order[began:].index("one") <= 3 and [i for i, w in enumerate(order) if w == "one"][-1] - began <= 12
    assert not [w for w, _ in ytm._waiting if w in ("crowd", "one")]   # another test's background work may still be there


def test_a_whole_home_network_is_one_address():
    from starlette.requests import Request
    ip = lambda h: server._ip(Request({"type": "http", "headers": [], "client": (h, 1)}))   # noqa: E731
    assert ip("2001:db8:1:2:aaaa::1") == ip("2001:db8:1:2:bbbb::9") != ip("2001:db8:1:3::1") and ip("1.2.3.4") == "1.2.3.4" == ip("::ffff:1.2.3.4")


def test_whoever_was_waiting_when_the_server_restarted_is_not_forgotten(monkeypatch):
    from zhiyin import accounts
    monkeypatch.setattr(server.llm, "unavailable", lambda u=None: None)
    started = []
    monkeypatch.setattr(server, "_start", lambda kind, fn: started.append((store.uid(), kind)))
    listed, picked, done, empty = (accounts.create("") for _ in range(4))
    accounts.set_prefs(listed, netease={"link": "https://music.163.com/playlist?id=1"})
    accounts.set_prefs(done, netease={"link": "https://music.163.com/playlist?id=1"}, synced=time.time())
    with store.as_user(picked):
        store.write_json(store.LIBRARY, {"tracks": _likes(25, "h")})
        accounts.set_status(picked, "thin")
    for u in (listed, picked, done, empty):
        with store.as_user(u):
            server._resume(accounts.get(u))
    assert started == [(listed, "setup"), (picked, "setup")]


def test_a_night_of_editions_leaves_room_for_whoever_is_here(monkeypatch):
    import threading
    from zhiyin import accounts
    for k in ("_rest", "_slow"):
        monkeypatch.setattr(server, k, [])
    monkeypatch.setattr(server, "SLOW_AT_ONCE", 3)
    go, ran = threading.Event(), threading.Event()
    for _ in range(8):
        with store.as_user(accounts.create("")):
            server._start("refresh", lambda log: go.wait(5) and None)
    with store.as_user(accounts.create("")):
        server._start("sync", lambda log: ran.set())
        assert ran.wait(2) and sum(not j.get("wait") for j in server._slow) == 3
    go.set()
    for _ in range(200):
        if not server._slow:
            break
        time.sleep(0.01)
    assert not server._slow and not server._rest


def test_a_list_changed_while_its_stations_are_made_gets_its_own(monkeypatch):
    from zhiyin import accounts, llm
    uid, built = accounts.create(""), []
    link = "https://music.163.com/playlist?id={}".format

    def read(log, glimpsed=None, got=None):
        store.write_json(store.LIBRARY, {"tracks": _likes(25, "n")})
        return {"songs": 25}

    def build(log=None):
        built.append(server._app_likes())
        store.write_json(store.PROFILE, {"lanes": [], "of": server._app_likes()})
        if len(built) == 1:   # they paste another one now
            accounts.set_prefs(uid, netease={"link": link(3)})
    monkeypatch.setattr(server, "_read_likes", read)
    monkeypatch.setattr(server.profile, "build", build)
    monkeypatch.setattr(server.edition, "build", lambda log=None: None)
    monkeypatch.setattr(llm, "first_room", lambda u: True)
    monkeypatch.setattr(server, "_youtube", lambda u=None: False)
    accounts.set_prefs(uid, netease={"link": link(2)})
    with store.as_user(uid):
        server._first_setup(lambda *a, **k: None)
        assert built == [link(2), link(3)] and store.read_json(store.PROFILE)["of"] == link(3)
        assert accounts.get(uid)["status"] == "ready" and not accounts.prefs(uid).get("remake")
        # dropped on a day without room for new stations: the ones there go on, and nothing is announced any more
        accounts.set_prefs(uid, remake=True)
        accounts.set_status(uid, "error")
        server.app_drop()
        assert accounts.get(uid)["status"] == "ready" and not server._me()["remake"]


def test_a_song_liked_again_is_not_held_back_by_an_old_note(monkeypatch):
    from zhiyin import accounts, library
    uid = accounts.create("")
    with store.as_user(uid):
        rec = {**_likes(1, "g", 5)[0]}
        store.kv_set(f"unliked:{uid}:{rec['vid']}", rec)     # as it was written before notes had a time
        con = store.db()
        con.execute("insert into feedback(vid, action, scope, title, artist, ts, uid) values (?, 'like', 'song', 't', 'a', ?, ?)", (rec["vid"], time.time(), uid))
        con.commit()
        _yt(monkeypatch, 10)
        library.sync_from_google(log=lambda *a, **k: None)
        assert rec["vid"] in {t["vid"] for t in library.load()} and len(library.load()) == 10


def test_a_page_asks_for_the_language_once_and_a_new_choice_counts_at_once(monkeypatch):
    from zhiyin import accounts, i18n, ytm
    monkeypatch.setattr(ytm, "LANGUAGE", "zh_TW")
    uid, other, asked, real = accounts.create(""), accounts.create(""), [], i18n.of
    accounts.set_prefs(uid, lang="zh-Hans")
    accounts.set_prefs(other, lang="en")
    monkeypatch.setattr(i18n, "of", lambda u=None: asked.append(1) or real(u))
    with store.as_user(uid):
        assert {ytm._in(str(i)) for i in range(50)} == {str(i) for i in range(50)} and len(asked) == 1
        with i18n.writing("en"):
            assert ytm._in("a") == "a|en"
        with store.as_user(other):
            assert ytm._in("a") == "a|en"
        accounts.set_prefs(uid, lang="en")
        assert ytm._in("a") == "a|en"


def test_the_same_library_is_measured_once(monkeypatch):
    import numpy as np
    from zhiyin import audio
    made, real = [], audio._basis
    monkeypatch.setattr(audio, "_bases", {})
    monkeypatch.setattr(audio, "_basis", lambda m, d: made.append(1) or real(m, d))
    m = np.random.default_rng(1).normal(size=(60, 64)).astype(np.float32)
    b, scale = audio.basis(m)
    again, same = audio.basis(m.copy())
    assert len(made) == 1 and (b == again).all() and scale == same
    m[3] += 1                               # a like more or less
    audio.basis(m)
    assert len(made) == 2
    for i in range(40):
        audio.basis(m + i)
    assert len(audio._bases) <= 16

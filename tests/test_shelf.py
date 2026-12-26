import base64
import hashlib
import time

import pytest
from fastapi.testclient import TestClient

from zhiyin import accounts, audio, daily, i18n, library, server, shelf, store, where, ytm


def song(v, title, artist, **k):
    return {"vid": v.ljust(11, "_"), "title": title, "artists": [{"name": artist, "id": "UC1"}], "album": None, "dur": 200, "type": "ATV",
            "long": False, "source": "google", "rank": k.pop("rank", 0), "liked_est": k.pop("at", "2024-05-01"), "ll": v.ljust(11, "_"), **k}


@pytest.fixture
def here(monkeypatch):
    con = shelf._db()
    for t in ("plays", "feedback", "tidy", "apple", "users", "kv", "outbox", "sessions"):
        con.execute(f"delete from {t}")
    con.execute("insert into users(id, name, created, status) values ('owner', '', ?, 'ready')", (time.time(),))
    con.commit()
    with store.as_user(store.OWNER):
        store.write_json(store.PROFILE, {"lanes": [{"key": "k", "name": "深夜低语", "when": "夜里", "discovery": 1, "langs": []}], "assign": {"a__________": ["k"]}, "lang": "zh-Hans"})
        store.write_json(store.DAILY, {"pid": None, "days": []})
        library.save([song("a", "後來", "劉若英", rank=0), song("b", "【MV】周杰倫 晴天 高清", "某頻道", rank=1, type="UGC")])
        store.write_json(store.EDITION, {"id": "e", "created": time.time(), "lanes": []})
        monkeypatch.setattr(daily, "pools", lambda now: ([], [], []))
        monkeypatch.setattr(daily, "choose", lambda now=None: [{**song("n", "New One", "Someone"), "kind": "new", "lane": "k", "fit": .9}])
        monkeypatch.setattr(ytm, "cached", lambda kind, key: {**song("n", "New One", "Someone"), "views": "1M"} if kind == "track" and key.startswith("n") else None)
        yield


def test_home_is_the_whole_shelf_in_the_readers_script(here):
    con = shelf._db()
    con.execute("insert into tidy values (?, '晴天', '周杰倫', '【MV】周杰倫 晴天 高清')", ("b".ljust(11, "_"),))
    con.execute("insert into apple values (?, '536013', 'https://a.mzstatic.com/{s}x{s}bb.jpg', '葉惠美', 269000, ?)", ("b".ljust(11, "_"), time.time()))
    con.execute("insert into plays(vid, ts, ev, pos, uid, test) values (?, ?, 'start', 0, 'owner', 0)", ("a".ljust(11, "_"), time.time()))
    con.commit()
    h = shelf.home("zh-Hans")
    by = {s["v"][0]: s for s in h["songs"]}
    assert by["a"]["t"] == "后来" and by["a"]["l"] == ["k"] and by["a"]["n"] == 1 and by["a"]["k"] == "mine"
    assert "后来" in by["a"]["s"].split("|") and by["a"]["s"].count("后来") == 1
    assert (by["b"]["t"], by["b"]["a"][0][0], by["b"]["am"]) == ("晴天", "周杰伦", "536013") and "mzstatic" in by["b"]["c"]
    assert h["today"] == [["n".ljust(11, "_"), "new"]] and by["n"]["k"] == "new" and by["n"]["f"] == .9
    assert shelf.home("zh-Hans")["today"] == h["today"] and len(daily.load()["days"]) == 1   # the same list all day


def test_a_like_taken_back_can_be_put_back(here, monkeypatch):
    sent = []
    monkeypatch.setattr(server, "_queue_rate", lambda v, r: sent.append((v[0], r)) or "queued")
    c = TestClient(server.app, headers={"x-zhiyin-uid": "owner"})
    v = "a".ljust(11, "_")
    assert c.post("/api/unlike", json={"vid": v}).json()["ok"]
    assert [t["vid"][0] for t in library.load()] == ["b"]
    assert c.post("/api/unlike", json={"vid": v}).status_code == 404
    assert c.post("/api/unlike", json={"vid": v, "back": True}).json()["ok"]
    assert [t["vid"][0] for t in library.load()] == ["a", "b"] and sent == [("a", "none"), ("a", "like")]


def test_the_phone_signs_in_with_a_code_that_works_once(here, monkeypatch):
    monkeypatch.setattr(server, "AUTH", True)
    verifier = "v" * 50
    ch = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    c = TestClient(server.app, follow_redirects=False)
    r = c.get("/auth/app", params={"c": ch})
    assert r.headers["location"] == "/login" and "zy_app" in r.headers["set-cookie"]
    tok = accounts.new_session("owner")
    me = {"cookie": f"{accounts.COOKIE}={tok}"}
    r = c.get("/auth/app", params={"c": ch}, headers=me)
    assert r.status_code == 200 and '"mode": "app"' in r.text and "code=" not in r.text   # it asks first
    assert c.post("/auth/app", params={"c": ch}, headers={**me, "sec-fetch-site": "cross-site"}).status_code == 403
    r = c.post("/auth/app", params={"c": ch}, headers=me)
    code = r.headers["location"].split("code=")[1]
    assert r.headers["location"].startswith("zhiyin://in?code=")
    assert c.post("/auth/app/token", json={"code": code, "v": "w" * 50}).status_code == 400
    assert c.post("/auth/app/token", json={"code": code, "v": verifier}).status_code == 400   # a wrong try uses it up
    just = {"cookie": f"{accounts.COOKIE}={tok}; zy_app_ok={ch}"}   # signed in for the app a moment ago
    code = c.get("/auth/app", params={"c": ch}, headers=just).headers["location"].split("code=")[1]
    got = c.post("/auth/app/token", json={"code": code, "v": verifier}).json()
    assert got["uid"] == "owner" and accounts.session_uid(got["token"]) == "owner"
    r = c.post("/auth/app", params={"c": ch, "other": 1}, headers=me)
    assert r.headers["location"] == "/login" and accounts.session_uid(tok) is None
    assert c.post("/auth/app", params={"c": ch}, headers=me).headers["location"] == "/login"


def test_apple_songs_are_found_once_and_misses_are_kept(here, monkeypatch):
    asked = []
    monkeypatch.setattr(audio, "_get", lambda url, params, pace, tries=4: asked.append(params["term"]) or {"results": [
        {"trackId": 1, "trackName": "后来", "artistName": "刘若英", "trackTimeMillis": 200000, "artworkUrl100": "https://x/100x100bb.jpg", "collectionName": "x"}]})
    songs = [song("a", "後來", "劉若英"), song("z", "Nothing Like It", "Nobody")]
    assert shelf.match_apple(songs) == 2
    got = shelf._all(shelf._db(), "apple", [s["vid"] for s in songs])
    assert got["a".ljust(11, "_")]["id"] == "1" and got["z".ljust(11, "_")]["id"] is None
    n = len(asked)
    assert shelf.match_apple(songs) == 0 and len(asked) == n
    assert i18n.of()


def test_a_song_put_to_rest_stays_out_after_a_reload(here):
    c = TestClient(server.app)
    assert c.post("/api/mine/hush", json={"vid": "a".ljust(11, "_"), "days": 90}).status_code == 200
    assert "a".ljust(11, "_") in shelf.home("zh-Hans")["no"]
    c.post("/api/mine/hush", json={"vid": "a".ljust(11, "_"), "days": 0})
    assert "a".ljust(11, "_") not in shelf.home("zh-Hans")["no"]


def test_what_apple_played_says_nothing_about_youtube(here, monkeypatch):
    seen = []
    monkeypatch.setattr(where, "facts", lambda vids, fetch=True: seen.extend(vids) or {})
    c = TestClient(server.app)
    for v, via in (("a", "apple"), ("b", "youtube")):
        assert c.post("/api/play", json={"vid": v.ljust(11, "_"), "ev": "done", "via": via}).json()["ok"]
    where.places()
    assert seen == ["b".ljust(11, "_")]


def test_a_tune_to_sing_over_is_not_the_song(monkeypatch):
    def store_has(*rows):
        monkeypatch.setattr(audio, "_get", lambda *a, **k: {"results": [{"trackId": i, "trackName": n, "artistName": a_, "trackTimeMillis": 200000, "collectionName": c}
                                                                       for i, (n, a_, c) in enumerate(rows, 1)]})
    cherry = song("c", "벚꽃 엔딩", "Busker Busker")
    store_has(("벚꽃 엔딩", "Busker Busker", "원곡가수의 키별 엘프반주곡 제06집"), ("벚꽃 엔딩", "Busker Busker", "Busker Busker 1집"))
    assert shelf.find_apple(cherry)["id"] == "2"
    store_has(("벚꽃 엔딩", "Busker Busker", "원곡가수의 키별 엘프반주곡 제06집"))
    assert shelf.find_apple(cherry) is None
    store_has(("Hero", "Mariah Carey", "Music Box"))
    assert shelf.find_apple(song("h", "Hero", "Mariah Carey"))["id"] == "1"


def test_the_front_page_is_the_player_for_everybody(here, monkeypatch):
    c = TestClient(server.app)
    r = c.get("/")
    assert r.status_code == 200 and 'data-uid="owner"' in r.text and "/static/player.js?v=" in r.text and "/static/account.js?v=" in r.text
    assert c.get("/player", follow_redirects=False).headers["location"] == "/"
    assert "/static/app.js?v=" in c.get("/ear").text and "/static/app.js?v=" in c.get("/card").text
    assert c.get("/api/catalog/fold", params={"q": "後來 Ａ"}).json() == {"q": "后来a"}
    monkeypatch.setattr(server, "AUTH", True)
    monkeypatch.setattr(server, "SAMPLE_ON", [server._install_sample()])
    v = TestClient(server.app)                      # signed out: the sample listener's day, and nobody's account
    assert 'data-uid=""' in v.get("/").text
    h = v.get("/api/home", headers={"accept-language": "zh-CN"}).json()
    assert h["me"]["sample"] and "ways" in h["me"] and v.get("/api/hidden").status_code == 401 and v.get("/api/asks").status_code == 401


def test_what_they_turned_away_can_be_taken_back(here, monkeypatch):
    c, v = TestClient(server.app), "x".ljust(11, "_")
    say = {"vid": v, "title": "Loud", "artist": "Band", "artist_id": "UCband"}
    assert c.post("/api/feedback", json={**say, "action": "dislike"}).status_code == 200
    c.post("/api/feedback", json={"vid": "y".ljust(11, "_"), "title": "Any", "artist": "Crew", "artist_id": "UCcrew", "action": "dislike", "scope": "artist"})
    r = c.get("/api/hidden").json()
    assert [s["v"] for s in r["songs"]] == [v] and [(a["name"], a["id"]) for a in r["artists"]] == [("Crew", "UCcrew")]
    c.post("/api/feedback", json={**say, "action": "undo"})
    assert c.get("/api/hidden").json()["songs"] == []


def test_a_list_made_from_one_heart_is_made_again_from_more(here, monkeypatch):
    con, made = store.db(), []
    monkeypatch.setattr(daily, "choose", lambda now=None: made.append(1) or [{**song("n", "New One", "Someone"), "kind": "new"}])

    def hearts(n):
        con.execute("delete from feedback")
        con.executemany("insert into feedback(uid, vid, action, ts) values ('owner', ?, 'like', 1)", [(f"h{k:010d}",) for k in range(n)])
        con.commit()
        shelf.today()
        return len(made)
    assert [hearts(n) for n in (1, 2, 4, 5, 7)] == [1, 1, 2, 2, 3]
    store.write_json(store.EDITION, {"id": "e", "created": time.time(), "lanes": [{"key": "k", "picks": []}]})
    assert (shelf.today(), len(made))[1] == 4 and (shelf.today(), len(made))[1] == 4     # once more with the stations, then it stays


def test_lists_asked_for_in_words_come_back_as_songs(here):
    store.write_json(store.ASKS, [{"q": "雨天开车", "lang": "zh-Hans", "intent": "雨夜开车回家", "created": 7, "lane": "k",
                                   "picks": [{**song("n", "New One", "Someone"), "fit": .8, "reason": "慢"}]}])
    j = TestClient(server.app).get("/api/asks").json()
    assert j["running"] is False and j["asks"][0]["name"] == "雨夜开车回家" and j["asks"][0]["songs"][0]["why"] == "慢"


def test_no_click_is_taken_for_a_press_on_the_whole_page():
    """<html> carries data-uid and data-lang, so a bare [data-lang] is the nearest match for every click there is."""
    for f in ("player.js", "account.js"):
        js = (server.WEB / f).read_text()
        assert "closest('[data-lang" not in js and "c('[data-lang" not in js and "c('[data-uid" not in js


def test_names_are_read_in_english_for_somebody_reading_in_english(monkeypatch):
    from zhiyin import i18n, ytm
    asked = []

    class Fake:
        def __init__(self, language, location):
            self.language = language

        def get_watch_playlist(self, **k):
            asked.append(self.language)
            return {"tracks": [{"videoId": "names_en_zh", "title": "Hello", "artists": [{"name": "Adele" if self.language == "en" else "愛黛兒", "id": "UC1"}], "length": "4:55"}]}
    monkeypatch.setattr(ytm, "YTMusic", Fake)
    monkeypatch.setattr(ytm, "LANGUAGE", "zh_TW")
    monkeypatch.setattr(ytm, "_local", type("L", (), {})())
    for lang, name in (("zh-Hans", "愛黛兒"), ("en", "Adele"), ("zh-Hant", "愛黛兒")):
        monkeypatch.setattr(i18n, "of", lambda uid=None, lang=lang: lang)
        accounts.changes += 1      # as choosing it in Settings does
        assert ytm.track("names_en_zh")["artists"][0]["name"] == name
        assert ytm.cached("track", "names_en_zh")["artists"][0]["name"] == name
    assert asked == ["zh_TW", "en"]      # each kept apart, neither asked twice


def test_a_click_goes_ahead_of_work_nobody_is_looking_at(monkeypatch):
    import threading

    from zhiyin import ytm
    clock = [100.0]
    monkeypatch.setattr(ytm.time, "monotonic", lambda: clock[0])
    monkeypatch.setattr(ytm._turns, "wait", lambda s: clock.__setitem__(0, clock[0] + s))
    monkeypatch.setattr(ytm, "_bucket", [0.0, 100.0])

    def spend(n, behind):
        def run():
            ytm.behind.set(behind)
            t0 = clock[0]
            for _ in range(n):
                ytm._pace()
            took.append(clock[0] - t0)
        took = []
        t = threading.Thread(target=run)
        t.start()
        t.join()
        return took[0]
    clock[0] += 60
    assert abs(spend(40, True) - 39 / ytm.RATE) < 0.3        # stations being made keep to the pace
    assert spend(7, False) < 0.3                             # and somebody's click still finds the burst waiting
    assert spend(40, False) > 8                              # over any while the pace is the same for everybody


def test_a_song_read_for_one_language_is_still_there_in_another(monkeypatch, tmp_path):
    """Switching the language must not empty today's list: the copy at hand stands in until one in theirs is read."""
    monkeypatch.setattr(store, "CACHE", tmp_path)
    monkeypatch.setattr(ytm, "LANGUAGE", "zh_TW")
    said = "zh-Hans"
    monkeypatch.setattr(ytm.i18n, "of", lambda *a: said)
    ytm._cached("track", ytm._in("song0000001"), 90 * ytm.DAY, lambda: {"title": "Hello", "artists": [{"name": "愛黛兒", "id": "UC1"}]})
    said, accounts.changes = "en", accounts.changes + 1
    assert ytm.cached("track", "song0000001")["artists"][0]["name"] == "愛黛兒"
    ytm._cached("track", ytm._in("song0000001"), 90 * ytm.DAY, lambda: {"title": "Hello", "artists": [{"name": "Adele", "id": "UC1"}]})
    assert ytm.cached("track", "song0000001")["artists"][0]["name"] == "Adele"
    said, accounts.changes = "zh-Hant", accounts.changes + 1
    assert ytm.cached("track", "song0000001")["artists"][0]["name"] == "愛黛兒"
    ytm._cached("track", ytm._in("song0000002") + "|en", 90 * ytm.DAY, lambda: {"title": "Skyfall", "artists": [{"name": "Adele", "id": "UC1"}]})
    assert ytm.cached("track", "song0000002")["title"] == "Skyfall" and ytm.cached("track", "song0000003") is None

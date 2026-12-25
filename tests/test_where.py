import time

import pytest
from fastapi.testclient import TestClient

from zhiyin import accounts, google, server, store, where


@pytest.fixture
def listener(monkeypatch):
    con = store.db()
    where._db()
    for t in ("users", "plays", "playable", "troubles"):
        con.execute(f"delete from {t}")
    con.execute("insert into users(id, name, created, status) values ('owner', '', ?, 'ready')", (time.time(),))
    con.commit()
    uid = accounts.create("Someone")
    accounts.set_status(uid, "ready")
    store.write_json(store.CACHE / "nothing.json", {})
    monkeypatch.setattr(google, "configured", lambda: True)
    monkeypatch.setattr(google, "connected", lambda uid=None: True)
    return uid


def know(**songs):
    con = where._db()
    for vid, (allowed, blocked, gone) in songs.items():
        con.execute("insert or replace into playable values (?,?,?,?,?)", (vid.ljust(11, "_"), allowed, blocked, gone, time.time()))
    con.commit()


def played(uid, ev, *vids):
    con = store.db()
    con.executemany("insert into plays(vid, ts, ev, pos, uid, test) values (?,?,?,0,?,0)", [(v.ljust(11, "_"), time.time(), ev, uid) for v in vids])
    con.commit()


def v(name):
    return {"vid": name.ljust(11, "_")}


def test_what_failed_and_what_played_say_where_a_listener_is(listener):
    know(a=("HK TW US", "", 0), b=("US JP", "", 0), c=(None, "CN", 0), d=(None, "US", 0), gone=(None, "", 1))
    assert where.places(listener) == ()   # nothing has failed
    played(listener, "error", "gone")
    assert where.places(listener) == ()   # a removed song says nothing about a place
    played(listener, "error", "a", "b", "c")
    played(listener, "done", "d")
    assert where.places(listener) == ("CN",)
    assert where.places("owner") == ()   # each listener on their own


def test_only_songs_that_will_play_are_kept(listener):
    know(a=("HK TW US JP SG MY", "", 0), c=(None, "CN", 0), d=(None, "US", 0), gone=(None, "", 1), nowhere=("DE", "", 0))
    songs = [v(x) for x in ("a", "c", "d", "gone", "nowhere", "new")]
    assert where.sift(songs, fetch=False, at=("CN",)) == [v("d"), v("new")]   # what isn't known is let through
    with store.as_user(listener):
        assert where.sift(songs, fetch=False) == [v("a"), v("c"), v("d"), v("new")]   # place unknown: most places will do


def test_likes_licensed_near_home_stay(listener):
    """Someone whose songs all play, some of them only in Hong Kong and Taiwan."""
    know(**{f"h{i}": ("HK TW MO", "", 0) for i in range(4)}, us=("US", "", 0), gone=(None, "", 1))
    songs = [v(x) for x in ("h0", "us", "gone")]
    with store.as_user(listener):
        assert where.sift(songs, fetch=False, own=True) == [v("h0"), v("us")]   # nothing known: their likes are trusted
        played(listener, "done", "h1", "h2", "h3")
        assert set(where.places()) == {"HK", "TW", "MO"}
        assert where.sift(songs, fetch=False) == [v("h0")]


def test_countries_are_read_once_and_a_failure_costs_nothing(listener, monkeypatch):
    asked = []

    class R:
        def json(self):
            return {"items": [{"id": "x" * 11, "status": {"embeddable": True}, "contentDetails": {"regionRestriction": {"allowed": ["US"]}}},
                              {"id": "y" * 11, "status": {"embeddable": False}, "contentDetails": {}}]}
    monkeypatch.setattr(google, "_call", lambda *a, **k: asked.append(k["params"]["id"]) or R())
    ids = ["x" * 11, "y" * 11, "z" * 11]
    f = where.facts(ids)
    assert f[ids[0]]["allowed"] == {"US"} and f[ids[1]]["gone"] and f[ids[2]]["gone"]
    assert where.facts(ids) == f and len(asked) == 1

    def down(*a, **k):
        raise google.QuotaExceeded()
    monkeypatch.setattr(google, "_call", down)
    assert where.sift([{"vid": "w" * 11}]) == [{"vid": "w" * 11}]


def test_a_song_that_fails_takes_the_ones_like_it_along(listener, monkeypatch):
    know(a=(None, "CN", 0), b=(None, "CN HK", 0), c=(None, "CN", 0), d=(None, "", 0), e=(None, "CN", 0))
    started = []
    monkeypatch.setattr(server, "_start", lambda kind, fn: started.append(kind))
    monkeypatch.setattr(server.llm, "unavailable", lambda: None)
    pick = lambda x: {**v(x), "title": x, "artists": [{"name": x}]}   # noqa: E731
    with store.as_user(listener):
        store.write_json(store.EDITION, {"id": "1", "created": time.time(), "lanes": [
            {"key": "k", "name": "k", "picks": [pick("a"), pick("c"), pick("d")], "reserve": [pick("e")]}]})
        c = TestClient(server.app, headers={"x-zhiyin-uid": listener})
        monkeypatch.setattr(server.accounts, "session_user", lambda *a, **k: listener, raising=False)
        played(listener, "error", "b")
        assert where.places() == ("CN",)
        assert sorted(server._wont_play()) == [v("a")["vid"], v("c")["vid"], v("e")["vid"]]
        assert started == ["refresh"]
        server._wont_play()
        assert started == ["refresh"]   # not again within the week
        assert [p["title"] for p in server._here(store.read_json(store.EDITION))["lanes"][0]["picks"]] == ["d"]
    assert c


def test_an_evening_youtube_refused_everything_is_not_held_against_the_songs(listener):
    know(a=(None, "CN", 0), b=(None, "", 0), c=(None, "", 0), d=(None, "US", 0), gone=(None, "", 1), free=(None, "", 0))
    played(listener, "error", "a", "b", "c", "d", "gone")
    assert where.places(listener) == ()
    assert where.refused(listener) == {v("gone")["vid"]}
    con = store.db()
    con.execute("insert into plays(vid, ts, ev, pos, uid, test) values (?,?,'error',0,?,0)", (v("b")["vid"], time.time() - 3 * 86400, listener))
    con.commit()
    assert where.refused(listener) == {v("gone")["vid"], v("b")["vid"]}   # twice, days apart
    played(listener, "done", "b")
    assert where.refused(listener) == {v("gone")["vid"]}

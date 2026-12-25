import time
from collections import Counter

import httpx
import pytest

from zhiyin import accounts, daily, google, rotation, store, ytm

DAY = 86400


class Tube:
    """A YouTube that keeps one playlist, and can break after so many edits."""

    def __init__(self, monkeypatch):
        self.items, self.n, self.left, self.gone, self.made = [], 0, 10**6, False, 0
        monkeypatch.setattr(google, "new_playlist", self.new)
        monkeypatch.setattr(google, "add_to_playlist", self.add)
        monkeypatch.setattr(google, "remove_from_playlist", self.remove)
        monkeypatch.setattr(google, "playlist_items", self.list)
        monkeypatch.setattr(google, "can_write", lambda units=50: True)

    def fail(self, code):
        r = httpx.Response(code, request=httpx.Request("GET", "https://x"))
        raise httpx.HTTPStatusError("no", request=r.request, response=r)

    def new(self, uid, title, about):
        assert title.startswith("知音 · ")   # google.own_playlists leaves these out: they aren't the listener's picks
        self.made += 1
        return "PL1"

    def _edit(self):
        if self.left <= 0:
            self.fail(400 if self.left == -99 else 418)
        self.left -= 1

    def add(self, uid, pid, vid):
        self._edit()
        self.n += 1
        self.items.append({"id": f"i{self.n}", "vid": vid})

    def remove(self, uid, item):
        self._edit()
        self.items = [x for x in self.items if x["id"] != item]

    def list(self, uid, pid):
        if self.gone:
            self.fail(404)
        return list(self.items)

    def vids(self):
        return [x["vid"] for x in self.items]


def listener(uid, likes=60, picks=30):
    con = store.db()
    con.execute("insert or replace into users(id, name, created, status, prefs) values (?, 'x', ?, 'ready', '{\"daily\": true}')",
                (uid, time.time()))
    store.write_json(store.LIBRARY, {"tracks": [
        {"rank": i, "vid": f"{uid}like{i:05}", "type": "ATV", "title": f"like {i}", "artists": [{"name": f"band {i}", "id": None}],
         "album": None, "dur": 200, "long": False, "source": "google", "liked_est": "2026-01-15"} for i in range(likes)]})
    store.write_json(store.PROFILE, {"lanes": [{"key": "a"}, {"key": "b"}], "assign": {f"{uid}like{i:05}": ["ab"[i % 2]] for i in range(likes)}})
    for i in range(picks):
        con.execute("insert into shown(vid, edition, lane, ts, fit, uid) values (?, 'e', ?, 1, ?, ?)",
                    (f"{uid}pick{i:05}", "ab"[i % 2], .8 if i else .71, uid))
    con.commit()


@pytest.fixture
def world(monkeypatch):
    def track(kind, v):
        if kind == "track" and "pick" in v:
            return {"vid": v, "title": f"pick {v[-5:]}", "artists": [{"name": f"singer {v[-5:]}", "id": None}], "type": "ATV", "dur": 200}
    monkeypatch.setattr(ytm, "cached", track)
    monkeypatch.setattr(daily.time, "sleep", lambda s: None)
    return Tube(monkeypatch)


def tomorrow(monkeypatch, days=1):
    t = time.time() + days * DAY
    monkeypatch.setattr(daily.time, "time", lambda: t)
    real = time.strftime
    monkeypatch.setattr(daily.time, "strftime", lambda f, x=None: real(f, x or time.localtime(t)))


def test_new_songs_never_stand_side_by_side_and_a_like_opens():
    for n in ((8, 5, 17), (8, 0, 22), (0, 0, 30), (3, 1, 26)):
        s = daily.slots(*n)
        assert Counter(s) == Counter({k: v for k, v in zip(("new", "again", "mine"), n) if v}) and s[0] == "mine"
        assert all("mine" in pair for pair in zip(s, s[1:]))


def test_a_morning_is_thirty_songs_and_the_next_one_replaces_them(world, monkeypatch):
    with store.as_user("day1"):
        listener("day1")
        assert daily.write()["songs"] == 30
        first = world.vids()
        kinds = Counter("like" in v for v in first)
        assert len(set(first)) == 30 and kinds[False] == daily.N_NEW
        assert "day1pick00000" not in first    # the editor was not sure enough of it
        tomorrow(monkeypatch)
        daily.write()
        assert len(world.items) == 30 and not set(first) & set(world.vids()) and world.made == 1


def test_a_failure_halfway_goes_on_with_the_same_songs(world):
    with store.as_user("day2"):
        listener("day2")
        world.left = 12
        with pytest.raises(httpx.HTTPStatusError):
            daily.write()
        half = world.vids()
        assert len(half) == 12 and not daily.load()["days"][-1].get("done")
        world.left = 10**6
        daily.write()
        assert world.vids()[:12] == half and len(set(world.vids())) == 30 and world.made == 1


def test_taking_a_song_out_is_a_verdict_and_emptying_the_playlist_is_not(world, monkeypatch):
    con = store.db()
    with store.as_user("day3"):
        listener("day3")
        daily.write()
        out = [next(v for v in world.vids() if "pick" in v), next(v for v in world.vids() if "like" in v)]
        world.items = [x for x in world.items if x["vid"] not in out]
        tomorrow(monkeypatch)
        daily.write()
        said = [tuple(r) for r in con.execute("select vid, action from feedback where uid='day3'")]
        assert said == [(out[0], "dislike")]
        assert {x["vid"]: x for x in rotation.songs()}[out[1]]["due"] > time.time() + 50 * DAY
        assert daily.fared()[0]["out"] == 1
        world.items = []
        tomorrow(monkeypatch, 2)
        daily.write()
        assert con.execute("select count(*) from feedback where uid='day3'").fetchone()[0] == 1


def test_a_song_met_comes_back_after_a_few_days_and_stops_after_three_times(world):
    now = time.time()
    date = lambda d: time.strftime("%Y-%m-%d", time.localtime(now - d * DAY))   # noqa: E731
    song = lambda v: {"vid": v, "title": "pick " + v[-5:], "artist": "singer " + v[-5:], "kind": "new", "lane": "a", "fit": .8}   # noqa: E731
    a, b, c = (f"day4pick{i:05}" for i in (1, 2, 3))
    with store.as_user("day4"):
        listener("day4")
        store.write_json(store.DAILY, {"pid": "PL1", "days": [
            {"date": date(20), "songs": [song(c)]}, {"date": date(16), "songs": [song(c)]},
            {"date": date(5), "songs": [song(a), song(c)]}, {"date": date(1), "songs": [song(b)]}]})
        new, again, _ = daily.pools(now)
        assert [s["vid"] for s in again] == [a]
        assert not {a, b, c} & {s["vid"] for s in new}


def test_deleting_the_playlist_turns_it_off(world, monkeypatch):
    with store.as_user("day5"):
        listener("day5")
        daily.write()
        assert daily.on(accounts.get())
        world.gone = True
        tomorrow(monkeypatch)
        assert daily.write() == {"off": True}
        assert not daily.on(accounts.get()) and world.made == 1


def test_it_waits_for_the_morning_and_runs_once():
    five = time.mktime((2026, 12, 27, 5, 5, 0, 0, 0, -1))
    with store.as_user("day6"):
        assert not daily.due(five - 3600) and daily.due(five)
        store.write_json(store.DAILY, {"pid": "PL1", "days": [{"date": "2026-12-27", "songs": [], "done": five}]})
        assert not daily.due(five + 3600) and daily.due(five + DAY)


def test_views_are_read_in_either_language():
    assert [daily._views(x) for x in ("1.2M", "572", "33萬", "1,204", None, "")] == [1.2e6, 572, 330000, 1204, 0, 0]

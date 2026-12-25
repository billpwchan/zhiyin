import datetime as dt

from zhiyin import library


def day(n):
    return (dt.datetime(2026, 1, 1, tzinfo=dt.UTC) - dt.timedelta(days=n)).strftime("%Y-%m-%dT00:00:00Z")


def song(i, source="snapshot", est="2020-01-01"):
    return {"rank": i, "vid": f"s{i}", "source": source, "liked_est": est}


def test_a_song_missing_from_the_list_is_dated_by_its_neighbours():
    recs = [song(i) for i in range(60)]                       # one liked every ten days, newest first
    items = [{"vid": f"s{i}", "at": day(i * 10)} for i in range(60) if i % 3]
    assert library.date_likes(recs, items) == 60
    off = [abs((dt.date.fromisoformat(t["liked_est"]) - dt.date.fromisoformat(day(i * 10)[:10])).days) for i, t in enumerate(recs)]
    assert max(off[1:]) <= 1 and off[0] == 10                 # nothing newer to go by: the newest known day


def test_a_song_liked_again_does_not_bend_the_dates_around_it():
    recs = [song(i) for i in range(60)]
    items = [{"vid": f"s{i}", "at": day(0 if i == 30 else i * 10)} for i in range(60)]
    library.date_likes(recs, items)
    assert recs[30]["liked_est"] == day(300)[:10] and recs[31]["liked_est"] == day(310)[:10]


def test_dates_youtube_gave_stay_and_an_unrelated_list_changes_nothing():
    recs = [song(i, "google" if i < 5 else "snapshot") for i in range(60)]
    assert library.date_likes(recs, [{"vid": f"x{i}", "at": day(i)} for i in range(60)]) == 0
    library.date_likes(recs, [{"vid": f"s{i}", "at": day(i)} for i in range(60)])
    assert {t["liked_est"] for t in recs[:5]} == {"2020-01-01"} and recs[9]["liked_est"] == day(9)[:10]

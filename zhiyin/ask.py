"""A list made to one listener's words. Claude plans it and picks; when it can't, the words are searched as they are, so
asking always brings something to play."""
import time

from . import candidates, edition, i18n, library, llm, rank, settings, store, where, ytm
from .text import is_version


PLAN_SCHEMA = {
    "type": "object",
    "properties": {
        "intent": {"type": "string"},
        "lane": {"type": "string"},
        "seeds": {"type": "array", "items": {"type": "integer"}},
        "artists": {"type": "array", "items": {"type": "string"}},
        "queries": {"type": "array", "items": {"type": "string"}},
        "langs": {"type": "array", "items": {"type": "string"}},
        "energy": {"type": "array", "items": {"type": "integer"}},
        "avoid": {"type": "array", "items": {"type": "string"}},
    },
    "required": ["intent", "lane", "seeds", "artists", "queries", "langs", "energy", "avoid"],
}

PLAN_SYSTEM = """You turn one listener's music request into a retrieval plan for a recommender built on YouTube Music.
You see their listening lanes and, per lane, the songs they like most right now (rank|title|artists).
- intent: restate the request in @INTENT@, as a title.
- lane: the closest lane key, or "none".
- seeds: up to 6 ranks from THEIR songs that best match the request (these start YouTube radios).
- artists: up to 6 real artists (new to them preferred) whose catalogue fits; only names you are sure exist.
- queries: up to 6 YouTube Music song searches ("artist song" or a precise descriptive phrase) that would surface fitting songs.
- langs: sung languages allowed, from yue, cmn, ko, ja, en, th, instrumental. Empty means any.
- energy: [min,max] on 1-5.
- avoid: what would be wrong for this request."""


KEPT = 200   # lists kept per listener
PICKS = 20
KNOWN = 5


def _lane_digest(prof, tracks, per_lane=14):
    if not prof["lanes"]:   # no kinds of music worked out yet: what they like, as it is
        return "## none\n" + "\n".join(f"{t['rank']}|{t['title']}|{', '.join(a['name'] for a in t['artists'])}" for t in [t for t in tracks if not t["long"]][:80])
    assign = prof.get("assign", {})
    by_lane = {}
    for t in tracks:
        if t["long"]:
            continue
        for k in assign.get(t["vid"], [])[:1]:
            by_lane.setdefault(k, []).append(t)
    parts = []
    for l in prof["lanes"]:
        songs = by_lane.get(l["key"], [])[:per_lane]
        lines = "\n".join(f"{t['rank']}|{t['title']}|{', '.join(a['name'] for a in t['artists'])}" for t in songs)
        parts.append(f"## {l['key']} — {l['english']}: {l['sound']}\n{lines}")
    return "\n\n".join(parts)


def _as_said(question: str) -> dict:
    """The plan when Claude can't make one: search for the words themselves."""
    return {"intent": question, "lane": "none", "seeds": [], "artists": [], "queries": [question], "langs": [], "energy": [], "avoid": []}


def _from_lists(question: str, known, cands: dict) -> None:
    """Songs from the playlists people made under these words, those in several of them first."""
    with store.Pool(4) as ex:
        lists = list(ex.map(lambda p: ytm.playlist(p["id"]), ytm.playlists(question)[:5]))
    for pl in lists:
        for pos, t in enumerate(pl["tracks"][:60]):
            if known.reject(t) or not t["artists"] or not 90 <= (t["dur"] or 200) <= 600 or is_version(t["title"]):
                continue
            c = cands.setdefault(t["vid"], {**t, "support": 0.0, "via": [], "sources": [], "familiar": known.artist_familiarity(t["artists"]), "knows": None})
            c["support"] += 0.6 / (1 + pos / 30)
            c["sources"] = sorted(set(c["sources"]) | {"search"})


def run(question: str, log=print) -> dict:
    with llm.waited():
        return _run(question, log)


def _run(question: str, log) -> dict:
    t0 = time.time()
    prof = store.read_json(store.PROFILE) or {"lanes": []}
    tracks = library.load()
    by_rank = {t["rank"]: t for t in tracks}
    thin = len(tracks) < KNOWN   # there is little of theirs to weigh the picks against: a lighter model does as well
    log(i18n.tr("理解需求"))
    try:
        plan, read = llm.call(f"REQUEST: {question}\n\nLANES:\n{_lane_digest(prof, tracks)}", PLAN_SYSTEM.replace("@INTENT@", i18n.write("intent")),
                              PLAN_SCHEMA, model="haiku" if thin else "sonnet", timeout=300), True
    except llm.LLMError as e:
        print(f"zhiyin: a request planned without Claude: {e}", flush=True)
        plan, read = _as_said(question), False
    known = candidates.Known(tracks, prof)
    known.recent_shown, known.just_shown = set(), set()
    lane_base = next((l for l in prof["lanes"] if l["key"] == plan["lane"]), None)
    langs = plan["langs"] or ["yue", "cmn", "ko", "ja", "en", "th", "instrumental"]
    lane = {
        "key": "ask", "name": plan["intent"], "english": "request", "sound": question,
        "when": "", "langs": langs, "energy": plan["energy"] or [1, 5], "avoid": plan["avoid"],
        "discovery": lane_base.get("discovery", 0.5) if lane_base else 0.5,
        "core_artists": [], "explore_artists": [{"name": a, "why": "fits the request", "song": ""} for a in plan["artists"]],
    }
    nm = settings.not_me()
    seeds = [{**by_rank[r], "w": 1.0} for r in plan["seeds"]
             if r in by_rank and not by_rank[r]["long"] and not settings.is_not_me(by_rank[r], nm)][:6]
    log(i18n.tr("从 {s} 首你的歌和 {a} 位歌手出发找歌", s=len(seeds), a=len(plan["artists"])))
    g = candidates.gather(lane, seeds, known, [])
    cands = g["cands"]

    def q(query):
        return query, ytm.search(query, "songs", 8)
    with store.Pool(4) as ex:
        for query, hits in ex.map(q, plan["queries"]):
            for pos, t in enumerate(hits):
                if known.reject(t) or not candidates._lang_ok(t, langs):
                    continue
                fam = known.artist_familiarity(t["artists"])
                c = cands.setdefault(t["vid"], {**t, "support": 0.0, "via": [], "sources": [], "familiar": fam,
                                                "knows": None if fam else known.artist_known(t["artists"])})
                c["support"] += 0.8 / (1 + pos)
                c["sources"] = sorted(set(c["sources"]) | {"search"})
    if not read or len(cands) < 2 * PICKS:
        _from_lists(question, known, cands)
    cands = {c["vid"]: c for c in where.sift(list(cands.values()))}
    if not cands:
        raise RuntimeError(i18n.tr("没有找到能放的歌，换个说法再试"))
    pre = candidates.shortlist(lane, cands, k=60)
    lane["audio_lane"] = plan["lane"] if lane_base else None
    # Previews from Deezer only: the iTunes fallback is rate-limited and a request should come back within a minute.
    built, tst = edition.listen([(lane, seeds, g, pre)], (tracks, prof), log, itunes_budget=0, text=question)
    sl = built[0][3][:44]
    log(i18n.tr("{n} 首候选，编辑挑选中", n=len(cands)))
    try:
        picks = rank.pick(lane, sl, seeds, edition.negatives(), model="haiku" if thin else "opus", most=PICKS)[:PICKS] if read else []
    except llm.LLMError as e:
        print(f"zhiyin: a request picked without Claude: {e}", flush=True)
        picks = []
    if not picks:   # in the order the search and the sound put them, an artist once
        first = {}
        for c in sl:
            first.setdefault(c["artists"][0]["name"], {**c, "fit": 0, "reason": ""})
        picks = list(first.values())[:PICKS]
    for p in picks:
        p["because"] = edition.because(p, seeds)
    edition.prefer_record(picks, known)
    edition.localize(picks)
    edition.sound_tags(picks, tst)
    ytm.warm_covers(picks)
    result = {"q": question, "lang": i18n.of(), "intent": plan["intent"], "lane": plan["lane"], "created": store.now(),
              "took": round(time.time() - t0), "picks": [edition._public(p) for p in picks]}
    hist = store.read_json(store.ASKS) or []
    store.write_json(store.ASKS, [result] + hist[:KEPT - 1])
    log(i18n.tr("完成，用时 {s} 秒", s=result["took"]))
    return result

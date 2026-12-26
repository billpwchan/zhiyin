"""The site's own server on this machine for the app's walks (walk.sh): one listener's shelf from a saved file, an empty
database of its own, no Claude. The file is a signed-in listener's /api/home, kept in the git-ignored data/app/home.json.

    server.py            serve on http://localhost:8853
    server.py --handed   print the list testBack finds handed to YouTube Music twelve minutes ago"""
import json
import os
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).parents[2]
SAVED = Path(os.environ.get("ZHIYIN_HOME", ROOT / "data/app/home.json"))


def handed(home: dict) -> str:
    by = {s["v"]: s for s in home["songs"]}
    songs = [{k: v for k, v in by[x[0]].items() if k != "z"} for x in home["today"][:8] if x[0] in by]
    when = time.time() - 978307200 - 700   # Swift counts from 2001
    return "<" + json.dumps({"songs": songs, "at": 0, "when": when, "home": "today:x"}, ensure_ascii=False).encode().hex() + ">"


def serve(home: dict) -> None:
    os.environ["ZHIYIN_DATA"] = tempfile.mkdtemp(prefix="zhiyin-walk-")
    for k in [k for k in os.environ if "ANTHROPIC" in k or "CLAUDE" in k]:
        del os.environ[k]
    sys.path.insert(0, str(ROOT))
    import uvicorn

    from zhiyin import library, server, shelf, store
    mine, new = ([s for s in home["songs"] if s["k"] == k] for k in ("mine", "new"))
    with store.as_user(store.OWNER):
        library.save([{"vid": s["v"], "title": s["t"], "artists": [{"name": a[0], "id": a[1]} for a in s["a"]], "album": None,
                       "dur": s.get("d") or 0, "type": s.get("ty") or "ATV", "long": False, "source": "google", "rank": i,
                       "liked_est": s.get("at") or "", "ll": s["v"]} for i, s in enumerate(mine)])
    shelf.home = lambda lang=None: {**home, "date": time.strftime("%Y-%m-%d")}
    shelf.asks = lambda lang=None: [{"id": "1", "q": "雨天开车回家，不要太吵", "name": "雨夜开车回家", "songs": new[10:28]},
                                    {"id": "2", "q": "像 Dean 那样的韩国 R&B", "name": "Dean 一路的韩国 R&B", "songs": new[40:58]}]
    uvicorn.run(server.app, host="127.0.0.1", port=8853, log_level="warning", lifespan="off")


if __name__ == "__main__":
    saved = json.loads(SAVED.read_text())
    print(handed(saved), end="") if "--handed" in sys.argv else serve(saved)

import contextlib
import contextvars
import datetime as dt
import json
import os
import secrets
import subprocess
import threading
import time

from . import i18n, store

# A Claude login (the owner's, here or on the Mac worker) is reached through the Claude Code CLI. An API key goes to
# the Messages API directly: plan-included API credits don't cover Claude Code, the SDK reports exact usage, and a
# call is a socket instead of a ~255 MB process.
# --tools "" and --setting-sources "" keep each CLI call to ~600 tokens of overhead instead of ~35k.
BASE = ["claude", "-p", "--tools", "", "--setting-sources", "", "--strict-mcp-config",
        "--no-session-persistence", "--output-format", "json"]

# Whose Claude runs a call. The owner's own accounts run on the API key when the server has one (the owner's choice,
# 2026-10-27: keep the subscription for their own work), else on their subscription (logged in on the server, or on
# the Mac worker), which Anthropic's terms keep to its owner's own use; everyone else runs on the operator's API key.
HOSTED = os.environ.get("ZHIYIN_AUTH") == "1"
OAUTH = bool(os.environ.get("CLAUDE_CODE_OAUTH_TOKEN"))
# The operator's API keys, spent in this order: the fallback only while the first is refused (its credit ran out, it
# hit its spending limit, it was revoked). A refused key rests KEY_REST_S, then is tried again in case it was topped up:
# one failed request every ten minutes, so a top-up is in use within ten.
KEYS = [(v, os.environ[v]) for v in ("ANTHROPIC_API_KEY", "ANTHROPIC_API_KEY_FALLBACK") if os.environ.get(v)]
API_KEY = bool(KEYS)
KEY_REST_S = 600
WORKER = bool(os.environ.get("ZHIYIN_WORKER_TOKEN"))
# The operator's key is one pool for everyone (a plan's monthly API credit, say): never more than POOL_USD over any 30
# days. The amounts below it decide how a request is answered, not whether: they are the operator's worry, and no
# listener is told about them. Past DAILY_USD in a day, or once the pool is down to its last LIGHT_SHARE, what somebody
# is waiting for (waited()) runs on the lightest model, twenty times cheaper; what nobody is waiting for waits.
POOL_USD = float(os.environ.get("ZHIYIN_KEY_MONTHLY_USD", 100))
DAILY_USD = float(os.environ.get("ZHIYIN_LISTENER_DAILY_USD", 0.5))
LIGHT_SHARE = 0.1
LIGHT_DAILY_USD = 0.5   # several hundred requests in one day: past any person, not past a runaway page
# A first setup reads the whole library once (about $2 for 800 likes): its own allowance, outside the day's, per 800
# songs so a big library isn't cut off halfway, up to FIRST_RUN_MAX.
FIRST_RUN_USD = float(os.environ.get("ZHIYIN_LISTENER_FIRST_RUN_USD", 4))
FIRST_RUN_MAX = float(os.environ.get("ZHIYIN_LISTENER_FIRST_RUN_MAX_USD", 20))
# What runs on the key for listeners when code asks for a model; the owner's own accounts keep what they asked for.
# Measured on the same shortlists (2026-10-25): see docs/how-it-works.md.
KEY_MODEL = {"opus": os.environ.get("ZHIYIN_KEY_OPUS", "sonnet"), "sonnet": os.environ.get("ZHIYIN_KEY_SONNET", "sonnet"),
             "haiku": "haiku"}
# Naming strangers' NetEase likes (cards.py), all of them together, each day, inside the month's pool. Haiku names
# 600 likes for a fifth of a cent (753 names cost $1.14), so this is some five thousand names a day: a post that takes
# off is the last day to run out. Half the pool at most over a month, so cards never take the listeners' share.
CARD_DAILY_USD = float(os.environ.get("ZHIYIN_CARD_DAILY_USD", 8))
# The owner's own ceiling, far above a normal day (~$1-2), so a runaway loop or a stolen session can't drain the plan.
OWNER_DAILY_USD = float(os.environ.get("ZHIYIN_OWNER_DAILY_USD", 30))
WORKER_GONE_S = 120   # the worker long-polls every 25 s, so this much silence means the Mac is asleep or off
PICKUP_S = 60

# Each call is a ~255 MB process. A 2 GB host has well under 1 GB to spare: it allows two, and starts the
# second only while the machine still has room.
_background = contextvars.ContextVar("llm_background", default=False)


@contextlib.contextmanager
def background():
    """Work nobody is waiting for (the scheduled weekly edition): on the key it goes as a batch at half price, and a
    listener's waits a day rather than run ahead of the pool's pace."""
    t = _background.set(True)
    try:
        yield
    finally:
        _background.reset(t)


_waited = contextvars.ContextVar("llm_waited", default=False)


@contextlib.contextmanager
def waited():
    """Somebody is waiting for this answer: when the budget for the good model is used up, a light one answers."""
    t = _waited.set(True)
    try:
        yield
    finally:
        _waited.reset(t)


_first_run = contextvars.ContextVar("llm_first_run", default=None)


@contextlib.contextmanager
def first_run():
    """A listener's first setup. On the key its calls are counted apart ("key:first"), against first_run_allowance over
    30 days rather than the listener's day, so joining doesn't stop halfway or leave them short that evening. One that
    has used its allowance up goes on from the listener's days, like anything else."""
    t = _first_run.set({"songs": 0})
    try:
        yield
    finally:
        _first_run.reset(t)


def first_run_songs(n: int) -> None:
    """How many songs this first setup has to read, once that is known: the allowance grows with the library."""
    if (r := _first_run.get()) is not None:
        r["songs"] = n


def first_run_allowance(songs: int = 0) -> float:
    return min(FIRST_RUN_MAX, FIRST_RUN_USD * max(1.0, songs / 800))


# All first setups together: a crowd arriving at once, or somebody making accounts by script, leaves the month its other
# listeners. Whoever comes when it is spent has a list every day meanwhile; their kinds of music are made when there is
# room again (server._resume).
FIRST_DAY, FIRST_MONTH = 0.2, 0.6   # of the pool


def first_room(uid: str) -> bool:
    """Whether another first setup may begin now."""
    if source(uid) != "key" or uid == store.OWNER:
        return True

    def cost(days: int) -> float:
        since = (dt.date.today() - dt.timedelta(days=days - 1)).isoformat()
        return store.db().execute("select coalesce(sum(usd), 0) from usage where source='key:first' and day>=?", (since,)).fetchone()[0]
    return cost(30) < POOL_USD * FIRST_MONTH and cost(1) < POOL_USD * FIRST_DAY and not _crowded(uid)


# Everything the accounts made from one address spend together: several first setups a day for a household or a
# dormitory, and never enough to use up what everybody else has.
ADDRESS_DAY, ADDRESS_MONTH = 0.08, 0.3   # of the pool; the lightest model answers for half as much again


def _crowded(uid: str, only: str = "key%", share: float = 1) -> bool:
    con = store.db()
    at = con.execute("select json_extract(prefs, '$.at') from users where id=?", (uid,)).fetchone()
    if not at or not at[0]:
        return False

    def cost(days: int) -> float:   # with what accounts since deleted had spent (accounts.delete)
        since = (dt.date.today() - dt.timedelta(days=days - 1)).isoformat()
        return con.execute("select coalesce(sum(usd), 0) from usage where source like ? and day>=? "
                           "and (uid=? or uid in (select id from users where json_extract(prefs, '$.at')=?))",
                           (only, since, f"gone:{at[0]}", at[0])).fetchone()[0]
    return cost(1) >= POOL_USD * ADDRESS_DAY * share or cost(30) >= POOL_USD * ADDRESS_MONTH * share


def first_run_left(uid: str, songs: int = 0) -> float:
    return first_run_allowance(songs) - spent(uid, days=30, source="key:first")


_slots = threading.BoundedSemaphore(int(os.environ.get("ZHIYIN_LLM_CONCURRENCY", 4)))
_active = [0]
_count = threading.Lock()


MODELS = {"opus": "claude-opus-5-5", "sonnet": "claude-sonnet-5-5", "haiku": "claude-haiku-5-5"}
# $ per million tokens: input, output, cache write (5 min), cache read. Haiku's are for prompts up to 100K tokens.
PRICES = {"opus": (4, 20, 5, 0.2), "sonnet": (2, 10, 2.5, 0.1), "haiku": (0.1, 0.5, 0.125, 0.01)}
_UNSUPPORTED = ("minimum", "maximum", "minItems", "maxItems", "minLength", "maxLength", "pattern")


class LLMError(RuntimeError):
    usd = 0.0   # what the failed attempts cost anyway


class NoClaude(LLMError):
    pass


def source(uid: str | None = None) -> str | None:
    """'here' (this machine's own `claude` login), 'subscription', 'worker', 'key', or None."""
    uid = uid or store.uid()
    if store.is_sample(uid):
        return None   # the sample listener never spends anyone's Claude
    if not HOSTED:
        return "here"
    if uid == store.OWNER:
        if API_KEY:
            return "key"
        if OAUTH:
            return "subscription"
        return "worker" if WORKER else None
    return "key" if API_KEY else None


def unavailable(uid: str | None = None) -> str | None:
    """Why this listener's calls can't run right now, or None."""
    uid = uid or store.uid()
    src = source(uid)
    owner = uid == store.OWNER
    if src is None:
        return i18n.tr("服务器上还没有配置 Claude" if owner else "主人还没有为其他听众配置 Claude API key", i18n.of(uid))
    if src == "worker" and not worker_online():
        return i18n.tr("Mac 不在线（睡着或关机了）", i18n.of(uid))
    if src == "key" and KEYS and _key() is None:
        return _no_credit(uid)
    if src == "key" and not owner and (why := _over(uid)) and not _light(uid):   # the owner's calls are theirs, outside the pool
        return i18n.tr(why, i18n.of(uid))
    if HOSTED and owner and spent(uid, days=1) >= OWNER_DAILY_USD:
        return i18n.tr("今天的 Claude 额度（${cap}）用完了，明天再来", i18n.of(uid), cap=f"{OWNER_DAILY_USD:g}")
    return None


def _over(uid: str) -> str | None:
    """Why the budget for the good model is used up for this listener now, or None."""
    if pool_spent(30) >= POOL_USD * (1 - LIGHT_SHARE):
        return "这个月的 Claude 预算用完了"
    if _background.get() and pool_spent(1) >= 2 * POOL_USD / 30:
        return "今天的 Claude 预算用完了"
    if uid == store.CARDS:
        return "今天起不了更多名字了" if spent(uid, days=1) >= CARD_DAILY_USD or spent(uid, days=30) >= POOL_USD / 2 else None
    if _first_paid(uid):
        return None   # one under way is seen through; whether another may begin is first_room's to say
    if _crowded(uid):
        return "今天的 Claude 预算用完了"
    return "这位听众今天的 Claude 预算用完了" if spent(uid, days=1, source="key") >= DAILY_USD else None


def _first_paid(uid: str) -> bool:
    """A first setup, and its own allowance still pays for it."""
    return (r := _first_run.get()) is not None and first_run_left(uid, r["songs"]) > 0


def _light(uid: str) -> bool:
    """Whether the lightest model may answer now that the budget for the good one is used up."""
    return (_waited.get() and not _background.get() and uid != store.CARDS and pool_spent(30) < POOL_USD
            and spent(uid, days=1, source="key:light") < LIGHT_DAILY_USD and not _crowded(uid, "key:light", .5))


def require(uid: str | None = None) -> None:
    why = unavailable(uid)
    if why:
        raise NoClaude(why)


def left(uid: str | None = None) -> float | None:
    """What a listener's calls on the key may still spend now (their day, or their first setup's allowance), in list-price
    dollars: a batch costs half, so it goes twice as far. None when nothing here caps them."""
    uid = uid or store.uid()
    if source(uid) != "key" or uid == store.OWNER:
        return None
    if _first_paid(uid):
        room = first_run_left(uid, _first_run.get()["songs"])
    else:
        room = DAILY_USD - spent(uid, days=1, source="key")
    return room * (2 if _background.get() else 1)


def view(uid: str) -> dict:
    src = source(uid)
    out = {"source": src, "online": worker_online() if src == "worker" else src is not None, "others": API_KEY}
    if uid == store.OWNER:   # what their own Claude use came to: they pay for it
        out["used"] = {k: used(uid, d) for k, d in (("today", 1), ("week", 7))}
    return out


def call(prompt: str, system: str, schema: dict, model: str = "sonnet", timeout: int = 600, retries: int = 2,
         effort: str | None = None) -> dict:
    uid = store.uid()
    require(uid)
    src = source(uid)
    owner = uid == store.OWNER
    tally = _tally(uid, src)
    if tally == "key:light":
        model = "haiku"
    elif src == "key" and not owner:
        model = KEY_MODEL[model]
    # the owner asked for the best picks whatever they cost (2026-10-27): more thinking on their own calls
    effort = effort or ("high" if owner else "medium")
    try:
        if src == "worker":
            req = {"prompt": prompt, "system": system, "schema": schema, "model": model, "timeout": timeout,
                   "retries": retries}
            out = _via_worker(req, wait=timeout * (retries + 1) + PICKUP_S)
        elif src == "key" and _background.get():
            out = run_batch(prompt, system, schema, model, effort)
        elif src == "key":
            out = run_api(prompt, system, schema, model, timeout, retries, effort)
        else:
            out = run_here(prompt, system, schema, model, timeout, retries, env=_env(src))
    except NoClaude as e:
        if e.usd:
            _record(uid, tally, e.usd)
        raise
    except LLMError as e:
        _record(uid, tally, e.usd)
        raise
    _record(uid, tally, out.get("usd") or 0, out.get("tok"))
    return out["data"]


def _tally(uid: str, src: str) -> str:
    if src == "key" and uid == store.OWNER:
        return "key:owner"   # not the listeners' pool (pool_spent)
    if src == "key" and _over(uid) and _light(uid):
        return "key:light"
    return "key:first" if src == "key" and _first_paid(uid) else src


def _env(src: str) -> dict | None:
    drop = {"subscription": ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"), "key": ("CLAUDE_CODE_OAUTH_TOKEN",)}.get(src)
    return None if drop is None else {k: v for k, v in os.environ.items() if k not in drop}


def _room() -> bool:
    try:
        for line in open("/proc/meminfo"):
            if line.startswith("MemAvailable:"):
                return int(line.split()[1]) > 450_000
    except OSError:
        pass
    return True


def _run(cmd, prompt, timeout, env):
    with _slots:
        while _active[0] and not _room():
            time.sleep(5)
        with _count:
            _active[0] += 1
        try:
            return subprocess.run(cmd, input=prompt, capture_output=True, text=True, timeout=timeout, cwd="/tmp", env=env)
        finally:
            with _count:
                _active[0] -= 1


def run_here(prompt: str, system: str, schema: dict, model: str, timeout: int, retries: int, env=None) -> dict:
    cmd = BASE + ["--model", model, "--system-prompt", system, "--json-schema", json.dumps(schema)]
    last, usd = None, 0.0
    for attempt in range(retries + 1):
        try:
            p = _run(cmd, prompt, timeout, env)
            out = json.loads(p.stdout)
            # what the call would cost on an API key; a subscription reports it too
            usd += out.get("total_cost_usd") or 0
            if out.get("is_error"):
                raise LLMError(out.get("result") or p.stderr[:500])
            data = out.get("structured_output")
            if data is None:
                data = json.loads(out["result"])
            return {"data": data, "usd": usd, "tok": _tokens(out.get("usage") or {})}
        except (subprocess.TimeoutExpired, json.JSONDecodeError, LLMError, KeyError) as e:
            last = e
            time.sleep(3 * (attempt + 1))
    err = LLMError(f"claude -p failed after {retries + 1} attempts: {last}")
    err.usd = usd
    raise err


def strict(schema):
    """The CLI's schemas, as structured outputs accept them: closed objects, range limits moved into the text."""
    if isinstance(schema, list):
        return [strict(x) for x in schema]
    if not isinstance(schema, dict):
        return schema
    out = {k: strict(v) for k, v in schema.items() if k not in _UNSUPPORTED}
    limits = [f"{k} {schema[k]}" for k in _UNSUPPORTED if k in schema]
    if limits:
        out["description"] = "; ".join(filter(None, [schema.get("description"), *limits]))
    if out.get("type") == "object":
        out["additionalProperties"] = False
    return out


_client: dict[int, object] = {}
_refused: dict[int, float] = {}   # key -> when it was last refused


def _key() -> int | None:
    """The first key not refused within the last KEY_REST_S."""
    now = time.time()
    return next((i for i in range(len(KEYS)) if now - _refused.get(i, 0.0) > KEY_REST_S), None)


def _api(i: int | None = None):
    i = (_key() or 0) if i is None else i
    if i not in _client:
        import anthropic
        _client[i] = anthropic.Anthropic(api_key=KEYS[i][1] if i < len(KEYS) else None, max_retries=0)
    return _client[i]


def _no_credit(uid: str):
    if uid == store.OWNER:
        return i18n.tr("Claude API key 用不了了（余额用完或被停用）：充值，或换一个 key", i18n.of(uid))
    return i18n.tr("主人的 Claude API 暂时用不了，主人充值或换 key 后就能接着用", i18n.of(uid))


def key_named(var: str) -> int:
    """Where the key in `var` sits now (a batch can only be read with the key that made it)."""
    for i, (v, _) in enumerate(KEYS):
        if v == var:
            return i
    raise LLMError(f"{var} is no longer set on this server")


def refused(e) -> bool:
    """The key itself was turned away (no credit left, past its spending limit, revoked), not this one request."""
    msg = str(e).lower()
    kind = (e.body.get("error") or {}).get("type") if isinstance(getattr(e, "body", None), dict) else None
    return (e.status_code in (401, 402, 403) or kind in ("authentication_error", "billing_error", "permission_error")
            or (e.status_code == 400 and ("credit balance" in msg or "usage limits" in msg)))


def keyed(fn, only: int | None = None):
    """fn(client) on the first key that isn't refused, and that key's number. `only` asks one key, refused or not."""
    import anthropic
    if only is not None:
        return fn(_api(only)), only
    while (i := _key()) is not None:
        try:
            return fn(_api(i)), i
        except anthropic.APIStatusError as e:
            if not refused(e):
                raise
            _refused[i] = time.time()
            print(f"zhiyin: {KEYS[i][0]} refused, resting it {KEY_REST_S // 60} min: {str(e)[:200]}", flush=True)
    raise NoClaude(_no_credit(store.uid()))


def _tokens(u) -> list[int]:
    """input, output, cache write, cache read: from the SDK's usage or the CLI's JSON."""
    g = (lambda k: u.get(k)) if isinstance(u, dict) else (lambda k: getattr(u, k, None))
    return [int(g(k) or 0) for k in ("input_tokens", "output_tokens", "cache_creation_input_tokens",
                                     "cache_read_input_tokens")]


def cost(model: str, u) -> float:
    i, o, w, r = PRICES[model]
    return ((u.input_tokens or 0) * i + (u.output_tokens or 0) * o + (u.cache_creation_input_tokens or 0) * w
            + (u.cache_read_input_tokens or 0) * r) / 1e6


def run_api(prompt: str, system: str, schema: dict, model: str, timeout: int, retries: int, effort: str = "medium",
            key: int | None = None) -> dict:
    import anthropic

    def ask(api):
        # the system prompt repeats across a listener's stations and songs, so it is the part worth caching
        with api.messages.stream(
                model=MODELS[model], max_tokens=64000, timeout=timeout,
                system=[{"type": "text", "text": system, "cache_control": {"type": "ephemeral"}}],
                messages=[{"role": "user", "content": prompt}],
                output_config={"effort": effort, "format": {"type": "json_schema", "schema": strict(schema)}}) as st:
            return st.get_final_message()
    last, usd = None, 0.0
    for attempt in range(retries + 1):
        try:
            msg, _ = keyed(ask, only=key)
            usd += cost(model, msg.usage)
            if msg.stop_reason in ("refusal", "max_tokens"):
                raise LLMError(f"stopped: {msg.stop_reason} after {msg.usage.output_tokens} output tokens")
            text = next(b.text for b in msg.content if b.type == "text")
            return {"data": json.loads(text), "usd": usd, "tok": _tokens(msg.usage)}
        except NoClaude as e:
            e.usd = usd   # what the attempts before it cost
            raise
        except anthropic.APIStatusError as e:
            last = e
            if e.status_code in (400, 401, 403, 404):
                break   # a bad request or a bad key won't get better by asking again
            time.sleep(3 * (attempt + 1))
        except (anthropic.APIConnectionError, json.JSONDecodeError, LLMError, StopIteration) as e:
            last = e
            time.sleep(3 * (attempt + 1))
    err = LLMError(f"Claude API failed after {attempt + 1} attempts: {last}")
    err.usd = usd
    raise err


BATCH_WAIT_S = 6 * 3600


def run_batch(prompt: str, system: str, schema: dict, model: str, effort: str = "medium") -> dict:
    """Half price for work nobody is waiting on; most batches come back within the hour."""
    b, k = keyed(lambda api: api.messages.batches.create(requests=[{"custom_id": "1", "params": {
        "model": MODELS[model], "max_tokens": 64000,
        "system": [{"type": "text", "text": system}],
        "messages": [{"role": "user", "content": prompt}],
        "output_config": {"effort": effort, "format": {"type": "json_schema", "schema": strict(schema)}}}}]))
    api = _api(k)   # a batch is only seen by the key that made it
    deadline = time.time() + BATCH_WAIT_S
    while api.messages.batches.retrieve(b.id).processing_status != "ended":
        if time.time() > deadline:
            api.messages.batches.cancel(b.id)
            raise LLMError("the batch didn't come back in time")
        time.sleep(30)
    r = next(iter(api.messages.batches.results(b.id))).result
    if r.type != "succeeded":
        raise LLMError(f"batch request {r.type}")
    msg = r.message
    usd = cost(model, msg.usage) / 2
    if msg.stop_reason in ("refusal", "max_tokens"):
        err = LLMError(f"stopped: {msg.stop_reason}")
        err.usd = usd
        raise err
    return {"data": json.loads(next(x.text for x in msg.content if x.type == "text")), "usd": usd, "tok": _tokens(msg.usage)}


def _record(uid: str, src: str, usd: float, tok: list[int] | None = None) -> None:
    i, o, w, r = tok or (0, 0, 0, 0)
    con = store.db()
    con.execute("insert into usage(uid, day, source, calls, usd, in_tok, out_tok, cw_tok, cr_tok) values (?,?,?,1,?,?,?,?,?) "
                "on conflict(uid, day, source) do update set calls = calls + 1, usd = usd + excluded.usd, "
                "in_tok = in_tok + excluded.in_tok, out_tok = out_tok + excluded.out_tok, "
                "cw_tok = cw_tok + excluded.cw_tok, cr_tok = cr_tok + excluded.cr_tok",
                (uid, dt.date.today().isoformat(), src, usd, i, o, w, r))
    con.commit()


def used(uid: str, days: int) -> dict:
    """Calls, tokens (input incl. cache writes and reads, output) and dollars over the last `days` days, all sources."""
    since = (dt.date.today() - dt.timedelta(days=days - 1)).isoformat()
    r = store.db().execute("select coalesce(sum(calls), 0), coalesce(sum(in_tok + cw_tok + cr_tok), 0), "
                           "coalesce(sum(out_tok), 0), coalesce(sum(usd), 0) from usage where uid=? and day>=?",
                           (uid, since)).fetchone()
    return {"calls": r[0], "in": r[1], "out": r[2], "usd": round(r[3], 2)}


def spent(uid: str, days: int = 7, source: str | None = None) -> float:
    since = (dt.date.today() - dt.timedelta(days=days - 1)).isoformat()
    r = store.db().execute("select coalesce(sum(usd), 0) from usage where uid=? and day>=? and source=coalesce(?, source)",
                           (uid, since, source)).fetchone()
    return round(r[0], 4)


def pool_spent(days: int) -> float:
    since = (dt.date.today() - dt.timedelta(days=days - 1)).isoformat()
    return store.db().execute("select coalesce(sum(usd), 0) from usage where source in ('key', 'key:first', 'key:light') and day>=?",
                              (since,)).fetchone()[0]


# ---------- calls handed to the Mac worker ----------
_queue: dict[str, dict] = {}
_queue_cv = threading.Condition()
_seen = [0.0]


def worker_online() -> bool:
    return time.time() - _seen[0] < WORKER_GONE_S


def _via_worker(req: dict, wait: float) -> dict:
    if not worker_online():
        raise NoClaude(i18n.tr("Mac 不在线（睡着或关机了）"))
    jid = secrets.token_hex(8)
    job = {"req": req, "taken": False, "done": threading.Event(), "out": None}
    with _queue_cv:
        _queue[jid] = job
        _queue_cv.notify_all()
    try:
        deadline = time.time() + wait
        while not job["done"].wait(5):
            if not worker_online():
                raise LLMError(i18n.tr("Mac 中途离线了"))
            if time.time() > deadline:
                raise LLMError(i18n.tr("Mac 上的 Claude 没有按时答复"))
        if "error" in job["out"]:
            err = LLMError(job["out"]["error"])
            err.usd = job["out"].get("usd") or 0
            raise err
        return job["out"]
    finally:
        with _queue_cv:
            _queue.pop(jid, None)


def take(wait: float, have: set[str] | None) -> list[dict]:
    """The worker's long poll: every call nobody has taken yet, waiting up to `wait` seconds for one to arrive.
    `have` is what the worker is still running; a call handed out but not there was lost on the way, or went down
    with a crashed worker, and is offered again. A worker that doesn't say what it holds never gets a re-offer."""
    with _queue_cv:
        _seen[0] = time.time()
        for jid, j in _queue.items():
            if have is not None and j["taken"] and jid not in have and not j["done"].is_set():
                j["taken"] = False
        if all(j["taken"] for j in _queue.values()):
            _queue_cv.wait(wait)
        _seen[0] = time.time()
        out = []
        for jid, j in _queue.items():
            if not j["taken"]:
                j["taken"] = True
                out.append({"id": jid, **j["req"]})
        return out


def answer(jid: str, out: dict) -> None:
    with _queue_cv:
        j = _queue.get(jid)
    if j:
        j["out"] = out
        j["done"].set()

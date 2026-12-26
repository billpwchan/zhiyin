import contextlib
import threading
import time
import types

import pytest

from zhiyin import llm, store


@pytest.fixture
def hosted(monkeypatch):
    def setup(oauth=False, key=False, worker=False):
        monkeypatch.setattr(llm, "HOSTED", True)
        monkeypatch.setattr(llm, "OAUTH", oauth)
        monkeypatch.setattr(llm, "API_KEY", key)
        monkeypatch.setattr(llm, "WORKER", worker)
    return setup


def test_a_subscription_only_serves_its_owner(hosted):
    hosted(oauth=True, worker=True)
    assert llm.source(store.OWNER) == "subscription"
    assert llm.source("u1") is None
    hosted(worker=True)
    assert llm.source(store.OWNER) == "worker"
    assert llm.source("u1") is None
    hosted(worker=True, key=True)
    assert llm.source("u1") == "key"


def test_the_owner_runs_on_the_key_when_there_is_one_and_outside_the_listeners_pool(hosted, monkeypatch):
    hosted(oauth=True, worker=True, key=True)
    monkeypatch.setattr(llm, "worker_online", lambda: True)
    assert llm.source(store.OWNER) == "key"      # the subscription is kept for the owner's own work
    with llm.background():
        assert llm.source(store.OWNER) == "key"  # the weekly edition goes as a batch
    calls = []
    monkeypatch.setattr(llm, "run_api", lambda prompt, system, schema, model, timeout, retries, effort:
                        calls.append((model, effort)) or {"data": {}, "usd": 3.0, "tok": [50_000, 2_000, 0, 0]})
    monkeypatch.setattr(llm, "POOL_USD", 2.0)
    pool = llm.pool_spent(30)
    with store.as_user(store.OWNER):
        llm.call("p", "s", {}, model="opus")
        assert llm.unavailable() is None                # the pool being spent doesn't stop the owner
    assert calls == [("opus", "high")] and llm.pool_spent(30) == pool
    u = llm.used(store.OWNER, 1)
    assert (u["in"], u["out"]) >= (50_000, 2_000) and u["usd"] >= 3.0
    assert llm.view(store.OWNER)["used"]["today"] == u and "used" not in llm.view("u1")


def test_the_shared_key_keeps_to_its_pool_and_somebody_waiting_is_still_answered(hosted, monkeypatch):
    hosted(key=True)
    monkeypatch.setattr(llm, "POOL_USD", 30.0)
    ran = []
    monkeypatch.setattr(llm, "run_api", lambda prompt, system, schema, model, *a, **k: ran.append(model) or {"data": {"ok": 1}, "usd": 0.01})
    llm._record("u3", "key", 0.3)
    llm._record("u4", "key", 1.8)
    assert llm.unavailable("u5") is None
    with llm.background():
        assert "今天" in llm.unavailable("u5")   # $2.1 today is past twice the even pace of $1 a day
    llm._record("u4", "key", 25.5)               # the last tenth of the pool
    assert "这个月" in llm.unavailable("u5")      # what nobody waits for, waits
    with store.as_user("u5"), llm.waited():
        assert llm.unavailable() is None and llm.call("p", "s", {}, model="opus") == {"ok": 1}
    assert ran == ["haiku"] and llm.spent("u5", days=1, source="key:light") == 0.01
    llm._record("u4", "key", 3)
    with store.as_user("u5"), llm.waited(), pytest.raises(llm.NoClaude):   # the pool itself is never passed
        llm.call("p", "s", {})


def test_only_the_owner_runs_on_the_owners_claude(hosted):
    from zhiyin import accounts
    friend = accounts.redeem(accounts.invite("Ming"))
    hosted(worker=True)
    assert llm.source(store.OWNER) == "worker" and llm.source(friend) is None
    hosted(oauth=True)
    assert llm.source(store.OWNER) == "subscription" and llm.source(friend) is None
    hosted(oauth=True, key=True)
    assert llm.source(store.OWNER) == "key" and llm.source(friend) == "key"


def test_on_the_mac_it_is_whatever_claude_is_signed_in_with():
    assert llm.source(store.OWNER) == "here"


def test_a_listener_without_claude_is_told_so(hosted):
    hosted(oauth=True)
    with store.as_user("u1"), pytest.raises(llm.NoClaude):
        llm.call("p", "s", {})


def test_each_source_hides_the_other_credential(monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "k")
    monkeypatch.setenv("CLAUDE_CODE_OAUTH_TOKEN", "t")
    assert "ANTHROPIC_API_KEY" not in llm._env("subscription")
    assert "CLAUDE_CODE_OAUTH_TOKEN" not in llm._env("key")
    assert llm._env("here") is None


def test_the_worker_runs_the_owners_call(hosted):
    hosted(worker=True)
    llm._seen[0] = time.time()

    def mac():
        jobs = llm.take(5, set())
        llm.answer(jobs[0]["id"], {"data": {"echo": jobs[0]["prompt"]}, "usd": 0.25})
    threading.Thread(target=mac).start()
    with store.as_user(store.OWNER):
        before = llm.spent(store.OWNER)
        assert llm.call("hello", "s", {}, timeout=5, retries=0) == {"echo": "hello"}
        assert llm.spent(store.OWNER) == round(before + 0.25, 2)


def test_an_asleep_worker_fails_fast(hosted):
    hosted(worker=True)
    llm._seen[0] = time.time() - llm.WORKER_GONE_S - 1
    t0 = time.time()
    with store.as_user(store.OWNER), pytest.raises(llm.LLMError):
        llm.call("p", "s", {}, timeout=60)
    assert time.time() - t0 < 1


def test_a_call_the_worker_lost_is_offered_again(hosted):
    hosted(worker=True)
    llm._seen[0] = time.time()

    def mac():
        lost = llm.take(5, set())                 # handed out, but the answer never comes
        again = llm.take(5, set())                # the worker doesn't hold it, so it comes back
        assert [j["id"] for j in again] == [lost[0]["id"]]
        assert llm.take(0, {lost[0]["id"]}) == []  # while the worker holds it, nobody else gets it
        llm.answer(again[0]["id"], {"error": "boom", "usd": 0.1})
    threading.Thread(target=mac).start()
    with store.as_user(store.OWNER), pytest.raises(llm.LLMError, match="boom"):
        llm.call("p", "s", {}, timeout=5, retries=0)


def test_a_listener_past_their_day_gets_the_light_model_and_never_a_word_about_quotas(hosted, monkeypatch):
    hosted(key=True)
    monkeypatch.setattr(llm, "DAILY_USD", 1.0)
    ran = []
    monkeypatch.setattr(llm, "run_api", lambda prompt, system, schema, model, *a, **k: ran.append(model) or {"data": {}, "usd": 0.001})
    llm._record("u2", "key", 1.2)
    with store.as_user("u2"):
        with pytest.raises(llm.NoClaude):
            llm.call("p", "s", {})
        with llm.waited():
            llm.call("p", "s", {})
            llm._record("u2", "key:light", llm.LIGHT_DAILY_USD)
            assert llm.unavailable()       # hundreds of them in a day is a runaway page
    assert ran == ["haiku"]
    llm._record(store.OWNER, "key", 5)
    assert llm.unavailable(store.OWNER) is None   # the owner has a ceiling of their own, far higher
    llm._record(store.OWNER, "key", llm.OWNER_DAILY_USD)
    assert "额度" in llm.unavailable(store.OWNER)


def test_listeners_on_the_key_get_sonnet_where_the_owner_keeps_opus(hosted, monkeypatch):
    from zhiyin import accounts
    hosted(key=True)
    con = store.db()
    con.execute("delete from usage")
    con.commit()
    used = []
    monkeypatch.setattr(llm, "run_api", lambda prompt, system, schema, model, *a: used.append(model) or {"data": {}, "usd": 0})
    friend = accounts.redeem(accounts.invite("Ming"))
    for u in (friend, store.OWNER):
        with store.as_user(u):
            llm.call("p", "s", {}, model="opus")
    assert used == ["sonnet", "opus"]


def test_a_first_setup_has_its_own_allowance_and_leaves_the_day_alone(hosted, monkeypatch):
    from zhiyin import accounts
    hosted(key=True)
    monkeypatch.setattr(llm, "run_api", lambda *a, **k: {"data": {"ok": 1}, "usd": 0.4})
    uid = accounts.redeem(accounts.invite("Newcomer"))
    pool = llm.pool_spent(1)
    with store.as_user(uid):
        with llm.first_run():
            for _ in range(5):   # $2.00 in all, four times the listener's day
                assert llm.call("p", "s", {}) == {"ok": 1}
        assert llm.spent(uid, days=1, source="key") == 0 and llm.unavailable() is None   # they can still ask today
        assert round(llm.pool_spent(1) - pool, 2) == 2.0                                  # the shared budget pays it
        with llm.first_run():
            for _ in range(5):
                llm.call("p", "s", {})
            llm.first_run_songs(1600)            # a big library: the allowance grows with it
            assert llm.call("p", "s", {}) == {"ok": 1} and llm.spent(uid, days=1, source="key") == 0
            llm.first_run_songs(800)
            llm.call("p", "s", {})               # one that has used its allowance up goes on from their day
            assert llm.spent(uid, days=1, source="key") == 0.4
        assert llm.first_run_allowance(100_000) == llm.FIRST_RUN_MAX
        llm.call("p", "s", {})
        assert llm.unavailable()   # an ordinary day still ends at DAILY_USD


def test_a_listener_on_the_key_gets_the_screen_only_when_their_allowance_covers_it(hosted, monkeypatch):
    from zhiyin import accounts, edition
    hosted(key=True)
    monkeypatch.setattr(llm, "DAILY_USD", 0.5)
    uid = accounts.redeem(accounts.invite("Lan"))
    with store.as_user(uid):
        assert edition.screens(4, "opus") and not edition.screens(8, "opus")   # eight stations by hand cost more than a day
        with llm.background():
            assert edition.screens(8, "opus")                                 # the weekly edition goes at batch prices
        llm._record(uid, "key", 0.3)
        assert not edition.screens(4, "opus")
        with llm.first_run():
            assert edition.screens(8, "opus")                                 # a first setup has its own allowance
    with store.as_user(store.OWNER):
        llm._record(store.OWNER, "key:owner", 20)
        assert edition.screens(8, "opus")


class _Claude:
    """One key's client: every call raises `fail` when it is set."""
    def __init__(self, fail=None):
        self.fail, self.asked, self.retrieved = fail, 0, 0
        self.messages = types.SimpleNamespace(stream=self._stream, batches=types.SimpleNamespace(
            create=self._create, retrieve=self._retrieve, results=lambda bid: iter([types.SimpleNamespace(
                result=types.SimpleNamespace(type="succeeded", message=self._msg()))])))

    def _msg(self):
        return types.SimpleNamespace(stop_reason="end_turn", content=[types.SimpleNamespace(type="text", text='{"ok": 1}')],
                                     usage=types.SimpleNamespace(input_tokens=10, output_tokens=5,
                                                                 cache_creation_input_tokens=0, cache_read_input_tokens=0))

    @contextlib.contextmanager
    def _stream(self, **kw):
        self.asked += 1
        if self.fail:
            raise self.fail
        yield types.SimpleNamespace(get_final_message=self._msg)

    def _create(self, requests):
        self.asked += 1
        if self.fail:
            raise self.fail
        return types.SimpleNamespace(id="b1")

    def _retrieve(self, bid):
        self.retrieved += 1
        return types.SimpleNamespace(processing_status="ended")


def _status(code, message):
    import anthropic
    import httpx
    cls = {400: anthropic.BadRequestError, 401: anthropic.AuthenticationError, 402: anthropic.APIStatusError}[code]
    return cls(f"Error code: {code} - {{'error': {{'message': '{message}'}}}}", body=None,
               response=httpx.Response(code, request=httpx.Request("POST", "https://api.anthropic.com/v1/messages")))


def test_a_key_out_of_credit_hands_over_to_the_fallback_and_is_tried_again_later(hosted, monkeypatch):
    hosted(key=True)
    no_credit = _status(400, "Your credit balance is too low to access the Anthropic API.")
    first, second = _Claude(no_credit), _Claude()
    monkeypatch.setattr(llm, "KEYS", [("ANTHROPIC_API_KEY", "a"), ("ANTHROPIC_API_KEY_FALLBACK", "b")])
    monkeypatch.setattr(llm, "_client", {0: first, 1: second})
    monkeypatch.setattr(llm, "_refused", {})
    ask = lambda: llm.run_api("p", "s", {"type": "object"}, "haiku", 60, 0)["data"]   # noqa: E731
    assert ask() == {"ok": 1} and ask() == {"ok": 1}
    assert (first.asked, second.asked) == (1, 2)   # the refused key rests instead of being asked every time
    assert llm.run_batch("p", "s", {"type": "object"}, "haiku")["data"] == {"ok": 1}
    assert (first.retrieved, second.retrieved) == (0, 1)   # a batch is fetched with the key that made it

    llm._refused[0] -= llm.KEY_REST_S   # an hour on, it may have been topped up
    first.fail = None
    assert ask() == {"ok": 1} and first.asked == 2

    first.fail = second.fail = _status(401, "invalid x-api-key")   # revoked counts too
    with pytest.raises(llm.NoClaude):
        ask()
    assert "主人" in llm.unavailable("u1") and "充值" in llm.unavailable(store.OWNER)
    asked = first.asked + second.asked
    with pytest.raises(llm.NoClaude):   # and nothing is sent while both rest
        ask()
    assert first.asked + second.asked == asked


def test_a_bad_request_is_not_the_keys_fault(hosted, monkeypatch):
    hosted(key=True)
    first, second = _Claude(_status(400, "output_config.format.schema: invalid")), _Claude()
    monkeypatch.setattr(llm, "KEYS", [("ANTHROPIC_API_KEY", "a"), ("ANTHROPIC_API_KEY_FALLBACK", "b")])
    monkeypatch.setattr(llm, "_client", {0: first, 1: second})
    monkeypatch.setattr(llm, "_refused", {})
    with pytest.raises(llm.LLMError) as e:
        llm.run_api("p", "s", {"type": "object"}, "haiku", 60, 2)
    assert not isinstance(e.value, llm.NoClaude) and (first.asked, second.asked) == (1, 0) and not llm._refused


def test_a_billing_error_moves_to_the_fallback_and_a_batch_remembers_its_key_by_name(hosted, monkeypatch):
    hosted(key=True)
    first, second = _Claude(_status(402, "billing_error")), _Claude()
    monkeypatch.setattr(llm, "KEYS", [("ANTHROPIC_API_KEY", "a"), ("ANTHROPIC_API_KEY_FALLBACK", "b")])
    monkeypatch.setattr(llm, "_client", {0: first, 1: second})
    monkeypatch.setattr(llm, "_refused", {})
    assert llm.run_api("p", "s", {"type": "object"}, "haiku", 60, 2)["data"] == {"ok": 1}
    assert (first.asked, second.asked) == (1, 1)
    assert llm.key_named("ANTHROPIC_API_KEY_FALLBACK") == 1
    monkeypatch.setattr(llm, "KEYS", [("ANTHROPIC_API_KEY_FALLBACK", "b")])   # the first taken away: the index moves
    assert llm.key_named("ANTHROPIC_API_KEY_FALLBACK") == 0
    with pytest.raises(llm.LLMError):
        llm.key_named("ANTHROPIC_API_KEY")

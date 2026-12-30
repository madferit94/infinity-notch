import test from "node:test";
import assert from "node:assert/strict";
import { projectUsage, observe, watch, capability, options, meterClientOptions, meterHelperEnvironment } from "./paseo-meter.mjs";

const row = {
  id: "a1", cwd: "/tmp/MOCK", provider: "claude", status: "idle",
  runtimeInfo: { provider: "claude", sessionId: "c1" },
  lastUsage: { contextWindowUsedTokens: 80, contextWindowMaxTokens: 100, inputTokens: 9999 },
  title: "private", metadata: { prompt: "private" }
};
test("probe and watch authenticate only to the configured local Paseo port", () => {
  for (const args of [["a1", "7777"], ["--probe", "a1", "7777"]]) {
    const cfg = options(args);
    const env = { INOTCH_PASEO_PASSWORD: "테스트 비밀번호 !$" };
    const transport = meterClientOptions(cfg.port, env);
    assert.equal(transport.url, "ws://127.0.0.1:7777/ws");
    assert.equal(transport.password, env.INOTCH_PASEO_PASSWORD);
    assert.equal(transport.reconnect.enabled, false);
    assert.equal("password" in meterClientOptions(cfg.port, {}), false);
    assert.equal("password" in meterClientOptions(cfg.port, { INOTCH_PASEO_PASSWORD: "" }), false);
  }
  for (const port of ["6767", 0, 65536, 5.1]) assert.throws(() => meterClientOptions(port, {}), /invalid port/);
  for (const password of ["a\0b", "가".repeat(1400)]) {
    assert.throws(() => meterClientOptions(6767, { INOTCH_PASEO_PASSWORD: password }), /invalid credential/);
  }
});

test("native status helper never inherits the password or unrelated credentials", () => {
  const env = { INOTCH_PASEO_PASSWORD: "PRIVATE", PASEO_PASSWORD: "PRIVATE", EXAMPLE_KEY: "PRIVATE",
    INOTCH_SUPPORT: "/other", INOTCH_BRAIN: "/tmp/Brain", HOME: "/tmp/Home", PATH: "/usr/bin" };
  const child = meterHelperEnvironment("/tmp/Support", env);
  assert.deepEqual(child, { INOTCH_SUPPORT: "/tmp/Support", INOTCH_BRAIN: "/tmp/Brain",
    HOME: "/tmp/Home", PATH: "/usr/bin" });
  assert.doesNotMatch(JSON.stringify([child, capability(row, row.id), projectUsage(row, row.id)]), /PRIVATE/);
});
test("only sends the native identity and current window pair", () => {
  assert.deepEqual(projectUsage(row, "a1"), {
    provider: "claude", cwd: "/tmp/MOCK", sessionId: "c1", paseoId: "a1",
    contextWindowUsedTokens: 80, contextWindowMaxTokens: 100
  });
  for (const provider of ["codex", "antigravity-cli", "hermes"]) {
    const sample = projectUsage({ ...row, provider, runtimeInfo: { ...row.runtimeInfo, provider } }, "a1");
    assert.equal(sample.provider, provider.replace("-cli", ""));
  }
});
test("rejects conflicting identity, stale agent or missing native id", () => {
  for (const change of [{ id: "b" }, { runtimeInfo: null }, { provider: "codex" }, { archivedAt: 1 },
    { status: "closed" }, { cwd: "~" }, { runtimeInfo: { provider: "claude", sessionId: "../id" } }]) {
    assert.equal(projectUsage({ ...row, ...change }, "a1"), null);
  }
});
test("missing, invalid and cumulative usage never trigger a snap", () => {
  for (const lastUsage of [null, { inputTokens: 800 }, ...[101, -1, true, "4", 1.2].map(
    n => ({ contextWindowMaxTokens: 100, contextWindowUsedTokens: n }))]) {
    assert.equal(projectUsage({ ...row, lastUsage }, "a1").contextWindowUsedTokens, null);
  }
});
test("one update per change, explicit clearing, re-prime on session change", () => {
  const changed = observe("a1");
  assert.equal(changed(row), null);
  assert.equal(changed(row), null);
  assert.equal(changed({ ...row, lastUsage: null }).contextWindowUsedTokens, null);
  assert.equal(changed(row).contextWindowUsedTokens, 80);
  assert.deepEqual(changed({ ...row, runtimeInfo: { provider: "claude", sessionId: "c2" } }), {
    ...projectUsage(row, "a1"), contextWindowUsedTokens: null, contextWindowMaxTokens: null
  });
});
test("losing an identity retracts only the last live observation and re-primes", () => {
  for (const next of [null, { ...row, cwd: "/tmp/MOCK-other" }, { ...row, status: "archived" },
    { ...row, persistence: { provider: "claude", sessionId: "conflict" } }]) {
    const changed = observe("a1");
    assert.equal(changed(row), null);
    const high = { ...row, lastUsage: { ...row.lastUsage, contextWindowUsedTokens: 95 } };
    assert.equal(changed(high).contextWindowUsedTokens, 95);
    assert.deepEqual(changed(next), { ...projectUsage(high, "a1"), contextWindowUsedTokens: null, contextWindowMaxTokens: null });
    assert.equal(changed(next), null);
    assert.equal(changed(high), null);
    assert.equal(changed(row).contextWindowUsedTokens, 80);
  }
});
test("a baseline never grants permission to clear another reading", () => {
  const changed = observe("a1");
  assert.equal(changed(row), null);
  assert.equal(changed(null), null);
  for (const port of ["+6767", " 6767", "0x1A6F", "1e3", "1.5"]) assert.equal(options(["a1", port]), null);
});
test("Paseo internal helpers and unavailable providers retract stale values", () => {
  for (const state of [{ internal: true }, { providerUnavailable: true }]) {
    const changed = observe("a1");
    const gone = { ...row, ...state };
    assert.equal(projectUsage(gone, "a1"), null);
    assert.equal(changed(row), null);
    assert.equal(changed({ ...row, lastUsage: { ...row.lastUsage, contextWindowUsedTokens: 93 } }).contextWindowUsedTokens, 93);
    assert.equal(changed(gone).contextWindowUsedTokens, null);
    assert.equal(changed(row), null);
  }
});
test("polling uses only the requested ref and refresh, without resending a baseline", async () => {
  const stop = new AbortController(), emitted = [];
  let i = 0;
  const agent = { ...row, async refresh() {
    this.lastUsage = { ...row.lastUsage, contextWindowUsedTokens: [80, 80, 93][i++] };
    if (i > 3) throw Error("unexpected request");
    return { agent: this };
  }};
  await watch({ agents: { ref(id) { assert.equal(id, "a1"); return agent; } } }, "a1",
    sample => { emitted.push(sample); stop.abort(); }, stop.signal, 0);
  assert.deepEqual(emitted.map(x => x.contextWindowUsedTokens), [93]);
});
test("persistence fallback needs one native ID with no provider disagreement", () => {
  const persistence = { provider: "claude", sessionId: "other" };
  assert.equal(projectUsage({ ...row, persistence }, "a1"), null);
  assert.equal(projectUsage({ ...row, persistence: { ...persistence, provider: "codex" } }, "a1"), null);
  assert.equal(projectUsage({ ...row, persistence, runtimeInfo: null }, "a1").sessionId, "other");
  assert.equal(projectUsage({ ...row, persistence: row.runtimeInfo }, "a1").sessionId, "c1");
});
test("probe reports coverage without echoing private data", () => {
  const ok = capability(row, "a1");
  assert.match(ok, /수치 확인됨/);
  assert.doesNotMatch(ok, /a1|c1|MOCK|80|100|private/);
  assert.match(capability({ ...row, lastUsage: null }, "a1"), /수치 없음/);
  assert.match(capability(null, "a1"), /확인 불가/);
});
test("only explicitly named agents and a valid port are accepted", () => {
  assert.deepEqual(options(["--probe", "a1,a2,a3", "7777"]), { probe: true, ids: ["a1","a2","a3"], port: 7777 });
  assert.deepEqual(options(["a1"]), { probe: false, ids: ["a1"], port: 6767 });
  for (const args of [[], ["a1,a1"], ["a1,"], ["--probe"], ["a1", "0"], ["a1", "65536"],
    ["a1", "ws://elsewhere"], ["a1", "6767", "unexpected"], ["a,b,c,d,e,f,g,h,i"]]) {
    assert.equal(options(args), null);
  }
});
test("a missing agent clears the baseline instead of replaying an old value", async () => {
  const stop = new AbortController(), emitted = [], diagnostics = [];
  let tick = 0;
  const handle = { async refresh() {
    tick++;
    if (tick === 2) return null;
    if (tick === 5) stop.abort();
    return { agent: { ...row, lastUsage: { ...row.lastUsage, contextWindowUsedTokens: tick } } };
  }};
  await watch({ agents: { ref: () => handle } }, "a1", s => emitted.push(s), stop.signal, 0, s => diagnostics.push(s));
  assert.deepEqual(emitted.map(x => x.contextWindowUsedTokens), [4]);
  assert.equal(diagnostics.length, 3);
});

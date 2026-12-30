import test from "node:test";
import assert from "node:assert/strict";
import { projectUsage, observe, watch } from "./paseo-meter.mjs";

const row = {
  id: "a1", cwd: "/tmp/MOCK", provider: "claude", status: "idle",
  runtimeInfo: { provider: "claude", sessionId: "c1" },
  lastUsage: { contextWindowUsedTokens: 80, contextWindowMaxTokens: 100, inputTokens: 9999 },
  title: "private", metadata: { prompt: "private" }
};
test("only sends the native identity and current window pair", () => {
  assert.deepEqual(projectUsage(row, "a1"), {
    provider: "claude", cwd: "/tmp/MOCK", sessionId: "c1",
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
  assert.equal(changed({ ...row, runtimeInfo: { provider: "claude", sessionId: "c2" } }), null);
});
test("polling uses only the requested ref and refresh, without resending a baseline", async () => {
  const stop = new AbortController(), emitted = [];
  let i = 0;
  const agent = { ...row, async refresh() {
    this.lastUsage = { ...row.lastUsage, contextWindowUsedTokens: [80, 80, 93][i++] };
    if (i > 3) throw Error("unexpected request");
    return {};
  }};
  await watch({ agents: { ref(id) { assert.equal(id, "a1"); return agent; } } }, "a1",
    sample => { emitted.push(sample); stop.abort(); }, stop.signal, 0);
  assert.deepEqual(emitted.map(x => x.contextWindowUsedTokens), [93]);
});

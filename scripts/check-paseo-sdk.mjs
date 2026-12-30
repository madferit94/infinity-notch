// Optional integration check. Real public SDK, synthetic daemon, no socket, no local settings.
// Run from the checkout after installing the SDK in build/paseo-meter.
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";
import { join, resolve } from "node:path";
import { watch } from "./paseo-meter.mjs";

const packages = process.argv.slice(2);
if (packages.length === 0) packages.push("build/paseo-meter");
for (const folder of packages) {
  const installed = createRequire(join(resolve(folder), "package.json"));
  const { createPaseoApi } = await import(pathToFileURL(installed.resolve("@getpaseo/client")).href);
  const controller = new AbortController();
  let count = 0;
  const client = createPaseoApi({
    getLastServerInfoMessage: () => null,
    async fetchAgent({ agentId }) {
      assert.equal(agentId, "MOCK-1");
      assert.ok(++count <= 3, "the bridge missed an update from the SDK");
      return { agent: {
        id: agentId, status: "idle", provider: "codex", cwd: "/tmp/MOCK",
        runtimeInfo: { provider: "codex", sessionId: "native1" },
        lastUsage: { contextWindowUsedTokens: count < 3 ? 79 : 92, contextWindowMaxTokens: 100 },
        title: "PRIVATE", lastError: "PRIVATE", labels: { private: "PRIVATE" }
      }};
    }
  });
  try {
    const rows = [];
    await watch(client, "MOCK-1", sample => { rows.push(sample); controller.abort(); }, controller.signal, 0);
    assert.deepEqual(rows, [{
      provider: "codex", cwd: "/tmp/MOCK", sessionId: "native1", paseoId: "MOCK-1",
      contextWindowUsedTokens: 92, contextWindowMaxTokens: 100
    }]);
    assert.equal(count, 3);
    console.log("Paseo SDK agent.refresh → 1 projected update passed (MOCK daemon)");
  } finally { await client.dispose(); }
}

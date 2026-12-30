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
  const { createPaseoApi, createPaseoClient } = await import(pathToFileURL(installed.resolve("@getpaseo/client")).href);
  for (const provider of ["claude", "codex", "antigravity-cli", "hermes"]) await wireCheck(createPaseoClient, provider);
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

// Simulate only the local transport. The real SDK still negotiates a connection,
// validates inbound frames, and resolves the request ID before refresh() returns.
async function wireCheck(createPaseoClient, provider) {
  let receive, fetches = 0, handshakes = 0;
  const sendBack = message => queueMicrotask(() => receive(JSON.stringify({ type: "session", message }), false));
  const transportFactory = () => ({
    local: true,
    onOpen(fn) { queueMicrotask(fn); return () => {}; },
    onMessage(fn) { receive = fn; return () => {}; },
    onClose() { return () => {}; },
    onError() { return () => {}; },
    close() {},
    send(frame) {
      const incoming = JSON.parse(typeof frame === "string" ? frame : Buffer.from(frame).toString());
      if (incoming.type === "hello") {
        handshakes++;
        sendBack({ type: "status", payload: { status: "server_info", serverId: "MOCK-daemon", protocolVersion: 1 } });
        return;
      }
      const { message } = incoming;
      if (message?.type !== "fetch_agent_request") throw new Error("Unexpected SDK operation: " + (message?.type ?? incoming.type));
      assert.equal(message.agentId, "MOCK-A");
      assert.ok(++fetches <= 3);
      const agent = {
        id: "MOCK-A", provider, model: null, cwd: "/tmp/MOCK",
        title: "PRIVATE", status: "idle", currentModeId: null, availableModes: [], pendingPermissions: [],
        createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:01:00Z", lastUserMessageAt: null,
        persistence: { provider, sessionId: "MOCK-native" },
        runtimeInfo: { provider, sessionId: "MOCK-native" },
        capabilities: { supportsStreaming: true, supportsSessionPersistence: true, supportsDynamicModes: false,
          supportsMcpServers: true, supportsReasoningStream: false, supportsToolInvocations: false },
        lastUsage: { contextWindowUsedTokens: fetches === 1 ? 55 : 92, contextWindowMaxTokens: 100, inputTokens: 123456 },
        providerUnavailable: fetches === 3
      };
      sendBack({ type: "fetch_agent_response", payload: { requestId: message.requestId, agent, error: null } });
    }
  });
  const client = createPaseoClient({ url: "ws://127.0.0.1:0/ws", reconnect: { enabled: false },
                                      transportFactory, connectTimeoutMs: 1500, clientId: "MOCK-check" });
  const stop = new AbortController(), received = [];
  const timer = setTimeout(() => { stop.abort(); void client.close(); }, 4000);
  try {
    await client.connect();
    await watch(client, "MOCK-A", sample => {
      received.push(sample);
      if (received.length === 2) stop.abort();
    }, stop.signal, 0);
    assert.equal(handshakes, 1);
    assert.equal(fetches, 3);
    assert.deepEqual(received.map(r => r.contextWindowUsedTokens), [92, null]);
    assert.ok(received.every(r => r.sessionId === "MOCK-native" && r.provider === provider.replace("-cli", "") && r.paseoId === "MOCK-A"));
    assert.doesNotMatch(JSON.stringify(received), /PRIVATE|123456/);
    console.log(provider, "· Paseo SDK hello → refresh → reading → unavailable cleared (in-memory transport)");
  } finally {
    clearTimeout(timer);
    await client.close();
  }
}

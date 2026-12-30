// Exercise the production servers with the official MCP and Paseo clients.
// Only the Swift gate and daemon replies are synthetic. No model or socket.
import { test } from "node:test";
import assert from "node:assert/strict";
import { resolve } from "node:path";
import { loadMCP, loadModule, mcpServer, options, receiverRPC } from "./paseo-handoff.mjs";
import { fixture, selection } from "./handoff/fixtures.mjs";

// The caller may point to multiple isolated Paseo SDK installations (first
// directory must contain the MCP SDK). With no argument, use the Mac setup.
const dirs = process.argv.slice(2).map(path => resolve(path));
if (!dirs.length) dirs.push(resolve("build/paseo-handoff"));
const api = await loadMCP(dirs[0]);
const { Client } = await loadModule("@modelcontextprotocol/sdk/client/index.js", dirs[0]);
const { InMemoryTransport } = await loadModule("@modelcontextprotocol/sdk/inMemory.js", dirs[0]);

async function peer(t, ctx, config) {
  const [left, right] = InMemoryTransport.createLinkedPair();
  const client = new Client({ name: "MOCK-" + config.role, version: "1" });
  let server;
  if (config.role === "receiver") {
    const reply = receiverRPC(config, () => ctx);
    left.onmessage = message => {
      const response = reply(message);
      if (response) return left.send(response);
    };
    await left.start();
    server = left;
  } else {
    server = mcpServer(api, ctx, config);
    await server.connect(left);
  }
  await client.connect(right);
  t.after(async () => { await client.close(); await server.close(); });
  return {
    async list() { return (await client.listTools()).tools; },
    async call(name, args, expectError = false) {
      const r = await client.callTool({ name, arguments: args });
      assert.equal(Boolean(r.isError), expectError, r.content[0].text);
      if (expectError) return r.content[0].text;
      return JSON.parse(r.content[0].text);
    }
  };
}

function loopback(ctx, modern, incoming) {
  let receive;
  const reply = message => queueMicrotask(() => receive(JSON.stringify({ type: "session", message }), false));
  return {
    local: true,
    onOpen(fn) { queueMicrotask(fn); return () => {}; },
    onMessage(fn) { receive = fn; return () => {}; },
    onError() { return () => {}; },
    onClose() { return () => {}; },
    close() {},
    send(frame) {
      const item = JSON.parse(typeof frame === "string" ? frame : Buffer.from(frame).toString());
      if (item.type === "hello") {
        return reply({ type: "status", payload: { status: "server_info", serverId: "MOCK-daemon",
          protocolVersion: 1, features: { creationLifecycle: modern, agentRequestReceipts: true } } });
      }
      const { message } = item;
      if (message.type === "list_provider_models_request") {
        assert.equal(message.provider, "codex");
        assert.equal(message.cwd, ctx.root);
        ctx.probes++;
        return reply({ type: "list_provider_models_response", payload: {
          requestId: message.requestId, provider: "codex", fetchedAt: new Date().toISOString(),
          models: [{ provider: "codex", id: ctx.model, label: "MOCK", isSelectable: ctx.probes > 1 }]
        } });
      }
      incoming.push(message);
      const agent = {
        id: "MOCK-visible-codex", provider: "codex", model: ctx.model, cwd: ctx.root, status: "running",
        title: message.config?.title ?? null, currentModeId: "auto", availableModes: [], pendingPermissions: [],
        createdAt: "2026-01-01T00:00:00Z", updatedAt: "2026-01-01T00:01:00Z", lastUserMessageAt: null,
        persistence: null, capabilities: { supportsStreaming: true, supportsSessionPersistence: true,
          supportsDynamicModes: true, supportsMcpServers: true, supportsReasoningStream: true, supportsToolInvocations: true }
      };
      if (message.type === "agent.create.request") {
        reply({ type: "agent.create.response", payload: { requestId: message.requestId, agent, error: null } });
      } else if (message.type === "create_agent_request") {
        reply({ type: "status", payload: { status: "agent_created", requestId: message.requestId, agentId: agent.id, agent } });
      } else if (message.type === "fetch_agent_request") {
        assert.equal(message.agentId, agent.id);
        reply({ type: "fetch_agent_response", payload: { requestId: message.requestId, agent, error: null } });
      } else { throw new Error("Unexpected RPC: " + message.type); }
    }
  };
}

for (const [index, dir] of dirs.entries()) {
  const { createPaseoClient } = await loadModule("@getpaseo/client", dir);
  for (const modern of [true, false]) {
    test("SDK " + (index + 1) + " · " + (modern ? "creationLifecycle" : "legacy") +
      " · Hermes tools → create with first prompt → isolated Codex → evidence ACK", async t => {
      const ctx = fixture(t);
      const sent = [];
      ctx.createTimeout = 2500;
      ctx.probes = 0;
      ctx.client = async () => createPaseoClient({ url: "ws://127.0.0.1:0/ws", clientId: "MOCK-coordinator",
        reconnect: { enabled: false }, connectTimeoutMs: 1500, transportFactory: () => loopback(ctx, modern, sent) });
      const hermes = await peer(t, ctx, options(["serve", ctx.model]));
      const tools = await hermes.list();
      assert.deepEqual(tools.map(x => x.name), ["paseo_dispatch_codex", "paseo_codex_status"]);
      assert.equal(tools[0].annotations.readOnlyHint, false);
      assert.equal(tools[1].annotations.readOnlyHint, true);
      assert.deepEqual(await hermes.call("paseo_dispatch_codex", selection),
        { state: "not_started", reason: "codex_unavailable" });
      assert.equal(sent.length, 0);
      const result = await hermes.call("paseo_dispatch_codex", selection);
      assert.equal(ctx.probes, 2);
      assert.equal(sent.length, 1);
      const [request] = sent;
      assert.equal(request.type, modern ? "agent.create.request" : "create_agent_request");
      assert.equal(request.config.cwd, ctx.root);
      assert.equal(request.config.provider, "codex");
      assert.equal(request.config.model, ctx.model);
      assert.equal(request.config.modeId, "auto");
      assert.equal(request.config.toolPolicy, undefined);
      if (modern) assert.equal(request.idempotencyKey, result.reference);
      assert.match(request.initialPrompt, /notch_receive_handoff/);
      assert.doesNotMatch(JSON.stringify(request), /PRIVATE|full-access/);
      assert.equal(result.state, "created");
      const server = request.config.mcpServers.inotch_receiver;
      assert.equal(server.type, "stdio");
      assert.equal(server.command, ctx.node);
      const config = options(server.args.slice(1));
      config.selection = JSON.parse(server.env.INOTCH_SELECTION);
      const codex = await peer(t, { ...ctx, client() { throw new Error("never create a grandchild"); } }, config);
      assert.deepEqual((await codex.list()).map(x => x.name), ["notch_receive_handoff", "notch_acknowledge_handoff"]);
      assert.equal(await codex.call("paseo_dispatch_codex", selection, true), "tool_unavailable");
      const { reference } = result;
      const packet = await codex.call("notch_receive_handoff", {});
      assert.match(packet.task.title, /PRIVATE-TASK/);
      assert.equal((await hermes.call("paseo_codex_status", { reference })).state, "read");
      assert.equal((await codex.call("notch_acknowledge_handoff", packet.acknowledgement)).state, "acknowledged");
      assert.equal((await hermes.call("paseo_codex_status", { reference })).state, "acknowledged");
      assert.equal((await hermes.call("paseo_dispatch_codex", selection)).duplicate, true);
      assert.equal(sent.length, 1);
      const live = await hermes.call("paseo_codex_status", { reference, include_agent_state: true });
      assert.equal(live.state, "acknowledged");
      assert.equal(live.agent_state, "running");
      assert.equal(sent.length, 2);
      assert.equal(sent[1].type, "fetch_agent_request");
      ctx.deny();
      assert.equal(await hermes.call("paseo_codex_status", { reference, include_agent_state: true }, true), "denied");
      assert.equal(sent.length, 2);
    });
  }
}

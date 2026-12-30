// Optional real Codex app-server smoke test. No turn/start, account or model.
// Only the synthetic fixture can enter this test receiver, never production data.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { once } from "node:events";
import { mkdirSync, realpathSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { dispatch, dispatchStatus } from "./handoff/dispatch.mjs";
import { fixture, example, selection } from "./handoff/fixtures.mjs";
import { loadModule, options, receiverRPC } from "./paseo-handoff.mjs";
import { serveLines } from "./handoff/receiver.mjs";

const script = fileURLToPath(import.meta.url);
const libraries = resolve(process.argv[2] || "build/paseo-handoff");

async function syntheticReceiver() {
  const config = options(process.argv.slice(2));
  config.selection = JSON.parse(process.env.INOTCH_SELECTION);
  assert.deepEqual(config.selection, selection);
  const root = realpathSync(process.cwd());
  const parent = dirname(root);
  assert.equal(dirname(parent), realpathSync(tmpdir()));
  assert.ok(basename(parent).startsWith("notch-handoff-"));
  assert.equal(root, join(parent, "MOCK's Project"));
  const support = join(parent, "Support"), brain = join(parent, "Brain");
  assert.equal(process.env.INOTCH_SUPPORT, support);
  assert.equal(process.env.INOTCH_BRAIN, brain);
  const ctx = { root, support, brain, project: selection.project, check: example };
  await serveLines(receiverRPC(config, () => ctx));
}

async function appServer(ctx) {
  const home = join(dirname(ctx.root), "EmptyHome");
  mkdirSync(home, { mode: 0o700 });
  // Local, deliberately non-serving provider. Never inherit API keys or an account.
  writeFileSync(join(home, "config.toml"), [
    'model_provider = "notch_test"', 'model = "mock-model"', '[analytics]', 'enabled = false',
    '[model_providers.notch_test]', 'name = "Notch test"', 'base_url = "http://127.0.0.1:1/v1"',
    'wire_api = "responses"'
  ].join("\n"), { flag: "wx" });
  const env = { CODEX_HOME: home, HOME: home, USERPROFILE: home, PATH: process.env.PATH, RUST_LOG: "error" };
  for (const name of ["SystemRoot", "WINDIR", "TMP", "TMPDIR", "TEMP", "PATHEXT", "COMSPEC"])
    if (process.env[name]) env[name] = process.env[name];
  const child = spawn("codex", ["app-server", "--listen", "stdio://"], {
    cwd: ctx.root, env, stdio: "pipe", windowsHide: true
  });
  const pending = new Map();
  let next = 1;
  child.stderr.resume(); // Never copy process logs to the journal.
  function end() {
    for (const { reject } of pending.values()) reject(new Error("Codex closed before replying"));
    pending.clear();
  }
  child.on("error", end);
  child.on("exit", end);
  const send = data => child.stdin.write(JSON.stringify(data) + "\n");
  child.stdin.on("error", end);
  createInterface({ input: child.stdout }).on("line", line => {
    const item = JSON.parse(line);
    if (item.method) {
      if (item.id != null) send({ id: item.id, error: { code: -32601, message: "No interactive actions in this test" } });
      return;
    }
    const waiter = pending.get(item.id);
    if (!waiter) return;
    pending.delete(item.id);
    if (item.error) waiter.reject(new Error(String(item.error.code) + " " + item.error.message.slice(0, 190)));
    else waiter.resolve(item.result);
  });
  function rpc(method, params) {
    const id = next++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { pending.delete(id); reject(new Error(method + " timeout")); }, 20000);
      pending.set(id, { resolve, reject });
      send({ id, method, params });
      timer.unref();
    });
  }
  ctx.beforeCleanup = async () => {
    if (child.exitCode === null && child.pid) {
      const exited = once(child, "exit");
      child.stdin.end();
      const timeout = setTimeout(() => child.kill(), 2500);
      try { await exited; } finally { clearTimeout(timeout); }
    }
  };
  await rpc("initialize", { clientInfo: { name: "notch_mock", title: "Notch test", version: "1.0" },
                              capabilities: { experimentalApi: true } });
  send({ method: "initialized" });
  return rpc;
}

if (process.argv[2] === "receive") {
  await syntheticReceiver();
} else {
  test("installed Codex: ephemeral thread loads the receiver and calls both MCP tools without a model turn", async t => {
    const ctx = fixture(t);
    ctx.script = script;
    const rpc = await appServer(ctx);
    const { createPaseoApi } = await loadModule("@getpaseo/client", libraries);
    let threadId, startError;
    const sdk = createPaseoApi({
      getLastServerInfoMessage: () => null,
      async createAgent({ config, initialPrompt }) {
        try {
          assert.equal(config.provider, "codex");
          assert.match(initialPrompt, /notch_receive_handoff/);
          const { command, args, env } = config.mcpServers.inotch_receiver;
          // Mirror the stdio translation used by Paseo's Codex app-server adapter.
          // Do not start a turn. Exercise the model's two intended tool calls directly.
          const thread = await rpc("thread/start", {
            cwd: config.cwd, ephemeral: true, model: config.model, approvalPolicy: "on-request",
            sandbox: "read-only", config: {
              "mcp_servers.inotch_receiver": { command, args, env }
            }
          });
          threadId = thread.thread.id;
          return { id: "MOCK-visible", provider: "codex", status: "idle", cwd: config.cwd };
        } catch (e) { startError = e; throw e; }
      }
    });
    ctx.client = async () => ({ providers: { listModels: async () => ({ provider: "codex", models: [{ provider: "codex", id: "mock-model" }] }) },
        agents: sdk.agents, async connect() {}, close: () => sdk.dispose() });
    const created = await dispatch(ctx, selection);
    if (startError) throw startError;
    assert.equal(created.state, "created");
    const { reference } = created;
    const status = () => dispatchStatus(ctx, { reference }).state;
    const tools = await rpc("mcpServerStatus/list", { threadId, serverName: "inotch_receiver" });
    const entry = tools.data.find(row => row.name === "inotch_receiver");
    assert.ok(entry, "Codex did not attach the thread-scoped receiver");
    assert.deepEqual(Object.keys(entry.tools).sort(), ["notch_acknowledge_handoff", "notch_receive_handoff"]);
    async function call(tool, args) {
      const response = await rpc("mcpServer/tool/call", { threadId, server: "inotch_receiver", tool, arguments: args });
      assert.ok(!response.isError, tool + " failed");
      return JSON.parse(response.content[0].text);
    }
    const packet = await call("notch_receive_handoff", {});
    assert.equal(packet.task.topic, "meter");
    assert.equal(status(), "read");
    await call("notch_acknowledge_handoff", packet.acknowledgement);
    assert.equal(status(), "acknowledged");
  });
}

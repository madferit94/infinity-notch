// node scripts/check-handoff-race.mjs. Use separate Node processes and one
// private, temporary support folder. No Paseo server, user profile or model.
import assert from "node:assert/strict";
import { fork } from "node:child_process";
import { once } from "node:events";
import { join } from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { dispatch, recipient } from "./handoff/dispatch.mjs";
import { example, fixture, selection } from "./handoff/fixtures.mjs";

const pair = { ...selection, decision_keys: ["storage", "ui"] };
const reversed = { ...selection, decision_keys: ["ui", "storage"] };

if (process.send && process.argv[2] === "contender") {
  const [, , , root, support, brain, order] = process.argv;
  let creates = 0;
  const context = {
    root, support, brain, project: selection.project, node: process.execPath,
    model: "mock-model", script: join(support, "mock.mjs"), connectTimeout: 25000,
    scope() {}, check: example,
    async client() {
      return {
        async connect() {
          // Reach the same point after the initial lookup in every process.
          const start = once(process, "message");
          process.send("ready");
          await start;
        },
        async close() {},
        providers: { listModels: async () => ({ provider: "codex", models: [{ provider: "codex", id: "mock-model" }] }) },
        agents: {
          async create(request) {
            creates++;
            const env = request.config.mcpServers.inotch_receiver.env;
            assert.deepEqual(JSON.parse(env.INOTCH_SELECTION), pair);
            assert.doesNotMatch(JSON.stringify(request), /PRIVATE|INOTCH_PASEO_PASSWORD/);
            const id = "test-" + process.pid;
            return { id, current: () => ({ id, provider: "codex", cwd: root, status: "running" }) };
          }
        }
      };
    }
  };
  const result = await dispatch(context, order === "reverse" ? reversed : pair);
  process.send({ creates, result });
  process.disconnect();
} else {
  test("12 concurrent processes, both decision orders, one creation and one receipt", async t => {
    const ctx = fixture(t);
    const workers = [], responses = [];
    const env = Object.fromEntries(["SystemRoot", "WINDIR", "PATH", "TEMP", "TMP", "TMPDIR"]
      .filter(key => process.env[key]).map(key => [key, process.env[key]]));
    const stop = () => {
      for (const worker of workers) {
        if (worker.exitCode === null && worker.signalCode === null) worker.kill();
      }
    };
    const limit = setTimeout(stop, 30000);
    const exits = [];
    try {
      let ready = 0;
      for (let index = 0; index < 12; index++) {
        const args = ["contender", ctx.root, ctx.support, ctx.brain, index % 2 ? "reverse" : "forward"];
        const child = fork(fileURLToPath(import.meta.url), args,
          { env, execArgv: [], stdio: ["ignore", "ignore", "inherit", "ipc"] });
        workers.push(child);
        exits.push(once(child, "close"));
        child.on("message", message => {
          if (message !== "ready") responses.push(message);
          else if (++ready === 12) {
            for (const worker of workers) worker.send("start");
          }
        });
      }
      for (const [code] of await Promise.all(exits)) assert.equal(code, 0);
      assert.equal(ready, 12);
      assert.equal(responses.length, 12);
      assert.equal(responses.reduce((total, r) => total + r.creates, 0), 1);
      assert.equal(responses.filter(r => r.result.duplicate).length, 11);
      const refs = new Set(responses.map(r => r.result.reference));
      assert.equal(refs.size, 1);
      // A racing process can see the reservation before its hash marker.
      // Recheck the committed result in a new coordinator after all exits.
      const receiver = recipient(ctx, responses[0].result.reference, reversed);
      receiver.acknowledge(receiver.read({}).acknowledgement);
      for (const request of [pair, reversed, { ...pair, decision_keys: ["storage"] }]) {
        const replay = await dispatch(ctx, request);
        assert.ok(replay.duplicate && refs.has(replay.reference));
        assert.equal(replay.state, "acknowledged");
        assert.equal(replay.selection_matches, request.decision_keys.length === 2);
      }
      assert.equal(ctx.calls.length, 0);
    } finally {
      clearTimeout(limit);
      stop();
      await Promise.allSettled(exits);
    }
  });
}

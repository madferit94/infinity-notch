import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, readdirSync, realpathSync, renameSync } from "node:fs";
import { join } from "node:path";
import { PassThrough, Readable } from "node:stream";
import { dispatch, dispatchStatus, HandoffError, recipient, selectionOf, waitForReceipt } from "./handoff/dispatch.mjs";
import { codexModels, options, hermesSettings, localContext, receiverRPC } from "./paseo-handoff.mjs";
import { serveLines } from "./handoff/receiver.mjs";
import { example, fixture, selection } from "./handoff/fixtures.mjs";

test("one visible Codex and initial instruction, with no free text or parent role in the request", async t => {
  const ctx = fixture(t);
  const result = await dispatch(ctx, selection);
  assert.equal(result.state, "created");
  assert.equal(result.duplicate, false);
  assert.equal(ctx.calls.length, 1);
  const [request] = ctx.calls;
  assert.equal(request.cwd, ctx.root);
  assert.equal(request.title, result.session_title);
  assert.equal(request.idempotencyKey, result.reference);
  assert.equal(request.config.provider, "codex/mock-model");
  assert.equal(request.config.modeId, "auto");
  assert.equal(request.config.toolPolicy, undefined);
  assert.equal(request.background, undefined);
  assert.equal(request.parent, undefined);
  assert.match(request.prompt, /notch_receive_handoff/);
  assert.doesNotMatch(JSON.stringify(request), /PRIVATE|full-access|serve"|paseo_dispatch_codex/);
  const server = request.config.mcpServers.inotch_receiver;
  assert.equal(server.command, process.execPath);
  assert.deepEqual(server.args, [ctx.script, "receive", result.reference]);
  assert.deepEqual(JSON.parse(server.env.INOTCH_SELECTION), selection);
  assert.doesNotMatch(JSON.stringify(result), /PRIVATE|MOCK-agent|meter/);
});

test("read and acknowledge require a current verified packet and matching evidence", async t => {
  const ctx = fixture(t);
  const { reference } = await dispatch(ctx, selection);
  const codex = recipient(ctx, reference, selection);
  const status = () => dispatchStatus(ctx, { reference }).state;
  assert.equal(status(), "created");
  assert.throws(() => codex.acknowledge({ ...selection, source_ids: [] }), /invalid_arguments/);
  const expected = { snapshot: selection.snapshot, task_key: "meter", source_ids: ["d_111", "d_decision0"] };
  assert.throws(() => codex.acknowledge(expected), /evidence_mismatch/);
  assert.throws(() => codex.read({ task_key: "other" }), /invalid_arguments/);
  const reply = codex.read({});
  assert.deepEqual(reply.acknowledgement, expected);
  assert.equal(status(), "read");
  assert.throws(() => codex.acknowledge({ ...expected, source_ids: ["d_111"] }), /evidence_mismatch/);
  assert.equal(codex.acknowledge(expected).state, "acknowledged");
  assert.equal(status(), "acknowledged");
  assert.equal(codex.acknowledge(expected).state, "acknowledged");
  assert.equal((await dispatch(ctx, selection)).duplicate, true);
  assert.equal(ctx.calls.length, 1);
  const files = readdirSync(ctx.support, { recursive: true }).join(" ");
  assert.doesNotMatch(files, /PRIVATE|meter|store|d_111|MOCK-agent|p_12345678/);
});

test("race across Hermes calls and a later unrelated snapshot cannot create a duplicate", async t => {
  const ctx = fixture(t);
  const results = await Promise.all(Array.from({ length: 24 }, () => dispatch(ctx, selection)));
  assert.equal(ctx.calls.length, 1);
  assert.equal(results.filter(r => !r.duplicate).length, 1);
  assert.ok(results.every(r => r.selection_matches));
  const newer = { ...selection, snapshot: "s_aaaaaaaaaaaaaaaa", decision_keys: [] };
  const duplicate = await dispatch(ctx, newer);
  assert.equal(duplicate.duplicate, true);
  assert.equal(duplicate.selection_matches, false);
  assert.equal((await dispatch(ctx, { ...selection, decision_keys: [] })).selection_matches, false);
  assert.throws(() => recipient(ctx, results[0].reference, newer).read({}), /receipt_mismatch/);
  assert.equal(ctx.calls.length, 1);
  ctx.check = args => {
    const packet = example(args);
    packet.task.src = ["d_new_explicit_user_task"];
    return packet;
  };
  assert.equal((await dispatch(ctx, newer)).duplicate, false);
  assert.equal(ctx.calls.length, 2);
});

test("decision order is immaterial, including pre-upgrade receipts and recipients", async t => {
  const ctx = fixture(t);
  Object.assign(ctx, { root: "/tmp/MOCK Project", brain: "/tmp/Brain", project: "p_1e667d88" });
  const input = { ...selection, project: ctx.project, decision_keys: ["ui", "storage"] };
  const ordered = { ...input, decision_keys: ["storage", "ui"] };
  const result = await dispatch(ctx, input);
  assert.deepEqual(input.decision_keys, ["ui", "storage"]);
  const sent = JSON.parse(ctx.calls[0].config.mcpServers.inotch_receiver.env.INOTCH_SELECTION);
  assert.deepEqual(sent, ordered);
  const dir = join(ctx.support, "paseo-handoffs-v1", "0b4dee52081f0cb0b2e2af72044baee2b052d0ddeb0a2ee52ff616cc6c13ccec",
    result.reference);
  const canonical = "896176b1cb13a37b0872b5cc7c9a589d44c9fe80f3d2d0e8fd8e28aaecc88551";
  const legacy = "df1db8d7b2ddb65d4041b33b536b54d1546ae43253a2d5c1b0b54f32f83444f4";
  for (const old of [false, true]) {
    if (old) renameSync(join(dir, canonical), join(dir, legacy));
    for (const request of [input, ordered]) {
      const reply = await dispatch(ctx, request);
      assert.ok(reply.duplicate && reply.selection_matches);
      const worker = recipient(ctx, result.reference, request);
      const evidence = worker.read({}).acknowledgement;
      assert.equal(worker.acknowledge(evidence).state, "acknowledged");
    }
    for (const patch of [{ decision_keys: [] }, { decision_keys: ["storage"] },
        { decision_keys: ["ui", "other"] }, { snapshot: "s_aaaaaaaaaaaaaaaa" }]) {
      const changed = { ...input, ...patch };
      const duplicate = await dispatch(ctx, changed);
      assert.ok(duplicate.duplicate && !duplicate.selection_matches);
      assert.throws(() => recipient(ctx, result.reference, changed).read({}), /receipt_mismatch/);
    }
  }
  assert.equal(ctx.calls.length, 1);
});

test("a late ACK is observable through the original receipt without another launch", async t => {
  const ctx = fixture(t);
  const { reference } = await dispatch(ctx, selection);
  const worker = recipient(ctx, reference, selection);
  const { acknowledgement } = worker.read({});
  const early = await waitForReceipt(ctx, { reference, wait_seconds: 0 });
  assert.equal(early.state, "read");
  ctx.client = () => { throw new Error("a local receipt update must not connect to Paseo"); };
  worker.acknowledge(acknowledgement);
  const later = await waitForReceipt(ctx, { reference });
  assert.equal(later.state, "acknowledged");
  assert.equal(early.session_title, later.session_title);
  assert.equal(ctx.calls.length, 1);
});

test("no startup, prompt injection, permission override or path supplied through tool arguments", async t => {
  const ctx = fixture(t);
  for (const patch of [{ task_key: "../" }, { task_key: "meter\n" }, { task_key: "" }, { decision_keys: null },
    { decision_keys: ["a", "a"] }, { decision_keys: ["a", "b", "c"] }, { decision_keys: ["--bad"] },
    { snapshot: "latest" }, { project: "p_99999999" }, { model: "other" }, { command: "run" },
    { prompt: "text" }, { modeId: "full-access" }, { port: 80 }, { cwd: "/" }, { toolPolicy: {} }]) {
    await assert.rejects(dispatch(ctx, { ...selection, ...patch }), HandoffError);
  }
  assert.equal(ctx.calls.length, 0);
  assert.throws(() => dispatchStatus(ctx, { reference: "../../tmp" }), /invalid_arguments/);
  assert.throws(() => dispatchStatus(ctx, { reference: "0".repeat(64) }), /receipt_missing/);
  assert.deepEqual(selectionOf({ ...selection, decision_keys: undefined }).decision_keys, []);
});

test("agent suggestions, mock, missing evidence, closed tasks and pending decisions never create Codex", async t => {
  const ctx = fixture(t);
  for (const mutate of [
    p => { p.mock = true; }, p => { p.state = "no_snapshot"; }, p => { p.task.state = "done_claimed"; },
    p => { p.task.state = "done"; }, p => { p.task.pendingReason = "agent_claim"; },
    p => { p.task.src = []; }, p => { p.decisions[0].state = "pending"; },
    p => { p.decisions[0].mock = true; }, p => { p.decisions[0].topic = "other"; }
  ]) {
    ctx.check = args => { const p = example(args); mutate(p); return p; };
    await assert.rejects(dispatch(ctx, selection), HandoffError);
  }
  assert.equal(ctx.calls.length, 0);
});

test("a revocation during connect or between receipt and acknowledgement wins", async t => {
  const ctx = fixture(t);
  const client = await ctx.client();
  const close = [], originalScope = ctx.scope;
  client.connect = async () => ctx.deny();
  client.close = async () => close.push(true);
  ctx.client = async () => client;
  await assert.rejects(dispatch(ctx, selection), /denied/);
  assert.equal(close.length, 1);
  assert.equal(ctx.calls.length, 0);
  ctx.scope = originalScope;
  client.connect = async () => {};
  const { reference } = await dispatch(ctx, selection);
  const codex = recipient(ctx, reference, selection);
  const reply = codex.read({});
  ctx.deny();
  assert.throws(() => codex.acknowledge(reply.acknowledgement), /denied/);
  assert.throws(() => codex.read({}), /denied/);
  assert.throws(() => dispatchStatus(ctx, { reference }), /denied/);
  await assert.rejects(dispatch(ctx, selection), /denied/);
  assert.equal(ctx.calls.length, 1);
});

test("a later completion blocks the receiver even after creation succeeded", async t => {
  const ctx = fixture(t);
  const { reference } = await dispatch(ctx, selection);
  const codex = recipient(ctx, reference, selection);
  ctx.check = () => { throw new HandoffError("stale_snapshot"); };
  assert.throws(() => codex.read({}), /stale_snapshot/);
  assert.equal(dispatchStatus(ctx, { reference }).state, "created");
});

test("connection failure is retryable, an ambiguous create is not retried", async t => {
  const ctx = fixture(t);
  const client = await ctx.client();
  ctx.client = async () => client;
  client.connect = async () => { throw new Error("private"); };
  await assert.rejects(dispatch(ctx, selection), /paseo_unavailable/);
  assert.deepEqual(readdirSync(ctx.support), []);
  client.connect = async () => {};
  client.agents.create = async request => { ctx.calls.push(request); throw new Error("private"); };
  const result = await dispatch(ctx, selection);
  assert.equal(result.state, "uncertain");
  assert.equal((await dispatch(ctx, selection)).duplicate, true);
  assert.equal(ctx.calls.length, 1);
});

test("cancel before creation, timeout after creation request, and late receipt", async t => {
  const ctx = fixture(t);
  const cancelled = AbortSignal.abort();
  await assert.rejects(dispatch(ctx, selection, cancelled), /cancelled/);
  const client = await ctx.client();
  ctx.client = async () => client;
  ctx.createTimeout = 15;
  client.agents.create = () => new Promise(() => {});
  const result = await dispatch(ctx, selection);
  assert.equal(result.state, "uncertain");
  const codex = recipient(ctx, result.reference, selection);
  assert.equal(codex.acknowledge(codex.read({}).acknowledgement).state, "acknowledged");
});

test("wrong daemon response cannot be presented as a confirmed Codex creation", async t => {
  const ctx = fixture(t);
  const client = await ctx.client();
  ctx.client = async () => client;
  client.agents.create = async () => ({ id: "bad", current: () => ({ id: "bad", cwd: ctx.root, provider: "claude" }) });
  assert.equal((await dispatch(ctx, selection)).state, "uncertain");
});

test("profile generation pins one root, model and local port without invoking the daemon", t => {
  const ctx = fixture(t);
  const env = { INOTCH_SUPPORT: ctx.support, INOTCH_BRAIN: ctx.brain, PRIVATE_KEY: "private",
    INOTCH_PASEO_PASSWORD: "never-in-setup" };
  const helper = join(ctx.support, "bin/inotch");
  const invoke = (executable, args, options) => {
    assert.equal(executable, helper);
    assert.equal(options.env.PRIVATE_KEY, undefined);
    assert.equal(options.env.INOTCH_PASEO_PASSWORD, undefined);
    assert.ok([ctx.root, ctx.brain].includes(options.cwd));
    const body = args[1] === "hermes" ? { mcp_servers: { infinity_notch: {
      command: helper, args: ["mcp", "--expect-project", ctx.project] } } } :
      { root: ctx.root, project: ctx.project, packet: args[1] === "dispatch-check" ? example(JSON.parse(options.input)) : undefined };
    return { status: 0, stdout: JSON.stringify(body) };
  };
  const config = options(["setup", "codex/mock-model", "7777"]);
  const actual = localContext(config, env, ctx.root, invoke);
  const profile = hermesSettings(actual).mcp_servers;
  assert.doesNotMatch(JSON.stringify(profile), /never-in-setup/);
  assert.deepEqual(Object.keys(profile), ["infinity_notch", "infinity_paseo"]);
  assert.deepEqual(profile.infinity_paseo.args.slice(1), ["serve", "mock-model", "7777"]);
  assert.deepEqual(profile.infinity_paseo.tools.include, ["paseo_dispatch_codex", "paseo_codex_status"]);
  assert.equal(profile.infinity_paseo.env.INOTCH_EXPECT_PROJECT, ctx.project);
  assert.deepEqual(actual.check(selection), example());
  assert.throws(() => localContext(config, env, ctx.brain, invoke), /project_mismatch/);
  // The app may name the same folder with another spelling (/tmp for /private/tmp, a
  // Korean name composed or decomposed). The receipts then use the app's spelling.
  const korean = join(ctx.root, "한글 폴더".normalize("NFD"));
  mkdirSync(korean);
  const alias = join(ctx.root, "한글 폴더".normalize("NFC"));
  const spelled = (executable, args, options) => {
    const reply = JSON.parse(invoke(executable, args, { ...options, cwd: ctx.root }).stdout);
    return { status: 0, stdout: JSON.stringify(args[1] === "hermes" ? reply : { ...reply, root: alias }) };
  };
  let listed = true;
  try { listed = realpathSync(alias).normalize("NFC") === realpathSync(korean).normalize("NFC"); } catch { listed = false; }
  if (listed) {
    const other = localContext(config, env, korean, spelled);
    assert.equal(other.root, alias);
    assert.deepEqual(other.check(selection), example());
  }
  const elsewhere = (executable, args, options) =>
    ({ status: 0, stdout: JSON.stringify({ root: ctx.brain, project: ctx.project }) });
  assert.throws(() => localContext(config, env, korean, elsewhere), /project_mismatch/);
  assert.throws(() => localContext(options(["serve", "mock"]), { ...env, INOTCH_EXPECT_PROJECT: "p_00000000" },
    ctx.root, invoke), /project_mismatch/);
});

test("unsupported roles, providers, shell text and remote addresses are rejected", () => {
  for (const argv of [[], ["setup"], ["setup", "claude/other"], ["serve", "mock;echo"], ["setup", "mock", "65536"],
    ["serve", "mock", "0"], ["setup", "mock", "remote:6767"], ["receive", "not-a-receipt"], ["send", "x"]])
    assert.throws(() => options(argv), /invalid_arguments/);
});

test("status waits locally for ACK, never launches or reports a revoked receipt", async t => {
  const ctx = fixture(t);
  const { reference } = await dispatch(ctx, selection);
  const codex = recipient(ctx, reference, selection);
  const args = { reference, wait_seconds: 2 };
  assert.deepEqual(options(["status", reference]), { setup: true, ref: reference });
  assert.throws(() => options(["status", "not/a/path"]), /invalid_arguments/);
  for (const seconds of [-1, 0.5, 26, "5", null])
    await assert.rejects(waitForReceipt(ctx, { reference, wait_seconds: seconds }), /invalid_arguments/);
  const stop = new AbortController();
  const cancelled = waitForReceipt(ctx, args, stop.signal);
  stop.abort();
  await assert.rejects(cancelled, /cancelled/);
  const result = waitForReceipt(ctx, args);
  const proof = codex.read({}).acknowledgement;
  assert.equal((await waitForReceipt(ctx, { reference })).state, "read");
  const other = { ...ctx };
  const revoked = waitForReceipt(other, args);
  codex.acknowledge(proof);
  other.deny();
  const denied = assert.rejects(revoked, /denied/);
  assert.equal((await result).state, "acknowledged");
  await denied;
  assert.equal((await waitForReceipt(ctx, args)).state, "acknowledged");
  assert.equal(ctx.calls.length, 1);
});

test("approval is separate from ACK and only this coordinator's one session can be inspected", async t => {
  const ctx = fixture(t);
  const { reference } = await dispatch(ctx, selection);
  const receiver = recipient(ctx, reference, selection);
  receiver.acknowledge(receiver.read({}).acknowledgement);
  let reads = 0, closed = 0;
  const agent = { id: "MOCK-agent", cwd: ctx.root, provider: "codex", status: "running",
    pendingPermissions: [{ details: "PRIVATE-COMMAND" }] };
  ctx.client = async () => ({
    async connect() {}, async close() { closed++; },
    agents: { ref(id) {
      assert.equal(id, "MOCK-agent");
      return { async refresh() { reads++; return { agent }; } };
    } }
  });
  const args = { reference, include_agent_state: true };
  assert.equal((await waitForReceipt(ctx, { reference })).agent_state, undefined);
  await assert.rejects(waitForReceipt(ctx, { ...args, agent_id: "other" }), /invalid_arguments/);
  await assert.rejects(waitForReceipt(ctx, { ...args, include_agent_state: "yes" }), /invalid_arguments/);
  assert.equal((await waitForReceipt({ ...ctx }, args)).agent_state, "unknown");
  assert.equal(reads, 0);
  const pending = await waitForReceipt(ctx, args);
  assert.equal(pending.state, "acknowledged");
  assert.equal(pending.agent_state, "approval_required");
  assert.doesNotMatch(JSON.stringify(pending), /PRIVATE|MOCK-agent/);
  agent.pendingPermissions = [];
  assert.equal((await waitForReceipt(ctx, args)).agent_state, "running");
  agent.status = "idle";
  assert.equal((await waitForReceipt(ctx, args)).agent_state, "idle");
  agent.status = "closed";
  assert.equal((await waitForReceipt(ctx, args)).agent_state, "closed");
  agent.cwd = ctx.brain;
  assert.equal((await waitForReceipt(ctx, args)).agent_state, "unknown");
  assert.equal(reads, 5);
  assert.equal(closed, 5);
  assert.equal(ctx.calls.length, 1);
});

test("permission changes while checking a worker prevent the metadata lookup", async t => {
  const ctx = fixture(t);
  const { reference } = await dispatch(ctx, selection);
  const args = { reference, include_agent_state: true };
  let closed = false;
  ctx.client = async () => ({
    async connect() { ctx.deny(); },
    async close() { closed = true; },
    agents: { ref() { throw new Error("must never run"); } }
  });
  await assert.rejects(waitForReceipt(ctx, args), /denied/);
  assert.equal(closed, true);
});

test("model discovery uses only the project Codex catalog and closes the connection", async t => {
  assert.equal(options(["models"]).port, 6767);
  assert.equal(options(["models", "7777"]).port, 7777);
  for (const arg of ["0", "remote:6767", "327679"]) assert.throws(() => options(["models", arg]), /invalid_arguments/);
  const ctx = fixture(t);
  let closed = 0;
  ctx.client = async () => ({
    async connect() {}, async close() { closed++; },
    providers: { async listModels(provider, args) {
      assert.equal(provider, "codex");
      assert.deepEqual(args, { cwd: ctx.root });
      return { provider, models: [
        { provider, id: "mock-1", label: "PRIVATE" }, { provider, id: "mock-1" },
        { provider, id: "disabled", isSelectable: false }, { provider: "other", id: "other" },
        { provider, id: "inject;cmd" }, { provider, id: "mock-2.0" }
      ] };
    } }
  });
  assert.deepEqual(await codexModels(ctx), { models: ["mock-1", "mock-2.0"] });
  assert.equal(closed, 1);
  ctx.deny();
  await assert.rejects(codexModels(ctx), /denied/);
  assert.equal(closed, 1);
});

test("a new receiver advertises two static tools before any project data can be read", async t => {
  const ctx = fixture(t);
  const { reference } = await dispatch(ctx, selection);
  const config = { ...options(["receive", reference]), selection };
  let starts = 0;
  const answer = receiverRPC(config, () => { starts++; return ctx; });
  const rpc = (method, params = {}) => answer({ jsonrpc: "2.0", id: 0, method, params });
  const read = { name: "notch_receive_handoff", arguments: {} };
  assert.equal(rpc("tools/call", read).error.code, -32002);
  assert.equal(rpc("initialize", { protocolVersion: "2025-06-18" }).result.protocolVersion, "2025-06-18");
  assert.equal(answer({ jsonrpc: "2.0", method: "notifications/initialized" }), null);
  assert.deepEqual(rpc("ping").result, {});
  assert.equal(rpc("resources/list").error.code, -32601);
  assert.equal(rpc("tools/call", []).error.code, -32602);
  assert.equal(rpc("tools/list").result.tools.length, 2);
  assert.equal(rpc("tools/call", { name: "paseo_dispatch_codex", arguments: selection }).result.isError, true);
  assert.equal(starts, 0);
  const packet = JSON.parse(rpc("tools/call", read).result.content[0].text);
  assert.equal(packet.task.topic, "meter");
  assert.equal(starts, 1);
  ctx.deny();
  const denied = rpc("tools/call", { name: "notch_acknowledge_handoff", arguments: packet.acknowledgement });
  assert.equal(denied.result.isError, true);
  assert.equal(denied.result.content[0].text, "denied");
  assert.equal(starts, 1);
});

test("the Mac task view and Hermes address the same receipt for one verified selection", async t => {
  const ctx = fixture(t);
  // Match the Swift test vector. Only ctx.support (the fixture directory) is written.
  Object.assign(ctx, { root: "/tmp/MOCK Project", brain: "/tmp/Brain", project: "p_1e667d88" });
  const result = await dispatch(ctx, { ...selection, project: ctx.project });
  assert.equal(result.reference, "5ebe67d93a2ec40fa769122106be2e896739f01ddf3002dbff1a80aa9d2f8a5f");
  const folder = join(ctx.support, "paseo-handoffs-v1", "0b4dee52081f0cb0b2e2af72044baee2b052d0ddeb0a2ee52ff616cc6c13ccec",
    result.reference);
  assert.deepEqual(readdirSync(folder).sort(), ["b6d2177e4ce8fcee04df5815702200d0bc98a4a0f93a63628f267c91210caa5c",
    "created", "f4c447e29dccd122664ffd0e8e30fc922f7531570dc06e39fce3e2c5ca59a885"]);
});

test("the receiver frames split UTF-8 and batched lines, rejects malformed and oversized input", async () => {
  const payload = Buffer.from('{\n\n{"id":1,"text":"코덱스"}\r\n{"id":2}\n');
  const out = new PassThrough();
  const body = [];
  out.on("data", chunk => body.push(chunk.toString()));
  await serveLines(m => m, Readable.from([...payload].map(n => Buffer.from([n]))), out);
  const messages = body.join("").trim().split("\n").map(s => JSON.parse(s));
  assert.equal(messages[0].error.code, -32700);
  assert.deepEqual(messages.slice(1), [{ id: 1, text: "코덱스" }, { id: 2 }]);
  await assert.rejects(serveLines(m => m, Readable.from(["x".repeat(65537)]), out), /message_too_large/);
});

test("다른 스냅 뒤에도 선택한 작업·결정·근거가 같을 때만 기존 세션이 인수한다", async t => {
  const ctx = fixture(t);
  const { reference } = await dispatch(ctx, selection);
  const worker = recipient(ctx, reference, selection);
  const next = { ...selection, snapshot: "s_aaaaaaaaaaaaaaaa" };
  ctx.check = input => {
    if (input.snapshot !== next.snapshot) throw new HandoffError("stale_snapshot");
    return example(input);
  };
  ctx.current = () => ctx.check(next);
  await assert.rejects(dispatch(ctx, selection), /stale_snapshot/);
  const proof = worker.read({}).acknowledgement;
  assert.equal(proof.snapshot, next.snapshot);
  const current = ctx.current;
  for (const mutate of [p => p.task.title += "!", p => p.decisions[0].reason += "!",
                        p => p.decisions[0].src.push("later"), p => p.task.state = "done"]) {
    ctx.current = () => { const p = current(); mutate(p); return p; };
    assert.throws(() => worker.read({}), /stale_snapshot|selection_unavailable/);
    assert.throws(() => worker.acknowledge(proof));
  }
  ctx.current = current;
  assert.equal(worker.acknowledge(proof).state, "acknowledged");
  assert.equal(ctx.calls.length, 1);
});

test("선택 불가능한 모델은 예약 전에 거절하고 수정 후 딱 한 번 생성한다", async t => {
  const ctx = fixture(t);
  const client = await ctx.client();
  ctx.client = async () => client;
  const model = { provider: "codex", id: ctx.model, isSelectable: false };
  client.providers = { listModels: async () => ({ provider: "codex", models: [model] }) };
  await assert.rejects(dispatch(ctx, selection), /codex_unavailable/);
  assert.deepEqual(readdirSync(ctx.support), []);
  assert.equal(ctx.calls.length, 0);
  model.isSelectable = true;
  assert.equal((await dispatch(ctx, selection)).state, "created");
  assert.equal(ctx.calls.length, 1);
});

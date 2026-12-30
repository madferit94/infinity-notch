// 빌드된 Swift 수신기와 실제 Node 인계 모듈. 서버와 모델은 호출하지 않는다.
import { execFileSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, readdirSync, realpathSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";
import { dispatch, recipient } from "./handoff/dispatch.mjs";
import { localContext } from "./paseo-handoff.mjs";

const repo = realpathSync(fileURLToPath(new URL("..", import.meta.url)));
const build = join(repo, "build");
assert.equal(realpathSync(build), build);
const dir = mkdtempSync(join(build, "bridge-"));
const root = join(dir, "MOCK-인계"), support = join(dir, "Support"), brain = join(dir, "Brain");
for (const path of [root, support, brain, join(support, "bin")]) mkdirSync(path, { mode: 0o700 });
const bin = join(build, "spm/debug"), objects = join(bin, "InfinityCore.build");
const seed = join(dir, "fixture");
const env = { PATH: "/usr/bin:/bin", TMPDIR: dir, INOTCH_SUPPORT: support, INOTCH_BRAIN: brain };
execFileSync("/usr/bin/swiftc", ["-module-cache-path", join(build, "module-cache"), "-I", join(bin, "Modules"),
  join(repo, "scripts/dev/handoff-fixture.swift"), ...readdirSync(objects).filter(x => x.endsWith(".swift.o")).map(x => join(objects, x)),
  "-lsqlite3", "-o", seed], { cwd: dir, env });
copyFileSync(join(build, "InfinityNotch.app/Contents/MacOS/inotch"), join(support, "bin/inotch"));
const step = name => execFileSync(seed, [name], { cwd: root, env, encoding: "utf8" }).trim().split(" ");
const [project, snapshot] = step("start");
const ctx = localContext({ setup: true, model: "mock-model" }, env, root);
let creates = 0;
ctx.client = async () => ({
  async connect() {}, async close() {},
  providers: { listModels: async () => ({ provider: "codex", models: [{ provider: "codex", id: ctx.model }] }) },
  agents: { async create() {
    creates++;
    return { id: "MOCK", current: () => ({ id: "MOCK", provider: "codex", cwd: root }) };
  } }
});
const selection = { project, snapshot, task_key: "meter", decision_keys: ["store"] };
const result = await dispatch(ctx, selection);
assert.equal(result.state, "created");
const worker = recipient(ctx, result.reference, selection);
const [, second] = step("other");
await assert.rejects(dispatch(ctx, selection), /stale_snapshot/);
const packet = worker.read({});
assert.equal(packet.acknowledgement.snapshot, second);
assert.equal(packet.task.title, "MOCK 점검");
assert.equal(packet.decisions[0].reason, "검증");
step("later");
assert.equal(worker.acknowledge(packet.acknowledgement).state, "acknowledged");
step("done");
assert.throws(() => worker.read({}), /selection_unavailable/);
step("deny");
assert.throws(() => worker.read({}), /denied/);
assert.equal(creates, 1);
console.log("합성 기록 · Swift 스냅 4개 → Node 수신·늦은 인수 → 완료 및 권한 철회 차단 · 모의 생성 1회");

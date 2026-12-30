// Synthetic data only. Never import this module in either live MCP server.
import { mkdtempSync, mkdirSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import { HandoffError } from "./dispatch.mjs";

export const selection = { project: "p_12345678", snapshot: "s_0123456789abcdef", task_key: "meter", decision_keys: ["store"] };

export function example(input = selection) {
  // Simulate the wire shape of a verified, non-example packet. No live helper,
  // model or network is called. Real devMock packets must be refused.
  return { project: input.project, selection: input, state: "verified", mock: false,
    task: { id: "t_0123456789abcdef1234", topic: input.task_key, kind: "todo", state: "open", mock: false,
            src: ["d_111"], title: "PRIVATE-TASK · 비어 있는 테스트 프로젝트에 HANDOFF-OK.md 파일 한 개를 새로 만들고 OK 한 줄을 적기" },
    decisions: input.decision_keys.map((topic, i) => ({ id: "v_" + i, kind: "decision", topic, state: "current",
      mock: false, src: ["d_decision" + i], title: "PRIVATE-DECISION", reason: "PRIVATE-REASON" })) };
}

export function fixture(t) {
  const folder = realpathSync(mkdtempSync(join(tmpdir(), "notch-handoff-")));
  t.after(async () => {
    // Windows keeps the temporary DB files locked until app-server exits.
    await ctx.beforeCleanup?.();
    if (dirname(folder) !== realpathSync(tmpdir()) || !basename(folder).startsWith("notch-handoff-") ||
        realpathSync(folder) !== folder) throw new Error("Test folder changed");
    rmSync(folder, { recursive: true, maxRetries: 5, retryDelay: 120 });
  });
  const root = join(folder, "MOCK's Project");
  const support = join(folder, "Support");
  const brain = join(folder, "Brain");
  for (const p of [root, support, brain]) mkdirSync(p, { mode: 0o700 });
  const calls = [];
  const ctx = {
    root, support, brain, project: selection.project, script: join(folder, "paseo-handoff.mjs"),
    node: process.execPath, model: "mock-model", port: 6767, calls,
    scope() {}, check(input) { this.scope(); return example(input); },
    async client() {
      return { async connect() {}, async close() {},
        providers: { listModels: async () => ({ provider: "codex", models: [{ provider: "codex", id: "mock-model" }] }) },
        agents: { async create(request) {
          calls.push(request);
          return { id: "MOCK-agent", current: () => ({ provider: "codex", id: "MOCK-agent", cwd: ctx.root, status: "running" }) };
        } } };
    },
    deny() { this.scope = () => { throw new HandoffError("denied"); }; }
  };
  return ctx;
}

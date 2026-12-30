// Optional, foreground-only companion for a single Paseo agent. Node >=22.
// No timeline, CLI log, config or transcript access. No agent creation or reload.
import { spawnSync } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import { createRequire } from "node:module";
import { pathToFileURL } from "node:url";
import { setTimeout as sleep } from "node:timers/promises";

const validId = id => typeof id === "string" && /^[a-zA-Z0-9_-]{1,160}$/.test(id);
const supported = new Set(["claude", "codex", "hermes", "antigravity", "antigravity-cli"]);

export function projectUsage(agent, expectedId) {
  if (!agent || agent.id !== expectedId || !validId(expectedId) ||
      agent.archivedAt != null || !["running", "idle"].includes(agent.status)) return null;
  const { runtimeInfo, lastUsage, provider, cwd } = agent;
  if (!supported.has(provider) || runtimeInfo?.provider !== provider ||
      !validId(runtimeInfo.sessionId) || typeof cwd !== "string" || !cwd.startsWith("/") ||
      cwd.includes("\0")) return null;
  const used = lastUsage?.contextWindowUsedTokens, max = lastUsage?.contextWindowMaxTokens;
  const ok = Number.isSafeInteger(max) && max > 0 && Number.isSafeInteger(used) && used >= 0 && used <= max;
  return {
    provider: provider === "antigravity-cli" ? "antigravity" : provider,
    sessionId: runtimeInfo.sessionId, cwd,
    contextWindowUsedTokens: ok ? used : null,
    contextWindowMaxTokens: ok ? max : null,
  };
}

// Refetching an old lastUsage is NOT a new measurement. Prime on first sight, resume
// and identity change. A transition to a missing value explicitly clears the gauge.
export function observe(id) {
  let previous;
  return agent => {
    const row = projectUsage(agent, id);
    const old = previous;
    previous = row;
    if (!old || !row || old.provider !== row.provider || old.sessionId !== row.sessionId ||
        old.cwd !== row.cwd || (old.contextWindowUsedTokens === row.contextWindowUsedTokens &&
          old.contextWindowMaxTokens === row.contextWindowMaxTokens)) return null;
    return row;
  };
}

export async function watch(client, id, emit, signal, delay = 5000) {
  const agent = client.agents.ref(id);
  const changed = observe(id);
  while (!signal.aborted) {
    if (!await agent.refresh()) throw new Error("agent unavailable");
    const sample = changed(agent);
    if (sample && !signal.aborted) emit(sample);
    if (!signal.aborted) await sleep(delay, undefined, { signal }).catch(error => {
      if (error.name !== "AbortError") throw error;
    });
  }
}

async function main() {
  const id = process.argv[2];
  const port = Number(process.argv[3] ?? 6767);
  if (!validId(id) || process.argv.length > 4 || !Number.isInteger(port) || port < 1 || port > 65535) {
    console.error("node scripts/paseo-meter.mjs <Paseo agent ID> [local port]");
    process.exitCode = 64;
    return;
  }
  const support = process.env.INOTCH_SUPPORT || join(homedir(), "Library/Application Support/InfinityNotch");
  const helper = join(support, "bin/inotch");
  const local = createRequire(new URL("../build/paseo-meter/package.json", import.meta.url));
  const { createPaseoClient } = await import(pathToFileURL(local.resolve("@getpaseo/client")).href);
  const client = createPaseoClient({ url: "ws://127.0.0.1:" + port + "/ws" });
  const abort = new AbortController();
  process.once("SIGINT", () => abort.abort());
  try {
    await client.connect();
    console.log("Paseo 연결됨 · 사용량이 변할 때만 전달합니다. 종료 Ctrl+C");
    await watch(client, id, row => {
      const sent = spawnSync(helper, ["meter", "paseo"], {
        input: JSON.stringify(row), encoding: "utf8", timeout: 2500, maxBuffer: 4096
      });
      if (sent.status !== 0) throw new Error("meter unavailable");
      console.log(sent.stdout.trim());
    }, abort.signal);
  } finally { await client.close(); }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(() => {
    console.error("연결 중단 · SDK 설치, 로컬 데몬과 포트, 전체 ID, 앱 helper를 확인하세요.");
    process.exitCode = 1;
  });
}

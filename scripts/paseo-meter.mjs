// Optional, foreground-only companion for explicitly named Paseo agents. Node >=22.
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
      agent.archivedAt != null || agent.internal === true || agent.providerUnavailable === true ||
      !["running", "idle"].includes(agent.status)) return null;
  const { runtimeInfo, persistence, lastUsage, provider, cwd } = agent;
  if (!supported.has(provider) || typeof cwd !== "string" || !cwd.startsWith("/") || cwd.includes("\0")) return null;
  const handles = [runtimeInfo, persistence].filter(h => h != null);
  if (handles.some(h => h.provider !== provider)) return null;
  const ids = new Set(handles.map(h => h.sessionId).filter(id => id != null));
  const [sessionId] = ids;
  if (ids.size !== 1 || !validId(sessionId)) return null;
  const used = lastUsage?.contextWindowUsedTokens, max = lastUsage?.contextWindowMaxTokens;
  const ok = Number.isSafeInteger(max) && max > 0 && Number.isSafeInteger(used) && used >= 0 && used <= max;
  return {
    provider: provider === "antigravity-cli" ? "antigravity" : provider,
    sessionId, paseoId: expectedId, cwd,
    contextWindowUsedTokens: ok ? used : null,
    contextWindowMaxTokens: ok ? max : null,
  };
}

// A probe is safe to paste into a bug report: no IDs, paths, titles, messages or precise counts.
export function capability(agent, id) {
  const row = projectUsage(agent, id);
  if (!row) return "대상 확인 불가 · 제공자, 실제 세션 ID, 작업 폴더 또는 세션 상태 확인";
  return row.provider + (row.contextWindowUsedTokens == null
    ? " · 세션 확인됨 · 컨텍스트 수치 없음" : " · 세션 및 컨텍스트 수치 확인됨");
}

export function options(argv) {
  const probe = argv[0] === "--probe";
  const args = probe ? argv.slice(1) : argv;
  const ids = (args[0] ?? "").split(",");
  const port = Number(args[1] ?? "6767");
  if (ids.length > 8 || !ids.every(validId) || new Set(ids).size !== ids.length ||
      (args.length > 1 && !/^[0-9]{1,5}$/.test(args[1])) ||
      args.length > 2 || !Number.isInteger(port) || port < 1 || port > 65535) return null;
  return { ids, port, probe };
}

// Probe and watch use the same loopback transport. Only the SDK needs the
// daemon password. The native meter gets neither it nor other shell secrets.
export function meterClientOptions(port, env = process.env) {
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("invalid port");
  const password = env.INOTCH_PASEO_PASSWORD;
  if (password != null && (typeof password !== "string" || Buffer.byteLength(password) > 4096 ||
      password.includes("\0"))) throw new Error("invalid credential");
  return { url: "ws://127.0.0.1:" + port + "/ws", ...(password ? { password } : {}),
    connectTimeoutMs: 8000, reconnect: { enabled: false } };
}

export function meterHelperEnvironment(support, env = process.env) {
  const child = { INOTCH_SUPPORT: support };
  for (const key of ["HOME", "PATH", "TMPDIR", "LANG", "LC_ALL", "INOTCH_BRAIN", "SystemRoot", "WINDIR"]) {
    if (env[key]) child[key] = env[key];
  }
  return child;
}

// Refetching an old lastUsage is NOT a new measurement. Prime on first sight, resume
// and identity change. A transition to a missing value explicitly clears the gauge.
const clear = row => ({ ...row, contextWindowUsedTokens: null, contextWindowMaxTokens: null });

export function observe(id) {
  let previous, sent = false;
  return agent => {
    const row = projectUsage(agent, id);
    const old = previous;
    previous = row;
    if (!old || !row || old.provider !== row.provider || old.sessionId !== row.sessionId || old.cwd !== row.cwd) {
      const reset = old && sent ? clear(old) : null;
      sent = false;
      return reset;
    }
    if (old.contextWindowUsedTokens === row.contextWindowUsedTokens &&
        old.contextWindowMaxTokens === row.contextWindowMaxTokens) return null;
    sent = row.contextWindowUsedTokens != null;
    return row;
  };
}

// 0.20.2 handles omit the provider getter. Both 0.20.2 and 0.23.2 return the full
// snapshot from refresh(). Never call reload(): it can interrupt a running turn.
export async function watch(client, id, emit, signal, delay = 5000, report = () => {}) {
  const agent = client.agents.ref(id);
  const changed = observe(id);
  let lastReport;
  while (!signal.aborted) {
    const result = await agent.refresh();
    if (signal.aborted) break;
    const snapshot = result?.agent;
    const summary = capability(snapshot, id);
    if (summary !== lastReport) report(summary);
    lastReport = summary;
    const sample = changed(snapshot);
    if (sample && !signal.aborted) emit(sample);
    if (!signal.aborted) await sleep(delay, undefined, { signal }).catch(error => {
      if (error.name !== "AbortError") throw error;
    });
  }
}

async function main() {
  const config = options(process.argv.slice(2));
  if (!config) {
    console.error("node scripts/paseo-meter.mjs [--probe] <ID[,ID...]> [local port]");
    process.exitCode = 64;
    return;
  }
  const { ids, port, probe } = config;
  const support = process.env.INOTCH_SUPPORT || join(homedir(), "Library/Application Support/InfinityNotch");
  const helper = join(support, "bin/inotch");
  const transport = meterClientOptions(port);
  const helperEnv = meterHelperEnvironment(support);
  delete process.env.INOTCH_PASEO_PASSWORD;
  const local = createRequire(new URL("../build/paseo-meter/package.json", import.meta.url));
  const { createPaseoClient } = await import(pathToFileURL(local.resolve("@getpaseo/client")).href);
  const client = createPaseoClient(transport);
  const active = new Map();
  function send(row) {
    const sent = spawnSync(helper, ["meter", "paseo"], {
      input: JSON.stringify(row), encoding: "utf8", timeout: 2500, maxBuffer: 4096, env: helperEnv
    });
    if (sent.status !== 0) throw new Error("meter unavailable");
    if (row.contextWindowUsedTokens == null) active.delete(row.paseoId);
    else active.set(row.paseoId, row);
    return sent.stdout.trim();
  }
  const abort = new AbortController();
  let closing;
  function finish() {
    abort.abort();
    return closing ??= client.close();
  }
  const interrupt = () => { void finish().catch(() => {}); };
  process.once("SIGINT", interrupt);
  process.once("SIGTERM", interrupt);
  try {
    await client.connect();
    if (!probe) console.log("Paseo 연결됨 · 첫 조회 이후 사용량이 변할 때만 전달합니다. 종료 Ctrl+C");
    await Promise.all(ids.map(async (id, index) => {
      const log = text => console.log("[" + (index + 1) + "] " + text);
      if (probe) {
        const result = await client.agents.ref(id).refresh();
        log(capability(result?.agent, id));
        return;
      }
      await watch(client, id, row => log(send(row)), abort.signal, 5000, log);
    }));
  } catch (error) {
    if (!abort.signal.aborted) throw error;
  } finally {
    process.off("SIGINT", interrupt);
    process.off("SIGTERM", interrupt);
    abort.abort();
    for (const row of active.values()) {
      try { send(clear(row)); } catch { /* The app also expires samples when a helper cannot reach it. */ }
    }
    await finish();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(() => {
    console.error("연결 중단 · SDK, 로컬 포트, 전체 ID와 앱 helper를 확인하세요. 인증된 Paseo는 INOTCH_PASEO_PASSWORD가 필요합니다.");
    process.exitCode = 1;
  });
}

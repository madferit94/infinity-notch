// Optional, foreground MCP servers. "setup" prints a profile fragment and never
// starts an agent. Only the Hermes profile gets a capability to create one.
import { spawnSync } from "node:child_process";
import { homedir } from "node:os";
import { isAbsolute, join } from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath, pathToFileURL } from "node:url";
import { realpathSync } from "node:fs";
import { bounded, selectableModels, dispatch, dispatchStatus, HandoffError, requireValue, sameFolder, selectionOf, waitForReceipt } from "./handoff/dispatch.mjs";
import { receiverProtocol, serveLines } from "./handoff/receiver.mjs";

const script = fileURLToPath(import.meta.url);
const dependencies = fileURLToPath(new URL("../build/paseo-handoff/", import.meta.url));
const knownErrors = new Set(["denied", "invalid_arguments", "integrity_error", "project_mismatch", "mock_not_allowed",
  "selection_unavailable", "stale_snapshot", "handoff_too_large"]);
const instructions = {
  coordinator: "총괄 Hermes 전용입니다. 사용자가 인계를 요청하면 brain_brief와 brain_prepare_handoff로 검증하고 " +
    "원하는 작업 하나의 selection만 paseo_dispatch_codex에 전달하세요. 이 작업은 새 모델 세션을 열고 토큰을 사용합니다. " +
    "reference, wait_seconds 20, include_agent_state true로 paseo_codex_status를 확인하세요. acknowledged는 인수 확인입니다. " +
    "approval_required면 Paseo에 승인 요청이 있다고 알리세요. 직접 승인하거나 작업 완료로 간주하지 마세요. " +
    "selection_matches가 false라면 이전 인계의 결과로, 이번 선택은 전달되지 않았습니다. " +
    "선택이 다르거나 uncertain 또는 reserved라면 재실행하지 말고 Paseo에서 session_title을 확인하세요.",
  receiver: "notch_receive_handoff로 배정된 작업 한 건을 조회하세요. 근거를 대조한 뒤 반환된 acknowledgement를 " +
    "notch_acknowledge_handoff로 확인하세요. 거절되면 작업을 시작하지 마세요."
};

const key = { type: "string", pattern: "^[a-z0-9][a-z0-9._-]{0,63}$" };
const snapshot = { type: "string", pattern: "^s_[a-f0-9]{16}$" };
const object = (properties, required = Object.keys(properties)) =>
  ({ type: "object", properties, required, additionalProperties: false });
function tool(name, description, inputSchema, readOnlyHint, openWorldHint = false) {
  return { name, description, inputSchema,
    annotations: { readOnlyHint, destructiveHint: false, idempotentHint: true, openWorldHint } };
}
const catalog = {
  coordinator: [
    tool("paseo_dispatch_codex",
      "사용자가 요청한 인계를 위해 새 Codex를 한 번 열고 선택한 일을 보냅니다. 모델 사용량이 발생합니다. " +
      "brain_prepare_handoff의 selection 객체 자체를 인자로 사용하세요. 명령이나 프롬프트를 추가하지 마세요. " +
      "selection_matches가 false이면 이전 인계이며 현재 선택은 전달되지 않았습니다.",
      object({ project: { type: "string", pattern: "^p_[a-f0-9]{8}$" }, snapshot, task_key: key,
        decision_keys: { type: "array", items: key, maxItems: 2, uniqueItems: true } }, ["project", "snapshot", "task_key"]), false, true),
    tool("paseo_codex_status",
      "인수 확인을 최대 25초 기다립니다. include_agent_state로 이번 총괄이 연 세션의 승인 대기 여부만 추가 조회할 수 있습니다. " +
      "approval_required는 사용자 승인이 필요한 상태입니다. idle이나 acknowledged는 작업 완료를 보증하지 않습니다.",
      object({ reference: { type: "string", pattern: "^[0-9a-f]{64}$" },
        wait_seconds: { type: "integer", minimum: 0, maximum: 25 },
        include_agent_state: { type: "boolean" } }, ["reference"]), true)
  ],
  receiver: [
    tool("notch_receive_handoff", "배정된 사용자 작업과 결정만 다시 검증하고 읽은 사실을 기록합니다.", object({}), false),
    tool("notch_acknowledge_handoff", "방금 확인한 작업의 acknowledgement를 그대로 전달해 인수를 확인합니다.",
      object({ snapshot, task_key: key, source_ids: { type: "array", items: { type: "string" }, minItems: 1, maxItems: 6, uniqueItems: true } }), false)
  ]
};

function localPort(value) {
  requireValue(/^[0-9]{1,5}$/.test(value) && Number(value) >= 1 && Number(value) <= 65535);
  return Number(value);
}

export function options(args) {
  const [command, value, port = "6767"] = args;
  if (command === "models") {
    requireValue(args.length <= 2);
    return { setup: true, models: true, port: localPort(value ?? "6767") };
  }
  if (command === "status") {
    requireValue(args.length === 2 && /^[a-f0-9]{64}$/.test(value));
    return { setup: true, ref: value };
  }
  if (command === "receive") {
    requireValue(args.length === 2 && /^[a-f0-9]{64}$/.test(value));
    return { role: "receiver", ref: value };
  }
  requireValue(["setup", "serve"].includes(command) && args.length >= 2 && args.length <= 3);
  const model = value.replace(/^codex\//, "");
  requireValue(/^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}$/.test(model));
  return { role: "coordinator", setup: command === "setup", model, port: localPort(port) };
}

export function loadModule(name, base = dependencies) {
  const installed = createRequire(join(base, "package.json"));
  const path = installed.resolve(name);
  // Do not silently use an SDK from a parent checkout or a global NODE_PATH.
  requireValue(path.startsWith(join(base, "node_modules") + (process.platform === "win32" ? "\\" : "/")), "sdk_missing");
  return import(pathToFileURL(path).href);
}

export async function loadMCP(base = dependencies) {
  const [server, transport, types] = await Promise.all(["server/index.js", "server/stdio.js", "types.js"]
    .map(name => loadModule("@modelcontextprotocol/sdk/" + name, base)));
  return { Server: server.Server, StdioServerTransport: transport.StdioServerTransport,
           ListTools: types.ListToolsRequestSchema, CallTool: types.CallToolRequestSchema };
}

export async function paseoClient(port, env = process.env, base = dependencies) {
  requireValue(Number.isInteger(port) && port >= 1 && port <= 65535);
  const { createPaseoClient } = await loadModule("@getpaseo/client", base);
  // Only the coordinator talks to Paseo. Do not put a password in arguments,
  // the generated profile, the Swift environment, or the receiver's settings.
  const password = env.INOTCH_PASEO_PASSWORD;
  return createPaseoClient({
    url: "ws://127.0.0.1:" + port + "/ws", ...(password ? { password } : {}),
    connectTimeoutMs: 6500, reconnect: { enabled: false }
  });
}

export async function codexModels(ctx) {
  ctx.scope();
  const client = await ctx.client();
  try {
    try { await bounded(() => client.connect(), 8000); }
    catch { throw new HandoffError("paseo_unavailable"); }
    const ids = await selectableModels(client, ctx.root);
    ctx.scope();
    return { models: [...new Set(ids)].sort() };
  } catch (error) {
    if (error instanceof HandoffError) throw error;
    throw new HandoffError("codex_unavailable");
  } finally {
    await bounded(() => client.close(), 1500).catch(() => {});
  }
}

// The local Swift helper is the sole authority for project identity, current
// permissions, task authorship and evidence integrity. No transcripts or DB access.
export function localContext(config, env = process.env, cwd = process.cwd(), invoke = spawnSync) {
  const support = env.INOTCH_SUPPORT || join(homedir(), "Library/Application Support/InfinityNotch");
  const brain = env.INOTCH_BRAIN || join(homedir(), "InfinityBrain");
  const here = realpathSync(cwd);
  // The helper's spelling of the project root is the one the app hashes its receipts
  // with, so it is the one used from here on (set by the first scope check below).
  let root = here;
  requireValue(isAbsolute(support) && isAbsolute(brain) && !/[\0\r\n]/.test(support + brain + root), "invalid_path");
  const helper = join(support, "bin/inotch");
  function read(subcommand, selection) {
    const proc = invoke(helper, ["mcp", subcommand], {
      cwd: here, env: { PATH: "/usr/bin:/bin", INOTCH_SUPPORT: support, INOTCH_BRAIN: brain },
      input: selection ? JSON.stringify(selection) : "", encoding: "utf8", timeout: 10000, maxBuffer: 65536
    });
    let body;
    try { body = JSON.parse(proc.stdout); } catch { throw new HandoffError("helper_unavailable"); }
    if (proc.status !== 0 || body?.error)
      throw new HandoffError(knownErrors.has(body?.error) ? body.error : "helper_unavailable");
    return body;
  }
  const pinned = config.setup ? read("dispatch-scope").project : env.INOTCH_EXPECT_PROJECT;
  requireValue(typeof pinned === "string" && /^p_[0-9a-f]{8}$/.test(pinned), "project_mismatch");
  function check(selection, command = "dispatch-check") {
    const data = read(selection ? command : "dispatch-scope", selection);
    requireValue(sameFolder(data.root, here) && !/[\0\r\n]/.test(data.root) &&
      (named === null || data.root === named) && data.project === pinned, "project_mismatch");
    named = data.root;
    return data.packet;
  }
  let named = null;
  const scope = () => check();
  scope();
  root = named;
  return {
    node: process.execPath, script, support, brain, root, project: pinned, check, scope,
    current: selection => check(selection, "dispatch-current"),
    model: config.model, port: config.port,
    brainSettings: () => read("hermes"),
    client: () => paseoClient(config.port, env)
  };
}

export function hermesSettings(ctx) {
  const settings = ctx.brainSettings();
  const reader = settings?.mcp_servers?.infinity_notch;
  requireValue(reader?.args?.[2] === ctx.project && reader.command === join(ctx.support, "bin/inotch"), "project_mismatch");
  // The read-only tools and the side-effecting action are separate registrations.
  return { mcp_servers: {
    infinity_notch: reader,
    infinity_paseo: {
      command: ctx.node, args: [ctx.script, "serve", ctx.model, String(ctx.port)],
      env: { INOTCH_SUPPORT: ctx.support, INOTCH_BRAIN: ctx.brain, INOTCH_EXPECT_PROJECT: ctx.project },
      tools: { include: catalog.coordinator.map(t => t.name) }
    }
  } };
}

export function receiverRPC(config, context) {
  requireValue(config.role === "receiver");
  return receiverProtocol(config, context, catalog.receiver, instructions.receiver);
}

export function mcpServer(api, ctx, config) {
  requireValue(config.role === "coordinator");
  const server = new api.Server({ name: "infinity-paseo", version: "0.1.0" },
    { capabilities: { tools: {} }, instructions: instructions.coordinator });
  server.setRequestHandler(api.ListTools, async () => ({ tools: catalog.coordinator }));
  server.setRequestHandler(api.CallTool, async ({ params }, extra) => {
    const { name, arguments: args = {} } = params;
    try {
      requireValue(catalog.coordinator.some(t => t.name === name), "tool_unavailable");
      const value = name === "paseo_dispatch_codex" ? await dispatch(ctx, args, extra.signal) :
        await waitForReceipt(ctx, args, extra.signal);
      return { content: [{ type: "text", text: JSON.stringify(value) }], isError: false };
    } catch (error) {
      const code = error instanceof HandoffError ? error.message : "handoff_unavailable";
      // Only these failures occur strictly before receipt reservation and create().
      if (name === "paseo_dispatch_codex" && ["paseo_unavailable", "codex_unavailable"].includes(code)) {
        const result = { state: "not_started", reason: code };
        return { isError: false, content: [{ type: "text", text: JSON.stringify(result) }] };
      }
      return { isError: true, content: [{ type: "text", text: code }] };
    }
  });
  return server;
}

async function main() {
  const config = options(process.argv.slice(2));
  if (config.role === "receiver") {
    config.selection = selectionOf(JSON.parse(process.env.INOTCH_SELECTION ?? "null"));
    const env = { ...process.env, INOTCH_EXPECT_PROJECT: config.selection.project };
    return serveLines(receiverRPC(config, () => localContext(config, env)));
  }
  const ctx = localContext(config);
  if (config.models) return console.log(JSON.stringify(await codexModels(ctx), null, 2));
  if (config.setup && config.ref) return console.log(JSON.stringify(dispatchStatus(ctx, { reference: config.ref })));
  const api = await loadMCP();
  if (config.setup) {
    await loadModule("@getpaseo/client");
    console.log(JSON.stringify(hermesSettings(ctx), null, 2));
    return;
  }
  await mcpServer(api, ctx, config).connect(new api.StdioServerTransport());
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => {
    const code = error instanceof HandoffError ? error.message : "helper_or_sdk_unavailable";
    console.error("인계 준비 실패 · " + code + " · 프로젝트 루트, 읽기·인계 허용, 개발 앱, SDK를 확인하세요.");
    if (code === "paseo_unavailable" && process.argv[2] === "models") {
      console.error("로컬 데몬과 포트를 확인하세요. 인증된 Paseo는 모델 조회에도 INOTCH_PASEO_PASSWORD가 필요합니다.");
    }
    process.exitCode = 1;
  });
}

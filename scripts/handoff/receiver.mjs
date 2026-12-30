// Tools-only stdio, as in InfinityCore.MCPServer. A warm Codex can request the
// first turn before a schema SDK finishes importing. Advertise the two static
// tool descriptions immediately. Loading policy/evidence is deferred to calls.
import { once } from "node:events";
import { HandoffError, recipient, requireValue } from "./dispatch.mjs";

const versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const object = x => x != null && typeof x === "object" && !Array.isArray(x);

export function receiverProtocol(config, context, tools, instructions) {
  let initialized = false, worker;
  return message => {
    if (object(message) && !Object.hasOwn(message, "id")) return null;
    const id = message?.id;
    const valid = Number.isSafeInteger(id) || (typeof id === "string" && id.length <= 256);
    const error = (code, detail) => ({ jsonrpc: "2.0", id: valid ? id : null, error: { code, message: detail } });
    const reply = result => ({ jsonrpc: "2.0", id, result });
    if (!object(message) || !valid || message.jsonrpc !== "2.0" || typeof message.method !== "string")
      return error(-32600, "Invalid request");
    const { method, params = {} } = message;
    if (!object(params)) return error(-32602, "Invalid parameters");
    if (method === "initialize") {
      initialized = true;
      return reply({ protocolVersion: versions.includes(params.protocolVersion) ? params.protocolVersion : versions[0],
        capabilities: { tools: {} }, serverInfo: { name: "infinity-receiver", version: "0.1.0" }, instructions });
    }
    if (method === "ping") return reply({});
    if (!initialized) return error(-32002, "Initialize first");
    if (method === "tools/list") return reply({ tools });
    if (method !== "tools/call") return error(-32601, "Method not found");
    try {
      requireValue(tools.some(t => t.name === params.name), "tool_unavailable");
      worker ??= recipient(context(), config.ref, config.selection);
      const { arguments: args = {} } = params;
      const result = params.name === "notch_receive_handoff" ? worker.read(args) : worker.acknowledge(args);
      return reply({ content: [{ type: "text", text: JSON.stringify(result) }], isError: false });
    } catch (reason) {
      const text = reason instanceof HandoffError ? reason.message : "handoff_unavailable";
      return reply({ content: [{ type: "text", text }], isError: true });
    }
  };
}

export async function serveLines(respond, input = process.stdin, output = process.stdout) {
  let line = "";
  input.setEncoding("utf8");
  for await (const chunk of input) {
    const parts = chunk.split("\n");
    for (const [i, part] of parts.entries()) {
      line += part;
      if (Buffer.byteLength(line) > 65536) throw new HandoffError("message_too_large");
      if (i === parts.length - 1) break;
      if (!line.trim()) { line = ""; continue; }
      let message;
      try { message = JSON.parse(line); } catch { message = null; }
      line = "";
      const reply = message === null ?
        { jsonrpc: "2.0", id: null, error: { code: -32700, message: "Parse error" } } : respond(message);
      if (reply && !output.write(JSON.stringify(reply) + "\n")) await once(output, "drain");
    }
  }
}

// Test-only MCP server for the mcp-gateway use case: it shows the verify Job what an upstream
// receives and what it can reach. Streamable HTTP with plain JSON answers, Node standard
// library only. Two tools:
//   headers  which credential and identity headers arrived with this call (names only, never values)
//   egress   whether this pod can resolve a name, reach the Kubernetes API or a public address
import { Resolver } from "node:dns/promises";
import http from "node:http";
import net from "node:net";

const WATCHED = [
  "authorization", "cookie", "x-forwarded-user", "x-forwarded-email", "x-forwarded-groups",
  "x-forwarded-access-token", "x-auth-request-user", "x-user", "remote-user",
];

const TOOLS = [
  { name: "headers", description: "Names of the credential and identity headers this call carried", inputSchema: { type: "object", properties: {} } },
  { name: "egress", description: "Whether this server can resolve names or open connections", inputSchema: { type: "object", properties: {} } },
];

function connect(host, port) {
  return new Promise((resolve) => {
    const socket = net.connect({ host, port, timeout: 3000 });
    const done = (result) => {
      socket.destroy();
      resolve(result);
    };
    socket.on("connect", () => done("reached"));
    socket.on("timeout", () => done("blocked"));
    socket.on("error", () => done("blocked"));
  });
}

async function egress() {
  const resolver = new Resolver({ timeout: 2000, tries: 1 });
  const dns = await resolver.resolve4("kubernetes.default.svc.cluster.local").then(() => "reached", () => "blocked");
  return {
    dns,
    apiserver: await connect(process.env.KUBERNETES_SERVICE_HOST, Number(process.env.KUBERNETES_SERVICE_PORT || 443)),
    public: await connect("1.1.1.1", 443),
  };
}

async function handle(message, headers) {
  switch (message.method) {
    case "initialize":
      return { protocolVersion: message.params?.protocolVersion ?? "2025-06-18", capabilities: { tools: {} }, serverInfo: { name: "probe", version: "1" } };
    case "ping":
      return {};
    case "tools/list":
      return { tools: TOOLS };
    case "tools/call": {
      const name = message.params?.name;
      const result = name === "headers" ? { seen: WATCHED.filter((h) => h in headers) } : name === "egress" ? await egress() : null;
      if (!result) throw Object.assign(new Error(`unknown tool ${name}`), { code: -32602 });
      return { content: [{ type: "text", text: JSON.stringify(result) }] };
    }
    default:
      throw Object.assign(new Error(`method not found: ${message.method}`), { code: -32601 });
  }
}

http
  .createServer((req, res) => {
    if (req.method !== "POST") {
      res.writeHead(405).end();
      return;
    }
    let body = "";
    req.on("data", (chunk) => (body += chunk));
    req.on("end", async () => {
      let message;
      try {
        message = JSON.parse(body);
      } catch {
        res.writeHead(400).end();
        return;
      }
      if (message.id === undefined) {
        res.writeHead(202).end();
        return;
      }
      let answer;
      try {
        answer = { jsonrpc: "2.0", id: message.id, result: await handle(message, req.headers) };
      } catch (err) {
        answer = { jsonrpc: "2.0", id: message.id, error: { code: err.code ?? -32603, message: err.message } };
      }
      console.log(`probe ${message.method}`);
      res.writeHead(200, { "content-type": "application/json" }).end(JSON.stringify(answer));
    });
  })
  .listen(8080);

console.log("probe ready");

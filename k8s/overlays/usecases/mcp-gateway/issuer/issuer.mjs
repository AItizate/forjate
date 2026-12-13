// Throwaway token issuer for the mcp-gateway use case. Never use it outside a test cluster.
//
// At start it generates an RSA key in memory (never written anywhere) and serves:
//   :8080 GET /jwks   the public key as a JWKS (the gateway fetches it)
//   :8081 POST /mint  a JWT access token signed with that key; the JSON body holds the claims and
//                     overrides the defaults (iss, iat, exp in 5 min). Only the test Jobs reach it.
// Node standard library only. It logs requests, never a token.
import { generateKeyPairSync, randomUUID, sign } from "node:crypto";
import http from "node:http";

const ISSUER = process.env.ISSUER;
if (!ISSUER) throw new Error("ISSUER is not set");

const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const kid = randomUUID();
const jwks = JSON.stringify({ keys: [{ ...publicKey.export({ format: "jwk" }), kid, use: "sig", alg: "RS256" }] });

const b64 = (value) => Buffer.from(JSON.stringify(value)).toString("base64url");

function mint(claims) {
  const now = Math.floor(Date.now() / 1000);
  const input = `${b64({ alg: "RS256", typ: "at+jwt", kid })}.${b64({ iss: ISSUER, iat: now, exp: now + 300, ...claims })}`;
  return `${input}.${sign("sha256", Buffer.from(input), privateKey).toString("base64url")}`;
}

function reply(res, status, type, body) {
  res.writeHead(status, { "content-type": type });
  res.end(body);
}

http
  .createServer((req, res) => {
    console.log(`jwks ${req.method} ${req.url}`);
    if (req.method === "GET" && req.url === "/jwks") return reply(res, 200, "application/json", jwks);
    reply(res, 404, "text/plain", "not found\n");
  })
  .listen(8080);

http
  .createServer((req, res) => {
    console.log(`mint ${req.method} ${req.url}`);
    if (req.method !== "POST" || req.url !== "/mint") return reply(res, 404, "text/plain", "not found\n");
    let body = "";
    req.on("data", (chunk) => (body += chunk));
    req.on("end", () => {
      try {
        reply(res, 200, "text/plain", mint(JSON.parse(body || "{}")));
      } catch (err) {
        reply(res, 400, "text/plain", `bad request: ${err.message}\n`);
      }
    });
  })
  .listen(8081);

console.log(`issuer ${ISSUER} ready (kid ${kid})`);

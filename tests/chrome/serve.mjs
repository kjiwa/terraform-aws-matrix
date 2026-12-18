// Serves the branded Element that install.sh built, in front of the homeserver
// that homeserver.sh runs, until stopped.
//
//   CHAT_WORK=dir node tests/chrome/serve.mjs
import { readFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import { dirname, extname, join, normalize, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { runInNewContext } from "node:vm";

export const PORT = Number(process.env.CHAT_PORT ?? 8080);
export const ORIGIN = `http://localhost:${PORT}`;

const here = dirname(fileURLToPath(import.meta.url));
export const workDir = () => resolve(process.env.CHAT_WORK ?? join(here, ".work"));

const TYPES = {
  ".html": "text/html",
  ".js": "text/javascript",
  ".css": "text/css",
  ".json": "application/json",
  ".svg": "image/svg+xml",
  ".woff2": "font/woff2",
  ".woff": "font/woff",
  ".png": "image/png",
  ".wasm": "application/wasm",
};

// The distribution's viewer-request function, so a path resolves to the key
// CloudFront would ask S3 for.
const viewerRequest = runInNewContext(`${readFileSync(join(here, "..", "..", "functions", "index-rewrite.js"), "utf8")}\nhandler`);

// /_matrix and /_tuwunel go to the homeserver that homeserver.sh runs, except the
// account stylesheet, which the build writes and edge.tf serves from the bucket.
const HOMESERVER = process.env.CHAT_HOMESERVER ?? "http://127.0.0.1:8008";

async function proxy(request, response) {
  const chunks = [];
  for await (const chunk of request) chunks.push(chunk);
  const headers = Object.fromEntries(Object.entries(request.headers).filter(([name]) => !["host", "connection", "content-length"].includes(name)));
  const body = chunks.length ? Buffer.concat(chunks) : undefined;
  const upstream = await fetch(`${HOMESERVER}${request.url}`, { method: request.method, headers, body, redirect: "manual" });
  const { "content-encoding": _encoding, "content-length": _length, "transfer-encoding": _transfer, ...kept } = Object.fromEntries(upstream.headers);
  response.writeHead(upstream.status, kept);
  response.end(Buffer.from(await upstream.arrayBuffer()));
}

async function respond(root, request, response) {
  const path = decodeURIComponent(new URL(request.url, ORIGIN).pathname);
  if (path.startsWith("/_matrix/") || (path.startsWith("/_tuwunel/") && path !== "/_tuwunel/oidc/account.css")) {
    return proxy(request, response).catch(() => {
      response.writeHead(502);
      response.end();
    });
  }
  const file = normalize(join(root, viewerRequest({ request: { uri: path } }).uri));
  if (!file.startsWith(root)) {
    response.writeHead(403);
    return response.end();
  }
  try {
    const body = await readFile(file);
    response.writeHead(200, { "content-type": TYPES[extname(file)] ?? "application/octet-stream", "cache-control": "no-store" });
    response.end(body);
  } catch {
    response.writeHead(404);
    response.end();
  }
}

export function start() {
  const root = join(workDir(), "web");
  const server = createServer((request, response) => respond(root, request, response));
  return new Promise((done, fail) => {
    server.once("error", fail);
    server.listen(PORT, "127.0.0.1", () => done({ stop: () => server.close() }));
  });
}

if (import.meta.url === `file://${process.argv[1]}`) {
  await start();
  console.log(`chat on ${ORIGIN}`);
}

// Serves the branded Element that install.sh built, with a stub homeserver that
// offers password login, until stopped.
//
//   CHAT_WORK=dir node tests/chrome/serve.mjs
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import { dirname, extname, join, normalize, resolve } from "node:path";
import { fileURLToPath } from "node:url";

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

const HOMESERVER = {
  "/_matrix/client/versions": { versions: ["v1.11"] },
  "/_matrix/client/v3/login": { flows: [{ type: "m.login.password" }] },
};

async function respond(root, request, response) {
  const path = decodeURIComponent(new URL(request.url, ORIGIN).pathname);
  if (HOMESERVER[path]) {
    response.writeHead(200, { "content-type": "application/json" });
    return response.end(JSON.stringify(HOMESERVER[path]));
  }
  if (path.startsWith("/_matrix/")) {
    response.writeHead(404, { "content-type": "application/json" });
    return response.end('{"errcode":"M_UNRECOGNIZED"}');
  }
  const file = normalize(join(root, path.endsWith("/") ? `${path}index.html` : path));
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

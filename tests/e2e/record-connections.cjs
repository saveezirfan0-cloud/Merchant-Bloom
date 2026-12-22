// Records every address the server connects to (N37: with nothing approved, nothing leaves).
//   CONNECTIONS_FILE=/tmp/c.txt NODE_OPTIONS="--require ./tests/e2e/record-connections.cjs" npm start
// Then run launch.mjs and read the file: only the app itself and its own database may be in it.
const net = require("node:net"), fs = require("node:fs"), connect = net.Socket.prototype.connect;
net.Socket.prototype.connect = function (...args) {
  const o = Array.isArray(args[0]) ? args[0][0] : args[0];
  const to = o && typeof o === "object" ? o.path ?? `${o.host ?? "localhost"}:${o.port}` : `${typeof args[1] === "string" ? args[1] : "localhost"}:${o}`;
  try { fs.appendFileSync(process.env.CONNECTIONS_FILE, to + "\n"); } catch { /* recording must not break the app */ }
  return connect.apply(this, args);
};

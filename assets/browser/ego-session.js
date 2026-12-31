// One process serves every command of a connection, one after the other. The
// `socket` to the worker is made in front of this (lib/browser_addon_live_ego.ml,
// which says why there is one process).
const AsyncFunction = (async () => {}).constructor;
// masc's own browser shows on its windows whether a command runs, and this
// process stays between them. ego lite has nothing of this name.
const working = globalThis.ego?.[Symbol.for("masc-browser.working")] ?? (() => {});
socket.setEncoding("utf8");
const received = [];
let pending = "", closed = false, ended = false, wake = () => {};
socket.on("data", chunk => { pending += chunk; let end; while ((end = pending.indexOf("\n")) >= 0) { received.push(pending.slice(0, end)); pending = pending.slice(end + 1); } wake(); });
const ownerGone = () => { if (closed) return; closed = true; socket.destroy(); process.exit(0); };
socket.once("end", ownerGone);
socket.once("close", ownerGone);
socket.once("error", ownerGone);
// This process belongs to one run of masc's own browser. Once that has ended,
// the next command needs another process, with the browser of then.
globalThis.ego?.[Symbol.for("masc-browser.ended")]?.then(() => { ended = true; wake(); });
while (true) {
  while (received.length === 0 && !closed && !ended) await new Promise(resolve => { wake = resolve; });
  if (closed || received.length === 0) break;
  const command = JSON.parse(received.shift());
  const runStopsAt = typeof command.leftMs === "number" ? Date.now() + command.leftMs : null;
  const lines = [];
  const log = (...parts) => { lines.push(parts.map(String).join(" ")); };
  working(true);
  try { await new AsyncFunction("console", "runStopsAt", command.script)({log}, runStopsAt); }
  catch (error) { lines.push("the script threw outside its frame: " + String(error && error.message || error)); }
  working(false);
  socket.write(JSON.stringify({id: command.id, lines}) + "\n");
}
// The last answer goes out first.
socket.end(() => { process.exit(0); });

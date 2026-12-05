#!/usr/bin/env node
import { spawn } from "node:child_process";
import { mkdir, mkdtemp, writeFile } from "node:fs/promises";
import { createRequire } from "node:module";
import { join, resolve } from "node:path";
import { performance } from "node:perf_hooks";
import { fileURLToPath, pathToFileURL } from "node:url";
import { parseArgs } from "node:util";

const options = {
  "sdk-dir": { type: "string" },
  "output-dir": { type: "string" },
  "binary": { type: "string" },
  "guest-shim": { type: "string" },
  "ssh-bootstrap": { type: "string" },
  // Passed to the shared SSH harness, which writes it to the isolated
  // server's runtime.toml.
  "ssh-disk-free-min-kib": { type: "string" },
  "help": { type: "boolean" },
};
const optional = ["help", "ssh-disk-free-min-kib"];
const { values } = parseArgs({ options });
const required = Object.keys(options).filter((key) => !optional.includes(key));
const missing = required.filter((key) => !values[key]);
if (values.help || missing.length) {
  console.log("Run two Keeper turns in a disposable Gondolin VM.");
  console.log(required.map((key) => `--${key} PATH`).join(" "));
  console.log("Optional: --ssh-disk-free-min-kib KIB");
  if (!values.help) {
    console.error(`Missing options ${missing.join(", ")}`);
    process.exitCode = 2;
  }
} else {
  await prove(values);
}

async function prove(args) {
  const sdk = createRequire(join(resolve(args["sdk-dir"]), "package.json"));
  const { VM, createHttpHooks } = await import(
    pathToFileURL(sdk.resolve("@earendil-works/gondolin")),
  );
  const destination = resolve(args["output-dir"]);
  await mkdir(destination, { recursive: true });
  const output = await mkdtemp(join(destination, "gondolin-workspace-"));
  const guestRoot = "/keeper-work";
  const smoke = fileURLToPath(new URL("./keeper-first-turn-smoke.py", import.meta.url));
  const { httpHooks } = createHttpHooks({ allowedHosts: ["dl-cdn.alpinelinux.org"] });
  const start = performance.now();
  const stop = new AbortController();
  const interrupt = () => stop.abort(new Error("Gondolin smoke interrupted"));
  process.once("SIGINT", interrupt);
  process.once("SIGTERM", interrupt);
  let vm;
  try {
    vm = await VM.create({ httpHooks, rootfs: { size: "2G" } });
    stop.signal.throwIfAborted();
    const ssh = await vm.enableSsh({ listenHost: "127.0.0.1", user: "root" });
    const sshReadyMs = performance.now() - start;
    const prepared = await vm.exec(
      `apk add --no-cache python3 git ripgrep && mkdir -p ${guestRoot}`,
    );
    if (prepared.exitCode !== 0) throw new Error(prepared.stderr);
    // Get the key through the SDK's guest console before using the TCP endpoint.
    const publicKey = await vm.exec(["/bin/cat", "/etc/ssh/ssh_host_ed25519_key.pub"]);
    if (publicKey.exitCode !== 0 || !publicKey.stdout.startsWith("ssh-ed25519 ")) {
      throw new Error("Gondolin did not provide its ED25519 host public key");
    }
    const pin = join(output, "known_hosts");
    await writeFile(pin, `[${ssh.host}]:${ssh.port} ${publicKey.stdout.trim()}\n`, {
      mode: 0o600,
      flag: "wx",
    });
    const config = join(output, "endpoint.toml");
    await writeFile(config, `[exec.ssh.endpoints.gondolin-proof]
host = ${JSON.stringify(ssh.host)}
port = ${ssh.port}
user = ${JSON.stringify(ssh.user)}
remote_root = ${JSON.stringify(guestRoot)}
identity_file = ${JSON.stringify(ssh.identityFile)}
known_hosts_file = ${JSON.stringify(pin)}
private_home = true
`, { mode: 0o600, flag: "wx" });
    await writeFile(join(output, "startup.json"), JSON.stringify({
      ssh_ready_ms: sshReadyMs,
      guest_prepared_ms: performance.now() - start,
    }) + "\n");
    stop.signal.throwIfAborted();
    const status = await new Promise((resolveStatus, reject) => {
      const child = spawn("python3", [smoke, "--backend", "remote_ssh",
        "--binary", resolve(args.binary),
        "--ssh-bootstrap", resolve(args["ssh-bootstrap"]),
        "--guest-shim", resolve(args["guest-shim"]),
        "--ssh-endpoint-config", config,
        "--output-dir", output,
        ...(args["ssh-disk-free-min-kib"] === undefined
          ? [] : ["--ssh-disk-free-min-kib", args["ssh-disk-free-min-kib"]]),
      ], { stdio: "inherit", signal: stop.signal, killSignal: "SIGINT" });
      child.once("error", (error) => {
        if (error.name !== "AbortError") reject(error);
      });
      child.once("exit", (code) => resolveStatus(stop.signal.aborted ? 130 : (code ?? 1)));
    });
    process.exitCode = status;
    console.log(output);
  } finally {
    try {
      await vm?.close();
    } finally {
      process.off("SIGINT", interrupt);
      process.off("SIGTERM", interrupt);
    }
  }
}

# Run Keeper tools in an external microVM

Use the [SSH endpoint profile](ssh-endpoints-runbook.md) when another runtime
owns the guest. A Keeper uses the endpoint's pinned SSH connection for
`Read`, `Write`, `Edit`, and `Execute`. MASC keeps the model connection,
credentials used for model calls, and conversation checkpoint on the server.
The VM operator owns provisioning, snapshots, and guest recovery.
For the choice between SSH, Docker, and MASC-managed guests, see
[Choose a Keeper sandbox](../KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox).

| Workload | Runtime | Example |
| --- | --- | --- |
| Local agent with installed tools that must survive a restart | [BoxLite](#boxlite-for-disk-restore) | [OpenAI Agents SDK persistence example](https://github.com/boxlite-ai/boxlite_openai_agents/blob/main/examples/02_persist_resume.py) |
| Multiple isolated workspaces on a Linux/KVM server | [CubeSandbox](#cubesandbox-for-linuxkvm-workspaces) | [Pi session pause and resume](https://github.com/TencentCloud/CubeSandbox/blob/v0.8.0/examples/pi-agent-integration/resume_pi_agent.py) |
| Host model client and one guest for built-in file and shell tools | [Gondolin](#gondolin-on-macos-or-linux) | [Pi tool delegation example](https://github.com/earendil-works/gondolin/blob/main/host/examples/pi-gondolin.ts) |
| Parallel candidate runs from a prepared VM | [smolvm](#smolvm-for-branching-a-prepared-guest) | [Branches and checkpoints](https://www.smolmachines.com/docs/introduction/concepts/forks-and-snapshots) |

## Prepare the MASC host and guest

Run the smoke commands from the repository checkout on the host that will
run MASC. Install OpenSSH and Python 3.11 or later there. Use the release
assets and checksums described in the [SSH endpoint runbook](ssh-endpoints-runbook.md#2-build-the-static-shim).

| Variable | Set it to |
| --- | --- |
| `MASC_BIN` | The MASC executable for this host |
| `MASC_SSH_BOOTSTRAP` | The SSH bootstrap executable from the same release, for this host |
| `MASC_LINUX_SHIM` | The static Linux shim from that release, for the guest's CPU architecture |
| `PROOF_DIR` | A local output directory, for example `$PWD/artifacts/keeper-external-vm` |

Use a disposable Linux guest with OpenSSH, Python 3, Git, and ripgrep.
Use a dedicated SSH identity and an account with root or non-interactive
sudo for bootstrap. Pick a writable guest filesystem for `remote_root`.
The guest kernel must support the shim's Landlock filesystem confinement for
effectful calls. See the [SSH prerequisites](ssh-endpoints-runbook.md#prerequisites).

## Verify a Keeper workspace over SSH

For a guest you already run, set `ENDPOINT_TOML` to a test file containing one
endpoint table. Replace the addresses and paths below with your setup. Use
existing absolute paths for `identity_file` and `known_hosts_file` on the MASC
host. Keep the client's public key alongside the private key at the same path
with the `.pub` suffix. Authorize it for the guest test account before running
the smoke. Populate the host pin with the guest's ED25519 public key from its
console or provider control session. For the forwarded address below, the
known-hosts entry starts with `[127.0.0.1]:2222 ssh-ed25519`.

```toml
[exec.ssh.endpoints.vm-test]
host = "127.0.0.1"
port = 2222
user = "masc-exec"
remote_root = "/srv/masc/keeper-work"
identity_file = "/absolute/path/to/test-identity"
known_hosts_file = "/absolute/path/to/test-known-hosts"
```

```sh
python3 scripts/keeper-first-turn-smoke.py \
  --backend remote_ssh \
  --binary "$MASC_BIN" \
  --ssh-bootstrap "$MASC_SSH_BOOTSTRAP" \
  --guest-shim "$MASC_LINUX_SHIM" \
  --ssh-endpoint-config "$ENDPOINT_TOML" \
  --output-dir "$PROOF_DIR"
```

The harness starts a temporary MASC server with a scripted loopback model. The
first turn writes, reads, edits, and executes a Python file in the guest.
The second turn reads and executes the edited file. The receipt records each
turn's guest path, boot ID, observed SSH route, endpoint, Execute tool-use ID,
shim receipts, chat duration, and conversation checkpoint. Use
`--between-turns /absolute/path/to/transition` to run a lifecycle transition
after MASC checkpoints the first turn. The
program receives the test Keeper name and must return only after the pinned
endpoint can accept the next connection. The harness writes each run to a new
directory. Keep the runtime's own lifecycle output with the Keeper receipt
when verifying a snapshot or restore.

The SSH test provisions the Keeper with the server's Keeper Up API. Use
`--startup-timeout` to give server readiness and provisioning more time, and
`--lifecycle-timeout` to give the lifecycle script more time on a busy host.

For a deliberately small disposable guest, pass `--ssh-disk-free-min-kib`
with the disk reserve needed for that run, to this harness or to the Gondolin,
BoxLite or CubeSandbox script, which passes it on. The harness writes it as
`[sandbox] ssh_preflight_disk_free_min_kib` into its isolated server's
runtime.toml, because the server reads that value from the file only.

### Read the run's evidence

Open the `ssh-workspace-*/receipt.json` produced by the shared harness. For a
Keeper pass, check `result = "PASS"`, `backend = "remote_ssh"`, and both
`execution_route` and `sandbox_applied` shim receipts from each turn. The
checkpoint trace ID should match across the two turns and its turn count should
advance. Check the guest path against the declared endpoint's Keeper root.

For a paused guest, compare the pre- and post-resume boot ID. For a disk
snapshot, check the restored file digest and dependencies after the guest
restarts. Keep the runtime's lifecycle receipt with the shared Keeper receipt
when reporting either result. Use the local output directory for generated
files and share the relevant proof in the PR. See [workspace storage](../guides/WORKSPACE-STORAGE.md#capture-and-prove).

## Gondolin on macOS or Linux

Follow the [runtime's system requirements](https://github.com/earendil-works/gondolin/tree/main/host)
and install the SDK in a dedicated directory on the MASC host.
The runner allocates a writable guest disk, prepares Python, reads the guest's
ED25519 public key through the SDK, then calls the shared SSH harness. The
workspace lives on the guest disk and the runner closes the VM on exit.

```sh
GONDOLIN_SDK_DIR="$PWD/artifacts/keeper-external-vm/gondolin-sdk"
mkdir -p "$GONDOLIN_SDK_DIR"
npm install --prefix "$GONDOLIN_SDK_DIR" '@earendil-works/gondolin@0.14.0'
node scripts/keeper-gondolin-workspace-smoke.mjs \
  --sdk-dir "$GONDOLIN_SDK_DIR" \
  --binary "$MASC_BIN" \
  --ssh-bootstrap "$MASC_SSH_BOOTSTRAP" \
  --guest-shim "$MASC_LINUX_SHIM" \
  --output-dir "$PROOF_DIR"
```

## BoxLite for disk restore

Set `BOXLITE_WHEEL` to the [BoxLite 0.16.0 wheel](https://github.com/boxlite-ai/boxlite/releases/tag/v0.16.0)
that matches the MASC host's OS, CPU, and Python version. The SDK example
installs a Python package, saves a disk snapshot,
changes the workspace and uninstalls the package, then proves the snapshot
restores both. The restore measurement includes stopping the box,
restoring its disk, restarting, and reading the result.

```sh
BOXLITE_SDK_ENV="$PWD/artifacts/keeper-external-vm/boxlite-sdk"
python3 -m venv "$BOXLITE_SDK_ENV"
"$BOXLITE_SDK_ENV/bin/python" -m pip install "$BOXLITE_WHEEL"
"$BOXLITE_SDK_ENV/bin/python" scripts/keeper-boxlite-snapshot-smoke.py --output-dir "$PROOF_DIR"
```

For the two-turn Keeper test, use the matching BoxLite v0.16.0 CLI and a
compatible raw Linux kernel with Landlock enabled. The runner uses the CLI's
[custom-kernel option](https://github.com/boxlite-ai/boxlite/blob/v0.16.0/docs/guides/custom-kernel.md)
and opens SSH through a loopback-only BoxLite tunnel. It reads the guest's SSH
key through the BoxLite console. The macOS arm64 v0.16.0 bundled kernel
reported Landlock ABI 0. The arm64 trial used the raw Linux 6.18.60 image from
`libkrunfw` in the [smolvm 1.38.2 release](https://github.com/smol-machines/smolvm/releases/tag/v1.38.2).

```sh
"$BOXLITE_SDK_ENV/bin/python" scripts/keeper-boxlite-workspace-smoke.py \
  --boxlite-cli "$BOXLITE_BIN" --kernel "$LANDLOCK_KERNEL" \
  --binary "$MASC_BIN" --ssh-bootstrap "$MASC_SSH_BOOTSTRAP" \
  --guest-shim "$MASC_LINUX_SHIM" --output-dir "$PROOF_DIR"
```

The runner installs Python and its `packaging` module in a disposable box.
After the Keeper's first turn, it takes a disk snapshot, overwrites the
Keeper's proof file, and removes the module. It restores the snapshot and
checks that the file's digest and the module version match the first turn.
The second Keeper turn reconnects over the same pinned SSH endpoint.

## CubeSandbox for Linux/KVM workspaces

Use the [CubeSandbox bare-metal deployment guide](https://github.com/TencentCloud/CubeSandbox/blob/v0.8.0/docs/guide/bare-metal-deploy.md)
to prepare a Linux/KVM node and a ready template. ARM64 hosts need an
available `/dev/kvm`. The x86-only PVM setup has its own prerequisites.
The [Pi example](https://github.com/TencentCloud/CubeSandbox/tree/v0.8.0/examples/pi-agent-integration)
sets up the agent against CubeSandbox's E2B API and reconnects to the same
sandbox after `pause()`.

Use E2B SDK 2.50.0 with CubeSandbox 0.8.0 and a ready Linux template.
This version falls within the [CubeSandbox 0.8.0 quickstart's SDK range](https://github.com/TencentCloud/CubeSandbox/blob/v0.8.0/examples/code-sandbox-quickstart/requirements.txt).
Set `E2B_API_URL` and `E2B_API_KEY` for the CubeSandbox deployment.
Follow the deployment guide for the template's envd setup and HTTPS CA.
Set `CUBE_TEMPLATE_ID` to the ready template's ID.
The lifecycle example checks that the service reports one guest as paused
while the other advances. After resume it checks the original guest's file,
RAM-resident marker, and boot ID.

```sh
CUBE_SDK_ENV="$PWD/artifacts/keeper-external-vm/cube-sdk"
python3 -m venv "$CUBE_SDK_ENV"
"$CUBE_SDK_ENV/bin/python" -m pip install 'e2b==2.50.0'
"$CUBE_SDK_ENV/bin/python" scripts/keeper-cubesandbox-resume-smoke.py \
  --template "$CUBE_TEMPLATE_ID" --output-dir "$PROOF_DIR"
```

To include a Keeper, supply an endpoint setup command. CubeSandbox's E2B
lifecycle API manages pause and resume. The pinned SSH endpoint carries the
Keeper's filesystem and shell tools.

```sh
"$CUBE_SDK_ENV/bin/python" scripts/keeper-cubesandbox-resume-smoke.py \
  --template "$CUBE_TEMPLATE_ID" --output-dir "$PROOF_DIR" \
  --keeper-endpoint-command "$CUBE_SSH_SETUP" \
  --binary "$MASC_BIN" --ssh-bootstrap "$MASC_SSH_BOOTSTRAP" \
  --guest-shim "$MASC_LINUX_SHIM"
```

Include the guest tools and OpenSSH in the template. Declare the SSH port
with an [`--expose-port` flag](https://github.com/TencentCloud/CubeSandbox/blob/v0.8.0/docs/guide/tutorials/template-from-image.md).
Set `CUBE_SSH_SETUP` to an executable on the MASC host. The runner passes two
arguments in order, the first sandbox ID and the path where it expects
the endpoint TOML.

1. Use the CubeSandbox control session for that sandbox ID to start SSH for the
   test account, authorize the test public key, and read the guest's ED25519
   host public key. If the setup executable uses the E2B SDK, give it the
   interpreter in `CUBE_SDK_ENV`.
2. Resolve the SSH address from the assigned port mapping or the guest's
   reachable TAP address. Write an endpoint table using the
   [shared example](#verify-a-keeper-workspace-over-ssh). Set both key paths
   explicitly to existing absolute paths on the MASC host. Pin the guest key
   at the address the host will dial.
3. Run E2B commands that check the Keeper file's digest as the SSH workspace
   account or an already-authorized reader. Keep the workspace's directory
   permissions in place.

CubeSandbox can allocate a different host-port mapping on resume. Traffic
to the host-port mapping enters through the node's network ingress. When
running the smoke test on the owning Cubelet node, take the guest's
`sandboxIP` from the
[exposed-port API](https://github.com/TencentCloud/CubeSandbox/blob/v0.8.0/docs/guide/sandbox-to-sandbox.md#option-2-node-host-port-mapping-hostiphostport)
and verify that the address and guest SSH port survive resume. If the
address can move, give MASC a stable TCP address through a forwarder. On
the owning node, refresh `sandboxIP` after resume and forward to the guest
SSH port. From another node, refresh and use the reported host-port
mapping. Keep the guest host-key pin for both turns.

Check the [SSH shim's Effect capability](ssh-endpoints-runbook.md#5-verify-and-upgrade)
before running the smoke test. The CubeSandbox 0.8.0 ARM64 KVM kernel used
in the one-click package has Landlock disabled. Use a Cube-compatible guest
kernel with Landlock enabled.

Before installing the shim, the harness verifies a challenge written into
the first guest through the control session. It checks that challenge again
after reconnecting. The lifecycle callback checks the Keeper's proof file
through CubeSandbox before and after resume.

## smolvm for branching a prepared guest

Use [smolvm 1.38.2](https://github.com/smol-machines/smolvm/releases/tag/v1.38.2).
The script starts a branchable Alpine VM and creates four children from one
checkpoint. It verifies each child's inherited and changed disk and tmpfs bytes,
advances the live source, and restores the earlier state in a new VM. The receipt
records separate durations for branching, saving, unpacking, and starting.

```sh
python3 scripts/keeper-smolvm-branch-smoke.py \
  --smolvm "$SMOLVM_BIN" --output-dir "$PROOF_DIR"
```

For a Keeper endpoint, use an SSH listener in the guest with a
[loopback-published port](https://www.smolmachines.com/docs/introduction/concepts/isolation-networking-credentials).
Give concurrently running branches separate endpoint identities and work
directories.

To restore the Keeper's own endpoint between turns, pass
`--between-turns /absolute/path/to/smolvm-restore` to the
[shared SSH harness](#verify-a-keeper-workspace-over-ssh). Save the following
as an executable hook and replace the sample names and paths. Use VM names
and a checkpoint path reserved for the test. Stop the source before starting
the guest with its identity. Set `SMOLVM_STATE_DIR` to the absolute state
directory used by the running source VM. The harness gives the restore hook
a temporary home directory.

```sh
#!/bin/sh
set -eu

SMOLVM_BIN=/absolute/path/to/smolvm
SMOLVM_STATE_DIR=/absolute/path/to/smolvm-state
SOURCE=keeper-smoke-source
RESTORED=keeper-smoke-restored
CHECKPOINT=/absolute/path/to/keeper-smoke.smolcheckpoint

"$SMOLVM_BIN" machine checkpoint --state-dir "$SMOLVM_STATE_DIR" \
  --name "$SOURCE" --output "$CHECKPOINT"
"$SMOLVM_BIN" machine stop --state-dir "$SMOLVM_STATE_DIR" --name "$SOURCE"
"$SMOLVM_BIN" machine create --state-dir "$SMOLVM_STATE_DIR" \
  --name "$RESTORED" --from "$CHECKPOINT" --keep-identity
SMOLVM_PUBLISH_ADDR=127.0.0.1 "$SMOLVM_BIN" machine start \
  --state-dir "$SMOLVM_STATE_DIR" --name "$RESTORED"
```

Before the lifecycle script exits, check the restored guest over the same SSH
host, port, identity file, and host key from the endpoint TOML.

## Move a Keeper to the verified endpoint

1. Pause the Keeper and wait for in-flight writes to finish before copying
   files. Retain the current sandbox settings and work root so you can
   return to them if the cutover fails.
2. Declare and bootstrap the endpoint using the
   [SSH endpoint runbook](ssh-endpoints-runbook.md#1-declare-the-endpoint).
   Copy needed workspace files to the Keeper's new root.
3. Select `remote_ssh` and the endpoint using the
   [migration procedure](ssh-endpoints-runbook.md#4-create-or-migrate-a-keeper).
   Resume the Keeper for a real read and a small write or command. Check
   the observed route before retiring the previous workspace.
4. If the check fails, pause the Keeper again, let writes finish, and preserve
   any work already written to the new root. Restore the previous settings,
   then resume and verify the Keeper in its original root.

## Diagnose a failed run

| What you see | Where to look |
| --- | --- |
| SSH stops working after a resume | Compare the guest ID, host and guest ports, and pinned key with the original endpoint. For a changed CubeSandbox ingress port, refresh the upstream address of the stable forwarder. |
| `effect_box_unsupported` or a missing `sandbox_applied` receipt | Check the guest kernel's Landlock support and the release-matched shim using [Verify and upgrade](ssh-endpoints-runbook.md#5-verify-and-upgrade). |
| E2B raises `KeyError: pausedRetentionSeconds` against CubeSandbox 0.8.0 | Run the case from the E2B 2.50.0 environment above. |
| CubeSandbox create returns HTTP 408 | Inspect the matching creation in CubeMaster and Cubelet logs for scheduling or guest-agent reconnect failures. Check reported node readiness and system-disk usage before another create. |

On a Linux one-click CubeSandbox node, use `cubeopscli node list --json` to
inspect node readiness and disk usage. If Cubelet repeatedly reports refused
CubeEgress connections during TAP cleanup, check the CubeEgress service and
its [admin health endpoint](https://github.com/TencentCloud/CubeSandbox/blob/v0.8.0/deploy/one-click/scripts/systemd/cube-egress-postcheck.sh)
on that node. The stock admin listener is `127.0.0.1:9091`.

After a run, confirm the test guests have stopped or been removed through
their runtime. Keep any checkpoints needed for inspection and remove
disposable ones when finished.

# Run Keeper tools in an external microVM

Use the [SSH endpoint profile](ssh-endpoints-runbook.md) when another runtime
owns the guest. A Keeper uses the endpoint's pinned SSH connection for
`Read`, `Write`, `Edit`, and `Execute`. MASC keeps the model connection,
credentials used for model calls, and conversation checkpoint on the server.
The VM operator owns provisioning, snapshots, and guest recovery.

| Workload | Runtime | Example |
| --- | --- | --- |
| Local agent with installed tools that must survive a restart | BoxLite | [OpenAI Agents SDK persistence example](https://github.com/boxlite-ai/boxlite_openai_agents/blob/main/examples/02_persist_resume.py) |
| Multiple isolated workspaces on a Linux/KVM server | CubeSandbox | [Pi session pause and resume](https://github.com/TencentCloud/CubeSandbox/blob/v0.8.0/examples/pi-agent-integration/resume_pi_agent.py) |
| Host model client and one guest for built-in file and shell tools | Gondolin | [Pi tool delegation example](https://github.com/earendil-works/gondolin/blob/main/host/examples/pi-gondolin.ts) |
| Parallel candidate runs from a prepared VM | smolvm | [Branches and checkpoints](https://www.smolmachines.com/docs/introduction/concepts/forks-and-snapshots) |

## Verify a Keeper workspace over SSH

Use a disposable Linux guest with Python 3, OpenSSH, a dedicated SSH account or
key, and the architecture-matched static `masc-exec-shim` from your MASC release.
The guest kernel must support the shim's Landlock filesystem confinement for
effectful calls.
Set `remote_root` on a writable guest filesystem with enough free space for the
[SSH preflight](ssh-endpoints-runbook.md#failure-modes). Populate a dedicated
`known_hosts_file` from the guest console or the provider's public host-key
record. See [SSH bootstrap](ssh-endpoints-runbook.md) for account and shim
requirements.

Set `ENDPOINT_TOML` to a file containing one
`[exec.ssh.endpoints.<name>]` table.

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

For a deliberately small disposable guest, set
`MASC_KEEPER_SSH_PREFLIGHT_DISK_FREE_MIN_KIB` to the disk reserve needed for
that run. The harness forwards this existing MASC setting to its isolated
server.

## Gondolin on macOS or Linux

Install `@earendil-works/gondolin@0.14.0` in a dedicated Node package
directory and use the [runtime's system requirements](https://github.com/earendil-works/gondolin/tree/main/host).
The runner allocates a writable guest disk, prepares Python, reads the guest's
ED25519 public key through the SDK, then calls the shared SSH harness. The
workspace lives on the guest disk and the runner closes the VM on exit.

```sh
node scripts/keeper-gondolin-workspace-smoke.mjs \
  --sdk-dir "$GONDOLIN_SDK_DIR" \
  --binary "$MASC_BIN" \
  --ssh-bootstrap "$MASC_SSH_BOOTSTRAP" \
  --guest-shim "$MASC_LINUX_SHIM" \
  --output-dir "$PROOF_DIR"
```

## BoxLite for disk restore

Install the [BoxLite 0.16 Python SDK](https://github.com/boxlite-ai/boxlite/releases/tag/v0.16.0)
in a dedicated environment with a matching host architecture and Python
version. This SDK example installs a Python package, saves a disk snapshot,
changes the workspace and uninstalls the package, then proves the snapshot
restores both. The restore measurement includes stopping the box,
restoring its disk, restarting, and reading the result.

```sh
python3 scripts/keeper-boxlite-snapshot-smoke.py --output-dir "$PROOF_DIR"
```

For the two-turn Keeper test, use the matching BoxLite v0.16.0 CLI and a
compatible raw Linux kernel with Landlock enabled. The runner uses the CLI's
[custom-kernel option](https://github.com/boxlite-ai/boxlite/blob/v0.16.0/docs/guides/custom-kernel.md)
and opens SSH through a loopback-only BoxLite tunnel. It reads the guest's SSH
key through the BoxLite console. The macOS arm64 v0.16.0 bundled kernel
reported Landlock ABI 0. The arm64 trial used the raw Linux 6.18.60 image from
`libkrunfw` in the [smolvm 1.38.2 release](https://github.com/smol-machines/smolvm/releases/tag/v1.38.2).

```sh
python3 scripts/keeper-boxlite-workspace-smoke.py \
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
The lifecycle example checks that the service reports one guest as paused
while the other advances. After resume it checks the original guest's file,
RAM-resident marker, and boot ID.

```sh
python3 scripts/keeper-cubesandbox-resume-smoke.py \
  --template "$CUBE_TEMPLATE_ID" --output-dir "$PROOF_DIR"
```

To include a Keeper, supply an endpoint setup command. CubeSandbox's E2B
lifecycle API manages pause and resume. The pinned SSH endpoint carries the
Keeper's filesystem and shell tools.

```sh
python3 scripts/keeper-cubesandbox-resume-smoke.py \
  --template "$CUBE_TEMPLATE_ID" --output-dir "$PROOF_DIR" \
  --keeper-endpoint-command "$CUBE_SSH_SETUP" \
  --binary "$MASC_BIN" --ssh-bootstrap "$MASC_SSH_BOOTSTRAP" \
  --guest-shim "$MASC_LINUX_SHIM"
```

Declare the guest's SSH port with a [repeated `--expose-port` flag](https://github.com/TencentCloud/CubeSandbox/blob/v0.8.0/docs/guide/tutorials/template-from-image.md)
when building the template. The setup command receives the first sandbox ID
and a path for its endpoint TOML. It prepares SSH with a test identity and
reads the guest's ED25519 host public key through the CubeSandbox control
session. Write the address MASC will dial and pin that key at the address.
The endpoint TOML must explicitly set `identity_file` and
`known_hosts_file` to existing files using absolute paths on the machine
running the smoke test. The smoke test checks both before starting MASC.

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
kernel with Landlock enabled and give the E2B command user read access to
the private Keeper workspace.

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

To restore the Keeper's own endpoint between turns, run the shared SSH
harness with a lifecycle script that saves the running source and starts the
checkpoint with the source identity. This sequence assumes that both VM names
and the checkpoint path belong to the test.

```sh
smolvm machine checkpoint --name "$SOURCE" --output "$CHECKPOINT"
smolvm machine stop --name "$SOURCE"
smolvm machine create --name "$RESTORED" --from "$CHECKPOINT" --keep-identity
SMOLVM_PUBLISH_ADDR=127.0.0.1 smolvm machine start --name "$RESTORED"
```

Before the lifecycle script exits, check the restored guest over the same SSH
host, port, identity file, and host key from the endpoint TOML. Set the
source, restore, and checkpoint paths inside the script so it can run with
the harness's isolated environment.

# Compute jobs for Keepers

A Keeper submits an argv and optional input artifacts to a Linux Firecracker
worker. It can submit several jobs, continue its turn, use job IDs to check
progress, cancel its own jobs and retrieve results. Jobs that fit the
operator's CPU and memory allocation can run in parallel in separate VMs.

The worker starts a VM when a job is admitted, with a fresh work disk and
no network. It saves the command receipt, logs and requested output files
in SQLite before releasing the VM. It does not need the Mac connection
open while a job runs. A failed cleanup keeps its capacity reserved until
the Linux worker confirms release. If the worker restarts during a VM run,
it records the uncertain outcome and releases that generation. The work
disk remains available for operator investigation.

## Linux worker

Use a dedicated non-root Linux account with KVM and an imported trusted
Firecracker image. Follow the [Firecracker host setup](../../docs/guides/FIRECRACKER.md)
and build the launcher zipapp from the MASC checkout. Install a Linux
`masc-exec-shim` whose embedded clean source identity you can verify. The worker
pins this identity when opening the guest agent, separately from the Mac
MASC binary. Choose an image with the tools the jobs need, including
`sh`, `cat`, `mkdir`, `readlink` and `head`.

Save a worker configuration under the Linux account. Replace the paths,
image, shim source and Keeper names with values from that installation.

```toml
worker_id = "linux-arm64"
state_dir = "/home/compute/.local/state/masc-compute"
shim_path = "/home/compute/bin/masc-exec-shim"
shim_source = "REPLACE_WITH_FULL_COMMIT/clean"
keepers = ["builder"]
max_cpus = 2
max_memory_mib = 2048
max_queued = 8
answer_timeout_sec = 120

[profiles.arm64]
image = "keeper-arm:v1"
cpus = 1
memory_mib = 768
work_size = "2g"
timeout_sec = 600
```

Create the parent of the private state directory first. Start the worker
with `masc-firecracker compute-serve /absolute/path/to/compute.toml` under
a service supervisor that runs as the same account. Use the worker cleanup
and state paths as they are across restarts. Each logical Mac installation
needs its own worker state directory and SSH credential.

Authorize the Mac's dedicated public key with a restricted forced command
in the Linux account's `authorized_keys`. The command path and state path
come from the configured Linux installation.

```text
restrict,command="/home/compute/bin/masc-firecracker compute-request /home/compute/.local/state/masc-compute" ssh-ed25519 YOUR_MAC_PUBLIC_KEY
```

The guest receives the command, declared input files and a private work
directory. It gets no SSH signing key, MASC token, host mounts or network
credentials. Keep the Linux job database private. It holds input bytes
while a job waits or runs, and retained results after completion.

## Enable in MASC

Use the active MASC config root for your workspace, for example
`~/me/.masc/config/lane-addons/compute.toml`. An operator points the
declaration to the package on the Mac. The package and its sibling
`addons/protocol.py` belong in an operator-managed checkout and the server
needs Python 3.11 or newer on its PATH.

```toml
id = "compute"
run_id = "compute"
manifest_path = "/path/to/masc/addons/compute/lane.toml"
operator_authority = true
arguments = [
  "--host", "linux.example",
  "--user", "compute",
  "--identity", "/path/to/compute.key",
  "--known-hosts", "/path/to/compute.known_hosts",
  "--worker-id", "linux-arm64",
]

[binding]
sources = []
```

The key and host-key pin must already be installed and verified. Use
`--port` if the endpoint uses a nonstandard SSH port. The Lane checks
access before passing input artifacts through, and the worker checks the
authenticated Keeper name against the Linux configuration. Grant the
worker's SSH key only to the MASC host for this installation.

## Give a Keeper a persistent working directory on demand

The Linux worker can also serve an ordinary MASC `remote_ssh` endpoint.
Choose this for a Keeper that needs its files across commands and across
boots. Its Write, Edit, Read and Execute tools keep using the usual Keeper
permissions and exec shim. Single and grouped Compute jobs still start on
clean disks and take only their declared inputs.

Add one declaration to the worker TOML per workspace. The table name must
equal the Keeper's directory name below `/masc-work`. The profile supplies the
image, CPU and RAM at boot. Include GNU coreutils `/usr/bin/sync` with
`-f` support in that image. The worker checks it before the first channel
and flushes the work filesystem again after the last channel, before stopping
the VM. Choose the disk size once, allowing enough free
space for the MASC SSH preflight. Changing a disk size does not resize an
existing disk. Use the synchronous work mount from the
[Firecracker guest init](../../scripts/firecracker/masc-init).

```toml
[workspaces.builder]
profile = "arm64"
work_size = "2g"
idle_sec = 300
```

Restart the worker after draining existing work. Make a **separate key**
for this workspace. Install its public half under the same Linux account
as the service with this forced command. Keep the existing job and operator
keys separate. Only the service needs KVM access.

```text
restrict,command="/home/compute/bin/masc-firecracker workspace-request /home/compute/.local/state/masc-compute builder" ssh-ed25519 PUBLIC_KEY_FOR_BUILDER
```

On the MASC host, use the matching private key and pin the SSH host key in
the endpoint's usual files. In `<base-path>/.masc/config/runtime.toml`:

```toml
[exec.ssh.endpoints.builder-vm]
host = "linux.example"
user = "compute"
identity_file = ".masc/ssh/builder-vm.key"
known_hosts_file = ".masc/ssh/known_hosts.d/builder-vm"
remote_root = "/masc-work"
```

In `<base-path>/.masc/config/keepers/builder.toml`:

```toml
[keeper]
sandbox_profile = "remote_ssh"
remote_endpoint = "builder-vm"
network_mode = "inherit"
```

SSH connects to the Linux host. The guest itself has no network interface
apart from loopback. Use a dedicated endpoint for each Keeper. The forced
command accepts only the standard shim protocol, without tenant paths or an
interactive login shell. The first access, including a real shim probe, boots
the guest. The SSH master can stay connected across VM stops. Every active
command holds a lease until its channel closes. Background processes outside
that channel cannot hold the VM. Keep important files in the work directory.
Memory, temporary files and running processes disappear on stop. If the
agent is unreachable, reports an I/O error or times out during a flush,
the worker retains the disk and logs unconfirmed
writeback even after it releases the VM. Check recent output against its
source or rebuild it. A later successful sync cannot restore lost bytes.

### One workspace pool for new Keepers

On a supported Mac, the [installer](../../docs/INSTALL.md#firecracker-workspaces-on-apple-silicon)
can prepare this configuration. For a dedicated Linux worker, use a guest
image with GNU `/usr/bin/sync -f` support. Replace the individual `[workspaces.*]`
entries with one template. Keep the profile and resource limits. A worker
offering only workspaces can set `keepers = []` to admit no compute jobs.

```toml
[workspace_pool]
profile = "linux"
work_size = "2g"
idle_sec = 30
```

Use a separate worker state directory and a separate SSH key held only by
the MASC server. This key can select any Keeper in this pool. Give each
independent MASC workspace its own pool, state and key. Never give that
key to an individual Keeper or add it to a guest image.

```text
restrict,command="/home/compute/bin/masc-firecracker workspace-pool-request /home/compute/.local/state/masc-pool" ssh-ed25519 PUBLIC_KEY_FOR_SERVER
```

On the corresponding MASC endpoint, keep `remote_root = "/masc-work"`
and add `workspace_pool = "firecracker"`. Set `default_for_new_keepers = true`
on at most one such endpoint. The server binds each SSH channel to the
Keeper principal. Each Keeper gets a separate persistent disk. A request
can select neither the profile nor the worker's launch command.

With a default, `masc keeper-create --name builder --instructions 'Review local files.'`
uses create-only admission. The dashboard offers the same selection. The
saved declaration names the SSH endpoint. Explicit sandbox choices and
existing declarations stay in place.

The guests of a pool cannot reach the internet until its worker is told to
open. For a pool that you set up yourself, run `masc-internet on` over SSH with
the endpoint's own key, then set `internet = true` on the endpoint. The worker
follows only the command. The key tells Keepers what to expect. A guest then
reaches public addresses through the proxy that `https_proxy` names. The worker
still refuses its own addresses and every private network. To close it, run
`masc-internet off`, which ends open connections, and remove the key. The worker
keeps its state across restarts. Compute jobs have no network in either case.

To stop assigning this pool automatically, set `default_for_new_keepers = false`.
Keep the endpoint, key and worker available to its existing Keepers.

### Workspace limits and recovery

The command holds its normal Keeper timeout. The worker reserves the same
CPU and memory for a workspace as for a job of that profile, once per VM.
Other work can reclaim an idle workspace before its idle interval ends.
Cold starts leave room for queued jobs that fit after idle VMs return.
On a worker restart each leftover guest holds its actual CPU and memory
while the worker reclaims it, even if
its profile has changed. Other work can use the remaining capacity.
When all capacity is active, the SSH request waits for a slot before any
shim input is sent. After fitting jobs, the worker serves workspace owners
in arrival order. A smaller request can use spare resources while a larger
one cannot fit even after idle guests return. Channels for one owner share
one VM. The previous VM holds its reservation until teardown is confirmed.

`max_queued` limits waiting Keepers and queued jobs separately. A Keeper's
connections share one place until the last leaves or a guest starts.
Waiting for that Keeper's own boot or disk release uses no queue place.
A full workspace queue refuses new owners that need to wait. If a queued Keeper
can already start with returned capacity, it gets to claim its slot before the
worker decides whether the queue is still full. Owners still waiting keep their
places even when another client arrives during the handoff. Existing users can still share a
running VM. A terminal can only attach to the confirmed running generation.
MASC limits SSH channels on each Keeper's connection while the guest starts.
Commands take the shared endpoint slot only once the guest is ready, before
the first input byte. Both limits use `max_concurrent_sessions`.

When a Keeper tool opens a pool master or refreshes readiness on an
existing one, the server sends `+` on the opening channel's stdin. If
the worker sees it when the probe finishes, the VM stays with the tool
through the directory, tool and disk checks until its first payload
channel is ready or the caller leaves. The server sends `-` on a new
master or closes the temporary probe channel on an existing master.
The guest never sees these bytes. A disconnect or timeout also releases
the probe. Even if the caller stalls, the worker waits at most one
configured `idle_sec` interval. On an existing master the server also
limits the temporary channel to `answer_timeout_sec` after the reply.
If a session is refused or silent, the next call opens a new master
and any other commands already on the old one can finish.
A standalone probe or a late marker leaves
the guest eligible for immediate reuse by another Keeper. The master
itself can remain open through an idle stop.

Closing SSH, the caller's readiness timeout or stopping the worker drops the
wait. Workspace requests are never persisted or replayed. The operator's
`workspace_overview` reports `capacity.workspace_queue.waiting` and `limit`
as Keepers, separate from `queued_jobs`. An interrupted
command with no result must be inspected before repeating it. If a warm VM
disappeared before SSH received a guest channel, the worker can replace it
once before any command input is sent.

Watch the service log and the capacity in `compute_profiles`. On Linux, the
workspace inventory is keyed by the absolute worker state directory with
`/workspaces` appended. The job inventory uses the state directory itself.

```sh
# Use the absolute state_dir from the worker TOML without a trailing slash.
state_dir=/home/compute/.local/state/masc-compute
workspace=$(printf '%s' "$state_dir/workspaces" | md5sum | cut -d' ' -f1)
masc-firecracker list --workspace "$workspace"
```

If a release remains unconfirmed, inspect the worker logs, free space and
the current generation. The worker keeps retrying while it holds that
slot. For a stuck VM, stop new requests, verify no channels are in use
and check the generation again. As a last resort the operator can remove
only that generation. This can lose unwritten data. The work volume stays
on disk and the next release attempt can return the slot.

```sh
masc-firecracker delete --force --workspace "$workspace" --keeper builder \
  --generation "$generation" builder
```

To verify a rollout, write a file in the new Keeper, wait for the workspace
to be returned, then edit that same file and read it on a new generation.
For a rollback, drain requests, restore the old endpoint declaration and
remove the workspace entry before restarting the worker. This preserves the
disk. No files or logins are copied from another endpoint automatically.

## Manage from the Dashboard

Install a second SSH key on the MASC host for the operator console. Pin
the same Linux host key. Add this separate public key to the Linux
account with the operator-only forced command and the same state path.

```text
restrict,command="/home/compute/bin/masc-firecracker compute-operator /home/compute/.local/state/masc-compute" ssh-ed25519 YOUR_OPERATOR_PUBLIC_KEY
```

Add `"--operator-identity", "/path/to/compute-operator.key"` to the
Dashboard installation's arguments. Open **Lanes → Add-ons**, select
the Compute installation, and open its details as a workspace operator.
The panel lists each job's Keeper, profile and phase. Open a job to see
its command receipt, VM generation, available downloads and cancellation.
Use **작업 새로고침** to check for changes and confirm release after cancelling.
**Lanes → Patchbay** still shows passage of the completion signal.

Open **프로필과 자원 한도** to edit the worker's CPU, memory and queue
limits or the image, CPU, memory, disk and timeout of each declared
profile. The Linux TOML defines the allowed images, profile names and
the capacity, work disk and timeout ceilings. Saved settings take
effect for new submissions and survive service restarts. Jobs already
submitted keep their original profiles. The Dashboard rejects a capacity
change that would strand a queued job. Editing the Linux profile or ceiling
declarations resets the saved settings. When the worker restarts under a
lower CPU or memory ceiling, queued jobs that cannot fit fail before a guest
starts and the Keeper receives the completion. Queued jobs that fit can
still run with their submitted profiles.

## Use from a Keeper

1. Call `compute_profiles` to check this Keeper's access. A worker that
   recognizes the request but does not grant access returns
   `{"access":"not_granted","profiles":[]}`. Stop there. No job exists and
   the response discloses no capacity or notification settings. A wrong
   worker ID remains an error. With access granted, the reply lists the
   profiles, available CPU and memory, queue slots and notifications. Install
   the updated worker on Linux as well as the add-on. Older workers can
   omit `access` on success and report an error for denied discovery.
2. Call `compute_submit` with a profile, a stable request ID, argv and
   optional inputs and output names. For independent work on multiple VMs
   use `compute_group_submit`. If a reply is lost, reuse the exact request
   ID and request body.
3. Call `compute_status` with the returned job ID. A `finished` job has a
   confirmed VM release. A `releasing` job has a recorded outcome and may
   still hold capacity. If a job reports `outcome_unknown`, inspect its
   evidence before submitting any replacement.
4. Call `compute_result_file` with a name from the job's file list, such
   as `stdout` or `files/report.txt`. Requested output paths such as
   `report.txt` work as well. MASC saves a blob the Keeper can
   materialize through `keeper_artifact_transfer`. Output files missing
   or larger than the transfer limit are reported and the worker retains
   the work disk. Stdout and stderr carry explicit truncation flags.
5. Call `compute_cancel` to cancel a queued or running job. Check its
   status for confirmed VM release.

Input files are bounded to 2 MiB total and each retained file transfer
to 2 MiB so it fits in the Lane's base64 response frame. Retained logs
and results remain available after the VM shuts down. Watch the Linux
state directory's disk use and remove retained records only according to
your site's retention policy.

The compute tools use the existing MASC tool approval path. Job progress
and results are available by ID. A Keeper can finish gathering results
in its next turn even when the Mac or the Add-on worker was restarted.

## Run several machines from one Keeper

The installed `compute-orchestration` skill describes when to use a group,
how to stage inputs and how to resume from a completion. The Keeper chooses
the independent work units. For example, it can submit these arguments to
`compute_group_submit` on a worker with an `arm64` profile.

```json
{
  "request_id": "experiment-42",
  "jobs": [
    {"name": "baseline", "profile": "arm64", "argv": ["/bin/sh", "-c", "echo $((12 * 12)) > result"], "outputs": ["result"]},
    {"name": "variant", "profile": "arm64", "argv": ["/bin/sh", "-c", "echo $((13 * 13)) > result"], "outputs": ["result"]}
  ]
}
```

Each name must be unique within its group. The worker queues every member in
one transaction or refuses the whole submission. Each member uses one queue
slot until it starts. The worker starts as many VMs as its CPU and memory
allow, then starts waiting jobs as VMs are released. A group can span
several waves within the queue limit. MASC accepts up to 2 MiB of distinct
input artifacts across the entire group. The SSH frame must fit in 4 MiB,
including a base64 copy for each place an input is used. Split large
requests into smaller groups before submission.

Use `compute_group_status` or `compute_group_cancel` with the returned
`group_id`. Each member also has a job ID for inspection, cancellation and
file collection. The Dashboard lists each job as `experiment-42/baseline`
or `experiment-42/variant`. A group reports `finished` once every member
has released its VM. An uncertain result takes precedence over a failure,
then a cancellation. Inspect the individual jobs for details.

## Wake the submitting Keeper

Deploy the Add-on and the Linux launcher together. If a forced SSH command
fails, check that the launcher accepts `masc-compute-v2` on the Keeper key
and `masc-compute-operator-v2` on the operator key. Configure
`--operator-identity` for the batch completion read
and give each participating Keeper its own `masc_v1`
webhook input in MASC. Connect that input to that Keeper's Patchbay inbox
with waking enabled. Point the compute Add-on at a private TOML file
using the installation argument `--completion-routes`. Each route must
identify a separate binding and its owner-only signing file.
With the bundled Webhook Add-on, give each binding a distinct output ID and
connect that output to its Keeper. Multiple bindings can share one installation.

```toml
[[route]]
keeper = "builder"
port = 8935
installation = "compute-ready"
binding = "builder"
key_file = "/absolute/path/to/workspace/.masc/secrets/lane-webhooks/compute-ready/builder/signing"
```

The Add-on signs a local event containing the settled job ID, request ID
and outcome. Its delivery ID stays the same across retries and restarts.
The Linux worker marks the event retained only after MASC acknowledges
that exact event. The Keeper wakes through its Patchbay connection and
reads the retained result by job ID. Logs, command arguments and file
contents stay out of the wake event.

One operator request checks all configured routes. A failed read leaves
pending completions available for the next batch read. A group produces
one `compute_group_finished` event with its group ID, request ID and outcome
after every member settles. An individual submission produces one
`compute_finished` event. Acknowledgements use the submitting Keeper's
scoped connection.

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

1. Call `compute_profiles` to see the profiles, CPU and memory available,
   free queue slots and whether completion notifications are configured.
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

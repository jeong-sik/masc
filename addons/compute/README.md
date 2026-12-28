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
`sh`, `cat`, `mkdir`, `realpath` and `head`.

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

## Use from a Keeper

1. Call `compute_profiles` to see the available profiles.
2. Call `compute_submit` with a profile, a stable request ID, argv and
   optional inputs and output names. Use two request IDs for two
   independent jobs. If a reply is lost, reuse the exact request ID and
   request body.
3. Call `compute_status` with the returned job ID. A `finished` job has a
   confirmed VM release. A `releasing` job has a recorded outcome and may
   still hold capacity. If a job reports `outcome_unknown`, inspect its
   evidence before submitting any replacement.
4. Call `compute_result_file` with a name from the job's file list, such
   as `stdout` or `files/report.txt`. MASC saves a blob the Keeper can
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

## Wake the submitting Keeper

For automatic delivery, give each participating Keeper its own `masc_v1`
webhook input in MASC. Connect that input to that Keeper's Patchbay inbox
with waking enabled. Point the compute Add-on at a private TOML file
using the installation argument `--completion-routes`. Each route must
identify a separate binding and its owner-only signing file.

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

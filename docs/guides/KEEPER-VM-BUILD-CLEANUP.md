# Keeper VM build cleanup

The MASC server owns artifact cleanup through each Keeper's Owner mailbox.
`Server_keeper_build_maintenance` runs under the server root switch. The
`[workspace_cleanup]` table of `runtime.toml` holds `builds` (default true),
`interval_sec` (one hour), and `builds_retention_sec` (one day). A saved value
holds from the next pass on. These are artifact-retention settings, not time
limits on Keeper work or durable tasks.

The first pass runs one maintenance pulse after the server starts
(`[maintenance] pulse_interval_sec` in `runtime.toml`, one minute as
shipped), and each later pass
follows the one before it by the interval. A server restarted within the
interval still passes once.

The same pass sweeps each Remote_ssh Keeper's workspace root on its endpoint
when `workspace_cleanup.remote` (default true) is on, with
`workspace_cleanup.remote_retention_sec` (two days). Each Keeper's run
on the endpoint stops after `workspace_cleanup.remote_timeout_sec`
(five minutes); entries removed before then stay removed. The payload is
`config/scripts/keeper-remote-workspace-cleanup.py`, which holds the keep
rules. This step does not take the Maintenance admission below: it runs beside
the Keeper's turns, one Keeper's workspace at a time.

An entry goes only when all of this holds:

- nothing in it changed within the retention;
- no live process uses a path in it;
- no git repository in it has a stash, a change that was not committed, an
  untracked file, or a commit on a branch, a tag or HEAD that its origin does
  not hold. A linked worktree answers for its own HEAD and files: its
  branches, tags and stashes stay in the main repository.

A file outside every repository has only its age to go by. Files that
`.gitignore` names do not keep a repository, so a local `.env` goes with it.
Neither does a commit that only the reflog still names.

The payload runs in a box where the kernel shows it no other process, so the
endpoint's shim reads `/proc` and tells it which paths are in use. A process
of the Keeper's account that the shim cannot read keeps the whole workspace,
and the result names it. The shim reads once, before the payload starts, so a
process that only starts to read a two-day-old entry during the run does not
keep it. An endpoint whose shim is older than this answer
removes nothing; the server replaces the shim when it starts.

A pass cleans the operator's Keepers only. A person's Keeper, or one that no
record says whose it is, is counted in the pass line as `not_the_operators`
and its declaration is not read. The cleanup section of the dashboard gives
the same count, beside those of the Keepers whose sandbox no step cleans,
whose steps are switched off, or whose stored meta is missing or in a schema
this build does not read. For a schema it does not read, the server log has
one warning with the file and the reason, which can be older than the pass.

The binary embeds `config/scripts/keeper-build-cleanup.py` and passes both the
Keeper work root and the canonical build-volume root to its framed exec-shim
runner. There is one product mutation controller; installing the binary does
not require a checkout or a separate cleanup daemon.

### See what the sweep would remove

`remote = false` turns the sweep off; it lists nothing. To see the list, run
the payload without `--apply`. It only reports then. On the endpoint, as the
account of the Keeper, with the script copied from a checkout of the version
that you run:

```sh
MASC_LIVE_PATHS='{"paths":[]}' python3 - --root <keeper root> \
  --retention-sec 172800 < keeper-remote-workspace-cleanup.py
```

`<keeper root>` is the folder of one Keeper, not the `remote_root` that the
Keepers of an endpoint share. Under `remote_root` of
`[exec.ssh.endpoints.<name>]` in `runtime.toml` it is `<remote_root>/<keeper>`,
or `<remote_root>/tenants/<tenant_id>/keepers/<keeper>` when `tenant_id` is set.
Given the shared folder, the list leaves out files that the server would
remove. Run it once for each Keeper. If you changed `remote_retention_sec`, give
that value instead of 172800.

An entry with `"result": "would remove"` goes at the next pass. The empty
`paths` says that no process uses the root, so the list can name an entry that
the server would keep because a process uses it. The time counts from the last
change of a file, its mode or its name. Reading a file does not count.

## Admission and scope

Cleanup defers to queued/running chat, unavailable operation stores, active turns
and shutdown through the existing atomic Maintenance admission. Busy attempts
can be considered at a later maintenance pulse. One root-owned attempt per
Keeper excludes overlap across pulses; a slow VM does not delay visiting
unrelated Keepers. Reservations release when callbacks return or unwind, and
the root switch joins scheduled children. A request arriving after
admission can still wait for that attempt. Local transport cancellation does
not prove the original guest process group has stopped; no same-Keeper
preemption guarantee is made. Existing atomic transactions, including filesystem
repair and ownership transfer, retain their interruption contract.

Only an already running Apple guest with a matching effective TOML profile and
Owner identity is eligible. Cleanup does not boot, stop, pause, repair or refresh
a guest's credentials. A paused Keeper without a running guest keeps its work
volume. A source merge does not change the installed runtime.

## What a pass leaves

The cleanup steps are one closed list, `Keeper_cleanup_step`. A step applies
to a Keeper by its declared sandbox: guest builds to a microVM on Apple
Container, the workspace sweep to Remote_ssh. No step cleans a Docker sandbox
or a microVM on another backend.

A pass counts every Owner it looks at once: not the operator's, no stored meta
in this build's schema, an unreadable declaration (with its reason), no step
for its sandbox, every applicable step switched off, scheduled, or left alone
because its earlier attempt had not returned. A pass runs with both switches
off too, so "switched off" and "never ran" read differently.

Each step's attempt for a Keeper ends in one outcome:

| Outcome | Meaning |
|---|---|
| `reclaimed` | The payload ran to its end. Its report carries the counts, zero and failed entries included. |
| `deferred` | The Keeper was busy, so nothing was sent. The Owner's reason is kept. |
| `not_running` | There was no running guest to attach to. |
| `failed` | Anything else, in the step's own words. |

A step does not wait on the one before it. The server keeps the latest pass
and, for every Keeper and step, the latest attempt and the time that step last
ran to its end. The value lives in server memory: a restart starts empty and
the next pass fills it again.

Infra > Disk in the dashboard and Infra > Sandboxes in the TUI show it to an
administrator. The Keepers to look at come first: a step that failed or could
not remove something, a declaration the pass could not read, an attempt that
had not returned. Both read `Query.keeperCleanup` with the sandbox list, and again when
an attempt or a pass ends. The server log keeps one line per pass and one per
attempt that ran its payload; the guest build step also writes its audit
record.

## Owned output and safety

The guest needs Python 3, readable Linux process ownership and Dune 3.24 or
newer with native targeted clean. It admits a real `_build` beside `dune-project`,
or the exact managed link produced by `Keeper_microvm_build_plan`: checkout
path segments joined with `:` under the configured build root. Arbitrary,
dangling, redirected or another checkout's links are retained.

Both the source checkout and its physical build target are checked for live
process use. The existing wrapper lock and native Dune lock exclude builds.
After inspection the target's ownership and directory identity are checked
again. Targeted `dune clean` retains the native `.lock` inode and source files;
it does not perform a whole-project clean that could remove promoted source.
Unreadable process ownership refuses cleanup, and the pass reports which
process it could not read. It is never interpreted as no live process. An
unreadable process is passed over in one session only: the one the guest's
first process leads. That session is the exec agent and the relays it forks,
and the agent turns inspection off when it drops to the Keeper user. The
agent's shim starts every command in a session of its own, and a process can
leave its session but never enter another, so Keeper shells, Git and builds
are never in that session. An unreadable process in any other session, such
as a command that turned inspection off itself or one started as another
user, keeps every build.

A guest without Dune reports nothing until an owned `_build` that passed
every check above needs cleaning; that entry then counts as failed. A payload
that exits non-zero is reported with its exit status and the redacted end of
its stderr.

A checkout containing `.masc-keep-build` retains output. Otherwise every entry
must remain unmodified for the configured retention period. Store durable
release/test evidence outside `_build`, or use that retention marker. Sources,
Git stores, worktrees, package caches, Keeper memory and domain/effect records
are outside artifact cleanup.

## Guest space and host space

The report's allocated artifact bytes and guest free-space delta describe the
guest. They do not prove an equal reduction in allocated host image blocks.
The work volume has a boot-time discard/trim path; the disposable build volume
is recreated at a fresh boot and the baseline does not give it that discard
default. Existing mounts do not change because source is merged. Cleanup never
mounts a live volume in another VM or stops a Keeper to force host recovery.

On a Remote_ssh endpoint MASC logs in as the Keeper's account only, so it can
neither trim nor remount the volume. When the endpoint is a VM or container
whose disk is an image on the host, let its own start-up give removed blocks
back, as root:

```sh
mount -o remount,discard /path/to/the/workspace/volume
fstrim /path/to/the/workspace/volume   # once, for what was removed before
```

## Deployment boundary

Before activating this binary on a workspace with an independently running
cleanup process, identify that exact process and its in-flight payload, request
its documented stop, and verify that both controller and payload have exited.
Retain the final report. Removing its source file or observing a stale PID file
does not prove it stopped. If stop/drain cannot be verified, the cutover remains
unverified; do not claim a single active controller. No compatibility mutation
controller is shipped with the product.

Guest exit zero is successful cleanup only with that call's actual exec-shim
execution receipt. Transport EOF and the existing guest timer stop the process
group. Root cancellation propagates. A failed or unavailable execution receipt
is an error, and interrupted partial artifact removal can be rediscovered without
replaying a durable domain effect.

---
status: runbook
---

# Keeper user manual

A Keeper is a long-running agent that MASC starts, supervises, and records. It
picks up tasks from the shared workspace, runs turns on a model, edits files and
runs commands inside a sandbox profile, and posts what it did back to the board.

You do not need one. MASC works as a plain MCP collaboration server with no
Keeper configured, and that is the default the quickstart gives you. Add a
Keeper when you want work to continue while you are not typing.

The typed agent engine is built from `packages/agent_core` as the internal
`masc.agent_core` library. It has no external opam pin or separately released
SDK version; the MASC commit and build identity are the source of truth.

### Memory processing and recovery

For Librarian waits and original-result recovery,
see [Keeper memory recovery](guides/KEEPER-MEMORY-RECOVERY.md).

### Checkpoints when the model changes

A resumed Keeper retains its original conversation, reasoning provenance and
settled tool results. A model change does not erase the checkpoint or execute
old tool calls again. MASC provisionally restores valid foreign reasoning, then
checks the target's replay rules after the new caller input and turn hooks.
The check uses the tools the provider codec will actually send, including
`tool_choice=none` suppression.

Reasoning outside the target's replay selection can be omitted from the outgoing
request while remaining in the canonical checkpoint. A new caller query may
close the previous tool exchange under a latest-user-turn replay contract;
system follow-ups do not create that boundary. If a transmission window omits
the caller, its retained tool exchange still requires replay; an omitted caller
does not prove that the exchange ended. An active exchange that still
requires foreign reasoning or a provider signature remains refused before
dispatch. Missing or corrupt producer metadata is also refused. Repeated
`checkpoint.reasoning_replay` failures therefore require inspecting the target
contract and the original history; resetting the checkpoint loses evidence.

## One Keeper is one file

For a Keeper named `reviewer`:

```text
<base-path>/.masc/config/keepers/reviewer.toml
```

There is no separate per-Keeper prompt file. Its own instructions live in
`keeper.instructions` inside this TOML. They are composed with the shared runtime
prompt whose source is `config/prompts/keeper.md`. A Keeper whose TOML has no
non-empty `instructions` is rejected at load by `lib/keeper/keeper_types_profile.ml`.

```toml
[keeper]
name = "reviewer"           # Dashboard edits require the filename without .toml
group = "platform"          # optional group name
activation_mode = "autonomous"
sandbox_profile = "docker"
sandbox_image = "base"
mention_targets = ["reviewer", "리뷰어"]
board_interests = []

instructions = """
You are the review Keeper. Read the actual diff and the file, not a summary of
it. When a signature changed, check every call site. Report each finding with
file:line, how to reproduce it, and what you think causes it.
"""
```

### Edit one Keeper in the dashboard

As an admin, open **Keepers**, choose an operator Keeper, and open **Settings**
(**설정 → 모델 · 지시문 · 샌드박스 · 예약**).
The three groups of **지시문 · 동작** stand one under another on one page. Preview what the edits change
(**바뀌는 것 보기**), then save them together (**저장**). They apply from the next turn.

**Keyboard navigation**

- Use the correction button beside an error to focus the corresponding field. A folded field opens first.
- Press ⌘K or Ctrl+K to open the command palette. Use Up and Down in the search box to choose a command and Enter to run it. Tab reaches the Close button. Escape returns to the previous screen.
- In the workspace **Settings** search box, type `/` to open commands. Up and Down move through matches, Enter runs the command, Escape closes the list and Tab leaves it.

| Group | What it controls |
|---|---|
| Basics (at the top) | Set the instructions, group, activation mode, mention names, board interests and skills. This Keeper's discovery topics live in `keeper.board_interests`. **Settings → 판단 맡기기 (System One)** chooses how the Keepers that see a new post are picked, and **Settings → Keeper memory, Skills & Wiki** how large their memory is. |
| Sandbox & tools | Choose the execution environment and tool access. Docker and microVM require an image name. Specify a microVM backend on servers outside macOS. Remote SSH requires a registered endpoint name. Enable `keeper.voice_always_allow` to let this Keeper speak without a separate approval. When off, the shared approval policy still applies. Microphone permissions stay unchanged. |
| Context | Set the context size. Clear it to follow the window of the model that is called. Enable `keeper.telemetry_feedback_enabled` to include recent model error rates, latency and token use in the next turn's context. The default window is 24 hours. |

Which model answers is chosen under them, on the **Model order** card. A press is
saved at once and does not wait for the save above. The choice goes into
`[runtime.assignments]` in `runtime.toml`. A Keeper without one follows the default
order. Orders and the models in them are made on the **Models** screen
([Which model answers](#which-model-answers)).

Skills and attached tools have a **Limit to a list** checkbox:

| **Limit to a list** | Keeper file | What is included |
|---|---|---|
| Off | no `skills.names` or `tools.attached_allow` | All available items |
| On, box empty | `[]` | None |
| On, names filled in | `["a", "b"]` | Only the names listed |

An empty list is the opposite of no list. To give a Keeper every skill, turn the
checkbox off instead of clearing the box. When at least one skill is listed,
the Keeper can open an unlisted skill by exact name. If no skill is listed,
the Keeper cannot open skills by name. The Keeper can only use the attached
service tools included by its setting.

### Which fields you actually need

Counted across the eleven Keepers on one live runtime, 2026-08-25:

| Field | Used by | What it decides |
|---|---:|---|
| `activation_mode` | — | `manual`: off until an operator starts it. `on_demand`: started with the server, works only when a message, mention, board event or due schedule arrives. `autonomous`: started with the server and also works on its own |
| `instructions` | 11/11 | The Keeper's own instructions, composed with the shared runtime prompt; rejected if empty |
| `sandbox_profile` | 11/11 | `docker`, `microvm`, or `remote_ssh`. A Keeper runs in one of them or not at all |
| `group` | — | Optional group id for **Keepers**, **Observability → Pulse**, and **Observability → Usage & Quotas** (TUI: **1 Pulse**, **4 Keepers**, **5 Runtime**). It is the file name of `config/groups/<id>.toml`, and that file has to exist. An omitted or blank value leaves the Keeper in no group. |
| `mention_targets` | 7/11 | The names that route a board mention to it |
| `network_mode` | 6/11 | Network reachability for its sandbox |
| `name` | 5/11 | Display name when it differs from the filename |
| `always_allow` | 2/11 | Skips the approval queue for this Keeper's tool calls |

The first three are what every Keeper on that runtime sets. Treat the rest as
answers to a question you have actually run into.

Unknown keys fail closed. The full field contract is
[`docs/KEEPER-FILE-MODEL.md`](KEEPER-FILE-MODEL.md).

### Apple MicroVMs across server restarts

Startup preserves the Apple guest names selected by current Keeper TOMLs,
including `keeper.name` aliases, regardless of the previous server PID. If the
roster or full runtime inventory cannot be read, maintenance preserves guests.
A turn reuses a running guest only after comparing its actual boot facts with
the requested plan and validating its immutable credential snapshot under
`<base-path>/.masc/microvm/identity/apple_container/`. Unreadable facts
or disagreement with the same plan refuse reuse and preserve the guest.

Apple boot overrides the image entrypoint with the requested executable. At
reuse, read-only image inspection must match the guest's image descriptor and
exact platform, and the actual command must match the requested command.
Missing or ambiguous image metadata refuses reuse; it never authorizes guest
replacement. An unchanged guest can keep its plan label.

`microvm_guest_ownership_unverified` means that an Apple guest at the expected
name has missing or different workspace, Keeper, kind, network or backend
labels. MASC preserves it and refuses the affected operation. An unreadable
inspect also preserves the guest. This scope check is separate from the boot
plan label: a missing or different plan label can lead to replacement only
after the other admission checks succeed; missing ownership labels refuse it.

An operator can read the complete inventory and inspect the exact guest name
reported by MASC without changing it:

```sh
container list --all --format json
container inspect "$guest_name"  # set guest_name to the exact observed name first
```

Compare the guest state and `masc.mcp.component`, `masc.mcp.base_path_hash`,
`masc.mcp.keeper`, `masc.mcp.kind`, `masc.mcp.network` and
`masc.mcp.microvm_backend` labels with the effective workspace and Keeper
configuration. The hash and labels are observations, not proof of an owner or
a guard against replacement after inspection. Inspect output can contain
environment and mount details; share it only with affected owners. If
independent evidence does not establish ownership, preserve the guest and its
volumes; do not relabel, remove or restart it merely to clear the warning.

The shared exec shim configuration is initialized before endpoint admission.
A missing or invalid installation is reported. After the shim installation is
repaired, the next endpoint admission reconciles a failed startup without a
server restart when the required config can be safely prepared. During runtime
recovery a missing host shim config is recreated without replacing an existing
file; an unreadable or unexpected config is preserved and reported.
Attached reads recheck the host config while keeping their captured endpoint.
After a server upgrade an idle Keeper's Apple guest still runs the previous
build's agent, which answers no request of the new server. The Keeper's next
command replaces that guest, and so does a person who opens the Keeper's files
in the dashboard: the first view waits for the new guest to boot. A stopped
guest stays stopped. The Keeper is not shown as blocked for this. It is when
its guest could not be started, until a start succeeds.
Attached file reads validate the host-side identity snapshot and shim without
starting a guest or cleaning build output. For Apple they also inspect the
guest's scope labels. Neither check proves that the guest can see or read the
mount, proves which identity inode the guest mounted, or fences a later guest
replacement. The first
owned turn handoff per server process stages unkept real `_build` directories
before deleting them. `.masc-keep-build` preserves a checkout's output.

#### Build preparation reports a failure

`microvm_build_link_mkdir_failed` or `microvm_build_link_apply_failed` can
report a nonzero exit or signal. Status 127 can mean build preparation could
not start an interpreter. A local status alone does not establish the cause
or prove that no guest effect ran. Preserve the guest, volumes and links for
inspection; restarting the service or guest does not resolve an unknown effect.

Cleanup is consumed once per backend and Keeper work volume in this server
process, including across workspace and network aliases. A request known not
to have been sent is skipped permanently, since later turns can create new
build output. Receipt-confirmed successful cleanup is not repeated. A matching
terminal nonzero result, signal, shim-enforced timeout or explicit pre-spawn
refusal also consumes cleanup
and permits best-effort handoff, preserving real `_build` entries. Missing
receipts, exceptions and cancellation leave cleanup unresolved unless the runner
publishes authoritative request-not-sent evidence.
`microvm_build_cleanup_effect_unverified` identifies the Keeper whose new
execution handoff is unavailable: the original cleanup may still rename later
output. Attached diagnostic reads remain available when the guest and identity
can be validated; they do not certify that cleanup has stopped.

Guest readiness invalidation permits a fresh read-only link scan. The build
volume is disposable, so target-directory creation is idempotent and may run
again after invalidation. Unresolved symlink applications remain shared across
aliases and are not resent. Targets are prepared for both correct links and
safe link plans, including entries currently absent: an earlier unresolved
application can arrive after the scan and still needs its expected target.
Real directories and differently targeted links are preserved.

Attached maintenance reserves its own attempt on that shared work resource.
`microvm_build_maintenance_effect_unverified` reports the operation ID when
maintenance may still be mutating build output; new execution and maintenance
are refused without resending it. Trusted terminal or request-not-sent evidence
releases this reservation. Diagnostic reads remain available. The existing
workspace audit log records intent and result under
`custom:keeper_microvm_build_maintenance`, with operation ID and redacted receipt
fields, including boundary, exit, signal, timeout and shim error. Command output
and credentials are excluded. If the intent audit cannot be written, maintenance
is not sent. Audit records are flushed forensic evidence, not fsync-backed
admission authority or automatic reconciliation across server restarts.

An unresolved symlink application still refuses execution handoff: a current
read-only scan does not prove the original operation stopped. Execution also
requires a completed link scan and required target preparation in the current
guest readiness generation. A failed read-only scan may be retried by a later
handoff. Target-only mkdir failure can also be retried in the same generation
when no persistent symlink effect is unresolved; it requires no guest stop or
readiness reset. A warning does not supply a usable execution endpoint.

These records are process-local and use nominal resource names. A server
restart loses them and its first handoff can attempt cleanup again. Do not
restart to recover an unknown effect. Neither durable no-replay across server
restarts nor physical volume identity or cross-process fencing is provided.
Guest labels do not fence an external instance or mount replacement.

In the affected guest, perform these checks both as root and as the Keeper uid
and gid: target-directory preparation uses root, while link creation uses the
Keeper identity. A check by one user does not establish access for the other.
The helper selects `/usr/bin/python3` first, then
`/usr/local/bin/python3`. If neither passes `-x`, it exits 127 without selecting
an interpreter. This check only reads permissions; it does not execute or
validate either interpreter:

```sh
for guest_runtime in /usr/bin/python3 /usr/local/bin/python3; do
  if [ -x "$guest_runtime" ]; then
    printf '%s: -x check passed; execution is not verified\n' "$guest_runtime"
  else
    printf '%s: absent or not executable for this user\n' "$guest_runtime"
  fi
done
```

Keep the check's output and any subsequent diagnostics within the affected
owners' authorized sharing boundary. If a Python path passes `-x` but then
fails, the helper does not proceed to the
next candidate. Permission checks do not validate an executable, its loader,
the guest transport or the prior effect. Reconcile the outstanding effect and
other workspace owners before planning any change; do not install software,
replace the guest, restart the service or retry merely because of these checks.
Ask the operator to arrange a trusted compatible image or interpreter if the
selected runtime is unavailable. The diagnostics below also require a trusted
Python at one of those paths. Remote checkout discovery and scheduled attached
build cleanup separately invoke `python3` through the guest's `PATH`; a fixed
path check alone does not establish that those commands can run.

#### Inspecting `_build` entries

A link warning does not name the affected checkout. An existing non-symlink
`_build` may be a directory or another kind of entry. The link scan leaves it
unchanged. For a checkout with `dune-project`, a later first owned handoff in a
new server process can stage and delete an actual `_build` directory if the
checkout's `.masc-keep-build` does not resolve as present when checked. The
marker prevents that staging for the checkout; it does not recover output
already staged in `.masc-build-removing` or fence another writer. Coordinate
with all affected owners before changing anything, and do not restart the
service or guest merely to investigate the warning.

From an authorized route in a trusted guest, use the Keeper uid and gid that
run the first handoff and enter its actual work root; replace `reviewer` with
the sanitized Keeper name. A root-only check does not establish what the
Keeper can read. This read-only scan reports
`_build` symlinks, real directories and other entries up to three directory
levels below the root. It skips `.git`, `_build`, and the root's reserved
`.masc-build-removing` tree and follows no directory symlinks. The root itself
and deeper directories are outside the checkout scan. `dune-project: True`
means the marker resolves as present; `.masc-keep-build: True` means the keep
marker resolves as present at that instant. A dangling marker is `False`;
marker read errors are `unverified`. Other errors are printed to stderr and
can leave the listing incomplete. The pending status does not inspect staged
contents. All results can become stale while inspected.

The output can expose paths and link targets from a shared volume; view, retain
and share it only within a boundary authorized by all affected workspace owners.
The fixed interpreter must come from a trusted guest image; isolated flags do
not make an untrusted executable safe. The root check is an observation, not
a fence against later replacement.

```sh
keeper_work_root=/masc-work/reviewer  # replace with the actual guest path
[ ! -L "$keeper_work_root" ] || { printf '%s\n' 'Work root is a symlink; stop.' >&2; exit 1; }
cd -- "$keeper_work_root" || exit 1
if [ -x /usr/bin/python3 ]; then
  guest_python=/usr/bin/python3
elif [ -x /usr/local/bin/python3 ]; then
  guest_python=/usr/local/bin/python3
else
  printf '%s\n' 'No supported Python; ask the operator.' >&2
  exit 1
fi
"$guest_python" -I -S -B - <<'PY'
import os, stat, sys

def report(error):
    print("cannot inspect:", repr(error.filename), repr(error), file=sys.stderr)

def exists(path):
    try:
        os.stat(path)
        return True
    except FileNotFoundError:
        return False
    except OSError as error:
        report(error)
        return "unverified"

try:
    os.lstat("./.masc-build-removing")
    print("pending cleanup: present; contents not inspected")
except FileNotFoundError:
    print("pending cleanup: absent")
except OSError as error:
    report(error)
    print("pending cleanup: unverified")

for base, dirs, _ in os.walk(".", topdown=True, followlinks=False, onerror=report):
    rel = os.path.relpath(base, ".")
    depth = 0 if rel == "." else len(rel.split(os.sep))
    dirs[:] = [] if depth >= 3 else [d for d in dirs if d not in (".git", "_build")]
    if rel == ".":
        dirs[:] = [d for d in dirs if d != ".masc-build-removing"]
        continue
    entry = os.path.join(base, "_build")
    try:
        mode = os.lstat(entry).st_mode
    except FileNotFoundError:
        continue
    except OSError as error:
        report(error)
        continue
    if stat.S_ISLNK(mode):
        kind = "symlink"
        try:
            target = repr(os.readlink(entry))
        except OSError as error:
            report(error)
            target = "<unverified>"
    elif stat.S_ISDIR(mode):
        kind, target = "directory", "-"
    else:
        kind, target = "other", "-"
    print("checkout:", repr(rel), "_build:", kind, "target:", target,
          "dune-project:", exists(os.path.join(base, "dune-project")),
          ".masc-keep-build:", exists(os.path.join(base, ".masc-keep-build")))
PY
```

#### A preserved `_build` link after moving a checkout

MASC leaves an `_build` symlink pointing somewhere other than the current
checkout's expected build target unchanged because its owner is unknown. For
example, a checkout moved from `old` to `new` can still point at
`/masc-build/old`. A new boot recreates the build volume empty, so that link
can become dangling and a Dune build can fail. MASC does not create the old
target or retarget the link automatically. For a checkout named `new` directly
under the Keeper work root, the expected target is `/masc-build/new`; for
`repos/new` it is `/masc-build/repos:new`. A name containing `:` cannot be
mapped by this scheme, so ask the operator instead of guessing a target. Use
the read-only scan above to identify affected links.

Inspect the affected checkout **inside that Keeper's guest**, using the
Keeper's execution route or an authorized guest shell. Select the exact path
from the scan; quote it as a single path rather than treating the escaped
representation as a shell command. These commands only
read the current directory and link; `False` may mean missing, inaccessible,
or not a directory:

```sh
if [ -x /usr/bin/python3 ]; then
  guest_python=/usr/bin/python3
elif [ -x /usr/local/bin/python3 ]; then
  guest_python=/usr/local/bin/python3
else
  printf '%s\n' 'No supported Python; ask the operator.' >&2
  exit 1
fi
"$guest_python" -I -S - <<'PY'
import os
print("checkout:", repr(os.getcwd()))
print("_build link:", repr(os.readlink("_build")) if os.path.islink("_build") else "<not a symlink>")
print("target is a directory:", os.path.isdir("_build"))
PY
```

If `_build` is not a symlink, or the checkout or mount is not the one expected,
stop and inspect the actual entry before taking recovery action. An existing
directory can contain build data.

Confirm the Keeper, workspace, checkout and link owner before changing
anything. Same-named Keepers in different workspaces may share these volumes.
Coordinate with their owners to establish that no build or other writer is
using the checkout or target; a process list from one guest alone is not proof
of exclusive ownership. If ownership or activity is uncertain, leave the link
and target intact and ask the operator to investigate.

Once the checkout owner confirms it is safe to build and the operator has
verified that the guest's `/tmp` is private guest-local storage, a fresh
directory there can restore a Dune invocation without changing the link or its
old target. Run this only through an authorized guest execution route that can
write to `/tmp`:

```sh
umask 077
recovery_dir=$(mktemp -d /tmp/masc-dune-recovery.XXXXXXXX) || exit 1
printf 'Recovery build directory: %s\n' "$recovery_dir"
DUNE_BUILD_DIR="$recovery_dir" dune build
```

Use that `DUNE_BUILD_DIR` for subsequent Dune commands. Guest `/tmp` has limited
space, may consume guest memory, and its contents can disappear when the guest
stops or is replaced. Directory mode 0700 does not isolate other processes
running as the same uid. The directory is not automatically removed: after
confirming its owner and that no build uses it, arrange cleanup of that exact
directory through the approved operator process. If `/tmp` is not verified as
guest-local or the route cannot write there, ask the operator; do not move this
workaround onto an unverified shared volume. Scripts that force `_build` may
still fail.

For a permanent link repair, coordinate the owner and operator: preserve the
old link and its target, verify that the correct checkout-specific target belongs
to this workspace and is not in use, then install and verify the replacement
without force or bulk deletion. Do not create `/masc-build/old` merely to make
the old link resolve; another checkout may use it.

Work-volume admission distinguishes an explicit guest observation that the
mount is absent (`microvm_work_volume_not_mounted`) from a failed or timed-out
check (`microvm_work_volume_probe_unverified`). The latter leaves the mount
state unknown; inspect the guest and its execution transport before deciding
how to recover it. Neither result alone establishes that GitHub credentials are
invalid. Admission refuses the guest in both cases.

Sandbox status exposes the work volume's current discard default as `set`,
`absent` or `unreadable`. While workspace ownership is unverified, a new boot
does not automatically run the helper that changes the discard default. If
the default is absent, deleting guest files may not immediately return host
disk space. An Apple guest refuses a new boot or first process adoption when
its name-scoped trim or repair helper is present or the helper inventory is
unreadable; it preserves the helper. Cached endpoints and attached file reads
do not repeat this check. Teardown also reports that observation without deleting a helper.
This point-in-time check neither fences a later helper from another process
nor proves volume ownership. Build volumes are recreated on a new boot.
Nerdctl/Kata retains its process ownership rules. When available, use
`container list --all --format json` and `container inspect <helper-name>` to
read the helper's state and mounts and investigate its owner and other
workspace users. Preserve the helper and volume if the inventory, ownership,
or operation completion cannot be established.

`masc_keeper_status` with `include_kata_name_observation=true` separately asks
the configured Kata runtime whether the current network mode's expected guest
name appears in its listing. It reports an unavailable listing, a name not
seen, a name reported with a different runtime, and a name whose runtime was
not reported as distinct observations. A name reported with the expected
runtime is also not proof of ownership: the scoped
instance list and name listing are separate reads, and their labels can change
or describe another owner. The result does not fence a later start or cleanup.
The Kata status inventory, name observation, and local log inventory and log
commands each use a captured scrubbed environment and working directory of
the turn start/probe. Existing image and volume helpers can inherit the host
environment instead. If the known host and turn CLI selectors differ or cannot
be compared, the name observation is unavailable. A valid explicit execution
context can still supply inventory and logs when that comparison is unavailable;
the UI reports the uncertainty. Matching selectors describe only a point-in-time
environment comparison: they do not verify the CLI binary, wrappers, config
contents, containerd identity, or later invocations. Executable lookup can also
use the process PATH at spawn time instead of the captured child environment.
When the process cwd is unavailable, these reads use the turn runner's
base-path, HOME or temp fallback; an unobservable or non-directory fallback
is unavailable. A directory check does not prove which directory an earlier
turn used. These are separate reads, not an atomic fence around other processes.
The tool returns its observations together, and its per-command timeout is not a
limit on their combined duration.

### `mention_targets` is a list, and each entry is one name

```toml
mention_targets = ["reviewer", "리뷰어"]   # two names
mention_targets = ["reviewer, 리뷰어"]     # one name nobody will ever type
```

Each entry is case-folded and kept whole. A comma inside the string does not
split it, and nothing rejects the result, so a mistyped list silently routes
no mentions at all. This one is worth re-reading in your own config.

With the first setting, `@리뷰어 확인 부탁해요` adds workspace broadcast context
only to that Keeper. Leave a space after a Korean alias. Use a single-word
name if an alias contains spaces. An unknown first name leaves a workspace
record and returns a rejected delivery. Messages addressed only to `@@리뷰어` or
`@alpha/path` used to reach everyone. They are now rejected before publication.
All published broadcasts remain visible in the workspace log and stream.
An external `masc_broadcast` or HTTP request with no address returns
`workspace_only=true` and adds no Keeper copies. Use
`@@all` for a fleet announcement. It overrides individual names without a
direct wake. A Keeper or a confirmed browser administrator can still
announce to the fleet without an address.

To read posts among task updates, call `masc_messages` with
`{"posted_only":true,"limit":10}`. This returns up to ten recent posts with
a recorded external, operator or Keeper origin, including public notices with
no address. The filter skips automatic task cache corrections even when they
retain the sender of the original request. Omit `posted_only` to include
activity and rows of unknown origin.
To read forward, add `"since_seq":0` for the first page and use the last
displayed sequence on each subsequent call. Keep the same filter across pages.

MCP readers can use `masc://messages?posted_only=true` for the same text view
and forward paging. The snapshot at `masc://messages.json?posted_only=true`
returns the newest matching posts first, even with a `since_seq` lower bound.

### `board_interests` is targetless discovery, not an address

```toml
board_interests = ["OCaml runtime", "Keeper lifecycle"]
board_interests = [] # do not admit targetless Board candidates
```

Use `mention_targets` for exact names people type. Use `board_interests` only
for topics whose unaddressed posts or not-yet-joined thread comments should be
sent to semantic attention judgment. The fields never fall back to one another.
An empty interest list does not disable exact mentions, broadcast, or replies
to a thread the Keeper already joined.

### `group` is a group id, not Board routing

```toml
[keeper]
group = "platform"   # optional; names config/groups/platform.toml. Omit or leave blank for no group
```

`keeper.group` is a string under `[keeper]` in
`.masc/config/keepers/<name>.toml`, and it is the id of a group: the file
name of `.masc/config/groups/<id>.toml`. The server stores a group only when
that group file exists and reads. Any other value is refused with
`group '<id>' has no group file; create the group first`. In the dashboard
**Keepers** tab, assigning a Keeper to an id that has no group yet creates
the group file. The group chip's **설정** (settings) edits the name,
description, instructions and goals. You can also write the TOML yourself.

The server trims surrounding whitespace and reports an omitted or blank
group as `null`. Named groups sort alphabetically before the unassigned
group. The TUI fleet list still displays a shared name prefix or `Other` for
unassigned Keepers.

In the web dashboard, **Keepers**, **Observability → Pulse**, and
**Observability → Usage & Quotas** (in the TUI: **1 Pulse**, **4 Keepers**, and
**5 Runtime → Efficiency & Spend**) use `keeper.group` to organize fleet rows
and roll up activity and spend. For
an existing Keeper, edit `keeper.group` in `.masc/config/keepers/<name>.toml`
(or via `POST /api/v1/config/patch` with `target=keeper:<name>`, `next_turn`
reload scope), in the dashboard Keeper Settings panel (the `keeper.group`
field), or in TUI **4 Keepers → Dive → Config** (the same schema field); the
Dive summary row only mirrors it read-only. For a new Keeper, you can set
`keeper.group` during creation via `n` on **4 Keepers** (or the **2 Keepers &
Companies** tab in Settings `,`). The id has to name an existing group file
in every one of these places.

### Create a group in the terminal

1. Sign in as a workspace administrator. Press **Ctrl+K**, search for
   **Create Keeper group** (**새 Keeper 그룹**), and press **Enter**.
   You can start with an empty fleet.
2. Enter an ID such as `news-desk`. Use up to 64 lowercase ASCII letters
   and digits with single hyphens between them. Press **Tab** to move
   between fields. The display name defaults to the ID.
3. Optionally add a description, instructions, and existing goal IDs.
   Put each goal ID on its own line. Use **Ctrl+J** or **Shift+Enter**
   for a line break. Press **Enter** to create the group.
4. Choose the new ID in **4 Keepers → Dive → Config → keeper.group**
   for each member and save. The fleet lists a group once it has a member.

An existing ID cannot be overwritten here. A refusal keeps your draft
open for corrections. If the connection drops, check the group choices in
Keeper settings before retrying. The server may have saved the group.
Use the dashboard group settings to edit an existing group.

`keeper.group` never routes Board mentions, never admits targetless Board
discovery, and never grants permissions — keep `mention_targets` for exact
addresses and `board_interests` for topic discovery.

## The work surface (playground)

Docker's guest working directory is `/home/keeper/playground/<name>/` and
its host directory is under `<base>/.masc/playground/`. A microVM executes
under `/masc-work/<sanitized-name>/` on a runtime-managed named volume;
remote_ssh uses its configured endpoint root.
On Apple container a new volume carries the workspace in its name
(`masc-keeper-ws-<workspace hash>-work-<name>`), so it is not shared across
workspaces. When that volume is absent and one with the older name
(`masc-keeper-work-<name>`) exists, the Keeper keeps using the older one. When
a removed Keeper's volume is still there, a new Keeper of that name starts on an
empty one with a number (`masc-keeper-ws-<workspace hash>-new-<number>-<name>`).
The older name, and the names on other backends, do not include the workspace, so
same-named Keepers using one runtime store can share such a tree.

Only the endpoint user may enter a remote_ssh Keeper's directory
(`remote_root/<keeper>`); bootstrap creates it at mode `0700`. When group or
others can enter it, the hourly workspace cleanup removes nothing for that
Keeper and logs the directory's mode and the fix. A container entrypoint that
creates the directory itself must use the same mode. The
[SSH endpoint runbook](operations/ssh-endpoints-runbook.md#keeper-directory-mode)
has the details.

On a `remote_ssh` endpoint an Effect command runs in the Effect box: it
reaches its own root, `/tmp`, the endpoint's `read_roots` and `write_roots`,
and reads the system paths. `HOME` is the Keeper's own root there, so the
account's `~/.gitconfig` and `~/.ssh` are not read as its own, and the
bootstrap writes the Keeper's git config under its root. A read-only command
(`cat`, `ls`) is judged, unless the endpoint declares `private_home = true`
and the Keeper's `observation_run` asks for a box. The
[SSH endpoint runbook](operations/ssh-endpoints-runbook.md#tools-and-environment-the-host-declares)
has the config keys and the upgrade steps.

The file tools of a `remote_ssh` Keeper do not open `/tmp` by default; they
read and write only the Keeper's own folder and paths listed in the endpoint's
`allowed_paths`. An endpoint that needs file tools to reach `/tmp` lists `/tmp`
(or a subfolder under it) in `allowed_paths`. When `/tmp` is opened that way,
`Read` and `Grep` ask for no approval there (and neither does reading an image
or the judge that reads a Task's evidence), the session record marks the text as
`unknown`, and `Write` and `Edit` ask the Gate. `keeper_artifact_transfer` takes
only a path inside the Keeper's folder.

When a microVM sets `observation_run = "guest_local"`, the observation stage
cannot establish exclusive volume ownership and sends the request to the judge
instead of running that box. This does not prevent writes authorized through
other paths, or establish isolation of the shared volume. `Write` and `Edit`
inside the Keeper tree can also use the remote write path without a separate
Gate decision.

In Auto Judge mode, recognized `file`, `uniq`, `git ls-remote`, `git cat-file`,
`git rev-list`, and `git shortlog` requests go to the judge before an
observation run. Even read-only forms can wait for a decision. An existing
grant or Always Allow policy can apply earlier, and this is not a complete
classifier for dynamic commands.

Three facts about it keep diagnoses honest:

- **It may be empty.** An empty new work tree is not necessarily a broken
  mount: `ls` succeeding on an empty directory means the surface is reachable.
  A reused microVM volume may still contain earlier files.
- **Repositories are cloned by the Keeper, into the playground.** The
  convention is `playground/<name>/repos/<repo>` (e.g.
  `gh repo clone <owner>/<repo> repos/<repo> -- --depth 50`). Execution
  location tracking recognises that shape and labels calls with
  `repo_root` / `repo_subpath`, so the Gate and observability see which
  repository a call touched. A clone anywhere else in the playground still
  works, but is classified as a plain `playground_subpath`.
- **There is no path scheme outside the playground.** Nothing provisions
  `/home/keeper/repos/<repo>` or mounts host checkouts into the sandbox;
  the playground is the whole writable surface.

### Share a host folder with several Keepers

Choose an existing local folder on the MASC server, for example a dedicated
subfolder of Dropbox, Google Drive or iCloud Drive. Run these commands as
the server user in the workspace, or pass `--base-path PATH` to each command.
Use the folder's actual location on this host.

```sh
masc storage set studio "/path/to/synced/Studio" --write composer --read reviewer
masc storage list
```

`--read` lets a Keeper list and receive files. `--write` also lets it add
files. Repeat either flag for more Keepers. Start each Keeper at least once
before granting access. MASC binds its name to its stored ID, so a newly
created Keeper with the same name needs a fresh grant.

To assign Keepers later, run `masc storage set studio "/path/to/synced/Studio" --unassigned`.
For an existing registration this revokes every Keeper's access. Use
`--unassigned` on its own, without `--read` or `--write`.

Each `set` replaces the path and **all** grants for that name. Run
`masc storage remove studio` to revoke the registration. Both operations take
effect on the next request. They leave the folder and its contents in place.
The host keeps the declaration in `<base-path>/.masc/storage/studio.toml`,
outside the configuration directory. The folder must be
owned by the server user, closed to group and other writes, and separate
from both the workspace's `.masc` tree and its effective configuration root.
Select the actual folder. Symbolic links are refused. The registration names the
folder by its inode and the UUID of its volume, so it holds after a restart or
when a drive is attached again. A volume that reports no UUID, and any volume on
Linux, is named by its device number, which can change when it is mounted again.
When the folder is no longer the registered one, inspect it before running `set` again.
The list shows the registered names and IDs, including any retired Keepers.

Admins with write access can also connect and disconnect folders in
**Settings → Shared folders** (`#/settings/storage`) in the Dashboard. **폴더 더 연결하기**
has one row for each cloud app folder, external drive and local folder the server
found, and one for an S3 or Cloudflare R2 bucket. Register any other path with the
commands above and refresh the screen. The same screen manages Keeper and Lane
Add-on grants one by one.

1. Select **Keeper 할당** on the folder. Choose a Keeper that has started at
   least once and whose operator profile permits `keeper_artifact_transfer`.
2. Choose **읽기** to list and receive files or **읽기 · 추가** to also add
   new files. Select **할당 저장**. The Dashboard reads the permissions back.
3. Use **변경** to change a grant or **회수 → 회수 확인** to revoke it.
   Revocation works even when the folder is offline. Revoking the last
   grant keeps the registration. Copies already received stay with the Keeper.

**Keepers → Files → 공유 폴더** filters registrations by Keeper name.
If the ID changed, revoke the old grant before assigning its replacement.
If the Dashboard cannot verify the ID, check the Keeper before granting access.
If another operator edited the registration, check the latest permissions
and select the change again. **경로 확인 필요** means the folder is no longer the
one that was registered, or cannot be read. Check cloud sync progress in the sync app.
A verified folder also shows the free space and usage of the disk that holds
it, with the same thresholds as the host storage card. The card says so when
that disk also holds the workspace `.masc`, because files added there leave
Keepers less room. The numbers are what the folder's filesystem reports to
the server: a folder a cloud app syncs on this computer shows this computer's
disk, and a network or FUSE mount shows what that filesystem reports. Check the
plan quota in the provider's app. A filesystem that reports no size shows no
capacity.

**Connect a Lane Add-on**

1. Use a package that declares `shared_storage = true` under `[world]`
   ([the storage requests](guides/lane-addon-toml.md)). Set
   `operator_authority = true` at the top of the installation declaration.
   Only the operator can see this installation.
2. In **Settings → Shared folders**, select **Add-on 할당** and choose a running
   installation. You can also open the installation in **Lanes → Add-on**
   and select **공유 폴더 → 폴더 연결**. Read is the default. For a destination
   folder select **읽기 · 추가** to allow new files, then **할당 저장**.
3. After running **copy**, match the observation's action request ID to the
   receipt. A completed copy shows `storage_add · ok` for that ID. There is no
   overwrite, delete or automatic execution when files change.
4. Grants are bound to the installation ID and worker configuration revision.
   Revoke and reassign after a configuration change. You can revoke in
   **Settings → Shared folders** after uninstalling. Revocation takes effect on the next request.
   Running `masc storage set` again on an existing name replaces all Keeper
   and Lane grants for it. Use the Dashboard for individual changes.

The server leaves the folder off every sandbox mount list. Each Keeper uses
`keeper_artifact_transfer` to copy a file between that folder and its own
work tree. For example, with an existing `renders` folder in `studio`,
`composer` can send a take and `reviewer` can pick it up.

| Keeper | Arguments to `keeper_artifact_transfer` |
| --- | --- |
| Either | `{"action":"storage_list"}` |
| composer | `{"action":"to_storage","storage":"studio","directory":"renders","path":"mix/take.wav"}` |
| reviewer | `{"action":"storage_files","storage":"studio","directory":"renders"}` |
| reviewer | `{"action":"from_storage","storage":"studio","directory":"renders","name":"take.wav","path":"review/take.wav"}` |

Omit `directory` for the shared root. `name` is one filename and defaults to
the last part of `path`. `from_storage` writes through the usual sandbox
writer and can replace a file there. Pass the `sha256` returned by
`to_storage` to require those exact bytes. Sending the same bytes again is
safe. To publish different bytes, choose another name. There is no delete
operation on shared files. In chat, the Auto tool approval hook asks before
`to_storage`. Grant checks still apply when chat approval is skipped.

Use existing directories and regular files owned by the service account,
with no group or other write permission. Links, special files and files over
`[peer_artifact].max_bytes` are unavailable. The server lists metadata only.
Keep the selected content locally available, since opening a cloud-only file
can trigger a download. Success confirms a local copy. The host's sync client
handles cloud delivery and conflicts on other devices.

### Exchange files with the host

Run `masc keeper-files scout` on the server host to create or locate Scout’s private exchange directory in the selected workspace. Add `--base-path PATH` to select a different workspace. The host service account owns this directory. You can open it in Finder or a file manager.

```sh
exchange=$(masc keeper-files scout)
cp "./reference.png" "$exchange/to-keeper/"
```

Scout calls `keeper_artifact_transfer` with `{"action":"host_list"}` and uses the returned file name in `{"action":"from_host","name":"reference.png","path":"references/reference.png"}`. To return a result, Scout calls `{"action":"to_host","path":"renders/result.png"}`. The host can then copy `"$exchange/from-keeper/result.png"` to its chosen destination. A new output name preserves an earlier result. The existing peer artifact transfer size setting applies in both directions.

A file named `.git` or `HEAD` cannot be sent, neither to this directory nor to a shared folder. The same holds for any file in a folder where git keeps a repository, such as `project/.git`. Git started there would take its settings from that file. For the same reason, do not run `git init --bare` in a folder that a Keeper writes: git would keep the settings of a file named `config` that is already there. Make the repository in an empty folder of your own.

Each Keeper gets its own directories. The files travel through the selected sandbox’s file operations. A host file manager can copy an individual file to a mounted or synced drive using the host’s own account.

#### Hand operator evidence to a Keeper task

Operator sessions cannot write into a Keeper sandbox, and a Keeper cannot read
host paths such as an operator playground
(`<base-path>/.masc/playground/<operator>/evidence/`). This exchange directory is
the formal path for that handoff. The host copies the evidence file into
`to-keeper/`:

```sh
exchange=$(masc keeper-files <keeper>)
cp "<base-path>/.masc/playground/<operator>/evidence/screen-1.png" "$exchange/to-keeper/"
```

The Keeper then lists the drop with `{"action":"host_list"}` and copies it into
its own sandbox with
`{"action":"from_host","name":"screen-1.png","path":"evidence/operator/screen-1.png"}`.
Passing the file's SHA-256 as `from_host`'s optional `sha256` argument fails the
copy when the bytes differ. Because the file now lives inside the Keeper's
sandbox root, the Keeper cites it in a task submission as
`artifact:evidence/operator/screen-1.png`, and the verifier reads it like any
other submitted artifact.

## Choose a Keeper sandbox

Choose `sandbox_profile` for the Keeper's file operations and commands. Which model
answers is a separate choice ([Which model answers](#which-model-answers)).

| Need | Profile | What runs the tools |
|---|---|---|
| Conversation, research, or light review with a trusted Linux environment already available | `remote_ssh` | An operator-managed Linux machine, VM, or container. One endpoint has one Unix account. Use separate accounts and endpoints when Keepers need separate account access. |
| Repeatable builds and tests with a pinned toolchain | `docker` | A container per Keeper. With Docker Engine on Linux, containers share the host kernel. On macOS, Docker Desktop's Linux containers share its VM's kernel and resource budget. |
| One guest kernel per Keeper, for example when executing code the host does not trust | `microvm` | MASC starts a guest per Keeper through `firecracker` or `nerdctl_kata` on Linux or `apple_container` on compatible Macs. The guests still use the same physical host's CPU, memory, and storage. |

To move build load off the MASC machine, point `remote_ssh` at a separate
builder. Sharing an existing guest on the same machine can save per-guest
overhead. The commands still use that machine's resources. If a Linux cloud
instance lacks the virtualization support Kata needs, use Docker when a shared
kernel is acceptable or connect by SSH to a separately provisioned Linux VM.

For setup, see the [installation guide](INSTALL.md#images-and-the-linuxmicrovm-boundary) and
[SSH endpoint runbook](operations/ssh-endpoints-runbook.md).
For the underlying runtime boundaries, see [Docker's container and VM comparison](https://docs.docker.com/learn/content/what-is-a-container/#containers-versus-virtual-machines)
and [Docker Desktop's VM resources](https://docs.docker.com/desktop/settings-and-maintenance/settings/#vm-resources).

## Sandbox capacity and topologies

A profile selects an execution and isolation model, not a proof that its guest
is healthy. The limits below are the current implementation defaults, not a
recommended Keeper count. They are defined in
`lib/config/env_config_sandbox.ml` and `lib/runtime/exec_ssh_endpoint.ml`; where
this table and the code disagree, the code is right. There is no implemented
global Keeper-count or host
memory budget.

| Profile / backend | Execution unit and current limits | Network and sharing boundary |
|---|---|---|
| `microvm` + `apple_container` | One persistent guest per Keeper. Defaults: 4 vCPUs and 2 GiB; `microvm_cpus` and `microvm_memory` override them per Keeper. Work/build volume defaults are sparse 256g/128g ceilings, not current host usage. | `none`, `inherit`, and `policy` are implemented. Each Keeper has its own VM; a [`policy`](operations/egress-policy-runbook.md) guest has no network and reaches only its Keeper's CONNECT proxy, through a mounted socket. |
| `microvm` + `firecracker` | Linux/KVM. The Keeper owns a sparse ext4 work disk. CPU and memory settings use the microVM defaults. | `none` and `policy` have no virtual NIC. `policy` reaches the Keeper’s CONNECT proxy over vsock. `inherit` requires a dedicated TAP and IPv4 settings. |
| `microvm` + `nerdctl_kata` | One guest per Keeper with the same CPU/memory settings. The work volume uses the host filesystem's capacity. | `none` and `inherit` are supported. |
| `microvm` + `microsandbox` | MASC refuses boot because the backend cannot express required isolation flags. See the [microVM runbook](MICROVM-REMOTE-RUNBOOK.md#백엔드별-부팅과-작업-볼륨-계약). | `policy` is refused. |
| `docker` | Each Keeper reuses a container with matching settings. The workspace defaults are 2 GiB of memory, 128 PIDs, 245760 open files per process and a 256 MiB temporary filesystem. | `none` and `inherit` are supported. `inherit` is Docker's bridge network: the container reaches the internet, and other services of the host only where they listen beyond `127.0.0.1`. Docker Desktop also forwards `host.docker.internal` to the computer it runs on, including services on its `127.0.0.1`. MASC refuses `policy` on Docker. |
| `remote_ssh` | The operator manages the endpoint and its CPU/memory limits. The endpoint defaults to 8 concurrent sessions, shared by every Keeper assigned to it. | Use `inherit` and enforce network policy at the endpoint. Keepers on one endpoint share a Unix account, kernel, `/tmp`, and the endpoint's `write_roots`. The Effect box denies direct access to another Keeper's root. |

Budget memory for the guests and containers that can run together and for the
MASC server. Budget shared SSH capacity on the endpoint host. The SSH session
limit controls concurrent requests. Sparse volume ceilings describe disk
capacity. To compare profiles, run the same workload and measure memory
pressure, swap, and tool execution latency on the machines involved.

### Changing Docker limits

Set the workspace defaults in the `[sandbox]` section of `runtime.toml`.
An administrator can override any of the four settings in the existing
`[keeper]` section of one Docker Keeper's file.

```toml
# <base>/.masc/config/keepers/report-reader.toml
[keeper]
sandbox_profile = "docker"
sandbox_image = "base"
docker_memory = "512m"
docker_pids_limit = 96
```

This Keeper still inherits the workspace limits for open files and temporary
space. Remove a key to follow that workspace setting again. The Keeper file
can raise or lower a limit. Allow enough memory for all running containers.

| Keeper setting | Workspace default key | Accepted Keeper value |
| --- | --- | --- |
| `docker_memory` | `memory` | Whole MiB or GiB with `m` or `g`, at least `6m` |
| `docker_pids_limit` | `pids_limit` | Integer of 32 or more, including threads |
| `docker_nofile_limit` | `nofile_limit` | Integer of 1024 or more per process, soft and hard |
| `docker_tmpfs_size` | `tmpfs_size` | Positive whole MiB or GiB with `m` or `g` for `/tmp` |

An invalid Keeper value prevents saving through the settings editor. If you
edit a file by hand, the loader reports the field and refuses the profile.
Check `resource_config` in the Keeper sandbox status for the next launch.
When reverting to a version that predates these keys, remove them first.

After MASC loads a change, a new turn uses a container with the requested
limits. A running turn keeps its container. The mounted workspace files remain
available across containers. Files in `/tmp` stay with their original container.
Reverting a setting can bring the previous container back into use.

The first start after upgrading creates a fresh container because earlier
names do not identify the limits. Allow room for both containers until Keeper
teardown. Manual starts use the same limits. Earlier manual containers remain
listed until stopped or their lifetime expires.

### One Linux Firecracker microVM Keeper

[Install the launcher and promote a kernel and root disk](guides/FIRECRACKER.md).
The first turn boots the guest. A new boot reopens its work disk. Stopping
a Keeper preserves that disk. Dissolving the Keeper removes it.

```toml
# <base>/.masc/config/keepers/linux-worker.toml
[keeper]
activation_mode = "manual"
sandbox_profile = "microvm"
microvm_backend = "firecracker"
sandbox_image = "base"
network_mode = "none"
instructions = "Inspect the assigned files and report the evidence."
```

For selected destinations, set `network_mode = "policy"` and configure
[`egress.keepers.linux-worker`](guides/FIRECRACKER.md#허용한-목적지에만-연결할-때).
Only clients that use the authenticated CONNECT proxy can reach those destinations.
The host resolves the requested name. A listener change starts a fresh guest on
the existing work disk at the next turn.

### One Linux Kata microVM Keeper

On Linux, specify `nerdctl_kata` explicitly. MASC starts it through
`nerdctl`, a running containerd daemon, and the `io.containerd.kata.v2` runtime.
Prepare the image in the nerdctl store and use the release shim for the guest's
CPU architecture. See the [Linux setup steps](INSTALL.md#images-and-the-linuxmicrovm-boundary)
and [microVM runbook](MICROVM-REMOTE-RUNBOOK.md).

```toml
# <base>/.masc/config/keepers/linux-worker.toml
[keeper]
activation_mode = "manual"
sandbox_profile = "microvm"
microvm_backend = "nerdctl_kata"
sandbox_image = "base"
network_mode = "none"
instructions = "Inspect the assigned files and report the evidence."
```

Use `network_mode = "inherit"` for tasks that need network access. On the
dashboard, press the **인터넷 접근** switch in the row of the Keeper on the
Sandboxes screen or in the sandbox card of the Keeper's own page. It applies
from the next turn, and the notice offers to take it back for ten seconds. When
you create the Keeper and in its settings, the same choice is **제한 없음**.

There is no switch where a press cannot do it:

- A Firecracker Keeper on this host needs [its own TAP
  network](guides/FIRECRACKER.md) first, so its row only tells the access of the
  running guest. Change it in the settings.
- Microsandbox starts without internet only.
- A Keeper held to a list of allowed hosts keeps that list. Change it in the
  settings.
- A Keeper on remote SSH uses the internet of the machine as it is. A managed
  Firecracker workspace has none until the operator turns on **VM internet** on
  the Sandboxes page.

### One isolated Apple microVM Keeper

The image name must exist in the workspace's admitted sandbox image catalog.

```toml
# <base>/.masc/config/keepers/builder.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "microvm"
microvm_backend = "apple_container"
sandbox_image = "ocaml"
network_mode = "inherit"
microvm_memory = "6g"
microvm_cpus = 4
instructions = "Build and review the current change; report exact evidence."
```

Give this Keeper its own [GitHub identity](KEEPER-IDENTITY-MANUAL.md#github)
using the hidden token prompt.

```sh
masc keeper-github set-token --keeper builder --base-path /srv/masc-workspace
```

For a guest that needs only selected destinations, replace `network_mode` with
`"policy"` and declare its allowlist, under **접속을 허용한 주소** in the Keeper's
settings on the dashboard or in the effective runtime TOML:

```toml
[egress.keepers.builder]
allow = ["github.com", "api.github.com", "*.githubusercontent.com"]
```

A bare host admits port 443 and a wildcard excludes its apex.
Apple Container and Firecracker support `policy`. The dashboard and terminal
offer it only for runtimes listed by the server. A microVM declaration written
directly to TOML can still name Kata or Microsandbox with `policy`.
MASC refuses to boot that guest. It never switches to `inherit`.

An Apple container guest takes every request through its guest agent: the guest's first process
is the shim's agent, and the host end of its socket is under
`<base>/.masc/microvm/agent/`. No Keeper TOML key chooses this. A
`nerdctl_kata` guest runs one exec of the shim per request. Firecracker
uses the guest agent through a per-boot vsock connection.

### One Docker Keeper

```toml
# <base>/.masc/config/keepers/reviewer.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "docker"
sandbox_image = "ocaml"
network_mode = "inherit"
instructions = "Review the current diff and report exact evidence."
```

The Keeper reuses its own persistent container across turns. After a change to
its network, image or limits, the next turn starts in a new container. The old
one is removed within about a minute of the end of the last turn or background
command that uses it. While the Keeper's image name cannot be resolved, nothing
is removed and the server logs a warning. The playground is a host directory
mounted into the container. Memory/pids hardening is a shared workspace policy; `microvm_memory`
and `microvm_cpus` do not apply.

### Three Keepers on one SSH endpoint, including one container

Declare the endpoint once:

```toml
# <base>/.masc/config/runtime.toml
[exec.ssh.endpoints.team]
host = "builder.example.net"
user = "masc-exec"
port = 22
remote_root = "/srv/masc/playground"
connect_timeout_sec = 10
max_concurrent_sessions = 8
env_allowlist = ["LANG"]
private_home = false
```

Assign each Keeper its own root and GitHub identity below that endpoint:

```toml
# <base>/.masc/config/keepers/research-a.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "remote_ssh"
remote_endpoint = "team"
network_mode = "inherit"
instructions = "Research assigned work and cite primary sources."
```

```toml
# <base>/.masc/config/keepers/research-b.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "remote_ssh"
remote_endpoint = "team"
network_mode = "inherit"
instructions = "Review assigned changes and cite exact evidence."
```

```toml
# <base>/.masc/config/keepers/research-c.toml
[keeper]
activation_mode = "autonomous"
sandbox_profile = "remote_ssh"
remote_endpoint = "team"
network_mode = "inherit"
instructions = "Summarize current findings and preserve source links."
```

All three names share the endpoint's `max_concurrent_sessions`; it is not 8
per Keeper. Provision each root and identity explicitly:

```sh
masc-exec-ssh-bootstrap \
  --base-path /srv/masc-workspace \
  --endpoint team \
  --shim /opt/masc/masc-exec-shim \
  --github-token-file research-a=/secure/tmp/research-a.token

masc-exec-ssh-bootstrap \
  --base-path /srv/masc-workspace \
  --endpoint team \
  --shim /opt/masc/masc-exec-shim \
  --github-token-file research-b=/secure/tmp/research-b.token

masc-exec-ssh-bootstrap \
  --base-path /srv/masc-workspace \
  --endpoint team \
  --shim /opt/masc/masc-exec-shim \
  --github-token-file research-c=/secure/tmp/research-c.token
```

The endpoint may be one operator-provisioned Linux container on this machine
or another host. MASC connects to its SSH listener; it does not create,
restart, or limit that container. Enforce its CPU, memory, swap, and pids
limits in Docker/the container runtime. Keep `private_home = false` when the
account is shared. The three Keepers have separate directory jails and GitHub
configuration directories, but they share a kernel and Unix account, so this
is a topology for one trust domain. Use separate endpoint declarations and
Unix accounts when stronger neighbor isolation is required.

A mixed fleet can therefore put isolated builders on per-Keeper microVMs and
light Keepers from the same trust domain on that SSH container. This is a
configuration choice, not an automatic placement or per-Keeper cgroup budget.

### Read sandbox failures before changing credentials

Keeper Up and dashboard profile changes check a provisioned SSH endpoint
login during admission. Existing SSH Keepers can keep reading and editing
their workspaces and running local commands during a GitHub outage, subject
to the usual SSH workspace checks. Commands that use GitHub still rely on the
endpoint's network and the Keeper's own credentials.

| Signal | What it means | First action |
|---|---|---|
| `sandbox_guest_unavailable`, including `microvm_work_volume_probe_unverified` | Guest start, adoption, replacement, or its execution transport failed. The command did not establish that its GitHub token was rejected. | Inspect the guest and transport. Do not re-login or repeatedly run `gh auth status`; that adds more exec requests to an already unhealthy lane. |
| `github_identity_snapshot_unavailable` | The Keeper's GitHub identity is what failed: a direct refresh, snapshot, or revision check, or a guest or container start that refused the identity. | Inspect this Keeper's GitHub identity with `masc keeper-github status` or the dashboard Keeper Identity panel. |
| `remote_github_unreachable` | SSH admission could not confirm the Keeper's login because the GitHub API was unreachable. | Repair endpoint networking and DNS, then re-check auth. |
| `remote_github_identity_missing` | SSH admission could not verify the Keeper's provisioned login. | Check this Keeper's endpoint login with `masc keeper-github status` before re-provisioning it. |

The Apple incident of 2026-10-28 to 2026-10-29,
[#46602](https://github.com/jeong-sik/masc/issues/46602), is an example of the
first class: a stalled runtime and global API-server lock blocked `exec` across
guests, while MASC's old envelope made it look like a GitHub identity failure.
See the [SSH endpoint runbook](operations/ssh-endpoints-runbook.md) and
[egress runbook](operations/egress-policy-runbook.md) for transport and network
diagnostics.

## Which model answers

A Keeper does not name its model. It uses an **order**: a list of services and
models, called from the top, where the next one is called when the one before it
cannot answer. A Keeper without a choice of its own uses the default order, which is
`main` in a new workspace.

Move a Keeper to another order on the **Models** screen of the dashboard, and
`runtime.toml` says:

```toml
[runtime.assignments]
reviewer = "careful"
```

[Accounts, orders and models](guides/models.md) says how to connect an account,
make an order and see why a model answered.

An MCP client can write one operator Keeper's line with
`masc_keeper_runtime_assign(name="reviewer", runtime_id="careful")`, where
`runtime_id` is the name of an order. It works from an Admin browser session, or from
a PAT whose owner is an Admin and whose scope names `use_tool`,
`manage_operator_keeper` and `manage_own_keeper`; a PAT with scope `all` is refused.
A name the server does not know is refused with the names the Keeper can take, and
nothing is written. A person's Keeper is set through `masc_my_keeper_assign`.

To have some Keepers call other models, make another order and move them to it. An
account whose key is missing gets no call: a turn goes on to the next account of its
order, and an alert names the account. When a reviewer is stuck on an account that is
out of its limit, see [reviewer quota recovery](operations/reviewer-quota-recovery.md).

### Give an order more than one step

On the server measured above, 27,136 turns settled during August. 21,365
finished; 5,706 failed. Of those, the operator disposition on 5,405 was
`fail_open_next_runtime` — the turn went on to the next step of its order and
carried on.

Current receipts do not use that label for a terminal refusal before dispatch.
They use `operator_action_required` with one of two reasons, because the two
need different operator actions: `config_invalid` when a setting was rejected,
and `authorization_refused` when the service refused the request under
authorization — in practice a weekly or five-hour usage limit, where another
account or model has to answer and no setting is wrong. Neither claims that a next
step was called.

Terminal transient network and timeout failures with no observed fallback use
`retry_later` with reason `transient_runtime_retry`. The current turn ended;
the Keeper remains live and may try again on a later keepalive cycle, but the
receipt does not claim that another step of the order was called.

Other terminal provider rejections with no observed fallback, such as an
invalid request or response parse failure, also use `retry_later`; their reason
remains `provider_runtime_error` so they do not masquerade as transient network
recovery.

A terminal internal error or accept rejection also uses `retry_later` when the
receipt records no retry (`degraded_retry_applied`,
`degraded_retry_deferred`); the reason stays `internal_error` or
`accept_rejected`. The current turn ended; the Keeper remains live and may try
again on a later keepalive cycle.

The failures were not mostly bugs. The largest reason codes were
`config_error`, `api_error_invalid_request`, `api_error_payment_required`, and
`api_error_rate_limited`. Those are the states an order of one step cannot
survive: a limit runs out, a key lapses, a service rejects one request shape,
and the Keeper stops instead of moving on.

One step per order means roughly a fifth of turns become dead turns on a
server that looks like this one. Measure yours before copying the number.

### When a provider refuses payment

If a provider gives a usable retry time with HTTP 402, the account rests until then.
Without a retry time the first refusal still goes straight on to the next account
or step. While that account observation is current, a Keeper trying the same account
first sends one short message without the conversation or tools. After a second 402
the turn goes on without being assembled for that account. If the provider answers,
the Keeper sends the full turn immediately unless a new provider wait applies.
The short call can incur a charge.
The runtime manifest records `smallest_request_sent` with
`routing_reason: payment_refused` on an undated 402 or
`routing_reason: provider_wait` when the check returns a rate or quota wait.

## Starting, stopping, watching

```text
masc_keeper_up(name="reviewer")
masc_keeper_status(name="reviewer")
masc_keeper_down(name="reviewer")
```

`activation_mode = "autonomous"` or `"on_demand"` starts it with the server, so these are for changing
your mind, not for normal boot.

Two axes are reported separately and both are normal to see together:

- **health** answers whether heartbeat and readiness checks are good.
- **lifecycle** answers whether the Keeper process exists.

A Keeper can be `running` and `stale` at once. That means the process is alive
and its heartbeat is late, which is a different problem from a dead process.

The terminal UI is the fastest place to watch several at once: **4 Keepers**
for the grouped fleet roster and 6-tab Keeper Dive, and **6 Infra → Activity &
Logs** for live events and system logs as they land. See
[`docs/TUI-GUIDE.md`](TUI-GUIDE.md).

## The daily loop

For targeted task lookup and compact census reads, see
[Reading tasks without scanning the backlog](guides/KEEPER-TASK-QUERIES.md).

A task moves through `todo`, `claimed`, `in_progress`, and
`awaiting_verification`, and ends as `done` or `cancelled`. A rejected
verification sends it back to `in_progress`.

1. You can create a task in the dashboard or the TUI. An MCP client can call
   `masc_add_task`, and a Keeper can use `keeper_task_create`.
2. A Keeper claims it and starts taking turns.
3. Work lands as file edits, commands, and board posts.
4. Verification decides whether it is finished. On the runtime measured here
   that was a separate actor, not the Keeper that did the work: the two most
   frequent board authors were `system` and `verifier_exact`.

The board is where this is visible: 2,670 posts and 1,639 comments accumulated
on that runtime. Most of the traffic is machine-written. That is expected, and
it is why the board has sub-boards and search rather than one feed.

### Set the criteria before work starts

On the dashboard, open **Work → Tasks → 새 Task** and expand
**완료 조건과 필요한 증거**. In the TUI, press `n` in **Work → Tasks**.
Enter one item per line. In the TUI, use `Ctrl+J` for a new line.

| Field | Example |
| --- | --- |
| 완료 조건 (completion criteria) | Reopening the saved report shows the same totals. |
| 필요한 증거 (required evidence) | A test result comparing the totals before saving and after reopening. |

You may fill in either field or both. Blank lines are ignored. Commas stay
inside a single item. Leaving both fields empty creates a task without
criteria. Check the wording before saving. These fields cannot be edited
after creation. The evidence requested here describes what to submit later.

Open the task details to read the original criteria. A Keeper can also
look them up with `keeper_tasks_list`, `task_ids` and `projection="full"`.

### Read a saved plan

In **Work → Tasks**, select a task and expand **작업 계획**. This also works
when you follow a link to an archived task. Opening a task without a run
leaves it unstarted. A saved revision with an empty body still has a number.

Choose **이전 판** to read the preceding revision. **최신 판 읽기** fetches
the current one. Neither action changes the saved plan. If a read fails,
**다시 시도** repeats the same request. Close the section to clear the text.

The section is hidden in shared read-only views. The server checks both
task inspection and plan access (`CanReadState` and `CanBroadcast`).

### Hand work to another Keeper

Use `keeper_task_release` with the Task ID, a summary of completed and remaining
work, and the next step. Optional `evidence_refs` retains the sources with that
handoff: `artifact:<producer-root-relative-path>`, `note:<text>`,
`board:<post-id>`, `task:<task-id>`, or `check:<run-id>`. The
next owner's claim and auto-start
preserve the outgoing author's handoff and attribution. The recipient can read
it through `keeper_tasks_list` with `task_ids` and `projection="full"`.

References do not move file bytes or grant access to a peer's sandbox. Export
files with `keeper_artifact_transfer`. The export returns the file's sha256 as
`artifact`; put that string into `masc_keeper_delegate`'s `artifacts` array.
The recipient materializes it in its own sandbox with the same tool
(`action` `materialize`, its own `path`, and that `artifact`) and claims the
released Task. `materialize` takes the sha256 of any stored blob, so the
`sha256=` value of a `[masc:blob ...]` marker works as `artifact` too. A release or a message being queued is
not completion; the finished work still goes through independent verification.

## The Gate

Five layers decide whether a tool call waits for a human. They are checked
from most general to most specific, and any of them can be the reason nothing
is asking you for approval:

| Layer | Where it lives | Scope |
|---|---|---|
| Workspace mode | `gate/mode.json`, `auto_judge` until you change it | Every Keeper: commands, file changes, connector messages and every other Gate request that is not a call to an attached service |
| External services mode | `gate/external-mode.json`, `manual` until you change it | Every Keeper: calls to a service attached to it, such as GitHub or Jira |
| Keeper flag | `always_allow` in the Keeper TOML | One Keeper |
| Keeper approval stance | `.masc/gate/` (`yolo` / `auto`, persisted across restarts), chosen under **대화 중 승인** in the Keeper's settings | One Keeper; held calls surface in TUI **2 Work → Inbox** and the Approval Strip |
| Standing rule | `gate/always-allowed.json` | One Keeper, one tool, one request shape |

A standing rule records the approval it came from (including rule renewal and expiry updates in the v12 approval store), so a rule that surprises you
can be traced back to the moment somebody granted it.

The mode follows how a call is made and not what it reaches. `git push` and
`gh pr merge` in a Keeper's sandbox are commands, so the workspace mode decides
them, also while the external services mode is `manual`. Under `auto_judge` a
model reads such a command and approves it, denies it or hands it to a person. For
a person to answer both, set both modes to `manual`: `/gate mode manual` and
`/gate external-mode manual` in the TUI, or **승인 방식** in the dashboard's
Inbox.

Three things still allow a call without a person when both modes are `manual`:
`always_allow` in the Keeper TOML, a standing rule that matches the call, and a
Patchbay patch whose judge approves it. Look at those too if a person should
answer every push.

Gate is an authorization workflow. It is not a sandbox and not a credential
boundary.

### When something begins to wait for you

A Keeper's question, a tool call or a Gate request held for approval, and a Goal
whose completion needs your confirmation are told as they begin to wait. A Gate
request the Auto Judge takes is told if the judge hands it to a person or stops
on it. It can also be told when an account the judge called failed and another
is left: no call runs then, and the judge may wait for a free seat. That notice
ends, as for a decided item, when the judge calls a model again.

| Where | What it needs |
|---|---|
| The desktop of the server's host, for the operator's own Keepers | macOS with `terminal-notifier` on the server's `PATH`, or `osascript`. No dashboard has to be open. |
| The dashboard's notifications, and a browser notification if you allow it there | An open dashboard |
| A browser notification while the dashboard is closed | An administrator selects **Receive on this device** in the notifications panel and grants permission. Open the dashboard over HTTPS or on localhost. On iPhone and iPad, use the dashboard added to the Home Screen. |

For a registered browser, save the dashboard language on that device.
The next push uses that language even after you close the dashboard.
Only the language code is copied to the worker's cache for this site.
Without a readable preference, the worker uses the browser language
if supported, then the dashboard default. To stop pushes, select
**Stop receiving on this device**.

The worker translates labels and approval instructions. It leaves questions,
Goal titles and tool names as written. If the label arguments would shorten
the message, the server sends the original wording. The Mac desktop notice
has its own wording.

A click opens the item in **Work → Inbox**. Once it is answered or decided, its
desktop notice is taken away and its dashboard notification is marked read. A
notice `osascript` posted takes no click and stays until you dismiss it, and so
does one about a tool call that was held when the server stopped. What
waited already when the server started, or when you opened the dashboard, is in
the Inbox and is not told again.

## Compare delegation candidates

Use `masc_keeper_list` to find names. Check `total`, `limit` and `truncated` to
see how much of the list you received. Use `detailed=true` for full rows. Compare
one to sixteen distinct names in one call to `masc_keeper_delegate_targets`.

```json
{"names":["reviewer","writer"],"include_roster":true}
```

`targets` reports the live turn and queue in request order. With
`include_roster`, registered operator Keepers also have a `roster` with
status, phase, health, pause state and `runtime_path_rest`. A resting path
reports its release time in `release_at`. The tool reads the queue and
status separately. This read reserves no work.

A personal Keeper or a missing registration, profile or runtime route
yields `roster: null`. If the queue read itself fails, the row carries only
`name` and `unavailable`. Omit the option for just the live turn and queue.
Pass `name` to `masc_keeper_list` for details such as recent turns or a
failure diagnosis. For a Keeper you may not read, the diagnosis says the kind of
failure and not its cause. Submit the work with `masc_keeper_delegate`.
Use the original `target` and `operation_id` with `masc_keeper_delegate_status`
to confirm the result. A new delegation can still be waiting when its tool
call succeeds.

For a queued or running delegation routed back to a Keeper, the receipt
and pending status include `on_completion`. MASC queues the completion
notice for a later Keeper turn. Work on something else or finish the
current turn so the Keeper can take that notice. A client waiting for
session input (for example, Vibe's `self.wait`) cannot receive the event
from the Keeper queue. Cancelling a queued delegation sends no notice.
If the operator interrupts a running turn, MASC records a failure and
queues a failure notice for the requesting Keeper.
A repeated submission keeps its original route and operation ID. When
the operation has ended, use its status to read the outcome.

When the history contains a structured tool call and its
matching result, the compacted summary keeps both lookup values alongside
the call ID. This includes a retry that returned the original receipt.
The collaboration view counts only the first submission. A text-only
history supplies no such reference. The delegated text stays in the
archive. Older entries can roll out of the summary, so check
the work record before repeating a request whose receipt is missing.

## Follow an input through a turn

For a direct request, MASC also tells the receiving model who sent the original
operation. A registered Keeper stays distinct from an unattributed
`local_request`; the latter is not proof of operator identity. A tool call
from a session that is not a Keeper's own turn, such as an MCP client, is an
`agent_session` under the name that session gave; MASC does not verify that
name. The chat history shows it as an agent session, not as the operator.
This source observation remains bound to that operation through tool use and
host resume cues. It grants neither operator authority nor Task ownership.

Open a Keeper's Turn Inspector and select a turn, then **입력과 실행**
(input and execution). The view uses the complete `turn_ref` — trace and
absolute turn together — rather than joining nearby timestamps.

- **Input stimuli** lists the queue sources observed at turn entry, their
  snapshot references, admission revisions and first-admission clocks. This
  records intake. Queue outcomes are joined from the reaction ledger by the
  exact stimulus ID, snapshot reference and admission revision. The view keeps
  completed-turn ACK, HITL terminal ACK, cancellation and transfer distinct.
  It shows when the ledger was read and any damaged rows or storage failures.
  No matching receipt means only that none was observed in that read; it does
  not establish current queue status. An ACK is not proof of PR approval or
  another business result. Conflicting receipts remain unresolved.
- **Board comments and reactions** links the writer-recorded comment, parent
  reply and reaction target, including reaction removal. It reads the selected
  turn's exact executions, including committed inline Skill children, beyond
  the recent-call window and requires the
  existing Admin permission for raw tool records. These are same-turn actions;
  they do not establish which input caused each action. Missing or malformed
  facts, including older records without this evidence, remain unconfirmed.
  No-action intent is not inferred from missing writes. Async work completed
  after the turn is not backfilled into that finished turn's actions.
- **Runtime choices** shows the same turn's manifest events and recorded routing
  reasons. Multiple starts remain ambiguous; incomplete or damaged scans cannot
  establish that a start was unique.
- **Prompt and actual input** opens that turn's request-capture messages, System
  prompt, and tool schemas. Multi-turn prompt captures are read through the
  Admin-protected routes `GET /api/v1/keepers/<name>/prompt-captures` (newest-first
  turn index), `GET /api/v1/keepers/<name>/prompt-capture?turn_ref=<ref>` (hydrated
  turn capture), and `GET /api/v1/keepers/<name>/prompt-diff?from=<ref>&to=<ref>`
  (structural and line-level turn diff); the retired `/last-prompt` endpoint has
  been removed. In the TUI, open **Keepers → Trace → Context → Prompt Blocks**
  (`v` to switch Context views, `<` / `>` to step turns across captured history,
  `Space` to cycle `Block Text` / `Block Diff` / `System Prompt` / `Assembled`,
  and `w` to enter `Block Diff` and cycle the comparison turn).
- In the dashboard's **Diff** view, **공통 앞부분** counts consecutive matching
  bytes from the start of each captured text. System and extra context are
  compared separately. The count includes separators and partial matches
  within a block. Reordering unchanged blocks can change the assembled text.
  A value of 0 means the texts differ from the first byte. Older servers
  may omit the count. These UTF-8 byte counts cannot establish cached tokens.
- **받은 프롬프트 (Received Prompts)** shows the blocks prepared for the first
  request. When a retry prepares the same turn again, the timeline keeps its
  latest preparation. Block sizes count UTF-8 bytes. The assembled System
  prompt and extra context can also contain separators. A resumed client can
  reuse context it already holds. Use the provider request when available to
  check what was serialized. The comparison counts whole consecutive blocks
  with the same order, destination, byte length and digest from the beginning.
  The first difference refers to the prepared blocks. The provider can apply
  other tools, instructions and history before that content.
- While **받은 프롬프트** is open, notices about this Keeper's turns refresh
  the capture index and turn records together. **최신 턴 따라가기** starts
  on. Selecting a turn, filtering blocks, opening a block or inspecting
  another view such as **턴 비교 Diff** keeps that turn in view. Check
  **최신 턴 따라가기** to return to the most recent capture. A selection
  outside the list stays unavailable until you bring it back into range
  or pick another one. Use **이전 턴 더 보기** in the notice to search
  a larger window when available. The comparison reopens when both
  chosen turns return. A missing explicit baseline never silently changes
  to a different turn.
  If a retry replaces the preparation, its blocks and provider input are
  read again. A temporary list failure marks the previous values on screen.
  A failed detail read can recover with the next turn notice while open.
  An access refusal withdraws both lists until the refused read succeeds again.
  You can also use **새로고침** to reload the selected details.
- **Prompt Cache** divides cache reads by total input tokens. Input already
  includes reads and writes. Output is separate. For example, reading 186,601
  of 187,087 input tokens gives 99.74% on the last request. The same session
  can read 3,049,233 of 3,077,585 new input tokens over the turn (99.08%).
  The timeline and bar give priority to the resolved increase for a new or
  resumed session, a client turn total, or the sum of measured responses
  on the answering attempt. A transport retry can serialize a request twice
  before a response supplies one set of counts. A missing baseline, counter regression or gap in
  request counts leaves only a separately measured last request, if available.
  Only a measured zero read with positive input gives 0%. The panel identifies
  excluded attempts and earlier client readings when recorded.
  A settled capture may arrive before the matching turn record. In that case
  the panel can show the total and any measured first request. The context
  window, latency and last request need the turn record. A repeated session
  counter with no input increase supplies no read percentage for this turn,
  including older records without a session start or resume marker.
  For direct calls, the first and last requests must fit together in the
  reported sum and leave room for any intervening requests. If the last
  request disagrees, the page keeps the verified sum and withholds that
  request's counts, context fill and latency.
- **First and last requests** show the scope behind that total. A new turn
  can start cold and finish with a high cache read share after tools run.
  Codex supplies a measured request alongside a running count. Its first
  measured frame must agree with the starting input and read counters.
  If the first frame repeats both counters from the previous turn, only
  the first distinct measured increase can qualify. A gap remains unknown.
  Claude Code supplies root assistant inputs separately from its result.
  An ACP client's held context describes occupancy only. Earlier records may
  lack the first measurement or request sum. No client reports per-block hits.
- For a measured **new Codex session**, the prompt panel can show why the
  host opened a thread. A temporary run, missing session, missing settlement,
  recovery, or changed session binding can each require a start. The binding
  covers tool definitions, native permissions, the account home and context
  format. A changed binding does not identify which component changed.
  A new session can still read cached input. Resumed sessions and older
  records without a recorded decision show no start reason.
- On a measured **resumed Codex session**, expand the delivery details to
  see how the host built the input on the completed attempt. The System row
  describes any additional Developer packet for System updates. It separates
  a complete refresh, a snapshot of standing observations and no refresh.
  The other rows describe decisions made while building the User input.
  An observation originally issued as System can appear here when the
  host routes it through the User prompt. Observations omitted from User
  because a separate Developer snapshot carried them have no User row.
  If the host cannot split the System text, a full refresh and a User row
  for the same observation can both appear.
  The host can send a whole block, send selected facts or sections with a
  notice, or omit a block already delivered to the session. Some blocks go
  out every turn even when their contents match. Opaque carriers and World
  State containing private connector memory have no individual delivery
  label. These choices describe host delivery only. They cannot establish
  model-side retention or a cache hit for any block.
- On a measured **Claude Code turn**, open the details to distinguish a new
  conversation, a temporary conversation and a resume. A resume uses the
  same User block decisions as Codex. Claude Code has no Codex Developer
  refresh row. If the client reports a compression boundary during that turn,
  the panel marks it separately. The host clears carried context receipts at
  settlement, so the next resume can send an unchanged memory block again.
  A boundary observed after dispatch does not change the delivery shown for
  that input. Older captures, missing usage and failed attempts cannot supply
  this detail. When a tool ends the turn or the host yields, the host can
  settle the turn without a delivery record. In that case compression can
  clear the held context even though the panel shows no compression marker.
  Other clients with a turn total do not inherit this label.
- On a measured **ACP turn**, the panel identifies the input that went to
  the session. If a planned resume opened a fresh session instead, the
  panel shows a start with no block decisions. A resume can show the same
  User block decisions as Codex and Claude Code. The host reports them
  with a turn total or a session increase, according to the ACP driver.
  The recorded input stands even when the client later compresses the
  conversation. A cleared holding on its own cannot prove compression.
  Older reports, a host stop or missing measurements can lack this detail.
- **Skill calls and use** distinguishes invocation, delivery and observed action.
  It looks up the physical receiving turn across retained activation ledgers,
  including results whose original invocation belongs to another trace. Each
  result retains its complete original activation frame and original ledger
  revision. Physical actions and their causal links are counted separately.
  Coverage gaps remain visible; an empty incomplete scan does not establish
  that the turn received or used no results.
- **Tool results** joins the turn's execution IDs to tool-call records. Missing,
  foreign or duplicate records remain unconfirmed. A tool's return status does
  not establish the success of an external PR review or merge.

The runtime trace API accepts an exact `trace_id` and `turn_id` at
`/api/v1/keepers/<name>/runtime-trace`. Its public intake projection includes
source references, not input bodies. Servers predating that projection show
unavailable intake metadata in the inspector. Observing a source at turn entry
also does not describe sources deferred before that turn.

Skill receiving-turn evidence is read through
`/api/v1/dashboard/skill-activations/physical-turn?turn_ref=<trace#absolute-turn>`.
Its coverage describes the retained trace snapshot, not all historical activity.
Original invocation and later receipt or action remain separate facts.

## Use a Keeper from Slack or Discord

Follow [the Slack installation and guest guide](guides/slack-keeper-app.ko.md)
to connect one Slack app to one Keeper and register its owner. An unused
invitation and an active guest grant are different entries. Withdraw a code
before redemption or revoke the grant afterward. On Discord, check the
[server or channel binding](CONNECTOR-CONFIG-SCHEMA.md#discord-in-process-gateway).

| Task | Slack | Discord |
|---|---|---|
| Answer one supported question from an operator Keeper | The registered owner uses a button or dropdown. Confirm multiple choices with **답 보내기**. | The person who made the request uses buttons, an overflow menu, a select or a text modal. |
| Approve an operation | Only an operator Keeper can ask in its registered owner's DM. The Dashboard and TUI also handle approval. | Review on the Dashboard or TUI. |
| Compare values | Ask for a table and chart. Slack can display native tables and plots. | The reply can contain aligned rows, a chart image with text values, or a text file for large tables. |
| Inspect a long thread | Open **기록** in the connector timeline and select **원문 전체 보기** on a message. | Use the same control. A missing record is left unavailable. |

Ordinary channel members may see questions, choices and answers. Keep
private decisions in a private conversation. Check the original message
when a delivery is incomplete. A timeout can occur after an action has
taken effect. See [delivery status](CONNECTOR-CONFIG-SCHEMA.md#delivery-status-and-the-connector-timeline)
before asking the Keeper to repeat it.

## Pick a model for one Discord question

A regular mention still starts a question as usual. To choose a model first,
select the actual bot in Discord wherever the examples say `@bot`.

1. In a connected channel, send `@bot /model Why do we see one side of the Moon?`.
   The bot lists the Keeper's available choices without starting a model call.
2. **Reply to that list**. If the model you want is number 2, send `@bot /choose 2`.
   Use `@bot /choose 1` for automatic routing or `@bot /choose cancel` to stop.
   When only one model is shown, 1 sends the question to that model first.
3. If you started with just `@bot /model`, add the question in your reply, such as
   `@bot /choose 1 Why do we see one side of the Moon?`.

Only the author can use a menu, once in the same conversation within 15 minutes.
Open a fresh menu after a replacement, a binding change or a server restart.
Use a regular mention for images and files. The Korean aliases are `/모델`,
`/선택` and `/선택 취소`.

The choice applies to this Keeper's first attempt on this question. Quota and
tool restrictions can move another model ahead. Future questions and other
Keepers keep their orders. Sending a question can incur cost and the
connected tools retain their configured external delivery and submission behavior.
Try the example under **Settings → Messengers & webhooks → Discord** without sending anything.

## Keeper turns with a Lane Add-on

An attached package can contribute tools available to the Keeper and read-only
Skills. For example, the Keeper can load `msx-observe` and call
`masc_machine_screen` to receive a PNG and frame number in the turn's tool result.
A subscribed output adds a reference for a new observation. The Keeper reads
the observation using `masc_lane_updates`.
See the [before-and-after example](guides/web-lane-addons.md#keeper-컨텍스트는-어떻게-달라지나)
and the [subscription guide](guides/lane-subscriptions.md).

## When something is wrong

| What you see | What it usually means |
|---|---|
| Background Execute returns `request_id` but no final result arrives | Find that request ID in the server log. A line that says `is still open` names what failed, and the server tries it again on each maintenance pass. Check the files or service the command could have changed before running it again. |
| Keeper missing from the roster | Its TOML failed to load. Empty `instructions` and unknown keys both fail closed |
| Mentions never reach a Keeper | A `mention_targets` entry that is one string containing separators |
| Turns fail in bursts with the same reason code | A state of the service — limit, key, rate limit. Look at the accounts of that order on the **Models** screen |
| `running` and `stale` together | Process alive, heartbeat late. Not a dead process |
| A field shows `—`, loading, or failed instead of `0` in the TUI | The read has not settled or failed (`Observed.t` never fabricates `0`). Press `I` to check the Incidents drawer and `r` to refresh |
| Everything looks stale after an edit | Two roots. Check `effective_base_path` and `effective_masc_root` in a signed-in `/health` |

If `the receipt was not written` appears with `cannot verify the background
run's Keeper`, the server could not verify the original Keeper's identity when it
tried to save the receipt. The result is saved. The receipt arrives once the
Keeper's metadata can be read again, and a conversation that waits for it waits
until then.

A receipt with `not_started` says that the server never ran the command. One
with `unfinished` says that the server lost the run, so the command may have
changed files or a service.

`wake deferred` or `wake held by shutdown` means the server saved the result.
It retries notification for unread receipts when intake is available again.
After permanent deletion from the dashboard, a Keeper created with the
same name cannot receive the previous Keeper's result.

For a typed rate-limit failure, the execution receipt's
`runtime.lane_evidence.failures[].failure.cause` and the candidate terminal's
`failure.cause` retain `kind: provider_rate_limited`, the provider when known,
the provider's `retry_after` hint in seconds, and its diagnostic separately.
A null hint means no wait was stated; it is not zero or a locally chosen delay.
The hint is relative to the provider response, not to when you read the receipt,
and does not promise that a retry was scheduled. Chat failure summaries describe
the same observation. The walk through the order still decides whether to retry or
to call another account.

Runtime-owned files outside `.masc/config/` are not inputs. Keeper snapshots,
task stores, board logs, receipts, and approval history are written by the
server; editing them by hand is how you get a state nothing agrees on.

## Waiting messages during Codex work

A message that arrives while a direct Codex operation runs waits in the queue.
MASC does not ask the running turn to stop. The turn finishes on its own, and
the Owner then starts the waiting message. Use the interrupt controls to stop
the running turn sooner.

A direct operation can also end at a checkpoint instead of an answer, for
example when a tool result arrives later. The retained continuation survives a
restart until a run takes it up. A changed conversation, or on Codex and the ACP
clients a changed tool list, requires recovery instead of replaying the original
input into a new session.

## Requests that a server restart cuts

A restart ends the run of a request and not the request. The next start puts the
request back where it stood in the Keeper's queue, ahead of the ones that came
after it, and it runs again:

- An Agent API call that was still open goes on from its last checkpoint. A tool
  that was running is not run again; the model is told that its result is
  unknown.
- Every other run starts again from the message. The Keeper is told that an
  earlier run was cut off and that what it did stays done. Its history and the
  retained results of MASC tools show part of that work. A MASC tool call that
  was cut, with no result recorded, is named with its main argument, such as the
  command it ran. It may or may not have taken effect, and the Keeper decides
  what to do about it. What an official client did with its own tools, such as a
  file it edited, is not listed.

The request fails instead, and its line in the chat says so, when:

- a person had stopped the run,
- an Agent API call of the run ended while nobody knows what one of its tools
  did, or the record of that call cannot be read,
- the run had taken a person's answer that nothing else holds, or
- the chat already holds its reply to Slack or Discord, and nobody knows whether
  that reply was sent.

Claude Code, Codex and the other official clients keep no such record of a call.
A request that one of them was answering does not fail because a tool was
running. It starts again from the message.

A request does not run again when the chat already holds its answer for the
dashboard or for another Keeper. It has that answer.

To drop a cut request, cancel it in the queue. The chat keeps the MASC tool calls
that had their results. A request that ends the server each time
it runs is taken up again after every start, so cancel it or pause the Keeper.
Once the restart has failed an operation, an interrupted execution that
holds no native call, checkpoint or Gate approval no longer holds back clearing
the Keeper's history or retiring the Keeper.

## Retrieve memory for a purpose

With recall enabled, a Keeper can see a digest of its ordinary memories,
including each displayed claim and its exact `memory_id`. The digest has a
byte budget. Omitted facts may still be in the store. An artifact-only
request can instead receive a reference to a paged snapshot.

Use `keeper_memory_search` for missing facts. It can look up current claims,
check matching files and search history. For a correction, use the full ID
of the current claim from the digest, a current result or its write receipt.
A historical match may describe another event or a rule that has changed.

The shared memory notice reports what the Keeper can look up. Use
`keeper_workspace_memory_read` to search for a decision, or, where the
operator turned on `workspace_memory_reader`, to ask a `question` in a
sentence. A separate model then reads every shared memory the Keeper may read
and picks those that help, also when they use other words. The Keeper's turn
waits for it, from seconds to a minute or more, and each question costs an
input as long as all those memories. A search by words is faster and calls no
model, so it suits a Keeper that knows the words. Open a World
result by its `target_id` and check scope, revision, source states and
conflicts. For example, an earlier release approval can help locate the
review, but the Keeper needs the decision for the revision being released.

A live `keeper_tool_search` can load a deferred reader. When retrieval
is unavailable, the Keeper should describe the gap if it matters to the
answer. See [the recall contract](spec/12-memory-systems.md#recall-contract).

In the recorded input for a reply, open a World search result and choose
**공유 기억 검색 결과 대조**. This checks the page on demand. For a verified
fact, **형성 기록** opens its history at the revision in that input. A search
can match a title or a facet. A result with no recorded change sequence
has no verified version link. If the server rejects the comparison request,
check that the server and dashboard versions match. For a temporary
failure, **다시 시도** requests the same captured page. Neither action runs a
new memory search.

### Check which memories went into a request

Under **Keepers → Memory → 최근 대화**, choose a range of 10 or 100 captured
turns. The buttons under **일반 기억 묶음** count each turn with ordinary
fact IDs once. Choose a button to see the facts in those turns and open a
conversation. Choose the same button again to include all conversations.

- **전체 전달** means the client host sent the entire recall block.
- **이전 전달로 생략** means it relied on an earlier delivery and skipped
  that block on this turn.
- **일부 전달** leaves the individual facts that reached the client unknown.
- **전달 미확인** means the capture lists facts but there is no confirmed
  action for that block. A fresh session can have this status. When the
  measurement is available, resumed ACP, Codex and Claude Code sessions
  use the same block decisions as the prompt panel. A client reporting
  cache reads alone supplies no delivery evidence.

**기억 조립본 보기** shows what MASC prepared. A retry can replace that
capture. Refresh the memory list if the open copy and the list disagree.
Use **자주 찾은 기억** for searches, including facts found only by a tool.
A capture, a delivery decision and a search each record a different step.
None establishes that a fact changed the answer.

### Correct a memory

In **Keepers → Memory**, open a fact and choose **고치기**, or choose it in the table under **자세히 보기**. Change the text and select **저장**. The corrected text is available for the next turn. It may fall outside the digest, so use current memory search to confirm it. The journal keeps the old text, and **바뀐 기억** shows the two side by side. An Admin can correct the memories of an operator’s Keeper. Only the owner can correct those of a personal Keeper.

Memories that the Keeper derived from the old text leave together with it. The form names them before you save. A corrected memory that the Keeper derived from a Board post that is not public stays as private as it was, and leaves when the memory it was derived from leaves. A memory that follows a source file is corrected in the file. The Librarian may later reword or retire a corrected memory, as it may any other.

The correction updates this Keeper's memory. A World fact may still carry
the earlier wording. Check its sources before acting. The Workspace Memory
Curator processes newly eligible facts when
`[runtime.exact_output_lanes.workspace_memory_curator]` is enabled.

### Illustrate a memory

In **Keepers → Memory**, choose a current fact or open a Discord personal memory, then open its postcard. **Draw** sends the selected sentence to the model that draws images. The illustration uses the Keeper’s Candle portrait and current outfit. A model that reads images can also receive the rendered portrait. A personal Keeper calls an HTTP model with its owner’s account, and that model has to draw images.

Use **Keep this edition** to choose the image that opens with the memory. Redrawing adds another edition. In the TUI personal-memory list, select a row and press `o` to open its gallery in your browser. The browser session needs access to that Keeper’s private memory.

In the Dashboard or TUI wardrobe, open **Chapel** or **Eclipse** to see a scene drawn from that Keeper’s own current ordinary memories. Each visit asks the image model to choose a remembered detail and interpret it at the local time. Keeping the scene open brings a new painting each quarter hour. The wardrobe shows an empty state until the Keeper has a memory to illustrate. It says so when that Keeper has no model that draws images.

## Inspect images directly

Read an image block already attached to the model-visible message directly.
When only a Keeper-local image artifact handle or sandbox path is available,
start with `keeper_image_read`; a handle alone does not mean the pixels have
been read.

`keeper_image_read` supplies original image pixels to the current model, without
invoking a second model. Provide exactly one `artifact` handle or a `path` in
the Keeper's own sandbox. An `artifact` handle is the 64-character lowercase
SHA-256 of the image bytes (or `att_<sha256>`): the value a Keeper
image/screenshot tool returned, or the SHA-256 that an image handle in the
conversation names. The tool looks for the bytes in this Keeper's image store
first, then in the history media store, where the conversation keeps its
images. A digest neither store holds reads nothing.

A lane row can name a picture as `lane-png:<sha256>` evidence that neither store
holds. Read it with `instance_id`, `seq` (the number in the row id
`<instance_id>/<seq>/<row>`) and `evidence_uri` together. The instance must be
one this Keeper can already read with `masc_lane_slice`, and that observation
must name the picture. A successful read keeps the picture as an attachment
that any Keeper knowing its SHA-256 can read.

The tool uses
the same path boundary as `Read`, verifies stored hashes and applies the existing
image size and media-type limits. A successful read retains a rotating browser
frame so its handle remains readable.

The model catalog says whether a model reads images. For a model the catalog does not
have, such as one on your own server, write `supports-image-input = true` in
[its table](RUNTIME-TOML-REFERENCE.md#runtimeservicesservicemodelsmodelcapabilities);
without it an HTTP model gets no images. When image admission is unavailable,
the normal tool surface excludes `keeper_image_read`, including deferred and
discovery results. A defensive admission hook rejects any attempted read before
reading pixels; a rejected call is not required to establish this normal exclusion.

Use `keeper_analyze_image` when the capability of the current model and the actual
tool surface confirm that direct reading was excluded for unavailable image admission,
after an explicit native admission rejection, or when you deliberately want
another model's text interpretation. That tool makes a separate inference with the
model that reads images for the others
([`[runtime.media]`](RUNTIME-TOML-REFERENCE.md#runtimemedia)). An unloaded schema or
unsuccessful tool search alone
does not establish unsupported image input. Neither do model/provider names,
older skill instructions, file/artifact failures or account quota errors; diagnose
those failures separately.

If a model that reads images still rejects direct reading, look at what the GraphQL
field `runtimeResolved` says of it: `supportsImageInput` is what a request is
allowed. It is false when its table in `runtime.toml` turns image input off, and when
the client that calls it cannot carry images. This tool does not change the settings.

Connecting an account and a successful text or tool check do not establish that an
image was read. Verify image delivery with an actual pixel-reading request on that
account.

### Check which guidance is live

Source edits, independent source review and observed live behavior are separate
evidence. For an authorized change to the shared runtime prompt, read the
`keeper` entry from GraphQL `Query.prompts`, preserve its effective text, then use the
authenticated prompt API to set the override and read back its source and
effective value. Do not edit managed prompt copies directly. Per-Keeper
`keeper.instructions` remains a separate source.

Server start does not update existing built-in skills: it leaves packages from
another release in place and keeps local modifications. `scripts/install.sh`
(without `--no-seed`) and `scripts/install-local-build.sh` update those of the
workspace they install for. For another workspace, or when a binary was put in
place another way, run the deployed binary's
`masc init --skills-only --base-path BASE`
and inspect each package's result. Kept operator changes need review before an
explicit revision-pinned replacement; follow [builtin Skill updates](guides/builtin-skill-updates.md).
Refresh the running catalog through the authenticated `/api/v1/skills/refresh`
operation, then verify the selected source, skill reference, content revision and
resource contents on a new invocation. Already-delivered instructions do not change.

For tool descriptions, verify the deployed artifact and the model-visible
description/schema. A source file change or prompt API readback does not establish
that a selected skill or tool description changed, or that a model received image
pixels. Record the specific runtime and actual pixel-reading result separately.

## Send a sandbox file to a chat

A Keeper sends a file from its sandbox to Slack or Discord in two calls. First
it calls `keeper_artifact_transfer` with `{"action":"attach","path":"reports/summary.pdf"}`.
The file becomes one of the Keeper's attachments and the result carries its
`attachment_id`. The Keeper then puts that id in `keeper_surface_post`
`attachment_ids`. `name` changes the file name people see. In a text file, these
arrive as `[REDACTED]`: the values registered as secrets of the Keeper, what has
the known form of a secret (a private key, a token of a known kind), and the value
of a credential header or a cookie that is written as `Name: value`. Any other
secret in the file goes out as it is: the one in `API_KEY=...` or `password: ...`,
a key of letters only (`X-Api-Key: hunter`), or a cookie in a HAR file, which
keeps the name and the value of a header in two fields. A format the server
does not read, such as an archive, goes out as a download. A file that opens as
HTML or SVG markup is refused, so a Keeper saves an SVG as a raster image first.
The general sandbox image ships `convert` for that
(`convert icon.svg icon.png`). Only the Keeper that attached the file can
send it. A Keeper's unposted attachments share one temporary budget and the
oldest is dropped when it overflows, so the Keeper attaches right before
posting.

In Slack and Discord, eligible media generated in the selected response
can accompany the final answer. `keeper_voice_clip` creates an attachment
without playing it on the host. A turn that ends with
`keeper_surface_post` has no reply, so that post must name them in
`attachment_ids`. Screenshots, sandbox files and files people sent stay behind
until the Keeper posts them with `keeper_surface_post`. Keep the
attachment ID and request only the destination you intend to share it with.
See the [Slack](../skills/slack-keeper/SKILL.md) and
[Discord](../skills/discord-keeper/SKILL.md) examples.

## Publish a report as an artifact

Ask a Keeper to publish a report when you want to reopen it outside the
conversation. `keeper_artifact_publish` accepts `title`, `summary`, `format`
(`markdown`, `html`, or `html_with_scripts` for a page that the reader operates) and
the complete `content`. A page that a tool already
stored is named by its sha256 as `artifact` instead of `content`, so the Keeper
does not write it out again. Optional `task_id` and
`goal_id` link it to the work. The running Keeper supplies the author identity.

Open **Knowledge → Artifacts** in the web dashboard to search the published list
and read a document in a viewport-filling reader (in TUI v2.6, open
**3 Knowledge → Artifacts** to browse artifacts, preview structured HTML/Markdown/JSON,
copy raw bodies or SHA-256 hashes, and export files locally). Use
Back to list to
return to the catalog; expand Report information for author and work links.
The reader offers preview, source, version selection, copy-link
and download. An HTML download saves the previewed document, with the
foundation styles and synthesized charts; copying the body copies the stored
source as is. **내보내기** converts the shown version to PDF, HWPX, HWP, DOCX,
PPTX, XLSX, Markdown or HTML; see
[the export guide](guides/artifact-export.ko.md).

The reader never runs the scripts of an `html` artifact. One stored as
`html_with_scripts` also opens still, and runs only after you press **움직이기**;
**멈추기** takes it away again. **전체 화면** fills the screen with the running page,
and Esc brings the reader back; a browser that does not support it shows no such
button. The page cannot take the screen by itself.
It runs in a frame that has no sign-in session and
cannot reach the dashboard. The notice beside the button says what may still leave
your browser. In Firefox, and probably Safari, a page that never stops computing also
holds up the tab around it: close the tab, and the page opens still next time.
A shared link opens the same way, with the same buttons, for a reader who is not
signed in. Stopping the share refuses new visits; a tab that is already open keeps
the page and its buttons. The downloaded file has the scripts turned off, and the page
is not exported as HTML.

To revise a report, supply its `id` and latest `expected_revision` together with
the replacement fields. A stale revision is rejected. Previous versions remain
readable through their version links. Existing workspace files appear only when
a Keeper or authenticated operator explicitly publishes their content.

Published artifacts are discoverable by Keepers throughout the same workspace.
Use `keeper_artifact_draft` with `action: "find"` and a `query` to find candidates
by title, summary, any revision author, Task or Goal. An empty query lists the catalog.
Pass the returned `next_cursor` with the same query until it is null; a change
to the matching candidates, catalog diagnostics or query invalidates the cursor.
Unrelated publications do not interrupt the search. `unreadable_count` reports catalog entries
that could not be read. The catalog is read entry by entry, so even with no
errors an empty result is not an atomic proof of absence while other writers
are publishing; concurrent first publications can create separate artifacts.
A very large candidate can omit metadata while retaining its ID and
revision; read that publication to inspect it.

`action: "look"` answers with pictures of an HTML artifact as a reader sees it:
one screen after another on a `phone`, a `laptop` or a `desktop`, four at a
time, from `first_screen` on. It goes down the page and turns slides laid side by side
(`scroll-snap-type: x`) where they stand. A Keeper can see an overlap or a cut table there and correct
it in the next revision. Scripts do not run, and a picture that the Keeper may
not open is missing. The host needs the document renderer, which
`masc document-renderer-setup` builds.

`action: "published"` reads an artifact's latest published source and revision
history. `action: "open"` joins the shared draft of a Markdown publication,
including one another author published; an HTML publication has no shared draft.
An existing draft can be older than the latest publication: compare its
`base_publication` with the latest revision before editing, because `publish`
answers `publication_moved` when they differ.

`read` returns the draft's blocks. `edit` changes them and takes `expected`, the
draft revision you last observed. Edits others made to other blocks, or to other
lines of the same block, are merged. An overlapping edit returns a conflict:
resolve it, then send a new `edit` with `expected` set to the returned
`current_rev` and a fresh `request` id. `discuss` comments on a block, and
`@<Keeper>` in a comment sends that Keeper a message.

`action: "publish"` with `target` and `draft_revision` publishes that draft as
the artifact's next revision and moves the draft's `base_publication` to it. If
the result is `base_uncertain`, keep the original target, draft revision and
metadata. Repeat the call with `recover_publication` set to the returned
`publication` number. Recovery checks that revision and never publishes a new
one. If the latest revision moved, read it before deciding what to publish.

If someone else has published one revision
whose body is exactly this draft's text, a call that names a `title`, `summary`,
`task_id` or `goal_id` it does not have answers `publication_moved`. Publish once
without those four to take that revision as the draft's base, then publish with
yours.
Choose whether a candidate is the same document from the work context, not its
title alone. Workspace discovery does not enable the separate external-sharing
switch or make private HTTP reads public.

See the [artifact design and HTTP contract](design/report-artifacts.md).

## Where the numbers here came from

Every count in this document was read from one live runtime on 2026-08-25 —
eleven Keepers, `.masc` under a single base path — and describes that runtime,
not a guarantee about yours. The turn figures come from
`.masc/keepers/*/execution-receipts/`, the field counts from
`.masc/config/keepers/*.toml`, the board figures from the board JSONL files.
Re-run them on your own root before treating any of them as a target.

## Related

| Document | Use |
|---|---|
| [`docs/KEEPER-IDENTITY-MANUAL.md`](KEEPER-IDENTITY-MANUAL.md) | attaching work services to a Keeper |
| [`docs/KEEPER-FILE-MODEL.md`](KEEPER-FILE-MODEL.md) | The full Keeper TOML field contract |
| [`docs/TUI-GUIDE.md`](TUI-GUIDE.md) | Terminal UI surfaces and keys |
| [`docs/ENV-CONTRACT.md`](ENV-CONTRACT.md) | Environment variables the runtime reads |
| [`docs/guides/sign-in.md`](guides/sign-in.md) | Signing in to the dashboard, the TUI and MCP clients, and Admin requests |
| [`README.md`](../README.md) | Install, MCP client setup, and the dashboard |

`activation_mode` is the single Keeper activation setting. `manual` never
starts the owner by itself. Work addressed to a stopped `manual` Keeper is
accepted and waits in the durable queue until an operator starts the Keeper.
`on_demand` restores the owner at startup but does not invent periodic work.
`autonomous` also allows periodic self-directed turns. Direct messages,
approval continuations, and due schedules remain requested work in every mode;
operator pause and shutdown still prevent execution. The global
`autonomous.enabled` setting controls automatic startup and spontaneous work.
The periodic interval is `heartbeat.interval_sec` in `runtime.toml`, and a
saved value holds at once. While nothing comes, the next waits are twice and
then four times as long. The shipped 1800 seconds make that 30 minutes, 1 hour,
then every 2 hours. By default, an idle Keeper sees a new Task at its next
wake. A Patchbay cable from `task_created` with `wake = "now"` requests an
immediate wake for the selected Keeper when the Task matches its filter.
Check that connection before sending a message to hand the Task over.
Wake hints do not reset the pending deadline or create work by themselves. A completed
turn serves a schedule once every entry in its final dispatched batch has
a confirmed acknowledgement. The next self-wake is one base interval after
completion. If the same turn also reacted to a message, that next self-wake
remembers the reaction and uses the base interval once more.

Before provider dispatch, the queue check removes withdrawn entries from
the list the turn will acknowledge. The prepared request can still contain
their text. Cancellation cannot recall an input the turn has already read.
After that check, withdrawal settles the entry without a receipt. The
remaining entries can still be acknowledged. The schedule cannot reset
the deadline in this case, or on failure, checkpoint or incomplete
acknowledgement. The independent timing rules for a reaction or a due
periodic boundary still apply.

At a checkpoint, unfinished schedules stay in the queue. If the checkpoint
observes that the only unfinished schedule was withdrawn and all other
inputs settled, the loop can inspect the next queued request immediately.
It still records no schedule completion. A replacement with the same ID
retains its own queue position and requires a new turn.

## Choose a local time for repeated work

Open **Work → Schedules** to create or edit a daily or cron schedule.
Choose the region where the work should happen. A daily report set for
09:00 in `America/New_York` stays at 09:00 when the UTC offset changes.
An optional start date belongs to that region. The server chooses the
first matching time on or after that date that is still in the future.

For the same schedule through `masc_schedule_create`, set
`recurrence_kind=daily`, `recurrence_hour=9`, `recurrence_minute=0` and
`recurrence_timezone=America/New_York`. Use `recurrence_start_date` in
`YYYY-MM-DD` form if needed. Omit the explicit due time and delay when
using a start date.

The clock skips a time that does not exist. A repeated local minute runs
only once. On the day New York turns its clocks back, a cron rule of
`*/15 * * * *` moves from the first 01:45 to 02:00, 75 minutes later.
For a fixed 15-minute gap use an interval of 900 seconds.

The server needs system time zone files (`zoneinfo`) for named regions,
including `Asia/Seoul`. Restart the server after updating the files.
UTC, KST and signed offsets such as `+09:00` use fixed clocks. If a region
is missing after moving a workspace, a delivery with an existing due time
can still succeed. The schedule stops when the server cannot calculate
the next time. Look up the schedule ID in the server log, restore the
region data and create a new schedule for the remaining work.

## Scheduled work while a Keeper is busy

A due Keeper wake waits in the queue until the running turn ends; the next
turn's intake admits it.

Ready schedules without result delivery can share a turn with other work
that has no reply route. Schedules with result delivery share only with
schedules for the same exact reply route, including its thread and reply
message. A checkpoint keeps unfinished requests pending; completion
acknowledges the requests admitted to that turn. An arrival preview alone
does not acknowledge a request.

Open **Work → Schedules** in Dashboard. Select a Keeper, then choose
the upcoming list or the retained ledger. The detail shows the saved prompt,
next due time, last observation and most recent retained failure. Creation
and edit times come from the schedule ledger. Older rows can have a recorded
request time without a creation observation. Filter the run ledger to failures
to inspect their reasons and timestamps, including runs linked to earlier
definitions. Dispatch counts cover the
selected schedule instances. The current page also shows how many of its
latest runs have a recorded Keeper turn outcome.

Use **New schedule** from the Dashboard list to choose a Keeper, prompt,
local due time, and recurrence. Open an active schedule and select **Edit**
to change its content or timing. **Cancel schedule** stops future runs and
records why. To remove retained observations for one terminal schedule, open
it in the ledger and choose **Delete run history**. Administrators can clear
terminal schedules for the workspace from the list header.

In TUI, open **Work → Schedules**. Press **w** to scope the list to the
selected row's Keeper or clear that scope. **v** switches between upcoming
schedules and the retained ledger. **PgUp** and **PgDn** move to another
page at the list boundary. **n** creates a schedule. **Enter** opens the
selected schedule's run ledger. Times in both clients include the date and UTC offset.

To investigate a delayed Job, ask GraphQL for the exact schedule,
`scheduledAutomation(scheduleId: "<id>")`:

- `lastWake.dispatchReceipt` names what the dispatch handed over. An enqueued wake
  does not establish current consumption. `masc_schedule_get` returns the whole
  receipt as `last_wake.dispatch_receipt`, whose `awaiting_ack` does not establish
  it either, and, next to it, `last_wake.current_consumption`: the reaction ledger
  reading that `lastWake.keeperReactionEvidence.status` gives in capitals.
- `keeperQueueEvidence` binds the current pending/consumed observation to the
  schedule instance, occurrence due time and payload digest.
- `lastWake.keeperReactionEvidence` separates turn start, turn finish and queue ACK.
- `runnerHold.reason.previousOccurrenceUnconsumed` means the previous wake is
  still unconsumed; later interval firings are held back rather than duplicated.
- `runnerHold.reason` of the type `ScheduleHoldTargetNotStarted` means the Lane
  action of this schedule had not started when the schedule runner last asked,
  which it does on every tick. Its `wait` says what the action waited for:
  `TARGET_UNREAD`, `NO_WORKER` or `IN_QUEUE`
  ([scheduled actions](guides/lane-world-actions.md#scheduled-actions)).

A healthy heartbeat or runner does not prove that a particular input made
progress. Follow that input through admission and its terminal receipt. Do not
clear the queue or fabricate an ACK to make the next due time look current.

## Goal suspension

[Goal lifecycle controls](guides/GOAL-LIFECYCLE.md) explain Pause/Resume and
Block/Unblock. These suspend Goal progression and new verification work; linked
Tasks and other Keeper turns continue independently.

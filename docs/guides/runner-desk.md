# Runner desk: a Keeper that runs an outside runner as its owner

A runner desk is one Keeper in a group of its own. Its sandbox is a remote SSH
box that holds an outside runner: a program that builds something, publishes it
to an outside service under the operator's token, and hands its model sessions
to an agent through question and answer files. The Keeper starts the runner,
answers its sessions, and reports what the service says about the run.

This guide is the operator's checklist for one box and one Keeper. The design
and its reasons are in
[RFC a-desk-runs-an-outside-runner-as-its-owner](../rfc/RFC-a-desk-runs-an-outside-runner-as-its-owner.md).
It names no outside service. The runner, its commands and its token are the
operator's.

## 1. Set up in this order

1. Declare the endpoint
   ([runbook §1](../operations/ssh-endpoints-runbook.md#1-declare-the-endpoint))
   with the two values in [section 2](#2-the-box).
2. Build the static shim
   ([runbook §2](../operations/ssh-endpoints-runbook.md#2-build-the-static-shim)).
3. Bootstrap the endpoint for the Keeper's name with
   `masc-exec-ssh-bootstrap … --keeper <name>`
   ([runbook §3](../operations/ssh-endpoints-runbook.md#3-bootstrap-trust-and-keeper-identity)).
   It makes the Keeper's folder on the box. The box needs what the runbook's
   [prerequisites](../operations/ssh-endpoints-runbook.md#prerequisites) list.
4. Create the Keeper ([section 3](#3-the-keeper)). `keeper-create` checks the
   Keeper's folder on the box first and refuses with `remote_ssh_keeper_root_missing`
   when bootstrap has not made it.
5. Install the tools, the token and the three box commands
   ([section 2](#2-the-box), [section 4](#4-the-three-box-commands)).

## 2. The box

### One account for one Keeper

```toml
[exec.ssh.endpoints.runner-desk]
host = "…"
user = "…"
remote_root = "…"
private_home = true
max_concurrent_sessions = 3
```

- `private_home = true`. The box account belongs to this Keeper only. The
  shim's `env_file` reaches every command of every account on the box, so the
  box holds no other account. Do not name this account in any other endpoint
  or for any other Keeper; masc does not refuse it.
- `max_concurrent_sessions` of 3 or more. The runner and the wait command each
  hold one session for the whole run, and the turn's file reads and writes take
  a third.

masc sets no CPU, memory or process limit for the box. Set them on the box
side.

### Where the runner lives

An Effect command reads the system read roots (`/usr`, `/bin`, `/sbin`, `/lib`,
`/lib64`, `/etc`, `/opt`, `/proc`, `/sys`) and `read_roots`, and writes the
Keeper root, `/tmp` and `write_roots`. `HOME` is the Keeper root.

`Edit` and `Write` change a file in the Keeper root without approval
([runbook: a call that names another endpoint](../operations/ssh-endpoints-runbook.md#a-call-that-names-another-endpoint)).
A runner program, its dependencies or its browser in the Keeper root can
therefore be changed by the Keeper without the judge seeing it, and the next
start runs the changed code with the token. Keep them out of the Keeper root:

- Put runtimes under `/usr/local` or `/opt`, or name their directory in
  `read_roots=`. Declare them with `path=`
  ([runbook: tools and environment](../operations/ssh-endpoints-runbook.md#tools-and-environment-the-host-declares)).
- Put the runner's checkout, its installed dependencies and its browser in a
  `write_roots=` entry outside `remote_root` and outside `/tmp`, and point the project's cache
  variables there in the `env_file`. Only Effect commands, which the Gate
  judges, write there. `Edit` and `Write` cannot, as long as the endpoint's
  `allowed_paths` does not name that entry too.
- Install only the system libraries a browser needs on the box itself. The
  start command installs the browser the project's lock asks for into the
  `write_roots` entry, so a lock change needs no new box.

In the RFC's stage 0 check (2026-12-19), a dependency install and a headless
browser launch both ran inside the Effect box, with and without
`--disable-dev-shm-usage`. The Effect box opens no `/dev/shm`.

### Token and author

- Put the service token in the file `env_file=` names, as a `NAME=VALUE` line.
  Follow the runbook's rules for that file: root-owned, not writable by group or
  others, not under `/tmp` or a `write_roots` entry, replaced with `mv`; GitHub
  token names are refused there
  ([runbook: tools and environment](../operations/ssh-endpoints-runbook.md#tools-and-environment-the-host-declares)).
  A changed value reaches the next command; nothing restarts. Use the narrowest
  scope the service offers.
- masc does not store the token. To have masc mask it in the Keeper's output,
  write the value to `.masc/ssh/redaction/<keeper>.token` (mode `0600`) on the
  masc host as well; masc masks each line of that file as an exact value, not
  its encoded forms. The masc host then holds a second copy of the token.
  Bootstrap owns that file: a later `--github-token-file` run for this Keeper
  replaces it and drops the service token's line.
- Put the author name the runner records in a file the operator owns on the
  box, outside the Keeper root. The start command reads it there, never from
  the request text.

## 3. The Keeper

Create one Keeper for the box and give it no other work:

```sh
masc keeper-create --name=runner-desk \
  --sandbox-profile=remote_ssh --remote-endpoint=runner-desk \
  --network-mode=inherit --activation-mode=on_demand
```

- **Dedicated.** Do not give this Keeper another group's work or personal work.
  Any command it runs carries the token.
- **Gate.** The Gate mode is one setting for the whole workspace, not one per
  Keeper. Under `manual`, every start, wait and status command waits for an
  operator answer. The wait command's approval falls inside the runner's
  session limit, so a late answer there fails the session. Use `auto_judge`. A
  judge that hands a call to a person waits the same way. `always_allow` never
  waits, but it lets every command of every Keeper in the workspace run without
  the judge.
- **No bypass for this Keeper.** Do not set `always_allow` in this Keeper's
  TOML, and do not add exact always-rules for its commands. Either one skips
  the judge, and the start command then publishes under the token unjudged.
  Do not set `observation_run = "guest_local"` either: that box writes
  wherever the account can, `write_roots` included, and its result counts as
  allowed without the judge.
- **Runtime route.** Background commands need a route that can receive
  tool-result receipts. Give the Keeper a runtime assignment in
  `[runtime.assignments]` of `runtime.toml`
  ([Keeper manual](../KEEPER-USER-MANUAL.md)). Every candidate on its route,
  spill candidates included, has to be in the runtime catalog. Otherwise every
  background start is refused with "run_in_background needs a runtime route
  that can receive tool-result receipts", whichever runtime is running at the
  moment (`lib/keeper/keeper_client_tool_outbox_wake.ml`,
  `lib/keeper/keeper_execute_background.ml`).

## 4. The three box commands

The operator puts three commands on the box, on `path=`, under a read root.
The Keeper calls each one with `Execute`, `intent` set to `request_effect` and
`run_in_background` set to true. With `private_home = true` and the default
`observation_run`, a call with `intent` left to `auto` runs in the observation
box first; its writes and sockets are refused there, and that failed result
counts as allowed.

All three take a run id that the Keeper chooses before it calls start. A
background start reports its output only when the runner ends, so the Keeper
cannot learn a folder name from it; the id is how wait and status find the run.

### Start: `<start> <run-id> <page-name> <topic>`

- Refuses a run id that already has a folder.
- Checks that the page name lies inside the operator's space on the service. A
  name outside it is refused with a reason, before the runner starts.
- Makes the run's folder for that id, so a runner that keeps old question and
  answer files never reads an old answer as new.
- Builds the runner's request only from its arguments and passes it to the
  runner as arguments or on standard input. If the runner needs a request
  file, write it outside the Keeper root: under a `write_roots` entry, or under
  `/tmp` with `mktemp`. The Keeper writes inside its root without approval, so
  a file there is not what the judge confirmed.
- Ends with `exec` of the runner. The runner then is the shim's direct child,
  and the shim's parent-death signal ends it if the shim dies. A runner left
  as the child of a wrapper shell outlives the shim.
- Needs a `timeout_sec` longer than the runner's own time limit. The default is
  600 seconds (`lib/keeper/keeper_tool_execute_input.ml`), which cuts a runner
  off after ten minutes.

### Wait: `<wait> <run-id>`

- Ends when the run has a question without an answer file, or when the runner
  has ended. A question that already exists when it starts ends it at once,
  since the next question can appear while the judge reviews the wait call.
- Answers one of two things: "question <name>" or "runner ended".
- Uses the same `timeout_sec` as start. It ends when the runner ends, so it
  needs no limit of its own.

### Status: `<status> <run-id>`

- Asks the service about that run and answers one of: published (with the
  page address), waiting for a decision, or unknown to the service.

## 5. What the Keeper does with them

1. The intake desk settles the page name and topic and confirms them with the
   operator (`masc_ask`). Only a confirmed request reaches the runner desk.
2. The Keeper picks a new run id and calls start, then wait. Its turn does not
   wait for either.
3. A receipt for "question <name>" wakes the Keeper. It reads the question,
   works in the run's folder, writes the answer file, and calls wait again. In
   a session the runner marks read-only, it changes nothing in the folder.
4. A receipt for "runner ended" ends the loop; the Keeper does not call wait
   again. It reads the runner's result from start's receipt and the run's
   folder, then calls status:
   - published: it writes the page address on the request post;
   - waiting for a decision: it writes that and the runner's reason from the
     result;
   - unknown to the service: the run was never registered. Even a passing
     runner result is not a success. It asks the operator;
   - a runner timeout or error: it writes the reason and asks the operator
     whether to run again.

If a background result is missing or `unfinished`, check the same run with
`<status> <run-id>` before starting another one. A page may already be live.
See [missing results and delayed notifications](../KEEPER-USER-MANUAL.md#when-something-is-wrong).

The Keeper reads the runner's output and decides. The engine does not compare
runner output text.

## 6. Risks to accept before setting it up

- **The token is in every command.** Any command the Keeper runs on the box can
  read and print it. Output goes to the ledger, receipts and the model
  provider. masc masks it only if the redaction file holds the value.
- **One account.** Commands run with `no_new_privs`, so sudo or setuid cannot
  give the runner an account of its own on the same box.
- **No check before publishing.** The operator confirms the start, not the
  page. Session questions carry the topic and text read from the web, and that
  text can ask the Keeper to do something else. Writes inside the Keeper root
  need no approval, and the runner publishes what the Keeper wrote under the
  operator's name. If the runner can stop before publishing, turn that on and
  publish from the service.
- **Runner code in reach.** Anything the runner runs that sits in the Keeper
  root can be changed without approval (section 2). Keep the runner, its
  dependencies and its browser under a read root or a `write_roots` entry. The
  run's folder stays in the Keeper root, since the Keeper answers sessions
  there, so whatever the runner runs from that folder, such as a build
  configuration or a script in the page's tree, is Keeper-written without
  approval.
- **The same Keeper reviews.** A review session runs in the Keeper that wrote
  the page, with that memory. It is not an independent check.
- **Leftover processes.** If the shim dies first, the runner's children, such
  as a browser, stay on the box. Reap them on the box side.
- **A server restart ends a running run** (RFC D7). Ask the operator before
  starting it again.

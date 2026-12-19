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

## 1. The box

### One account for one Keeper

Declare the box as an endpoint the way the
[SSH endpoint runbook](../operations/ssh-endpoints-runbook.md#1-declare-the-endpoint)
describes, with two values set:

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
  box holds no other account. masc does not stop another Keeper from naming
  the same account as its own endpoint; the operator does not.
- `max_concurrent_sessions` of 3 or more. The runner and the wait command each
  hold one session for the whole run, and the turn's file reads and writes take
  a third.

masc sets no CPU, memory or process limit for the box. Set them on the box
side.

### Tools

The operator installs the runner's runtime on the box and declares it in
`/etc/masc-exec-shim.conf` with `path=` and, when the tools live outside the
system read roots, `read_roots=`
([runbook: tools and environment](../operations/ssh-endpoints-runbook.md#tools-and-environment-the-host-declares)).

A command in the Effect box reads the system read roots and `read_roots`, and
writes only the Keeper root, the scratch directory and `write_roots`. `HOME` is
the Keeper root. So:

- Put runtimes under `/usr/local` or `/opt`, or name their directory in
  `read_roots=`.
- Install only the system libraries a browser needs on the box. Let the
  project's own tool install the browser into `HOME` at run time. The browser
  then follows the project's lock file, and a lock change needs no new box.
- In the RFC's stage 0 check, a dependency install and a headless browser
  launch both ran inside the Effect box, with and without
  `--disable-dev-shm-usage`.

### Token and author

- Put the service token in the file `env_file=` names, as a `NAME=VALUE` line.
  The runner reads it from its environment. A changed value reaches the next
  command; nothing restarts. Use the narrowest scope the service offers.
- masc never stores the token and does not know its value, so it cannot mask
  it in output (see section 5).
- Put the author name the runner records in a file the operator owns on the
  box. The start command reads it there, never from the request text.

## 2. The Keeper

Create one Keeper for the box and give it no other work:

```sh
masc keeper-create --name=runner-desk \
  --sandbox-profile=remote_ssh --remote-endpoint=runner-desk \
  --activation-mode=on_demand
```

- **Dedicated.** Do not give this Keeper another group's work or personal work.
  Any command it runs carries the token.
- **Gate mode.** The Gate mode is one setting for the whole workspace, not one
  per Keeper. Under `manual`, the start, wait and status commands each wait for
  an operator answer, and that wait runs inside the runner's session limit; a
  late answer fails the session. Use `auto_judge`. A judge that hands a call to
  a person waits the same way. `always_allow` never waits either, but it lets
  every command of every Keeper in the workspace run without the judge.
- **Runtime route.** Background commands need a runtime route that can receive
  tool-result receipts. The Keeper needs a runtime binding, and every candidate
  on its route, spill candidates included, has to be in the runtime catalog.
  Otherwise every background start is refused with "run_in_background needs a
  runtime route that can receive tool-result receipts", whichever runtime is
  running at the moment (`lib/keeper/keeper_client_tool_outbox_wake.ml`,
  `lib/keeper/keeper_execute_background.ml`).

## 3. The three box commands

The operator puts three commands on the box, on `path=`. The Keeper calls each
one with `Execute`, `intent` set to `request_effect` and `run_in_background`
set to true. A call in the observation box would have its writes and sockets
refused, and that failed result would count as allowed.

### Start

- Takes the confirmed page name and topic as arguments, and nothing else from
  the request.
- Checks that the page name lies inside the operator's space on the service. A
  name outside it is refused with a reason, before the runner starts.
- Makes a new work folder under the Keeper root for each run, so a runner that
  keeps old question and answer files never reads an old answer as new.
- Builds the runner's request only from its arguments and passes it to the
  runner as arguments or on standard input. If the runner needs a request file,
  the file goes outside the Keeper root: the Keeper can write inside its root
  without approval, so a file there is not what the judge confirmed.
- Runs the runner as its own process with `exec`. A detached runner outlives
  the shim, and the shim can no longer reap it.
- Needs a `timeout_sec` longer than the runner's own time limit. The default is
  600 seconds (`lib/keeper/keeper_tool_execute_input.ml`), which cuts a runner
  off after ten minutes.

### Wait

- Ends when a question without an answer file exists, or when the runner has
  ended. A question that already exists when it starts ends it at once, since
  the next question can appear while the judge reviews the wait call.
- Answers one of two things: "question <name>" or "runner ended".
- Uses the same `timeout_sec` as start. It ends when the runner ends, so it
  needs no limit of its own.

### Status

- Asks the service about one run and reports one of: published (with the page
  address), waiting for a decision (with the runner's reason), or unknown.

## 4. What the Keeper does with them

1. The intake desk settles the page name and topic and confirms them with the
   operator (`masc_ask`). Only a confirmed request reaches the runner desk.
2. The Keeper calls start, then wait. Its turn does not wait for either.
3. A receipt for "question <name>" wakes the Keeper. It reads the question,
   works in the run's folder, writes the answer file, and calls wait again. In
   a session the runner marks read-only, it changes nothing in the folder.
4. A receipt for "runner ended" ends the loop; the Keeper does not call wait
   again. It reads the runner's result and then calls status:
   - published: it writes the page address on the request post;
   - waiting for a decision: it writes that and the runner's reason;
   - unknown to the service: the run was never registered. Even a passing
     runner result is not a success. It asks the operator;
   - a runner timeout or error: it writes the reason and asks the operator
     whether to run again.

The Keeper reads the runner's output and decides. The engine does not compare
runner output text.

## 5. Risks to accept before setting it up

- **The token is in every command.** Any command the Keeper runs on the box can
  read and print it. Output goes to the ledger, receipts and the model
  provider, and masc cannot mask a value it does not know.
- **One account.** Commands run with `no_new_privs`, so sudo or setuid cannot
  give the runner an account of its own on the same box.
- **No check before publishing.** The operator confirms the start, not the
  page. Session questions carry the topic and text read from the web, and that
  text can ask the Keeper to do something else. Writes inside the Keeper root
  need no approval, and the runner publishes what the Keeper wrote under the
  operator's name. If the runner can stop before publishing, turn that on and
  publish from the service.
- **The same Keeper reviews.** A review session runs in the Keeper that wrote
  the page, with that memory. It is not an independent check.
- **Leftover processes.** If the shim dies first, the runner's children, such
  as a browser, stay on the box. Reap them on the box side.
- **A server restart ends a running run** (RFC D7). Ask the operator before
  starting it again.

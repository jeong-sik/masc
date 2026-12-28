# Server startup ownership

`masc start --base-path <dir>` acquires the workspace's BasePath lease and
attempts to bind an HTTP listening socket. The socket owns the endpoint.
An occupied endpoint causes startup to fail; startup does not terminate its
holder or retry the bind with a delay.

The BasePath lease separately prevents HTTP and stdio processes from owning
the same workspace concurrently. Its recorded PID is observational: inspect
the owning service or container on the correct host before stopping it.
Stop the confirmed owner through its operator controls before starting a
replacement.

## Replacing the running server

`masc restart` replaces this workspace's server on this host, for example
after `scripts/install-local-build.sh`:

1. It asks the kernel which process holds the workspace lease and which
   port that process announces: a server locks the byte of its port on
   `<lease>.account-server` once its listener is bound. Only the lease owner
   that announces the selected port is asked to stop. What answers on the port
   decides nothing: restart reads from it only the version, on the compact
   `/health`, after the kernel named the server. A lease owner that
   announces another port is refused with that port. A lease owner that
   announces nothing is refused with its pid. The kernel does not say why it
   announces nothing, so the refusal lists the five cases: it is starting
   (wait), it is shutting down (it withdraws the announcement when its
   listener closes; run the command again once it has exited), it announces
   another port that the lock of another process hid from the read (run the
   command again with the `--port` it was started with), it listens on
   an address that 127.0.0.1 does not reach (it logs that at startup;
   commands on this host cannot use it), or a MASC that does not announce
   started it (stop it with `kill <pid>` and run `masc start`). A listener
   on the port with no lease owner behind it is refused and left running. A
   `--host` that 127.0.0.1 cannot reach is refused too, because restart
   could not see that replacement answer, and so is one that is not an IP
   address, such as `localhost`, because the replacement could not bind it.
2. It asks the kernel again for the lease owner it identified with
   `F_GETLK`, and sends it one SIGTERM through a handle on that process when
   it is still the process of step 1 and still holds the announcement byte
   of the port (`Server_upgrade_preparation.stop_account_server`). The
   authority is the host user's: no credential is read or sent. Nothing is
   forced down. When the owner changed in between, or no handle on it could
   be taken, nothing is sent and restart says which.
3. It starts `masc start --wait-for-previous-owner` in its own process group
   with its output appended to `<base>/.masc/logs/masc-start-<UTC time>.log`
   (`--log` chooses another file). That process sleeps on the lease until
   the previous owner exits and then boots as usual, so no other process can
   take the workspace in between. Only one process waits for a workspace: a
   second replacement started meanwhile exits at once, naming the first.
   When no server was running, restart starts plain `masc start` instead.
   Either way `masc restart --accept-store-quarantine` hands that flag on to
   the process it starts
   ([stored-state refusals](DURABLE-STORE-HARD-CUT.md)).
4. It waits until `/health/ready` answers 200 and the process it started
   holds the announcement byte of the port, then prints how long it took.
   The account server of a multi-account installation answers 200 only
   once its engine is ready, so that time includes the start of the engine.
   Nothing in the answer is read. Ctrl-C stops the waiting, not the new
   server.

## Stopping the running server

`masc stop` asks this workspace's server to stop and waits until that
process has let go of the workspace, for example before stored state is
deleted by hand ([fresh state](DURABLE-STORE-HARD-CUT.md#fresh-state)):

1. It finds the server as restart does in step 1 and asks it to stop as
   restart does in step 2: one SIGTERM to the lease owner that announces the
   selected port. A lease owner that announces another port, or none, is
   named and left running, and stop returns 1.
2. It keeps asking the kernel until that process no longer holds the lease.
   A server withdraws its announcement when its listener closes and exits
   later; stop says so and keeps waiting, because that process can still
   write the stores. Stop has no deadline. Ctrl-C stops the waiting, not the
   shutdown.
3. It returns 0 when no process holds the lease: the server exited, or none
   was running. It returns 1 when the workspace is still held, and its last
   line names the holder: the owner that was not asked, or a process that
   took the lease as the server left, such as the replacement a `masc
   restart` left waiting. It also returns 1 if it cannot read the lease.
   If the request already went out, the shutdown can still be in progress.

Stop reads no credential and sends nothing to the port. It makes nothing in
a workspace whose lease was never taken. It says who holds the lease when it
last asked the kernel, and does not keep a later `masc start` from taking
the workspace.

## After a server was killed

A server that is killed in the middle of a write leaves the record of its
workspace lock behind. The record names the process that wrote it and the
BasePath lease that process held. The kernel gives that lease to one process
at a time, so the server that holds it now knows that the writer has ended. It
takes the lock at its first attempt and logs which lock it took.

Where nothing says that the writer has ended, the record holds until it
expires, two minutes after the last write under the lock:

- the server ran with another lease root, on another computer that shares the
  folder, or before this computer was started again;
- a command and not a server wrote the record, such as `masc-cost goal`.

A start that meets such a record gives up within half a minute with `Failed to
acquire distributed lock`. Start the server again once the record has expired.

## A server that waits for its settings

The deployment helper accepts the shipped `runtime.toml` before anyone connects a
model. It prints the setup instructions and leaves the file unchanged. The server
can open Settings at this point. Keepers wait for a model. A default that names
an undeclared order, an unusable account that an order calls, and invalid Skill
or Keeper settings still fail `validate-runtime-config`.

A server that refuses the accounts or the orders of `runtime.toml` still takes the
workspace and its port. It comes up without Keepers and logs why, and `/health` says
`setup_required` in `startup.model_runtime` to a signed-in caller. The Keeper list on
the dashboard and in the terminal still shows every Keeper, and says that the server has
no model settings it can use. The owner can sign in and change the settings. The first
save the server accepts starts the Keepers at
once: a change on the Models screen or with `masc models connect`, a connected account,
or the whole file from the dashboard. When the file was corrected in an editor, have the
Models screen read it (`r` in the terminal), run `masc setup` once, or restart the
server. What each table takes is in the
[runtime.toml reference](../RUNTIME-TOML-REFERENCE.md).

A file that cannot be opened, that is no TOML, or that has a wrong value in another
setting ends the server while it starts, and the last lines it prints say why. A server
that finds no file writes the one MASC ships with and starts on that.

## Other commands

`masc setup-server` and `masc setup-stop-previous-owner`, the read and the
stop the setup journey runs, find the server the same way and refuse the
same owners. So do `masc setup` and the commands that
save runtime.toml through the running server (`masc config set`,
`masc models connect`). All of these but `masc setup-server` send the local
operator's credential. It goes only to the process the kernel names as
lease owner and announcer of the port, which these commands take as a
`Server_upgrade_preparation.server_listener` that only
`Server_upgrade_preparation.owner` makes, and the kernel is asked again
before each send. When it no longer names that server at one of these
checks, the command says what it names now: the pid that withdrew its
announcement, as a server does when it shuts down, or the owner that took
its place. The sentence for each owner is
`Server_upgrade_preparation.owner_sentence`, followed by what the command
did not do; restart words the account server itself, because it is the
command that replaces one. These reads compare pids and take no handle on
the lease owner, so a Linux host without `pidfd_open` still runs `masc
setup-server`, `masc setup` and the runtime.toml
commands. Only a stop takes a handle, to send its SIGTERM: `masc restart`,
`masc stop` and `masc setup-stop-previous-owner`.

All of this reads the lease under one lease root: `<base>/.masc-owner`, or
the directory `MASC_BASE_PATH_LEASE_DIR` names. A command sees the server
only when both run with the same lease root. With another one the command
finds no lease and takes the workspace for unheld: restart and setup refuse
a port that is busy and start a second server on a free one, `masc stop`
stops nothing and returns 0, and `masc config set` writes runtime.toml
itself. No command falls back to asking the port. A sentence that says no
process holds the lease names the directory it was read in, so a mismatch
can be seen there.

Plain `masc start` still refuses at once while another process holds the
lease: a running server that was not asked to stop does not exit.

Startup does not read, create, overwrite or remove a port-specific PID file.
A file named `masc-<port>.pid` does not establish listener ownership. Startup
also does not infer who sent a shutdown signal from a breadcrumb file; the
ordinary shutdown path still records the signal it received.

`masc restart` coordinates the stop and replacement handoff under the same workspace lease.

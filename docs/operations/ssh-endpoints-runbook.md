# SSH remote execution endpoints

This is the operator runbook for `sandbox_profile = "remote_ssh"`.
The lane is fail-closed: do not recover an SSH failure by silently switching
`sandbox_profile` to `docker` or `microvm`.

The endpoint can be a Linux machine, a VM, or a container reachable over SSH.
The operator manages its lifecycle and resource limits. For the choice
between existing Linux capacity, managed containers, and managed guests, see
[Choose a Keeper sandbox](../KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox).

## Prerequisites

- A Linux host reachable with OpenSSH and a dedicated remote account.
- Existing operator SSH authentication for the one-time `ssh-copy-id` step.
- Root access for installing the shim/config and creating keeper roots: either
  the remote account is root, or it has non-interactive sudo (`sudo -n`).
  Bootstrap checks which with `id -u` and `sudo -n true` before it uploads
  anything, and fails instead of opening a PTY or waiting for a sudo password.
- `git`, `rg`, `python3`, and enough free disk on the remote host. Install `gh`
  when provisioning a GitHub identity. Bootstrap uses Python's directory file
  descriptors, as root or under `sudo -n`, to prepare workspaces without
  following symbolic links.
- `mv -T`, `readlink -f`, `stat -c` and `sha256sum` (GNU coreutils) and `flock`
  (util-linux) on the remote host. Write and Edit run them there. When one is
  missing they write nothing, and the error names it.
- Docker locally when building the static shim or running the live fixture.

Do not put private keys, token files, or generated `artifacts/` in git.

## 1. Declare the endpoint

Add one table to the effective `<base>/.masc/config/runtime.toml`:

```toml
[exec.ssh.endpoints.builder]
host = "builder.example.net"
user = "masc-exec"
port = 22
remote_root = "/srv/masc/playground"
connect_timeout_sec = 10
max_concurrent_sessions = 8
env_allowlist = ["LANG"]
# 이 계정의 홈이 이 keeper 만의 것일 때만 true. keeper TOML 의
# observation_run = "guest_local" 은 이 선언이 있는 엔드포인트에서만 상자를
# 만들고, 없으면 그 요청은 judge 로 간다.
private_home = false
# Keeper 가 기기를 고를 때 읽는 글. 없어도 된다.
note = "Linux, x86_64. Docker 가 있다"
```

`note` is shown as written to a Keeper whose own sandbox is `remote_ssh`:
`keeper_lane_status` lists the endpoints that Keeper can run on, each with its
note and its `kind`: `ssh_account`, or `firecracker_vm` for one that declares
`workspace_pool = "firecracker"`. An endpoint that opens a VM through a forced
command of its own reads `ssh_account`, so say in its note that it is a VM. A
`firecracker_vm` endpoint also shows `internet`, which the **VM internet** switch
on the Sandboxes page sets for the managed pool. After an edit by hand, press
**실행 점검** there to tell the worker. An
empty note is shown empty. MASC does not interpret it, and
editing it does not reset the endpoint's probe observations, its session limit
or pending approvals.

Omitted path defaults resolve against the MASC base path:

- identity: `.masc/ssh/builder.key`
- pinned host key: `.masc/ssh/known_hosts.d/builder`

Unknown endpoint keys and unknown endpoint names are load errors.
Use absolute paths for `remote_root` and `allowed_paths`. Avoid empty
components, `.` and `..` because the server compares the two paths before
contacting the endpoint. Only `remote_root` can end in slashes.

The server logs in to an endpoint once, and the requests of every Keeper on it
use that connection
(`docs/rfc/RFC-an-ssh-connection-is-opened-once-and-used-again.md`). The first
request opens it with the dedicated identity and pinned hosts file. MASC
disables ambient agent authentication, default identity selection and system
known-hosts fallback. The connection takes new requests for 30 minutes. The
request after that logs in again, and those still running finish on the old
connection. When a connection breaks, the requests running on it fail together,
and the next request logs in again. A language server and the reading of a media
file have a connection of their own.

Before each request the server reads the identity and the pinned hosts file.
If either has changed, the request logs in again, so replacing a key or pin is
enforced on the next request, even while readiness observations are cached. If
either cannot be read, nothing is sent. What changes on the endpoint applies at
the next login, up to 30 minutes later: a key removed from `authorized_keys`, a
group added to the account, a new `sshd_config`.
[Stop an endpoint at once](#stop-an-endpoint-at-once) says how not to wait.
Observation timestamps describe prior probes and dispatches; they are not a new
authentication check.

`max_concurrent_sessions` bounds active requests for the endpoint across
Keepers. sshd has to take two SSH sessions more than that at once on one
connection: one for the readiness probe and the connection's own. `MaxSessions`
in its `sshd_config` sets the limit, and sshd's default of 10 fits the default
of 8. With a lower limit, requests fail with `the request was not sent` while
the endpoint is busy. Bootstrap opens that many, and stops when the endpoint
refuses one or when it cannot tell. On an endpoint that is already registered,
look yourself:

```sh
sudo sshd -T | grep -i maxsessions
```

## 2. Build the static shim

Release installations include `masc-exec-ssh-bootstrap` beside `masc`.
Use the installer and assets from the same release. The release also publishes
`masc-exec-shim-linux-amd64` and `masc-exec-shim-linux-arm64`; download and verify
the one matching the SSH endpoint's CPU against that release's `SHA256SUMS`,
then pass its path explicitly with `--shim`. The license notices of the OCaml
packages and the musl each shim links statically are in
`masc-exec-shim-licenses-linux-<arch>.tar.gz` of the same release. The endpoint's architecture can
differ from the operator machine's. The guest shim installed under
`<base>/.masc/microvm/shim/` follows the operator's guest architecture, so do not
assume it matches a different SSH host. A machine that has a folder under
`<base>/.masc/ssh/` on the MASC host gets that shim from the server
([section 5](#a-machine-with-a-folder-on-the-masc-host)).

From the MASC repository:

```sh
scripts/build-shim-static.sh artifacts/masc-exec-shim
file artifacts/masc-exec-shim
```

That builds one artifact for the host you are on, which is what
`scripts/test-ssh-fixture.sh` consumes.

musl static linking makes the shim indifferent to the remote distribution but
not to its CPU: x86_64 instances need `amd64`, Graviton and Ampere need
`arm64`, and an artifact built for the wrong one fails the remote probe rather
than running. To produce both and keep them side by side, use the
architecture-aware builder instead:

```sh
scripts/remote-ssh/build-shim.sh                 # amd64 + arm64
scripts/remote-ssh/build-shim.sh --arch arm64    # one of them
```

It builds in Apple Container on a Mac and in Docker on Linux, and writes
`dist/remote-ssh/masc-exec-shim-linux-<arch>`; pass the matching file to the
bootstrap's `--shim`. On a Mac, `--dns <IP>` names the nameserver of the VM that
prepares the builder image, for a network whose resolver a VM cannot reach.

Continue only when `file` reports `statically linked` or `static-pie linked`
and no dynamic interpreter. The build script enforces this check.

## 3. Bootstrap trust and keeper identity

Prepare a workspace without a GitHub login:

```sh
masc-exec-ssh-bootstrap \
  --base-path /path/to/base \
  --endpoint builder \
  --shim /path/to/masc/artifacts/masc-exec-shim \
  --keeper keeper-a
```

Repeat `--keeper` for each Keeper. This creates its private directory without
removing existing work. The endpoint root, workspace, and their directory
ancestors must be actual directories: bootstrap refuses symbolic links before
changing their permissions or owner. A Keeper that only works locally can
use this setup without a GitHub login.

For a Keeper that needs GitHub, store its token in a temporary local 0600
file and use the same command with `--github-token-file` instead:

```sh
masc-exec-ssh-bootstrap \
  --base-path /path/to/base \
  --endpoint builder \
  --shim /path/to/masc/artifacts/masc-exec-shim \
  --github-token-file keeper-a=/secure/tmp/keeper-a.token
```

On first enrollment or explicit key rotation, the tool prints the scanned
ED25519 fingerprint. Verify it through a separate channel (provider console,
host administrator, or direct console), then retype the exact `SHA256:...`
value. Use the fingerprint from that separate channel.

The bootstrap then:

1. creates or reuses the dedicated keypair and authorizes its public key using
   the operator's existing SSH authentication;
2. proves the pinned key works in batch mode;
3. checks that the account is root or can run `sudo -n`, and stops there if
   neither. The public key from step 1 stays in that account's
   `authorized_keys`: a rerun after the account gets sudo reuses it, and a
   host that will not be provisioned needs it removed there;
4. uploads and installs the shim and `/etc/masc-exec-shim.conf`;
5. runs the installed shim's `--probe`, and stops there when it fails;
6. checks that one connection takes `max_concurrent_sessions` + 2 SSH sessions
   at once, and stops there when it takes fewer or when the check itself fails;
7. prepares `remote_root/<keeper>` for every `--keeper` and
   `--github-token-file` name; when a token is supplied, creates `.config/gh`
   there and sends the token only on SSH stdin;
8. for each supplied token, writes its value to
   `.masc/ssh/redaction/<keeper>.token` at 0600 so
   output redaction knows it, without adding it to any execution environment.

Delete the input token file after successful provisioning using the
organization's approved secret-file procedure.

When an existing known_hosts file already pins the presented ED25519 key for
that host, bootstrap reuses the file without prompting. The file may also pin
other key types. A mismatch stops bootstrap before it authorizes its key. For a
planned host-key rotation, verify the new fingerprint out of band and rerun
with `--replace-host-key`. Never use that flag merely to clear a mismatch.

### Keeper directory mode

Step 7 makes `remote_root/<keeper>` mode `0700`, owned by the endpoint user.
The server's hourly workspace cleanup
(`workspace_cleanup.remote`) depends on that mode. The shim runs as
the endpoint user and reads `/proc` to find processes inside an entry. In a
directory only that user can enter, it passes over the processes of other
users, such as root's. When group or others can enter the directory, such a
process could be inside, so the cleanup removes nothing for that Keeper and
logs the reason:

```text
Keeper workspace cleanup keeper=<name>: Keeper workspace cleanup skipped: process 1: Permission denied; <root> has mode 0755, so another user's process can be inside it; rerun masc-exec-ssh-bootstrap for this Keeper or chmod go-rwx it
```

Rerun bootstrap with that `--keeper`; it resets the mode of an existing
directory. Or run `chmod go-rwx <root>` as the endpoint user. A container
entrypoint or bind mount that creates the Keeper directory itself must leave
it at the same mode.

### Tools and environment the host declares

A keeper's command does not run in a login shell. The shim builds its
environment: `PATH=/usr/local/bin:/usr/bin:/bin`, `HOME`, `USER`, `TMPDIR`, and
the request values the endpoint's `env_allowlist` admits. A host whose tools
live in a venv, conda or a CUDA install declares that in
`/etc/masc-exec-shim.conf`:

```text
path=/opt/venv/bin:/usr/local/bin:/usr/bin:/bin
env_file=/etc/masc-exec-shim.env
```

- `path=` is the payload `PATH` and the directories the shim looks programs up
  in.
- `env_file=` names a file of `NAME=VALUE` lines (docker `--env-file` grammar,
  values taken byte for byte) that every payload runs with, for example
  `VIRTUAL_ENV=/opt/venv` or `LD_LIBRARY_PATH=/usr/local/cuda/lib64`. The
  request denylist does not apply to it; `PATH` is refused there because
  `path=` declares it. GitHub token names (`GH_TOKEN`, `GITHUB_TOKEN`,
  `GH_ENTERPRISE_TOKEN`, `GITHUB_ENTERPRISE_TOKEN`) and the names the runner
  sets for each request (`GH_CONFIG_DIR`, `GIT_TERMINAL_PROMPT`,
  `GIT_AUTHOR_NAME`, `GIT_COMMITTER_NAME`) are refused too: each keeper acts
  as its own GitHub login and commits under its own name. Request values admitted by
  `env_allowlist` replace the file's values.

A Keeper's own secrets reach its Execute commands as request values. The
server reads the Keeper's secret env (`<base>/.masc/secrets/base/env/<NAME>`,
overlaid by `<base>/.masc/secrets/<keeper>/env/<NAME>`, the same store a
Docker Keeper's container gets) and sends only the names the endpoint lists in
`env_allowlist`, never a GitHub token name. A name that is not listed stays on
the server, so an endpoint shared by several Keepers carries no secret it did
not ask for. A secret is the command's default: `NAME=value cmd` keeps its own
value. To give a Keeper a secret on an endpoint:

- store it for that Keeper;
- add its name to the endpoint's `env_allowlist` in `runtime.toml`;
- add the same name to the shim's `/etc/masc-exec-shim.conf` (rerunning
  bootstrap copies the list there). A name missing from the shim's list is
  dropped there without a message.

Instead of a file in `env/`, a scope may name the value by its 1Password
reference in `<base>/.masc/secrets/<scope>/refs.toml`:

```toml
[env]
TEST_ACCOUNT_PASSWORD = "op://masc/test-account/password"
```

The server reads each reference once with `op read` when it starts and keeps
the value in memory; a command does not read it again. Turn it on in
`runtime.toml`:

```toml
[one_password]
op = "/opt/homebrew/bin/op"
service_account_token_file = "/absolute/path/op-token"
```

The token file holds a 1Password service account token that opens one vault
for masc. It must not sit under the config root or `.masc/secrets`, whose files
go into Docker Keepers. A name in both `env/` and `refs.toml` of one scope, or a
reference the server could not read, refuses that Keeper's commands with the
name and the reason. To read a reference again, restart the server.

Unlike `env_file=`, the value is per Keeper. Execute output masks it when the
value is at least 8 bytes long. Tool backends that run on the endpoint without
an Execute command (file reads, media reading, code queries) do not carry it.

A host whose tools live outside the system read roots (`/usr`, `/bin`, `/sbin`,
`/lib`, `/lib64`, `/etc`, `/opt`, `/proc` and `/sys`) also declares
`read_roots=`:

```text
path=/home/opam/.opam/5.5/bin:/usr/local/bin:/usr/bin:/bin
env_file=/etc/masc-exec-shim.env
read_roots=/home/opam/.opam
write_roots=/srv/masc/team
```

- `read_roots=`: directories the Effect box reads and runs besides the
  system read roots, `:`-separated. Every `path=` entry has to lie under a
  system read root or a `read_roots` entry, so a host whose tools live under
  an account's home, such as an opam switch, names that directory here. An
  entry that is not on the host refuses every Effect request, since `path=`
  may name the toolchain under it.
- `write_roots=`: directories every Effect command of the endpoint may
  write, besides its own root and `/tmp`, such as a team share. An entry that
  is not on the host grants nothing and the request runs. The request trace
  (`requests.log` under `/tmp/masc-shim-<uid>`) then has a second line,
  `plan=effect_boxed_without_write_roots=<entry numbers>`.

Every Effect command runs in the Effect box. The box opens the Keeper's own
root and `/tmp` read-write; `/usr`, `/bin`, `/sbin`, `/lib`, `/lib64`, `/etc`,
`/opt`, `/proc` and `/sys` read-only; `/dev/null` read-write and `/dev/zero`,
`/dev/urandom`, `/dev/random` read-only; then `read_roots` read-only and
`write_roots` read-write. Network is not restricted. Another Keeper's root on the same endpoint is refused by the kernel, however the path to it is spelled, provided remote_root is outside /tmp: the box opens /tmp read-write to every payload, and the config check does not refuse a remote_root under /tmp. Keep remote_root outside /tmp, also after its links are followed. File tools do not open `/tmp` by default; `runtime.toml` refuses an `allowed_paths` entry that covers `remote_root` by its spelling, but does not notice a link that leads `remote_root` into `/tmp`, so adding `/tmp` to `allowed_paths` on such an endpoint would expose every Keeper's root. Where `/tmp` is opened through `allowed_paths` and `/tmp` is itself a link, `Read` and `Edit` end in `sandbox_root_moved`; `Write` follows it, as commands do.
`HOME` is the Keeper's root whatever the env file declares, so a Keeper no
longer reads the account's `~/.gitconfig`, `~/.npmrc`, `~/.netrc` or
`~/.ssh` as its own. `TMPDIR` is a `.tmp` directory under the root; when the
shim cannot make it, the request keeps the `TMPDIR` it brought. A directory
of the account's home that `read_roots` names is open by path as any other
`read_roots` entry. The bootstrap writes each Keeper's git config (the `gh`
credential helper, `user.email`) under its own root.

The config is refused, with `remote_ssh_shim_config_error`, when:

- a `read_roots` or `write_roots` entry (a granted root) is `remote_root`,
  lies inside it or covers it. The box would open every Keeper's root;
- a `read_roots` or `write_roots` entry is `/tmp` or lies under it, a
  `read_roots` entry lies under a `write_roots` entry, or a `path` entry lies
  under a `write_roots` entry. Every Keeper on the account can write there,
  so one could replace what the next payload runs or reads;
- a `path` entry lies outside the system read roots and `read_roots`;
- the `env_file` lies under `/tmp` or a `write_roots` entry;
- `remote_root` is a system read root, covers one or lies under it;
- a `read_roots` or `write_roots` value is empty, has an empty entry or has a
  relative one;
- a path value holds a NUL byte.

These rules compare the paths as written, and a link in a parent directory is
not seen. So the shim reads them again on the resolved paths when a request
runs, and refuses the request with `effect_box_error` when a granted root or
a `path` entry resolves inside `remote_root` or to a directory above it, or
when a `read_roots` entry, a `path` entry or the `env_file` resolves under
`/tmp` or a `write_roots` entry. A `read_roots` or `write_roots` entry that
is itself a link is refused when the box is built. Check where the links in
the paths the config names lead.

The program a lookup in `path=` finds for the name the request gives without
a slash is read the same way, so for that name a link standing in a clean
directory cannot lead to a program in a place every Keeper can write or in
another Keeper's root. A program the request names with a slash is the
Keeper's own choice and is not read. Neither is a program that a shell or an
interpreter the request runs looks up later: `sh -c 'node build.js'` goes
through the `path=` directories again, inside the payload. So keep no link in
a `path=` directory that leads into a place a Keeper can write. Only an
operator can put one there, since the box opens those directories read-only.

The check and the command's `exec` are a moment apart, and the shim does not
check who owns a directory. So no directory along a path the config names, the
`read_roots` and `write_roots` entries included, may be writable by the
endpoint account: that is where a link could be swapped in between. Keep
those directories, like the config and the env file, owned by root. A hard
link is not seen either: a file in a `path=` directory that is also named in
a place a Keeper can write can be changed through that name. Only an operator
can make one.

In a boxed run `HOME` and `TMPDIR` are the box's own whatever the env file
declares: the run's scratch directory under `observe` and `guest_local`, the
Keeper's root and its `.tmp` under Effect. Other directories the file names
are outside the `observe` box, so under `observe` a payload's writes there are
refused.

Keep the config and the env file regular files, root-owned and `0644`; the
bootstrap installs the config that way. Whoever can write the config names the
payload `PATH` and the env file, and whoever can write the env file sets every
payload's environment, the loader path included. So the shim refuses the
request, before it reads either file, when:

- the path is not a regular file (a FIFO, a device, a directory);
- the file's owner is neither root nor the account the shim runs as. A file
  owned by the shim's own account passes, but payloads run as that account
  and can rewrite it, so keep it root-owned;
- its group or every user may write it.

Keep the file on a filesystem that keeps Unix owners and modes, such as `/etc`.
A file on a mount that reports a fixed mode for every file (WSL drvfs, CIFS
mounted with `file_mode=0777`) is refused, and `chmod` will not help.

The shim reads the file for every request, so replace it in one step: write a
temporary file in the same directory, then `mv` it over the old one.

```sh
printf '%s\n' 'VIRTUAL_ENV=/opt/venv' | sudo tee /etc/masc-exec-shim.env.tmp >/dev/null
sudo chmod 0644 /etc/masc-exec-shim.env.tmp
sudo mv /etc/masc-exec-shim.env.tmp /etc/masc-exec-shim.env
```

When a line is malformed the shim reports the file and the line number, not
the line itself, since a line in the wrong place may be a secret.

Bootstrap updates `remote_root` and `env_allowlist` from the endpoint
declaration and preserves the existing `path`, `env_file`, `scratch_root`,
`read_roots` and `write_roots`.
It parses the existing config before installing anything; an invalid config
is reported rather than silently replaced. The replacement config is installed
atomically at `0644`, owned by the non-interactive sudo account (root).
The referenced environment file stays on the endpoint and is not copied.

## 4. Create or migrate a keeper

Set the profile, endpoint, and network mode together:

```json
{
  "name": "keeper-a",
  "sandbox_profile": "remote_ssh",
  "remote_endpoint": "builder",
  "network_mode": "inherit"
}
```

With preflight enabled, `masc_keeper_up` and dashboard profile changes check
the SSH workspace and any provisioned GitHub login before saving. Admission
can skip GitHub validation when the endpoint confirms the Keeper has no
`hosts.yml` login. When moving from a microVM with a declared backend, include
`"microvm_backend": null` in the same call. To move away from the SSH lane,
select the new profile and pass `"remote_endpoint": null` in the same call.
Each profile uses its own work root. Copy any files you need into the new root
before resuming work there.

Tool dispatch checks SSH workspace readiness. During a GitHub outage, local
commands and file operations still work if the workspace checks pass.
Commands that use GitHub depend on the endpoint's network and the Keeper's
own login.

The result of a workspace preflight is reused between calls. Both times are
under `[sandbox]` in runtime.toml.

- **It passed.** Read, Grep, a read authority and Execute with `intent=auto`
  reuse it for `ssh_preflight_read_ttl_sec` seconds, default 300. A call that
  may write reuses it for `ssh_preflight_ttl_sec` seconds, default 60.
- **The endpoint refused.** The refusal is reused for `ssh_preflight_ttl_sec`
  seconds, so a freed disk or a repaired workspace is noticed within that time.
- **The endpoint did not answer.** Nothing is reused. The next call asks again,
  so an endpoint that is back is used at once. While it is down, each call
  waits for the connection again: for the connect timeout when nothing
  answers, and longer when the endpoint takes the connection and then stalls.
  When the endpoint falls silent while its connection is open, the calls made
  then wait until the server gives that connection up, up to 45 seconds.

A failed `Execute` says which of the last two it was in `preflight`: `refused`
or `unanswered`. `unanswered` is also what a refused login and a host key
mismatch give, because `ssh` ends with exit 255 for them as for a connection
that does not open. Each call then tries to log in again, and so does a
completion review that waits for this endpoint, once a minute, even while no
Keeper works. Repair the key soon.
From OpenSSH 9.8 on, an `sshd` keeps a penalty per client address
(`PerSourcePenalties`, on by default): five seconds for each failed login, and
once 15 seconds have built up, which about four failures in quick succession
do, it refuses every connection from that address, for up to ten minutes.
This server's other accounts on that host are then refused too.
`PerSourcePenaltyExemptList` in that host's `sshd_config` can exempt this
server's address.

A cold workspace check runs up to six commands on the endpoint's connection.
Admission checks the login live after workspace readiness passes.

The Dashboard's Keeper sandbox settings select from the current runtime
endpoint registry and display the server's last shim/dispatch observations.
An empty registry and an unreadable registry are different states. Reading
settings does not connect to the endpoint or establish current readiness.

Repo checkout materialization is not inferred from the host filesystem, and
masc does not provision repository checkouts on an endpoint. A Keeper creates
the source copies it works in on the endpoint itself.

### What one endpoint separates, and what it does not

Every Keeper on an endpoint logs in as the same Unix account. The Effect
box grants direct filesystem access to the Keeper's root and the configured
shared paths. Keepers on one endpoint share the following resources:

- `/tmp` and the endpoint's `write_roots`. Every keeper can write there, so a
  keeper that runs a file another one put there runs it with its own token.
  The shim config therefore refuses a `read_roots` entry, a `path` entry and
  an `env_file` under either. File tools (`Read`, `Grep`, `Write` and `Edit`)
  do not open `/tmp` by default; an endpoint opts in by listing `/tmp` (or a
  subfolder under it) in `allowed_paths`. Where `/tmp` is opened through
  `allowed_paths`, `Read` and `Grep` read it without approval, where a command
  goes to the Gate first, so what one keeper leaves there another can read.
  They show a file as it is: a token that a command's output would mask is not
  masked in theirs. The session record takes a file read in `/tmp` as text of
  an `unknown` writer, as it takes a command's output. An approval rule asks
  after such text only when it lists `unknown`, and the shipped templates do
  not. `Read` refuses a file that a link leads to outside the declared root.
  `Grep` follows the links in the path it is given, to whatever the box opens
  to commands, and the record goes by the name in the call: through a link in
  the Keeper's own folder, a file in `/tmp` counts as the Keeper's. `Write` and
  `Edit` ask the Gate, refuse a file that is itself a link, a named pipe or a
  device, and confine a write approved for a declared root in `/tmp` to that
  root alone. They write in an `allowed_paths` folder below `/tmp` only while
  it is a folder and not a link.
- signals and metadata. A keeper can still signal its neighbours' processes
  and change the mode of their files. Landlock does not restrict those calls.
  Direct access to file contents is subject to the box's filesystem rules.
- local IPC. The Effect ruleset leaves Unix socket connections available.
  Use a dedicated endpoint account without access to host services that
  accept privileged requests or execute commands on the account's behalf.
- `/proc`. Every Effect command reads it, so a keeper sees its neighbours'
  process ids and command lines. Their `environ` and `maps` are refused
  between two boxes; a keeper running as root on the endpoint reads those
  too.
- an observation command (`cat`, `ls`). The Observe box reads the whole
  account, so it is used only on an endpoint that declares
  `private_home = true`, and only by a Keeper whose `observation_run` asks
  for it. Elsewhere the request is judged and then runs in the Effect box.
  The Observe box needs Landlock ABI 3 (Linux 6.2) as the Effect box does,
  because an older kernel lets `truncate` empty a file; there the shim does
  not offer `observe`. The box keeps what files hold as it is. It does not
  stop `chmod`, `chown`, a change of times or an extended attribute on a file
  the account owns, and those changes stay after the run.

Use one endpoint per trust domain, and when keepers must not reach each other
at all, give each its own unix account and declare a separate endpoint per
account. Accounts of one machine still share its `/tmp`. A file there is
readable to the others unless its mode says otherwise, and when an endpoint
opens `/tmp` through `allowed_paths`, `Write` gives a new file mode 0644.

The endpoint's `max_concurrent_sessions` semaphore is also shared by every
keeper pointed at it. Raising a keeper's throughput lowers its neighbours'.

For example, `research-a`, `research-b`, and `research-c` may all select the
same endpoint with `sandbox_profile = "remote_ssh"` and
`remote_endpoint = "team"`. The default 8 sessions are shared across all
three, not granted separately to each. Their work roots are
`remote_root/research-a`, `remote_root/research-b`, and
`remote_root/research-c`, with separate `.config/gh` directories, but the
same Unix account and kernel. Keep `private_home = false` for this shared
account and bootstrap each Keeper's root and token explicitly.

That endpoint may be one operator-provisioned Linux container. MASC connects
to its SSH listener but does not create, restart, or limit the container;
enforce its CPU, memory, swap, and pids limits in the container runtime. The
[Keeper manual's capacity and topology examples](../KEEPER-USER-MANUAL.md#sandbox-capacity-and-topologies)
show the complete endpoint, three-Keeper TOML, and bootstrap sequence.

Recreating the remote instance changes its host key. `StrictHostKeyChecking=yes`
is enforced, so the pin at `.masc/ssh/known_hosts.d/<name>` must be verified out
of band and rewritten before the endpoint answers again.

### A call that names another endpoint

A Keeper whose own sandbox is `remote_ssh` can pass `endpoint` to `Execute`,
`Read`, `Grep`, `Edit` and `Write`. That one call goes to the named endpoint
and works in the Keeper's folder there, `remote_root/<keeper>`. A call without
`endpoint` goes to the Keeper's own endpoint.

- Any registered endpoint can be named, with one exception: an account that
  some entry declares `private_home = true` is named only by a Keeper whose
  own endpoint is that account. `keeper_lane_status` lists the names a Keeper
  can give.
- Each endpoint holds its own copy of the Keeper's folder, and files do not
  follow between them. Bootstrap the endpoint for that Keeper (section 3)
  before its first call there; without the folder the call ends in
  `remote_ssh_keeper_root_missing`.
- `Read` and `Grep` ask for no approval on a named endpoint, as on the
  Keeper's own. They read what that endpoint's declaration opens to a Keeper:
  the Keeper's folder there and the endpoint's `allowed_paths`.
- The result of a `Read`, `Grep`, `Edit` or `Write` that named another
  endpoint carries `remote_endpoint` with that name, as an `Execute` result
  does. A remote write is logged as `WRITE_AUDIT … via=remote endpoint=<name>`.
- `Edit` and `Write` follow the same rule as on the Keeper's own endpoint: a
  file in the Keeper's folder there is written without approval, and a path
  under that endpoint's `allowed_paths` asks the Gate. The approval names the
  endpoint, and the approved write runs on that endpoint. A name whose folder
  leads out of the Keeper's folder through a symbolic link is refused; in the
  modes `overwrite` and `append` the refusal names the folder the link leads
  to. When the name itself is such a link, `overwrite` puts a new file in its
  place, and `append` and `patch` are refused. A name where a folder, a named
  pipe or a device stands is refused too.

### Stop an endpoint at once

Removing the public key from the endpoint's `authorized_keys` refuses every new
login, and an open connection takes requests for up to 30 minutes more. To stop
them now:

1. Move the endpoint's `identity_file` away on the server's machine. The next
   request reads it, finds nothing and is not sent. A request already running
   goes on.
2. To end those too, end the `sshd` process of that login on the endpoint. From
   OpenSSH 9.8 on it is named `sshd-session`.

   ```sh
   ps -eo pid,user,args | grep '[s]shd'
   sudo kill <pid of the line that ends in user@notty>
   ```

Deleting a Keeper ends the connections of the endpoint that goes with it, once
the endpoint's key file is gone. When the server log says that the key was
kept, the connection stays, with no requests on it, for up to 30 minutes.

### When a keeper is deleted

Deleting a Keeper removes its runtime assignment and egress override from
`runtime.toml`. The same save removes `[exec.ssh.endpoints.<name>]` for the
endpoint the Keeper's `remote_endpoint` names when all of these hold:

- the Keeper's own declaration and every other Keeper's declaration load,
  and no other declaration names that endpoint;
- the entry declares `private_home = true`;
- no other entry reaches the same account (host, port and Unix user).

Otherwise the entry stays and the deletion still completes. A Keeper whose
declaration names an endpoint leaves server log lines that start
`Keeper runtime configuration cleanup: keeper=<name>`. One line says what
happened to the entry and ends in one of:

- `removed endpoint <name>`;
- `kept endpoint <name>: ...` with the reason: another Keeper names it, a
  declaration that does not load may name it, the entry is not
  `private_home = true`, another entry names the same account, the entry
  is an inline table and only a table with its own header is removed, or
  one of its files could not be removed;
- `no endpoint removed: the Keeper's declaration does not read (...)`;
- `endpoint <name> is not declared in [exec.ssh.endpoints]`, when the
  registry had no such entry.

A shared entry stays because any Keeper's call can name it.

What goes is the entry as written, with its `allowed_paths`, `env_allowlist`
and `note`. A later Keeper on the same account needs the entry declared
again. Comment lines above the removed header stay in the file. So do
comment lines at the end of the removed entry, such as commented-out keys:
they then sit above the next header.

The files bootstrap wrote for the entry go with it: the private key, its
`.pub` and the pinned `known_hosts` file. Each file is removed only when
both of these hold:

- it is in `.masc/ssh/` of the workspace. A key the entry reads from
  another place is the operator's and stays. A file is judged where it
  is, with the links and `..` in its folder's path resolved. A link that
  is the file's own name is removed as the link, and what it points to
  stays;
- no entry that stays reads the same file. One key can serve two entries.

Each file that is removed or kept leaves its own log line, with
`endpoint=<name>` and `removed <path>` or `kept <path>: ...`. A file that
was already gone leaves none. Once the private key is gone, the server ends the
connections it opened, with any command still running on them.

The files are removed before the entry. If one cannot be removed, the entry
stays declared and the Keeper's deletion still completes. The entry's line
is then a warning, `kept endpoint <name>: what only it used was not
released: ...`, and it names the file that failed. Files removed before
that one stay removed and files after it are not tried, so the entry may be
left with half a key pair. Remove the entry and what is left of its files
by hand.

If the save of `runtime.toml` itself fails after the files are gone, the
deletion ends in an error with the entry still declared. Repeating the
deletion removes the entry.

After this, creating a Keeper on the same account means declaring the entry
and running bootstrap again, host-key confirmation included: the pin went
with the key.

The remote account and the Keeper's folder under `remote_root` are left as
they are, and the key MASC used to reach that folder is gone. Clean the
remote side with the account's own access.

Two cases the deletion does not see:

- Only declarations under the same base path are read. A Keeper declared
  under another base path that falls back to this `runtime.toml` is not
  seen, so do not point such a Keeper at another Keeper's private entry.
- A Keeper saved onto the entry while its last Keeper is being deleted can
  be written after the entry is gone. Its calls then end in
  `remote_ssh_endpoint_unknown` until the entry is declared and
  bootstrapped again.

## 5. Verify and upgrade

Run the live transport proof from the exact source head:

```sh
scripts/test-ssh-fixture.sh
```

It builds a stale static shim, creates an ephemeral key and pinned sshd, runs
seven integration cases, and cleans up its container, image, and key directory.

The server gives its own shim to a machine that has a folder on the MASC host
([below](#a-machine-with-a-folder-on-the-masc-host)). To upgrade any other
endpoint, take the shim built from this server's source and rerun the bootstrap
with the same endpoint and keeper token inputs. For a release that shim is the
release's asset. For a server built from a checkout, build it from the same
checkout ([section 2](#2-build-the-static-shim)). The dedicated key is reused,
the unchanged host key is re-confirmed, and the shim is replaced through the
pinned channel. A major-version mismatch blocks preflight.

### Whether an endpoint runs this server's shim

The shim names the source it was built from in its `--probe` answer: the commit,
and whether the checkout was clean. The server compares that with its own
source. The release number does not answer this, because every build between two
releases has the number of the last one. An endpoint whose shim names another
source, or none, keeps running commands while the server speaks its protocol
major and the shim offers `effect_box`. The difference shows in three places:

- the log, as `remote_shim_outdated`: once per endpoint in a server process
  while the endpoint answers with the same shim, and again after a confirmed
  reboot;
- the dashboard's Sandboxes screen, in the `Shim` column of the SSH servers;
- the `keeper_lane_status` tool, for the Keeper's own lane: `shim_source` beside
  `server_source`.

### A machine with a folder on the MASC host

An SSH machine can be a container on the MASC host that mounts a folder
`<base>/.masc/ssh/<machine>/` read-only, with `masc-exec-shim` and
`masc-exec-shim.conf` in it. When the server starts, it puts its own shim into
every such folder, so upgrading the server upgrades these machines.

- Have the machine run the file in the folder. In the container's start script:
  `ln -sfn /opt/<machine>/masc-exec-shim /usr/local/bin/masc-exec-shim`. A
  machine that copies the shim when it starts runs the old one until it starts
  again. Rerunning the bootstrap puts a copy in place of the link and writes
  `/etc/masc-exec-shim.conf` again: make the link again after it, and give the
  folder the same config, because the folder's is the one the server checks.
- Mount the folder, not the file. The server renames a new file into place, and
  a mount of the single file keeps showing the old one. A command that is
  running at that moment ends with the shim it started with.
- Replace the file by hand only while no Keeper works on the machine. For a
  moment after the rename the container finds no file under that name, and a
  command that starts then fails: 0.4 to 0.5 s on Apple's virtiofs and under
  0.1 s on Docker Desktop (measured 2026-12-28). A readiness check that falls
  into that moment refuses the machine for `ssh_preflight_ttl_sec`, 60 s by
  default. The server replaces the file before it sends its first command.
- The shim the server gives is `<base>/.masc/microvm/shim/masc-exec-shim`. The
  installer replaces it together with the server. `install-local-build.sh` does
  so only where a shim already exists: on a host that has SSH machines and no
  microVM Keeper, put one there once.
- A folder counts when its `masc-exec-shim` is a regular file. Where it is a
  link, the operator has chosen the shim and the server leaves it alone.

The server checks before it writes. It leaves the folder's shim as it is, and
says why in the log (`ssh machine shim not placed`) and on the Sandboxes screen,
when:

- its own shim is missing, was built from another source, or does not match the
  checksum beside it;
- `masc-exec-shim.conf` in the folder cannot be read, or the new shim would
  refuse it. The keys of that file can change with the shim, and a shim that
  refuses its config fails every command with `remote_ssh_shim_config_error`;
- the folder's shim is built for another CPU;
- the server cannot read that shim, or cannot write into the folder.

It says nothing where it has no shim for that machine and the folder's was
built from this server's source: there is nothing to replace.

Repair the cause and restart the server. The server reads the config in the
folder: a machine that copied it to `/etc` when it started needs another start
after an edit. The file that `env_file=` names is inside the machine, and the
server does not check it.

### Upgrading from a shim without the Effect box

The shim that has the Effect box reads two config keys, `read_roots=` and
`write_roots=`, that the shim before it refuses as unknown, and it refuses a
config without `read_roots=` whose `path=` names a directory outside the system
read roots. Upgrade such a `remote_ssh` endpoint in one window:

1. Stop the server. A running microVM guest reads the host's shim binary and
   its config file on every request. That config is the server's: it writes
   the guest's file itself, with both keys, so there is nothing to edit.
2. Replace the server and the shim together, and put `read_roots=` into each
   endpoint's `/etc/masc-exec-shim.conf` where `path=` leaves the system read
   roots. Until the shim and the config match, requests fail with
   `remote_ssh_shim_config_error`: the old shim refuses a config that has
   `read_roots=` or `write_roots=`, and the new shim refuses a config that
   lacks `read_roots=` while `path=` names a directory outside the system
   read roots. A server older than the shim must not stay: under the new shim
   an observation command would run in the Observe box without the judge.
3. Start the server and rerun the bootstrap for each Keeper with its token.
   The bootstrap reads the existing config, keeps `path`, `env_file`,
   `scratch_root`, `read_roots` and `write_roots`, and writes each Keeper's
   git config under its own root, since Effect's `HOME` is that root from now
   on.

Before the switch, run the new shim's `--probe` on the endpoint.
`effect_box` or `observe` in `capabilities` means the shim found Landlock ABI 3
or later.
Before admitting Keepers, verify the endpoint account's local service
access as described above. The probe reports kernel capability only. Verify
own-root access after the switch with an Effect command. A Docker Desktop
bind mount has produced a box that refused the Keeper's own root. To a shim
without `effect_box` the server sends no Effect command: each one ends with
`remote_ssh_effect_box_missing`. This is a refusal, reused for
`ssh_preflight_ttl_sec` seconds. The first call after that probes the shim
again, so a replaced one is used without a restart.

### Reading the evidence instead of the report

A keeper's own account of a remote command is not evidence. Read the ledger:

- approval receipts: the `outcomes` in `<base>/.masc/gate/replay-results.json`
- command output: `<base>/.masc/tool_blobs/<sha2>/<sha256>`

A blob's `via` and `sandbox_profile` fields say which lane actually carried the
command. `via: remote_ssh` with exit 0 is proof the endpoint ran it; a keeper
sentence saying so is not.

## Failure modes

| Error prefix | Meaning | Operator action |
|---|---|---|
| `sandbox_guest_unavailable` | A Docker/microVM guest could not be prepared, or its execution transport failed. It is not evidence that GitHub rejected the Keeper's token. | Inspect the guest, work-volume probe, and transport; do not re-login or repeatedly call `gh auth status`. Check `network_mode` and `microvm_backend` in the failure envelope. |
| `github_identity_snapshot_unavailable` | The Keeper's GitHub identity is what failed: a direct refresh, snapshot, or revision check, or a guest or container start that refused the identity. | Inspect that Keeper's GitHub identity with `masc keeper-github status` or the dashboard Keeper Identity panel. The [Keeper manual](../KEEPER-USER-MANUAL.md#read-sandbox-failures-before-changing-credentials) lists the other signals. |
| `remote_ssh_no_network_mode` | `remote_ssh` was combined with a Docker-only network mode. | Remove `network_mode`; endpoint networking is host policy. |
| `remote_endpoint_requires_remote_ssh` | A non-SSH profile still has `remote_endpoint`. | Clear it with JSON `null` or select `remote_ssh`. |
| `remote_ssh_runtime_config_missing` | Effective runtime TOML cannot be found. | Verify the base path and `.masc/config/runtime.toml`. |
| `remote_ssh_runtime_config_invalid` | Runtime TOML or endpoint registry failed strict parsing. | Fix the named path/key/value; do not bypass the decoder. |
| `remote_ssh_endpoint_missing` | The keeper has no endpoint name. | Set `remote_endpoint` in the same keeper update. |
| `remote_ssh_endpoint_unknown` | The name is absent from the endpoint registry. | Declare the exact table or correct the keeper name. |
| `remote_ssh_host_key_confirmation_mismatch` | Retyped fingerprint differs from the scan. | Stop and re-verify out of band; do not write the key. |
| `remote_ssh_endpoint_unreachable` | The shim's `--probe` did not succeed. In a failed `Execute`, `preflight` says how. `unanswered`: `ssh` itself failed (exit 255: the connection, the host key or the login), it could not be started, the time ran out, or the key or the pinned hosts file could not be read. `refused`: the endpoint ran the probe and it failed; exit 127 means no shim on the remote PATH. | `unanswered`: check host/port, sshd, key authorization, host key, connect timeout, and the two files. `refused`: verify the installed binary and remote PATH, or reinstall the shim. |
| `remote_ssh_probe_invalid` | `--probe` did not return the typed probe JSON. | Verify the installed binary and remote PATH; reinstall the shim. |
| `remote_shim_version_skew` | Remote shim major version is incompatible. | Build and bootstrap the shim from the same MASC revision. |
| `remote_shim_outdated` (WARN, not a failure) | The endpoint's shim was not built from this server's source, or it does not name its source. The lane keeps running, as long as the shim offers `effect_box`. | Install the shim built with this server ([section 5](#5-verify-and-upgrade)). |
| `remote_ssh_effect_box_missing` | The server did not send an Effect command, because the shim's `--probe` lists no `effect_box`. A shim from v0.83.17 or before does not know the box and would run the command inside reach of the other Keepers on the endpoint. A newer shim leaves it out when the kernel's Landlock ABI is below 3. | Install the shim built with this server ([section 5](#5-verify-and-upgrade)); calls use it within `ssh_preflight_ttl_sec` seconds. If the shim is already current, move the endpoint to a kernel with Landlock ABI 3 or later and Landlock enabled, or run those Keepers on Docker or a microVM. |
| `effect_box_unsupported` | The shim refused an Effect command: this endpoint's kernel cannot build the Effect box, because its Landlock ABI is below 3. The shim's `--probe` lists no `effect_box`, so the server normally stops first with `remote_ssh_effect_box_missing`. The shim does not run an Effect command unboxed. | Move the endpoint to a kernel with Landlock ABI 3 or later and Landlock enabled, or run those Keepers on Docker or a microVM. |
| `effect_box_error` | The shim refused an Effect command: the box could not be built, or the config breaks a rule read on the resolved path. For an entry the config declares, the detail names the key and the entry's number, never the entry's path. The shim's own fixed names (the system read roots, `/tmp`, the request root) it does print. | `<key> entry N cannot be granted`: the entry is a link, is not a directory, or is not on the host. `<key> entry N resolves inside remote_root`, `path entry N resolves inside remote_root` or `... resolves to remote_root or to a directory above it`: a link leads a `read_roots` or `write_roots` entry, or a `path` directory, into the endpoint root or above it. `... resolves under a write_roots entry or the shared tmp directory`: a link leads a `read_roots` entry, a `path` entry or the `env_file` under `/tmp` or a `write_roots` entry. `the program found through path= resolves under ...` or `... resolves inside remote_root`: the program a lookup in `path=` found for the name the request gave without a slash is there. `the program found through path= cannot be resolved`: that program was removed or re-pointed between its lookup and its check; run the request again, and look for a link that is being changed. `the request root resolves under the system read root ...`: `remote_root` is kept under a system read root; move it. `the request root cannot be resolved` or `the ruleset cannot be created`: the endpoint's filesystem or kernel could not build the box; the reason follows the colon. Fix the config or the link. |
| `remote_git_unavailable` | Remote `git --version` failed. | Install/fix git for the endpoint account. |
| `remote_ssh_root_missing` | Declared `remote_root` is absent. | Rerun bootstrap or restore the declared root. |
| `remote_ssh_keeper_root_missing` | `remote_root/<keeper>` is absent. | Bootstrap that keeper identity/root. |
| `remote_ssh_disk_probe_failed` | `df -Pk` failed or returned an unknown shape. Refuses the same calls as `remote_ssh_disk_low`. | Fix remote coreutils/permissions and rerun preflight. |
| `remote_ssh_disk_low` | Available KiB is below the configured floor (`[sandbox] ssh_preflight_disk_free_min_kib` in runtime.toml). Only a call declared as writing is refused: Write, Edit, a checkout, an Execute with `intent=request_effect`, and `keeper up`. Read, Grep, a read authority and an Execute with `intent=auto` still run, including an `auto` command the Gate judges and approves as an effect. | Free/expand disk or deliberately change the floor. |
| `remote_github_identity_missing` | During SSH admission, the Keeper's `gh auth status` failed and the connectivity probe did not establish an API outage. | Check the endpoint with `masc keeper-github status`. To remove one account use `masc keeper-github logout --keeper NAME --user LOGIN`. The command checks the target's CLI first. [GitHub CLI 2.105](https://github.com/cli/cli/blob/v2.105.0/pkg/cmd/auth/logout/logout.go) removes the saved login locally. [2.106 and later](https://cli.github.com/manual/gh_auth_logout) need `--no-revoke`, which MASC supplies. Keep `cmp` available on the endpoint to recognize the empty `hosts.yml` mapping after the final logout. |
| `remote_github_unreachable` | During SSH admission, `gh auth status` failed and the endpoint could not reach `api.github.com`. | Repair the SSH endpoint's network and DNS, then re-check auth. |
| `remote_ssh_env_invalid` | A typed env entry is malformed. | Correct the caller input; every entry must be `NAME=value`. |
| `remote_ssh_env_not_allowlisted` | Typed env is not in the endpoint allowlist. | Remove it or explicitly review and add the non-secret name. |
| `remote_ssh_path_jail_violation` | cwd/path escapes the keeper's remote root. | Correct the logical keeper path; do not weaken the jail. |
| `remote_ssh_redirect_unavailable` | Execute requested a remote file redirect not represented by typed remote file operations. | Use stdout/stderr or a supported remote read/write workflow; track masc#31442. |
| `remote_ssh_local_timeout` | The host-side wall clock expired after the request was sent, so the command may have run. It starts when the endpoint is ready and covers the run and the drain. | Check network/host load; compare with remote timeout evidence. |
| `remote_ssh_remote_timeout` | The shim's payload timer expired. | Reduce the operation or deliberately increase its typed timeout. |
| `remote_ssh_transport_error` | Frame/trailer/channel integrity failed. A detail that starts with `the request was not sent` means there was no connection or the endpoint never said it was ready, and the command did not run. `the connection ended` means the endpoint's connection broke while the command ran, so it may have run. | `the request was not sent`: check host/port, sshd, key authorization, network, and that the account's shell startup files print nothing. When it comes only while the endpoint is busy, check `MaxSessions`. `the connection ended`: every request on that endpoint ended with it; the server log says why. Anything else: inspect sshd/shim logs and revision identity; do not treat it as payload exit. |
| `remote_ssh_version_error` | A request or result frame has an unsupported protocol version. | Align MASC and shim revisions. |
| `remote_ssh_shim_config_error` | `/etc/masc-exec-shim.conf` is missing, invalid, owned by neither root nor the shim's account, or may be written by its group or every user; or the `env_file=` it names is not a regular file, cannot be read, has a malformed line, or fails the same owner and mode rule. | A detail that names the env file's path (`cannot read env_file <path>`, `env_file <path> is not a regular file`, `env_file <path> line N: ...`, `env_file <path> is owned by uid N`, `env_file <path> is writable by ...`): fix that file. The bootstrap keeps `env_file=` when it is rerun. `config file <path> is owned by uid N` or `config file <path> is writable by ...`: make the config root-owned `0644` with `sudo chown root:root` and `sudo chmod 0644`; rerunning bootstrap resets the mode but keeps the owner of an existing file. Any other detail is about the config file, including `env_file must not be empty` and `env_file must be an absolute path` (the `env_file=` line itself is wrong): fix the line in `/etc/masc-exec-shim.conf`. Rerunning the bootstrap does not repair a config it cannot read: it parses the existing one with the shim's rules and stops on the error. Or the config breaks an Effect box rule and the detail says which: `remote_root must not be, contain or lie inside a system read root` and `read_roots must not name, contain or lie inside remote_root` (the same for `write_roots`): move `remote_root` or the entries; the bootstrap stops on the same config, so repair the file first. Or `read_roots and write_roots must not lie inside the shared tmp directory`, `read_roots must not lie inside a write_roots entry`, `path entry N lies under a write_roots entry`, `path entry N is not under a system read root or a read_roots entry`, `env_file must not lie inside the shared tmp directory` or `... a write_roots entry`. Add `read_roots=` for the directory `path=` names outside the system roots, and move what Keepers must not share out of `/tmp` and `write_roots`. |
| `remote_ssh_shim_error` | The shim failed before producing a payload result. | Inspect the named shim detail and remote system state. |
| `output_incomplete` | The command ran and ended, and the last part of its output did not reach this host. The shim waits one second after a command ends for the connection to take what is left. The call reports an unknown effect, and its text says how the command ended. | Check on the endpoint what the command did before running it again. Print less in one call, or write the output to a file there and read it in parts. |
| `remote_ssh_dispatch_unavailable` | An SSH profile reached a non-SSH dispatch arm. | Treat as a wiring regression; capture the exact source head and file an issue. |
| `remote_ssh_read_failed` | A remote read command exited nonzero. | Inspect the returned exit/stderr and remote path. |
| `remote_ssh_read_signaled` | A remote read command died by signal. | Inspect remote resource/kill evidence. |
| `remote_ssh_read_stopped` | A remote read command reported a stopped status. | Treat as an execution anomaly and inspect the endpoint. |

A shim refusal (`remote_ssh_shim_config_error`, `effect_box_unsupported`,
`effect_box_error`) reaches a Keeper as a failed lane whose detail is the
shim's text. `keeper_lane_status` shows it as `shim_refused`. It shows
`output_incomplete` the same way, although that command ran. A request that
never left this server shows as `not_sent`, and its command did not run. One
that left and whose answer could not be read shows as `transport_failed`, and
its command may have run.

When reporting an incident, include timestamp, endpoint, keeper, exact error,
MASC source revision, shim probe/version, retryability, and observed recovery.

## Appendix: a local microVM as the endpoint

The lane does not care whether the remote host is another machine. A local
hypervisor guest that answers SSH is an endpoint like any other, and that is one
way to get microVM isolation from a runtime MASC has no backend for.

Measured 2026-09-04 with gondolin 0.12.0 (earendil-works, QEMU-backed, so no KVM
is needed) on macOS 26.6.1. RFC-0405 turned gondolin down as a `microvm_backend`
because nothing in its CLI puts a command into an existing session — `exec
--sock` takes write EPIPE against the interactive bash holding the channel, and
`attach` answers `session connection closed`. That verdict stands. It says
nothing about this lane, which needs only sshd.

```
gondolin bash --ssh --ssh-port 22222 --ssh-user root \
  --allow-host github.com --allow-host api.github.com \
  --allow-host dl-cdn.alpinelinux.org \
  --mount-hostfs "$HOME/me/.masc/gondolin-work:/opt/masc-playground-gondolin" \
  < /dev/null
```

Stdin closed, no TTY, and the session persists: `gondolin list` reports it ALIVE,
and a file written over one SSH connection is read back over the next. It prints
the exact `ssh` line and the generated key path; copy that key to
`.masc/ssh/<name>.key` at 0600 and pin the host key before declaring the
endpoint. A `remote_ssh` Keeper then drives it with no backend code at all.

Four things this costs, none of them obvious from the CLI's help:

- **The network has two modes, and the safe one is not the default.** With no
  `--allow-host`, GET reaches the internet and POST answers `502` — measured on
  one host and path, `GET api.github.com/zen` 200 against `POST` 502. That alone
  fails `gh auth login`, whose device flow is a POST. Naming any host switches
  the gateway to a strict allowlist, so the Alpine mirror has to be named too or
  `apk` takes `403`. A Keeper writes through `gh api` and `git push`, so the
  allowlist has to be decided up front.
- **The guest root filesystem is new on every boot.** The shim,
  `/etc/masc-exec-shim.conf`, `git`, `rg` and `gh` are gone after a restart and
  have to be installed again. This is not Apple's `container`, where the image
  carries them.
- **The stock rootfs is 262 MB against the lane's 1 GB floor.** `--rootfs-size`
  needs `resize2fs`, which the stock image does not ship. Mount the playground
  from the host instead: it clears the floor and survives restarts, which is also
  what keeps the `gh` login alive across them.
- **The session belongs to the host process that started it.** When that process
  exits the guest goes with it. Decide who owns the session before running
  anything durable on it.

## Watching Keeper commands and output

The server streams a Keeper's redacted command lines and stdout/stderr as they
arrive, over the Server-Sent Events stream
`GET /api/v1/dashboard/execute-output/<keeper>`. Docker, microVM and
`remote_ssh` Keepers all stream through the same server-side ring. The stream
needs a connection that stays open: a proxy that buffers responses can hold the
rows back, and the server sends `x-accel-buffering: no` for the proxies that
honour it. A pipeline with a file redirect, or another shape the dispatcher
chains without streaming, shows its output when the command ends rather than
line by line. The first snapshot carries at most the newest 2,000 rows and
counts the older rows it leaves out in `lines_omitted`; the server still holds
those rows. A sequence before `first_retained_seq` is gone from the in-memory
server history.

For a terminal tail of several Keepers, from a MASC checkout use:

```sh
MASC_TOKEN="$(cat <base>/.masc/auth/local-operator.pat)" python3 scripts/masc-keeper-output.py \
  --server http://127.0.0.1:8935 \
  --jsonl ./keeper-output.jsonl wkbl-data wkbl-front
```

`MASC_TOKEN` is a PAT from `masc mcp-config`, which saves the last one in
`.masc/auth/local-operator.pat`. The route answers a request without a
credential with 401 ([Signing in](../guides/sign-in.md)). `--jsonl` is optional; it appends the
server's redacted events to a private 0600 file. The live event ring is held
in the MASC server process and is bounded; it is not a durable transcript. A
reconnect reads a new snapshot and may show retained lines again. A disconnect
or an unknown result is not proof that a remote command did or did not run;
inspect its effects before deciding whether to execute it again.
The current output routes use HTTP/1.1; the separate HTTP/2 gateway does not
serve them. The terminal client uses HTTP/1.1 for these reads.

## Endpoint observations

`keeper_lane_status` and the route `/api/v1/gate/keeper-shims` report the
last probe and dispatch seen by this server process for the logical endpoint.
The route has a row for each Keeper whose sandbox the caller reaches: an
administrator who is signed in reads every registered Keeper, a member their
own.
An answered probe is evidence that its pinned transport and shim answered at
that time; a failed probe does not distinguish a powered-off machine from a
network, authentication, or protocol failure. The report does not initiate a
probe. Preflight and normal dispatch acquire observations when they need them.

The server log has a line each time an endpoint's connection opens
(`ssh connection opened endpoint=<name>`), does not open
(`ssh connection did not open endpoint=<name>: ...`) and ends
(`ssh connection ended endpoint=<name> open_sec=... commands=...: ...`). The
last one says how long the connection was open, how many commands were running
on it and why it ended.

A newer Linux shim can report its kernel boot UUID. The report compares it to
the last comparable value for the same endpoint declaration during this MASC
server process. A changed UUID can mean a reboot or a different endpoint; a
matching UUID means the same observed kernel boot and may be shared by
containers. Neither proves workspace continuity. The last change time is held
in memory, so the first observation after a MASC restart is a new baseline.
Older shims and systems without a kernel boot UUID report it as unavailable.
This status neither starts the machine nor proves that any container was
started automatically.

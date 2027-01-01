# Install, use and upgrade MASC

## Quick start

Download the latest installer, then execute it only after the download succeeds.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o ~/masc-install.sh && bash ~/masc-install.sh
```

The installer asks where to keep the workspace. If setup does not open after
installation, run the installed command to configure the model and sandbox.
This is the default install location; use your chosen directory if you changed
`--prefix`.

```bash
"$HOME/.local/bin/masc" setup
```

Setup finds Claude Code and Codex on `PATH` or where their official installers
put them (`~/.local/bin`, or `CODEX_INSTALL_DIR` for Codex), so a terminal that
has not picked up an installer's PATH change still finds them.
`masc runtime-client-path --client claude-code` prints what setup and the
runtime will use. When an account is not signed in, setup offers its sign-in on
the same screen. Setup offers installation
and startup actions for missing sandbox prerequisites, including verified
package installation for Apple Container and Docker Desktop on macOS.

If you accepted the shell PATH prompt, a new terminal can find `masc`. If you
skipped it or installed noninteractively, add the installation directory yourself.
For the default prefix use `export PATH="$HOME/.local/bin:$PATH"`; substitute your
chosen directory when using `--prefix`.

To read the script before running it:

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o ~/masc-install.sh &&
less ~/masc-install.sh && # q to exit
bash ~/masc-install.sh
```

Downloading first lets you inspect the script and ensures a failed download
does not execute a partial installer. Keep the script out of `/tmp`: commands of
a Keeper may write there, also between your reading the script and running it.

### Check where a release came from

The installer compares each file with the release's `SHA256SUMS`. That finds a
damaged download. It does not find a release whose files and sums were both
replaced. The release workflow signs a record for each asset that names the
workflow, tag and commit it was published from.

To check the script and the sums before anything runs, use these commands in
place of the ones above. They need the [GitHub CLI](https://cli.github.com),
signed in. Set `TAG` to a tag listed on
[GitHub Releases](https://github.com/jeong-sik/masc/releases):

```bash
TAG=vX.Y.Z
release="https://github.com/jeong-sik/masc/releases/download/$TAG"
came_from_release() {
  gh attestation verify "$1" --repo jeong-sik/masc \
    --signer-workflow jeong-sik/masc/.github/workflows/release.yml \
    --source-ref "refs/tags/$TAG"
}
curl -fsSL "$release/install.sh" -o ~/masc-install.sh &&
curl -fsSL "$release/SHA256SUMS" -o ~/masc-SHA256SUMS &&
came_from_release ~/masc-install.sh &&
came_from_release ~/masc-SHA256SUMS &&
bash ~/masc-install.sh --version "$TAG"
```

A failed check stops before the installer runs. The installer downloads
`SHA256SUMS` of the same tag again and does not check its record itself.
Older releases have no such record, and the check fails for them.

The rest of this document is reference material: what is installed, how to choose
a model, how the sandboxes differ, and how to upgrade or uninstall. Check tag
and asset availability on
[GitHub Releases](https://github.com/jeong-sik/masc/releases). Multi-selection
requires 0.35.2 or later.

## First-install sequence

On an Apple Silicon Mac, follow the release from download to the first Keeper turn.

| Tick | What happens | What can stop progress |
|---|---|---|
| N | Download the installer with `curl` and run it with Bash. A terminal install suggests `~/MASC` for a new workspace. Executables go in `~/.local/bin` by default, and workspace state goes in the selected directory's `.masc`. A Rosetta shell still selects the Apple Silicon asset. | Network access, write permissions, or a Mac outside the Apple Silicon and macOS 26 minimum. |
| N+1 | Resolve the release tag, read `SHA256SUMS`, and verify the bundled runtime archive. Run the bundled Python for the rest of the install. | Missing or mismatched checksums, archive extraction, or Python startup. This path needs no Homebrew, Xcode command-line tools, system Python, opam, OCaml, or Node.js. |
| N+2 | Verify and stage the server, TUI, companion executables, and dashboard. Check the workspace and seed configuration, then check `masc --version` and commit the installation. | Missing release assets, unreadable existing state, or a failed configuration write or executable check. |
| N+3 | In `masc setup`, press Enter to connect the logins and API keys found on this computer, or pick a service and sign in or paste its key. Setup asks each account one short question. | No account answers: a sign-in, a refused key, or the network. **Later, on the Models screen** goes on without a model. |
| N+4 | Prepare the selected sandbox and sign in to the workspace server. Setup leaves the server running and opens **Patchbay** if a model is connected. If you deferred the connection, it opens **Models**. Connect your first account there, then open **Lanes → Workflows → Patchbay**. | A stopped Docker engine, Apple Container requirements, a failed image build, or an occupied port. |
| N+5 | Create the first Keeper on the Patchbay. In its chat, confirm a reply, the output of `pwd` and `ls`, and a Board post and Task that you can find in the workspace. | A rejected tool call or a pending approval can hold up the first request. Check completion verification, model fallback, and continuity after a restart through their own workflows. |

## Platforms and prerequisites

| OS / CPU | Release asset suffix | Verified on |
|---|---|---|
| Linux x86-64 | `linux-x64` | Ubuntu 24.04 runner + fresh Ubuntu 24.04 container |
| Linux ARM64 | `linux-arm64` | Ubuntu 24.04 ARM runner + fresh Ubuntu 24.04 container |
| macOS 26 or later, Apple Silicon | `macos-arm64` | macOS 26 ARM runner |

Intel Macs are unsupported. Check the successful release candidate run and
the published assets for the version you plan to install.

The last release for macOS 15 is
[v0.90.0](https://github.com/jeong-sik/masc/releases/tag/v0.90.0). Use the
`install.sh` attached to that release with `--version v0.90.0`; later installers
stop on macOS 15.

The Linux binaries are built inside an Ubuntu 22.04 container, so they need
**glibc 2.35 or newer** — Ubuntu 22.04, Debian 12, RHEL 10 and anything later.
The release fails rather than publishing a binary that asks for more, so this
floor is checked and not merely intended (`scripts/check-glibc-floor.sh`). The
glibc floor is separate from the shared libraries listed below, which each
distribution still has to provide. RHEL 9 ships glibc 2.34 and is below the
floor. Alpine and other musl distributions require a different build.
Runner names follow the [official GitHub list](https://github.com/actions/runner-images).

The install script uses Bash, curl, tar, and `sha256sum` or `shasum`.
macOS includes its Python and shared-library runtime; Homebrew and a preinstalled
Python are not required. Linux x64 and ARM64 also include verified Python; the
system libraries below are still required.
OCaml/opam/Dune and Node.js/pnpm are **not needed for a binary install**.

Ubuntu 24.04:

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl libffi8 libgmp10 libpq5 \
  libssl3t64 libzstd1 zlib1g libncurses6 libtinfo6
```

Ubuntu 22.04 and Debian 12 name the OpenSSL package `libssl3`, not `libssl3t64`:

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl libffi8 libgmp10 libpq5 \
  libssl3 libzstd1 zlib1g libncurses6 libtinfo6
```

Apple Container requires Apple Silicon and macOS 26 or later. Setup checks
the selected sandbox service and offers actions for missing prerequisites.
On macOS it can verify and install official Apple Container and Docker Desktop
packages when you choose that action. Start the service and recheck it before
continuing.

If startup fails, use the executable path and raw stderr shown by the installer to diagnose it. A signal such as `SIGABRT` alone does not identify a missing library. `--force` refreshes the release files while preserving workspace configuration; it does not make an unsupported OS version compatible.

### PDF evidence inspection

Task and Goal verification can inspect PDF text and rendered pages when the MASC
host has Poppler's `pdftotext` and `pdftoppm`. Poppler is a host dependency; the
portable release archive does not include it.

Open `masc setup`, then choose **PDF document inspection** in **3 · Prepare a
sandbox**. Setup shows whether both commands can start and offers an explicit
installation action. On macOS this uses an existing Homebrew installation
([`brew install poppler`](https://formulae.brew.sh/formula/poppler)); on Debian and
Ubuntu it uses `sudo apt-get` to install
[`poppler-utils`](https://packages.debian.org/stable/poppler-utils). Other Linux
distributions require installation through their own package manager. The default
MASC bootstrap does not install Homebrew or PDF tools automatically.

The same action is available without the setup screen:

```bash
masc prerequisite-actions pdf-tools                        # inspect tools and actions
masc prerequisite-actions pdf-tools --execute poppler_install
```

After installation, MASC runs both commands with `-v`. The result describes the
current process environment; it does not claim that a PDF has been inspected or
accepted. If MASC runs as a service, make the tools available on that service's
PATH before requesting PDF verification.

### Browser tools (ego lite)

The ego lite lane uses ego lite, which the portable release does not include.

```bash
masc prerequisite-actions ego-browser                       # state and actions
masc prerequisite-actions ego-browser --execute ego_lite_download
```

On macOS the action opens the ego lite download page. ego lite installs as an
app; its first-run onboarding links `ego-browser` into `~/.local/bin`. ego lite
has no Linux build.

The result says whether `ego-browser` answers `--version` in the current process
environment, and at which absolute path. The program runs with the same reduced
environment the PDF check uses. It does not edit `runtime.toml`: writing
`[browser.live.ego]` with `masc browser-lane-setup --mode ego` and restarting the
server are separate steps.

## Install

The quick start above covers a normal install. Name the workspace directly when
you do not want to be asked:

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o ~/masc-install.sh &&
bash ~/masc-install.sh --base-path "$HOME/masc-workspace"
```

To install one specific release instead of the latest one, take that tag's
installer and pin it. Set `TAG` to a tag listed on
[GitHub Releases](https://github.com/jeong-sik/masc/releases):

```bash
TAG=vX.Y.Z
curl -fsSL "https://github.com/jeong-sik/masc/releases/download/${TAG}/install.sh" \
  -o ~/masc-install.sh &&
bash ~/masc-install.sh --version "$TAG" --base-path "$HOME/masc-workspace"
```

Downloading a tag’s installer alone does not pin the installed version: pass
`--version "$TAG"` as above. Without `--version`, the installer resolves the
latest release. `main` documentation can describe changes that are not in that
release.

A new terminal finds `masc` if you accepted the shell PATH prompt. Otherwise,
add the installation directory yourself. For the default prefix, run
`export PATH="$HOME/.local/bin:$PATH"`; this command takes no installer options.

For a reinstall, append `--force` or `--wizard` to the `bash ~/masc-install.sh` command.

`--prefix` defaults to `$HOME/.local/bin`. A first install on a terminal asks
for the workspace path that will hold `.masc`. For a new workspace it
suggests `$HOME/MASC`, the same directory the setup journey suggests. If the
current directory already has a `.masc/config`, it suggests that workspace. An
explicit `--base-path` is used without asking, and a noninteractive run or
`--no-wizard` keeps the current directory. `.masc` is created under the given
base path. When an install on a terminal seeds the workspace configuration, it
records the workspace as the default that a later bare `masc` finds. A reinstall
that keeps an existing configuration leaves the recorded default as it is, and a
scripted install without a terminal records nothing, so a verification or CI
install does not change the machine's default. The install location and the working-data
location are independent. With an explicit `--version`, the release installer installs that
version's assets, and installer fixes are recorded in the release notes with
their source commit. The binary tag is not changed. A missing or mismatched
checksum stops the install.

`--no-wizard` leaves the models alone. In automation, `--provider <service>`
connects one model service with the login or key the computer has. On a terminal,
`masc setup` connects the logins and API keys of this computer. For a key in an
environment variable it stores the variable's name, never its value.

## Firecracker workspaces on Apple Silicon

Follow the [Mac setup walkthrough in Korean](guides/FIRECRACKER.md#mac-설치와-새-keeper)
to check the installed build, verify the default in the dashboard and create a Keeper.

On a Mac with nested virtualization support and Lima 2 installed, the release
installer prepares a Linux worker after publishing the matching Linux ARM64
guest shim. The local build installer uses the same step when that shim is
present. For a first local build, supply `--guest-shim-artifact DIR` with
the clean ARM64 artifact and checksums for that commit. The worker setup
uses no Docker daemon. It downloads a pinned Debian image, kernel and
Firecracker release. Debian installs tools from its signed package sources
inside the dedicated VM. No Mac directory or SSH agent is shared.

Follow the four stages in the installer. It checks the Firecracker archive and
kernel, connects to the Linux worker, prepares the guest image, then runs a
command inside a guest. Only a successful guest check and configuration save
produce the final **Verified Firecracker workspace pool** message. The Linux
worker can be running while the pool is still being prepared.

If a transfer stalls, the installer shows the saved byte count and retries.
Run the printed recovery command to continue just this step. For a default
install that command is `masc setup --base-path "$workspace" --workspace-pool auto`.
It respects a saved opt-out. The release and kernel in `.masc/cache/firecracker/`
are checked for length and SHA-256 before use. A server that cannot resume
a partial file triggers a fresh transfer of that file. There is no need to
delete the worker, repeat the entire install or log into Lima.

The larger Debian disk image has its own SHA-512 pin. MASC checks for a
matching local Lima image first. On a miss it downloads into the workspace
cache with progress and resumption, then hands Lima the verified local path.
Only an unfinished, stopped installation with no base or data disk can have
its image location repaired on retry. Existing disks and running workers
keep their image settings.

`--workspace-pool auto` is the install default. A missing prerequisite or
failed guest check leaves the existing selection alone and reports the
problem. Use `--workspace-pool firecracker` to require success or
`--workspace-pool off` to skip provisioning and turn off automatic assignment.
The workspace remembers `off` across updates. Before the first endpoint
exists, it records the choice in `.masc/workspace-pool.disabled`. An explicit
`firecracker` selection clears it after the guest check and configuration save.
`--no-seed` and `--no-guest-shim` skip automatic provisioning.

```sh
masc setup --base-path "$workspace" --workspace-pool status
masc setup --base-path "$workspace" --workspace-pool firecracker
masc keeper-create --base-path "$workspace" --name local-review --instructions 'Review local files.'
masc setup --base-path "$workspace" --workspace-pool off
```

`status` reads the saved default without starting anything. `firecracker`
starts or reuses the workspace's own Lima VM, verifies its pinned SSH host
key and runs Git, ripgrep and Python in an isolated guest. The CLI saves the
endpoint through the running workspace server or, when stopped, the locked
runtime configuration writer. On an upgrade, an older running server can
decline the new configuration. Restart with the installed version and repeat
the setup command. The server resumes a previously installed Linux worker
after its listeners are ready, without starting any Keeper VM. For removal
and disk backup, see [the Mac worker removal guide](guides/FIRECRACKER.md#mac에서-관리-워커-제거).

The default gives each new Keeper a persistent work disk in a VM without
internet access. The **VM internet** switch on the dashboard's Sandboxes page
opens public addresses to every VM of the pool. The dashboard shows the default before creation. The CLI
uses it only with all sandbox options omitted and refuses an existing name.
`off` preserves existing routes, keys, the Linux worker and all disks. Later
automatic installs respect the disabled endpoint. The workspace's data in
Lima is external to `.masc`. Keep both the Lima instance and the files under
`.masc/ssh/firecracker` when moving or backing up the workspace.

The outer Linux VM uses 2 CPUs and a 16 GiB virtual disk. Its memory is
`sandbox.firecracker_worker_memory` in `runtime.toml`, 3 GiB unless you
change it. Linux keeps 1 GiB and the two guest slots split the rest. Each
slot has 1 vCPU and a 2 GiB sparse disk per Keeper. An inactive slot is released after 30 seconds or earlier under
pressure. **The Linux worker remains resident.** The direct `microvm`
backend on macOS still defaults to Apple Container. See
[Firecracker operations](guides/FIRECRACKER.md) for the two routes.

## First-install wizard

Use **↑/↓ to move, Space to select several items, and Enter to continue**.
Single-choice screens use Enter. Typing filters the list, Esc clears the
filter, and Ctrl-C cancels. Terminals without cursor support show numbered
choices; enter `1,3` to select multiple items, or `q` to cancel.

| Situation | Behaviour |
|---|---|
| First install on a terminal | Install the workspace, then run `masc setup` if setup did not open; configure model connections and sandbox before the first conversation |
| Without a terminal, one login or key on the computer | Connects it and asks it one short question |
| Without a terminal, several logins or keys, and Keepers call one of them already | Connects none, prints whom Keepers call, and asks them one short question each until one answers. With `--wizard` the install ends in an error when none does |
| Without a terminal, no login or key, or several that no Keeper calls | Connects none and prints what it found; with `--wizard` the install ends in an error |
| `--provider <service>` | Connects that service without a screen. In a workspace whose Keepers already call models, it is called after them |
| `--no-wizard` | Leaves the models alone; cannot be combined with `--provider` |
| Regular upgrade with existing configuration | Keeps the existing settings. Older model tables are written anew before the upgrade (below) |

A workspace from an earlier version can have older model tables in its `runtime.toml`.
`v0.90.0` refuses such a file, so write them anew with
[the guide from 0.89.0 to 0.90.0 (Korean)](guides/upgrade-0.89-to-0.90.ko.md). While such
a table is there, or `[runtime].default` names no order of the file, `--provider`,
`--wizard` and `masc setup` change no model setting and say why.

```bash
bash ~/masc-install.sh --version "$TAG" \
  --base-path "$HOME/masc-workspace" --wizard
```

`<service>` is a name that `masc models found` prints, such as `claude-code` or
`deepseek`. A service that takes a key reads it from the variable its own tools
use, such as `DEEPSEEK_API_KEY`. If it is not set, the install ends in an error
once the files are in place; set it and run
`masc setup --base-path <workspace> --connect <service>`, which does this step alone.
The same happens with an official client that is not installed, or whose login MASC can
read and does not find; no other account leaves the order then. `--dry-run` says what would be connected, and
`MASC_INSTALL_NO_PING=1` leaves out the question, for an install that reaches no
model. `--sandbox` is used with `--team` to configure the new team's Keepers.

## Default installed contents

| Location | Contents / purpose |
|---|---|
| `<prefix>/masc` | HTTP/MCP server and the CLI for configuration, login, and Keeper management. Run on a terminal, it opens the TUI |
| `<prefix>/masc-tui` | Terminal UI for Keepers, chat, tasks, the board, approvals, and logs |
| `<prefix>/masc-deployment-preflight-helper` | Helper binary for the execution-environment preflight |
| `<prefix>/masc-check-runtime-deployment-preflight` | Script that runs the preflight |
| `<prefix>/.masc-releases/<receipt-hash>/` | Dashboard from the same commit as the server, the server executable, and the verification receipt |
| `<base-path>/.masc/config/` | Runtime configuration and the default configuration seed. The model catalog, tools, and prompts used in operation come from embedded assets |
| `<base-path>/.masc/microvm/shim/` | exec shim for Linux guests and its SHA256 sidecar. Can be skipped with `--no-guest-shim` |

### The model catalog

The model catalog is built into the binary. It says how much text each model of
a service takes in one request, which effort levels it has and what it costs. The
**Models** screen lists the models of a service where you add one to an order. A
model on the list is not proof that your account may use it.

Describe a model the catalog does not have on the same screen, or in
`runtime.toml` under
[`[runtime.services.<service>.models."<model>"]`](RUNTIME-TOML-REFERENCE.md#runtimeservicesservicemodelsmodel).

The **installed binary** provisions the built-in skills (including `browser-lanes`)
and no Keeper: create the first one on the Patchbay once a model and an
execution environment are ready. The installer takes its configuration from the
binary. Model weights,
model CLIs, API keys, Docker, Apple Container, SSH servers,
browsers/extensions, Slack/Discord accounts, and autostart services are not
installed. Detecting which execution environments are available does not
stand in for installing or authenticating them.

## Choosing a model connection

AWS Bedrock and GCP/Vertex connections are TODO items for a later release.
They are outside this installation and verification scope.

`masc setup` has one screen for models. It lists what this computer has:

- the logins of Claude Code and Codex, and logins that MASC kept from an earlier
  sign-in. Claude Code uses a credential of its environment, such as
  `ANTHROPIC_API_KEY`, before its login, and then the screen names that variable;
- API keys in the environment variables of the services MASC knows, such as
  `OPENROUTER_API_KEY`;
- the models of a server that answers on this computer, such as Ollama.

Logins and keys start marked. A local model, an account that was switched off
and a second way to the same login or key do not. Enter connects what is
marked. **Connect something else…** lists every service: an official client is
installed if it is missing and signed in there, a key is typed where it is not
shown, and a server of your own takes its address and then its key, if it needs
one.

A new workspace has no model and no account. The server runs all the same, and
Keepers answer once the first account is connected. **Later, on the Models screen**
goes on without one: setup asks no model and opens the dashboard on the **Models**
screen, which begins with the same list. The first account you connect there makes
the first order, `main`, and every Keeper uses it.

Everything you chose is saved at once. Keepers call the accounts in the order of
the list, and the next one when one does not answer. In a workspace whose
Keepers already call an order, setup puts new accounts at its end. When
`[runtime].default` in `runtime.toml` names something that is not an order,
setup changes no model setting and says what to write there. Change the order,
the models and their effort any time on the **Models** screen.

Then setup asks each account one short question, with a harmless tool to call,
and prints what came back. One answer is enough to go on, and so is an account
whose limit is used up for now. An account that did not answer stays connected
and setup says why. When no account answers, the screen stays and starts with
what would help: a sign-in, another key, or asking again.

MASC does some work itself with the same accounts, such as checking that a task
is done. When none of them can do such a job, setup names it. A server of your own
that the model catalog does not know, for example, answers your Keepers and does none
of these jobs.

Setup reads how much text a model on your own server takes in one request from
that server. For Ollama it loads the model you picked and reads the running
context. For a single-model llama.cpp server it reads `/props`. Setup leaves out
models without a reported window and those that cannot use tools. When tool
support is unknown, the terminal lets you declare it explicitly if you know the
model supports tool calls. The default and `setup --connect` leave it out.
For an OpenAI-compatible server, setup prefers the active serving window.
If the optional `/props` page refuses the read, fails to answer or returns
an unrelated page, setup tells you why and can use the window reported in
the current model list. Malformed or contradictory capability fields still
stop setup from describing the model.
Leaving out one model keeps the other choices. Setup asks the first model of
each account and every additional model you described in this save. A template
that cannot take tools rules a model out. A template that can take tools or a
manual declaration still needs the ordinary model and tool check before setup
can report that the model answered. Each result names its model. A failure
does not remove a saved step from the order. You can edit it on the Models screen.

A key you paste is kept in a private file on this computer. For a key in an
environment variable the settings name the variable, and the server reads it from
its own environment. Model weights are not downloaded.

`masc models found`, `masc models connect`, `masc models listed` and
`masc models check` are low-level plumbing commands for the same steps: they
read JSON from stdin and write JSON to stdout. For interactive setup, configure
models in the Dashboard **Models** screen, TUI `Ctrl+L`, or `masc setup`.
`masc models check-default` asks the default order and answers in plain text.
`listed`, `check` and `check-default` use the accounts of a workspace you select
with `--base-path` or recorded as the default. In any other workspace folder, add
`--base-path .`.

## From setup to the Patchbay

Run `masc`. With no saved workspace, select the suggested `~/MASC` directory
with Enter, or choose another location. The directory is created only after you
select it. An explicit `--base-path` and a current directory holding
`.masc/config` still take precedence over the saved default.

The setup journey then [connects your models](#choosing-a-model-connection) and
prepares a sandbox. Where Apple Container can run, or Docker is running, it
starts with **Quick setup**: one question for the workspace and the sandbox, and
then the models. **Choose each step** asks for each on its own screen.

The sandbox screen shows service observations, missing prerequisites and advanced
choices. Choosing a service that is not ready opens the installation and startup
actions available for this computer; `masc prerequisite-actions <service>` lists
the same actions as JSON. A running service still needs image preparation. Setup
chooses no network policy: it belongs to each Keeper's file, and a Keeper that
names none takes its sandbox profile's default. Disabling guest networking
affects sandbox commands.
MASC model connections and WebFetch use separate server-side network controls.

Apple Container builds images in a VM that uses Rosetta unless its configuration
sets `[build] rosetta = false`. On a Mac without Rosetta the service still
answers, but every image build fails. Setup checks this and offers two choices:

- **Build images without Rosetta** writes `rosetta = false` under `[build]` in
  `~/.config/container/config.toml` (or `$XDG_CONFIG_HOME/container/config.toml`)
  and restarts the Apple Container service. Containers running in Apple
  Container stop during the restart. Builds then make arm64 images only, which
  is what MASC's sandbox image is.
- **Install Rosetta** runs `softwareupdate --install-rosetta`. It shows Apple's
  license and may ask for your password.

```bash
masc setup                     # connect more models or prepare another sandbox
masc doctor                    # read-only preparation report
masc sandbox-catalog           # inspect host sandbox choices as JSON
masc sandbox-catalog --backend apple_container  # inspect only Apple Container
masc runtime-client-path --client claude-code   # where an official client runs from, as JSON
```

Setup checks the selected sandbox, prepares its `base` image when needed and
starts or connects to the workspace server. It signs you in as the local
operator and leaves the server running. Where you land depends on the model step.

- **Connected during setup.** Setup checks the default model and opens
  **Patchbay**. [Create your first Keeper](#your-first-keeper-on-the-patchbay) there.
- **Later, on the Models screen.** Setup skips the model check and opens
  **Models**. In a new workspace, connecting the first account creates the
  `main` order. Open **Lanes → Workflows → Patchbay** to create a Keeper.
  If your release does not offer this option, connect an account during setup.

When the current folder holds a workspace that is not your default, bare `masc`
asks whether to use it before it starts a server or asks a model. **Use it and make
it the default** records it, and `masc` does not ask there again. **Choose another
workspace** opens the folder you type. A workspace given with `--base-path` opens
without the question. `masc init --base-path <folder> --record-only` records a
workspace as the default and writes nothing in it. When `masc-tui` is not
installed, there is no screen to ask on: bare `masc` names the workspace, says how
to select it, and starts no server.

Once a Keeper has saved history, bare `masc` opens the workspace without
repeating model selection. To check the current account and sandbox, run
`masc doctor`.

For automation, supply the workspace and selections explicitly. Without its
screens, setup asks the models of a workspace you select with `--base-path` or
recorded as the default. In any other workspace folder, add `--base-path .`.
For example:

```bash
masc setup --base-path "$HOME/masc-workspace" --no-browser \
  --sandbox-profile docker
```

`--no-browser` prints the command that opens the dashboard instead of opening it.
`--models-later` asks no model and ends on the **Models** screen.
Setup exits with 3 when the model check fails and 1 on any other failure.

The prepared server stays running when you leave the setup journey. If another
workspace occupies the port, choose a free one with `--port 8936`. **Later** at the
sandbox step goes on without one, and each Keeper names its sandbox when it is
created. **Finish later** keeps what is already saved.

## Your first Keeper on the Patchbay

A new workspace has no Keeper, so the Patchbay's **그룹 · Keeper** shelf shows
an empty slot. Only an operator who can administer the workspace sees it.
Press **+ Keeper 만들기** to open the creation dialog.

1. Give the Keeper a name such as `scout`.
2. Write its role in **개별 지시문** (instructions). Try “Complete the requested
   work and report the result with supporting evidence.” The example shown
   inside the empty field is a hint. Enter your own text before saving.
3. Under **실행 환경**, select the environment you prepared. For Docker or
   microVM, choose the `base` image under **샌드박스 이미지**. For microVM, also
   select Apple Container, Firecracker, nerdctl/Kata or microsandbox in **microVM 런타임**.
   For remote SSH, select the endpoint in **원격 SSH 연결**.
4. Under **언제 일하나**, choose **부르면 답하기** (Answers when called,
   `on_demand`) for this walkthrough. The Keeper can answer your first message
   without starting work on its own. If you choose **직접 켤 때만** (`manual`),
   start the Keeper yourself before sending the first message.
5. Keep the default **모델 순서** (model order) to use the models connected by
   setup. Press **만들기**. You can edit the role later in the Keeper's
   **설정** (Settings).

If the Keeper appears in **Keepers** but cannot take a message, check its
startup status there. The workspace saves the configuration before starting
the Keeper. If automatic startup is disabled, start the saved Keeper manually.

Open the new Keeper's chat from **Keepers** in the dashboard. In the TUI
(`masc-tui --base-path "$HOME/masc-workspace"`), press `4` to open **Keepers**, select the Keeper with `↑`/`↓` (`j`/`k`), and press `c`
to jump straight into chat (or `Enter` to dive and `i` to focus the composer;
`Esc` blurs the composer without quitting, and `Ctrl+Q` exits). Send these
requests one at a time:

- “Hello. Please reply so I can check our conversation.”
- “Create a Board post titled First conversation and show its id.”
- “Create a Task titled Explore my sandbox, with a description, and show its id.”
- “Run `pwd` and `ls` in your sandbox and show the directory listing.”
- “Use WebFetch to retrieve https://example.com now and report the HTTP status and title.”

Confirm the reply, persisted Board post (**3 Knowledge → Board**) and Task
(**Work → Tasks**), and successful sandbox and web tool results.
This checks conversation and basic capabilities; Task completion is a separate
workflow. Web fetch does not require a search API key; web search needs its own
configured search provider, and `masc web-search-setup` shows which one is
missing. If a tool is waiting for approval, inspect its pending request in
**2 Work → Inbox** or on the bottom Approval Strip (`Y` / `N`, or `Alt+Y` /
`Alt+N` while typing). Do not interpret a pending request or a listening HTTP
server as successful model inference or tool execution.

To let work reach the Keeper without a chat message, connect a cable on the
Patchbay from an event output, such as a submitted Task, to the Keeper's input,
and save the patch. The [dashboard guide](guides/dashboard.md#patchbay) walks through the
practice examples.

To open the browser dashboard on the same computer, run
`masc dashboard --base-path "$HOME/masc-workspace"`. It opens the dashboard
already signed in. Other ways in, and the errors people meet, are in
[Signing in](guides/sign-in.md).

### Talking to a Keeper by voice (macOS)

Setup does not ask about voice. Speaking uses `say`, which every Mac has.
Hearing is a separate choice and needs `whisper-cli`, a 1.6GB model file, and
`sox` for the microphone.

Choose the voice from the list `say` prints. A name that is not in that list is
refused and nothing is written:

```bash
masc voice-local-setup --base-path "$HOME/masc-workspace" --list-voices
masc voice-local-setup --base-path "$HOME/masc-workspace" --voice "Yuna" \
  --model ~/.cache/whisper/ggml-large-v3-turbo.bin
masc voice-verify --base-path "$HOME/masc-workspace" --agent <name> --audio utterance.wav
```

`voice-verify` synthesizes one sentence and transcribes the audio file, and says
`answered` or `refused` with the reason for each endpoint.

In the TUI, open the Keeper's chat (`4 Keepers` → select it → `Enter`; `Ctrl+G` switches Keepers).
Press `?` to view the dynamic keymap help:

| Key | What it does |
|---|---|
| `V` (unfocused) · `Ctrl+B` · `Alt+V` · `F8` · `/voice` | start/stop Push-to-Talk recording; transcribed text lands in the composer draft |
| `Enter` (composer focused) | send the draft to the Keeper |
| `Esc` | blur composer / step back (never quits; press `Ctrl+B` or `V` to cancel active transcription) |

Transcribed speech lands in the focused composer draft so you can review or edit
it before pressing `Enter` to send. With `[voice.stt] send_on_stop = true` it is
sent when the recording ends.

The Keeper answers in text. It speaks only when it calls its voice tool, and the clip
is then attached to the chat line: the dashboard shows it as a player that you
start, and the TUI does not play it. Nothing plays on this computer while
`[voice.local_playback]` is absent.

[VOICE-RUNBOOK.md](VOICE-RUNBOOK.md) has the measured runs behind each step.

For an MCP-only server, use `masc start --base-path "$HOME/masc-workspace"` and follow the [client setup](guides/sign-in.md#mcp-clients).

### Giving a Keeper a browser and a GitHub login

Setup does not ask about these tools. Each one is its own command, listed
below; run it after setup, once a Keeper needs the tool.

- **GitHub.** Use `masc keeper-github set-token --keeper <name>` with a
  credential limited to the repositories and permissions the Keeper needs.
  The command hides terminal input and also accepts standard input. A device
  login can revoke an earlier login for the same account. Read the
  [Keeper login guide](KEEPER-IDENTITY-MANUAL.md#github) before adding
  several Keepers to one account.
- **Web search.** `masc web-search-setup --base-path <workspace>`
  writes nothing. It prints each provider's state, the search order a call would
  use now, and the variable to export for a provider that has no key. A key is
  never created or stored: the server reads it from its own environment. The
  server `masc setup` starts gets this terminal's environment, and a server
  that is already running keeps the one it has. After exporting a key where the
  server starts, run the command again. `masc web-search-setup --searxng-url
  <url>` is a different run: it writes `[web_search]` into `runtime.toml`.
  The next two entries are such writes.
- **z.ai web search.** The server reads `ZAI_API_KEY` from its environment, and
  the GLM models read the same variable.
  `masc web-search-setup --provider-order zai,searxng` sets
  `web_search.provider_order` and replaces an order set there. A search then
  tries z.ai first, SearXNG next, and no other provider. Each search spends the
  search allowance of that GLM Coding Plan. The key is not stored: the server
  reads it from its environment.
- **SearXNG.** `masc web-search-setup --searxng-url <url>` saves the base URL
  of an instance that serves JSON searches, and `--check-searxng` checks the
  saved address with an HTTP search. SearXNG uses no API key. To start a local
  instance in Docker, see the paragraph after the commands and the
  [local Docker actions](ENV-CONTRACT.md#4-websearch-provider-selection-boot_static-seed-request-time-read).

  With its address saved, SearXNG is tried before the providers that need a
  key. If `web_search.provider_order` is set, only the providers named there are
  tried, in that order.

- **ego lite.** `masc browser-lane-setup --mode ego` uses the browser saved in
  `[browser.live.ego]` or discovers `ego-browser` for a new connection.
  It writes the browser and no Space. Declare the Space the browser Add-on
  serves as the `[browser.live.ego.space]` table in `runtime.toml`, with the
  Profile it lives in (`name` and `profile`), or `agent_space_id` for an existing
  agent Space, or `operator_space_id` for a Space you made, which the Keeper claims
  when asked. The Add-on does not start until one is declared. The Keeper sees only the
  tabs in that space, and clicks and types only on the pages it opened there.
  Those pages share the cookies of your ego lite profile, so the Keeper reads and
  acts as you on the sites you are logged in to. The server reads the table when it starts, so a server that is
  already running needs a restart, and the command says so.

- **masc's own browser.** `masc browser-lane-setup --mode masc` connects a Chromium
  that MASC starts itself. Where both are connected, a Keeper uses this one first and
  ego lite when it has no connection. Its program, `masc-browser`, is installed beside masc and needs
  Node.js 22.18 or newer and Google Chrome or Chromium. The command writes
  `[browser.live.masc]` with a Space of its own, so nothing else is to be declared.
  The browser has its own profile. Sign in to a site once with
  `masc-browser login <url>`, which opens that profile in an ordinary window, and
  quit that Chrome afterwards. On macOS it goes on after its window is closed, so
  press Cmd+Q with that window in front. The sign-in is over when the `login` command
  ends. What a Keeper does there is done by your account, and
  the site sees an ordinary Chrome. On a machine without a screen its user agent still
  says `HeadlessChrome`. A site whose terms forbid automation can restrict
  the account. A profile is open in one browser at a time: while
  the Keepers' browser runs, `login` refuses. Run
  `masc-browser quit && masc-browser login <url>` then, and again if a Keeper started
  the browser in between. The next browser command after the sign-in starts it again
  with its pages. It does not start before `login` ends, so sign in while the Keepers
  need no browser. A window that a Keeper works in
  has an orange border, an orange disc where the Keeper's mouse is, and the Keeper's
  name at its tab. The browser goes on when the
  MASC server ends. An installed update reaches it at the next browser command, once
  no script runs in it and no person has one of its windows. A page that a Keeper
  left open for a person counts as one; `masc-browser quit` makes it so at once.
  A paste goes through the clipboard when the browser has a window. On macOS that is
  your clipboard, and what was in it is put back afterwards, unless you copied
  something meanwhile. On Linux it is the clipboard of that screen, and what was
  pasted stays in it.

```bash
# ego lite: a task space in your ego lite
masc browser-lane-setup --mode ego --base-path "$HOME/masc-workspace"
# masc's own browser
masc browser-lane-setup --mode masc --base-path "$HOME/masc-workspace"
# Web search: which providers have a key (writes nothing)
masc web-search-setup --base-path "$HOME/masc-workspace"
# z.ai: search with z.ai alone (reads ZAI_API_KEY from the server's environment)
masc web-search-setup --provider-order zai --base-path "$HOME/masc-workspace"
# Connect and check an existing SearXNG endpoint
masc web-search-setup --searxng-url https://search.example.com --base-path "$HOME/masc-workspace"
masc web-search-setup --check-searxng --base-path "$HOME/masc-workspace"
# Enter a dedicated token at the hidden prompt, then check both identities
masc keeper-github set-token --keeper builder --base-path "$HOME/masc-workspace"
masc keeper-github status --keeper builder --base-path "$HOME/masc-workspace"
```

Pass the workspace server's `--port` to `web-search-setup` if you selected a
different MASC HTTP port. If MASC uses the suggested SearXNG port, supply a
separate address with `web-search-setup --searxng-url`. To provision through
Docker, run `masc prerequisite-actions searxng --base-path <workspace>`, then
repeat the command with `--execute` and an offered action's `id`.

## Images and the Linux/microVM boundary

Choose the Keeper's execution profile before preparing its runtime. See
[Choose a Keeper sandbox](KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox) for Linux,
macOS, and operator-managed hosts.

The install script neither downloads nor builds a sandbox image.
`masc sandbox-image` embeds the **recipe** for the general image, and the
first build needs network access to fetch the Debian base image and packages.

| Execution environment | Preparation | Verification scope |
|---|---|---|
| Linux + Docker Engine or macOS + Docker Desktop | Start the Linux Docker daemon, then run `masc sandbox-image` | Server install and image creation/tool execution are checked separately |
| Apple Silicon + Apple Container | macOS 26+ and `container` installed, then a build naming the runtime below. See [Apple's requirements](https://github.com/apple/container#requirements). | Check image preparation and guest startup on this backend |
| Linux + Firecracker | [Prepare KVM, install the launcher and import a kernel and ext4 root](guides/FIRECRACKER.md). Set `microvm_backend = "firecracker"`. | Use `none` for a closed guest or `policy` for the Keeper’s allowlisted CONNECT proxy over vsock. Only `inherit` needs a dedicated TAP. |
| Linux + nerdctl/Kata | containerd/nerdctl/Kata with virtualization support, an explicit backend, and an image created in that store | Work volume created idempotently and confirmed with inspect; real Kata verification needed, policy networking not supported |
| remote SSH | A Linux machine, VM, or container with SSH, a shim, and tools. See the [SSH endpoint runbook](operations/ssh-endpoints-runbook.md). | Verify tool execution over SSH on that endpoint. |

```bash
# image store for Docker Keepers
masc sandbox-image

# separate image store for Apple Container Keepers
masc sandbox-image --runtime apple_container

# separate image store for nerdctl/Kata Keepers
masc sandbox-image --runtime nerdctl_kata
```

Apple Container builds in a VM of its own. The build gives that VM the nameserver
Keeper VMs get: `microvm_dns` under `[sandbox]` in the workspace's `runtime.toml`,
else this Mac's first resolver. Name the workspace with `--base-path` when it is
neither the current folder nor the recorded default. When there is no address a VM
can reach, the command builds nothing and says which setting to fill in.

Firecracker uses an imported kernel and root disk. Run `masc-firecracker image import` and `masc sandbox-image promote --runtime firecracker` before setup as described in the [Firecracker guide](guides/FIRECRACKER.md).

Each container build gets its own tag, `masc-sandbox-base:<UTC minute>-<input hash>`,
and the command prints it. A tag already in the store is refused rather than
rebuilt, so a build never changes under a tag. A Keeper does not name the tag:
its `sandbox_image` is an image name the binary ships (`base`, `ocaml`, from
`config/sandbox-images.toml`), and this host's builds for those names are in
`<base-path>/.masc/config/sandbox-image-builds.toml`.
`masc sandbox-image promote <name> <tag>`, with the same `--runtime`, makes a
build the one that name starts from on the next turn. It records a tag only
when that store holds it, and the catalog keeps one tag per name and store.
To go back, promote an earlier tag the store still has.
`masc setup` builds `base` and promotes it when the catalog has no `base`
build for the store it sets up. Recipes other than `base` live under
`sandbox-images/` in a checkout: `masc sandbox-image --recipe ocaml --source .`.

For `nerdctl_kata` on Linux, prepare containerd, nerdctl, and a Kata shim for
`io.containerd.kata.v2`. Check virtualization support on the machine that
will run the guest. See the [Kata installation guide](https://github.com/kata-containers/kata-containers/blob/main/docs/installation.md)
and [Kata with containerd](https://github.com/kata-containers/kata-containers/blob/main/docs/how-to/containerd-kata.md).

Set `KATA_IMAGE_TAG` to the image reference printed by the build and promote it
as `base` in the server workspace's catalog. Configure the server's model and
start the local server for that workspace. For `keeper-create`, `--base-path`
locates the workspace's local-operator Admin credential
(`<base_path>/.masc/auth/local-operator.{session,key}`), and `--host` and
`--port` select the local loopback server (`127.0.0.1`, `localhost`, or `::1`).
The server saves the selected backend in the Keeper TOML. The command starts a
new Keeper at once. With the name of an existing Keeper it changes that Keeper's
settings, including its sandbox and network mode. Add `--create-only` to refuse
such a name.

```bash
masc sandbox-image promote --base-path "$HOME/masc-workspace" \
  --runtime nerdctl_kata base "$KATA_IMAGE_TAG"

masc keeper-create --base-path "$HOME/masc-workspace" \
  --host 127.0.0.1 --port 8935 \
  --name linux-worker \
  --sandbox-profile microvm --microvm-backend nerdctl_kata \
  --sandbox-image base \
  --network-mode none --activation-mode manual \
  --instructions "Carry out the assigned task and report the execution results and evidence."
```

`--microvm-backend` is valid only with `microvm`. Omitting it keeps the
existing backend, and a new Linux Keeper has no host default, so it has to be
named. Given together with `--edit`, it is refused as a conflict, like the
other declaration flags.

Changing `--runtime` alone installs no hypervisor or daemon. Building directly
with `--runtime nerdctl_kata` also needs
[nerdctl's BuildKit setup](https://github.com/containerd/nerdctl/blob/main/docs/build.md).
Having only containerd and Kata running does not mean the image build is
ready. An image in the Docker store is not copied to the Apple
Container/nerdctl store automatically. On Linux, nerdctl/Kata creates a
persistent named volume in that runtime and confirms its name and mountpoint
with inspect. Recreating the guest attaches the same volume. This store is a
managed directory on the host and differs from Apple's guest ext4 disk.
`[sandbox] microvm_work_volume_size` in runtime.toml is not enforced by nerdctl, and the
space actually available follows the host filesystem. This difference is
shown in the boot log. Host descriptor characteristics measured on Apple are
not guaranteed to be the same on Linux. With `nerdctl_kata`, use
`network_mode = "none"` or `"inherit"`. When `network_mode = "inherit"` is
used on a host whose `/etc/resolv.conf` only lists loopback, link-local, or
unspecified resolvers, set `microvm_dns` under `[sandbox]` in `runtime.toml`
to an upstream DNS server the guest can reach.
For per-Keeper destination allowlists, use the Apple Container backend. See
the [egress policy runbook](operations/egress-policy-runbook.md#availability).
For Microsandbox boot status and volume differences, see the
[microVM runbook](MICROVM-REMOTE-RUNBOOK.md#백엔드별-부팅과-작업-볼륨-계약).

`base` contains bash, CA certificates, curl, findutils, gh,
git, less, procps, Python 3, ripgrep, and Universal Ctags. **Node, pnpm, OCaml, compilers, an
SSH client, and model CLIs are not included.** To build and test a project,
build an image with the toolchain it needs, promote it under a catalog name,
and name that in the Keeper's `sandbox_image`. The repository's
`sandbox-images/ocaml/Dockerfile` is a separate
image for MASC development, not part of a regular install.

## Initial prompts, skills, and Keepers

The default installation prepares **no Keeper** and the built-in skills
`browser-lanes`,
`diagram-in-chat`, `evidence-review`, `frontend-change`, `html-artifact-design`,
`lane-addon-author`, `observe-act-verify`, `root-cause-first`, `skill-authoring`,
`slack-keeper`, and `verify-before-claiming-done`.
Configure a model and a sandbox, then create the first Keeper on the Patchbay.

Task and Goal verification agents can also read the instruction Skills
published in the workspace through `keeper_skill`. The default
`evidence-review` walks through comparing the contract, the execution log,
and the revision. A Skill supplies a way to look things up; it grants no new
tool and no execution permission. With no Skill installed, verification
continues with the existing evidence lookups.

For prompts, there are only three places to tell apart.

| What you want to change | Where to edit |
|---|---|
| How this world works, the same for every Keeper | `keeper` in the prompt editor |
| What this world values | `keeper.worldview` in the prompt editor |
| One Keeper's role | `instructions` in `.masc/config/keepers/<name>.toml` |
| The detailed procedure for one tool | That skill |

The shared body is [config/prompts/keeper.md](../config/prompts/keeper.md).
Open `keeper` in the prompt editor, edit the draft, then press
**오버라이드 적용** (apply override). The override changes only the shared
behaviour guidance; it does not change an individual Keeper's role
instructions or answer language.

Everything under `###` in `config/prompts/keeper.md` is a slot the runtime
renders when it is needed. It does not put all of these slots into every
turn. Write the shared behaviour rules once
in the body, and put only the assigned duties in the role instructions.

The installed `.masc/config/prompts/` is the distributed copy. The server
aligns it with the embedded copy at start, so do not edit it directly. What
you save in the editor is kept in `.masc/prompt_overrides.json` and applied
to the prompts composed from then on. A valid override takes precedence over
the distributed copy even after an upgrade, so to use the new default
guidance, clear the override. A slot override such as `keeper.identity` is a separate entry too.

Use presets to save and restore the roles, prompts, and model assignments of
several Keepers together. `constitution.xml` is a development contract, not a
Keeper's system prompt.

`browser-lanes` holds the procedures for connecting to, navigating,
controlling, and verifying a browser. It does not install a browser or
authentication. An existing skill package is not overwritten,
so on upgrade compare your changes with the new guidance and merge them in.
Before a first browser task, read the browser-lanes skill and confirm a
connection that supports the requested work. Keep the lane returned in
browserSelection, and the live connection's clientId and tabId, on subsequent
calls. When a refusal such as browser_binding_required occurs, inspect that
response and the original connection receipt, then follow the skill's
matching recovery procedure. Do not repeat the same call without confirming
the cause.

Choosing `--team classic` adds the following four Keeper TOMLs.

| Keeper | Role in its own instructions |
|---|---|
| `tech_lead` | Breaks down requirements, distributes roles, reviews diffs/evidence |
| `backend` | Backend implementation and verification |
| `frontend` | Frontend implementation and verification |
| `qa` | Tests and verification against the requirements |

This preset uses `activation_mode="autonomous"`, `sandbox_profile="docker"`,
and `network_mode="inherit"`, and follows the default model. Role instructions
do not install compilers, credentials, or additional skill packages.

The skill search path is declared by `[[skills.sources]]` in `runtime.toml`.
The default order is `<base-path>/.masc/skills`, `<base-path>/.agents/skills`,
`<user-home>/.masc/skills`, `<user-home>/.agents/skills`.
Even when the install is empty, **user skills that already exist can be found**.
Each skill consists of `<name>/SKILL.md` and the resources it needs, and the
selection is stated with `--skill` or `--no-skills` when the Keeper is
created. Not every skill installed for Codex/Claude is copied to MASC
automatically.

By default a Keeper can find Skills with `keeper_capability_search` and read
one by exact name with `keeper_skill`. No catalog rows are sent up front.
A profile without search receives the selected names instead.

Set `available-list = "deferred"` under `[skills]` in `runtime.toml` to switch
an existing explicit list to this default. Put it above any source and
marketplace tables. Use `"names"` or `"names-and-descriptions"` to send those
rows with the conversation. A client that resumes its session receives them
again only after they change or the session is compacted. See [Skill selection and discovery](SKILLS.md).

## Upgrade and recovery

To go from `v0.95.1` to `v0.96.0`, follow
[the ordered upgrade guide (Korean)](guides/upgrade-0.95-to-0.96.ko.md).
For the step from `v0.96.0` to `v0.97.0`, see
[its guide (Korean)](guides/upgrade-0.96-to-0.97.ko.md).
For the step from `v0.97.0` to `v0.98.0`, see
[its guide (Korean)](guides/upgrade-0.97-to-0.98.ko.md). Back up the workspace
state before that step: `v0.97.0` cannot start on some records that `v0.98.0`
writes.

Before upgrading to a build that reads `[system_one]`, check the
[decision settings](#moving-decision-settings-to-system-one) in
`<base-path>/.masc/config/runtime.toml`.

**Check external clients before switching servers.** A missing monthly
measurement can invalidate an entire GraphQL response. If the new server
exposes `KeeperEfficiencyFleet.rates` and `KeeperEfficiencyRow.toolTiming`,
prepare the clients of `Query.keeperEfficiency` first.

<details>
<summary>Transition for apps, saved queries and monitoring scripts</summary>

1. First move existing clients to a query that works on **both** servers.
   Keep the fields they need, for example
   `{ keeperEfficiency { month fleet { turnsTotal } keepers { keeper turns calls } } }`.
   Remove `keepers.toolMs` and the five direct `fleet` rates listed below
   from this query. If a client still needs these values from the old server,
   request them separately. Check for GraphQL errors before using the result.
2. Upgrade the server and start its matching TUI. A query for a new field
   will fail validation against an older server. Once all serving instances
   provide the new fields, deploy the query below, including its saved query
   ID where applicable. Before rolling back the server, switch clients back
   to the common query and stop the newer TUI.
3. Verify a month without turns and a month with missing durations. Missing
   rates and `totalMs` can be null. Keep the other values and show missing
   data separately from a measured zero. `subtotalMs` covers measured calls
   only.

```graphql
query KeeperMonthlyMeasurements {
  keeperEfficiency {
    month
    toolRowsRejected
    costRowsConflicting
    fleet {
      turnsTotal
      rates {
        callsPerTurn
        toolSPerTurn
        inputTokensPerTurn
        outputTokensPerTurn
        costUsdPerTurn
      }
    }
    keepers {
      keeper
      turns
      calls
      costSubtotalUsd
      costComplete
      rawOnlyTurns
      manualRows
      inputTokensComplete
      outputTokensComplete
      toolTiming { rowsComplete measured missing invalid overflowed subtotalMs totalMs }
    }
  }
}
```

Enable these fields only on servers that expose them. `rawOnlyTurns`
counts turns with raw observations but no resolved usage row for that
Keeper, UTC day and turn number. `manualRows` counts manual entries that
have no turn number. Either can make a spend rate unavailable even if
the month has turns. Read the token completeness flags with the subtotals.
Show `costSubtotalUsd` as partial when `costComplete` is false. The subtotal
is null when no valid price was reported or the sum overflowed. A reported
zero remains visible.

`costRowsConflicting` counts decoded automatic rows excluded because the
same settlement key appeared more than once within the visible UTC month.
Investigate the original ledger before reconciling the subtotal.

**An old query can lose the entire response data.** The direct rates and
`toolMs` still have type `Float!`. A zero denominator or incomplete
observations can make a requested required value unavailable. Its error
propagates through the required fleet or Keeper list and the required
`keeperEfficiency` to the root. Even other Keeper rows and sibling fields in
the same operation can be lost. Keeping the old fields alongside the new
ones in a single query still exposes it to this failure.

</details>

Download the `install.sh` attached to the release again, then run it with the
same prefix/base path as before.

```bash
bash ~/masc-install.sh --version "$TAG" \
  --base-path "$HOME/masc-workspace" --force --no-wizard
```

Replacing an existing binary with a different release requires `--force`.
Without it, the installer proceeds only when the existing managed release
pointer's executable matches the requested release's checksum. A version
string alone cannot identify the file.
The installer and bundle helper must both support no-replace publication;
older release helpers that lack this option stop without publishing. After
checking the destination, `--force` explicitly permits replacement.

From 0.34.0, `--force` updates the binaries and preserves the existing
runtime configuration, model choice, and Keeper files. In a workspace that
already has the required runtime configuration, it only adds new embedded skills
and leaves the existing configuration and any optional configuration files
the user deleted as they are. In a new install or a workspace without the
required configuration, it seeds the defaults. Add `--reset-config` only when
the goal is to reset the configuration. That option overwrites the seeded
configuration and the selected team files, so keep a separate copy of your
configuration before using it.

The server/dashboard and the companion executables in the prefix are restored
to their previous state when an install fails. The workspace's guest shim is
replaced only once the new server is committed, so a failed install leaves the
old one in place. Configuration you explicitly reset is not part of this prefix
transaction.

**Check a proposed runtime configuration before stopping the server.**
An SSH Keeper can read the entire file again to resolve an endpoint.
If the new format is incompatible with the running version, edit a private
copy of the complete file. Use the incoming build's
`masc-deployment-preflight-helper` if it offers `preview-runtime-config`.
Run it in the environment of the replacement server. Here `HELPER` is
that executable, `BASE` is the existing workspace root and `CANDIDATE`
is the regular file you edited. Relative file names start in your current
directory.

```sh
"$HELPER" preview-runtime-config --base-path "$BASE" "$CANDIDATE"
```

The preview checks the copy with the workspace's account access and
retired settings checks. It leaves both files and the server alone.
A configuration awaiting its first model can pass and open setup without
running Keepers. Check that message before proceeding.

For an incompatible change, let active work finish and prevent the
supervisor from restarting the old version. Stop it and confirm that
it released the workspace. Carry over any intervening edits and check
the copy again if it changed. Keep the old file private for rollback.
Replace the file while stopped and run the normal deployment checks on
the actual workspace. Restore the matching configuration before starting
an older version.

Some releases change a state file's contract instead of converting the old
file. The `Fresh state required` entries in `CHANGELOG.md` list those files.
Delete or rewrite them before the new server starts. Otherwise the boot log
reports the file as undecodable, and the surface that reads it (Keeper
profiles, Goals) stays empty or returns that error until you do.

If a Lane Add-on sends `route_guard` in an exact-output request, update the
Add-on to omit that field before upgrading. One such request causes the server
to reject the entire list. For requests already stored on disk, stop the
server, back up the workspace and run the new release's preflight helper with
`validate-stores --base-path <base-path>`.

If `lane-addon exact requests` reports a refusal for `route_guard`,
[review the files](guides/DURABLE-STORE-HARD-CUT.md#lane-add-on-exact-requests)
named on that record's `fresh state:` line. Removing them discards the request,
its execution proof and its slot observations. Remove only those files and
run `validate-stores` again before starting the new server.

### Moving decision settings to System One

The v0.93.1 and v0.94.0 defaults include `[typesafeai]` and
`workspace_memory_selection_enabled = false` in `runtime.toml` even if
you never configured a decision key. A build with
[System One routes](RUNTIME-TOML-REFERENCE.md#61-choosing-decision-models-with-system_one)
refuses that header. A direct start with the old file opens model setup
without starting Keepers. The new `masc restart` checks for unsupported
tables and switches before stopping the running server. Workspaces waiting
for their first model can still restart into setup. This check cannot protect tools on
the old server once you change the file. Resolving an SSH endpoint reads
the file again and can fail with `remote_ssh_runtime_config_invalid` on
`[system_one]`.

**Prepare a private copy while the old server runs.** In that copy,
rename `[typesafeai]` and its subtables to `[system_one]`. Keep the Board
attention, context review and Skill advice settings and `excluded_keepers`.
Remove `absorb_gate` if present.

Even if you already use `[system_one]`, delete
`workspace_memory_selection_enabled`, including an explicit `false`.
Remove the `workspace_memory_selection` entry from `[system_one.routes]`
if present. Both settings are unsupported. A server list copied from
an earlier default file still selects those servers under `[system_one]`.

- To use an existing model order, remove the entire destination list and
  set `order` to that order's name in `[system_one]`.
- To keep your decision servers, preserve the destinations and key variable
  names. Rename any `[[typesafeai.destinations]]` headers to
  `[[system_one.destinations]]`.
- To remove a shared destination, delete its entry from `destinations`.
  Delete the entire key if the list would be empty. Check
  `[system_one.routes]` for separate job destinations too.
- To use only full Board judgments, set `board_attention = false`.

The build supplies no decision server. With neither `order` nor
`destinations`, only explicit job routes can send.

**Switching to the new build.** Resolve pending Codex and ACP approvals
before replacing the executable. The memory tool definitions change and
these clients cannot resume an approval in its original conversation if
the bound tools have changed. If the running server cannot read the new
table, use this sequence.

1. Before stopping the server, check the private copy with the incoming
   build's `preview-runtime-config` command if its deployment helper offers it.
2. Finish active work and suspend automatic restarts. Stop the old service
   through its supervisor or run `masc stop --base-path <base-path> --port <port>`.
   [Confirm the workspace is free](guides/server-startup-ownership.md#stopping-the-running-server).
   If a process still holds it, leave the live file alone.
3. Compare the live file with the original you copied. Carry any intervening
   edits into the proposed file and repeat the preview if available. Keep
   the old executable and a private backup of its matching configuration.
4. While stopped, replace the live file atomically, preserving permissions.
   Install the new build and run the normal deployment checks against the
   actual workspace. Resolve any configuration errors reported by
   `masc doctor --base-path <base-path>` before starting the server.
5. Start the intended version with the usual workspace and port and restore
   the previous restart policy. Check `/health/ready`, then Keeper counts
   and `system_one.jobs` in `/health?full=1`. For Board decisions, look for
   `answered` on a destination after an eligible event. An idle route has
   no response yet.

**Rolling back.** Suspend automatic restarts again, finish active work,
stop the new server and confirm it has released the workspace. Before
restoring anything, check the [release notes](../CHANGELOG.md) for the
versions involved and the [stored-state compatibility guide](guides/DURABLE-STORE-HARD-CUT.md).
New writes may be unreadable by the old build. Keep writers stopped
until you have resolved any incompatibility. Restore the old executable
and its matching configuration together while stopped. Start that
version, restore the restart policy and check readiness and Keeper counts.

### Earlier upgrade steps

To go from `v0.88.0` to `v0.89.0`, follow
[the ordered upgrade guide (Korean)](guides/upgrade-0.88-to-0.89.ko.md). Some of
its steps work only while the old server is still running.

Before upgrading past `v0.88.0`, remove
`full_health_refresh_timeout_sec` and `full_health_critical_failure_threshold`
from `[maintenance]` in `runtime.toml`. The shipped file carried both. The new
server does not know them and does not boot while they are there.

To go from `v0.89.0` to `v0.90.0`, follow
[the ordered upgrade guide (Korean)](guides/upgrade-0.89-to-0.90.ko.md).

Versions after `v0.89.0` no longer use these keys of `runtime.toml`. The file
`v0.89.0` shipped carried all of them. A server whose file still holds one starts
and logs a warning for each. Delete the lines to stop the warnings.

A settings file exported from `v0.89.0` does not open in the newer dashboard,
because the file format changed. Upgrade the server it came from and export the
file again.

The keys that can be deleted:

- `[bootstrap]`: `listener_retry_interval_sec`
- `[operator]`: `refresh_interval_sec`, `cache_ttl_sec`,
  `cache_stale_grace_factor`, `cache_background_revalidate`
- `[dashboard]`: `execution_timeout_sec`, `execution_trust_timeout_sec`,
  `shell_timeout_sec`, `shell_light_timeout_sec`,
  `shell_prewarm_inner_timeout_sec`, `shell_prewarm_outer_timeout_sec`

`cache_ttl_sec` in `[web_search]` stays.

Versions after `v0.91.0` do not use `crash_persist_drain_interval_sec` in
`[turn]` either. A file that still holds it gives the same warning, and that line
can be deleted too. These versions do not use the folder
`.masc/keepers/<name>/crash-events/` either. It stays on disk, and you can delete
it.

`v0.90.0` refuses a `runtime.toml` that has older model tables, such as `[models]` or
`[runtime.lanes]`, and comes up without Keepers. **Before you install it**, write them
anew with [the guide from 0.89.0 to 0.90.0 (Korean)](guides/upgrade-0.89-to-0.90.ko.md).
The guide has the command that says whether there is anything to write anew, and what
changes in the prompt presets.

Versions after `v0.90.0` refuse `provider` and `fallbacks` in `[web_search]` of
`runtime.toml` and do not boot while they are there. **Before you install one**, follow
[the guide from 0.90.0 to 0.91.0 (Korean)](guides/upgrade-0.90-to-0.91.ko.md).
They also delete, at every start, the evidence files of Add-ons that no record leads
to. If you kept evidence with `masc_lane_evidence` or exported a log, run the command
in the guide's
[section on kept evidence](guides/upgrade-0.90-to-0.91.ko.md#보관한-add-on-증거)
**before the first start**.

Versions after `v0.91.0` refuse some Keeper names, such as `docker` and `base`, names
longer than 64 bytes and names that start with a dot. A Keeper with such a name no
longer runs, and the server does not boot while the folder that records the work sent
to it is still there. **Before you install one**, follow
[the guide from 0.91.0 to 0.92.0 (Korean)](guides/upgrade-0.91-to-0.92.ko.md).

Versions after `v0.92.0` no longer answer some GraphQL fields and HTTP routes. If an
app or a monitoring script outside masc reads them, follow
[the guide from 0.92.0 to 0.93.0 (Korean)](guides/upgrade-0.92-to-0.93.ko.md)
**before you install one**. Install the TUI together with the server.
They also start the official clients in another folder, make a new container for each
Docker Keeper, and sync no repository registered in a Keeper's folder. If a Keeper uses
a Docker, SSH or microVM sandbox or answers through an official client, follow the same
guide **before you install one**.

If you upgrade from `v0.93.0` or earlier to `v0.93.1` or later, also check
[the API changes made in 0.93.1 (Korean)](guides/upgrade-after-0.93.ko.md)
before switching the server. These changes affect memory, Task verification,
shared prompts and Wiki clients.

A running server is not replaced by the install alone. Wind down the work in
progress, restart the server, and check `masc --version`, `/health?full=1`,
and the dashboard again. To go back to an earlier version, use that tag's
install script as well. An earlier version's `--force` may reset the
configuration too, so it needs a configuration backup and
`--no-seed --no-wizard`. Earlier release directories are kept for running
processes and for recovery.

## Release verification

The release candidate workflow builds and checks each supported target and
runs a checksum-verified `file://` install → config seed → installed server
health → dashboard verification. On Linux it runs the same install in a fresh
Ubuntu container without an OCaml development environment as well. It also
confirms that the dynamic loader works by running `--help` on the TUI. On the
Linux native runner it also runs a first-turn
verification: it creates a new Keeper with the installed executables and runs
the tool a local model fixture requested in real Docker. It passes only if
the ToolResult comes back in the next model request and the host files match
the durable checkpoint. Model quality, real API authentication, and long
continuity are not proven by this fixture. The `keeper-create` CLI's
successful exit and its exit on refused authentication are checked separately
as well.

The `Release` workflow publishes the verified candidate assets and
`SHA256SUMS` on an existing version tag when publication is requested.

## Uninstall

Stop the running MASC server and TUI, then use the latest installer
downloaded from the release. The default uninstall deletes only the programs
and the dashboard, and preserves configuration, Keepers, records, and the
Homebrew dependencies. The programs that a source checkout installs into the
same folder (DOS and MSX workers, Pele, AlphaTex) go too, and so do the folders
that Pele and AlphaTex use: `pele`, `alphatex` and `vst-env` in `share/masc`
beside the prefix. PATH lines in your shell startup file stay, and the
uninstaller names the file. masc's own browser goes on running, and its pages and
sign-ins stay in `masc-browser` under `~/Library/Application Support` (macOS) or
`~/.local/share` (Linux): run `masc-browser quit` first, and delete that folder to
forget them.

```bash
bash ~/masc-install.sh --uninstall --dry-run
bash ~/masc-install.sh --uninstall
```

If you gave `--prefix` at install time, give the same value when
uninstalling. Uninstall runs without network, Python, or Homebrew and does
not delete the prefix directory or other files. If an interrupted install
transaction is left behind, it fails with an error asking you to recover that
first.

To remove the data as well, you have to name **the workspace path you
actually installed into**. The example below deletes `.masc` under that
workspace. If you accepted the suggested workspace, that is `--base-path "$HOME/MASC"`.

The same command also deletes what MASC keeps for that workspace in
`~/.config/masc` (`$XDG_CONFIG_HOME/masc` when that is set): its entry as the
default workspace, its install record and authorization store, and the folders
of its Keepers' official clients. Run it as the user, and with the
`XDG_CONFIG_HOME`, that the server ran with. The names of these files come from
the path of the workspace folder, so run the command while the folder still
exists. If you have already deleted it, make an empty folder at the same path
first.

These stay:

- The files of other workspaces.
- An authorization store you placed yourself with
  `masc auth bootstrap --external-store`.
- `.masc-owner` in the workspace folder, whose lock keeps a second server off a
  workspace in use.
- The API keys you saved in setup, in `~/.config/masc/credentials`. The names
  of these files do not say which workspace uses them. If you had no other
  workspace, delete that folder yourself.
- The work volumes of its microVM Keepers, in the container runtime.

```bash
bash ~/masc-install.sh --uninstall --purge-data \
  --base-path "$HOME/masc-workspace" --dry-run
# check what will be deleted, then run without --dry-run
```

A `.masc` or distribution-directory symlink that points elsewhere has only
the link itself deleted. The data behind a linked `.masc` stays, and so do its
install record, authorization store and client folders in `~/.config/masc`; the
command names each of them. While they are there, no new workspace starts in
that folder. If you do not need the data, run the same command once more after
the link is gone. It then deletes them too, and MASC no longer starts on that
data.

If you deleted `.masc` by hand, the install record and the authorization store
are still there, and no new workspace starts in that folder. Remove them with
`masc auth forget --base-path PATH --with-store`.

### Existing workspace needs attention

`masc setup` checks existing Keeper profiles and Goal state before initializing the
workspace, preparing Docker, signing in, or starting a server. If a file cannot
be read with the current schema, setup prints its actual path and decoder error
and stops without rewriting the workspace. A preserved file from an older
release is not proof that the new version can read it.

Choose one of these paths:

- Start separately: choose an unused directory and run
  `bash ~/masc-install.sh --version "$TAG" --base-path "$HOME/masc-new-workspace" --wizard`
  with the verified installer downloaded above. After connecting a model, run
  `masc setup --base-path "$HOME/masc-new-workspace"`. Your original workspace remains available for review.
- Return without changes: stop setup, keep the original files, and review the
  reported paths with the `Fresh state required` entry in `CHANGELOG.md`.
  Existing logs are under the original workspace's `.masc/logs` directory.
  Rerun setup on that workspace only after you have intentionally repaired it.

Setup does not delete old Goal files, restore recovery mirrors, or silently
convert Keeper settings. It does not claim readiness for the stopped workspace.

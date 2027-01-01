# Building from source

[한국어](build-from-source.ko.md)

Install Git, opam, a native C toolchain, Python 3, Node.js 22.18 or later (22.x
or 24.x), Corepack, and the native libraries first:

- Debian/Ubuntu: `jq util-linux pkg-config m4 libgmp-dev libssl-dev libzstd-dev
  libsqlite3-dev libpq-dev libev-dev libffi-dev zlib1g-dev libncurses-dev`.
- macOS (Homebrew): install the Xcode Command Line Tools with
  `xcode-select --install` if needed, then run:

  ```bash
  brew install jq pkg-config gmp libpq openssl@3 zstd
  libpq_prefix="$(brew --prefix libpq)"
  openssl_prefix="$(brew --prefix openssl@3)"
  export PATH="$libpq_prefix/bin:$openssl_prefix/bin:$PATH"
  export PKG_CONFIG_PATH="$openssl_prefix/lib/pkgconfig:$libpq_prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
  export CPATH="$openssl_prefix/include${CPATH:+:$CPATH}"
  export LIBRARY_PATH="$openssl_prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
  export CPPFLAGS="-I$openssl_prefix/include${CPPFLAGS:+ $CPPFLAGS}"
  export LDFLAGS="-L$openssl_prefix/lib${LDFLAGS:+ $LDFLAGS}"
  ```

The dashboard build below is required for browser access from a source checkout.
Coding agents follow [the repository execution protocol](../constitution.xml).

```bash
git clone https://github.com/jeong-sik/masc.git
cd masc
opam init --bare
opam switch create . ocaml-base-compiler.5.5.2 --no-install
eval "$(opam env)"
scripts/opam-pin-external-deps.sh
opam install ./masc.opam --deps-only --locked
opam exec -- dune build bin/main_eio.exe bin/masc_tui.exe
corepack enable
corepack prepare pnpm@12.26.0 --activate
scripts/build-dashboard-if-needed.sh --force
```

`--no-install` prevents opam from solving dependencies before the pin script
registers packages outside opam-repository. The compiler version is pinned in
`dune-project`, and `--locked` uses the exact dependency versions in
`masc.opam.locked`. Dune builds `_build/default/bin/main_eio.exe` (server and
CLI) and `_build/default/bin/masc_tui.exe` (TUI). Because `masc` looks for
`masc-tui` beside itself or on `PATH`, symlink both into `~/.local/bin`:

```bash
mkdir -p ~/.local/bin
ln -sf "$PWD/_build/default/bin/main_eio.exe" ~/.local/bin/masc
ln -sf "$PWD/_build/default/bin/masc_tui.exe" ~/.local/bin/masc-tui
```

Alternatively, `scripts/install-local-build.sh` builds and installs `masc`,
`masc-tui`, the deployment preflight tools, the matching dashboard bundle
(`~/.local/bin/assets/dashboard`), and the Add-on binaries in one step. Run it
in a shell where `eval "$(opam env)"` is active. When `masc.opam.locked`
changes, rerun `opam install ./masc.opam --deps-only --locked` first.

```bash
scripts/install-local-build.sh --base-path "$HOME/MASC"
"$HOME/.local/bin/masc" setup --base-path "$HOME/MASC"
```

On a terminal the installer shows one line for each step, then what was left
undone and what to do next. It names the log that holds everything the steps
printed. `--verbose` prints all of it as it happens, as every run without a
terminal does.

With Docker running, it also builds the image that exports documents and
artifacts to Word, Excel, PDF and other formats, when this build needs a new
one. A server that still runs an older build exports again after
`masc restart`. All installations on a computer share the image; pass
`--no-document-image` to a trial installation beside a running server.
The reserved `.worktrees/deploy` checkout only updates the shared image
when the calling installer explicitly passes that policy. An older installer
that cannot pass the policy leaves the image unchanged.

On a clean `main` in the primary checkout, the installer builds the starting
commit in `.worktrees/deploy`. Pulling new commits during the build leaves its
inputs unchanged. Other branches and checkouts with local edits build in
place. To select a specific commit, use `--from`:

```bash
git fetch origin main && scripts/install-local-build.sh --from origin/main
```

For a new source install, choose Docker in setup. To use Apple Container, first
[build and install the Linux ARM64 guest shim from the same checkout](../MICROVM-REMOTE-RUNBOOK.md#shim-받기).
Routine local installs validate `runtime.toml` but do not scan stored history or
restart a running server. For storage-format changes, run the candidate build's
audit first; see [stored-state deployment checks](DURABLE-STORE-HARD-CUT.md).

Pass `--no-browser-addon` to `install-local-build.sh` to skip building and
configuring the browser Lane Add-on (`masc-native-addon-launcher`,
`masc-browser-addon-worker`, `masc-addon-worker`). See
[Browser Add-on setup](../../addons/browser/README.md).

`./quickstart.sh` seeds a workspace under `~/masc-quickstart`, starts the
server, and writes an MCP bearer token to `.masc/config/mcp-client.env` without
starting any Keepers (`--team classic` seeds a starter team using the default
order).

To rebuild and gracefully restart running source TUI sessions:

```bash
bash scripts/tui-graceful-restart.sh --dry-run
DUNE_ROOT="$PWD" bash scripts/tui-graceful-restart.sh --build --base-path /path/to/your/workspace
```

The script builds before sending `SIGTERM`, verifies the old TUI's
`exit: normal` log, and starts the new binary. Pass extra TUI flags after `--`
(for example `-- --port 8935`). See
[the TUI troubleshooting guide](../TUI-GUIDE.md#troubleshooting).

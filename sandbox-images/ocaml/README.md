# `ocaml` sandbox recipe

`Dockerfile` builds the image Keepers run their tools in for MASC development:
the compiler `masc.opam` pins and MASC's whole dependency set. `inputs` lists
the repository files the recipe copies; they and the Dockerfile's own bytes
make up the image's input hash.

The Dockerfile keeps its comments to one or two lines and the reasons live
here, because the file's size decides whether it builds. Apple's `container`
CLI sends the Dockerfile to its builder in a gRPC header, whose default ceiling
is 16 KiB (apple/container#735). The CLI refuses a file of 16,384 bytes or more
itself; a file somewhat under that still fails, with
`Error: unavailable: "Stream unexpectedly closed."`, before BuildKit starts.
With container CLI 1.3.1 and builder 0.13.1 on 2026-09-28, a copy of this
file cut to 14,829 bytes started and one cut to 15,057 bytes did not (#39447).

## Base image and compiler

`masc.opam` pins `"ocaml" {= "5.5.2"}`. An `ubuntu:24.04` image with
`opam switch create ocaml-system` resolved to the distribution compiler (4.x),
so `opam install --deps-only` for this repository could never succeed there.
The upstream opam image ships a built compiler, which also saves a 20-40
minute compiler build on every rebuild.

The `ocaml-5.5` base tag names a minor release and may carry an older
compiler pin. The recipe removes that pin, sets the switch invariant to
`ocaml-base-compiler.5.5.2`, and installs it before MASC dependencies. This
keeps the switch on `ocaml-base-compiler` and preserves the name "5.5" that
`OPAM_SWITCH_PREFIX` uses.

[OCaml 5.5.2](https://ocaml.org/releases/5.5.2) fixes compiler and runtime
bugs, including atomic-load elimination, pattern matching, and runtime events,
and hardens several standard-library entry points. Images must be rebuilt to
include the new compiler; changing the recipe does not update existing images.

`scripts/check-sandbox-ocaml-version.sh` reads the compiler version out of the
Dockerfile and fails CI when `masc.opam` asks for a different one.

## Everything is baked in

Keeper tool dispatch runs each turn in a fresh `docker run --rm` container with
a `--read-only` rootfs and `--cap-drop=ALL` (`keeper_sandbox_docker.ml`,
`docker_run_argv`), so a Keeper cannot install anything at run time. Whatever
a Keeper needs to build must already be in the image.

`/tmp/keeper-creds` is a volume because masc projects each Keeper's GitHub and
SSH credential bundle there (`keeper_sandbox_runtime_setup.ml`).

## Vendor apt repositories

GitHub CLI comes from its own apt repository. The Ubuntu archive package trails
upstream by months, and Keepers authenticate and drive PRs through `gh`.

Node comes from the nodesource apt repository, with the same keyring and
signed-source shape. Ubuntu 24.04 ships nodejs 18.19, while
`dashboard/package.json` declares `"engines": {"node": "^22.18.0 || ^24.0.0 ||
>=26.0.0"}` and `"packageManager": "pnpm@12.26.0"`. Measured 2026-08-26: pnpm
installed on top of apt's node 18 is on PATH and unusable -- `pnpm --version`
answers "requires at least Node.js v22.13". When updating these packages,
run `node --version` and `pnpm --version` as the Keeper user in the built image
and compare both with `dashboard/package.json`.

## System packages

The -dev packages are the depexts opam reports for this dependency set
(`opam install --deps-only --depext-only --dry-run`): libgmp-dev,
libsqlite3-dev, libssl-dev, pkg-config.
They are installed by apt rather than opam because the opam stage runs as a
non-root user and the container has no package manager access at run time.

libncurses-dev is there because the build stopped without it. Measured
2026-08-26, the opam solve failed with

    Missing dependency: conf-ncurses
    depends on the unavailable system package 'ncurses-dev'

conf-ncurses names the depext `ncurses-dev`, which is not a package on Ubuntu
24.04; the name there is `libncurses-dev`. The image then on disk predated
whatever pulled conf-ncurses into the solve, so the failure only appeared on a
rebuild, as exit 20 out of the opam stage with no other clue.

## Measured tool usage

The command list follows what Keepers actually invoke.

- 35,919 filesystem tool calls (2026-08-20..26) added procps (ps/pgrep/pkill,
  35 uses), lsof (7), fd (2), zsh (3) and trash (39).
- 93,111 Execute records (2026-09-10..24) found commands neither this image nor
  the general one had: file (20 calls from 12 Keepers), ip, ss, nslookup and
  dig (37), python3's yaml module (15), time (8) and xxd (7).
- pip is there so a turn can make a venv inside its workspace. The rootfs stays
  read-only, so nothing lands in the image at run time.
- `gtimeout` and `fd` are symlinks for the names Keepers type.

The Dockerfile explains the omitted commands next to the package list.

`universal-ctags` lists the definitions in a file without building the project
or starting a language server. `base` carries it too. It is the distribution
package, 5.9 on both images. The build stops if `ctags --list-features` has no
`json`: the package can be built without it, and then no program can read the
output without guessing at columns.

## Language servers

`keeper_code_query` asks a language server about a Keeper's code, and the
server runs inside the Keeper's sandbox, one session per question (RFC
keeper-lsp-runs-inside-the-sandbox D1, D2). The image carries the eight servers
that RFC's D8 counted from Keeper `Read`, `Edit` and `Write` calls between
2026-11-16 and 2026-11-30: `ocamllsp`, `marksman`, `pyright-langserver`,
`bash-language-server`, `typescript-language-server`,
`vscode-json-language-server`, `yaml-language-server` and `clangd`. The `base`
image does not: toolchains go into language images (operator decision,
2026-12-01, D8). A `base` Keeper's question ends as `server_unavailable`.

A session runs with an empty environment. Its `PATH` is the guest shim's
`path=`, which is this image's `path` in `config/sandbox-images.toml`, not the
`ENV PATH` in the Dockerfile. Each server has to land in one of those
directories:

- `ocamllsp` comes from opam into the switch's `bin`. It is built by the
  switch's own compiler, which is what lets it read the `.cmt` files a Keeper's
  build writes. It has its own layer after the dependency set. opam solves it
  against the packages already installed; the build log lists any package that
  solve changes.
- The npm servers go into nodesource's global prefix, `/usr`, so their
  commands are in `/usr/bin`. Each starts with `#!/usr/bin/env node`; `node` is
  in `/usr/bin` too. `typescript-language-server` talks to `tsserver` and finds
  the global `typescript` beside it. `typescript` is pinned to 6.0.3 because
  the 7.0 package has no `tsserver` (its `bin` lists only `tsc`, read from the
  registry on 2026-12-03).
- `marksman` is the single binary from its GitHub release, checked against
  the release's sha256 for each architecture. It is a .NET program built
  without invariant globalization, so it loads ICU when it starts; `libicu74`
  is that library. An `ENV` setting cannot stand in for it, because the
  session does not see the image's environment.
- `clangd` is the distribution package. Without `compile_commands.json` or
  `compile_flags.txt` it does not know a project's build flags and answers
  weakly.

Versions are pinned, so a rebuild changes only what the recipe says.
Every server and `node` must be found by a uid with no account, under exactly
the catalog `path`. A server reachable only through the image's `ENV PATH` does
not count.

## Playground

`[sandbox] docker_playground_root` in runtime.toml defaults to `/home/keeper/playground` and
is supplied as a bind mount. The container runs as the host uid/gid
(`--user <uid>:<gid>`), which matches no image account, so the mount point is
created up front and left group/other writable.

## Dependencies

Only the package metadata is copied. The dependency set belongs in the image;
copying sources would pin the image to one commit of the repository a Keeper is
about to clone itself.

The pins are replayed explicitly. The packages under `pin-depends:` in
`masc.opam.locked` are absent from opam-repository, so `--deps-only` alone
fails to solve, and opam does not apply the lock file's `pin-depends:` on its
own here.
`scripts/opam-pin-from-lock.sh` records what was tried and how each option
failed.

`COPY --chown=opam:opam`: COPY writes as root, but this stage runs as `opam`,
so the cleanup at the end of the install step could not remove root-owned
files.

`--with-test` pulls alcotest, qcheck-* and bisect_ppx, which `masc.opam`
declares under `{with-test}`. Without it `dune build @check` fails on every
test stanza: a Keeper that cannot run the suite cannot verify its own change.

## Switch environment

Tool dispatch invokes `bash -c`, which reads neither a login profile nor an
opam environment, so `eval $(opam env)` never runs. Exporting the switch
variables is what makes the installed packages visible: with only the binaries
on PATH, dune runs but every `(libraries yojson ...)` stanza fails with
"Library not found", because dune resolves libraries through
`OPAM_SWITCH_PREFIX`.

The switch name is fixed by the base image tag (`ocaml-5.5` yields switch
"5.5"). The `lib/yojson` check fails the build if that stops holding, instead
of shipping an image whose dune cannot see any library.

`OPAMROOT` is stated rather than discovered. The entrypoint inherited from the
base image is `opam exec --`, and opam looks for its root at `$HOME/.opam` when
nothing says otherwise. masc sets HOME to `/tmp` for every container it starts
(`keeper_sandbox_runtime_setup.ml`, #12036, for a sandbox UID mismatch), so
that lookup finds nothing and the entrypoint exits 50 with "Opam has not been
initialised" before the requested command runs. Turn containers start with
`--rm`, so the Keeper sees "no such object", which names the symptom and not
the cause. Where opam lives is a fact about this image, not about whoever runs
it.

## Permissions

The container runs as the host uid, which matches no account in the image, so
every path it reads has to be world-readable. `/home/opam` ships 0750 and the
switch below it 0755; the parent is what denies, and PATH pointing at
`${OPAM_SWITCH_PREFIX}/bin` does not help when the directory above cannot be
traversed.

Measured 2026-08-26: `docker exec` as the host uid answered "Permission denied"
for `${OPAM_SWITCH_PREFIX}/bin/dune`, and the live fleet showed "OCI runtime
exec failed, exit 127, dune build" five times in 24 hours on the Keepers that
run containers. The fix adds traverse and read only; no write bit, and the
switch stays owned by opam.

The `test -x` after the chmod runs as root, and root traverses a directory
whether or not o+rx is set, so it stays green with the chmod deleted (that was
measured). It still catches the switch moving out from under
`${OPAM_SWITCH_PREFIX}`. Reachability is asked by the final check.

## Final check

The last step runs as a uid that matches no account, because that is what a
Keeper is: masc passes `--user <host uid>:<gid>` and mounts an `/etc/passwd`
that names it "keeper". A root check would prove nothing -- root ignores the
permission bits this is meant to catch; deleting the chmod was tried and a root
check stayed green.

It runs `opam exec` with `HOME=/tmp`, the value masc passes, so it is a Keeper
turn in miniature: if `OPAMROOT` or the chmod stops covering that shape, the
build fails here rather than in a container that vanishes before anyone can
look at it. The version it prints lands in the build log, the cheapest place to
read what shipped.

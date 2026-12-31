# MSX and DOS Add-on state

This guide describes the source candidate. [Image verification run 37834734266](https://github.com/jeong-sik/masc/actions/runs/37834734266)
built MSX and DOS images for amd64 and arm64 at source
`ad4dbc5c896521e771c2700f87f833864aa75e60`. Each native runner verified stdio
discovery, caller-context execution, PNG output, checkpoint saving and restoration
in a replacement worker sharing the same fresh volume. MSX used no game media;
DOS used a generated COM program. This proves the worker/image path, not host
installation reconciliation or actual game play.

Each Dockerfile requires its target-architecture Linux worker executable in the
build context. For isolated local play without Docker or an HTTP server, see the
[native stdio driver](../../scripts/machines/README.md). Actual Sangokushi II/III
play, original game save/load and ending presentation still require local
screen-and-input verification.

## Install a persistent machine

Use a configured installation for a machine you want to resume. Copy the
[MSX declaration](../examples/lane-addons/msx-machine.toml) or
[DOS declaration](../examples/lane-addons/dos-machine.toml) to
`<resolved-config-root>/lane-addons/`, adjusting `manifest_path` to the actual
package location. Prepare the matching image in the Docker engine MASC uses.
Reconciliation applies the declaration; inspect its applied state before making
machine calls. The machine packages need no input source of their own.

Each worker mounts its package read-only at `/addon` and a named Docker volume
at `/state`. Its executable receives `--base-path /state`. Tools, observation
rows and package skills are supplied by that installation. Host machine activity
settings still govern execution and input; storing media does not enable play.

The volume identity includes the canonical host Lane store path, declaration
ID and package ID. Keeping all three preserves the volume across image/revision
replacement. Renaming the declaration ID, changing the package ID or moving the
workspace creates a different state identity. A manual Attach uses its instance
ID instead: a later manual Attach does not resume the earlier volume.

Detach/disable removes the worker, not its named volume. It does not save live
CPU/RAM state automatically. Save a checkpoint and confirm its receipt before
stopping a machine you want to resume. A replacement MSX worker starts
unloaded; restore an explicit checkpoint after it becomes available. A
replacement DOS worker resumes its autosave before its first call when the
machine was still running at that autosave: the mark `autosave.current` sits
beside it. A machine that was ejected, exited or faulted starts unloaded.

## Run a machine as a host process

`addons/dos-machine/lane.host.toml` and `addons/msx-machine/lane.host.toml` run
the same workers without Docker or an image. The server carries both as
`dos-machine-host` and `msx-machine-host`. They keep the package ID
(`dos-machine`, `msx-machine`), so the dashboard and TUI find the machine as
before. The host replaces the `{state_dir}` argument with a private directory
below the Lane store, `native-state/<hash>/state`, and the worker's
`--base-path` points there. The files inside follow the table below with
`/state` read as that directory.

Each worker is also told the host's reply limit. Both manifests of each
machine pass `--max-reply-bytes {max_reply_bytes}`, and the host replaces that
argument with the package's `resources.max_reply_bytes`, in either execution.
An observation carries the sound the machine made since the last one as a WAV
file. When the reply would pass the limit, the worker keeps the newest
samples and the screen still arrives.

Each worker is also told how many named slots it keeps. Both manifests pass
`--max-saved-slots 100` as a literal; no placeholder fills it. A save under a
new name past that many is refused and says how many are kept and how many
must go, and nothing is removed to make room: the caller saves over a kept
name or deletes with `masc_dos_delete` or `masc_msx_delete`. A machine keeps
the names it writes itself: `autosave` and `autosave-prev` on DOS,
`before-disk-change` on MSX. They are not counted, and a caller can list and
restore them but not save over or delete them. So the count is what a delete
can remove. It runs under each worker's lane lock, so two saves in one worker
cannot both take the last place; two workers over one state directory can.

On 2026-12-19 one workspace held 4,119 named DOS checkpoints in 13.0 GB, about
3.2 MB each, so 100 slots hold about 320 MB per DOS workspace.

```toml
# <resolved-config-root>/lane-addons/dos-machine-host.toml
operator_authority = true
id = "dos-machine-host"
enabled = true
run_id = "shared-dos"
package = "dos-machine-host"

[binding]
sources = []
```

- **One build:** the package, the worker and the server come from one commit,
  so the observation format and the worker's arguments cannot drift apart.
  `scripts/install-local-build.sh --machine-workers` installs
  `masc-dos-addon-worker` and `masc-msx-addon-worker` beside the server, then
  writes both packages with `masc carried-addon-setup --host-packages`. A
  later `install-local-build.sh` run that finds either worker beside the
  server builds and replaces both without the option, and writes the
  packages again. `scripts/install.sh` installs no machine worker, so a
  release installed into the same prefix leaves the workers of the earlier
  build beside the new server; run `install-local-build.sh` from the
  server's commit again. A declaration with `package` starts the worker
  only from beside the MASC executable and never reads `PATH`.
  `masc-native-addon-launcher` is looked up beside MASC first, then on
  `PATH`. Restart the server after the install.
- **Switching from `manifest_path`:** change the line to
  `package = "dos-machine-host"` and keep `operator_authority = true`. The
  revision changes, so the worker is replaced once. Its state directory stays:
  it follows the declaration ID and the package ID, and neither changes. A
  declaration whose `manifest_path` leads to a copy of `dos-machine-host` or
  `msx-machine-host` is refused; the container packages are still named by
  `manifest_path`.
- **Operator only:** only the operator saves `operator_authority = true`. A
  host process has no container isolation, no closed network and no CPU, memory
  or PID limits.
- **New installation ID:** a configured installation that already holds
  container state refuses a runtime change under the same ID. Use a new
  declaration ID, as above, and detach the container one. Docker volume
  contents are not moved. The first attach claims an empty entry
  `native-state/<hash>` and writes `owner` beside its `state` directory; an
  entry that holds files and has no `owner` is refused. To keep the media and
  saves, attach the new installation once and disable it. The entry whose
  `owner` names the new declaration ID is the one; the worker's `--base-path`
  names its `state` too. Copy `.masc/msx` or `.masc/dos` from the volume into
  that `state` directory, then enable it again.
- **Cleanup:** Detach and disable stop the worker, not its directory. Nothing
  in the host deletes `native-state`.

## Files inside the volume

| Worker path | Contents |
| --- | --- |
| `/state/.masc/msx/bios/` | BIOS inventory; automatic inventory selection checks `cbios_main_msx2.rom`. Supply the ROM set required by the chosen machine. |
| `/state/.masc/msx/carts/` | Cartridge and floppy images selected by inventory name. |
| `/state/.masc/msx/softwaredb.xml` | Optional: openMSX's software database, which names the mapper of the cartridges it lists. See [MSX cartridges](../operations/msx-carts-runbook.md#which-mapper-a-cartridge-gets). |
| `/state/.masc/msx/saves/<slot>.json` | Named MSX machine checkpoints. |
| `/state/.masc/dos/programs/` | COM/EXE files or game directories; select `boot` for a directory containing multiple programs. |
| `/state/.masc/dos/saves/<program>/` | Files written by the DOS guest, retained separately from whole-machine checkpoints. |
| `/state/.masc/dos/checkpoints/` | DOS machine checkpoints, including autosave slots. |
| `/state/.masc/dos/pads/<program>.toml` | Optional per-inventory pad layout overrides. |

Machine input ledgers also live under the respective `.masc/msx` or `.masc/dos`
directory. Copying only a checkpoint file is not a full state backup. Retain the
whole machine directory when transferring an existing installation.

MSX media are named, not addressed: `cart` and `disk` take a file name from
`carts/` and refuse a path. DOS program names resolve within its `programs`
inventory. No game images are included by these packages.

## Provision or transfer state

1. Let the configured installation create its volume, then set `enabled = false`
   and wait for the applied installation to report detached. Do not write into a
   volume while its machine is active.
2. Identify its Docker volume and inspect `Labels["masc.lane.state.owner"]`.
   Verify the canonical Lane store, configuration ID and package ID. The volume
   name is a digest, not a human-readable installation name. Do not infer
   ownership from a name prefix alone.
3. Mount that verified volume in a temporary helper container and copy the
   staged machine directory to the paths above. For a new installation, create
   the inventory directories and copy only media you intend it to use. For a
   transfer, preserve the original host directory and use a fresh destination;
   do not merge over existing saves or checkpoints.
4. Remove the helper, re-enable the same declaration and inspect applied state.
   For MSX use `masc_msx_meta` with `include_inventory=true`; for DOS use
   `masc_dos_inventory`. Verify the expected media before loading. After restore,
   check the reported program/media and a fresh screen before sending input.

Docker volumes are managed by the Docker engine, including when the host is
macOS. The old host `<base-path>/.masc/msx` and `dos` directories are not bind
mounts of `/state` and are not automatically imported or deleted. Copying them
requires an explicit transfer. Checkpoint readability also depends on the worker
core version; retain the original files until restore and image checks succeed.

For read-only volume discovery:

```sh
docker volume ls --filter label=masc.lane.state.owner
# Set state_volume to the exact selected volume, then inspect its owner label.
docker volume inspect "$state_volume"
```

The host rejects a state volume whose recorded owner does not match. Do not
change owner labels to force a different installation to reuse it. Use a copied
backup and a fresh installation when moving state between owners.

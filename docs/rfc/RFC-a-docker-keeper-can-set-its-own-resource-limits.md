# A Docker Keeper can set its own resource limits

A Keeper that reads a short report and a Keeper that compiles a project
currently get the same Docker limits. To change just one of them an operator
has to change the workspace defaults for both. A microVM Keeper already
selects its own memory and CPU count in its profile.

## Decision

An administrator can set any of these fields in `[keeper]`. Each omitted
field inherits just that setting from `[sandbox]` in the workspace.

| Keeper field | Workspace field | Input |
| --- | --- | --- |
| `docker_memory` | `memory` | A whole number with `m` or `g`, at least 6 MiB |
| `docker_pids_limit` | `pids_limit` | An integer of at least 32 |
| `docker_nofile_limit` | `nofile_limit` | An integer of at least 1024 for both soft and hard limits |
| `docker_tmpfs_size` | `tmpfs_size` | A positive whole number with `m` or `g` |

The two size fields share the guest size syntax. Reject a size that cannot
be represented as a positive number of bytes in Docker. The memory minimum
comes from [Docker's memory option](https://docs.docker.com/engine/containers/resource_constraints/).
The count bounds are the existing MASC workspace floors. Keep the workspace
readers and accepted spellings unchanged.

These settings can increase or reduce an allocation. Administrators remain
responsible for the capacity of the machine. A process limit counts PIDs.
It does not count distinct programs. The file limit applies to each process.
The tmpfs size is a ceiling on writable temporary storage.

## Source of the settings

The Keeper TOML owns the optional values. The administrator configuration
editor uses the same field registry and parser. Removing a field restores
inheritance. Saving another field must never copy a workspace default into
the profile. Runtime JSON does not persist a second set of overrides.
Keep the other sandbox backends independent.

Resolve each dimension when preparing the Docker launch. Apply it to turn
execution, a one-shot read and manual starts. Expose the resolved settings
in the sandbox configuration view. This view describes the next start.
A running turn retains the image and limits in its own launch. Use the
existing [container selection rules](RFC-a-keeper-reuses-the-docker-limits-it-started-with.md).

## Checks

- Load profiles with a single override and with all four. Exercise invalid
  units, integer bounds and a value that would overflow the Docker API.
  Exercise the administrator edit and clear paths.
- Read two profiles in one workspace, one with overrides and one without.
  Compare the effective configuration, executed guest and unchanged defaults.
  Verify that microVM and SSH profiles do not take Docker limits.
- On disposable Linux CI, read the running containers' configuration and the
  cgroup memory and PID limits. Keep the existing cold and warm Read trials.

[OpenClaw documents per-agent Docker options](https://docs.openclaw.ai/tools/multi-agent-sandbox-tools)
for separate sandboxes. MASC's selection also accounts for a different set
of limits within the lifetime of the same Keeper.

# A Keeper reuses the Docker limits it started with

A Keeper can outlive a server process. Reusing a running container after
loading a different `[sandbox]` configuration leaves the next turn subject
to the previous limits. Starting the old container after a stop does the
same thing. A separate manual start currently compares only the network.

## Decision

Resolve the image reference and the effective Docker resource arguments
on the first guest request of a turn. Keep them across working directories
and retries after failed probes. Include memory, the PID limit, both
nofile limits and the writable /tmp mount. Use that same immutable value
to look up the container and to run it. Use the existing setting readers,
including the lower bounds on the two integer settings. Docker parses the
size strings. Two spellings of the same size can select different guests.

- A new turn with the same workspace, Keeper, network, account mount,
  image reference and effective arguments adopts the same Docker name.
  A change produces a different name. The in-flight start is shared by name.
- A running turn keeps its guest. A workspace file lives on the existing
  bind mount. Anything in the guest's private /tmp stays in that guest.
  Never stop another turn's guest to apply a change. Final teardown still
  enumerates all persistent guests by ownership labels.
- A one-shot read always gets a new name. Use the same resource arguments.
- A manual start has its own lifetime. Reuse a running managed container
  with the requested network, image and resource arguments. Keep its name
  unique per creation. Use the Docker label filter for that selection.
  A previously started guest keeps its own lifetime and can still be stopped.

The first start after this change creates a new persistent guest. The old
name does not establish which limits were applied. Both guests can consume
resources until no turn uses the old one; the server then removes it. A
return to an earlier configuration before that reuses its guest. This design describes what MASC requests at creation.
It does not detect changes made directly to a container by a Docker operator
or new image contents behind the same tag.

## Verification

Use a Docker CLI fixture to vary one setting at a time. Check both the
selected guest and the arguments sent to the process. Include equivalent
lower bounds, switching back, an existing turn and workspace contents.
On disposable Linux CI, ask Docker for the configured limits and compare
container IDs across reads. Check cleanup by the same workspace and Keeper.
Do not infer kernel enforcement or host capacity from configuration alone.

## References

- [Docker run options](https://docs.docker.com/reference/cli/docker/container/run/)
- [Docker start](https://docs.docker.com/reference/cli/docker/container/start/)
- [Docker label filters](https://docs.docker.com/reference/cli/docker/container/ls/#label)
- [Docker container inspect](https://docs.docker.com/reference/cli/docker/container/inspect/)

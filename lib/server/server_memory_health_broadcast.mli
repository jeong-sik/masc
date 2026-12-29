(** Tells a workspace's readers which Keeper's memory health row moved.

    A write to a file the row reads arrives through
    {!Keeper_memory_health_input} or {!Keeper_memory_commit_notifications},
    named by its keepers directory. When the directory is this workspace's
    active memory or runtime keepers directory, the Keeper's cached row
    ({!Keeper_memory_health.invalidate_after_write}) is
    emptied first, and then {!Workspace_dataset_event.Memory_health} is announced for
    the Keeper. Health-only changes stop there. A change of the workspace
    inventory under the original config directory is still announced
    as a change of the workspace memory
    ({!Workspace_dataset_event.World_memory}) when the fleet is served from a
    different memory directory. A Keeper memory commit or Curator ledger
    write invalidates the source cache and announces
    {!Workspace_dataset_event.Memory_sources}. A configuration change or
    removal can affect both the sources and the World view and announces both.

    Writers only empty the row and enqueue typed notices. A switch-owned
    worker coalesces repeated notices and performs SSE fanout, which may
    suspend through a client disconnect hook. A change during publication
    remains owed after that publication. *)

val install :
  sw:Eio.Switch.t -> mono_clock:_ Eio.Time.Mono.t ->
  config:Workspace.config -> unit
(** Subscribe for [config]'s workspace until [sw] is released. The fallback
    config and runtime roots are resolved through symlinks once, here.
    An installed table supplies its own memory directory on each notice. One that does not
    exist yet is named under its deepest existing ancestor, resolved, which is
    where its first write puts it. A directory that cannot be resolved for any
    other reason raises. *)

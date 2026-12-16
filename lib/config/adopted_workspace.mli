(** The workspace this process works in.

    An entry point adopts the workspace {!Workspace_root} chose for it. A
    reader that is not handed a workspace reads it here:
    [Env_config_core.base_path], [Host_config.host] and, through them,
    [Config_dir_resolver]. Nothing here reaches the environment, so a child
    process inherits no workspace; it is told one with [--base-path]. *)

val root : unit -> string option
(** The adopted root, trimmed, or [None] when none is adopted or the adopted
    value is blank. Readers normalize it the way they normalize a
    [--base-path] value. *)

val adopt : string -> unit
(** The process works in this root from now on. *)

val with_adopted : string option -> (unit -> 'a) -> 'a
(** [with_adopted root f] runs [f] with [root] adopted, or with no workspace
    adopted when [root] is [None], and puts back whatever was adopted before
    when [f] returns or raises. *)

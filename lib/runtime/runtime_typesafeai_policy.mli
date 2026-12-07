(** The [\[typesafeai\]] table of the loaded runtime.toml, as the lane's
    readers see it. {!Runtime.set_loaded} publishes it on every load; before
    any load, {!current} is that table of the runtime.toml this build carries
    ({!Runtime_toml.shipped_typesafeai}). *)

val current : unit -> Runtime_schema.typesafeai
(** The published policy. Before any load, raises
    {!Env_config_core.Config_error} when the runtime.toml this build carries
    cannot supply the table: the build itself is broken, and nothing at
    runtime can supply it. *)

val publish : Runtime_schema.typesafeai -> unit
(** Replace the published policy. Called by {!Runtime.set_loaded}; a test
    that needs a policy without a runtime.toml calls it directly and restores
    what it found. *)

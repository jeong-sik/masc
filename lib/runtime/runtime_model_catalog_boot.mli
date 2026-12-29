(** Runtime_model_catalog_boot — the model catalog a process reads runtime.toml
    against, checked before the read.

    The catalog is the one built into the binary. The server and every
    standalone executable (probes, preflight, harnesses, [masc] subcommands)
    check here that it loaded, so a runtime.toml is never judged without it. *)

val select_standalone : unit -> (Llm_provider.Catalog_snapshot.t, string) result
(** The published catalog. An [Error] says the built-in catalog did not load. *)

val init_standalone : config_path:string -> (unit, string) result
(** Check the catalog, then come up on the file as the server does
    ({!Runtime.init_default_degraded_report}): a probe measures what the server
    would get. The log names what is gone past. *)

val load_standalone_config_observation :
  runtime_config_path:string -> (Runtime_config_projection.config_observation, string) result
(** Check the catalog, then read one immutable observation of
    [runtime_config_path] for {!Runtime.init_default_degraded_observation}
    and the sibling readers of the same bytes. *)

val load_standalone_as_server :
  config_path:string -> (Runtime_config_load.as_server, string) result
(** Check the catalog, then {!Runtime_config_load.load_as_server}. Activates
    nothing. The error is the diagnostic text of the load failure. *)

val check_replacement : config_path:string -> (unit, string) result
(** Before replacing a running server, refuse a file the new build would
    have to discard at boot. A new workspace with no file or no model yet
    can still open setup. No settings are activated or written. *)

(** Runtime_model_catalog_boot — the model catalog a process reads runtime.toml
    against, checked before the read.

    The catalog is the one built into the binary. The server and every
    standalone executable (probes, preflight, harnesses, [masc] subcommands)
    check here that it loaded, so a runtime.toml is never judged without it. *)

val select_standalone : unit -> (Llm_provider.Catalog_snapshot.t, string) result
(** The published catalog. An [Error] says the built-in catalog did not load. *)

(** Which check the runtime table passes before it becomes the active one. *)
type standalone_gate =
  | Routing_only
      (** {!Runtime.init_default}: routing validation, no catalog-membership
          gate. *)
  | Catalog_required
      (** {!Runtime.init_default_strict}: a binding whose model the catalog
          does not carry, and which declares no capabilities, is refused. *)

val init_standalone :
  gate:standalone_gate -> config_path:string -> (unit, string) result
(** Check the catalog, then load [config_path] as the active runtime table. *)

val load_standalone_config_observation :
  runtime_config_path:string -> (Runtime.config_observation, string) result
(** Check the catalog, then read one immutable observation of
    [runtime_config_path] for {!Runtime.init_default_degraded_observation}
    and the sibling readers of the same bytes. *)

val load_standalone_list :
  config_path:string
  -> ( Runtime_instance.t list
       * Runtime_instance.t
       * (string * string) list
       * Runtime_schema.media_overrides
       * Runtime_lane.t list
     , string )
     result
(** Check the catalog, then {!Runtime.load_list}. Activates nothing. The
    error is the diagnostic text of the load failure. *)

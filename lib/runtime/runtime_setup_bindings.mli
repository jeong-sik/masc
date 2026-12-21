(** Setup works on declarations, before account, executable or endpoint checks. *)

val filter_map :
  Runtime_schema.config ->
  (Runtime_schema.binding -> Runtime_schema.provider -> Runtime_schema.model_spec ->
   context:(int * Runtime_context_laws.source) option ->
   choice:Runtime_setup_spec.choice option -> 'a option) ->
  'a list
(** Enabled, resolved bindings in declaration order. The context and setup
    choice have the same owner for inventory and installed model suggestions. *)

val acp_wire_model : Runtime_schema.model_spec -> string option
(** The runtime's explicit model selection, absent for the client's default. *)

val acp_model_rows :
  client:Runtime_official_cli_install.client -> Runtime_schema.config -> Yojson.Safe.t

val installed : unit -> (Runtime_schema.config, string) result
(** The binary's own runtime.toml interpreted by the native parser. *)

val installed_acp_model_rows :
  client:Runtime_official_cli_install.client -> (Yojson.Safe.t, string) result

val model_slug : string -> string
(** A named catalog model's key component. Empty if there is no ASCII
    letter or digit. Different API names can have the same component. *)

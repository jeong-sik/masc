(** Layer 3 of the Runtime TOML parser: the binding tables of each provider
    and the model sets that generate bindings. It also refuses the obsolete
    top-level namespaces. *)

open Runtime_toml_base

val reject_obsolete_top_level_namespaces :
  Otoml.t -> (unit, parse_error list) result

val is_toml_table : Otoml.t -> bool

val provider_only_key : string
val provider_ignore_key : string
(** Which hosts behind a router may answer. *)

val parse_binding_row :
  path:string -> table_key:string option -> string -> string -> Otoml.t ->
  (Runtime_schema.binding list, parse_error list) result
(** {!parse_binding_fields} for a table that stands at [path]. *)

val parse_effort_string :
  path:string -> key:string -> string ->
  (Llm_provider.Reasoning_effort.t, parse_error list) result

val parse_binding_fields :
  table_key:string option -> string -> string -> Otoml.t ->
  (Runtime_schema.binding list, parse_error list) result
(** Read one explicit binding table, including the bindings it expands into. *)

val parse_model_sets :
  declared_models:string list ->
  Otoml.t ->
  ((string * string list) list, parse_error list) result
(** Each [model_sets.<name>] with the model ids it lists, an entry with
    [efforts] spelled as one id per effort. A listed id outside
    [declared_models] is refused. *)

val parse_bindings :
  declared_models:string list ->
  Otoml.t ->
  (Runtime_schema.binding list, parse_error list) result

val ollama_only_refusals :
  path:string -> Runtime_schema.provider -> Runtime_schema.binding -> parse_error list
(** The [repeat-penalty] and [repeat-last-n] of a binding whose provider speaks
    another wire than Ollama's, each refused under [path]. *)

val parse_antigravity_pool :
  path:string ->
  key:string ->
  string ->
  (Runtime_schema.Antigravity_pool.t, parse_error list) result

val resolve_antigravity_pools :
  shipped:(unit -> (string * Runtime_schema.Antigravity_pool.t) list) ->
  providers:Runtime_schema.provider list ->
  models:Runtime_schema.model_spec list ->
  Runtime_schema.binding list ->
  (Runtime_schema.binding list, parse_error list) result
(** Give each Antigravity binding the pool its model spends. [shipped] is what
    this build knows, by the name the client takes; a pool the workspace states
    wins over it for every binding of that name. A conflicting declaration or a
    declaration on a different driver fails the load. *)

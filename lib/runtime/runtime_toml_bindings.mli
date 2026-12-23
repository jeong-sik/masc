(** Layer 3 of the Runtime TOML parser: what a step of an order sends that its
    model says nothing of. *)

open Runtime_toml_base

val provider_only_key : string
val provider_ignore_key : string
(** Which hosts behind a router may answer. *)

val parse_price :
  path:string -> Runtime_number_key.t -> Otoml.t -> (float option, parse_error list) result
(** A price per million tokens that the table at [path] states. *)

val parse_binding_row :
  path:string ->
  spec:Runtime_schema.model_spec ->
  string ->
  Otoml.t ->
  (Runtime_schema.binding, parse_error list) result
(** A binding of the provider given to the model of [spec], with the values stated
    at [path]. *)

val parse_effort_string :
  path:string -> key:string -> string ->
  (Llm_provider.Reasoning_effort.t, parse_error list) result

val ollama_only_refusals :
  path:string -> Runtime_schema.provider -> Runtime_schema.binding -> parse_error list
(** The [repeat-penalty] and [repeat-last-n] of a binding whose provider speaks
    another wire than Ollama's, each refused under [path]. *)

val parse_antigravity_pool :
  path:string ->
  key:string ->
  string ->
  (Runtime_schema.Antigravity_pool.t, parse_error list) result

val with_antigravity_pools :
  shipped:(unit -> (string * Runtime_schema.Antigravity_pool.t) list) ->
  providers:Runtime_schema.provider list ->
  Runtime_schema.binding list ->
  Runtime_schema.binding list
(** Give each Antigravity binding the pool its model spends. [shipped] is what
    this build knows, by the name the client takes. *)

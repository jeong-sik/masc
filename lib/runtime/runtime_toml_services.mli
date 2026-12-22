(** [\[runtime.services.<service>\]]: the accounts that answer for a service,
    in order, and the models of it the catalog does not describe. *)

open Runtime_toml_base

val services_key : string

val service_path : Runtime_service.t -> string
(** The table of a service, as an error names it. *)

val model_path : Runtime_service.t -> string -> string
(** The table of a model of the service that the catalog does not describe. *)

val tools_support_key : string
val thinking_support_key : string
(** In that table, whether the model takes tools and whether it can reason at
    all. *)

val accounts_key : string
(** The accounts of a service in its table, and of one step in the step. *)

val start_key : string

val start_name : Runtime_lane.order -> string
(** The word {!start_key} writes for where a walk enters the accounts. *)

val unstated_accounts :
  providers:Runtime_schema.provider list -> Runtime_service.t -> Runtime_schema.service_accounts
(** Which accounts answer for a service whose table does not say. *)

val table_segments : Runtime_service.t -> string list
val model_segments : Runtime_service.t -> string -> string list
(** {!service_path} and {!model_path} as the keys of the path. *)

val parse :
  providers:Runtime_schema.provider list ->
  Otoml.t ->
  (Runtime_schema.service list, parse_error list) result
(** Every service an account answers for or a table names, each once.

    One account that is on needs no table. Two do: they may be two servers
    with different models, or a subscription beside an API key, and which
    stands in for which is the operator's to state. *)

val client_name_refusals : providers:Runtime_schema.provider list -> parse_error list
(** The HTTP accounts called as an official client is. A step that names the
    client would never reach one. *)

val account_names :
  path:string ->
  providers:Runtime_schema.provider list ->
  service:Runtime_service.t ->
  Otoml.t ->
  (string list option, parse_error list) result
(** {!accounts_key} of the table at [path]: accounts the file has, each
    answering for [service], none twice. [None] when the key is absent. *)

(** [\[runtime.services.<service>\]]: the accounts that answer for a service,
    in order, and the models of it the catalog does not describe. *)

open Runtime_toml_base

val services_key : string

val accounts_key : string
(** The accounts of a service in its table, and of one step in the step. *)

val start_name : Runtime_lane.order -> string
(** The word [start] writes for where a walk enters the accounts. *)

type t =
  { service : Runtime_schema.service
  ; unstated : string list
    (** The accounts that are on when the file does not say which of them
        answer. [service.accounts] is empty then. *)
  }

val parse :
  providers:Runtime_schema.provider list ->
  Otoml.t ->
  (t list, parse_error list) result
(** Every service an account answers for or a table names, each once.

    One account that is on needs no table. Two do: they may be two servers
    with different models, or a subscription beside an API key, and which
    stands in for which is the operator's to state. *)

val account_names :
  path:string ->
  providers:Runtime_schema.provider list ->
  service:Runtime_service.t ->
  Otoml.t ->
  (string list option, parse_error list) result
(** {!accounts_key} of the table at [path]: accounts the file has, each
    answering for [service], none twice. [None] when the key is absent. *)

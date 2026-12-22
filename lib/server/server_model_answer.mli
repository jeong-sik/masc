(** What a change of the model settings answers (RFC
    models-are-accounts-and-orders, D8 and D10). The routes of the server and
    [masc models] answer the same. *)

type fields = (string * Yojson.Safe.t) list

val saved : warnings:string list -> Runtime.models_edit -> fields
(** The new revision, the changes that take the save back and what it left
    beside the file, with the caller's own [warnings] last. *)

val connected :
  Server_model_connection.wanted ->
  Runtime.models_edit ->
  Server_model_connection.connected list ->
  fields
(** Each account the save made, with the orders, jobs and media seats that call it
    now. *)

val listed : Runtime_model_discovery.model list -> Yojson.Safe.t

val unread : string -> Server_refusal.t
val not_saved : Runtime.models_edit_error -> Server_refusal.t
val not_connected : Server_model_connection.failure -> Server_refusal.t

(** What a change of the model settings answers (RFC
    models-are-accounts-and-orders, D8 and D10). The routes of the server and
    [masc models] answer the same. *)

type fields = (string * Yojson.Safe.t) list

val saved : warnings:string list -> Runtime_models_commit.models_edit -> fields
(** The new revision, the changes that take the save back and what it left
    beside the file: the accounts whose key files are still there
    ([keys_left]), and [warnings] in sentences, with the caller's own last. *)

val connected :
  Server_model_connection.request ->
  Runtime_models_commit.models_edit ->
  Server_model_connection.connected list ->
  fields
(** Each account the save made, with the orders, jobs and media seats that call it
    now. A caller that sent [connection_id] receives it with the revision it edited. *)

val listed : Runtime_model_discovery.model list -> Yojson.Safe.t
(** What a server says of each of its models: the [window], and whether it takes
    tools. [null] is what nobody says. *)

val listed_by_account :
  (Runtime_model_discovery.model * Runtime_model_thinking.t) list -> Yojson.Safe.t
(** {!listed} for the server of an account. It says too whether a model takes
    images, and the [efforts] and [thinking_switch] a save takes in a step that
    calls it there ({!Runtime_model_thinking}). *)

val unread : string -> Server_refusal.t
val revision_conflict : Server_refusal.t
val not_saved : Runtime_models_commit.models_edit_error -> Server_refusal.t
val not_connected : Server_model_connection.failure -> Server_refusal.t

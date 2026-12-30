(** Read the models of a saved account through HTTP or [masc models listed]. *)

type request

val request_of_body : string -> (request, string) result
(** [account] alone, or with both [listing_id] and [expected_revision]. *)

val run :
  base_path:string ->
  request ->
  (Server_model_answer.fields, Server_refusal.t) result
(** Resolve the account from the same read whose revision was checked.
    A mismatch stops before contacting a provider. *)

val confirm : request -> Yojson.Safe.t -> (unit, string) result
(** Check the reply before the CLI prints a successful pinned listing. *)

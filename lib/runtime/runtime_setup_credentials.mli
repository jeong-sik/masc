(** Private API-key storage shared by native setup clients. Secrets and file
    paths must never be included in HTTP receipts or errors. *)
type pending

type error = Invalid_secret | Private_storage_unavailable | Provider_not_http | Configuration_rejected | Configuration_changed
val error_message : error -> string

val save : secret:string -> unit -> (pending, error) result
val reference_path : pending -> string
val retain : pending -> unit
val remove_uncommitted : pending -> unit
(** Removes the key file unless it is retained. The caller has an answer of its
    own to give, so a file that cannot be removed raises nothing: the log says
    why, without the path. *)
val apply_to_provider : runtime_config_path:string -> provider_id:string -> expected_source_revision:string ->
  pending -> (Runtime.config_commit_receipt, error) result
(** Points a declared HTTP provider at the saved key. A CLI provider is refused:
    its client keeps a login or reads a key file of its own. *)

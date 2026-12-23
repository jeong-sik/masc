(** Private API-key storage shared by native setup clients. Secrets and file
    paths must never be included in HTTP receipts or errors. *)
type pending

type error = Invalid_secret | Private_storage_unavailable | Provider_not_http | Configuration_rejected | Configuration_changed | Account_scope_changed
val error_message : error -> string

val accepts_api_key : Runtime_schema.provider -> bool
(** Whether {!apply_to_provider} writes a key for this declared provider: only
    an HTTP provider. It refuses a CLI provider, whose client may still read a
    key file of its own. The setup inventory reads the same answer. *)

val save : secret:string -> unit -> (pending, error) result
val reference_path : pending -> string
val retain : pending -> unit
val remove_uncommitted : pending -> unit
(** Removes the key file unless it is retained. The caller has an answer of its
    own to give, so a file that cannot be removed raises nothing: the log says
    why, without the path. *)
val apply_to_provider : runtime_config_path:string -> provider_id:string -> expected_source_revision:string ->
  ?expected_scope_id:string -> pending ->
  (Runtime.config_commit_receipt, error) result
(** If [expected_scope_id] is supplied, the provider must still use that
    credential location in the configuration read under the edit lock. *)

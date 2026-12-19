(** Private API-key storage shared by native setup clients. Secrets and file
    paths must never be included in HTTP receipts or errors. *)
type pending

type error = Invalid_secret | Private_storage_unavailable | Provider_not_http | Configuration_rejected | Configuration_changed | Account_scope_changed
val error_message : error -> string

val accepts_api_key : Runtime_schema.provider -> bool
(** Whether {!apply_to_provider} writes a key for this declared provider: an
    HTTP provider reads it from [credentials]; a CLI provider signs in through
    its own client and has none. The setup inventory reads the same answer. *)

val save : secret:string -> unit -> (pending, error) result
val reference_path : pending -> string
val retain : pending -> unit
val remove_uncommitted : pending -> unit
val apply_to_provider : runtime_config_path:string -> provider_id:string -> expected_source_revision:string ->
  ?expected_scope_id:string -> pending ->
  (Runtime.config_commit_receipt, error) result
(** If [expected_scope_id] is supplied, the provider must still use that
    credential location in the configuration read under the edit lock. *)

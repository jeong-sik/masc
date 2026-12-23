(** Persist an admitted HTTP override before notifying the existing owner.
    Candle appraisal prompt changes retry rejected payout obligations; the
    workspace curator prompt requests its own refresh. A changed effective
    briefing contract also invalidates the World inventory through its existing
    workspace-memory notification, even without a curator owner. Failed writes
    that leave the effective contract unchanged notify neither worker.
    Notifications only queue work; they do not run a provider. *)
type error = Validation of string | Persistence of string
type applied =
  { message : string
  ; curator_refresh : Server_workspace_memory_curator.refresh option
  }
val apply : base_path:string -> Server_prompt_override_request.t -> (applied, error) result

val set_if_current :
  base_path:string ->
  expected:string option ->
  string ->
  string ->
  (applied option, error) result
(** {!apply} of a value for one key when the saved text is still [expected],
    [None] being no override. [Ok None]: another text is saved, and nothing was
    written. *)

val refresh_json : Server_workspace_memory_curator.refresh option -> Yojson.Safe.t

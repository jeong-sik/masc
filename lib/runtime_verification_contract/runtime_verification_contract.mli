(** Runtime verification evidence shared by the CLI, server and account clients.
    A code carries no credential or diagnostic text. An observed model can be
    an alias of the requested one. The transport must name it. *)

val schema : string

val default_timeout_s : float
(** Default exchange deadline for the CLI, setup and account verification.
    A CLI caller can supply its own deadline. *)

type code =
  | Missing_credential
  | Invalid_credential
  | Unsupported_runtime
  | Tools_not_declared
  | Invalid_configuration
  | Client_not_authenticated
  | Client_not_started
  | Account_not_authorized
  | Rate_limited
  | Quota_exhausted
  | Provider_overloaded
  | Provider_auth_refused
  | Key_refused
  | Provider_unreachable
  | Model_not_found
  | Provider_rejected
  | Timed_out
  | Tool_not_called
  | Tool_result_not_consumed
  | Empty_response
  | Model_unreported

val all_of_code : code list
val code_name : code -> string
val find_code : string -> code option

type status = Verified | Failed | Unavailable

val status : code option -> status
val status_name : status -> string
val exit_code : status -> int

val agrees :
  code option ->
  response:bool ->
  observed_model:string option ->
  tool_called:bool ->
  tool_roundtrip:bool ->
  bool
(** Check the verdict against the evidence that the verifier can publish.
    A provider error can arrive after the readiness tool was called. *)

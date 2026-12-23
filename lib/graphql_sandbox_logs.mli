(** The logs of a Keeper's sandbox instances, and who may read them. *)

type sandbox_logs_reader =
  config:Workspace.config ->
  keeper_name:string ->
  timeout_sec:float ->
  tail:int ->
  (Yojson.Safe.t, Keeper_sandbox_control.sandbox_logs_error) result

val sandbox_logs_reader_ref : sandbox_logs_reader option Atomic.t

type sandbox_logs_state =
  | Sls_available
  | Sls_no_instance
  | Sls_no_local_stream

type sandbox_kata_alignment =
  | Ska_selectors_match
  | Ska_selectors_differ
  | Ska_selectors_unavailable

type sandbox_log_instance =
  { sli_instance_id : string
  ; sli_instance_name : string
  ; sli_running : bool option
  ; sli_stdout : string
  ; sli_stderr : string
  ; sli_error : string option
  }

type sandbox_logs_snapshot =
  { sl_keeper : string
  ; sl_backend : string option
  ; sl_state : sandbox_logs_state
  ; sl_reason : string option
  ; sl_reason_code : string option
  ; sl_kata_alignment : sandbox_kata_alignment option
  ; sl_tail : int
  ; sl_instances : sandbox_log_instance list
  }

type sandbox_logs_failure =
  { slf_keeper : string
  ; slf_message : string
  }

type sandbox_logs_result =
  | Slr_snapshot of sandbox_logs_snapshot
  | Slr_not_found of sandbox_logs_failure
  | Slr_meta_read_failed of sandbox_logs_failure
  | Slr_backend_failed of sandbox_logs_failure

val read_keeper_sandbox_logs : auth:Graphql_keeper_read_access.authorized -> keeper:string -> tail:int option -> (sandbox_logs_result, Gql_field_error.t) result

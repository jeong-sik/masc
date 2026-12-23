(* Every row of the slot-outcome table (RFC librarian-call-only-proposes §7.2)
   through Librarian_slot_visit.classify, which is the table every exact lane
   reads (Exact_lane_slot_visit.classify) with the Librarian's rejection. The
   table is read from
   test/fixtures/librarian_slot_outcome: table.tsv gives one outcome per
   constructor of the types a visit carries, and not-constructors.tsv the
   visit's own cases. A sample
   names the rows its value passes, from a root type to the row that gives
   the outcome. The test fails when those rows are not a chain of the table,
   when classify disagrees with the last one, or when a row has no sample. *)

module Exact = Agent_core.Exact_output
module Http_error = Llm_provider.Http_error
module Stop = Llm_provider.Types
module Oneshot = Masc.Keeper_lane_cli_oneshot
module Client = Masc.Fusion_official_client
module Runtime_codex_turn = Runtime_codex_turn
module Runtime_codex_error = Runtime_codex_error
module Info = Runtime_codex_error.Codex_error_info
module Runtime_claude_error = Runtime_claude_error
module Runtime_acp_error = Runtime_acp_error
module Retry = Llm_provider.Retry
module Visit = Masc.Librarian_slot_visit

let folder = "test/fixtures/librarian_slot_outcome"

type row =
  | Constructor of
      { file : string
      ; type_ : string
      ; constructor : string
      ; case : string
      }
  | Not_constructor of
      { source : string
      ; value : string
      }

let row_text = function
  | Constructor { file; type_; constructor; case } ->
    String.concat " " [ file; type_; constructor; case ]
  | Not_constructor { source; value } -> source ^ ": " ^ value

(* The cells of each line after the header. *)
let cells name =
  let path = Masc_test_deps.source_path (Filename.concat folder name) in
  match String.split_on_char '\n' (Masc_test_deps.read_file path) with
  | [] -> Alcotest.failf "%s is empty" name
  | _header :: lines ->
    List.filter_map
      (fun line -> if String.equal line "" then None else Some (String.split_on_char '\t' line))
      lines

(* Each row of both files with its outcome cell. *)
let table () =
  List.map
    (function
      | [ file; type_; constructor; case; outcome; _why ] ->
        Constructor { file; type_; constructor; case }, outcome
      | line -> Alcotest.failf "table.tsv: a line of %d cells" (List.length line))
    (cells "table.tsv")
  @ List.map
      (function
        | [ source; value; outcome; _why ] -> Not_constructor { source; value }, outcome
        | line -> Alcotest.failf "not-constructors.tsv: a line of %d cells" (List.length line))
      (cells "not-constructors.tsv")

(* An outcome as the table writes it. *)
let outcome_text : Masc.Librarian_slot_outcome.t -> string = function
  | Slot_answered -> "Slot_answered"
  | Unanswered (Refused (Sized Input_too_large)) -> "Refused (Sized Input_too_large)"
  | Unanswered (Refused (Sized Output_over_reserve)) -> "Refused (Sized Output_over_reserve)"
  | Unanswered (Refused (Sized Window_reached)) -> "Refused (Sized Window_reached)"
  | Unanswered (Refused Unsized) -> "Refused Unsized"
  | Unanswered (Silent Not_called) -> "Silent Not_called"
  | Unanswered (Silent Unavailable) -> "Silent Unavailable"
  | Unanswered (Silent Busy) -> "Silent Busy"
  | Unanswered (Silent Overdue) -> "Silent Overdue"
  | Unanswered (Silent Lost) -> "Silent Lost"
  | Unanswered (Silent (Unusable Not_json)) -> "Silent (Unusable Not_json)"
  | Unanswered (Silent (Unusable (Schema_violation _))) -> "Silent (Unusable Schema_violation)"
  | Unanswered (Silent (Unusable Echo_mismatch)) -> "Silent (Unusable Echo_mismatch)"
  | Unanswered (Silent (Unusable Empty_or_partial)) -> "Silent (Unusable Empty_or_partial)"

(* A type of the table: the rows a value of it passes from a root type, and
   the visit that carries such a value. *)
type 'a under =
  { through : row list
  ; file : string
  ; type_ : string
  ; make : 'a -> Visit.t
  }

let root ~file ~type_ make = { through = []; file; type_; make }

(* The type that the [constructor] row of [parent] points at. [wrap] puts a
   value of it under that constructor. *)
let below ?(case = "-") parent constructor ~file ~type_ wrap =
  { through =
      parent.through @ [ Constructor { file = parent.file; type_ = parent.type_; constructor; case } ]
  ; file
  ; type_
  ; make = (fun value -> parent.make (wrap value))
  }

type sample =
  { rows : row list
  ; visit : Visit.t
  }

let at ?(case = "-") under constructor value =
  { rows = under.through @ [ Constructor { file = under.file; type_ = under.type_; constructor; case } ]
  ; visit = under.make value
  }

let plain source value visit = { rows = [ Not_constructor { source; value } ]; visit }

let exact = "exact_output.mli"
let http = "http_client.mli"
let rejection =
  root ~file:exact ~type_:"candidate_rejection_disposition" (fun d ->
    Visit.Unanswered (Http (Rejected_before_dispatch d)))

(* Exact_output declares Input_capacity twice. The constraint names this one. *)
let input_capacity =
  below rejection "Input_capacity" ~file:exact ~type_:"input_capacity_disposition" (fun d ->
    (Exact.Input_capacity d : Exact.candidate_rejection_disposition))

let token_capacity =
  below input_capacity "Token_capacity_rejected" ~file:exact ~type_:"token_capacity_rejection"
    (fun r -> Exact.Token_capacity_rejected r)

let cause =
  root ~file:exact ~type_:"execution_error_cause" (fun c -> Visit.Unanswered (Http (Execution_failed c)))

(* classify reads the refusal, not the status. *)
let refusal =
  below cause "Provider_response_refused" ~file:exact ~type_:"provider_refusal" (fun refusal ->
    Exact.Provider_response_refused { http_status = 0; refusal; retry_after_s = None })

let incomplete =
  below cause "Incomplete_output" ~file:"exact_output_plan.mli" ~type_:"incomplete_stop" (fun stop ->
    Exact.Incomplete_output { stop })

let http_error =
  below cause "Completion_failed" ~file:http ~type_:"http_error" (fun error ->
    Exact.Completion_failed { error; dispatch = Exact.No_generation_dispatch })

(* A deadline is read with whether the request was sent. *)
let http_error_sent =
  below cause "Completion_failed" ~file:http ~type_:"http_error" (fun error ->
    Exact.Completion_failed { error; dispatch = Exact.Generation_dispatch_started })

let timeout_under http_error =
  below http_error "TimeoutError" ~file:http ~type_:"timeout_phase" (fun phase ->
    Http_error.TimeoutError { message = ""; phase })

let timeout = timeout_under http_error
let timeout_sent = timeout_under http_error_sent

let terminal =
  below http_error "ProviderTerminal" ~file:http ~type_:"provider_terminal_kind" (fun kind ->
    Http_error.ProviderTerminal { kind; message = "" })

let failure_kind =
  below http_error "ProviderFailure" ~file:http ~type_:"provider_failure_kind" (fun kind ->
    Http_error.ProviderFailure { kind; message = "" })

let stop_reason =
  below failure_kind "Empty_completion" ~file:"types.mli" ~type_:"stop_reason" (fun stop_reason ->
    Http_error.Empty_completion { stop_reason })

let cli =
  root ~file:"keeper_lane_cli_oneshot.mli" ~type_:"failure" (fun f -> Visit.Unanswered (Cli (Cli_failed f)))

let client =
  below cli "Execution_failed" ~file:"fusion_official_client.mli" ~type_:"failure" (fun cause ->
    Oneshot.Execution_failed { runtime_id = ""; cause })

let codex_file = "runtime_codex_app_server.mli"
let claude_file = "runtime_claude_code.mli"
let codex = below client "Codex_failure" ~file:codex_file ~type_:"error" (fun e -> Client.Codex_failure e)

let codex_info =
  below codex "Turn_failed" ~case:"codex_error_info = Some info" ~file:codex_file
    ~type_:"Codex_error_info.t" (fun info -> Runtime_codex_error.Turn_failed { detail = ""; codex_error_info = Some info; tool_effect_attempted = false; response_emitted = false })

let claude = below client "Claude_failure" ~file:claude_file ~type_:"error" (fun e -> Client.Claude_failure e)

let claude_admission =
  below client "Claude_admission_failure" ~file:claude_file ~type_:"error" (fun e ->
    Client.Claude_admission_failure e)

let acp =
  below client "Acp_failure" ~file:"runtime_acp_client.mli" ~type_:"error" (fun e -> Client.Acp_failure e)

(* The error of a turn the host ran: JSON-RPC's internal error. *)
let acp_refused =
  below acp "Rpc_error" ~case:"refusal = Some signal" ~file:"retry.mli" ~type_:"signal_refusal" (fun signal ->
    Runtime_acp_error.Rpc_error { method_name = ""; code = -32603; message = ""; data = None; refusal = Some signal })

let acp_turn_refused =
  below acp "Host_turn_failed" ~case:"refusal = Some signal" ~file:"retry.mli" ~type_:"signal_refusal"
    (fun signal -> Runtime_acp_error.Host_turn_failed { code = ""; message = ""; refusal = Some signal })

(* The two ways Muse Code 1.5.1 refused a question for its size on 2026-12-23,
   as its answer to [session/prompt] arrives: over its frame limit, typed in
   [data], and over the model's window, told in the message alone. *)
let muse_over_frame_limit =
  Runtime_acp_error.rpc_error ~method_name:"session/prompt" ~code:(-32602)
    ~message:"Invalid params: the prompt does not fit the host's 10485760-byte frame limit"
    ~data:(Some (`Assoc [ "kind", `String "inputTooLarge"; "limitBytes", `Int 10485760 ]))

let muse_over_window =
  Runtime_acp_error.rpc_error ~method_name:"session/prompt" ~code:(-32603)
    ~message:"model failed after 4 attempts: The conversation no longer fits the model's context window"
    ~data:None

let host_stop = Runtime_codex_turn.Terminal_tool_boundary { tool_name = ""; outcome = Terminal_completed }

let claude_overflow ~tool_effect_attempted ~response_emitted =
  Runtime_claude_error.Context_window_exceeded { message = ""; tool_effect_attempted; response_emitted }

let claude_observation api_error_cause =
  Runtime_claude_error.Turn_failed_with_observation
    { detail = ""
    ; api_error_status = None
    ; api_error_cause
    ; tool_effect_attempted = false
    ; response_emitted = false
    }

let claude_startup_refused reason =
  Runtime_claude_error.Startup_refused
    { reason
    ; api_error_status = None
    ; detail = ""
    }

let schema_violation =
  Masc.Librarian_answer.Schema_violation { Masc.Keeper_memory_os_types.path = []; reason = Expected_object }

let answer_check = "the Librarian's answer check"

let samples =
  [ at rejection "Runtime_slot_unavailable" Exact.Runtime_slot_unavailable
  ; at rejection "Runtime_contract_rejected" Exact.Runtime_contract_rejected
  ; at rejection "Input_contract_rejected" Exact.Input_contract_rejected
  ; at rejection "Output_requirement_rejected" Exact.Output_requirement_rejected
  ; at rejection "Request_preparation_failed" Exact.Request_preparation_failed
  ; at rejection "Seats_full" Exact.Seats_full
  ; at input_capacity "Token_measurement_required"
      (Exact.Token_measurement_required { accepted_through_tokens = 0; rejected_from_tokens = None })
  ; at input_capacity "Context_window_exceeded"
      (Exact.Context_window_exceeded { input_tokens = 0; reserved_output_tokens = 0; max_context_tokens = 0 })
  ; at token_capacity "Capacity_evidence_not_yet_valid"
      (Exact.Capacity_evidence_not_yet_valid { now_unix_s = 0; checked_at_unix_s = 0 })
  ; at token_capacity "Capacity_evidence_expired"
      (Exact.Capacity_evidence_expired { now_unix_s = 0; expires_at_unix_s = 0 })
  ; at token_capacity "Capacity_boundary_unknown"
      (Exact.Capacity_boundary_unknown
         { input_tokens = 0; accepted_through_tokens = 0; rejected_from_tokens = None })
  ; at token_capacity "Capacity_input_rejected"
      (Exact.Capacity_input_rejected { input_tokens = 0; accepted_through_tokens = 0; rejected_from_tokens = 0 })
  ; at cause "Response_body_deadline_exceeded" Exact.Response_body_deadline_exceeded
  ; at cause "Provider_context_overflow"
      (Exact.Provider_context_overflow
         { error = Http_error.ProviderFailure { kind = Context_overflow { limit = None }; message = "" }
         ; http_status = None
         ; dispatch = Exact.Generation_dispatch_started
         })
  ; at cause "Output_limit_reached" Exact.Output_limit_reached
  ; at cause "Window_reached" (Exact.Window_reached { output = Exact.No_output })
  ; at cause "Window_reached" (Exact.Window_reached { output = Exact.Partial_output })
  ; at cause "Missing_output" Exact.Missing_output
  ; at cause "Ambiguous_output" (Exact.Ambiguous_output 2)
  ; at cause "Unexpected_output_content" Exact.Unexpected_output_content
  ; at cause "Invalid_json_output" Exact.Invalid_json_output
  ; at refusal "Request_body_refused" Exact.Request_body_refused
  ; at refusal "Refusal_body_not_received" Exact.Refusal_body_not_received
  ; at refusal "Rate_limited" Exact.Rate_limited
  ; at refusal "Overloaded" Exact.Overloaded
  ; at refusal "Server_error" Exact.Server_error
  ; at refusal "Auth_failed" Exact.Auth_failed
  ; at refusal "Authorization_refused" Exact.Authorization_refused
  ; at refusal "Payment_required" Exact.Payment_required
  ; at refusal "Invalid_request" Exact.Invalid_request
  ; at refusal "Unclassified_status" Exact.Unclassified_status
  ; at refusal "Not_found" Exact.Not_found
  ; at refusal "Context_overflow" Exact.Context_overflow
  ; at refusal "Input_capacity" Exact.Input_capacity
  ; at refusal "Network_error" Exact.Network_error
  ; at refusal "Connect_failed" Exact.Connect_failed
  ; at refusal "Timeout" Exact.Timeout
  ; at incomplete "End_turn" Exact.End_turn
  ; at incomplete "Tool_use" Exact.Tool_use
  ; at incomplete "Stop_sequence" Exact.Stop_sequence
  ; at incomplete "Refusal" Exact.Refusal
  ; at incomplete "Content_filter" Exact.Content_filter
  ; at incomplete "Repetition_truncation" Exact.Repetition_truncation
  ; at incomplete "Pause_turn" Exact.Pause_turn
  ; at incomplete "Compaction" Exact.Compaction
  ; at incomplete "Unmatched_tool_calls" Exact.Unmatched_tool_calls
  ; at incomplete "Unknown_stop" (Exact.Unknown_stop "")
  ; at http_error "HttpError"
      (Http_error.HttpError { code = 0; body = Http_error.Received ""; retry_after_header = None })
  ; at http_error "NetworkError" (Http_error.NetworkError { message = ""; kind = Connection_refused })
  ; at http_error "Connect_failed" (Http_error.Connect_failed { message = ""; kind = Dns_failure })
  ; at timeout_sent "First_token" ~case:"dispatch = Generation_dispatch_started" Http_error.First_token
  ; at timeout "First_token" ~case:"dispatch = No_generation_dispatch" Http_error.First_token
  ; at timeout_sent "Wall_clock" ~case:"dispatch = Generation_dispatch_started" Http_error.Wall_clock
  ; at timeout "Wall_clock" ~case:"dispatch = No_generation_dispatch" Http_error.Wall_clock
  ; at timeout_sent "Http_operation" ~case:"dispatch = Generation_dispatch_started" Http_error.Http_operation
  ; at timeout "Http_operation" ~case:"dispatch = No_generation_dispatch" Http_error.Http_operation
  ; at timeout_sent "Non_streaming_body" ~case:"dispatch = Generation_dispatch_started" Http_error.Non_streaming_body
  ; at timeout "Non_streaming_body" ~case:"dispatch = No_generation_dispatch" Http_error.Non_streaming_body
  ; at timeout_sent "Stream_body" ~case:"dispatch = Generation_dispatch_started" Http_error.Stream_body
  ; at timeout "Stream_body" ~case:"dispatch = No_generation_dispatch" Http_error.Stream_body
  ; at timeout_sent "Queue" Http_error.Queue
  ; at timeout "Queue" Http_error.Queue
  ; at timeout_sent "Capacity_backpressure" Http_error.Capacity_backpressure
  ; at timeout "Capacity_backpressure" Http_error.Capacity_backpressure
  ; at timeout_sent "Stream_idle" (Http_error.Stream_idle Http_error.Streaming_answer)
  ; at timeout "Stream_idle" (Http_error.Stream_idle Http_error.Streaming_answer)
  ; at timeout_sent "Provider_step" Http_error.Provider_step
  ; at timeout "Provider_step" Http_error.Provider_step
  ; at timeout_sent "Unknown_timeout" Http_error.Unknown_timeout
  ; at timeout "Unknown_timeout" Http_error.Unknown_timeout
  ; at http_error "AcceptRejected" (Http_error.AcceptRejected { reason = "" })
  ; at terminal "Session_conflict" Http_error.Session_conflict
  ; at terminal "Other" (Http_error.Other "")
  ; at failure_kind "Capacity_exhausted"
      (Http_error.Capacity_exhausted { scope = Failure_scope_unknown; retry_after = None; model = None })
  ; at failure_kind "Hard_quota" (Http_error.Hard_quota { retry_after = None })
  ; at failure_kind "Capability_mismatch" (Http_error.Capability_mismatch { capability = None })
  ; at failure_kind "Cli_policy_invalid" (Http_error.Cli_policy_invalid { tool_name = None; rule = None })
  ; at failure_kind "Cli_startup_failed"
      (Http_error.Cli_startup_failed { reason = Unknown_cli_startup_failure })
  ; at failure_kind "Provider_parse_error" (Http_error.Provider_parse_error { parser = None })
  ; at failure_kind "Provider_wire_error"
      (Http_error.Provider_wire_error { format = Sse; kind = Malformed_payload })
  ; at failure_kind "Provider_reported_error" (Http_error.Provider_reported_error { error_type = None })
  ; at failure_kind "Provider_interrupted" Http_error.Provider_interrupted
  ; at failure_kind "Response_body_too_large" (Http_error.Response_body_too_large { limit_bytes = 0 })
  ; at failure_kind "Context_overflow" (Http_error.Context_overflow { limit = None })
  ; at failure_kind "Unknown_provider_failure" (Http_error.Unknown_provider_failure { reason = None })
  ; at stop_reason "EndTurn" Stop.EndTurn
  ; at stop_reason "StopToolUse" Stop.StopToolUse
  ; at stop_reason "MaxTokens" Stop.MaxTokens
  ; at stop_reason "StopSequence" Stop.StopSequence
  ; at stop_reason "Refusal" Stop.Refusal
  ; at stop_reason "ContentFilter" Stop.ContentFilter
  ; at stop_reason "RepetitionTruncation" Stop.RepetitionTruncation
  ; at stop_reason "PauseTurn" Stop.PauseTurn
  ; at stop_reason "Compaction" Stop.Compaction
  ; at stop_reason "ContextWindowExceeded" Stop.ContextWindowExceeded
  ; at stop_reason "UnmatchedToolCalls" Stop.UnmatchedToolCalls
  ; at stop_reason "Unknown" (Stop.Unknown "")
  ; at cli "Unknown_runtime" (Oneshot.Unknown_runtime { runtime_id = "" })
  ; at cli "Not_an_official_client" (Oneshot.Not_an_official_client { runtime_id = "" })
  ; at cli "Invalid_json_output" (Oneshot.Invalid_json_output { runtime_id = ""; detail = "" })
  ; at cli "Invalid_domain_output" (Oneshot.Invalid_domain_output { runtime_id = ""; detail = "" })
  ; at cli "Held" (Oneshot.Held { runtime_id = ""; until = 0. })
  ; at client "Missing_reply" Client.Missing_reply
  ; at client "Setup_failure" (Client.Setup_failure "")
  ; at codex "Invalid_config" (Runtime_codex_error.Invalid_config "")
  ; at codex "Spawn_refused" (Runtime_codex_error.Spawn_refused Process_eio.Empty_argv)
  ; at codex "Reasoning_effort_admission_failed"
      (Runtime_codex_error.Reasoning_effort_admission_failed { model = ""; detail = "" })
  ; at codex "Thread_not_isolated" Runtime_codex_error.Thread_not_isolated
  ; at codex "Turn_input_write_failed" (Runtime_codex_error.Turn_input_write_failed "")
  ; at codex "Protocol_error" (Runtime_codex_error.Protocol_error { stage = ""; detail = "" })
  ; at codex "Rpc_error" (Runtime_codex_error.Rpc_error { method_ = ""; code = None; message = ""; data = None })
  ; at codex "Account_read_failed" (Runtime_codex_error.Account_read_failed { code = None; message = ""; data = None })
  ; at codex "Subscription_required" (Runtime_codex_error.Subscription_required "")
  ; at codex "Unsupported_server_request" (Runtime_codex_error.Unsupported_server_request "")
  ; at codex "Context_window_exceeded" ~case:"tool_effect_attempted = false"
      (Runtime_codex_error.Context_window_exceeded { message = ""; tool_effect_attempted = false; response_emitted = false })
  ; at codex "Context_window_exceeded" ~case:"tool_effect_attempted = true"
      (Runtime_codex_error.Context_window_exceeded { message = ""; tool_effect_attempted = true; response_emitted = false })
  ; at codex "Turn_failed" ~case:"codex_error_info = None"
      (Runtime_codex_error.Turn_failed { detail = ""; codex_error_info = None; tool_effect_attempted = false; response_emitted = false })
  ; at codex "Stopped_by_host" (Runtime_codex_error.Stopped_by_host host_stop)
  ; at codex "Turn_interrupted" Runtime_codex_error.Turn_interrupted
  ; at codex "Runtime_shutting_down" Runtime_codex_error.Runtime_shutting_down
  ; at codex "Process_exited" (Runtime_codex_error.Process_exited { detail = ""; turn_accepted = false })
  ; at codex "Timeout" (Runtime_codex_error.Timeout (Runtime_timeout_payload.of_codex ~seconds:0. ~turn_accepted:false))
  ; at codex_info "Session_budget_exceeded" Info.Session_budget_exceeded
  ; at codex_info "Usage_limit_exceeded" Info.Usage_limit_exceeded
  ; at codex_info "Rate_limit_exceeded" Info.Rate_limit_exceeded
  ; at codex_info "Server_overloaded" Info.Server_overloaded
  ; at codex_info "Cyber_policy" Info.Cyber_policy
  ; at codex_info "Misalignment_policy_violation" Info.Misalignment_policy_violation
  ; at codex_info "Internal_server_error" Info.Internal_server_error
  ; at codex_info "Unauthorized" Info.Unauthorized
  ; at codex_info "Bad_request" Info.Bad_request
  ; at codex_info "Thread_rollback_failed" Info.Thread_rollback_failed
  ; at codex_info "Sandbox_error" Info.Sandbox_error
  ; at codex_info "Other" Info.Other
  ; at codex_info "Http_connection_failed" (Info.Http_connection_failed { http_status_code = None })
  ; at codex_info "Response_stream_connection_failed"
      (Info.Response_stream_connection_failed { http_status_code = None })
  ; at codex_info "Response_stream_disconnected" (Info.Response_stream_disconnected { http_status_code = None })
  ; at codex_info "Response_too_many_failed_attempts"
      (Info.Response_too_many_failed_attempts { http_status_code = None })
  ; at codex_info "Active_turn_not_steerable" (Info.Active_turn_not_steerable { turn_kind = Review })
  ; at codex_info "Unrecognized" (Info.Unrecognized `Null)
  ; at claude "Invalid_config" (Runtime_claude_error.Invalid_config "")
  ; at claude "Spawn_refused" (Runtime_claude_error.Spawn_refused Process_eio.Empty_argv)
  ; at claude "Protocol_error" (Runtime_claude_error.Protocol_error { stage = ""; detail = "" })
  ; at claude_admission "Subscription_required" (Runtime_claude_error.Subscription_required "")
  ; at claude "Unsupported_control_request" (Runtime_claude_error.Unsupported_control_request "")
  ; at claude "Turn_transport_interrupted"
      (Runtime_claude_error.Turn_transport_interrupted { stage = ""; tool_effect_attempted = false; detail = "" })
  ; at claude "Context_window_exceeded" ~case:"tool_effect_attempted = false and response_emitted = false"
      (claude_overflow ~tool_effect_attempted:false ~response_emitted:false)
  ; at claude "Context_window_exceeded" ~case:"tool_effect_attempted = true or response_emitted = true"
      (claude_overflow ~tool_effect_attempted:true ~response_emitted:false)
  ; at claude "Context_window_exceeded" ~case:"tool_effect_attempted = true or response_emitted = true"
      (claude_overflow ~tool_effect_attempted:false ~response_emitted:true)
  ; at claude "Turn_failed" (Runtime_claude_error.Turn_failed "")
  ; at claude "Turn_failed_with_observation" ~case:"api_error_cause = Some Authentication_failed, Billing_error, or Oauth_org_not_allowed"
      (claude_observation (Some Authentication_failed))
  ; at claude "Turn_failed_with_observation" ~case:"api_error_cause = Some Authentication_failed, Billing_error, or Oauth_org_not_allowed"
      (claude_observation (Some Billing_error))
  ; at claude "Turn_failed_with_observation" ~case:"api_error_cause = Some Authentication_failed, Billing_error, or Oauth_org_not_allowed"
      (claude_observation (Some Oauth_org_not_allowed))
  ; at claude "Turn_failed_with_observation" ~case:"api_error_cause = Some Rate_limit"
      (claude_observation (Some Rate_limit))
  ; at claude "Turn_failed_with_observation" ~case:"api_error_cause = None or Some Other_api_error_cause"
      (claude_observation None)
  ; at claude "Turn_failed_with_observation" ~case:"api_error_cause = None or Some Other_api_error_cause"
      (claude_observation (Some Other_api_error_cause))
  ; at claude "Startup_refused" ~case:"reason = Org_config_refused"
      (claude_startup_refused Org_config_refused)
  ; at claude "Startup_refused" ~case:"reason = Org_config_required_unavailable or Other_startup_failure"
      (claude_startup_refused Org_config_required_unavailable)
  ; at claude "Startup_refused" ~case:"reason = Org_config_required_unavailable or Other_startup_failure"
      (claude_startup_refused (Other_startup_failure "config_file_invalid"))
  ; at claude "Stopped_by_host" (Runtime_claude_error.Stopped_by_host { stop = host_stop; latest_request_input = None })
  ; at claude "Quota_blocked"
      (Runtime_claude_error.Quota_blocked
         { api_error_status = None; block = Rate_throttled; tool_effect_attempted = false; response_emitted = false })
  ; at claude "Process_exited" (Runtime_claude_error.Process_exited { detail = ""; turn_admitted = false })
  ; at claude "Unhandled_exception" (Runtime_claude_error.Unhandled_exception "")
  ; at claude "Timeout" (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds 0.))
  ; at acp "Invalid_config" (Runtime_acp_error.Invalid_config "")
  ; at acp "Login_missing" Runtime_acp_error.Login_missing
  ; at acp "Spawn_refused" (Runtime_acp_error.Spawn_refused Process_eio.Empty_argv)
  ; at acp "Protocol_error" (Runtime_acp_error.Protocol_error { stage = ""; detail = "" })
  ; at acp "Rpc_error" ~case:"refusal = None" muse_over_window
  ; { (at acp_refused "Signal_context_overflow" ~case:"the host did not run the request"
         (Retry.Signal_context_overflow { message = ""; limit = None })) with
      visit = acp.make muse_over_frame_limit
    }
  ; at acp "Timeout" (Runtime_acp_error.Timeout (Runtime_timeout_payload.of_acp ~stage:"" ~timeout_s:0.))
  ; at acp "Process_exited" (Runtime_acp_error.Process_exited { detail = ""; stderr_tail = ""; last_activity = None })
  ; at acp "Host_turn_failed" ~case:"refusal = None"
      (Runtime_acp_error.Host_turn_failed { code = ""; message = ""; refusal = None })
  ; at acp "Client_closed" Runtime_acp_error.Client_closed
  ; at acp "Message_over_client_limit" (Runtime_acp_error.Message_over_client_limit { message_bytes = 1; max_bytes = 0 })
  ; at acp_refused "Signal_context_overflow" ~case:"a turn failed"
      (Retry.Signal_context_overflow { message = ""; limit = None })
  ; at acp_turn_refused "Signal_context_overflow" ~case:"a turn failed"
      (Retry.Signal_context_overflow { message = ""; limit = None })
  ; at acp_refused "Signal_request_body_too_large" (Retry.Signal_request_body_too_large { message = "" })
  ; at acp_refused "Signal_hard_quota"
      (Retry.Signal_hard_quota { message = ""; retry_after = None; resets_at = None })
  ; at acp_refused "Signal_rate_limited" (Retry.Signal_rate_limited { message = ""; retry_after = None })
  ; at acp_refused "Signal_auth_error" (Retry.Signal_auth_error { message = "" })
  ; at acp_refused "Signal_authorization_error" (Retry.Signal_authorization_error { message = "" })
  ; at acp_refused "Signal_provider_unavailable" (Retry.Signal_provider_unavailable { message = "" })
  ; plain "the ask's own fold" "a declared slot with no visit" (Visit.Unanswered Not_visited)
  ; plain "Exact_lane_walk.walk" "an HTTP slot passed as Held" (Visit.Unanswered (Http Held))
  ; plain "Exact_lane_walk.walk" "a CLI slot passed as Seats_full" (Visit.Unanswered (Cli Cli_seats_full))
  ; plain "Exact_lane_slots.walk" "a CLI slot it cannot serve" (Visit.Unanswered (Cli Cli_unservable))
  ; plain answer_check "Not_json" (Visit.Unanswered (Http (Answer_rejected Not_json)))
  ; plain answer_check "Not_json" (Visit.Unanswered (Cli (Cli_answer_rejected Not_json)))
  ; plain answer_check "Schema_violation" (Visit.Unanswered (Http (Answer_rejected schema_violation)))
  ; plain answer_check "Schema_violation" (Visit.Unanswered (Cli (Cli_answer_rejected schema_violation)))
  ; plain answer_check "Echo_mismatch" (Visit.Unanswered (Http (Answer_rejected Echo_mismatch)))
  ; plain answer_check "Echo_mismatch" (Visit.Unanswered (Cli (Cli_answer_rejected Echo_mismatch)))
  ; plain answer_check "Empty_or_partial" (Visit.Unanswered (Http (Answer_rejected Empty_or_partial)))
  ; plain answer_check "Empty_or_partial" (Visit.Unanswered (Cli (Cli_answer_rejected Empty_or_partial)))
  ; plain answer_check "accepted" Visit.Answer_accepted
  ]

let every_row_gives_its_outcome () =
  let table = table () in
  let outcome row =
    match List.assoc_opt row table with
    | Some outcome -> outcome
    | None -> Alcotest.failf "no row: %s" (row_text row)
  in
  let rec follow visit = function
    | [] -> Alcotest.fail "a sample names no row"
    | [ last ] -> Alcotest.(check string) (row_text last) (outcome last) (outcome_text (Visit.classify visit))
    | row :: (next :: _ as rest) ->
      (match next with
       | Constructor { file; type_; _ } ->
         Alcotest.(check string) (row_text row) ("> " ^ file ^ " " ^ type_) (outcome row)
       | Not_constructor _ -> Alcotest.failf "%s is followed by a visit" (row_text row));
      follow visit rest
  in
  List.iter (fun { rows; visit } -> follow visit rows) samples;
  let passed = List.concat_map (fun { rows; _ } -> rows) samples in
  List.iter
    (fun (row, _) ->
      if not (List.mem row passed) then Alcotest.failf "no sample passes %s" (row_text row))
    table

let () =
  Alcotest.run "librarian_slot_visit"
    [ "table", [ Alcotest.test_case "every row gives its outcome" `Quick every_row_gives_its_outcome ] ]

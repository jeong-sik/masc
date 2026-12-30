module Exact_output = Agent_core.Exact_output
module Http_error = Llm_provider.Http_error

module Input_refusal = Keeper_exact_input_refusal

type t =
  { historical_range_size : bool
  ; named_input_capacity : bool
  ; invalid_output : bool
  ; unsettled_native_execution : bool
  ; size_independent_execution_failure : bool
  ; non_capacity_execution_failure : bool
  ; measured_cli_capacity : Keeper_lane_cli_oneshot.input_capacity option
  ; provider_input_refusals : Input_refusal.t list
  }

let empty =
  { historical_range_size = false
  ; named_input_capacity = false
  ; invalid_output = false
  ; unsettled_native_execution = false
  ; size_independent_execution_failure = false
  ; non_capacity_execution_failure = false
  ; measured_cli_capacity = None
  ; provider_input_refusals = []
  }
;;

let invalid_output = { empty with invalid_output = true; non_capacity_execution_failure = true }
let input_capacity_refusal =
  { empty with historical_range_size = true; named_input_capacity = true }
;;
let with_invalid_output evidence =
  { evidence with invalid_output = true; non_capacity_execution_failure = true }
let refuses_input_capacity evidence = not evidence.invalid_output && evidence.named_input_capacity
let input_capacity_only evidence =
  refuses_input_capacity evidence && not evidence.non_capacity_execution_failure

let larger_capacity previous observed =
  match previous, observed with
  | None, observed -> observed
  | Some _, None -> previous
  | Some (held : Keeper_lane_cli_oneshot.input_capacity), Some next ->
    if next.capacity.max_chars > held.capacity.max_chars then observed else previous
;;

let combine left right =
  { historical_range_size = left.historical_range_size || right.historical_range_size
  ; named_input_capacity = left.named_input_capacity || right.named_input_capacity
  ; invalid_output = left.invalid_output || right.invalid_output
  ; unsettled_native_execution = left.unsettled_native_execution || right.unsettled_native_execution
  ; size_independent_execution_failure =
      left.size_independent_execution_failure || right.size_independent_execution_failure
  ; non_capacity_execution_failure =
      left.non_capacity_execution_failure || right.non_capacity_execution_failure
  ; measured_cli_capacity = larger_capacity left.measured_cli_capacity right.measured_cli_capacity
  ; provider_input_refusals =
      Input_refusal.union left.provider_input_refusals right.provider_input_refusals
  }
;;

let execution ~historical_range_size ~named_input_capacity =
  { empty with historical_range_size; named_input_capacity
  ; size_independent_execution_failure = not historical_range_size
  ; non_capacity_execution_failure = not named_input_capacity }
;;

let size_independent = execution ~historical_range_size:false ~named_input_capacity:false

(* The account's rest refusal without the call: what an HTTP 429 gives, and
   with no native run nothing is unsettled. *)
let held = size_independent
let historical_size = execution ~historical_range_size:true ~named_input_capacity:false
let input_size = execution ~historical_range_size:true ~named_input_capacity:true
let provider_input_size refusal = { input_size with provider_input_refusals = [refusal] }

(* The stored refusal. Not [Exact_output.provider_refusal] itself: a stored
   tag tells apart only what the readers of a walk receipt tell apart, so a
   constructor that type gains is mapped onto one stored here and the rows
   keep the tags they had. A lane that reads finer reads the slot-outcome
   table ([Exact_lane_slot_visit]). *)
type provider_cause =
  | Request_body_refused | Refusal_body_not_received | Rate_limited | Overloaded
  | Server_error | Auth_failed | Authorization_refused | Payment_required
  | Invalid_request | Not_found | Context_overflow | Input_capacity | Network_error
  | Connect_failed | Timeout
[@@deriving yojson]

let provider_cause : Exact_output.provider_refusal -> provider_cause = function
  | Request_body_refused -> Request_body_refused
  | Refusal_body_not_received -> Refusal_body_not_received
  | Rate_limited -> Rate_limited | Overloaded -> Overloaded | Server_error -> Server_error
  | Auth_failed -> Auth_failed | Authorization_refused -> Authorization_refused
  | Payment_required -> Payment_required
  | Invalid_request | Unclassified_status -> Invalid_request
  | Not_found -> Not_found | Context_overflow -> Context_overflow
  | Input_capacity -> Input_capacity | Network_error -> Network_error
  | Connect_failed -> Connect_failed | Timeout -> Timeout

type stop =
  | End_turn | Stop_tool_use | Max_tokens | Stop_sequence | Refusal | Content_filter
  | Repetition_truncation | Pause_turn | Compaction | Context_window_exceeded
  | Unmatched_tool_calls | Unknown_stop of string
[@@deriving yojson]

type network =
  | Connection_refused | Dns_failure | Unreachable | Tls_error | Network_timeout
  | Local_resource_exhaustion | Connection_reset | End_of_file | Unknown_network
[@@deriving yojson]

(* [Connection_not_opened] is [Http_error.Connect_failed]: the connection did
   not open, so nothing was sent (RFC #52028 §2.3). Its own name keeps it apart
   from the provider refusal [Connect_failed] above. *)
type completion =
  | Http_failure | Network_failure of network | Connection_not_opened of network
  | Deadline of Http_error.timeout_phase
  | Accept_rejected | Provider_terminal | Capacity_exhausted | Hard_quota
  | Capability_mismatch | Cli_policy_invalid | Cli_startup_failed | Provider_parse_error
  | Provider_wire_error | Provider_reported_error | Provider_interrupted
  | Response_body_too_large | Empty_completion of stop | Context_overflow_failure
  | Unknown_provider_failure
[@@deriving yojson]

type api_observation =
  | Provider_refused of { http_status : int; refusal : provider_cause }
  | Completion_failed of { sent : bool; cause : completion }
  | Output_limit | Incomplete | Missing | Ambiguous of int | Unexpected | Invalid_json
  | Body_deadline
[@@deriving yojson]

let stop = function
  | Agent_core.Types.EndTurn -> End_turn | StopToolUse -> Stop_tool_use | MaxTokens -> Max_tokens
  | StopSequence -> Stop_sequence | Refusal -> Refusal | ContentFilter -> Content_filter
  | RepetitionTruncation -> Repetition_truncation | PauseTurn -> Pause_turn | Compaction -> Compaction
  | ContextWindowExceeded -> Context_window_exceeded | UnmatchedToolCalls -> Unmatched_tool_calls
  | Unknown detail -> Unknown_stop detail

let network (kind : Http_error.network_error_kind) = match kind with
  | Connection_refused -> Connection_refused | Dns_failure -> Dns_failure
  | Unreachable -> Unreachable | Tls_error -> Tls_error
  | Timeout -> Network_timeout | Local_resource_exhaustion -> Local_resource_exhaustion
  | Connection_reset -> Connection_reset | End_of_file -> End_of_file | Unknown -> Unknown_network

let completion (error : Http_error.http_error) = match error with
  | HttpError _ -> Http_failure
  | NetworkError {kind;_} -> Network_failure (network kind)
  | Connect_failed {kind;_} -> Connection_not_opened (network kind)
  | TimeoutError {phase;_} -> Deadline phase
  | AcceptRejected _ -> Accept_rejected | ProviderTerminal _ -> Provider_terminal
  | ProviderFailure {kind;_} -> match kind with
      | Capacity_exhausted _ -> Capacity_exhausted | Hard_quota _ -> Hard_quota
      | Capability_mismatch _ -> Capability_mismatch | Cli_policy_invalid _ -> Cli_policy_invalid
      | Cli_startup_failed _ -> Cli_startup_failed | Provider_parse_error _ -> Provider_parse_error
      | Provider_wire_error _ -> Provider_wire_error | Provider_reported_error _ -> Provider_reported_error
      | Provider_interrupted -> Provider_interrupted | Response_body_too_large _ -> Response_body_too_large
      | Empty_completion {stop_reason} -> Empty_completion (stop stop_reason)
      | Context_overflow _ -> Context_overflow_failure
      | Unknown_provider_failure _ -> Unknown_provider_failure

let api_observation (cause : Exact_output.execution_error_cause) = match cause with
  | Provider_response_refused {http_status;refusal;_} ->
    Provider_refused {http_status;refusal=provider_cause refusal}
  | Provider_context_overflow {error;http_status;dispatch} ->
    (match http_status with
     | Some http_status -> Provider_refused {http_status;refusal=Context_overflow}
     | None ->
       Completion_failed
         { sent = (match dispatch with No_generation_dispatch -> false | Generation_dispatch_started -> true)
         ; cause = completion error
         })
  | Completion_failed {dispatch;error} ->
    Completion_failed {sent=(match dispatch with No_generation_dispatch -> false | Generation_dispatch_started -> true);
      cause=completion error}
  | Output_limit_reached -> Output_limit
  (* No new stored constructor: a stored tag tells apart only what the
     readers of a walk receipt tell apart, and a lane that reads finer reads
     the slot-outcome table ([Exact_lane_slot_visit]).
     An answer stopped at the window without text is stored as a sent
     completion stopped at the window. Over HTTP it used to be stored as a
     provider refusal with the answer's status (200), which no refusal had
     sent. Both name the context overflow in [of_api_observation], so the walk
     reads the same size. With text it stays incomplete. *)
  | Window_reached {output=No_output} ->
    Completion_failed {sent=true; cause=Empty_completion Context_window_exceeded}
  | Window_reached {output=Partial_output} | Incomplete_output _ -> Incomplete
  | Missing_output -> Missing
  | Ambiguous_output count -> Ambiguous count | Unexpected_output_content -> Unexpected
  | Invalid_json_output -> Invalid_json | Response_body_deadline_exceeded -> Body_deadline

let valid_status status = status >= 100 && status <= 599

let api_refusal_status = function
  | Provider_refused { http_status; _ } ->
    if valid_status http_status then Some http_status else None
  | Completion_failed _ | Output_limit | Incomplete | Missing | Ambiguous _
  | Unexpected | Invalid_json | Body_deadline -> None

let api_observation_is_body_deadline = function
  | Body_deadline -> true
  | Provider_refused _ | Completion_failed _ | Output_limit | Incomplete | Missing | Ambiguous _
  | Unexpected | Invalid_json -> false

(* Exact_output.execution_error_cause maps both empty and nonempty
   output stops to Output_limit_reached before the visit is captured. *)
let api_observation_is_output_limit = function
  | Output_limit -> true
  | Provider_refused _ | Completion_failed _ | Incomplete | Missing | Ambiguous _
  | Unexpected | Invalid_json | Body_deadline -> false

let of_completion = function
  | Deadline (First_token | Wall_clock | Http_operation | Non_streaming_body | Stream_body)
  | Response_body_too_large | Empty_completion Max_tokens -> historical_size
  | Context_overflow_failure | Empty_completion Context_window_exceeded -> provider_input_size Context_overflow
  | Deadline (Stream_idle _ | Provider_step | Queue | Capacity_backpressure | Unknown_timeout)
  | Http_failure | Network_failure _ | Connection_not_opened _ | Accept_rejected | Provider_terminal
  | Capacity_exhausted | Hard_quota
  | Capability_mismatch | Cli_policy_invalid | Cli_startup_failed | Provider_parse_error
  | Provider_wire_error | Provider_reported_error | Provider_interrupted
  | Unknown_provider_failure
  | Empty_completion (End_turn | Stop_tool_use | Stop_sequence | Refusal | Content_filter
      | Repetition_truncation | Pause_turn | Compaction | Unmatched_tool_calls | Unknown_stop _) -> size_independent

let of_api_observation = function
  | Provider_refused {refusal;_} -> (match refusal with
      | Context_overflow -> provider_input_size Context_overflow
      | Input_capacity -> provider_input_size Input_capacity
      | Request_body_refused -> provider_input_size Request_body_refused
      | Timeout | Invalid_request | Refusal_body_not_received -> historical_size
      | Rate_limited | Overloaded | Server_error | Network_error | Connect_failed
      | Auth_failed | Authorization_refused | Payment_required | Not_found -> size_independent)
  | Completion_failed {sent=false;_} -> size_independent
  | Completion_failed {sent=true;cause} -> of_completion cause
  | Output_limit | Incomplete | Missing | Ambiguous _ | Unexpected | Body_deadline -> historical_size
  | Invalid_json -> invalid_output

let of_cause cause = of_api_observation (api_observation cause)

type input_answer = Input_refused | May_have_refused | Not_refused

let api_input_answer = function
  | Provider_refused {refusal;http_status} -> (match refusal with
      | Context_overflow | Input_capacity | Request_body_refused -> Input_refused
      (* HTTP 400 or 422 ([Exact_output.Invalid_request]). A status that no
         other tag names is stored under this tag too ([provider_cause]), and
         it refuses nothing. *)
      | Invalid_request -> (match http_status with 400 | 422 -> Input_refused | _ -> Not_refused)
      | Refusal_body_not_received | Rate_limited | Overloaded | Server_error | Auth_failed
      | Authorization_refused | Payment_required | Not_found | Network_error | Connect_failed
      | Timeout -> Not_refused)
  | Completion_failed {cause;sent=_} -> (match cause with
      | Context_overflow_failure -> Input_refused
      (* An empty stop at the window is a generation spent on an input that fit
         ([Exact_output.Window_reached]). *)
      | Empty_completion _ | Http_failure | Network_failure _ | Connection_not_opened _ | Deadline _
      | Accept_rejected | Provider_terminal | Capacity_exhausted | Hard_quota | Capability_mismatch
      | Cli_policy_invalid | Cli_startup_failed | Provider_parse_error | Provider_wire_error
      | Provider_reported_error | Provider_interrupted | Response_body_too_large
      | Unknown_provider_failure -> Not_refused)
  | Output_limit | Incomplete | Missing | Ambiguous _ | Unexpected | Invalid_json | Body_deadline ->
    Not_refused

let api_observation_of_yojson json =
  let open Result.Syntax in
  let* value = api_observation_of_yojson json in
  let* original = Lane_addon_action.canonical json in
  let* encoded = Lane_addon_action.canonical (api_observation_to_yojson value) in
  let valid = match value with
    | Provider_refused {http_status;_} -> valid_status http_status
    | Ambiguous count -> count>1
    | Completion_failed _ | Output_limit | Incomplete | Missing | Unexpected | Invalid_json | Body_deadline -> true in
  if original = encoded && valid then Ok value else Error "invalid or noncanonical API failure observation"

let api_generation_dispatched = function
  | Completion_failed {sent;_} -> sent
  | Provider_refused _ | Output_limit | Incomplete | Missing | Ambiguous _ | Unexpected
  | Invalid_json | Body_deadline -> true

let dispatched_valid_output_failure = function
  | Completion_failed {sent=false;_} | Invalid_json -> false
  | Completion_failed {sent=true;_} | Provider_refused _ | Body_deadline
  | Output_limit | Incomplete | Missing | Ambiguous _ | Unexpected -> true

type local_rejection = Runtime_unavailable | Runtime_contract | Input_contract
  | Output_requirement | Local_input_capacity | Preparation_failed | Seats_full
[@@deriving yojson]

let local_rejection (disposition : Exact_output.candidate_rejection_disposition) = match disposition with
  | Input_capacity _ -> Local_input_capacity
  | Runtime_slot_unavailable -> Runtime_unavailable | Runtime_contract_rejected -> Runtime_contract
  | Input_contract_rejected -> Input_contract | Output_requirement_rejected -> Output_requirement
  | Request_preparation_failed -> Preparation_failed
  | Seats_full -> Seats_full

let of_local_rejection = function
  | Local_input_capacity -> input_capacity_refusal
  | Runtime_unavailable | Runtime_contract | Input_contract | Output_requirement | Preparation_failed
  | Seats_full -> empty

let local_input_answer = function
  | Input_contract -> Input_refused
  (* Stored too when the limit was not measured, or its evidence is not valid
     now. *)
  | Local_input_capacity -> May_have_refused
  | Runtime_unavailable | Runtime_contract | Output_requirement | Preparation_failed | Seats_full ->
    Not_refused

type native_family = Codex | Claude | Claude_admission | Antigravity | Host
[@@deriving yojson]
type measured_capacity = { actual_chars : int; max_chars : int } [@@deriving yojson]
type cli_cause =
  | Unknown_runtime | Not_official | Invalid_json_answer | Invalid_domain_answer
  | Codex_context_refused of { message : string; tool_effect_attempted : bool }
  | Claude_context_refused of
      { message : string; tool_effect_attempted : bool; response_emitted : bool }
  | Codex_measured_input_refused of measured_capacity
  | Native_failed of native_family
  | Held of { until : float }
      (** Not dispatched: its provider stated a time not yet reached. *)
[@@deriving yojson]
type cli_observation = { runtime_id : string; cause : cli_cause } [@@deriving yojson]

let native_cause (cause : Official_client_oneshot.failure) =
  match cause with
  | Codex_failure
      (Runtime_codex_error.Context_window_exceeded { message; tool_effect_attempted; _ }) ->
    (* The [response_emitted] axis stays on the adapter error for parity
       but is not projected here, as the Codex fence reads only the
       tool-effect axis. *)
    Codex_context_refused {message;tool_effect_attempted}
  | Claude_failure
      (Runtime_claude_error.Context_window_exceeded
         { message; tool_effect_attempted; response_emitted }) ->
    Claude_context_refused {message;tool_effect_attempted;response_emitted}
  | Missing_reply | Setup_failure _ -> Native_failed Host
  | Codex_failure
      ( Runtime_codex_error.Invalid_config _
      | Runtime_codex_error.Spawn_refused _
      | Runtime_codex_error.Reasoning_effort_admission_failed _
      | Runtime_codex_error.Thread_not_isolated
      | Runtime_codex_error.Account_read_failed _
      | Runtime_codex_error.Turn_input_write_failed _
      | Runtime_codex_error.Protocol_error _
      | Runtime_codex_error.Rpc_error _
      | Runtime_codex_error.Subscription_required _
      | Runtime_codex_error.Unsupported_server_request _
      | Runtime_codex_error.Turn_failed _
      | Runtime_codex_error.Stopped_by_host _
      | Runtime_codex_error.Turn_interrupted
      | Runtime_codex_error.Runtime_shutting_down
      | Runtime_codex_error.Process_exited _
      | Runtime_codex_error.Timeout _ ) -> Native_failed Codex
  | Claude_failure
      ( Runtime_claude_error.Invalid_config _
      | Runtime_claude_error.Spawn_refused _
      | Runtime_claude_error.Protocol_error _
      | Runtime_claude_error.Subscription_required _
      | Runtime_claude_error.Unsupported_control_request _
      | Runtime_claude_error.Turn_transport_interrupted _
      | Runtime_claude_error.Turn_failed _
      | Runtime_claude_error.Turn_failed_with_observation _
      | Runtime_claude_error.Startup_refused _
      | Runtime_claude_error.Stopped_by_host _
      | Runtime_claude_error.Quota_blocked _
      | Runtime_claude_error.Process_exited _
      | Runtime_claude_error.Unhandled_exception _
      | Runtime_claude_error.Timeout _ ) -> Native_failed Claude
  | Claude_admission_failure _ -> Native_failed Claude_admission
  | Acp_failure _ -> Native_failed Antigravity
;;


let cli_observation (failure : Keeper_lane_cli_oneshot.failure) = match failure with
  | Held {runtime_id;until} -> {runtime_id;cause=Held {until}}
  | Unknown_runtime {runtime_id} -> {runtime_id;cause=Unknown_runtime}
  | Not_an_official_client {runtime_id} -> {runtime_id;cause=Not_official}
  | Invalid_json_output {runtime_id;_} -> {runtime_id;cause=Invalid_json_answer}
  | Invalid_domain_output {runtime_id;_} -> {runtime_id;cause=Invalid_domain_answer}
  | Execution_failed {runtime_id;cause} ->
    let cause = match Keeper_lane_cli_oneshot.input_capacity failure with
      | Some capacity -> Codex_measured_input_refused
          {actual_chars=capacity.capacity.actual_chars;max_chars=capacity.capacity.max_chars}
      | None -> native_cause cause in
    {runtime_id;cause}

let cli_invalid_domain_answer ~runtime_id = {runtime_id;cause=Invalid_domain_answer}
let cli_observation_slot observation = observation.runtime_id
type cli_failure_kind = Held_until_reset | Client_unavailable | Domain_rejected | Client_failed

let cli_failure_kind observation = match observation.cause with
  | Held _ -> Held_until_reset
  | Unknown_runtime | Not_official -> Client_unavailable
  | Invalid_domain_answer -> Domain_rejected
  | Invalid_json_answer | Codex_context_refused _ | Claude_context_refused _
  | Codex_measured_input_refused _
  | Native_failed (Codex | Claude | Claude_admission | Antigravity | Host) -> Client_failed

let cli_was_dispatched observation = match cli_failure_kind observation with
  | Held_until_reset | Client_unavailable -> false
  | Domain_rejected | Client_failed -> true

let of_cli_observation observation = match observation.cause with
  | Invalid_json_answer | Invalid_domain_answer -> invalid_output
  | Unknown_runtime | Not_official -> empty
  (* The account's rest refusal without the call: it says nothing about
     size, so another slot's size refusal does not prove the input must be
     split, and with no native run there is nothing unsettled. *)
  | Held _ -> held
  | Codex_context_refused {tool_effect_attempted=false;message=_}
  | Claude_context_refused {tool_effect_attempted=false;response_emitted=false;message=_} ->
    {empty with named_input_capacity=true;provider_input_refusals=[Context_overflow]}
  | Codex_measured_input_refused capacity ->
    {empty with historical_range_size=true;named_input_capacity=true;
     measured_cli_capacity=Some {Keeper_lane_cli_oneshot.runtime_id=observation.runtime_id;
       capacity={Runtime_codex_error.actual_chars=capacity.actual_chars;max_chars=capacity.max_chars}}}
  | Codex_context_refused {tool_effect_attempted=true;message=_}
  | Claude_context_refused {tool_effect_attempted=true;response_emitted=_;message=_}
  | Claude_context_refused {tool_effect_attempted=false;response_emitted=true;message=_}
  | Native_failed (Codex | Claude | Claude_admission | Antigravity | Host) ->
    {empty with size_independent_execution_failure=true;unsettled_native_execution=true;
     non_capacity_execution_failure=true}

let cli_input_answer observation = match observation.cause with
  | Codex_measured_input_refused _
  | Codex_context_refused {tool_effect_attempted=false;message=_}
  | Claude_context_refused {tool_effect_attempted=false;response_emitted=false;message=_} -> Input_refused
  | Native_failed (Codex | Claude | Claude_admission | Antigravity) -> May_have_refused
  (* The window filled up in a turn that the client had begun. [Host] is a
     client that did not start or gave no reply ([native_cause]). *)
  | Codex_context_refused {tool_effect_attempted=true;message=_}
  | Claude_context_refused {tool_effect_attempted=true;response_emitted=_;message=_}
  | Claude_context_refused {tool_effect_attempted=false;response_emitted=true;message=_}
  | Native_failed Host | Invalid_json_answer | Invalid_domain_answer
  | Unknown_runtime | Not_official | Held _ -> Not_refused

let cli_observation_of_yojson json =
  let open Result.Syntax in
  let* value = cli_observation_of_yojson json in
  let* original = Lane_addon_action.canonical json in
  let* encoded = Lane_addon_action.canonical (cli_observation_to_yojson value) in
  let valid = match value.cause with
    | Unknown_runtime | Not_official | Invalid_json_answer | Invalid_domain_answer
    | Codex_context_refused _ | Claude_context_refused _
    | Native_failed (Codex | Claude | Claude_admission | Antigravity | Host) -> true
    | Held {until} -> Float.is_finite until && until > 0.0
    | Codex_measured_input_refused limit ->
      limit.max_chars > 0 && limit.actual_chars > limit.max_chars in
  if original=encoded && String.trim value.runtime_id<>"" && valid then Ok value
  else Error "invalid or noncanonical CLI failure observation"

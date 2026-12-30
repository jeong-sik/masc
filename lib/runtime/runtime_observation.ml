(** Runtime_observation — one runtime's per-turn observation: the attempts it
    made, with their latency and errors, the model it selected, and its
    streaming timings, captured through AGENT_CORE's per-call metrics sink.

    Runtime observations shared by the MASC execution boundary. *)

(* ================================================================ *)
(* Runtime types                                                     *)
(* ================================================================ *)

type request_cache = Agent_core.Types.reported_cache_usage

type input_provenance = Turn_input_provenance.t

type request_context = {
  input_tokens : int;
  cache : request_cache option;
  output_tokens : int option;
  provenance : input_provenance;
}

type counter_request =
  { request : request_context
  ; at_input : int
  ; at_read : int
  ; at_write : int option
  ; at_output : int
  }

type opening_request =
  | Client_request of request_context
  | Counter_request of
      { conversation_id : string
      ; response_id : string
      ; previous_checkpoint : Agent_core_sha256.t option
      ; first : counter_request
      ; next_distinct : counter_request option
      }

type codex_start =
  | Ephemeral_thread
  | No_saved_thread
  | No_settled_thread
  | Recovery_restart
  | Binding_changed
[@@deriving enumerate]

let codex_start_to_string = function
  | Ephemeral_thread -> "ephemeral_thread"
  | No_saved_thread -> "no_saved_thread"
  | No_settled_thread -> "no_settled_thread"
  | Recovery_restart -> "recovery_restart"
  | Binding_changed -> "binding_changed"
;;

let codex_start_of_string name =
  List.find_opt (fun v -> String.equal name (codex_start_to_string v)) all_of_codex_start
;;

type client_session =
  | Codex_start of codex_start
  | Codex_resume of Runtime_prompt_delivery.t
  | Claude_code_session of Runtime_prompt_delivery.claude
  | Acp_session of Runtime_prompt_delivery.acp

let client_session_field : client_session -> string * Yojson.Safe.t = function
  | Codex_start reason -> "codex_start", `String (codex_start_to_string reason)
  | Codex_resume delivery -> "codex_resume", Runtime_prompt_delivery.to_json delivery
  | Claude_code_session delivery -> "claude_code_delivery", Runtime_prompt_delivery.claude_to_json delivery
  | Acp_session delivery -> "acp_delivery", Runtime_prompt_delivery.acp_to_json delivery
;;

type host_acceptance = Accepted | Rejected of string
type prompt_handoff =
  | Client_prompt_sent
  | Handoff_unobserved

type execution_evidence =
  | Captured_execution
  | Uncaptured_failure of { detail : string; handoff : prompt_handoff }

type runtime_observation = {
  observation_id : string;
  host_acceptance : host_acceptance option;
  execution_evidence : execution_evidence;
  runtime_id : string;
  selected_model : string option;
  attempts : runtime_attempt list;
  attempt_details_available : bool;
  attempt_details_source : string;
  agent_core_internal_runtime_allowed : bool;
  streaming_ttfrc_ms : float option;
  streaming_inter_chunk_count : int;
  streaming_inter_chunk_avg_ms : float option;
  usage_scope : Runtime_usage_scope.t;
  request_context : request_context option;
  opening_request : opening_request option;
  client_session : client_session option;
  reported_context_window : int option;
}

and runtime_attempt = {
  attempt_index : int;
  model_id : string;
  model_label : string option;
  latency_ms : int option;
  error : string option;
}

(* Runtime observation AGENT_CORE/dashboard surface = external boundary; redact via SSOT. *)
let public_runtime_model_label =
  Boundary_redaction.to_string Boundary_redaction.runtime_model_label

(* ================================================================ *)
(* Observation building                                              *)
(* ================================================================ *)

let runtime_observation_of_candidates ~observation_id ~runtime_id
    ~(selected_model : string option)
    ?(attempts = [])
    ?(attempt_details_available = false)
    ?(attempt_details_source = "opaque_named_runtime")
    ?(agent_core_internal_runtime_allowed = false)
    ?(usage_scope = Runtime_usage_scope.Usage_scope_unavailable)
    ?request_context
    ?opening_request
    ?client_session
    ?reported_context_window
    () : runtime_observation =
  (* Without [selected_model], success rows lose model attribution at
     construction time and downstream consumers (model_inference_metrics
     parse_telemetry_entry, execution receipts, composite observer) drop the
     row as Missing_success_model. Nothing is redacted here; the redacted
     JSON emitters write it as null and attempt model ids as
     [public_runtime_model_label]. *)
  {
    observation_id;
    host_acceptance = None;
    execution_evidence = Captured_execution;
    runtime_id;
    selected_model;
    attempts;
    attempt_details_available;
    attempt_details_source;
    agent_core_internal_runtime_allowed;
    streaming_ttfrc_ms = None;
    streaming_inter_chunk_count = 0;
    streaming_inter_chunk_avg_ms = None;
    usage_scope;
    request_context;
    opening_request;
    client_session;
    reported_context_window;
  }

type sample_turn = { run_id : string; sample_index : int; turn : int }

module Http_counts = Llm_provider.Http_request_observer.Dispatch_counts

type sample_capture = { turn : sample_turn; mutable counters : Http_counts.t list }

type attempt_capture = {
  sample : sample_capture option;
  observation_id : string;
  runtime_id : string;
  keeper_name : string option;
  turn_id : int option;
  mutable next_attempt_index : int;
  mutable attempts_rev : runtime_attempt list;
  mutable interrupted : interrupted_attempt list;
}

and attempt_handle = { owner : attempt_capture; index : int; http_counts : Http_counts.t option }
and interrupted_attempt = { handle : attempt_handle; interrupted_latency_ms : int }

type observation_stage = Runtime_execution | Host_acceptance | Observation_gap

let stage_name = function
  | Runtime_execution -> "runtime_execution"
  | Host_acceptance -> "host_acceptance"
  | Observation_gap -> "observation_gap"

let event_name = function
  | Runtime_execution -> "runtime_execution_terminal"
  | Host_acceptance -> "runtime_host_acceptance"
  | Observation_gap -> "runtime_observation_gap"

let identity_fields stage ~observation_id ~runtime_id =
  [ "event", `String (event_name stage)
  ; "stage", `String (stage_name stage)
  ; "observation_id", `String observation_id
  ; "runtime_id", `String runtime_id
  ]

let sample_fields (sample : sample_turn) =
  [ "sample_run_id", `String sample.run_id
  ; "sample_index", `Int sample.sample_index
  ; "sample_turn", `Int sample.turn
  ]

let http_counts_to_json (counts : Http_counts.snapshot) =
  `Assoc [ "dispatched", `Int counts.dispatched;
           "response_headers_received", `Int counts.response_headers_received ]

let log_runtime_attempt_terminal (capture : attempt_capture) ~http_counts
    ~outcome (attempt : runtime_attempt) =
  let fields =
    identity_fields Runtime_execution
       ~observation_id:capture.observation_id ~runtime_id:capture.runtime_id
     @ [ "attempt_index", `Int attempt.attempt_index
       ; "model_id", `String public_runtime_model_label
       ; "model_label", `Null
       ; "latency_ms", Json_encode.int_opt attempt.latency_ms
       ; "outcome", `String outcome
       ; "error_message", Json_encode.string_opt attempt.error
       ] in
  let details = `Assoc (match capture.sample with
    | None -> fields
    | Some sample ->
      let measured = Option.to_list (Option.map (fun counter ->
        "native_http", http_counts_to_json (Http_counts.snapshot counter)) http_counts) in
      sample_fields sample.turn @ measured @ fields) in
  Log.Telemetry.emit Log.Info ?keeper_name:capture.keeper_name ?turn_id:capture.turn_id
    ~details
    (Printf.sprintf "runtime execution terminal: observation=%s attempt=%d outcome=%s"
       capture.observation_id attempt.attempt_index outcome)

(* #52969: a request closes the attempt it opened, found by its own index. *)
let with_attempt_http_counts handle invoke =
  match handle.http_counts with
  | None -> invoke ()
  | Some counter -> Llm_provider.Http_request_observer.with_dispatch_counter counter invoke

type attempt_terminal =
  | Attempt_succeeded of { latency_ms : int option }
  | Attempt_failed of { latency_ms : int option; error : string }
  | Attempt_cancelled of { latency_ms : int option }

let cancelled_attempt_error = "provider request cancelled before it returned"

let close_attempt { owner; index; http_counts } terminal =
  let latency_ms, error, outcome =
    match terminal with
    | Attempt_succeeded { latency_ms } -> latency_ms, None, "success"
    | Attempt_failed { latency_ms; error } -> latency_ms, Some error, "failure"
    | Attempt_cancelled { latency_ms } ->
      latency_ms, Some cancelled_attempt_error, "cancelled"
  in
  let closed = ref None in
  owner.attempts_rev <-
    List.map
      (fun attempt ->
         match Int.equal attempt.attempt_index index with
         | false -> attempt
         | true ->
           let terminal = { attempt with latency_ms; error } in
           closed := Some terminal;
           terminal)
      owner.attempts_rev;
  (* A handle comes only from [open_attempt] on [owner], so the index is
     always present. *)
  Option.iter (log_runtime_attempt_terminal owner ~http_counts ~outcome) !closed

let interrupt_attempt handle ~latency_ms =
  handle.owner.interrupted <- { handle; interrupted_latency_ms = latency_ms } :: handle.owner.interrupted

let settle_interrupted_attempts capture terminal_of =
  let interrupted = List.rev capture.interrupted in
  capture.interrupted <- [];
  List.iter
    (fun { handle; interrupted_latency_ms } ->
       close_attempt handle (terminal_of ~latency_ms:(Some interrupted_latency_ms)))
    interrupted

let open_attempt capture =
  (* The request that was cut off returned nothing to the run, or the run
     would have ended with its error before sending another. *)
  settle_interrupted_attempts capture (fun ~latency_ms ->
    Attempt_cancelled { latency_ms });
  let index = capture.next_attempt_index in
  capture.next_attempt_index <- index + 1;
  capture.attempts_rev <-
    { attempt_index = index
    ; model_id = public_runtime_model_label
    ; model_label = None
    ; latency_ms = None
    ; error = None
    }
    :: capture.attempts_rev;
  let http_counts = Option.map (fun sample ->
     let counter = Http_counts.create () in
     sample.counters <- counter :: sample.counters;
     Log.Telemetry.emit_lazy Log.Info (fun () ->
       "Runtime sample entered its provider transport",
       `Assoc ([ "event", `String "runtime_sample_transport_started"
               ; "observation_id", `String capture.observation_id
               ; "runtime_id", `String capture.runtime_id
               ; "attempt_index", `Int index ]
               @ sample_fields sample.turn));
     counter) capture.sample in
  { owner = capture; index; http_counts }

let host_acceptance_to_json = function
  | None -> `Null
  | Some Accepted -> `Assoc [ "outcome", `String "accepted" ]
  | Some (Rejected error) ->
    `Assoc [ "outcome", `String "rejected"; "error_message", `String error ]

let execution_evidence_to_json = function
  | Captured_execution -> `Assoc ["status", `String "captured"]
  | Uncaptured_failure { detail; handoff } ->
    `Assoc
      [ "status", `String "uncaptured_failure"
      ; "error_message", `String detail
      ; "prompt_handoff",
        (match handoff with
         | Client_prompt_sent -> `String "client_prompt_sent"
         | Handoff_unobserved -> `Null)
      ]

(* The two rows below tie an outcome to its observation, so they are INFO, like
   the execution terminal above. Most failures have a warning of their own, from
   the adapter or the pipeline, and the turn names its attempts when none
   answered. A spent quota or a lost connection that the next model made up for
   may have this row alone. *)
let observe_uncaptured_failure ~runtime_id ~handoff ?keeper_name ?turn_id ~error () =
  let observation_id = Agent_core.Event_bus.fresh_id () in
  let execution_evidence = Uncaptured_failure { detail = error; handoff } in
  let observation = runtime_observation_of_candidates ~observation_id ~runtime_id
    ~selected_model:None ~attempt_details_source:"runtime_failure_without_capture" () in
  let details = `Assoc
    (identity_fields Observation_gap ~observation_id ~runtime_id
     @ ["execution_evidence", execution_evidence_to_json execution_evidence]) in
  Log.Telemetry.emit Log.Info ?keeper_name ?turn_id ~details
    (Printf.sprintf "runtime failure without execution capture: observation=%s" observation_id);
  { observation with execution_evidence }

let record_host_acceptance ?keeper_name ?turn_id
    (observation : runtime_observation) acceptance =
  let outcome = match acceptance with
    | Accepted -> "accepted"
    | Rejected _ -> "rejected" in
  let error = match acceptance with Accepted -> None | Rejected detail -> Some detail in
  let details = `Assoc
    (identity_fields Host_acceptance ~observation_id:observation.observation_id
       ~runtime_id:observation.runtime_id
     @ [ "outcome", `String outcome
       ; "error_message", Json_encode.string_opt error ]) in
  Log.Telemetry.emit Log.Info ?keeper_name ?turn_id ~details
    (Printf.sprintf "runtime host acceptance: observation=%s outcome=%s"
       observation.observation_id outcome);
  { observation with host_acceptance = Some acceptance }

let record_attempt_terminal capture ~latency_ms ~error =
  close_attempt (open_attempt capture)
    (match error with
     | None -> Attempt_succeeded { latency_ms }
     | Some error -> Attempt_failed { latency_ms; error })

let capture_has_attempts (capture : attempt_capture) =
  match capture.attempts_rev with
  | [] -> false
  | _ :: _ -> true

let capture_progress (capture : attempt_capture) =
  capture.observation_id, capture.next_attempt_index

let sample_http_counts capture =
  Option.map (fun sample ->
    List.fold_left (fun (total : Http_counts.snapshot) counter ->
      let observed = Http_counts.snapshot counter in
      { Http_counts.dispatched = total.dispatched + observed.dispatched;
        response_headers_received = total.response_headers_received + observed.response_headers_received })
      Http_counts.zero sample.counters) capture.sample

let create_attempt_capture ~runtime_id ?keeper_name ?turn_id ?sample_turn () =
  { sample = Option.map (fun turn -> { turn; counters = [] }) sample_turn
  ; observation_id = Agent_core.Event_bus.fresh_id ()
  ; runtime_id
  ; keeper_name
  ; turn_id
  ; next_attempt_index = 0
  ; attempts_rev = []
  ; interrupted = []
  }

let runtime_observation_of_capture
    ~(selected_model : string option) ~(capture : attempt_capture)
    ~attempt_details_source
    ?(agent_core_internal_runtime_allowed = false)
    ?(usage_scope = Runtime_usage_scope.Usage_scope_unavailable)
    ?request_context
    ?opening_request
    ?client_session
    ?reported_context_window
    () =
  runtime_observation_of_candidates ~observation_id:capture.observation_id
    ~runtime_id:capture.runtime_id ~selected_model
    ~attempts:(List.rev capture.attempts_rev)
    ~attempt_details_available:true
    ~attempt_details_source
    ~agent_core_internal_runtime_allowed
    ~usage_scope
    ?request_context
    ?opening_request
    ?client_session
    ?reported_context_window
    ()

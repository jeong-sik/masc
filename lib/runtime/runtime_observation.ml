(** Runtime_observation — one runtime's per-turn observation: the attempts it
    made, with their latency and errors, the model it selected, and its
    streaming timings, captured through AGENT_CORE's per-call metrics sink.

    Runtime observations shared by the MASC execution boundary. *)

(* ================================================================ *)
(* Runtime types                                                     *)
(* ================================================================ *)

type request_cache = {
  cache_creation_input_tokens : int;
  cache_read_input_tokens : int;
}

type input_provenance = Turn_input_provenance.t

type request_context = {
  input_tokens : int;
  cache : request_cache option;
  output_tokens : int option;
  provenance : input_provenance;
}

type host_acceptance = Accepted | Rejected of string
type execution_evidence = Captured_execution | Uncaptured_failure of string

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
    reported_context_window;
  }

type sample_turn = { run_id : string; sample_index : int; turn : int }

type attempt_capture = {
  sample_turn : sample_turn option;
  observation_id : string;
  runtime_id : string;
  keeper_name : string option;
  turn_id : int option;
  mutable next_attempt_index : int;
  mutable attempts_rev : runtime_attempt list;
  mutable interrupted : interrupted_attempt list;
}

and interrupted_attempt = { interrupted_index : int; interrupted_latency_ms : int }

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

let log_runtime_attempt_terminal (capture : attempt_capture)
    ~outcome (attempt : runtime_attempt) =
  let fields =
    identity_fields Runtime_execution
       ~observation_id:capture.observation_id ~runtime_id:capture.runtime_id
     @ [ "attempt_index", `Int attempt.attempt_index
       ; "model_id", `String public_runtime_model_label
       ; "model_label", `Null
       ; "latency_ms", Json_util.int_opt_to_json attempt.latency_ms
       ; "outcome", `String outcome
       ; "error_message", Json_util.string_opt_to_json attempt.error
       ] in
  let details = `Assoc (match capture.sample_turn with
    | None -> fields
    | Some sample -> sample_fields sample @ fields) in
  Log.Telemetry.emit Log.Info ?keeper_name:capture.keeper_name ?turn_id:capture.turn_id
    ~details
    (Printf.sprintf "runtime execution terminal: observation=%s attempt=%d outcome=%s"
       capture.observation_id attempt.attempt_index outcome)

(* #52969: a request closes the attempt it opened, found by its own index. *)
type attempt_handle = { owner : attempt_capture; index : int }

type attempt_terminal =
  | Attempt_succeeded of { latency_ms : int option }
  | Attempt_failed of { latency_ms : int option; error : string }
  | Attempt_cancelled of { latency_ms : int option }

let cancelled_attempt_error = "provider request cancelled before it returned"

let close_attempt { owner; index } terminal =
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
  Option.iter (log_runtime_attempt_terminal owner ~outcome) !closed

let interrupt_attempt { owner; index } ~latency_ms =
  owner.interrupted <-
    { interrupted_index = index; interrupted_latency_ms = latency_ms }
    :: owner.interrupted

let settle_interrupted_attempts capture terminal_of =
  let interrupted = List.rev capture.interrupted in
  capture.interrupted <- [];
  List.iter
    (fun { interrupted_index; interrupted_latency_ms } ->
       close_attempt { owner = capture; index = interrupted_index }
         (terminal_of ~latency_ms:(Some interrupted_latency_ms)))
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
  (match capture.sample_turn with
   | None -> ()
   | Some sample ->
     Log.Telemetry.emit_lazy Log.Info (fun () ->
       "Runtime sample entered its provider transport",
       `Assoc ([ "event", `String "runtime_sample_transport_started"
               ; "observation_id", `String capture.observation_id
               ; "runtime_id", `String capture.runtime_id
               ; "attempt_index", `Int index ]
               @ sample_fields sample)));
  { owner = capture; index }

let host_acceptance_to_json = function
  | None -> `Null
  | Some Accepted -> `Assoc [ "outcome", `String "accepted" ]
  | Some (Rejected error) ->
    `Assoc [ "outcome", `String "rejected"; "error_message", `String error ]

let execution_evidence_to_json = function
  | Captured_execution -> `Assoc ["status", `String "captured"]
  | Uncaptured_failure error ->
    `Assoc ["status", `String "uncaptured_failure"; "error_message", `String error]

let observe_uncaptured_failure ~runtime_id ?keeper_name ?turn_id ~error () =
  let observation_id = Agent_core.Event_bus.fresh_id () in
  let execution_evidence = Uncaptured_failure error in
  let observation = runtime_observation_of_candidates ~observation_id ~runtime_id
    ~selected_model:None ~attempt_details_source:"runtime_failure_without_capture" () in
  let details = `Assoc
    (identity_fields Observation_gap ~observation_id ~runtime_id
     @ ["execution_evidence", execution_evidence_to_json execution_evidence]) in
  Log.Telemetry.emit Log.Warn ?keeper_name ?turn_id ~details
    (Printf.sprintf "runtime failure without execution capture: observation=%s" observation_id);
  { observation with execution_evidence }

let record_host_acceptance ?keeper_name ?turn_id
    (observation : runtime_observation) acceptance =
  let outcome, level = match acceptance with
    | Accepted -> "accepted", Log.Info
    | Rejected _ -> "rejected", Log.Warn in
  let error = match acceptance with Accepted -> None | Rejected detail -> Some detail in
  let details = `Assoc
    (identity_fields Host_acceptance ~observation_id:observation.observation_id
       ~runtime_id:observation.runtime_id
     @ [ "outcome", `String outcome
       ; "error_message", Json_util.string_opt_to_json error ]) in
  Log.Telemetry.emit level ?keeper_name ?turn_id ~details
    (Printf.sprintf "runtime host acceptance: observation=%s outcome=%s"
       observation.observation_id outcome);
  { observation with host_acceptance = Some acceptance }

let record_attempt_terminal capture ~model_id:_ ~latency_ms ~error =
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

let create_attempt_capture ~runtime_id ?keeper_name ?turn_id ?sample_turn () =
  { sample_turn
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
    ?reported_context_window
    ()

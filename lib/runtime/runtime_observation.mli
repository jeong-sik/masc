(** One runtime's per-turn observation. The runtime records each provider
    attempt and materialises the result with its selected model and any
    available request context. *)

(** {1 Runtime observation types} *)

type runtime_attempt = {
  attempt_index : int;
  model_id : string;
  model_label : string option;
  latency_ms : int option;
  error : string option;
}

type request_cache = Agent_core.Types.reported_cache_usage
(** Reads and writes are independently reported. A measured zero is
    [Some 0] and an absent field remains [None]. *)

type input_provenance = Turn_input_provenance.t
(** What [input_tokens] counted: a dispatched request or a context
    estimate. See {!Turn_input_provenance}. *)

type request_context = {
  input_tokens : int;
      (** Inclusive: uncached input plus both cache components. *)
  cache : request_cache option;
      (** Reported components of [input_tokens]. [None] when neither
          component is reported or this is a whole-context estimate. *)
  output_tokens : int option;
      (** That request's output, when the runtime reports its final count
          (Codex's per-response frame). [None] when only a mid-stream
          snapshot exists (Claude Code's assistant frames). *)
  provenance : input_provenance;
      (** What [input_tokens] is: a counted request or a context estimate.
          Decides how a durable record and a reader may describe it. *)
}
(** The newest provider request of the turn: how much of the context window
    it occupied, and its output when known. A runtime that reports the
    turn's spend and the request's occupancy as two different counts (Claude
    Code's result frame vs. its assistant frames, Codex's thread count vs.
    its [last] breakdown) carries the request here, and the spend in the
    response usage under [usage_scope]. *)

type counter_request =
  { request : request_context
  ; at_input : int
  ; at_read : int
  ; at_write : int option
  ; at_output : int
  }
(** A directly measured request with the cumulative counts in its own frame. *)

type opening_request =
  | Client_request of request_context
      (** The first root assistant response that reported its input. *)
  | Counter_request of
      { conversation_id : string
      ; response_id : string
      ; previous_checkpoint : Agent_core_sha256.t option
      ; first : counter_request
      ; next_distinct : counter_request option
      }
      (** Only for the named conversation and response. Check the next
          frame only when the first repeats the resolved cursor. These
          identities are used in memory and omitted from cache receipts. *)

(** Why the Codex host selected a new thread. This describes its decision
    before dispatch, independently of any cache usage the provider reports.
    [Binding_changed] covers the whole session binding, including the tool
    definitions, native posture, account home and context message format. *)
type codex_start =
  | Ephemeral_thread
  | No_saved_thread
  | No_settled_thread
  | Recovery_restart
  | Binding_changed

val codex_start_to_string : codex_start -> string
val codex_start_of_string : string -> codex_start option

type client_session =
  | Codex_start of codex_start
  | Codex_resume of Runtime_prompt_delivery.t
  | Claude_code_session of Runtime_prompt_delivery.claude
  | Acp_session of Runtime_prompt_delivery.acp

val client_session_field : client_session -> string * Yojson.Safe.t
(** An optional field shared by redacted turn metrics and the prompt reader.
    The alternatives are mutually exclusive and contain no session id. *)

type host_acceptance =
  | Accepted
  | Rejected of string
(** The host's response contract decision, separate from runtime execution. *)

type prompt_handoff =
  | Client_prompt_sent
  | Handoff_unobserved

type execution_evidence =
  | Captured_execution
  | Uncaptured_failure of { detail : string; handoff : prompt_handoff }
(** [Uncaptured_failure] retains the runtime boundary's failure when its
    result carries no execution capture. It cannot identify provider attempts.
    An official client can separately attest that it sent its input. *)

type runtime_observation = {
  observation_id : string;
      (** Producer-owned identity shared by captured execution and host-acceptance
          events. An uncaptured failure has its own gap-observation identity. *)
  host_acceptance : host_acceptance option;
      (** [None] until the host applies its response contract. *)
  execution_evidence : execution_evidence;
  runtime_id : string;
  selected_model : string option;
      (** The model the runtime answered with, unredacted. The redacted
          metrics JSON writes it as [null]; the keeper composite view shows
          it as is. *)
  attempts : runtime_attempt list;
  attempt_details_available : bool;
  attempt_details_source : string;
  agent_core_internal_runtime_allowed : bool;
  streaming_ttfrc_ms : float option;
  streaming_inter_chunk_count : int;
  streaming_inter_chunk_avg_ms : float option;
  usage_scope : Runtime_usage_scope.t;
  request_context : request_context option;
      (** [None] when the runtime reports no occupancy apart from its
          response usage. *)
  opening_request : opening_request option;
      (** Independent of the newest context and of billable spend. *)
  client_session : client_session option;
      (** Host delivery on a completed official-client attempt. A resume
          carries its own projection and cannot inherit a start reason. *)
  reported_context_window : int option;
      (** The model window the official client reported beside
          [request_context], separate from MASC's effective context ceiling.
          The occupancy it bounds is [request_context]'s input plus output;
          it has no count of its own. *)
}
(** Per-turn runtime execution snapshot. [attempts] is in chronological
    order. [attempt_details_source] identifies the runtime's observation path.
    The cross-runtime lane position is tracked separately on
    {!Keeper_turn_driver.named_run_result}. *)

(** {1 Runtime attempt capture} *)

type sample_turn = { run_id : string; sample_index : int; turn : int }
(** The coordinates of a turn in the sampler's public output. *)

type attempt_capture
(** Mutable accumulator for one run's attempts. The runtime opens and closes
    attempts with the handles below, then materialises an observation. *)

val record_attempt_terminal :
  attempt_capture ->
  latency_ms:int option ->
  error:string option ->
  unit
(** Records one terminal provider attempt when the named runtime receives
    the provider completion directly. *)

(** {2 Attempts closed by handle} *)

type attempt_handle
(** One provider request's attempt. It closes that attempt and no other. *)

type attempt_terminal =
  | Attempt_succeeded of { latency_ms : int option }
  | Attempt_failed of { latency_ms : int option; error : string }
  | Attempt_cancelled of { latency_ms : int option }
      (** The request was cut off and returned nothing to the run. The
          attempt's [error] reads ["provider request cancelled before it
          returned"] and its terminal event has [outcome=cancelled]. *)

val open_attempt : attempt_capture -> attempt_handle
(** Opens the next attempt in [capture]. Interrupted attempts still waiting
    for a terminal close as {!Attempt_cancelled} first: the run sent another
    request, so their requests returned no error to it. *)

val with_attempt_http_counts : attempt_handle -> (unit -> 'a) -> 'a
(** Bind the sampled attempt's native POST counters around its actual transport invocation. *)

val sample_http_counts :
  attempt_capture -> Llm_provider.Http_request_observer.Dispatch_counts.snapshot option
(** The native POST phases observed across this sample turn. [None] for an ordinary capture. *)

val http_counts_to_json : Llm_provider.Http_request_observer.Dispatch_counts.snapshot -> Yojson.Safe.t

val close_attempt : attempt_handle -> attempt_terminal -> unit
(** Records the handle's terminal and emits its [runtime_execution_terminal]
    event. Close or interrupt each handle once. *)

val interrupt_attempt : attempt_handle -> latency_ms:int -> unit
(** Marks the handle's request as cut off by a cancellation at [latency_ms].
    No event is emitted yet: a body deadline cancels the request before
    AGENT_CORE turns it into the error the run returns, so the terminal waits
    for {!settle_interrupted_attempts}. *)

val settle_interrupted_attempts :
  attempt_capture ->
  (latency_ms:int option -> attempt_terminal) ->
  unit
(** Closes every interrupted attempt with the terminal built from its
    latency, then forgets them. A run calls this once when it ends. *)

val capture_has_attempts : attempt_capture -> bool
(** [true] once [capture] holds an attempt, open or terminal. A provider
    request opened it; a capture without one never reached a provider. *)

val capture_progress : attempt_capture -> string * int
(** The original observation ID and number of entries into the wrapped
    transport. The count includes interrupted attempts. *)

val create_attempt_capture :
  runtime_id:string ->
  ?keeper_name:string ->
  ?turn_id:int ->
  ?sample_turn:sample_turn ->
  unit ->
  attempt_capture
(** Start a capture with a fresh observation identity and bind its runtime.
    Specify a Keeper and turn when the caller owns those fields. For a
    sample, transport entry and terminal events carry its coordinates. *)

val runtime_observation_of_capture :
  selected_model:string option ->
  capture:attempt_capture ->
  attempt_details_source:string ->
  ?agent_core_internal_runtime_allowed:bool ->
  ?usage_scope:Runtime_usage_scope.t ->
  ?request_context:request_context ->
  ?opening_request:opening_request ->
  ?client_session:client_session ->
  ?reported_context_window:int ->
  unit ->
  runtime_observation
(** Materialises the capture's attempts and original identity without
    emitting new execution events. *)

val record_host_acceptance :
  ?keeper_name:string ->
  ?turn_id:int ->
  runtime_observation ->
  host_acceptance ->
  runtime_observation
(** Emit the host stage under the original observation identity and return an
    immutable snapshot carrying that decision. Runtime attempts are unchanged:
    a rejected deliverable is not a fabricated provider failure. *)

val host_acceptance_to_json : host_acceptance option -> Yojson.Safe.t

val observe_uncaptured_failure :
  runtime_id:string ->
  handoff:prompt_handoff ->
  ?keeper_name:string ->
  ?turn_id:int ->
  error:string ->
  unit ->
  runtime_observation
(** Retain the boundary failure with no fabricated provider attempt. Emits an
    [observation_gap] event under its own observation identity, never an
    execution terminal or a host acceptance decision. *)

val execution_evidence_to_json : execution_evidence -> Yojson.Safe.t

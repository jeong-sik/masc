(** Walks one lane: calls its candidates in order, moves on or waits when one fails, and returns the answer or the error the lane ends with. *)

(** The request a candidate composed last in one walk attempt, counted as the
    carried range line counts it: the [measure_message_bytes] sum of the
    carried messages, system prompt and tools left out (RFC-0521 §4.3). An
    official client sends its own request and a candidate refused before its
    projection ran composed none: both are [Not_composed]. *)
type composed_request =
  | Composed of { transmitted_bytes : int }
  | Scope_probe_only
      (** Only the scope check reached the provider. No native turn began. *)
  | Not_composed

(** The bytes, or ["not_composed"]. *)
val composed_request_to_string : composed_request -> string

(** The candidate error a runtime walk returned as the lane's error, with the
    candidate that produced it. [origin_runtime_id] can differ from the
    candidate the walk ended on: on an exhausted lane a typed context overflow
    observed on an earlier candidate outranks a later recoverable error, and
    the lane returns that overflow. A wait learned during a later check
    also retains the last transmitted attempt as the failure owner. Reported through
    [on_runtime_lane_terminal_error] on every walk that returns a candidate's
    error; a lane with no candidates returns its own error and reports
    nothing. *)
type lane_terminal_error =
  { origin_runtime_id : string
  ; origin_attempt : int
  ; lane_error : Agent_core.Error.t
  ; failure_release_at : float option
    (** Absolute expiry of this response, including a local fallback
        when the provider gave no date. Only the route establishes who
        stated the time. *)
  ; checkpoint_after : Agent_core.Checkpoint.t option
  ; last_composed_request : composed_request
    (** What [origin_attempt] composed last, read when that attempt ended. *)
  ; held : Keeper_runtime_walk_evidence.held list
    (** The candidates the walk ended without calling, each inside the time
        its provider stated (RFC-provider-path-rest 6.1, K5), in walk order.
        They follow the last candidate the walk called, which is
        [origin_runtime_id] unless an earlier context overflow or a wait
        learned after transmission preserved an earlier failure. Empty when the walk ended for another reason. *)
  ; stated_paths : Runtime_candidate_standing.stated_path list
  ; checked_waits : Keeper_runtime_walk_evidence.held list
    (** The walk learned these provider waits while checking candidates
        without sending the turn. In check order, separately from uncalled
        candidates and independent of whether this input can be deferred. *)
  }

(** Where a chat operation's turn started, which says what the operation can
    go back to when the turn fails before it saves anything.
    - [From_admitted_input]: the turn ran the operation's admitted input.
      [on_input_restart] answers whether a stalled turn runs that input again;
      [false] leaves the failure as it is.
    - [From_runtime_retry]: the turn resumed a runtime retry whose checkpoint
      {!Keeper_direct_runtime_continuation.load} checked against the
      operation's original input and effects and saved as the session's
      current checkpoint. A request that was not sent changes nothing in that
      checkpoint, so the operation waits on it again.
    - [From_other_continuation]: the turn resumed a native session, a Gate
      approval or an official checkpoint continuation. Neither way back
      applies. *)
type operation_start =
  | From_admitted_input of { on_input_restart : unit -> bool }
  | From_runtime_retry
  | From_other_continuation

(** How the lane that dispatched a turn continues after the turn fails.
    - [Resume_operation_checkpoint]: the chat lane. The named operation resumes
      from its latest saved checkpoint, so tool results it saved are not run
      again. It carries the operation because only a lane that has one can
      resume: the heartbeat lane runs no chat operation, and a cycle that
      resumed a path this way would never end. The driver reports the
      operation when it defers one to the path it failed on. A turn that saved
      a checkpoint resumes from it. A turn that saved none goes back to where
      it started: a stalled turn from [From_admitted_input] runs the input
      again, and a turn from [From_runtime_retry] whose request was not sent
      waits on the checkpoint it resumed.
    - [Restart_cycle]: the heartbeat lane. The next cycle is a new turn. *)
type failure_continuation =
  | Resume_operation_checkpoint of
      { operation_id : Keeper_operation_id.t
      ; start : operation_start
      }
  | Restart_cycle

(** Where a lane walk hands the suffix a failed turn defers to, and how that
    lane continues. A walk without one defers nothing. *)
type runtime_retry_deferral =
  { continuation : failure_continuation
  ; on_deferred : Keeper_walk_order.deferred_runtime_lane -> unit
  }

type runtime_attempt_candidate =
  | Resolved_runtime of Runtime_instance.t
  | Missing_runtime of string

val past_input_limit_of_deferral :
  runtime_retry_deferral option -> Keeper_turn_input_limit.past_input_limit

type spare_entry =
  | Own_candidates_behind
  | Own_candidates_did_not_answer

val spare_entry_to_string : spare_entry -> string

val model_retry_same_account : Runtime_instance.t -> Runtime_instance.t -> bool

val model_retry_same_endpoint :
  current:Llm_provider.Provider_config.t -> Llm_provider.Provider_config.t -> bool

val model_retry_candidate_admitted :
  tool_requirement:Keeper_required_tools.t -> Runtime_instance.t ->
  Llm_provider.Provider_config.t -> bool

val lane_should_retry :
  dispatch:Keeper_attempt_dispatch.t -> is_last:bool -> allow_retry:bool ->
  allow_accept_no_progress_retry:bool -> Agent_core.Error.t -> bool

val read_runtime_usage_after_account_refusal : Runtime_instance.t -> unit

val attempt_runtime_candidates :
  ?pre_tool_rejects:'a list ref ->
  ?allow_retry:(runtime_id:string -> attempt:int -> Agent_core.Error.t -> bool) ->
  ?allow_accept_no_progress_retry:(runtime_id:string -> attempt:int -> Agent_core.Error.t -> bool) ->
  ?retry_deferral:runtime_retry_deferral -> ?tool_results_saved:(unit -> bool) ->
  ?attempt_continuation:(dispatch:Keeper_attempt_dispatch.t -> Agent_core.Error.t -> Runtime_attempt_dispatch.continuation) ->
  ?on_attempt_error:(runtime_id:string -> attempt:int -> dispatch:Keeper_attempt_dispatch.t -> Agent_core.Error.t -> unit) ->
  ?on_lane_terminal_error:(lane_terminal_error -> unit) ->
  ?composed_request_of:(attempt:int -> composed_request) -> ?provider_answered:('b -> bool) ->
  ?quota_scope_of:('c -> Runtime_quota_window.scope option) ->
  ?candidate_backpressure_of:('c -> Runtime_candidate_backpressure.candidate option) ->
  ?candidate_dispatchable:('c -> bool) -> ?read_usage_after_account_refusal:('c -> unit) ->
  ?member_of:('c -> Keeper_walk_order.resumed_member) ->
  ?on_attempt_context:(has_remaining_candidates:bool -> unit) ->
  ?on_callable_fallback:(has_callable_fallback:bool -> unit) ->
  walk_owner:Keeper_walk_owner.walk_owner -> runtime_id:string ->
  runtime_id_of:('c -> string) ->
  emit_runtime_manifest:(?status:string -> ?decision:Yojson.Safe.t -> Keeper_runtime_manifest.event_kind -> unit) ->
  run_attempt:(on_model_retry:('c -> unit) -> idx:int -> runtime_id:string -> 'c -> (('b, Agent_core.Error.t) result * Agent_core.Checkpoint.t option * Keeper_provider_attempt_effect.t * Keeper_attempt_dispatch.t) * Float.t * Float.t option) ->
  'c list -> ('b, Agent_core.Error.t) result

val runtime_candidate_missing_error : string -> Agent_core.Error.t

val resolve_runtime_candidate : string -> (Runtime_instance.t, Agent_core.Error.t) result

val resolve_runtime_candidate_for_attempt :
  ?on_missing:(unit -> unit) -> string -> (Runtime_instance.t, Agent_core.Error.t) result

val resolve_runtime_candidates :
  string list -> (Runtime_instance.t list, Agent_core.Error.t) result

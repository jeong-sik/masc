(** Walks one lane: calls its candidates in order, moves on or waits when one fails, and returns the answer or the error the lane ends with. *)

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
  ; last_composed_request : Keeper_composed_request.t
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

type runtime_attempt_candidate =
  | Resolved_runtime of Runtime_instance.t
  | Missing_runtime of string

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

(** Whether the next candidate may serve the turn that this one failed: every
    [should_try_next] predicate in its order, then the HTTP fallback through
    [Runtime_attempt_fsm.should_try_next]. The route/walk agreement test calls
    this instead of re-typing the predicate chain, so a predicate added to the
    chain is part of the comparison without a test edit. *)
val another_may_serve : dispatch:Keeper_attempt_dispatch.t -> Agent_core.Error.t -> bool

val read_runtime_usage_after_account_refusal : Runtime_instance.t -> unit

(** What one attempt left. *)
type 'value attempted =
  { result : ('value, Agent_core.Error.t) result
  ; checkpoint_after : Agent_core.Checkpoint.t option
  ; effect_disposition : Keeper_provider_attempt_effect.t
  ; contact : Keeper_attempt_dispatch.contact
  ; composed : Keeper_composed_request.t
  ; observed_at : float
  ; quota_reset_at : float option
  }

type ('candidate, 'value) t =
  { lane_id : string
  ; walk_owner : Keeper_walk_owner.walk_owner
  ; standing : 'candidate Keeper_walk_standing.t
  ; read_usage_after_account_refusal : 'candidate -> unit
  ; run_attempt :
      ahead:Keeper_walk_standing.ahead
      -> on_model_retry:('candidate -> unit)
      -> idx:int
      -> runtime_id:string
      -> 'candidate
      -> 'value attempted
    (** [on_model_retry] names the model of the same account that the attempt
        goes on with. That model then owns the answer and leaves the rest of
        the walk. *)
  ; provider_answered : 'value -> bool
  ; pre_tool_reject_count : unit -> int
  ; attempt_continuation :
      dispatch:Keeper_attempt_dispatch.t
      -> Agent_core.Error.t
      -> Runtime_attempt_dispatch.continuation
        (** Reads the turn input dispatch. A remote check alone has not sent the turn. *)
  ; allow_retry : runtime_id:string -> attempt:int -> Agent_core.Error.t -> bool
  ; tool_results_saved : unit -> bool
    (** Whether the attempt that just failed saved tool results. *)
  ; retry_deferral : Keeper_walk_deferral.t option
  ; on_attempt_error :
      runtime_id:string
      -> attempt:int
      -> dispatch:Keeper_attempt_dispatch.t
      -> input_dispatch:Keeper_attempt_dispatch.t
      -> Agent_core.Error.t
      -> unit
  ; on_lane_terminal_error : lane_terminal_error -> unit
  ; emit_runtime_manifest : Keeper_walk_deferral.emit_manifest
  }

(** Calls the candidates in order until one answers. {!Runtime_walk_laws.next_step}
    says what a failed attempt leads to.

    A walk that stops before its last candidate, on a failure that candidate may
    not share, defers the [Untried] candidates it did not reach, and defers no
    suffix when it reached none. With [Restart_cycle] a fenced attempt defers
    them too: the fence ends this turn, and the next one asks them first, unless
    they rest.

    With [Resume_operation_checkpoint] the walk defers a candidate to itself
    only when no [Untried] candidate is left to defer to, [tool_results_saved]
    reads [true], and the failure's route passes with time. A turn that started
    [From_runtime_retry] also defers to itself when it reads [false] and the
    connection did not open, a count stalled before generation, or a
    preflight check alone learned a provider wait. These paths did not
    send the turn. A later wait preserves the earlier path's recovery. An attempt fenced with
    [Observation_unavailable] defers to itself on the same terms, even with
    candidates left: the fence stops the hand-over, not the resume. *)
val run : ('candidate, 'value) t -> 'candidate list -> ('value, Agent_core.Error.t) result

val runtime_candidate_missing_error : string -> Agent_core.Error.t

val resolve_runtime_candidate : string -> (Runtime_instance.t, Agent_core.Error.t) result

val resolve_runtime_candidate_for_attempt :
  ?on_missing:(unit -> unit) -> string -> (Runtime_instance.t, Agent_core.Error.t) result

val resolve_runtime_candidates :
  string list -> (Runtime_instance.t list, Agent_core.Error.t) result

(** The end of a chat request's turn: from what the runtimes left behind to
    what the person who asked gets. *)

(** What the runtimes left behind. *)
type run =
  { settlement : Keeper_agent_run.turn_settlement
  ; latency_ms : int
  ; turn_ctx_cell : Keeper_tool_call_log.turn_ctx_cell
  ; world_observation : Keeper_world_observation.world_observation
  ; repetition : Keeper_repetition_scope.Execution.t
  ; asked_approvals : string list  (** The approvals the run stopped for. *)
  ; deferred_lane : Keeper_walk_order.deferred_runtime_lane option
      (** The lane a failed run left the request to. *)
  ; lane_terminal_error : Keeper_lane_walk.lane_terminal_error option
      (** The model's error the walk ended on. *)
  ; runtime_attempt_errors : Keeper_unified_turn_types.runtime_attempt_error list
      (** Every model that failed, in walk order. *)
  ; last_checkpoint : (Keeper_turn_history.snapshot, string) result option
      (** The last history a runtime kept, also when the run failed after it. *)
  ; asked_to_start_over : bool
      (** The run stalled with nothing saved, and may run again from its input. *)
  }

val settle :
  ctx:_ Keeper_types_profile.context ->
  on_continuation_committed:(unit -> unit) ->
  progress:Progress.Tracker.t ->
  Keeper_direct_turn_start.t ->
  run ->
  Keeper_request_outcome.t
(** Every way out counts the turn, commits what it spent and then restores a
    keepalive that stopped. [on_continuation_committed] is called once the
    request is saved to go on later. *)

(** A way out without the run's answer. *)
type ending =
  { outcome : Keeper_request_outcome.t
  ; failed_with : Agent_core.Error.t option
      (** The run's error, when the turn counts as failed. *)
  }

module For_testing : sig
  (** Finish an ending after spend commit, with the failure writer and
      keepalive supplied by the caller. *)
  val close :
    record_failure:(Agent_core.Error.t -> unit) ->
    restore_keepalive:(unit -> unit) ->
    ending -> Keeper_request_outcome.t

  (** How a request whose approval was decided ends after a failed run. [Ok]: it
      goes on or ends like any other. [failed_run_end] is
      {!Keeper_direct_gate_continuation.failed_run_end}; a test passes its own
      to read a session record that cannot be loaded. *)
  val decision_ending :
    keeper_name:string ->
    turn_ref:Ids.Turn_ref.t ->
    failed_run_end:
      (run_error:Agent_core.Error.t ->
       'decided ->
       (Keeper_direct_gate_continuation.request_end, string) result) ->
    decided:'decided option ->
    result:('ok, Agent_core.Error.t) result ->
    (unit, ending) result
end

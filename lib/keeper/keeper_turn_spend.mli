(** What each dispatched attempt of one Keeper turn reported about its spend,
    kept per attempt in the order the attempts started. The reports are read
    while the turn runs, so a turn that fails, and an attempt that lost to a
    later one, still has them. The Keeper resolves them after the turn.

    A reading is one thing a spend is resolved from: a client conversation's
    newest count, one client turn's total, or one Agent Core response. *)

type count_after =
  | Count_continues
  | Count_restarts_from_zero
      (** The client replaced the conversation's count after this reading (a
          Codex context-window fill). The reading's count is the last one the
          conversation reached; the next count of that conversation starts
          from zero. *)

type task_attribution = Recorded_task of string option | Conflicting_tasks

type reading =
  { reading_index : int
        (** Position in its attempt, from 0. With the attempt's
            [lane_attempt_index] it names the reading within the turn: an
            official client can number two client turns of one attempt alike
            (a shrink retry that restarted the session starts again at 1). *)
  ; response_id : string
        (** The newest client turn or response the reading counts. *)
  ; ordinal : int
        (** The official turn, or the Agent Core response ordinal. *)
  ; model : string
  ; basis : Keeper_usage_resolution.basis
  ; observation : Keeper_usage_resolution.sample option
        (** [None] when the reading counted nothing. *)
  ; count_after : count_after
  ; task : task_attribution
  }

val task_id : reading -> string option
(** The observed Task binding. Conflicting bindings on the same coalesced
    reading leave it unassigned. *)

type attempt =
  { routing_run_id : string
  ; runtime_id : string
  ; lane_attempt_index : int
  ; prompt_capture_id : Agent_core_sha256.t option
        (** This attempt's first-round preparation, if the row was written. *)
  ; readings : reading list  (** In the order they were first seen. *)
  }

type t

(** A report that arrived when no attempt had started. *)
type unplaced = No_attempt_started

val empty : t

val start_attempt
  :  t
  -> routing_run_id:string
  -> runtime_id:string
  -> lane_attempt_index:int
  -> t

val record_prompt_capture : t -> Agent_core_sha256.t option -> (t, unplaced) result
(** A new attempt starts with no receipt. If the same attempt prepares
    again, even a failed capture replaces the earlier receipt. *)

val final_prompt_capture : attempt list -> Agent_core_sha256.t option
(** The final attempt owns the turn even when it emitted no usage. *)

(** A conversation-cumulative count updates that conversation's reading, so
    a repeated frame changes nothing. After a replaced count, the
    conversation's next count opens a new reading that resumes from zero.
    Any other count is its own client turn, keyed by [response_id]. *)
val observe_client_report : ?task_id:string -> t -> Keeper_client_usage_report.t -> (t, unplaced) result

(** One Agent Core response, one reading. [None] usage is a response that
    counted nothing. *)
val observe_agent_core_response
  :  ?task_id:string
  -> t
  -> response_id:string
  -> ordinal:int
  -> model:string
  -> Keeper_usage_resolution.sample option
  -> (t, unplaced) result

val attempts : t -> attempt list

(** One reading, resolved, with the attempt it belongs to. *)
type resolved =
  { routing_run_id : string
  ; runtime_id : string
  ; lane_attempt_index : int
  ; reading : reading
  ; resolution : Keeper_usage_resolution.t
  }

(** Resolves every reading in the order the attempts started and the
    readings were seen, each against that runtime and conversation's cursor,
    so its deltas add up to its last count minus the cursor the turn
    started from. A reading whose count was replaced leaves its conversation's
    cursor at zero, where the next count starts. *)
val resolve
  :  cursor:Keeper_usage_resolution.cursors
  -> observed_at:float
  -> attempt list
  -> resolved list * Keeper_usage_resolution.cursors

(** A successful turn's readings, resolved in order: the one its result
    reports, every other, and the cursor they leave. *)
type turn_resolution =
  { turn_reading : resolved option
        (** The last attempt's last reading: the thread, client turn or
            response the result ended on. [None] when that attempt read
            nothing. *)
  ; other_readings : resolved list
        (** Every earlier conversation or response of that attempt, and
            every attempt that lost to it: spend beside the turn's. *)
  ; cursor : Keeper_usage_resolution.cursors
  }

val resolve_turn
  :  cursor:Keeper_usage_resolution.cursors
  -> observed_at:float
  -> attempt list
  -> turn_resolution

val confirm_counter :
  turn_resolution ->
  settlement:Keeper_official_client_session_store.t option ->
  terminal_usage:Agent_core.Types.api_usage option ->
  Keeper_usage_resolution.cursors
(** Certify the winning cursor for a later resume only when the
    response and its final stream reading agree with the exact settled
    session and turn. Host stops and uncommitted turns cannot certify it.
    Does not add or subtract any spend. *)

val cost_coverage
  :  resolved:resolved list
  -> attempt list
  -> (Keeper_cost_coverage.t, Keeper_cost_coverage.error) result
(** Count actual resolved readings once, including losing attempts, and started
    attempts with no reading. Pass the complete resolved list, never a synthetic
    winner resolution. Missing price and unresolved usage are distinct facts. *)

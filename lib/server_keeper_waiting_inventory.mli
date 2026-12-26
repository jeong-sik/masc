(** Fleet observations combine per-store reads made at different times.
    In particular an earlier queue can change while a later owner is busy.
    The actions reported here are suggestions, never authority to act on
    a previously observed entry. *)

val dashboard_json : caller:Keeper_access.caller -> Workspace.config -> Yojson.Safe.t
(** Cross-subsystem keeper waiting/deferred read model for dashboard tools,
    holding what [caller] may read: the Keepers [caller] holds [Private_read]
    on, the schedules {!Tool_schedule.schedule_readable_by} admits, and the
    operator confirmations of {!confirm_shown_to}. Every count comes from
    those rows alone. It does not overwrite fleet-wide waiting metrics.
    This parent-library module is shared by server and tool entrypoints; it may
    join MASC stores, but it does not add a dashboard dependency to lower
    keeper/runtime libraries. *)

val health_json : Workspace.config -> Yojson.Safe.t
(** Compact health projection from the same typed inventory snapshot. Normal
    waiting does not imply a fault. Unreadable sources, unavailable deadline
    observation, and a schedule recovery mirror make completeness unknown;
    explicitly observed counts remain available. No payloads or raw storage
    errors are exposed. *)

val health_placeholder : status:Health_status.t -> Yojson.Safe.t
(** No inventory has been observed: all counts remain unknown. The caller
    supplies the background snapshot's grade, including warming/error. *)

val dashboard_json_for_keeper :
  caller:Keeper_access.caller -> Workspace.config -> keeper_name:string -> Yojson.Safe.t
(** The same typed projection narrowed to one keeper for latency-sensitive
    detail surfaces. The surface has judged that [caller] may read that keeper.
    A schedule that this keeper made is here when
    {!Tool_schedule.schedule_readable_by} admits it: the keeper it wakes can be
    one that [caller] may not read. An operator confirmation of the whole
    workspace, or one that names the keeper, is here when {!confirm_shown_to}
    admits it. It does not overwrite fleet-wide waiting metrics. *)

val confirm_shown_to :
  caller:Keeper_access.caller -> Workspace_hooks.operator_pending_confirm_request -> bool
(** Whether [caller] sees a staged operator action. Only an administrator
    confirms one, so it takes {!Keeper_access.holds_admin}; without that an
    answer does not say either that the store of these actions failed. An
    action that names a Keeper takes the right to read that Keeper too, unless
    the Keeper is not registered: no other reader could find it. *)

type waiting_source =
  | Event_queue_pending
  | Chat_operation_queued
  | Chat_operation_running
  | Hitl_pending
  | Schedule_waiting
  | Owner_shutdown
  | Operator_pending_confirm
  | Runtime_quota_spent
      (** Every candidate of the Keeper's route has spent its quota window, so
          the Keeper cannot dispatch until the earliest reset (RFC-0484). *)
  | Read_error
  | Observation_unavailable

type wake_producer =
  | Board_dispatch
  | Board_attention_judge
  | Keeper_owner_actor
  | Keeper_supervisor
  | Connector_attention_hook
  | Hitl_resolution_hook
  | Keeper_ask_answer
  | Schedule_store
  | Schedule_runner
  | Operator_pending_confirm_store
  | Completion_authority
  | Keeper_task_cancellation
  | Keeper_workspace_message
  | Keeper_delegate
  | Keeper_composition
  | Keeper_fork
  | Keeper_check_run
  | Patchbay_runtime
  | Read_model_reader

val source_to_string : waiting_source -> string
(** The name the dashboard read gives a row's [source]. *)

val wake_producer_to_string : wake_producer -> string
(** The name the dashboard read gives a row's [wake_producer]. *)

type row_bearing =
  | Holds_state  (** The row puts its Keeper in [waiting] or [deferred]. *)
  | Listed_only
      (** The row is listed and puts the Keeper in no state: a reservation
          whose time has not come. Nothing waits on it yet, so its [since] is
          [None] and no wait age counts it. *)

type next_action =
  | Inspect_queue_snapshot
  | Inspect_keeper_owner
  | Keeper_owner_start_fifo_head
  | Keeper_owner_settle_operation
  | Restart_keeper_owner
  | Inspect_keeper_shutdown_record
  | Operator_resolve_hitl
  | Repair_external_attention_store
  | Operator_confirm_action
  | Repair_schedule_ledger
  | Repair_operator_pending_confirms
  | Repair_keeper_meta_store
  | Assign_a_route_with_open_quota
  | Assign_a_runtime
      (** The Keeper's owner has given it no Runtime yet, so it takes nothing
          from its queue. *)
  | Reset_runtime_state
  | Wait_for_keeper_shutdown
  | Inspect_keeper_shutdown_reconciliation
  | Inspect_blocked_keeper_shutdown
  | Retry_keeper_shutdown_completion
  | Inspect_keeper_shutdown_completion
  | Inspect_keeper_shutdown_fence
  | Wait_until_due
  | Schedule_runner_dispatch
  | Await_schedule_completion
  | Keeper_drain_event_queue
  | Operator_start_keeper
  | Wait_for_observation_recovery
  | Switch_to_workspace
  | Repair_workspace_path
  | No_next_action

val next_action_to_string : next_action -> string

type keeper_state =
  | Idle
  | Busy
  | Waiting
  | Deferred

type waiting_row =
  { keeper_name : string option
  ; source : waiting_source
  ; bearing : row_bearing
  ; waiting_on : string
  ; what : string
  ; wake_producer : wake_producer
  ; since : float option
  ; due_at : float option
  ; next_action : next_action
  ; detail : Yojson.Safe.t
  }

type keeper_turn_waiting =
  { keeper_name : string
  ; state : keeper_state
  ; waiting_count : int
  ; state_holding_count : int
  ; sources : (string * int) list
  ; since : float option
  ; due_at : float option
  ; waiting_heads : waiting_row list
  }

(** [waiting_count] counts every row, [state_holding_count] the rows that
    contribute to [state], [sources] the rows of each source. [waiting_heads]
    is the first row of each (source, wake producer) pair in inventory
    order. No field counts from the read's clock. *)

type turns_waiting =
  | Waiting_by_name of (string * keeper_turn_waiting) list
  | Waiting_unavailable of
      { keeper_names : string list
      ; errors : waiting_row list
      }
      (** A source every Keeper shares is unreadable, its deadline observer is
          unavailable, or the schedule ledger is observed only through its
          recovery mirror. Errors of one Keeper stay in that Keeper's rows. *)

val keeper_turns_by_name :
  caller:Keeper_access.caller -> Workspace.config -> (turns_waiting, string) result
(** Every Keeper's waiting from one name census, in [String.compare] order.
    A Keeper's rows are for a reader who may read that Keeper, so the surface
    leaves out the others. The schedules in them are those
    {!Tool_schedule.schedule_readable_by} admits for [caller], each in the row
    of the Keeper that made it, or of the one it wakes when [caller] may not
    read the maker. The operator confirmations are those of
    {!confirm_shown_to}.
    [Error] means the census itself could not be read. The scan runs on the
    domain pool, and calls that overlap share it, whoever calls: a call that
    arrives before the scan starts takes its answer, and one that arrives later
    waits for the next scan. Call it from the request's fiber, not from a pool
    worker. *)

type keeper_summary =
  { keeper_count : int
  ; waiting_keeper_count : int
  ; keeper_rows : waiting_row list
        (** Every row a Keeper owns, in inventory order. *)
  ; unowned_rows : waiting_row list  (** The rows no Keeper owns. *)
  ; oldest_since : float option
        (** When the oldest row that holds state began. *)
  ; oldest_age_seconds : float option
        (** Its age at the time of the read, never negative. *)
  }
(** What {!dashboard_json_for_keeper} reports as counts, rows and the oldest
    age, from the same snapshot, without the per-row detail. *)

val keeper_summary_for_keeper :
  caller:Keeper_access.caller -> Workspace.config -> keeper_name:string -> keeper_summary
(** The typed counterpart of {!dashboard_json_for_keeper}. *)

module For_testing : sig
  val health_json_with_pending_reader :
    read_pending:
      (base_path:string ->
      ( Keeper_approval_queue_rules_types.pending_approval list
      , Keeper_approval_queue_result.storage_error )
      result) ->
    Workspace.config ->
    Yojson.Safe.t

  val dashboard_json_with_pending_reader :
    read_pending:
      (base_path:string ->
      ( Keeper_approval_queue_rules_types.pending_approval list
      , Keeper_approval_queue_result.storage_error )
      result) ->
    Workspace.config ->
    Yojson.Safe.t

  (** Pending external-attention items grouped for display: one row per
      (urgency, source, conversation), the oldest member anchoring the row.
      Exposed for the grouping tests; production reads go through
      [dashboard_json]. *)

  (** Pending queue selections with repeated stimuli folded: Connector_attention
      and Tool_result_ready into one row per urgency, Schedule_due into one row
      per schedule. Exposed for the grouping tests; production reads go
      through [dashboard_json]. *)
  val rows_for_queue_snapshot :
    keeper_name:string ->
    source:waiting_source ->
    next_action:next_action ->
    Keeper_event_queue_state.pending_selection list ->
    waiting_row list

  (** One Keeper's row of [keeper_turns_by_name]. *)
  val keeper_turn_waiting :
    string -> busy:bool -> waiting_row list -> keeper_turn_waiting
end

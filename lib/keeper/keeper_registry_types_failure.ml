(* Keeper_registry_types_failure — failure reason types and helpers.
   Extracted from keeper_registry_types.ml during godfile decomposition.
   Contains the failure_reason ADT and its cohort key. *)

(** Issue #18901: Cause carried inside [Fiber_unresolved].
    Forces emit sites to distinguish graceful shutdown (SIGTERM/SIGINT
    racing the supervisor finally) from genuine missed-resolution.
    Without this payload both collapsed into a single ERROR-level
    crash_log row and supervisor pause cohort, inflating the 24h
    "27 keeper crashes" count to 100% noise on shutdown days. *)
type fiber_drop_cause =
  | Graceful_shutdown
  (** Supervisor saw shutdown in progress (flag, cancel context, or
            explicit shutdown reason). Emitted at INFO severity, does not
            authorize a lifecycle transition or trigger runtime enrichment. *)
  | Cancelled_by_parent
  (** Fiber observed [Eio.Cancel.Cancelled] from a parent switch
            (supervisor restart, sibling failure propagating cancel)
            while shutdown was not in progress. Operationally a transient
            cancel that the supervisor itself triggered. Emitted at WARN
            severity as a separate cohort from [Unexpected], the genuine
            missed-resolution bug. *)
  | Unexpected
  (** Fiber finally ran with [resolved=false] outside any shutdown
            context and without a parent cancellation signal. Genuine
            missed-resolution bug. Emitted at ERROR severity. Drives the
            existing [cohort=fiber_unresolved] supervisor pause path. *)

(* Why the latest turn failed, or why the fiber ended. A workspace heartbeat
   failure is not one of these: it is the separate [heartbeat_failure]
   observation, so a turn outcome never clears or overwrites it and a
   heartbeat never overwrites a typed turn cause. *)
type failure_reason =
  | Turn_consecutive_failures of int
  | Provider_runtime_error of
      { code : string
      ; detail : string
      ; runtime_id : string option
      ; agent_core_timeout : Keeper_turn_terminal_code.agent_core_timeout option
          (** Typed timeout observation carried from the terminal code;
              [Some] only on the Provider_error
              construction path where the original agent-core error was in
              hand. Lets consumers classify timeouts without re-parsing
              [code]. [None] on rehydrated or non-agent-core paths. *)
      ; reason : Keeper_meta_contract.runtime_exhaustion_reason option
          (** Typed runtime-exhaustion reason, [Some] only on the
              runtime-exhausted construction path
              ([keeper_unified_turn_types.registry_failure_reason_of_internal_error]).
              Lets consumers read the typed reason instead of reparsing
              [code]. [None] for non-exhaustion provider/runtime errors. *)
      ; fenced_empty_turn_runtime : string option
          (** Runtime id of a fenced provider attempt whose cause is the
              typed empty assistant turn
              ([Keeper_internal_error.fenced_cause_empty_no_progress = [Some true]]).
              [Some] only on the fenced-empty-turn construction path
              ([keeper_unified_turn_types.registry_failure_reason_of_internal_error]).
              Lets the status bridge lead with the operator's next action
              without re-parsing [detail]. [None] for every other
              provider/runtime error, including fenced failures whose cause
              is not an empty turn. *)
      }
  | Turn_effect_review of
      { reason : Keeper_terminal_reason.effect_review_reason
      ; code : string
      ; runtime_id : string option
      ; detail : string
      }
  (** A new turn may run while a person checks the previous attempt's effect.
      [code] is the original terminal code. [detail] is for display only. *)
  | Turn_configuration_error of
      { code : string
      ; field : string option
      ; detail : string
      }
  (** A typed Agent Core configuration error that cannot recover without a
      configuration or process-environment change. Kept separate from
      provider runtime failures so health can require operator action without
      parsing rendered error text. *)
  | Fiber_unresolved of fiber_drop_cause
  (** Fiber exited without resolving [done_r].
          Issue #18901: cause payload distinguishes graceful shutdown
          artifacts (SIGTERM/SIGINT during turn — INFO severity, no
          runtime) from genuine missed-resolution bugs (ERROR severity,
          runtime attempt enrichment + per-Keeper restart). Compile-time
          exhaustive match forces the emit site to commit to a cause
          rather than letting a race between [Shutdown.is_shutting_down_global]
          flag and fiber finally collapse both into the same telemetry. *)
  | Exception of string
  | Operator_interrupt

(* Consecutive failed turns, counted across every lane. [count] is at least
   one: no failure is [None] on the entry. [since] is when this streak
   started; [None] when the count was restored from the durable streak at
   boot, whose store keeps only the count. *)
type turn_failure_streak =
  { count : int
  ; since : float option
  }

(* Consecutive failed workspace heartbeats. It is written only by the
   heartbeat chores and cleared only when presence recovers. *)
type heartbeat_failure =
  { consecutive : int
  ; first_failed_at : float
  ; last_failed_at : float
  }

let failure_reason_to_string = function
  | Turn_consecutive_failures n -> Printf.sprintf "turn_consecutive_failures(%d)" n
  | Turn_effect_review { code; detail; _ } ->
    Printf.sprintf "%s(%s:%s)" Keeper_turn_disposition.effect_review_kind code detail
  | Provider_runtime_error { code; detail; runtime_id = _ } ->
    Printf.sprintf "provider_runtime_error(%s:%s)" code detail
  | Turn_configuration_error { code; field; detail } ->
    let field = Option.fold field ~none:"" ~some:(Printf.sprintf " field=%s") in
    Printf.sprintf "turn_configuration_error(%s:%s%s)" code detail field
  | Fiber_unresolved Graceful_shutdown -> "fiber_unresolved(graceful_shutdown)"
  | Fiber_unresolved Cancelled_by_parent -> "fiber_unresolved(cancelled_by_parent)"
  | Fiber_unresolved Unexpected -> "fiber_unresolved(unexpected)"
  | Exception s -> Printf.sprintf "exception(%s)" s
  | Operator_interrupt -> "operator_interrupt"
;;

(** Keeper cycle execution with error-class handling. *)

type cycle_outcome =
  | Completed of { meta : Keeper_meta_contract.keeper_meta }
  | Checkpointed of { meta : Keeper_meta_contract.keeper_meta }
  | Rolled_over of { meta : Keeper_meta_contract.keeper_meta }
      (** {!Keeper_unified_turn.Turn_rolled_over}: the next cycle runs at once
          and takes the same inputs (RFC
          turn-rolls-over-when-one-turn-overflows-the-window, R4, R6). *)
  | Input_required of Keeper_meta_contract.keeper_meta
  | Cancelled of Keeper_meta_contract.keeper_meta
  | Skipped of Keeper_meta_contract.keeper_meta
  | Failed of
      { meta : Keeper_meta_contract.keeper_meta
      ; failure : Keeper_unified_turn.turn_failure
      }
  | Rested of
      { meta : Keeper_meta_contract.keeper_meta
      ; rest : Keeper_turn_driver.provider_rest
      ; deferred_runtime_lane : Keeper_turn_driver.deferred_runtime_lane option
      }
      (** {!Keeper_unified_turn.Turn_rested}: the Keeper rests until
          [rest.release_at] and records no turn status. *)

val turn_disposition : cycle_outcome -> Keeper_reaction_ledger.Turn_disposition.t
(** How the cycle ended, for evidence that has to name the outcome without
    carrying the whole variant. Exhaustive over {!cycle_outcome}: a new way for
    a turn to end has to be named here rather than falling into a catch-all
    that would report it as one of the others. *)

val meta : cycle_outcome -> Keeper_meta_contract.keeper_meta
(** Metadata projection for callers that must continue the heartbeat state
    machine independently of whether the turn completed, failed, or was not
    admitted.  Queue ownership must inspect the full {!cycle_outcome}; this
    projection alone is never completion evidence. *)

val deferred_runtime_lane :
  cycle_outcome -> Keeper_turn_driver.deferred_runtime_lane option

val recorded_pulse : turn_started:bool -> cycle_outcome -> bool
(** Whether an opened turn with this disposition has a terminal pulse. *)

val run_keeper_cycle
  :  admission_token:Keeper_turn_dispatch_authority.token
  -> ?on_turn_started:(unit -> unit)
  -> ?record_pulse:bool
  -> ?deferred_runtime_lane:Keeper_turn_driver.deferred_runtime_lane
  -> ?on_deferred_runtime_consumed:(unit -> unit)
  -> ?event_bus:Agent_core.Event_bus.t
  -> ?hitl_resolutions:Keeper_hitl_resolution_batch.t
  -> ctx:_ Keeper_types_profile.context
  -> meta_after_triage:Keeper_meta_contract.keeper_meta
  -> stop:bool Atomic.t
  -> obs:Keeper_world_observation.world_observation
  -> turn_decision:Keeper_world_observation.keeper_cycle_decision
  -> shared_context:Agent_core.Context.t
  -> turn_input:Keeper_heartbeat_source_batch.turn_input
  -> unit
  -> cycle_outcome

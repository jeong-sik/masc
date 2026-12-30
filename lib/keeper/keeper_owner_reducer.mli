(** Pure state transition core for one Keeper owner.

    This module contains no locks, fibers, persistence calls, clocks, or
    callbacks.  Metadata changes are a closed command set: callers cannot
    submit an arbitrary [keeper_meta -> keeper_meta] function. *)

type usage_delta =
  { turns : int
  ; input_tokens : int
  ; output_tokens : int
  ; total_tokens : int
  ; cost_usd : Keeper_cost_coverage.t
  ; last_turn_ts : float
  ; last_input_tokens : int
  ; last_output_tokens : int
  ; last_total_tokens : int
  ; last_usage_reported_at : float option
  ; last_latency_ms : int
  }

type turn_counter_deltas =
  { proactive_count : int
  ; proactive_visible_count : int
  }

type 'a observed_change =
  | Unchanged
  | Changed of 'a

type turn_runtime_delta =
  { expected_trace_id : Keeper_id.Trace_id.t
  ; usage : usage_delta
  ; counters : turn_counter_deltas
  ; next_keeper_id : Keeper_id.Uid.t option
  ; next_trace_id : Keeper_id.Trace_id.t
  ; proactive_observation : Keeper_meta_contract.proactive_runtime observed_change
  ; usage_cursor : Keeper_usage_resolution.cursors observed_change
  ; last_usage_resolution : Keeper_usage_resolution.t option observed_change
  ; message_scope_ack_id : string option observed_change
  ; updated_at : string
  }


type shutdown_latch = Operator_stopped

type profile_update =
  { instructions : string
  ; sandbox_profile : Keeper_types_profile.sandbox_profile
  ; sandbox_image : string option
  ; microvm_backend : Keeper_microvm_backend.t option
  ; microvm_memory : Keeper_microvm_guest_size.memory option
  ; microvm_cpus : Keeper_microvm_guest_size.cpus option
  ; docker_limits : Keeper_docker_limits.t
  ; network_mode : Keeper_types_profile.network_mode
  ; mention_targets : string list
  ; board_interests : string list
  ; max_context_override : int option
  ; activation_mode : Keeper_activation_mode.t
  ; telemetry_feedback_enabled : bool option
  ; telemetry_feedback_window_hours : int option
  ; always_allow : bool option
  ; voice_always_allow : bool option
  ; masc_tools_enabled : bool option
  ; updated_at : string
  }

type meta_command =
  | Create of Keeper_meta_contract.keeper_meta
  | Pause of
      { reason : Keeper_latched_reason.t
      ; updated_at : string
      }
      (** A repeated operator directive preserves an existing classified
          pause. It cannot change who or what paused the lane. *)
  | Resume of { updated_at : string }
  | Reset_latch of { updated_at : string }
  | Retain_shutdown_latch of
      { latch : shutdown_latch
      ; updated_at : string
      }
  | Update_profile of profile_update
  | Delete_if_snapshot of Keeper_meta_json.Snapshot_digest.t
  | Commit_turn_runtime of turn_runtime_delta
  | Allocate_turn of { updated_at : string }
  | Set_current_task of
      { task_id : Keeper_id.Task_id.t option
      ; updated_at : string
      }

type state

type projection =
  { meta : Keeper_meta_contract.keeper_meta option
  ; stopping : bool
  }

type persistence_intent =
  | No_persistence
  | Create_snapshot of Keeper_meta_contract.keeper_meta
      (** The Keeper had no meta; this write makes it. *)
  | Replace_snapshot of Keeper_meta_contract.keeper_meta
  | Remove_snapshot of Keeper_meta_contract.keeper_meta

type transition =
  { state : state
  ; persistence : persistence_intent
  ; projection : projection
  }

type error =
  | Meta_missing
  | Meta_already_exists
  | Owner_stopping
  | Invalid_delta of string
  | Keeper_identity_mismatch of
      { expected : string
      ; actual : string
      }
  | Identity_mismatch
  | Snapshot_changed
  | Meta_would_not_read_back of string
      (** The command made a meta that the reader of the stored file refuses,
          such as one with a timestamp that is no number. Nothing is written. *)

val turn_runtime_delta_of_snapshots
  :  before:Keeper_meta_contract.keeper_meta
  -> after:Keeper_meta_contract.keeper_meta
  -> (turn_runtime_delta, error) result

val create
  :  keeper_name:string
  -> Keeper_meta_contract.keeper_meta option
  -> (state, error) result
val projection : state -> projection
val apply_meta : state -> meta_command -> (transition, error) result

val begin_stopping : state -> transition
val error_to_string : error -> string

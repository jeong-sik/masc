(** Error/failure tracking mutations for {!Keeper_registry}.

    The central registry owns the Atomic CAS loop. This sibling module owns
    the field-level update logic; callers pass the parent CAS helper into each
    function. *)

open Keeper_registry_types

val record_crash_entry : registry_entry -> float -> string -> registry_entry

val record_restart :
  base_path:string ->
  string ->
  update_entry:(base_path:string -> string -> (registry_entry -> registry_entry) -> unit) ->
  unit

val set_last_error_entry :
  base_path:string ->
  name:string ->
  string ->
  update_entry:(base_path:string -> string -> (registry_entry -> registry_entry) -> unit) ->
  unit

val clear_error :
  base_path:string ->
  string ->
  update_entry:(base_path:string -> string -> (registry_entry -> registry_entry) -> unit) ->
  unit

(** Record a fresh observation, including a repetition of the same cause.
    A failure inherited at turn start and one observed within the turn
    are distinct even when the clock does not advance. *)
val with_failure_reason : registry_entry -> failure_reason option -> registry_entry

val set_failure_reason :
  base_path:string ->
  string ->
  failure_reason option ->
  update_entry:(base_path:string -> string -> (registry_entry -> registry_entry) -> unit) ->
  unit

val set_last_correlation_id :
  base_path:string ->
  string ->
  string ->
  update_entry:(base_path:string -> string -> (registry_entry -> registry_entry) -> unit) ->
  unit

val record_crash :
  base_path:string ->
  string ->
  float ->
  string ->
  update_entry:(base_path:string -> string -> (registry_entry -> registry_entry) -> unit) ->
  unit

val restore_supervisor_state :
  base_path:string ->
  string ->
  restart_count:int ->
  crash_log:(float * string) list ->
  update_entry:(base_path:string -> string -> (registry_entry -> registry_entry) -> unit) ->
  unit

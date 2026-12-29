(** Commits one change of a Keeper's meta, and tells its readers when the outcome of the write is unknown. *)

type store =
  { replace : Keeper_meta_contract.keeper_meta -> (unit, string) result
  ; remove : Keeper_meta_contract.keeper_meta -> (unit, string) result
  }

val memory_health_moved : Keeper_memory_health_input.impact -> base_path:string -> keeper_name:string -> unit

val creates_or_removes_meta : Keeper_owner_reducer.persistence_intent -> bool

val commit : on_uncertain:(unit -> unit) -> store -> Keeper_owner_reducer.transition -> (Keeper_owner_reducer.state, Keeper_owner_error.error) result

val observe_uncertain_write : unsettled:bool Atomic.t -> base_path:string -> keeper_name:string -> moves_roster:bool -> unit -> unit

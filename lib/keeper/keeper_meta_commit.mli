(** Commits one change of a Keeper's meta, and tells its readers when the outcome of the write is unknown. *)

type store =
  { replace : Keeper_meta_contract.keeper_meta -> (unit, string) result
  ; remove : Keeper_meta_contract.keeper_meta -> (unit, string) result
  }

val memory_health_moved : Keeper_memory_health_input.impact -> base_path:string -> keeper_name:string -> unit

val creates_or_removes_meta : Keeper_owner_reducer.persistence_intent -> bool

val set_aside_undecodable
  :  now:float
  -> Workspace.config
  -> keeper_name:string
  -> (unit, string) result
(** Free the Keeper's meta path for a first snapshot. A file that this build
    does not decode as the current schema moves to a new
    [<name>.json.rejected-<now>-*] beside it, and [Ok] means that its bytes are
    there. [Error] means that the file could not be read or moved and is still
    at its path: the caller must not write over it. A path with no file, or
    with a meta that decodes, is left as it is. *)

val commit : on_uncertain:(unit -> unit) -> store -> Keeper_owner_reducer.transition -> (Keeper_owner_reducer.state, Keeper_owner_error.error) result

val observe_uncertain_write : unsettled:bool Atomic.t -> base_path:string -> keeper_name:string -> moves_roster:bool -> unit -> unit

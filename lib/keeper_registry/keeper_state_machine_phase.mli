(** Keeper lifecycle phase variant + bijection helpers. *)

type phase = Keeper_state_machine_laws.phase =
  | Offline
  | Running
  | Draining
  | Paused
  | Stopped
  | Crashed
  | Restarting

val phase_to_string : phase -> string
val phase_of_string : string -> phase option
val all_phases : phase list

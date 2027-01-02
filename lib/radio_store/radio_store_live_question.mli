(** The open guest invitations at a single broadcast instant. *)

val waiting :
  Radio_store_database.t -> Radio_station.Config.t -> Radio_store_presenters.t ->
  programme:string -> at:float -> (bool, string) result
(** Inspect an enabled live channel on the caller's snapshot. Only an aired
    presenter question for this programme and an eligible guest counts.
    The reply window ends at the deadline itself. *)

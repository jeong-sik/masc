(** The private return lines of one installed station, including its
    current pop-ups and schedule. A presenter who also sits on a panel
    can receive on the same line in both roles. *)

val returns :
  Radio_station.Config.t -> outputs:string list -> (string -> string option, string) result
(** No participant has a private route until Patchbay reports both ends.
    A shared cue never has a private route. *)

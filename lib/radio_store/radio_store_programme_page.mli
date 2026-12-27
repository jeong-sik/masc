(** Programme information for the station's authenticated participants.
    Pass the trusted actor and the same read transaction throughout. *)

type live = private {
  show : Yojson.Safe.t;
  available : string list;
}

val live :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> actor:string option ->
  rights:Radio_store_excerpt.rights option -> (live, string) result
(** Display the effective presenter. Only the newsroom, this presenter
    and invited guests free of other microphones see the preparation
    and song choices. The operator is [None]. *)

val next :
  Radio_store_database.t -> Radio_store_clock.context -> current:bool -> actor:string option ->
  rights:Radio_store_excerpt.rights option -> outputs:string list -> heartbeat:float option ->
  (Yojson.Safe.t * Radio_store_editors.work, string) result
(** Re-evaluate seats and credits at the scheduled start. Attach a private
    music assignment only if it belongs to this editor and occurrence.
    A discussion page needs only [live]. *)

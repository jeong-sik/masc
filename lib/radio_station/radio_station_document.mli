(** The settings as the JSON the station's identity is taken from.

    The running station drops a song or a notice it had prepared when the
    identity changes, and shows the identity in its status. Nothing stores
    it. The JSON leaves out the settings that [addons/radio/models.py] leaves
    out while they have their default, so one digest compares all that the two
    read from a file. *)

val to_json : Radio_station_config.t -> Yojson.Safe.t

val for_a_listener :
  Radio_station_config.t -> Radio_station_config.programme Radio_schedule_laws.show -> first:int -> past:int ->
  (string * Yojson.Safe.t) list
(** The public credits, also part of the editorial identity of a script. *)

val delivery : Radio_station_config.delivery -> string
(** The value of [script_delivery] in both the revision and the operator reply. *)

val for_a_presenter :
  Radio_station_config.t -> Radio_station_config.programme Radio_schedule_laws.show -> first:int -> past:int ->
  (string * Yojson.Safe.t) list
(** What the station tells its presenters of a programme that is on from
    [first] until [past]. The records know a programme by its digest. *)

val revision : Radio_station_config.t -> (string, string) result
(** The SHA-256 of the settings, the same as [StationConfig.revision] of
    [addons/radio/models.py] gives for the same file. *)

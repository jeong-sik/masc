(** The channels and timetables that were added while the station was on the
    air. Reading them checks them as {!Radio_station.Lineup} does, whoever
    wrote them. *)

val pop_ups : Radio_store_database.t -> (Radio_station.Lineup.pop_up list, string) result
(** The one opened or changed longest ago comes first. *)

val open_pop_up :
  Radio_store_database.writing -> Radio_station.Lineup.pop_up -> at:float -> (unit, string) result
(** One with the same id is replaced. *)

val close_pop_up : Radio_store_database.writing -> string -> (bool, string) result
(** Removes the channel with this id and its timetable. [false]: it was not open. *)

val timetable_size : Radio_store_database.t -> string -> (int, string) result
(** Counts the rows even when a programme can no longer be decoded. *)

val timetables :
  ?except:string -> Radio_store_database.t -> ((string * Radio_station.Lineup.timetable) list, string) result
(** By channel id. When restoring or replacing a channel, read only the
    programmes that will remain in the resulting station. *)

val set_timetable :
  Radio_store_database.writing -> string -> Radio_station.Lineup.timetable -> at:float -> (unit, string) result
(** Takes the place of the timetable that the channel with this id has. *)

val clear_timetable : Radio_store_database.writing -> string -> (int, string) result
(** How many programmes it had. *)

type trouble = Records of string | Incompatible of string

val assemble : Radio_store_database.t -> Radio_station.Config.t -> (Radio_station.Config.t, trouble) result
(** Distinguish failure to read stored rows from an invalid combination
    of those rows and the station file. *)

val on_air : Radio_store_database.t -> Radio_station.Config.t -> (Radio_station.Config.t, string) result
(** The station of a settings file with all of these. *)

val for_listener :
  Radio_store_database.t ->
  current:(Radio_station.Config.t, string) result ->
  active:(unit -> (Radio_station.Config.t, string) result) ->
  (Radio_station.Config.t, string) result
(** In the caller's transaction, use [current] only if it accepts all
    stored channels and timetables. Otherwise call [active] for the last
    valid base station and apply the same rows, first the pop-ups and then
    the timetables. Only decode programmes of channels in that roster.
    Skip a whole group if its selected rows cannot be decoded or applied.
    A failed database read always returns an error. *)

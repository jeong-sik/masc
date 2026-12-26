(** The channels of a station right now: those of [station.toml], with the
    channels and the timetables that were added while it was on the air. *)

type pop_up = private {
  id : string;
  name : string;
  frequency : string;
  description : string;
  host : string option;
  title : string;
  start_hour : int;
  end_hour : int;
  concept : string;
  topic : string;
  sound : string;
  panelists : string list;
  enabled : bool;
}
(** A channel opened on the air. It has a programme when it says more than its
    presenter: a title, an idea, a topic, a sound, a panel or hours. *)

val opening_fields : string list
(** The properties the operator can give an open channel besides its id. *)

type opening = Valid of pop_up | Invalid_hours of string

val opening : Otoml.t -> (opening, string) result
(** Operator input must give nonempty text for each property it supplies.
    [Invalid_hours] names a channel that would end before or at its opening hour. *)

val pop_up : Otoml.t -> (pop_up, string) result
(** From a table with these fields. Only [id] and [name] must be there. *)

type timetable = Radio_station_config.programme Radio_schedule_laws.show list

val timetable : string -> Otoml.t list -> (timetable, string) result
(** The programmes of the channel with this id, from tables as in
    [station.toml]. One that names no presenter is the channel's own
    presenter's. Refused: an audience, an aim, a direction or a lens, which the
    station's records do not keep. *)

val with_pop_ups : Radio_station_config.t -> pop_up list -> (Radio_station_config.t, string) result
(** The station with these channels after its own. Refused when one has the id
    of another channel, or somebody would present two in the same hour. *)

val with_timetables :
  Radio_station_config.t -> (string * timetable) list -> (Radio_station_config.t, string) result
(** Each timetable takes the place of all programmes of the channel with that
    id. One for a channel that is gone changes nothing. Refused when somebody
    would present two channels in the same hour. *)

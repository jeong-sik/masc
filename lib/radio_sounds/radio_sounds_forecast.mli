(** Forecast the current and following two local calendar months.
    Start with the preceding month for comparison. This computation
    does no I/O and never reserves a minute on air. *)

module Date = Radio_store.Date
module Laws = Radio_reel_laws
module Reel = Radio_sounds_reel

type material = private {
  clip : Reel.clip;
  days : (Date.t * Date.t) option;
  fresh : bool;
}

type shortage = private {
  minute : int;
  kinds : Laws.kind list;
  first_slot : int;
  last_slot : int;
  slots : int;
  recordings : int;
}

type month = private {
  name : string;
  materials : material list;
  gaps : (Laws.kind * Date.t) list;
  shortages : shortage list;
}

val missing : shortage -> int

val project :
  Radio_station.Config.t -> Radio_station.Config.channel -> Radio_sounds_calendar.t -> Reel.forecast ->
  today:Date.t -> (month list, string) result
(** Use a single library view for the calendar and its forecast.
    A [material] with no [days] is visible to the desk but not counted.
    [shortages] keeps the earliest witness to the largest forced
    shortage at each minute. *)

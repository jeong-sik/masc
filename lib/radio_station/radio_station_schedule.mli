(** Which programme a channel's clock is in. Instants are whole seconds since
    the epoch, and a day is counted as {!Iana_zone.local_day} counts it.

    The rule for an hour is proved ({!Radio_schedule_laws}). This finds the
    hour of an instant and the instants of an hour. A programme lasts until the
    local clock first shows its end, so an hour that comes twice, when clocks
    go back, is part of one long programme, and a programme that has ended
    does not come back. An hour that is skipped begins at the instant of the
    jump. A zone that changed its offset twice within two days would be read
    wrongly. *)

type on_air = {
  show : Radio_station_config.programme Radio_schedule_laws.show option;
  starts : int;
  ends : int;  (** Without a programme, the hour around the instant. *)
}

type occurrence = {
  programme : Radio_station_config.programme Radio_schedule_laws.show;
  first : int;
  past : int;  (** The instant after its last second. *)
}

val boundary : Iana_zone.t -> day:int -> hour:int -> int
(** The first instant whose local clock shows this hour of the day or later.
    Hour 24 is the next day's midnight. *)

val broadcast_day : Iana_zone.t -> int -> int * int
(** The opening and following local midnight, in Unix seconds. *)

val at : Iana_zone.t -> Radio_station_config.channel -> int -> on_air

val previous : Iana_zone.t -> Radio_station_config.channel -> before:int -> occurrence option
(** The programme that ended last by [before], over at most a day and an hour
    of empty hours. *)

val today : Iana_zone.t -> Radio_station_config.channel -> int -> occurrence list
(** Every programme of the channel once, each as it runs now or next, the
    earliest first. An hour the clock skips that day is given for a later
    day. *)

val future : Iana_zone.t -> Radio_station_config.channel -> after:int -> occurrence list
(** As for {!today}, keeping only starts strictly after the given
    instant. The next occurrence of a show already in progress is
    normally tomorrow's. No occurrences on a closed channel. *)

val next : Iana_zone.t -> Radio_station_config.channel -> after:int -> occurrence option
(** The programme that starts next after the instant. None on a closed
    channel. *)

val host : Radio_station_config.channel -> on_air -> string option

val panel : Radio_station_config.t -> Radio_station_config.channel -> on_air -> string list

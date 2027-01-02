(** How many receivers play the station, for its operator only. A receiver says
    regularly how it plays. Its key stays in memory, and no longer than it keeps
    saying so. The file has how long was listened in each hour and how many
    receivers there were, and nothing about any one of them. *)

type playing =
  | Nothing
  | Voice
  | Station_recording
  | Song of Radio_station.Track.source

type listening = {
  channel : string;
  hidden : bool;  (** Its page is not in view. *)
  apple : bool;  (** Apple Music is connected. *)
  playing : playing;
}

type report = {
  receiver : string;
  listens : listening option;  (** [None] when it stopped. *)
}

val read_report : channel:(string -> (string, string) result) -> Yojson.Safe.t -> (report, string) result
(** [channel] finds the channel by the name that the receiver uses. It is not asked
    about a receiver that stopped, so that one can leave a channel that is off. *)

type t
(** The receivers that play now, and since when the station counts. *)

val nobody : t

val interrupt_sampling : t -> t
(** A missed reporting window needs a fresh warm-up before saving a
    count. The last accepted reports still own their listening time. *)

type counted =
  | Counted of t
  | Full  (** The receiver is new and the station counts no more of them. *)

val report :
  Radio_store_database.t -> limits:Radio_station.Config.listener_limits -> now:float -> t -> report ->
  (counted, string) result
(** Adds the time since the receiver's last report, as it played then, to the
    hours. After an error the next report adds all of it. *)

type counts = { listening : int; hidden : int; apple : int; station_recording : int }

val counts : limits:Radio_station.Config.listener_limits -> now:float -> t -> counts

val sample :
  Radio_store_database.t -> limits:Radio_station.Config.listener_limits option -> channels:string list -> now:float ->
  t -> (t, string) result
(** To be called once in each period. Adds how many listen now to the numbers of
    this hour, for the station, for each of [channels] and for any other channel
    that is listened to. It adds nothing until every receiver had time for a
    report since the station began to count. Without [limits] it does not count, and
    forgets the receivers. *)

(** {1 Hours} *)

type hour = {
  start : int;  (** In seconds. *)
  samples : int;
  low : int;
  high : int;
  total : int;
}

val seconds_in_an_hour : int
val hour_start : float -> int
val average : hour -> float

val station_hours : Radio_store_database.t -> first:int -> last:int -> (hour list, string) result
(** Those that start from [first] to [last]. An hour without samples is left out. *)

val channel_hours : Radio_store_database.t -> first:int -> last:int -> ((string * hour list) list, string) result

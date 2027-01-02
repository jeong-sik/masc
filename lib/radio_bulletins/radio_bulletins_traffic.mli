(** The traffic of Seoul, on the channels that want it. The bundled
    {!Radio_reports.Traffic.bulletin} sets the lifetime of a report, the
    interval between attempts and how long each channel waits. *)

type t

val create : Radio_voices.Reading.t -> settings:string -> t
(** [settings] is the station's [traffic.json]. *)

type told = channel:string -> since:float -> (bool, string) result
(** Whether a report of the traffic began on this channel after this instant. *)

val offer :
  t -> told:told -> channel:string -> now:float -> room:float option -> (Radio_bulletins_clip.t option, string) result
(** What this channel can play now. *)

val ask : t -> told:told -> channel:string -> now:float -> room:float -> (unit, string) result
(** The channel has this many seconds for a report and there is none. The next
    eligible {!refresh} makes one if the request and gap are still open and
    the channel did not get a report within its interval. *)

val refresh :
  t -> Radio_voices.Reading.limits -> fetch:(unit -> (Radio_reports.Traffic.t, string) result) ->
  now:(unit -> float) -> told:told -> free:(string -> bool) -> (string list, string) result
(** Records the traffic when a channel asked for it, still has room and is [free]
    for a report. [free] and the settings are looked at again before each step.
    Gives the channels that have a new one to play. *)

val pause : t -> float
(** Seconds until the next {!refresh}. *)

(** The weather of the country, once an hour, on the channels that want it.

    Listeners never ask the weather service, and nobody learns which place they
    chose: a page gets the names of all endings and plays one of them. *)

type t

val create :
  Eio_unix.Stdenv.base -> Radio_voices.Reading.t -> endings:Radio_voices.Machine.preset option ->
  Radio_bulletins_regions.pace -> settings:string -> warn:(string -> unit) -> t
(** [settings] is the station's [weather.json]. For [endings] and [warn] see
    {!Radio_bulletins_regions.record}. *)

val refresh :
  t -> Radio_voices.Reading.limits -> fetch:(unit -> (Radio_reports.Weather.t, string) result) ->
  now:(unit -> float) -> on_air:(string list -> bool) -> changed:(string list -> unit) -> (bool, string) result
(** Asks the weather service when it may have measured again, and records what it
    says. [false] when there was nothing to ask. [on_air] says whether the station
    plays anything on one of these channels, and is asked again while it records.
    [changed] hears which channels have something else to play or to show. *)

val pause : failures:int -> float
(** Seconds until the next {!refresh}, after so many failures in a row. *)

val offer :
  t -> told:(until:float -> (bool, string) result) -> channel:string -> now:float -> room:float option ->
  (Radio_bulletins_clip.t option, string) result
(** What this channel can play now. [told] says whether it already did: a report
    that is out of date at that instant, or a later one. *)

(** {1 For a page} *)

val readings : t -> channel:string -> now:float -> Yojson.Safe.t option
(** All places with what was measured there. [None] on a channel without the
    weather. *)

val playing : t -> channel:string -> Radio_sounds.Voice.t -> now:float -> Radio_bulletins_regions.t option
(** The report in the recording that this channel plays now. *)

val endings : Radio_bulletins_regions.t -> Yojson.Safe.t
(** What a page needs to play the ending of a place. *)

val sound : Radio_bulletins_regions.t -> string -> string option
(** The whole recording with the ending of this name. *)

(** The weather, read aloud: for the whole country, and with an ending for every
    place that a listener can choose.

    The endings are all exactly as long as the ending for everybody. So a page
    can play its own while the station and all others stay in time. *)

type ending = {
  place : int;
  words : string;
  file : Radio_sounds.Voice.t;  (** The name of the whole recording with this ending. It is not in the folder. *)
  sound : string;
}

type t = {
  report : Radio_reports.Weather.t;
  clip : Radio_bulletins_clip.t;  (** What the station plays. *)
  lead : string;  (** The words before the ending. *)
  intro : string;  (** Their sound. *)
  endings : ending list;  (** In the order in which they were recorded. *)
}

type pace = {
  first : float;  (** Seconds after which the country gets its weather, with or without an ending. *)
  again : float;  (** Seconds after which it asks again whether anybody still wants it. *)
}

val usual : pace

val record :
  Eio_unix.Stdenv.base -> Radio_voices.Reading.t -> Radio_voices.Reading.limits ->
  endings:Radio_voices.Machine.preset option -> pace -> Radio_reports.Weather.t -> now:(unit -> float) ->
  wanted:(unit -> bool) -> warn:(string -> unit) -> publish:(t -> unit) -> (unit, string) result
(** Takes minutes, and publishes what it has several times, each time with more
    endings. It stops an hour after the measurement, when the next one is there,
    or as soon as it is not [wanted] any more.

    [endings] is the model that speaks them, with addons/radio/weather_voice.py as
    its script. When a recording with them cannot be played, the country gets its
    weather without them. [warn] hears why there are no endings, or not all. *)

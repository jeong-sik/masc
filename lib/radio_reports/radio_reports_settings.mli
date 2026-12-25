(** Which channels want which report. Each setting is a file that may be left
    out, and is read by {!Radio_station.File}. A field that is unknown, missing or
    given twice is refused. *)

val weather_channels : string -> (string list, string) result
(** Of [weather.json] at this path, in alphabetical order. *)

type traffic = {
  channels : string list;  (** In alphabetical order, and never empty. *)
  interval : int;  (** The seconds between two reports. *)
}

val traffic : string -> (traffic option, string) result
(** Of [traffic.json] at this path. [None] when no channel wants it. *)

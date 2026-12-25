(** Which channels want which report, and the news of which publishers. Each setting is a file that may be left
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

val feeds : string -> ((string * Radio_reports_feeds.t list) list, string) result
(** Of [news-feeds.json] at this path: each channel with its feeds, at least
    one and none of them twice. *)

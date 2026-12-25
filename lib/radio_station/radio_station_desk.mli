(** The tool [radio_settings], with which the operator changes the station's
    settings on a page. *)

type request

val request : Yojson.Safe.t -> (request, string) result
(** [{"action": "status"}], or ["save"] with the [revision] that the page shows
    and the new [values]: each a [key] with one of [boolean], [integer] and
    [text]. *)

val reads_only : request -> bool

val answer : Addon_records.Writes.t option -> string -> request -> (Yojson.Safe.t, string) result
(** From the [station.toml] at this path: its revision, and every setting that
    {!Radio_station_edit.settings} gives. Nothing is saved when the file has
    another revision than the page showed. *)

val stale : string
(** What the operator is told then. *)

val read : string -> (string, string) result
(** The text of the [station.toml] at this path. *)

val revision : string -> string
(** Of such a text. *)

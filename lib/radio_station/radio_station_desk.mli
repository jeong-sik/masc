(** The tool [radio_settings], with which the operator changes the station's
    settings, its programmes and its people on a page. *)

type request

val request : Yojson.Safe.t -> (request, string) result
(** [{"action": "status"}], or ["save"] with the [revision] that the page shows
    and the new [values]: each a [key] with one of [boolean], [integer] and
    [text]. [{"action": "programmes"}], or ["save_programmes"] with that
    [revision] and the [programmes] to edit. Each has its [channel]. One with
    the [start_hour] that the file says and [values] changes, one with [values]
    alone is new, and one with [start_hour] and [remove] goes. A value is a
    [key] with a [text], an [hour] or, for the panel, [names]. ["add_person"]
    takes that [revision], a Keeper's [name], its [roles] among [host], [panel]
    and [newsroom], and can take the [credit] that listeners see. *)

val edit : request -> Radio_worker_laws.edit
val reads_only : request -> bool

type problem = Radio_station_edit.problem = Invalid of string | Private of string
(** Only [Invalid] may go to the caller. A file operation, the station's
    own configuration and voice service failures can name private data. *)

val input : ('a, string) result -> ('a, problem) result
val internal : ('a, string) result -> ('a, problem) result
val diagnostic : problem -> string
(** For local diagnostics only. *)

val perform :
  ?on_air:(Radio_station_config.t -> (Radio_station_config.t, problem) result) ->
  fits:(Yojson.Safe.t -> bool) -> Addon_records.Writes.t option -> string -> request ->
  (Yojson.Safe.t, problem) result
(** Check the current station with the live channel and schedule overrides
    before offering a page, and the candidate before replacing the file.
    A file-only caller can omit [on_air]. *)

val answer :
  ?fits:(Yojson.Safe.t -> bool) -> Addon_records.Writes.t option -> string -> request ->
  (Yojson.Safe.t, string) result
(** From the [station.toml] at this path: its revision, and every setting that
    {!Radio_station_edit.settings} gives, or every programme with the people
    of the station. Nothing is saved when the file has another revision than
    the page showed, or when the saved page would exceed the worker's reply
    limit. *)

val stale : string
(** What the operator is told then. *)

val read : string -> (string, string) result
(** The text of the [station.toml] at this path. *)

val revision : string -> string
(** Of such a text. *)

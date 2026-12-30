(** The songs of the station's catalog. *)

module Track = Radio_station.Track

type details = Radio_recording.isrc Radio_catalog_laws.details

(** What somebody says of a song, checked. *)
type song = private { place : Track.place; about : details }

val song : Track.place -> details -> (song, string) result
(** Refuses a name, a tag or an album that is not one line of text, a length
    below a second or above four hours, and a path for anything but a local
    file, which needs one. A blank channel or album says nothing, and a year
    before 1900 or after 2100 is not taken for one. At most 16 tags stay. *)

(** A song in the catalog. *)
type kept = { id : Track.t; address : string; about : details; added_by : string option; added_at : float }

val add :
  ?youtube_explicit_credit:bool -> Radio_store_database.writing -> song ->
  by:string option -> at:float -> (kept, string) result
(** Puts a new song in, or gives a known one the new details as
    {!Radio_catalog_laws.updated} says: one that is queued or playing on any
    channel does not change. [by] is a Keeper's name, or the station's own. *)

val find : Radio_store_database.t -> Track.t -> (kept option, string) result

val by_ids : Radio_store_database.t -> Track.t list -> (kept list, string) result
(** Those of them that the catalog has, in the order given. *)

val preview : Radio_store_database.t -> song list -> (details list, string) result
(** What {!add} would keep of each. *)

val recent :
  Radio_store_database.t -> ?source:Track.source -> most:int -> without:Track.t list -> unit ->
  (kept list, string) result
(** The newest first. *)

val count : Radio_store_database.t -> (int, string) result

(** {1 For questions of other modules} *)

val columns : string
(** Those of a table [tracks t] that {!read} takes, separated by commas. *)

val read : Addon_database.row -> (kept, string) result

val for_history : Addon_database.row -> (kept option, string) result
(** Read the catalog side of a historical left join. No link for an
    unrecognised identity. Invalid optional ISRC and year are omitted.
    Current catalog reads and all writes retain their own checks. *)

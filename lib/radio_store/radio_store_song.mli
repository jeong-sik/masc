(** The same public song description on the receiver, in search and on
    the studio desk. Never includes file paths, credentials or music pins. *)

type t = {
  id : Radio_station.Track.t;
  address : string;
  artist : string;
  title : string;
  seconds : int option;
  channel : string option;
  album : string option;
  year : int option;
  isrc : Radio_recording.isrc option;
}

val described : Radio_station.Track.t -> address:string -> Radio_store_tracks.details -> t
val from_catalog : Radio_store_tracks.kept -> t

val public_columns : string
val public_at : Addon_database.row -> int -> (t option, string) result
(** Read the public [tracks t] fields of a catalogue entry or historical left join.
    An unknown or mismatched identity supplies no recording. Optional
    catalog codes and years that no longer parse are omitted. *)

val fields : t -> (string * Yojson.Safe.t) list
val keeper_fields : t -> tags:string list -> (string * Yojson.Safe.t) list
val for_a_keeper : Radio_store_tracks.kept -> (string * Yojson.Safe.t) list
(** Adds the tags that the presenter may see. *)

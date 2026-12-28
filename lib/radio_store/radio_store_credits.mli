(** Recording credits shared between the station and its metadata reader. *)

val catalogue : string

type section = { heading : string; body : string; whole : bool }
type article = {
  title : string;
  language : string;
  source : string;
  licence : string;
  sections : section list;
  omitted : string list;
}

type album = { title : string; year : int }

val article_json : article -> Yojson.Safe.t
val album_json : album -> Yojson.Safe.t

type recording = private {
  artist : Radio_store_notes.entity option;
  work : Radio_store_notes.entity option;
  credits : (string * string list) list;
}

val unknown : recording
val confirmed :
  artist:Radio_store_notes.entity -> work:Radio_store_notes.entity option ->
  credits:(string * string list) list -> recording

val people_json : (string * string list) list -> Yojson.Safe.t
(** Keep the order of first appearance for each name and each of their roles. *)

val recording_json : recording -> Yojson.Safe.t
val recording_of_json : Yojson.Safe.t -> (recording, string) result

val read :
  whole:bool -> Radio_recording.isrc -> Radio_store_notes.reader ->
  (bool * Radio_store_fields.fields, string) result
(** Return whether at least one required answer is missing, and the
    credits already supported by answers in the same snapshot. *)

val biography :
  Radio_store_notes.reader -> path:(string -> (string option, string) result) ->
  Radio_recording.isrc -> (Yojson.Safe.t option, string) result
(** A public artist profile, with a local address for a retained
    portrait. No storage keys or extended articles are disclosed. *)

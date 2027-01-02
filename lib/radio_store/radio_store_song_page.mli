(** The public history of one song, as credited at the time of playout. *)

type introduction = { speaker : string option; words : string }
type play = { title : string; started : float }
type t = {
  broadcast : Radio_store_cards.airing;
  introduction : introduction option;
  count : int;
  recent : play list;
}

val airing :
  Radio_store_database.t -> now:float -> enabled:(string -> bool) -> string ->
  (Radio_store_cards.airing option, string) result
(** Identify the recording for a picture lookup without reading speech.
    Call [read] after the lookup to obtain the page still available. *)

val read :
  Radio_store_database.t -> now:float -> enabled:(string -> bool) -> string -> (t option, string) result
(** Read one station snapshot. Only an enabled channel and a song
    in the replay window can open this page. *)

type path = string -> (string, string) result

val artwork :
  Radio_store_notes.t -> now:float -> path:path -> videos:string list -> code:Radio_recording.isrc option ->
  ((string * string) list * Yojson.Safe.t option, string) result
(** Read the requested video covers and public performer profile in one
    snapshot. Each video has at most one entry, with a local picture path. *)

val additions :
  Radio_store_notes.t -> now:float -> path:path -> Radio_store_cards.airing ->
  (string option * Yojson.Safe.t option, string) result
(** The recording's cover and artist profile. Each picture is still
    present in the snapshot that supplied its local address. *)

val covers :
  Radio_store_notes.t -> now:float -> path:path -> Radio_store_cards.airing list ->
  ((string * string) list, string) result
(** Associate each retained cover with its aired segment. *)

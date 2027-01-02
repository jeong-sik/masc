(** The songs and words actually heard on a channel. *)

module Laws = Radio_panel_laws

type credit = { performer : string; title : string }

val track_columns : string
val track_links : string
val read_track : Addon_database.row -> int -> (credit option * Radio_store_tracks.kept option, string) result
(** Append [track_columns] last and [track_links] after the segment
    named [s]. Read the credit as aired and a matching catalogue entry
    from the given column. Used by both the playlist and replays. *)

type song = {
  piece : Radio_store_piece.kept;
  credit : credit option;
  recording : Radio_store_tracks.kept option;
  original : bool;
  started : float;
  duration : float;
}

val playlist :
  Radio_store_database.t -> channel:string -> now:float -> before:float option ->
  most:int -> (song list, string) result
(** A catalogue credit remains after the entry is removed or renamed.
    Only a matching entry supplies a recording. A station original
    keeps its own title and starts at the first note after its introduction.
    [before] is exclusive and applies to the music itself. *)

type kind = Words | Voices | Spots
type cursor = Latest | Before of float | Before_piece of float * string

type script = {
  spoken : Radio_store_piece.kept;
  at : float;
  role : Laws.duty;
  source : Radio_store_story.source option;
}

val scripts :
  Radio_store_database.t -> channel:string -> kind:kind -> cursor:cursor ->
  most:int -> (script list, string) result
(** Latest first. Continue on [Before_piece] to read the rest of a tie.
    Uses a single snapshot for the page, the roles and the sources. *)

val scripts_within :
  Radio_store_database.t -> channel:string -> kind:kind -> cursor:cursor ->
  most:int -> (script list, string) result
(** {!scripts} for a caller that already reads in a transaction of its own. *)

val duty : Radio_store_database.t -> string -> (Laws.duty, string) result
(** The booking covers both the relief presenter's words and their song. *)

val standalone : Radio_store_database.t -> Radio_store_piece.kept -> (bool, string) result
(** Whether these words may stand on their own, without an introduction,
    listener, question or special duty. *)

module For_testing : sig
  val script_plan :
    Radio_store_database.t -> channel:string -> kind:kind -> cursor:cursor ->
    most:int -> (Addon_database.row list, string) result
  (** SQLite EXPLAIN instructions for the same bound page read as {!scripts}. *)
end

(** One piece of a channel's playout: words, a song or a spot, from the moment
    that it is queued. *)

module Laws = Radio_panel_laws

type kept = {
  piece : Laws.piece;
  speaker_name : string option;
  title : string option;
  file : string option;  (** Its sound. *)
  track : string option;  (** The song of the catalog that it plays. *)
  duration : float;  (** In seconds: as it was played, once it started. *)
  created_at : float;
  started_at : float option;
  ends_at : float option;
}

val sort_to_string : Laws.sort -> string
val sort_of_string : string -> Laws.sort option
val status_to_string : Laws.status -> string
val status_of_string : string -> Laws.status option

val expired : string
(** The reason recorded against a question or script that waited too long. *)

val oldest : now:float -> int
(** What waited since before this instant is not played any more: its sound is
    kept for a week. It is in the parts that the laws compare. *)

(** {1 Rows} *)

val columns : string -> string
(** What a query has to ask of the table with this name. *)

val width : int

val read : Addon_database.row -> int -> (kept option, string) result
(** From this column on. [None] when a join found no piece. *)

(** {1 Questions} *)

val find : Radio_store_database.t -> string -> (kept option, string) result

val playing : Radio_store_database.t -> channel:string -> (kept option, string) result
(** The single row marked playing. Its end may already have passed at the
    instant being observed. *)

val waiting : Radio_store_database.t -> channel:string -> (kept list, string) result
(** The whole queued timeline in broadcast order, before checking whether
    the current programme may still play each item. No catalogue lookup. *)

val first : Radio_store_database.t -> channel:string -> (kept option, string) result
(** First of {!waiting}, without reading the rest into memory. *)

val last_finished : Radio_store_database.t -> channel:string -> at:float -> (string option, string) result
(** The single last start, only if it ended normally and started by [at].
    A tail on another channel, in the future, or still playing cannot be
    replaced by an earlier song that happens to have finished. *)

val heard_in :
  Radio_store_database.t -> channel:string -> thread:string -> words_only:bool -> most:int ->
  (kept list, string) result
(** The last pieces of a conversation that play or were heard to the end, the
    oldest first. *)

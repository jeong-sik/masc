(** Supplied metadata and measured files for one catalogue reload. *)

val protocol : Yojson.Safe.t
(** Version of the private prepare and install exchange. *)

type inputs = {
  seed_file : string option;
  music_dir : string option;
  (** The configured folder may be a link. A broken link fails the reload. *)
  ffprobe : Radio_search.Yt_dlp.run;
}

type t

type failure = Song_list of string | Music_folder of string

val prepare : inputs -> (t, failure) result
(** Read the optional seed list and measure files before starting a
    database transaction. No download, search or database access. An
    unreadable list or root fails the operation. Missing optional inputs
    supply no entries. A bad entry affects only that entry. *)

val seeded : t -> int
val local : t -> int
val skipped : t -> int
(** Counts of incoming rows, measured local songs and excluded entries.
    They count accepted entries even when the catalogue already knows
    their ids. *)

val install : Radio_store.Database.writing -> t -> at:float -> (unit, string) result
(** Apply both lists through [Radio_store.Tracks.add]. A song already
    queued or playing keeps its existing details. A failure must roll
    back the enclosing transaction. *)

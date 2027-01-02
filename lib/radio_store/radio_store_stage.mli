(** The live station's multimedia cues are kept in [broadcast.sqlite3].
    The clock, queue and pending cue stops belong to [radio.sqlite3]. *)

type t

val open_ : state:string -> (t, string) result
(** Open both private files, validate their schemas and complete pending
    cue stops before the first clock reading. Close both files with [close].
    A station that only reads its catalogue can use [Database.open_] instead. *)

val archive : state:string -> (t, string) result
(** Read two closed, standalone backups in a private directory. Both files
    must use SQLite's rollback format and have no journal or WAL sidecars.
    Keep them offline and unchanged until [close]. Both connections are
    read-only. [has_audio] and [observe] refuse an unsettled stop instead of
    recovering it. [clear] and [settle] are unavailable on this handle. *)

val database : t -> Radio_store_database.t
val close : t -> unit

val has_audio : t -> channel:string -> at:float -> (bool, string) result
(** The newest active cue owns the stage. A still picture can accompany a
    programme, whereas a video in the vault carries its own sound. *)

type view = private { cue : Yojson.Safe.t; audible : bool; media : Yojson.Safe.t }

val observe : t -> channel:string -> at:float -> (view, string) result
(** Inside the caller's station snapshot. [cue] and [audible] use the
    same active row. [media] is the inventory in that vault snapshot.
    The cue excludes the script, the operator and the interrupt command.
    A pending stop must settle before this view is available. *)

val clear : t -> Radio_store_database.writing -> channel:string -> at:float -> (int, string) result
(** Record exactly the cue ids to end, together with the queue changes.
    Nothing changes on stage until that transaction commits. Returns the
    number of remaining cues including those scheduled for later. *)

val settle : t -> (unit, string) result
(** Call after committing [clear] and before reporting success. Retry
    on failure before the next command. A retry never affects a new cue. *)

(** The existing song-notes.sqlite3 cache in the station's data directory.
    A missing service answer is distinct from a stored JSON null. *)

type t
val open_ : directory:string -> (t, string) result
val close : t -> unit

type entity
val entity : string -> (entity, string) result
val name : entity -> string

type key =
  | Recording of Radio_recording.isrc
  | Work of entity
  | Performer of entity
  | Cover of string

type entry = { body : Yojson.Safe.t; kept_at : float }
type reader = key -> (entry option, string) result

val lifetime : float
(** Seconds. Entries expire at the exact end of this interval. *)

val read : t -> now:float -> (reader -> ('a, string) result) -> ('a, string) result
(** Resolve dependent keys inside one read transaction. The callback
    must use the reader synchronously. Never wait on a service here. *)

val keep : t -> key -> Yojson.Safe.t -> at:float -> (unit, string) result
val forget : t -> now:float -> (unit, string) result
(** Remove expired answers and pictures in the same transaction. *)

(** The existing song-notes.sqlite3 cache in the station's data directory.
    A missing service answer is distinct from a stored JSON null. *)

type t
val open_ : directory:string -> (t, string) result
(** Open the collector's writable cache, creating it if necessary. *)

val archive : directory:string -> (t option, string) result
(** Open an initialized cache read-only. Read transactions see the
    collector's committed WAL changes. [None] means the database file
    does not exist in an otherwise valid directory. No directory or
    database is created and no migration is performed. *)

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

val read_assets :
  t -> now:float ->
  (reader -> present:(string -> (bool, string) result) -> ('a, string) result) -> ('a, string) result
(** Check that a picture is still retained in the same snapshot as
    the answer, without loading the image bytes for every song. *)

val cover : reader -> string -> (string option, string) result
(** Confirm the stored picture key is the key of this video's cover. *)

type picture = private { key : string; mime : string; data : string }

val cover_url : string -> (string, string) result
(** One address per video, used for both lookup and cache validation. *)

val max_picture_bytes : int
val image : url:string -> string -> (picture option, string) result
(** The key is the SHA-256 of the HTTPS URL. Ignore an unrecognized
    or oversized response. The media type comes from the bytes. *)

val picture : t -> now:float -> string -> ((picture * float) option, string) result
(** Read an unexpired picture and its expiry time. Check the stored
    media type against the bytes before returning them. *)

val keep : ?picture:picture -> t -> key -> Yojson.Safe.t -> at:float -> (unit, string) result
(** When supplied, a cover or portrait must match the key in the
    answer. Both rows are then committed or rolled back together. *)

val forget : t -> now:float -> (unit, string) result
(** Remove expired answers and pictures in the same transaction. *)

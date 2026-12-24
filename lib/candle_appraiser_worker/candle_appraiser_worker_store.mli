(** The requests on disk, one file for each, named by the digest of its id. A
    waiting request is kept whole. A judged one keeps the digest of what was
    sent and the judgment. *)

type held = (Candle_appraiser_worker_request.t, string, Yojson.Safe.t) Kept_request_laws.held

type t

val create : ?fsync:(Unix.file_descr -> unit) -> string -> t
(** In this state folder. Nothing is read or written yet. *)

val load : t -> ((string * held) list, string) result
(** Every request that is kept, with its id. One record that cannot be read is
    an error for all of them: without it nobody can say what was asked. The
    folder is synced first, so what is told here survives a crash. *)

val write : t -> string -> held -> (unit, string) result
(** Replaces the record of this id. After an error nobody knows whether the
    new record is on the disk. *)

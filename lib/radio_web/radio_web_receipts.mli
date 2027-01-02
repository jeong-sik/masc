(** Read the status of requests whose submission IDs a listener holds.
    The host checks the active channel both before and after the read. *)

val requested :
  resolve:(string -> (string, string) result) -> (string * Yojson.Safe.t) list ->
  (string * Radio_store.Requests.submission list, string) result

val response : channel:string -> Radio_store.Requests.receipt option list -> Yojson.Safe.t
(** The public projection. Proofs, names, messages and file paths stay private. *)

val protocol : Yojson.Safe.t

val read :
  folder:string -> Radio_store.Database.t -> now:float -> (string * Yojson.Safe.t) list -> Yojson.Safe.t
(** This endpoint is paired with the station's replay route. [folder] is its
    private audio directory. Never return a storage error to a listener. *)

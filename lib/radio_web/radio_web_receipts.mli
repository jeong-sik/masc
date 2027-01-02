(** Read the status of requests whose submission IDs a listener holds.
    The host checks the active channel both before and after the read. *)

val requested :
  resolve:(string -> (string, string) result) -> (string * Yojson.Safe.t) list ->
  (string * Radio_store.Requests.submission list, string) result

val response : channel:string -> Radio_store.Requests.receipt option list -> Yojson.Safe.t
(** The public projection. Proofs, names, messages and file paths stay private. *)

val protocol : Yojson.Safe.t

val read : state:string -> now:float -> (string * Yojson.Safe.t) list -> Yojson.Safe.t
(** This endpoint is paired with the station's replay route. Each read
    opens its own archive in [state]. Only the failing operation is
    reported to the host. Paths and storage errors stay private. *)

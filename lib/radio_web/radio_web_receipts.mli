(** Read the status of requests whose submission IDs a listener holds.
    The host checks the active channel both before and after the read. *)

val requested :
  resolve:(string -> (string, string) result) -> (string * Yojson.Safe.t) list ->
  (string * Radio_store.Requests.submission list, string) result

val response : channel:string -> Radio_store.Requests.receipt option list -> Yojson.Safe.t
(** The public projection. Proofs, names, messages and file paths stay private. *)

val read :
  Radio_store.Database.t -> state:string -> now:float -> channel:string ->
  Radio_store.Requests.submission list -> (Yojson.Safe.t, string) result
(** Include replay links only for published voice files in [state]. *)

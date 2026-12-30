(** Removal of an unused login folder: [POST /api/v1/runtime/models/logins/remove]. *)

val path : string

val body : service:string -> login:string -> Yojson.Safe.t
(** [login] is the one of {!Wire_model_connections.source.Kept_login}. *)

type removed = private { service : string; login : string }

val decode_removed : service:string -> login:string -> Yojson.Safe.t -> (removed, string) result
(** Only confirms removal of that account home. Other credential stores and
    sessions at the provider are outside the operation. *)

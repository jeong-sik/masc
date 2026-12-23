(** A login that stayed on this computer when its account was taken out, removed
    for good: [POST /api/v1/runtime/models/logins/remove]. *)

val path : string

val body : service:string -> login:string -> Yojson.Safe.t
(** [login] is the one of {!Wire_model_connections.source.Kept_login}. *)

val leaves_token : service:string -> bool
(** The server removes the folder of a login. Claude Code keeps its token in the
    keychain of macOS and not in that folder, so the token stays. *)

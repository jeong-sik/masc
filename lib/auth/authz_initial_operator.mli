(** The private first-install instruction describes one operator and one initial
    browser session. Its public encoding contains digests only. The workspace id
    in the first mode event commits to that complete encoding. *)
type t

val create
  :  expires:int
  -> keepers:Authz_types.Engine_name.t list
  -> (t * string * Authz_browser_session.Cookie.t, string) result

val workspace_id : t -> (Authz_types.Workspace_id.t, string) result
val user_id : t -> Authz_types.User_id.t
val operator_keepers : t -> Authz_types.Engine_name.t list
val encode : t -> string

(** The initial mode, enrollment, admission, Keeper and session records in order. *)
val records : t -> (Authz_zone.draft list, string) result

(** Both operations require the initial setup lock. Only verified records absent
    from the end of the installation's exact initial sequence may be appended. *)
val finish
  :  base_path:string
  -> external_store:string
  -> now_ms:(unit -> int)
  -> invite_lifetime_ms:int
  -> t
  -> (unit, string) result

val resume
  :  base_path:string
  -> external_store:string
  -> now_ms:(unit -> int)
  -> invite_lifetime_ms:int
  -> (unit, string) result

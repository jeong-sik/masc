(* This is what the session records of the authorization log
   add up to. A session that this module holds open, and not expired, lets the
   browser that holds its secret act as its principal. *)

(** The browser sessions that the session records of [authz.jsonl] add up to
    (design 5.2, plan C3). {!Authz_state} keeps one of these as its field and
    hands it every session record of a bootstrapped log.

    {b Who may write.} A human principal issues a session for themselves and
    revokes their own session. An Admin revokes the session of anyone. An issue
    may end, in the same record, the session that the same browser held
    ([replaces]), whoever it belonged to: the server puts a session there only
    after it matched the secret of the cookie. A service, the local operator,
    and the system authors write no session.

    {b One id.} A session id names one session for good: a revoked or replaced
    session keeps its id, so a later session takes another.

    {b Lifetime.} A session ends {!lifetime_ms} after the time of the record
    that issued it. No record says so; {!find_active} reads the time. Using a
    session does not make it last longer. Whether its principal is still
    active is for the caller to check, as principal records are not read
    here. *)

(** Seven days (user decision 2026-11-07). *)
val lifetime_ms : int

type status =
  | Open
  | Cut_off
      (** Its principal was stopped after it was issued ({!cut_off}). It acts no
          more. A record that ends it is still read. *)
  | Revoked  (** Its user signed out, or an Admin ended it. *)
  | Replaced of Authz_types.Session_id.t
      (** A new sign-in of the same browser ended it and issued this one. *)

type session = private
  { user_id : Authz_types.User_id.t
  ; secret_digest : Authz_session_event.Secret_digest.t
  ; issued_at_ms : int  (** The time of the record that issued it. *)
  ; status : status
  }

type t

val empty : t
val find : t -> Authz_types.Session_id.t -> session option

(** Every session of [user_id], open or not, in the order of the ids. *)
val of_user : t -> Authz_types.User_id.t -> (Authz_types.Session_id.t * session) list

(** Every open session of [user_id] is {!Cut_off}. {!Authz_state} asks this when
    a principal is stopped. The browser that held one signs in again. *)
val cut_off : t -> Authz_types.User_id.t -> t

(** Why a session does not act now. *)
type inactive =
  | Unknown  (** No session has this id. *)
  | Ended  (** It was revoked, replaced, or cut off. *)
  | Expired  (** It was issued {!lifetime_ms} or more before [now_ms]. *)

(** The open session with this id, if it has not expired at [now_ms]. *)
val find_active
  :  t
  -> Authz_types.Session_id.t
  -> now_ms:int
  -> (session, inactive) result

(** Every session of [user_id] that {!find_active} gives, in the order of the
    ids. *)
val active_of_user
  :  t
  -> Authz_types.User_id.t
  -> now_ms:int
  -> (Authz_types.Session_id.t * session) list

type refusal =
  | Already_issued of Authz_types.Session_id.t
      (** The id names a session, open or not. *)
  | Issued_for_another of
      { author : Authz_types.User_id.t
      ; user_id : Authz_types.User_id.t
      }
      (** A principal issues a session only for themselves. *)
  | User_not_active of Authz_types.User_id.t
      (** No active principal has this id: it never joined, or it is disabled
          or deleted. *)
  | Not_issued of Authz_types.Session_id.t
      (** A revocation or an issue names a session that was never issued. *)
  | Already_ended of Authz_types.Session_id.t
  | Not_the_owner of
      { session_id : Authz_types.Session_id.t
      ; author : Authz_types.User_id.t
      }
      (** A principal that is not an Admin revokes only their own session. This
          refusal comes before {!Already_ended}, so it says nothing of the
          status of another's session. *)
  | Not_a_human of Authz_types.Principal.t  (** A service has no browser session. *)
  | Not_a_session_author of Authz_records.Author.t
      (** The local operator or a system author, which {!Authz_record.admits}
          does not let write a session record. *)

val refusal_to_string : refusal -> string

(** What one session record does to the sessions. [at_ms] is the time of the
    record, [is_active] says whether a human principal is there and active, and
    [is_admin] whether it has an Admin assignment in force. *)
val apply
  :  t
  -> author:Authz_records.Author.t
  -> at_ms:int
  -> is_active:(Authz_types.User_id.t -> bool)
  -> is_admin:(Authz_types.User_id.t -> bool)
  -> Authz_session_event.t
  -> (t, refusal) result

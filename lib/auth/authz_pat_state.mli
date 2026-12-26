(* This is what the PAT records of the authorization log
   add up to. A PAT that this module holds open, and not expired, lets the
   holder of its token act as its Human within its scope. *)

(** The scoped PATs that the PAT records of [authz.jsonl] add up to (design
    4.4, plan C4-4). {!Authz_state} keeps one of these as its field and hands
    it every PAT record of a bootstrapped log.

    {b Who may write.} An active human principal issues a PAT for themselves
    and revokes their own PAT. An Admin revokes the PAT of anyone and issues
    none for another. A service, the local operator, and the system authors
    write no PAT.

    {b One id.} A PAT id names one PAT for good: a revoked PAT keeps its id.

    {b Expiry.} A PAT with an expiry has expired when the time is not before
    it (design 4.4). No record says so; {!find_active} reads the time. Whether
    its Human is still active is for the caller to check, as principal records
    are not read here. *)

type status =
  | Open
  | Cut_off
      (** Its Human was stopped after it was issued ({!cut_off}). It acts no
          more. A record that revokes it is still read. *)
  | Revoked

type pat = private
  { user_id : Authz_types.User_id.t
  ; secret_digest : Authz_credential_token.Pat.Digest.t
  ; scope : Authz_types.Authorization_scope.t
  ; expires_at_ms : int option
  ; name : Authz_name.t option  (** What its Human called it, if they gave a name. *)
  ; issued_at_ms : int  (** The time of the record that issued it. *)
  ; status : status
  }

type t

val empty : t
val find : t -> Authz_types.Pat_id.t -> pat option

(** Every PAT of [user_id], open or not, in the order of the ids. *)
val of_user : t -> Authz_types.User_id.t -> (Authz_types.Pat_id.t * pat) list

(** Every open PAT of [user_id] is {!Cut_off}. {!Authz_state} asks this when a
    principal is stopped. The client that held one gets a new PAT. *)
val cut_off : t -> Authz_types.User_id.t -> t

(** Why a PAT does not act now. *)
type inactive =
  | Unknown  (** No PAT has this id. *)
  | Ended  (** It was revoked or cut off. *)
  | Expired  (** Its expiry is not after [now_ms]. *)

(** The open PAT with this id, if it has not expired at [now_ms]. *)
val find_active : t -> Authz_types.Pat_id.t -> now_ms:int -> (pat, inactive) result

(** Every PAT of [user_id] that {!find_active} gives, in the order of the ids. *)
val active_of_user
  :  t
  -> Authz_types.User_id.t
  -> now_ms:int
  -> (Authz_types.Pat_id.t * pat) list

type refusal =
  | Already_issued of Authz_types.Pat_id.t  (** The id names a PAT, open or not. *)
  | Issued_for_another of
      { author : Authz_types.User_id.t
      ; user_id : Authz_types.User_id.t
      }
      (** A principal issues a PAT only for themselves. *)
  | User_not_active of Authz_types.User_id.t
      (** No active principal has this id: it never joined, or it is disabled
          or deleted. *)
  | Not_issued of Authz_types.Pat_id.t
  | Already_revoked of Authz_types.Pat_id.t
  | Not_the_owner of
      { pat_id : Authz_types.Pat_id.t
      ; author : Authz_types.User_id.t
      }
      (** A principal that is not an Admin revokes only their own PAT. This
          refusal comes before {!Already_revoked}, so it says nothing of the
          status of another's PAT. *)
  | Not_a_human of Authz_types.Principal.t  (** A service has no PAT. *)
  | Not_a_pat_author of Authz_records.Author.t
      (** The local operator or a system author, which {!Authz_record.admits}
          does not let write a PAT record. *)

val refusal_to_string : refusal -> string

(** What one PAT record does to the PATs. [at_ms] is the time of the record,
    [is_active] says whether a human principal is there and active, and
    [is_admin] whether it has an Admin assignment in force. *)
val apply
  :  t
  -> author:Authz_records.Author.t
  -> at_ms:int
  -> is_active:(Authz_types.User_id.t -> bool)
  -> is_admin:(Authz_types.User_id.t -> bool)
  -> Authz_pat_event.t
  -> (t, refusal) result

(* An Admin issues and revokes invitations here. Whoever
   holds the token of an open invitation joins the installation, as an Admin
   if the invitation says so, and narrowed by a permission set if it names
   one. *)

(** What an Admin does to the invitations with the writer zone (plan C6 ③):
    issue one, or revoke one. The routes of {!Login_invite_routes} call these;
    nothing here reads a request.

    The zone checks each record with {!Authz_state.apply} inside its lock and
    refuses it with the reason of the state ([Commit_failed (Refused _)]), so
    who may write and what may be written are decided there
    ({!Authz_invite_state}): the author is an Admin that acts, an issued
    invitation takes an id and a token digest no invitation had, a permission
    set that it names exists, and a revoked one is open. The revocation is a
    [Revoke] intent of the invitation, which the zone writes to the external
    store before the record (design 8.2).

    The host-local operator issues the first Admin invitation without a
    server ({!Authz_activation}). *)

(** What the person who joins through an invitation gets. Only a Member is
    narrowed, so there is no Admin and no Player with a permission set to ask
    for. *)
type gives =
  | Role of Authz_invite_event.role  (** The role, with all it holds. *)
  | Narrowed_member of Authz_types.Permission_set_id.t
      (** The role [Member], and this permission set from the admission on. *)

(** An invitation that was just committed. [token] is written nowhere: the
    log holds its digest, and the answer to the Admin is the only place it
    leaves the server. *)
type issued =
  { invite_id : Authz_types.Invite_id.t
  ; token : string
  ; expires_at_ms : int
  ; role : Authz_invite_event.role
  }

(** How long an invitation of an Admin stays open: as long as one of the
    operator ({!Authz_activation.admin_invitation_lifetime_ms}). *)
val lifetime_ms : int

(** [issue zone ~admin ~draw ~now_ms gives] writes an invitation that gives
    [gives] as the human principal [admin]. It expires {!lifetime_ms} after
    [now_ms ()]. When supplied, [request_id] is the invitation id. The
    writer zone accepts it at most once, including after revocation. A
    duplicate never returns the original token or issues another invitation.
    [draw ()] gives 32 random bytes as lowercase hex ({!Random_id.hex} in the
    server). The token is always drawn here. Without a request id, the
    invitation id is drawn here too, up to {!Authz_write.attempts} times. *)
val issue
  :  ?request_id:Authz_types.Invite_id.t
  -> Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> draw:(unit -> string)
  -> now_ms:(unit -> int)
  -> gives
  -> (issued, Authz_write.error) result

(** [revoke zone ~admin invite_id] revokes an open invitation as the human
    principal [admin]. *)
val revoke
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> Authz_types.Invite_id.t
  -> (unit, Authz_write.error) result

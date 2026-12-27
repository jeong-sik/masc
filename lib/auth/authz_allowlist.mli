(* An Admin writes the allowlist here. An entry lets its
   identity join the installation as a Member at its first sign-in, narrowed by
   a permission set if the entry names one. *)

(** What an Admin does to the allowlist with the writer zone (plan C2d):
    register an identity, or remove an entry. The routes of plan C3 call these
    for the screen of plan C6; nothing here reads a request.

    The zone checks each record with {!Authz_state.apply} inside its lock and
    refuses it with the reason of the state ([Commit_failed (Refused _)]), so
    who may write and what may be written are decided there: the author is an
    Admin that acts, a registered identity has no open entry and is bound to no
    principal, a permission set that the entry names exists, and a removed entry
    is open. The removal is a [Revoke] intent of the entry, which the zone writes
    to the external store before the record (design 8.2).

    A registration id is drawn here, and drawn again while the snapshot names
    it, at most {!Authz_write.attempts} times. *)

type registered =
  { registration_id : Authz_types.Registration_id.t
  ; previously_deleted : bool
        (** A deleted principal was bound to this identity (design 5.1-6). The
            entry is written all the same, and the person joins as a new
            principal. *)
  }

(** [register zone ~admin ~draw ~narrowed_to identity] writes an entry for
    [identity] as the human principal [admin]. The person who joins through it
    holds the permission set [narrowed_to] from their admission on, or has the
    whole role Member with [None]. [draw ()] gives 32 random lowercase hex
    characters for the id ({!Random_id.hex} in the server). *)
val register
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> draw:(unit -> string)
  -> narrowed_to:Authz_types.Permission_set_id.t option
  -> Authz_external_identity.t
  -> (registered, Authz_write.error) result

(** [remove zone ~admin registration_id] removes an open entry as the human
    principal [admin]. *)
val remove
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> Authz_types.Registration_id.t
  -> (unit, Authz_write.error) result

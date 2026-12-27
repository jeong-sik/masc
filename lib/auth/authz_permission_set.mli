(* An Admin writes permission sets and their attachments here. A set narrows
   the people it is attached to inside their role; it never grants more than
   the role. *)

(** What an Admin does to permission sets with the writer zone
    (RFC a-person-is-narrowed-inside-their-role, L2): create, revise, and
    delete permission sets, and attach or detach a set on a Member. The routes
    of {!Login_permission_set_routes} call these; nothing here reads an HTTP
    request.

    The zone checks each record with {!Authz_state.apply} inside its lock and
    refuses it with the reason of the state ([Commit_failed (Refused _)]), so
    who may write and what may be written are decided there: the author is an
    active Admin, names are unique among existing sets, a set that a
    non-deleted principal holds or that somebody can still join with
    ({!Authz_state.ways_in}) cannot be deleted, and only a Member may have one
    attached. An attachment and a revision write an external-store intent,
    because each takes something away from who holds the set
    ({!Authz_state.applied}).

    A permission set id is drawn here, and drawn again while the snapshot
    names it, at most {!Authz_write.attempts} times. *)

(** [create zone ~admin ~draw definition] writes a [Created] permission set
    record as the human principal [admin]. [draw ()] gives 32 random lowercase
    hex characters for the id ({!Random_id.hex} in the server). *)
val create
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> draw:(unit -> string)
  -> Authz_permission_set_event.definition
  -> (Authz_types.Permission_set_id.t, Authz_write.error) result

(** [revise zone ~admin permission_set_id definition] replaces the definition
    of an existing permission set as the human principal [admin]. *)
val revise
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> Authz_types.Permission_set_id.t
  -> Authz_permission_set_event.definition
  -> (unit, Authz_write.error) result

(** [delete zone ~admin permission_set_id] deletes, as the human principal
    [admin], a permission set that nobody holds and that no open invitation or
    allowlist entry names. *)
val delete
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> Authz_types.Permission_set_id.t
  -> (unit, Authz_write.error) result

(** [attach zone ~admin ~user_id permission_set_id] attaches
    [permission_set_id] to the Member [user_id] as the human principal [admin].
    Another set that the person holds is replaced in the one record, so they are
    never without one in between. The set they hold already is refused with
    {!Authz_permission_set_state.Already_attached}, unless an attachment to them
    was given up ({!Authz_state.attachment_given_up}): then the record closes
    that block. The state itself takes such a record in both cases, so this is
    asked here, on the state the record lands on, and never of a replay. *)
val attach
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> user_id:Authz_types.User_id.t
  -> Authz_types.Permission_set_id.t
  -> (unit, Authz_write.error) result

(** [detach zone ~admin ~user_id] detaches the permission set held by
    [user_id] as the human principal [admin]. *)
val detach
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> user_id:Authz_types.User_id.t
  -> (unit, Authz_write.error) result

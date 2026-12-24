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
    active Admin, names are unique among existing sets, a set held by any
    non-deleted principal cannot be deleted, and only a Member without a set
    may have one attached. Neither record writes an external-store intent.

    A permission set id is drawn here, and drawn again while the snapshot
    names it, at most {!attempts} times. *)

type error =
  | Id_not_drawn of Authz_id.error  (** [draw] gave a value that is not an id. *)
  | Body_not_built of Authz_body.error
  | Commit_failed of Authz_zone.error
      (** The zone says what it wrote. [Refused] is the reason of the state,
          and nothing was written. *)

val error_to_string : error -> string

(** Three. *)
val attempts : int

(** [create zone ~admin ~draw definition] writes a [Created] permission set
    record as the human principal [admin]. [draw ()] gives 32 random lowercase
    hex characters for the id ({!Random_id.hex} in the server). *)
val create
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> draw:(unit -> string)
  -> Authz_permission_set_event.definition
  -> (Authz_types.Permission_set_id.t, error) result

(** [revise zone ~admin permission_set_id definition] replaces the definition
    of an existing permission set as the human principal [admin]. *)
val revise
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> Authz_types.Permission_set_id.t
  -> Authz_permission_set_event.definition
  -> (unit, error) result

(** [delete zone ~admin permission_set_id] deletes an unheld permission set as
    the human principal [admin]. *)
val delete
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> Authz_types.Permission_set_id.t
  -> (unit, error) result

(** [attach zone ~admin ~user_id permission_set_id] attaches
    [permission_set_id] to the Member [user_id] as the human principal
    [admin]. *)
val attach
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> user_id:Authz_types.User_id.t
  -> Authz_types.Permission_set_id.t
  -> (unit, error) result

(** [detach zone ~admin ~user_id] detaches the permission set held by
    [user_id] as the human principal [admin]. *)
val detach
  :  Authz_zone.t
  -> admin:Authz_types.User_id.t
  -> user_id:Authz_types.User_id.t
  -> (unit, error) result

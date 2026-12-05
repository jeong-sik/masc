(* This module writes and reads the body of the record that
   attaches a permission set to a person or detaches it. A person holds at
   most one set. *)

(** The body of a permission set attachment record (RFC
    a-person-is-narrowed-inside-their-role 2.2 and 2.4).

    {b Body.} An object whose first member is [event]. An attachment is
    [{"event":"attached","user_id":...,"permission_set_id":...}] and a
    detachment [{"event":"detached","user_id":...}], with the members in this
    order, every member a string. The labels are on disk and renaming one
    orphans every record written with it.

    This module does not know who may write the record, whether the person or
    the set exists, nor whether the person already holds a set
    ({!Authz_permission_set_state} decides). *)

type t =
  | Attached of
      { user_id : Authz_types.User_id.t
      ; permission_set_id : Authz_types.Permission_set_id.t
      }
  | Detached of { user_id : Authz_types.User_id.t }

val user_id : t -> Authz_types.User_id.t
val equal : t -> t -> bool

(** The body of the record. No error can come from a value of {!t}: ids are
    ASCII. The result keeps the type of {!Authz_body.object_}. *)
val to_body : t -> (Authz_body.t, Authz_body.error) result

(** Why a body is not the body of an attachment record. *)
type error =
  | Not_an_object
  | Unknown_event of string  (** The first member is [event], but not a label of it. *)
  | Wrong_members
      (** An object, but not exactly the members of one event, in their order,
          every one a string. *)
  | Invalid_user_id of Authz_id.error
  | Invalid_permission_set_id of Authz_id.error

val error_to_string : error -> string

(** Reads a body. The first check that fails is the result. *)
val of_body : Authz_body.t -> (t, error) result

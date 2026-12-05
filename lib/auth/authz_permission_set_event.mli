(* This module writes and reads the body of the record that
   creates, revises, or deletes a permission set. A set narrows the people it
   is attached to inside their role; it never gives more than the role. *)

(** The body of a permission set record (RFC a-person-is-narrowed-inside-their-role
    2.1 and 2.4): a set that was created, revised, or deleted.

    {b A set.} A name shown to people, the permissions it keeps, and the
    runtimes and effects it keeps. Its channels are always every channel
    (RFC 8, Q4), so the type holds no channel dimension and a body that names
    one is refused.

    {b Body.} An object whose first member is [event]. A created set is
    [{"event":"created","permission_set_id":...,"name":...,"permissions":[...],"scope":...}],
    a revised one the same with ["revised"], and a deleted one
    [{"event":"deleted","permission_set_id":...}], with the members in this
    order. [permissions] lists {!Masc_domain.permission_to_string} labels in the
    order of {!Masc_domain.all_of_permission}, each once. [scope] is an object
    of {!Authz_scope_body} whose [channels] is ["all"]. The labels are on disk
    and renaming one orphans every record written with it.

    This module does not know who may write the record, nor whether the set
    exists ({!Authz_permission_set_state} decides). *)

(** The name of a set, shown to people. Not empty, without spaces at either
    end, and without ASCII control characters. *)
module Name : sig
  type t

  type error =
    | Empty
    | Untrimmed  (** It starts or ends with white space. *)
    | Control_character of { index : int }

  val error_to_string : error -> string
  val of_string : string -> (t, error) result
  val to_string : t -> string
  val equal : t -> t -> bool
end

(** The permissions a set keeps: each at most once, in the order of
    {!Masc_domain.all_of_permission}. *)
module Permissions : sig
  type t

  (** Drops repeats and puts the rest in the canonical order. *)
  val of_list : Masc_domain.permission list -> t

  val to_list : t -> Masc_domain.permission list
  val mem : Masc_domain.permission -> t -> bool
  val equal : t -> t -> bool
end

(** The runtimes and effects a set keeps. *)
type scope =
  { runtimes : Authz_types.Runtime_scope.t
  ; allowed_effects : Authz_types.Effect_scope.t
  }

val scope_equal : scope -> scope -> bool

(** The scope with every channel, as {!Authz_decision} reads a scope. *)
val authorization_scope : scope -> Authz_types.Authorization_scope.t

type definition =
  { name : Name.t
  ; permissions : Permissions.t
  ; scope : scope
  }

val definition_equal : definition -> definition -> bool

type t =
  | Created of
      { permission_set_id : Authz_types.Permission_set_id.t
      ; definition : definition
      }
  | Revised of
      { permission_set_id : Authz_types.Permission_set_id.t
      ; definition : definition
      }
      (** The new definition replaces the old one whole. *)
  | Deleted of { permission_set_id : Authz_types.Permission_set_id.t }

val permission_set_id : t -> Authz_types.Permission_set_id.t
val equal : t -> t -> bool

(** The body of the record. [Invalid_utf8] comes from a name that is not
    UTF-8; no other error can come from a value of {!t}. *)
val to_body : t -> (Authz_body.t, Authz_body.error) result

(** Why a body is not the body of a permission set record. *)
type error =
  | Not_an_object
  | Unknown_event of string  (** The first member is [event], but not a label of it. *)
  | Wrong_members
      (** An object, but not exactly the members of one event, in their order:
          [permissions] a list, [scope] an object, and the others strings. *)
  | Invalid_permission_set_id of Authz_id.error
  | Invalid_name of Name.error
  | Unknown_permission of string
  | Permissions_out_of_order
      (** A label repeats, or the labels are not in the canonical order. *)
  | Invalid_scope of Authz_scope_body.error
  | Channels_not_all  (** The scope limits channels, which a set never does. *)

val error_to_string : error -> string

(** Reads a body. The first check that fails is the result. *)
val of_body : Authz_body.t -> (t, error) result

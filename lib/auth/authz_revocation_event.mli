(* This module writes and reads the body of a record that revokes a
   permissioned subject. A revoked Runtime grant stops delegated turns on that
   Runtime immediately. *)

(** The body of a record of kind [Permission_revocation] (RFC
    a-person-is-narrowed-inside-their-role 3.1): revokes one
    {!Authz_records.Subject.t}.

    {b Body.} [{"subject":...}], with this single member. [subject] has the
    shape that {!Authz_external_store} and {!Authz_cancel_event} write for the
    subject of a change: for example [{"type":"grant","id":"grant-1"}]. A body
    with other members or a member of another type is refused. The labels are
    on disk, and renaming one orphans every record written with it.

    This module does not know who may write the record ({!Authz_record.admits}
    and {!Authz_state} decide that), nor whether the subject may be revoked. *)

type t = { subject : Authz_records.Subject.t }

val equal : t -> t -> bool

(** The body of the record. The error cannot come from a value of {!t}. It is
    returned because {!Authz_body.t} can only be made through functions that
    check. *)
val to_body : t -> (Authz_body.t, Authz_body.error) result

type error =
  | Not_an_object
  | Wrong_members
      (** Not exactly [subject], an object. *)
  | Invalid_subject  (** [subject] is not one of the shapes of a subject. *)

val error_to_string : error -> string

(** Reads a body. The first check that fails is the result, in the order of the
    constructors of {!error}. *)
val of_body : Authz_body.t -> (t, error) result

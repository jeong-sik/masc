(* This module writes and reads the body of the record that delegates a
   Runtime grant to another human principal. The effects and expiry this body
   names are the only ones the grantee's Keeper turns on that Runtime may
   spend. *)

(** The body of a record of kind [Runtime_grant] (design 4.2-1 and 4.3, RFC
    a-person-is-narrowed-inside-their-role 3.1): a Runtime owner grants
    another active non-Player human principal delegated use of their Runtime.

    {b Body.}
    [{"event":"delegated_granted","grant_id":...,"runtime_id":...,"grantee":...,"allowed_effects":[...],"expires_at_ms":...}],
    with the members in this order. [grant_id], [runtime_id], and [grantee] are
    strings; [allowed_effects] is a non-empty list of effect labels in strictly
    ascending order ({!Authz_scope_body.effect_set_to_body}); [expires_at_ms]
    is an integer (milliseconds since the epoch) or [null]. The labels are on
    disk and renaming one orphans every record written with it. A body with
    other members, the same members in another order, or a member of another
    type is refused.

    This module does not know who may write the record ({!Authz_record.admits}
    and {!Authz_state} decide that), who owns the Runtime, nor whether the
    grantee already holds an active grant on it. *)

type t =
  | Delegated_granted of
      { grant_id : Authz_types.Grant_id.t
      ; runtime_id : Authz_types.Runtime_id.t
      ; grantee : Authz_types.User_id.t
      ; allowed_effects : Authz_types.Effect.Set.t
      ; expires_at_ms : int option
      }

val equal : t -> t -> bool

(** The body of the record. [Integer_out_of_range] comes from an
    [expires_at_ms] outside the range of {!Authz_body.int}; no other error can
    come from a value of {!t}. *)
val to_body : t -> (Authz_body.t, Authz_body.error) result

(** Why a body is not the body of a Runtime grant record. *)
type error =
  | Not_an_object
  | Unknown_event of string  (** The first member is [event], but not a label of it. *)
  | Wrong_members
      (** An object, but not exactly the members of one event, in their order,
          each of its type. *)
  | Invalid_grant_id of Authz_id.error
  | Invalid_runtime_id of Authz_id.error
  | Invalid_grantee of Authz_id.error
  | Invalid_effects of Authz_scope_body.error
  | Empty_effects  (** A delegated grant names at least one effect. *)

val error_to_string : error -> string

(** Reads a body. The first check that fails is the result: it is an object,
    its first member names an event, its members are those of that event, and
    then each id and [allowed_effects] are checked in member order. *)
val of_body : Authz_body.t -> (t, error) result

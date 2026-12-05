(* This module writes and reads the body of the records
   that make a person the owner of a Keeper and give the Keeper a Runtime. The
   owner this body names is the only person whose Runtimes the Keeper may be
   given. *)

(** The body of a record of a Keeper (design 4.3, plan D1-5): a person makes a
    Keeper and is its owner, and the owner gives it one of their Runtimes.
    The local operator can also register the engine name of an existing fleet
    Keeper, which keeps its operator Runtime configuration.

    {b Keeper.} In the first stage a Keeper of a person has one owner (design
    4.3). Its turns run as the owner, on a Runtime whose Self grant the owner
    holds. In multi-account mode the Runtime a Keeper is given is in the log,
    not in [runtime.toml]: the Runtimes of a person are made from the log and a
    provider template, and no provider of [runtime.toml] declares them (user
    decision 2026-11-09).

    {b Turns.} The record that makes a Keeper also names the policy its turns
    run under (user decision 2026-11-09): the owner is both the initiator and
    the executor of every turn, and [turn_scope] limits the Runtimes, channels
    and effects of that pair. The policy is data in the log, so a turn is
    decided against what the owner wrote, never against a default in code.

    {b Readers.} The owner decides who besides them reads the Keeper's private
    records: only the owner, or the shared pool of every credential that
    holds [CanReadState] (RFC keeper-events-reach-their-readers D6). A Keeper
    is made [Owner_only].

    {b Body.}
    [{"event":"made","keeper_id":...,"user_id":...,"engine_name":...,"policy_id":...,"turn_scope":{...}}]
    [{"event":"assigned","keeper_id":...,"runtime_id":...}],
    [{"event":"readers_set","keeper_id":...,"readers":...}], and
    [{"event":"operator_registered","engine_name":...}], with the
    members in this order. [turn_scope] is a body of {!Authz_scope_body},
    [readers] a label of {!readers_to_string}, and every other value a
    string. An assignment and a readers change name no person: the author is
    the owner. The labels are on disk and renaming one orphans every record
    written with it. A body with other members, the same members in another
    order, or a member of another type is refused.

    This module does not know who may write the record ({!Authz_record.admits}
    and {!Authz_state} decide that), whether the Keeper was made before, nor
    whose the Runtime is. *)

(** Who reads a Person Keeper's private records besides its owner. *)
type readers =
  | Owner_only
  | Shared_pool
      (** Every credential that holds [CanReadState], while the owner is
          active and not held by a revocation the store gave up. The pool
          reads the records in full, tool results included. *)

(** [owner_only] or [shared_pool]. The record holds it on disk. *)
val readers_to_string : readers -> string

(** The readers of a label of {!readers_to_string}. *)
val readers_of_string : string -> readers option

val equal_readers : readers -> readers -> bool

type t =
  | Made of
      { keeper_id : Authz_types.Keeper_id.t
      ; user_id : Authz_types.User_id.t  (** The owner, who makes it. *)
      ; engine_name : Authz_types.Engine_name.t
          (** The installation-wide engine name under which this Keeper runs. *)
      ; policy_id : Authz_types.Policy_id.t
          (** The policy the owner's turns of this Keeper run under. *)
      ; turn_scope : Authz_types.Authorization_scope.t  (** The limits of that policy. *)
      }
  | Assigned of
      { keeper_id : Authz_types.Keeper_id.t
      ; runtime_id : Authz_types.Runtime_id.t
          (** The Runtime its turns run on, from now on. *)
      }
  | Readers_set of
      { keeper_id : Authz_types.Keeper_id.t
      ; readers : readers  (** Who reads it from now on. *)
      }
  | Operator_registered of Authz_types.Engine_name.t

val equal : t -> t -> bool
val record_kind : t -> Authz_record.Kind.t

(** The body of the record. An error comes only from {!Authz_body}. *)
val to_body : t -> (Authz_body.t, Authz_body.error) result

(** Why a body is not the body of a Keeper record. *)
type error =
  | Not_an_object
  | Unknown_event of string  (** The first member is [event], but not a label of it. *)
  | Wrong_members
      (** An object, but not exactly the members of one event, in their order,
          each of its type. *)
  | Wrong_record_kind
  | Invalid_keeper_id of Authz_id.error
  | Invalid_user_id of Authz_id.error
  | Invalid_engine_name of Authz_id.error
  | Invalid_runtime_id of Authz_id.error
  | Invalid_policy_id of Authz_id.error
  | Invalid_turn_scope of Authz_scope_body.error
  | Invalid_readers of string  (** Not a label of {!readers_to_string}. *)

val error_to_string : error -> string

(** Reads a body. The first check that fails is the result: it is an object,
    its first member names an event, its members are those of that event, and
    then each id, in the order of the members, is one. *)
val of_body : Authz_body.t -> (t, error) result

(* This is what the Keeper records of the authorization
   log add up to. The owner this module names for a Keeper is the only person
   whose Runtimes the Keeper may be given, and the Runtime it names is the one
   its turns run on. *)

(** The Keepers that the Keeper records of [authz.jsonl] add up to (design 4.3,
    plan D1-5). {!Authz_state} keeps one of these as its field and hands it
    every Keeper record of a bootstrapped log.

    {b Who may write.} An active human principal makes a Keeper for
    themselves, gives it a Runtime they own, and decides who reads it
    ({!Authz_keeper_event.readers}). An Admin makes none for another
    person, gives no Runtime to the Keeper of another person, puts no
    Keeper of another person in the shared pool, and gives their own
    Keeper no Runtime of another person. The local operator
    or an active human Admin can register an operator Keeper engine name (D3).
    A service and the system authors write no Keeper records.

    {b One name per person.} A Keeper is named by its owner and its id (user
    decision 2026-11-12, issue #51073). Two persons may each make a Keeper of
    one id, and they are two Keepers: neither person reads, takes or changes
    the other's. Once made, a Keeper keeps its owner, and no record of that
    owner makes it again. An assignment names no person, so the Keeper it
    names is its author's. A registered operator Keeper keeps its TOML
    assignment and reserves its engine name across the installation. A
    later assignment replaces the Runtime of an earlier one. A Keeper
    with no assignment has no Runtime and falls back to none (user decision
    2026-11-08). A policy id names one Keeper's policy for good: no other
    Keeper record names it again. *)

type keeper =
  { owner : Authz_types.User_id.t
  ; engine_name : Authz_types.Engine_name.t
      (** The installation-wide engine name of this Keeper. *)
  ; policy_id : Authz_types.Policy_id.t
      (** The policy the owner's turns of this Keeper run under. *)
  ; turn_scope : Authz_types.Authorization_scope.t  (** The limits of that policy. *)
  ; runtime : Authz_types.Runtime_id.t option
      (** The Runtime of the latest assignment; [None] until the first. *)
  ; readers : Authz_keeper_event.readers
      (** Who besides the owner reads its private records: [Owner_only]
          when made, then what the owner's latest readers change says. *)
  }

type t

type engine_owner =
  | Operator
  | Person of Authz_types.User_id.t * Authz_types.Keeper_id.t

val empty : t

(** True when the installation has zero registered Keepers across both owner kinds. *)
val is_empty : t -> bool

(** The owner registered for an installation-wide engine name. [None] means
    the name has no Keeper record, or is invalid. *)
val engine_owner : t -> string -> engine_owner option

(** The Keeper of this id that [owner] made, if they made one. *)
val find : t -> owner:Authz_types.User_id.t -> Authz_types.Keeper_id.t -> keeper option

(** The owner, Keeper id, and Keeper record for an installation-wide engine
    name string, if a Keeper was made with that engine name. *)
val find_by_engine_name
  :  t
  -> string
  -> (Authz_types.User_id.t * Authz_types.Keeper_id.t * keeper) option

(** The Keepers this person owns, in the order of their ids. *)
val owned_by : t -> Authz_types.User_id.t -> (Authz_types.Keeper_id.t * keeper) list

(** All person-owned Keepers, in the order of [(owner, keeper_id)]. *)
val all : t -> (Authz_types.User_id.t * Authz_types.Keeper_id.t * keeper) list

(** All registered operator Keeper engine names, in ascending order. *)
val operator_engine_names : t -> Authz_types.Engine_name.t list

type refusal =
  | Already_made of Authz_types.Keeper_id.t  (** Its owner made it before. *)
  | Engine_name_already_used of Authz_types.Engine_name.t
      (** Another Keeper record of this installation named this engine name. *)
  | Policy_named_before of Authz_types.Policy_id.t
      (** Another Keeper's record named this policy id. *)
  | Not_made of Authz_types.Keeper_id.t
      (** An assignment or a readers change for a Keeper its author never
          made. A Keeper of that id that another person made is not theirs
          to change. *)
  | Made_for_another of
      { author : Authz_types.User_id.t
      ; user_id : Authz_types.User_id.t
      }
      (** A principal makes a Keeper only for themselves, an Admin too. *)
  | Runtime_not_made of Authz_types.Runtime_id.t
  | Not_the_owners_runtime of
      { keeper_id : Authz_types.Keeper_id.t
      ; runtime_id : Authz_types.Runtime_id.t
      ; runtime_owner : Authz_types.User_id.t
      }
      (** The Runtime is another person's: its Self grant is not the Keeper
          owner's (design 4.3). *)
  | User_not_active of Authz_types.User_id.t
      (** No active principal has this id: it never joined, or it is disabled
          or deleted. *)
  | Not_a_human of Authz_types.Principal.t
  | Not_a_keeper_author of Authz_records.Author.t
      (** This author may not write this Keeper event. *)

val refusal_to_string : refusal -> string

(** What one Keeper record does to the Keepers. [is_active] says whether a
    human principal is there and active, [is_admin] whether a human principal
    has an active Admin assignment in force, [runtime_owner] who owns a
    Runtime, if it was made, and [has_delegated_grant] whether [grantee] holds
    an active delegated grant on that Runtime (RFC
    a-person-is-narrowed-inside-their-role 3.1). *)
val apply
  :  t
  -> author:Authz_records.Author.t
  -> is_active:(Authz_types.User_id.t -> bool)
  -> is_admin:(Authz_types.User_id.t -> bool)
  -> runtime_owner:(Authz_types.Runtime_id.t -> Authz_types.User_id.t option)
  -> has_delegated_grant:(grantee:Authz_types.User_id.t -> Authz_types.Runtime_id.t -> bool)
  -> Authz_keeper_event.t
  -> (t, refusal) result

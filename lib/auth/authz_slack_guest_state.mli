(** The guest record history replayed from [authz.jsonl]. Historical
    person and channel records remain readable. Only a code redeemed for
    the current owner registration can admit a guest. See
    {!Authz_slack_guest.admits} and {!Authz_slack_guest.current_keepers}.

    {b The Keeper.} A grant names its Keeper by its engine name, which must
    name a Keeper of the state: a Person Keeper, or a registered Operator
    Keeper.

    {b Who may write.} The Keeper manager must be active: the owner of a
    Person Keeper, or an Admin for an Operator Keeper. {!Authz_state} asks more
    of a code grant. Only the registered OAuth owner makes one, for the
    registration that issued the code, and only that owner ends one of a Person
    Keeper. The registered owner of an Operator Keeper may be away, so every
    active Admin ends its guests.

    {b One id.} A grant id names one grant for good: a revoked grant keeps its
    id, so a later grant of the same guest takes another.

    {b One live grant per subject.} A code grant identifies the owner
    registration, Slack workspace and Slack user. A previous registration
    cannot prevent a new invitation.

    Whether the owner of a Person Keeper still acts, and whether the
    revocation of a grant was given up, is for {!Authz_slack_guest.admits} to
    check: principal records and the external store are not read here. *)

type grant =
  { engine_name : Authz_types.Engine_name.t
  ; subject : Authz_slack_guest_event.subject
  }

(** Who let a guest in, and when: the author and the time of the record that
    made the grant. *)
type let_in =
  { by : Authz_types.User_id.t
  ; at_ms : int
  }

type t

val empty : t

(** Whether a grant, live or revoked, has this id. *)
val mem : t -> Authz_types.Slack_guest_grant_id.t -> bool

(** The live grant with this id. A revoked one is not found. *)
val find : t -> Authz_types.Slack_guest_grant_id.t -> grant option

(** The live grants of the Keeper of this engine name, in the order of their
    ids. *)
val grants_of_keeper
  :  t
  -> Authz_types.Engine_name.t
  -> (Authz_types.Slack_guest_grant_id.t * grant) list

(** {!grants_of_keeper}, each with who let its guest in. *)
val let_in_to_keeper
  :  t
  -> Authz_types.Engine_name.t
  -> (Authz_types.Slack_guest_grant_id.t * grant * let_in) list

(** Keepers with a live ledger entry in name order, including historical
    subjects. Use {!Authz_slack_guest.current_keepers} for a caller's view. *)
val keepers : t -> Authz_types.Engine_name.t list

(** Ends every live grant of a Keeper, when the Keeper is gone from the
    state: when its owner is deleted. No revocation record is written: a
    deleted principal writes nothing, and nobody may grant on that Keeper
    again. The ids stay used. *)
val forget_keeper : t -> Authz_types.Engine_name.t -> t

(** A Keeper as a grant reads it. *)
type keeper =
  | Person_keeper of Authz_types.User_id.t  (** Its owner. *)
  | Operator_keeper

type refusal =
  | Grant_id_used of Authz_types.Slack_guest_grant_id.t
      (** The id names a grant, live or revoked. *)
  | Unknown_keeper of Authz_types.Engine_name.t
      (** No Keeper of the state has this engine name. *)
  | Not_keeper_owner of
      { author : Authz_types.User_id.t
      ; engine_name : Authz_types.Engine_name.t
      }
      (** The Keeper is the Person Keeper of another person. An Admin is
          refused the same way. *)
  | Not_admin of
      { author : Authz_types.User_id.t
      ; engine_name : Authz_types.Engine_name.t
      }
      (** The Keeper is an Operator Keeper and the author is not an Admin. *)
  | User_not_active of Authz_types.User_id.t
      (** No active principal has this id: it never joined, or it is disabled
          or deleted. *)
  | Not_a_human of Authz_types.Principal.t  (** A service grants no Slack guest. *)
  | Not_a_guest_author of Authz_records.Author.t
      (** The local operator or a system author, which {!Authz_record.admits}
          does not let write a Slack guest record. *)
  | Already_granted of Authz_types.Slack_guest_grant_id.t
      (** The Keeper has this live grant of the same person or channel. *)
  | Not_granted of Authz_types.Slack_guest_grant_id.t
      (** No live grant has this id: none was made, or it was revoked. *)

val refusal_to_string : refusal -> string

(** What one Slack guest record does to the grants. [at_ms] is the time of the
    record, [is_active] says whether a human principal is there and active,
    [is_admin] whether it has an Admin assignment in force while active, and
    [keeper_of] what Keeper an engine name names. A revocation is judged on
    the Keeper of the grant it names. *)
val apply
  :  t
  -> author:Authz_records.Author.t
  -> at_ms:int
  -> is_active:(Authz_types.User_id.t -> bool)
  -> is_admin:(Authz_types.User_id.t -> bool)
  -> keeper_of:(Authz_types.Engine_name.t -> keeper option)
  -> Authz_slack_guest_event.t
  -> (t, refusal) result

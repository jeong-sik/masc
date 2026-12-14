(* This is what the Slack guest records of the authorization
   log add up to. A Slack person or channel that a live grant of this module
   names may talk to its Keeper through a Slack app, with no masc account. *)

(** The Slack guests of Keepers that the Slack guest records of
    [authz.jsonl] add up to (user decision 2026-12-14). {!Authz_state} keeps
    one of these as its field and hands it every Slack guest record of a
    bootstrapped log.

    {b The Keeper.} A grant names its Keeper by its engine name, which must
    name a Keeper of the state: a Person Keeper, or a registered Operator
    Keeper.

    {b Who may write.} The owner of a Person Keeper grants and revokes its
    guests, while active. An active Admin grants and revokes the guests of an
    Operator Keeper. Nobody else does, an Admin on the Person Keeper of
    another person included. A service, the local operator, and the system
    authors write none of these records.

    {b One id.} A grant id names one grant for good: a revoked grant keeps its
    id, so a later grant of the same guest takes another.

    {b One live grant per guest.} A Keeper has at most one live grant of one
    person (a workspace and a Slack user id together), and at most one of one
    channel (a workspace and a channel id together).

    Whether the owner of a Person Keeper still acts, and whether the
    revocation of a grant was given up, is for {!Authz_state} and the reader of
    a grant to check: principal records and the external store are not read
    here. *)

type grant =
  { engine_name : Authz_types.Engine_name.t
  ; subject : Authz_slack_guest_event.subject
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

(** A Slack channel as a message names it: the workspace that holds the
    channel, and its id. Through Slack Connect that workspace may be another
    than the workspace of the person who writes. *)
type channel =
  { channel_team_id : Authz_types.Slack_team_id.t
  ; channel_id : Authz_types.Slack_channel_id.t
  }

(** The live grant that lets the Slack person [team_id] and [slack_user_id],
    who writes in [channel], talk to the Keeper of [engine_name]: their own
    grant first, then a grant of the channel. [None] when neither is live.
    [channel] is [None] for a message that names no channel. Nothing else is
    read: whether the grant is held by a revocation the store gave up, and
    whether the owner of the Keeper acts, are for the caller to check. *)
val admits
  :  t
  -> engine_name:Authz_types.Engine_name.t
  -> team_id:Authz_types.Slack_team_id.t
  -> slack_user_id:Authz_types.Slack_user_id.t
  -> channel:channel option
  -> Authz_types.Slack_guest_grant_id.t option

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

(** What one Slack guest record does to the grants. [is_active] says whether
    a human principal is there and active, [is_admin] whether it has an
    Admin assignment in force while active, and [keeper_of] what Keeper an
    engine name names. A revocation is judged on the Keeper of the grant it
    names. *)
val apply
  :  t
  -> author:Authz_records.Author.t
  -> is_active:(Authz_types.User_id.t -> bool)
  -> is_admin:(Authz_types.User_id.t -> bool)
  -> keeper_of:(Authz_types.Engine_name.t -> keeper option)
  -> Authz_slack_guest_event.t
  -> (t, refusal) result

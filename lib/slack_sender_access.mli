(* Decides whether the Slack person who wrote to a Keeper's Slack app may
   make that Keeper answer. A wrong answer runs a turn with the authority of
   a Keeper for someone masc does not know. *)

(** Who a Keeper answers through a Slack app (user decision 2026-12-14): a
    Slack account a live link names ({!Authz_slack_link.owner}), whose masc
    person may send the Keeper a turn as on the dashboard: the person holds
    the permission the dashboard's turn route needs
    ({!Keeper_access.turn_tool_name}) under their role and permission set,
    and {!Keeper_access.check} with [Slack_linked_person] allows
    [Private_mutate].

    A Slack account is the pair of its own workspace and its user id, the
    pair a Sign in with Slack ID token names, and so the pair a link holds.
    The gateway reads the sender's workspace from the event; the workspace
    the app was installed in is not the sender's in a Slack Connect channel.

    A Slack person the Keeper does not answer as a masc person may still be
    its guest (RFC connector-requests-and-human-approval): the
    owner of the Keeper let the person, or the channel they write in, talk to
    it ({!Authz_slack_guest.admits}). Only an account no live link names, and a
    linked person the Keeper refuses, are asked that. Every other refusal
    stands: a held unlink, a disabled person or one whose revocation is held,
    and a person the Admin left without the turn permission are not let in
    through a guest grant.

    One judgment reads the zone once and judges the link, the Keeper and the
    guest grant on that one snapshot. *)

(** Why a linked Slack account does not make the Keeper answer. *)
type refusal =
  | Link_revocation_pending
      (** An unlink of the link was given up before it reached the log. *)
  | Principal_inactive of Authz_types.User_id.t  (** The person is disabled. *)
  | Principal_revocation_pending of Authz_types.User_id.t
      (** A revocation of the person was given up before it reached the log. *)
  | Lacks_turn_permission of
      { person : Authz_types.User_id.t
      ; reason : Auth_gate.reason
      }
      (** The person's role or permission set does not hold what the
          dashboard's turn route needs: a Player, or a member narrowed by a
          set without it. *)
  | Keeper_refuses of Authz_types.User_id.t
      (** The person acts, and may not send this Keeper a turn: a member on
          an Operator Keeper, or another person's Person Keeper. *)

type decision =
  | Linked_and_allowed of Authz_types.User_id.t
      (** The Keeper answers, for this person. *)
  | Guest of
      { grant : Authz_types.Slack_guest_grant_id.t
      ; linked : bool
            (** A live link names the account, of a person the Keeper
                refuses. *)
      }
      (** The Keeper answers its guest, as the grant lets it: not with a turn
          of the Keeper. *)
  | Not_linked
      (** No live link names the account, or the event named no workspace
          or ids that are not Slack's: the person links their account.
          {!decide} asks the guest grants instead and never gives it;
          {!decide_presser} does. *)
  | Linked_not_allowed of refusal
      (** {!decide} gives [Keeper_refuses] only through {!Guest_refused}. *)
  | Guest_refused of
      { linked : bool  (** A live link names the account. *)
      ; refusal : Authz_slack_guest.refusal
      }
      (** Not linked, or linked to a person the Keeper refuses, and no guest
          grant lets the account in. *)
  | Links_not_in_force
      (** The installation does not run with accounts ([Off] or
          [Not_bootstrapped]), or the process is a test with operator
          access: the Keeper answers as it did before links. *)
  | Zone_uncertain of Authz_zone.uncertain
      (** No decision can rest on the zone now; the event is refused so that
          Slack sends it again. *)
  | No_access_environment
      (** The process published no access to judge with. *)
  | Wrong_installation
      (** No verified app matches the Keeper’s owner registration. *)

(** A short code for a log line. It names no person and no text. *)
val decision_code : decision -> string

(** Where the event was written, for a grant of a channel. *)
type place =
  | Direct_message
      (** A direct message with the app, or a message in the app's Messages
          tab. Its channel id is made for one pair of people, so no channel
          grant names it. *)
  | Channel of
      { team_id : string option
            (** The workspace the app's gateway connected to: the team its
                [auth.test] named, which a dashboard channel grant names
                and a turn's Slack continuation carries. So the gate and the
                turn start judge one place. Through Slack Connect it is
                neither the writer's nor always the channel's host. *)
      ; channel_id : string
      }

(** The Slack account a link or a grant of a person holds: [None] for a
    workspace that is [None] and for ids outside Slack's alphabet. *)
val account :
  sender_team_id:string option ->
  sender_user_id:string ->
  (Authz_types.Slack_team_id.t * Authz_types.Slack_user_id.t) option

(** The channel a grant of a channel names: [None] for a direct message, a
    workspace that is [None] and ids outside Slack's alphabet. *)
val granted_channel : place -> Authz_slack_guest.channel option

(** The same judgment on an already read snapshot. A human approval checks
    the original sender and the reviewer against the same authority. *)
val judge
  :  Authz_zone.trusted
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> place:place
  -> decision

(** [decide environment ~keeper ~sender_team_id ~sender_user_id ~place]
    judges the sender of one Slack event for the Keeper of engine name
    [keeper]. [sender_team_id] is the sender's own workspace as the event
    names it: a grant of a person names it with the person's id. A grant of
    a channel names [place]'s workspace and channel. A workspace that is
    [None], or an id that is not Slack's, matches no grant. *)
val decide
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> place:place
  -> decision

val invitation_receipt : keeper:string -> Authz_types.Slack_guest_grant_id.t -> string
(** Private binding of the admitted grant to its Keeper. *)

val same_invitation :
  keeper:string -> string option -> decision -> bool
(** A saved invitation requires the very same live guest grant. A route
    that did not rely on an invitation retains its normal access checks. *)

(** Whom a writer the Keeper does not answer is told to ask to be let in
    (user decision 2026-12-18). *)
type givers =
  | No_one_grants
      (** The zone names no one who may grant the Keeper's guests: a Keeper
          it does not know, whose name is not an engine name, or one whose
          owner or every Admin is disabled or held. *)
  | Granters of Authz_types.Slack_user_id.t list
      (** Someone may. The list is their accounts the writer can be shown
          as mentions, and is empty when none can be: none of them linked
          an account in the writer's workspace, the workspace is not named,
          or the zone cannot be read now. The writer is then told to ask
          the Keeper's owner, unnamed. *)

(** For the Keeper of engine name [keeper]: for each person who may grant
    its guests ({!Authz_slack_guest.granters}), each account in the
    workspace [team_id] that a live link lets act as them
    ({!Authz_slack_link.owner}), in the order of those people. A mention
    names an account of the workspace it is written in, so another
    workspace's accounts are left out. *)
val guest_code_givers
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> team_id:string option
  -> givers

(** The presser of a tool approval button: the {!decide} decision without
    the guest grants, since a guest never settles a tool approval, and
    whether [keeper] is an Operator Keeper, the only Keeper whose tool
    approvals Slack settles ({!Keeper_access.check} with
    [Operator_keeper_turn] and [Private_mutate]). Both are read in one
    snapshot. [operator_keeper] is [false] when no snapshot was read
    ([Zone_uncertain], [No_access_environment]). *)
type presser =
  { decision : decision
  ; operator_keeper : bool
  }

val decide_presser
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> presser

(** No access on a disconnected app or a changed installation. *)
val installed_workspace : Authz_zone.trusted -> keeper:string -> string option

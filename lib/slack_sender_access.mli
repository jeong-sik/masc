(* Decides whether the Slack person who wrote to a Keeper's Slack app may
   make that Keeper answer. A wrong answer runs a turn with the authority of
   a Keeper for someone masc does not know. *)

(** Owner turns require the first registration of that Keeper and a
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

    An account with no owner authority needs a personal, redeemed
    invitation. No public-channel membership can grant access. An inactive
    principal, a held revocation or loss of turn permission remains a refusal.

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
  | Test_operator
      (** Only under the explicit test operator environment. Production
          without an authoritative account snapshot cannot grant access. *)
  | Zone_uncertain of Authz_zone.uncertain
      (** No decision can rest on the zone now; the event is refused so that
          Slack sends it again. *)
  | No_access_environment
      (** The process published no access to judge with. *)
  | Wrong_installation
      (** The receiving workspace is unknown or differs from the one
          reserved by the Keeper's first registration. Of the codes only an
          owner code is read: with one the owner registers the app that
          replaced theirs. *)

(** Project the trusted decision to the role accepted by the extracted
    connector policy. All refusal and unknown states have no authority. *)
val role : decision -> Connector_laws.role

(** A short code for a log line. It names no person and no text. *)
val decision_code : decision -> string

(** Where the app received the message. Both forms carry the verified
    receiving workspace, or [None] when the route cannot establish it.
    Only DMs can redeem codes. *)
type place =
  | Direct_message of string option
      (** A direct message with the app, or a message in the app's Messages
          tab. Its channel id is made for one pair of people, so no channel
          grant names it. *)
  | Channel of
      { team_id : string option
            (** The verified app's workspace. Through Slack Connect this
                can differ from the writer's workspace. *)
      ; channel_id : string
      }

(** The Slack account a link or a grant of a person holds: [None] for a
    workspace that is [None] and for ids outside Slack's alphabet. *)
val account :
  sender_team_id:string option ->
  sender_user_id:string ->
  (Authz_types.Slack_team_id.t * Authz_types.Slack_user_id.t) option

(** The workspace of the verified, open bot, provided its App ID and
    workspace still match this Keeper's registration if one exists. *)
val installed_workspace : Authz_zone.trusted -> keeper:string -> string option

(** The place must match the reserved registration even during an unlink.
    The writer's own team and account independently determine admission.
    A Slack Connect visitor can therefore use a personal invitation. *)
val decide
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> place:place
  -> decision

(** The owner decision and its private authorization record come from one
    trusted snapshot. Only an authorized owner has a registration reference. *)
val decide_with_registration
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> place:place
  -> decision * string option

(** Like [decide], with the recorded authorization required for owner turns.
    Old unbound messages can be read, but cannot claim a new registration. *)
val decide_saved
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> place:place
  -> registration:string option
  -> decision

(** Whom a writer the Keeper does not answer is told to ask to be let in
    (user decision 2026-12-18). *)
type givers =
  | No_one_grants
      (** The zone names no one who may grant the Keeper's guests: a Keeper
          it does not know, whose name is not an engine name, or one whose
          owner or every Admin is disabled. *)
  | Granters of Authz_types.Slack_user_id.t list
      (** Someone may. The list is their accounts the writer can be shown
          as mentions, and is empty when none can be: none of them linked
          an account in the writer's workspace, the workspace is not named,
          or the zone cannot be read now. The writer is then told to ask
          the Keeper's owner, unnamed. *)

(** Only the current owner account is mentioned, and only within its team. *)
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

(** The presser and the verified registration are read together. *)
val decide_presser_with_registration
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> presser * string option

(** Missing references never match. *)
val same_registration : string option -> string option -> bool

(** A delivery or action on a saved route also requires the same owner
    registration. A current login cannot authorize a prior app's work. *)
val decide_saved_presser
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> registration:string option
  -> presser

val route_matches
  :  workspace:string
  -> direct_messages_team_id:string option
  -> team_id:string option
  -> bool
(** At least one saved coordinate must identify the live installation.
    When both coordinates are present they must agree. *)

val same_workspace
  :  workspace:string
  -> sender_team_id:string option
  -> direct_messages_team_id:string option
  -> team_id:string option
  -> bool
(** Require a known sender workspace and a matching route. When both
    envelope and DM coordinates exist, both must agree with the installation. *)

val may_post_reply
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> app_workspace:string option
  -> Keeper_continuation_channel.t
  -> bool
(** A regular reply, preview or file is for the current owner on the
    Keeper's installation. Guests have a separate delivery path. *)

val may_post_approval
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> app_workspace:string option
  -> Keeper_continuation_channel.t
  -> bool
(** Tool approval details can be posted only in the registered owner's DM
    with this Operator Keeper's live app. Check anew at prompt time. *)

val authorize_reply
  :  keeper:string
  -> token:string
  -> Keeper_continuation_channel.t
  -> unit
  -> bool
(** Re-read the installation and the speaker's access before each attempt.
    Applies to progress marks, files and the reply itself. *)

val authorize_tool
  :  keeper:string
  -> token:string
  -> Keeper_continuation_channel.t option
  -> unit
  -> bool
(** The same check for a Slack tool of a turn on this route, which posts as
    the Keeper. A route that names the writer needs that person's access, as
    a reply does. A channel message that did not address the Keeper names
    none: the turn it woke is the Keeper's own and needs only the
    installation the message came from. A DM without a writer's workspace is
    refused. Off Slack, the external action gate has already decided and only
    the app's current token is checked. *)

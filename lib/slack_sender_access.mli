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

    A guest needs a personal invitation or an explicit Patchbay selection
    of the writer and the channel on a direct mention. An inactive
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

type grant =
  | Invitation of Authz_types.Slack_guest_grant_id.t
  | Channel_mention  (** Reply only. No invitation is issued or redeemed. *)

type decision =
  | Linked_and_allowed of Authz_types.User_id.t
      (** The Keeper answers, for this person. *)
  | Guest of
      { grant : grant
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
  | Mention_path_unread of Patchbay_toml.cable_read_error
      (** A list could not be checked. Only the I/O case warrants another
          delivery. Neither case can be used as an invitation decision. *)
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

(** Whether an active operator list selects this pair for a bot profile
    lookup. This read never registers a grant. After Slack supplies the
    workspace, [decide_with_registration] must still judge the event. *)
val listed_for_bot_lookup
  :  keeper:string
  -> channel_id:string
  -> sender_user_id:string
  -> (bool, Patchbay_toml.cable_read_error) result

(** Read the decision and private authorization together. Only a direct
    mention of the receiving app in a channel may consult the operator's
    mention list. A saved reference binds that decision to its owner,
    writer, channel, cable and the lifetime of the stored selection.
    [direct_mention:true] is for fresh ingress only. If the matching
    operator list has no identity, this establishes one under the patches
    lock before issuing any reference. Rechecks never issue identities. *)
val decide_with_registration
  :  ?direct_mention:bool
  -> Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> place:place
  -> decision * string option

(** Cancellation never grants general controls. Recheck this reference at
    execution and require the same actor, thread and time on every target. *)
val may_stop_own
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> place:place
  -> (string option, string) result

(** Like [decide], requiring the original owner or guest authorization.
    Old unbound messages can be read, but cannot claim a new registration. *)
val decide_saved
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> place:place
  -> registration:string option
  -> decision

val judge_saved_route :
  Authz_zone.trusted -> keeper:string -> Keeper_continuation_channel.t -> decision
(** Compare a queued Slack route with its installation and original
    registration on the same snapshot as the reviewer's authority. *)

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

val may_post_guest_reply
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> app_workspace:string option
  -> Keeper_continuation_channel.t
  -> bool
(** Only the answer approved for a guest uses this check. *)

val may_post_notice
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> app_workspace:string option
  -> Keeper_continuation_channel.t
  -> bool
(** A fixed host notice for the original requester on the same app. An
    owner needs the original link, a guest the original invitation. *)

val observation_current :
  Authz_zone.trusted -> keeper:string -> Keeper_continuation_channel.t -> bool
(** Verify an autonomous observation against the same snapshot as the
    reviewer's authority. This never authorizes an ordinary reply. *)

type registered_owner =
  { user_id : string  (** Their Slack account in the app's workspace. *)
  ; registration : string
        (** What {!observation_current} compares an observation's route with. *)
  }

val registered_owner
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> bot:Slack_app.bot_identity
  -> (registered_owner option, Authz_zone.uncertain) result
(** The person this Keeper's app is registered to. [None] when nobody is, when
    their account may not act now, or when the registration or the current
    installation differs from the app and workspace of [bot]. *)

(** Whose the route of an observed channel message is, that the Keeper answers
    with: the registered owner's, for their own post and for one that called
    them, while the registration it was observed under is live. [None] for any
    other route. *)
val observation_writer
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> Keeper_continuation_channel.t
  -> Authz_types.User_id.t option

(** An autonomous observation can authorize a gated operator action and the
    Operator Keeper's own reads ({!with_verified_read}), never an ordinary
    reply, approval or question on somebody's behalf. *)
val may_post_observation
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> Keeper_continuation_channel.t
  -> bool

val may_act_from_turn
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> app_workspace:string option
  -> Keeper_continuation_channel.t
  -> bool
(** Applies the owner check to direct routes and checks the registered
    operator independently for an observed channel message. *)

val may_post_approval
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> app_workspace:string option
  -> Keeper_continuation_channel.t
  -> bool
(** Tool approval details can be posted only in the registered owner's DM
    with this Operator Keeper's live app. Check anew at prompt time. *)

val current_guest_of_reviewer
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> app_workspace:string
  -> reviewer:string
  -> Keeper_continuation_channel.t
  -> bool
(** Check that the registered owner who reviewed a request can still
    administer it and the original grant still admits its guest. This
    identity check alone grants no right to post. *)

val authorize_read
  :  keeper:string
  -> token:string
  -> Keeper_continuation_channel.t
  -> unit
  -> bool
(** Recheck the app token and the message's original writer before reading
    a file. An invitation must still be the one that admitted the message. *)

val authorize_action
  :  keeper:string
  -> token:string
  -> Keeper_continuation_channel.t
  -> unit
  -> bool
(** Check gated posts, reactions and session controls on every attempt. *)

val authorize_reply
  :  keeper:string
  -> token:string
  -> Keeper_continuation_channel.t
  -> unit
  -> bool
(** Re-read the installation and the speaker's access before each attempt.
    Applies to uploads and the reply itself. *)

val authorize_mark
  :  keeper:string
  -> token:string
  -> Keeper_continuation_channel.t
  -> unit
  -> bool
(** Check a mark on the writer's own message, on every attempt: the owner's
    under the original link, a guest's under the original invitation. It lets
    the host show where the message stands, and gives a guest's turn no
    reaction of its own ({!authorize_action}). *)

(** Why a Slack read was refused ({!Connector_laws.refuse_read}). *)
type read_refusal =
  | Read_withdrawn
      (** The turn may not read any more, or the app is no longer the one that
          received its message. *)
  | Read_verification_timed_out
  | Read_unavailable  (** The app or the accounts could not be read. *)

val with_verified_read
  :  keeper:string
  -> clock:([> float Eio.Time.clock_ty ] Eio.Resource.t) option
  -> Keeper_continuation_channel.t
  -> (token:string -> authorize:(unit -> bool) -> 'a)
  -> ('a, read_refusal) result
(** Check the Slack turn's original registration before calling the reader
    once, on each transport check and before returning its result. A turn that
    an observed channel message opened has no requester, and reads while
    {!may_act_from_turn} would let it post. Only a verifying app can wait. All
    checks share one Slack request deadline. With no clock a pending
    verification is unavailable immediately. *)

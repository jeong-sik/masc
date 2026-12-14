(* Decides whether the Slack person who wrote to a Keeper's Slack app may
   make that Keeper answer. A wrong answer runs a turn with the authority of
   a Keeper for someone masc does not know. *)

(** Who a Keeper answers through a Slack app (user decision 2026-12-14): a
    Slack account a live link names ({!Authz_slack_link.owner}), whose masc
    person may send the Keeper a turn ({!Keeper_access.check} with
    [Slack_linked_person] and [Private_mutate]), as on the dashboard.

    A Slack account is the pair of its own workspace and its user id, the
    pair a Sign in with Slack ID token names, and so the pair a link holds.
    The gateway reads the sender's workspace from the event; the workspace
    the app was installed in is not the sender's in a Slack Connect channel.

    One judgment reads the zone once and judges the link and the Keeper on
    that one snapshot. *)

(** Why a linked Slack account does not make the Keeper answer. *)
type refusal =
  | Link_revocation_pending
      (** An unlink of the link was given up before it reached the log. *)
  | Principal_inactive of Authz_types.User_id.t  (** The person is disabled. *)
  | Principal_revocation_pending of Authz_types.User_id.t
      (** A revocation of the person was given up before it reached the log. *)
  | Keeper_refuses of Authz_types.User_id.t
      (** The person acts, and may not send this Keeper a turn: a member on
          an Operator Keeper, or another person's Person Keeper. *)

type decision =
  | Linked_and_allowed of Authz_types.User_id.t
      (** The Keeper answers, for this person. *)
  | Not_linked
      (** No live link names the account, or the event named no workspace
          or ids that are not Slack's: the person links their account. *)
  | Linked_not_allowed of refusal
  | Links_not_in_force
      (** The installation does not run with accounts ([Off] or
          [Not_bootstrapped]), or the process is a test with operator
          access: the Keeper answers as it did before links. *)
  | Zone_uncertain of Authz_zone.uncertain
      (** No decision can rest on the zone now; the event is refused so that
          Slack sends it again. *)
  | No_access_environment
      (** The process published no access to judge with. *)

(** A short code for a log line. It names no person and no text. *)
val decision_code : decision -> string

(** [decide environment ~keeper ~sender_team_id ~sender_user_id] judges the
    sender of one Slack event for the Keeper of engine name [keeper].
    [sender_team_id] is the sender's own workspace as the event names it. *)
val decide
  :  Runtime_account_access.keeper_access_environment
  -> keeper:string
  -> sender_team_id:string option
  -> sender_user_id:string
  -> decision

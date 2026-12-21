(* One-time codes with which a person who may change a Keeper's Slack
   guests lets a Slack person in, by handing the code over. *)

(** One-time guest codes (user decision 2026-12-18). The registered Slack owner
    with management rights for this Keeper ({!Slack_guest_routes.code}) takes a code
    for that Keeper and hands it to a Slack person. The Slack person sends it
    to the Keeper's app by direct message, and the Slack gateway grants their
    Slack account as a guest of the Keeper, with the taker as the author
    ({!Authz_slack_guest.grant}).

    The Keeper and the taker are fixed when the code is issued: whoever sends
    the code only chooses the Slack account. The zone judges the grant when
    it is written, so a taker who may no longer change the Keeper grants
    nothing.

    The server keeps codes in memory only: a restart forgets every code. A
    code carries a reserved prefix and 32 lowercase hex characters ({!Random_id.hex} of 16 bytes). It
    lives for {!lifetime} from its issue and is used once. A taker holds as
    many live codes as they took, one for each Slack person they let in. *)

type store

val create : unit -> store

(** A day. *)
val lifetime : Ptime.Span.t

module Invitation_id : Authz_id.S

type invitation = private
  { id : Invitation_id.t
  ; issued_at : Ptime.t
  }
(** A management reference sampled independently of the code. A reference
    cannot be redeemed. Only the response to issuance contains the code. *)

type issued = private { invitation : invitation; code : string }

(** [issue store ~now ~owner_link ~author ~engine_name] gives a new code that lets a
    Slack person in as a guest of the Keeper [engine_name], with [author] as
    the author of the grant. [author] must be the person of the signed-in
    session that asked for it, and a person who may change the Keeper's
    Slack guests. A person id that a request body carried must never reach
    here. *)
val issue
  :  store
  -> now:Ptime.t
  -> owner_link:Authz_types.Slack_link_id.t
  -> author:Authz_types.User_id.t
  -> engine_name:Authz_types.Engine_name.t
  -> (issued, Authz_id.error) result

val pending
  :  store
  -> now:Ptime.t
  -> owner_link:Authz_types.Slack_link_id.t
  -> author:Authz_types.User_id.t
  -> engine_name:Authz_types.Engine_name.t
  -> invitation list
(** Only this issuer's live invitations for the current owner link, newest
    first. No code is available through this projection. *)

val withdraw
  :  store
  -> now:Ptime.t
  -> owner_link:Authz_types.Slack_link_id.t
  -> author:Authz_types.User_id.t
  -> engine_name:Authz_types.Engine_name.t
  -> Invitation_id.t
  -> bool
(** Remove a single outstanding invitation. The lock shared with {!redeem}
    selects one winner. A consumed or foreign reference returns [false].
    Withdrawal never revokes a guest grant. *)

(** Detect a full invitation anywhere in a message, including expired,
    already spent and wrong-Keeper codes. A prefix alone is ordinary text.
    Only a whole-message match may redeem an invitation. *)
val is_invitation : string -> bool

(** [redeem store ~now ~engine_name text] ends the live code [text] of the
    Keeper [engine_name] and gives the person who took it. [None] when no
    code by that text was issued, it was withdrawn, used or is past {!lifetime}, or it
    was issued for another Keeper, which keeps it live. A code issued after
    [now], which a clock that went back shows, is not live at that [now].
    A grant that then fails does not bring the code back.

    Only the Slack gateway calls this, with the Keeper whose app received the
    direct message and that message's text; no HTTP route reaches it. *)
val redeem
  :  store
  -> now:Ptime.t
  -> engine_name:Authz_types.Engine_name.t
  -> string
  -> (Authz_types.User_id.t * Authz_types.Slack_link_id.t) option

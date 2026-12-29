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

    The codes are kept in [<base path>/.masc/auth/slack-guest-codes.json], mode
    [0600], so a restart ends none of them. The file holds a digest of each
    code and never the code, which only the answer to its issue carries. The
    file is the one copy: every function here reads it, and a change is in
    place before the function returns.

    A code carries a reserved prefix and 32 lowercase hex characters
    ({!Random_id.hex} of 16 bytes). It lives for {!lifetime} from its issue and
    is used once. A taker holds as many live codes as they took, one for each
    Slack person they let in. *)

type store

(** The codes of the workspace at [base_path]. Reads nothing yet. *)
val in_workspace : base_path:string -> store

(** Neither names a code. Both can name a path of the server, so they are for
    its log (issue #50018). *)
type storage_error =
  | Unreadable of string
      (** What the file holds is not known, so no code is issued, listed or
          ended. A workspace without the file has no codes and is no error. *)
  | Not_saved of Authz_local_operator.write_error
      (** The change did not happen for the caller: a new code is not given
          out, and an old one lets nobody in. *)

val storage_error_to_string : storage_error -> string

(** A day. *)
val lifetime : Ptime.Span.t

module Invitation_id : Authz_id.S

type invitation = private
  { id : Invitation_id.t
  ; issued_at : Ptime.t  (** To the millisecond, as the file keeps it. *)
  }
(** A management reference sampled independently of the code. A reference
    cannot be redeemed. Only the response to issuance contains the code. *)

type issued = private { invitation : invitation; code : string }

type issue_error =
  | Reference_refused of Authz_id.error
  | Storage of storage_error

(** [issue store ~now ~owner_link ~author ~engine_name] gives a new code that lets a
    Slack person in as a guest of the Keeper [engine_name], with [author] as
    the author of the grant. [author] must be the person of the signed-in
    session that asked for it, and a person who may change the Keeper's
    Slack guests. A person id that a request body carried must never reach
    here. *)
val issue
  :  store
  -> now:Ptime.t
  -> owner_link:Authz_record.Hash.t
  -> author:Authz_types.User_id.t
  -> engine_name:Authz_types.Engine_name.t
  -> (issued, issue_error) result

val pending
  :  store
  -> now:Ptime.t
  -> owner_link:Authz_record.Hash.t
  -> author:Authz_types.User_id.t
  -> engine_name:Authz_types.Engine_name.t
  -> (invitation list, storage_error) result
(** Only this issuer's live invitations for the current owner link, newest
    first. No code is available through this projection. *)

val withdraw
  :  store
  -> now:Ptime.t
  -> owner_link:Authz_record.Hash.t
  -> author:Authz_types.User_id.t
  -> engine_name:Authz_types.Engine_name.t
  -> Invitation_id.t
  -> (bool, storage_error) result
(** Remove a single outstanding invitation. The lock shared with {!redeem}
    selects one winner. A consumed or foreign reference returns [false].
    Withdrawal never revokes a guest grant. *)

(** Detect a full invitation anywhere in a message, including expired,
    already spent and wrong-Keeper codes. A prefix alone is ordinary text.
    Only a whole-message match may redeem an invitation. *)
val is_invitation : string -> bool

(** [redeem store ~now ~engine_name text] ends the live code [text] of the
    Keeper [engine_name] and gives the person who took it. [Ok None] when no
    code by that text was issued, it was withdrawn, used or is past {!lifetime}, or it
    was issued for another Keeper, which keeps it live. A code issued after
    [now], which a clock that went back shows, is not live at that [now].
    A grant that then fails does not bring the code back. An [Error] lets
    nobody in; the code stays, unless the file was replaced and only its sync
    failed. Text that is not a whole guest code is [Ok None] without a look at
    the file.

    Only the Slack gateway calls this, with the Keeper whose app received the
    direct message and that message's text; no HTTP route reaches it. *)
val redeem
  :  store
  -> now:Ptime.t
  -> engine_name:Authz_types.Engine_name.t
  -> string
  -> ((Authz_types.User_id.t * Authz_record.Hash.t) option, storage_error) result

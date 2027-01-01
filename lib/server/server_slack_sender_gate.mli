(** Who a Keeper answers through a Slack app, applied to one Slack event
    (user decision 2026-12-14). {!Slack_sender_access} decides; this module
    turns the decision into what the gateway does with the event, and words
    what the writer is told.

    The registered owner can reach the Keeper through a turn or the
    ambient lane. Opening the app's Messages tab keeps the viewing context
    of the owner only. Someone admitted by invitation reaches the Keeper
    through the chat queue alone. Writing a direct
    message in the Messages tab is a turn. Opening the tab and the
    ambient lane admit no guest. A writer
    turned away on the turn path is told why in an ephemeral only they see;
    on the other paths nothing is told, as nothing there is ever answered.
    Either way nothing of the event is kept and the envelope is ACKed, except
    a channel post that calls the owner and that a cable brings to the Keeper:
    the gateway reads the cable after this verdict. A
    zone that cannot be trusted refuses the envelope, so that Slack sends it
    again. *)

(** The index of a path that takes a guest. *)
type takes_guests = Takes_guests

(** The index of a path that takes no guest. *)
type takes_no_guests = Takes_no_guests

(** Where the event goes once its writer is admitted. The index says
    whether a guest can be admitted there, so a verdict on another path has
    no guest case to handle. *)
type _ path =
  | Turn : takes_guests path  (** A message or a mention that sends the Keeper a turn. *)
  | Ambient : takes_no_guests path
      (** A message the Keeper sits in on: recorded, kept as a stimulus,
          and woken on. Also a reaction on the Keeper's message, which is a
          turn but takes no guest and tells nothing. *)
  | Home : takes_no_guests path
      (** The opener of the app's Messages tab, whose viewing context is
          kept for their next message. Nothing is told. *)

type _ verdict =
  | Admitted : _ verdict
  | Guest_admitted : Slack_sender_access.grant -> takes_guests verdict
      (** A guest of the Keeper, by this grant. The message enters the
          Keeper's chat queue as an admitted writer's does; no fork takes
          it. *)
  | Turned_away :
      { notice : string option
            (** The ephemeral for the writer, on the turn path only. A
                writer the Keeper answers neither by a link nor by a guest
                grant is told whom to ask ({!ask_notice}) when a guest code
                would let them in ({!gate});
                why no grant lets them in is in the log. A linked writer a
                code would not let in is told the Keeper does not talk to
                them, and an unlinked one that the Keeper answers only the
                people it allows. For a code sent by direct message, whether
                it took. *)
      ; receipt : (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
      }
      -> _ verdict

(** Whom a turned-away writer is told to ask, and how. *)
type asked =
  { givers : Slack_sender_access.givers
  ; by_direct_message : bool
        (** A direct message to the app the writer wrote through reaches
            this Keeper, so a guest code sent that way is read for it. *)
  }

(** What a writer the Keeper does not answer, and whom a guest code would
    let in, is told (user decision 2026-12-18): that the Keeper answers only
    the people it allows, then to ask the givers, named as mentions or as
    the Keeper's owner, for a guest code to send to the app by direct
    message, or, when such a message does not reach this Keeper, to be let
    in. With no one who may grant, only the first part. *)
val ask_notice : asked -> string

(** Whom to ask, for the Keeper [keeper_name] and a writer in the workspace
    [sender_team_id] at [place] ({!Slack_sender_access.guest_code_givers}):
    a direct message reaches the Keeper when [place] is one, or while the
    Keeper's own app is open. Reads the zone and {!Slack_apps} when
    called. *)
val asked
  :  environment:Runtime_account_access.keeper_access_environment
  -> keeper_name:string
  -> sender_team_id:string option
  -> place:Slack_sender_access.place
  -> unit
  -> asked

(** The same acknowledgement decision on first receipt and after a Slack
    lookup. An unconfirmed list does not tell a sender to get a code. *)
val mention_failure :
  Patchbay_toml.cable_read_error ->
  (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result

(** What the gateway does for [decision]. Pure but for [asked], which is
    called only for a notice on the turn path to a writer a guest code
    would let in. *)
val verdict
  :  path:'paths path
  -> asked:(unit -> asked)
  -> Slack_sender_access.decision
  -> 'paths verdict

(** A successful redemption reports the specific record just written.
    An explanation of a refusal needs no such record. *)
type notice =
  | Information of string
  | Sender_refused of string
  | Linked_by_code of { person : Authz_types.User_id.t; link_id : Authz_types.Slack_link_id.t }
  | Owner_by_code of { person : Authz_types.User_id.t; link_id : Authz_types.Slack_link_id.t }
  | Guest_by_code of Authz_types.Slack_guest_grant_id.t

val notice_text : notice -> string

(** What a writer is told whose guest code was spent without making them a
    guest. *)
val guest_code_failed_notice : string

(** Check the original account's link, the Keeper's owner or its guest grant
    again for each send attempt. The gateway also checks the app installation. *)
val notice_current
  :  keeper_name:string
  -> app_workspace:string
  -> sender_team_id:string option
  -> user_id:string
  -> notice
  -> bool

(** Judges the writer of one event against the Keeper the event's channel
    is bound to, under the access the process published, logs a refusal
    with ids, codes and the authorization reason only, and hands a notice to
    [tell]. [place] determines whether this is a DM for code redemption. The people a refused writer is
    told to ask are looked up in the writer's own workspace
    [sender_team_id], where the writer can reach them.

    [text] is the raw message on the turn and ambient paths, and [None]
    for events without message text. An uncertain zone requests a retry
    before any code handling. A message through an app or a workspace other
    than the owner's is acknowledged silently without consuming a code,
    unless it holds an owner code: with one the owner registers the app that
    replaced theirs. An owner code in a channel message is ended,
    since anyone there can read it. On the turn path, the trimmed text of a
    direct message is first read as an owner code (user decision 2026-12-22):
    when it is a live
    code of {!Server_slack_link_codes.owners} for
    [keeper_name] and its app, and the writer is in the workspace that app is
    installed in, the code is spent, the account is registered as the
    Keeper's owner for the code's manager
    ({!Slack_link_flow.register_by_code}), the writer is told whether it was,
    and the verdict is [Turned_away] with
    {!Slack_gateway_state.Owner_code_sent}.

    Then a direct message from a writer whose account no live link names, a
    guest's included, is read as a link code (RFC
    a-keeper-app-links-its-owners-slack-account, D6): when it is a live code
    of {!Server_slack_link_codes.store}, the code is
    spent, the account is linked to the code's person, the writer is told
    whether it was, and the verdict is [Turned_away] with
    {!Slack_gateway_state.Link_code_sent}, so no turn runs.

    Then a direct message from a writer the Keeper answers neither by a link
    nor by a guest grant, and whom a new grant would let in ([Not_linked],
    or [Guest_refused] with [Not_a_guest]), is read as a guest code (user
    decision 2026-12-18): when its trimmed text is a live code of
    {!Slack_guest_codes} under [base_path] for [keeper_name], the code is spent,
    the invitation must still name this owner registration before
    the guest path can be opened under [base_path], and the writer's account is granted as a guest of the Keeper with the code's
    taker as the author ({!Authz_slack_guest.grant}), the writer is told
    whether it was, and the verdict is [Turned_away] with
    {!Slack_gateway_state.Guest_code_sent}. Their next message reaches the
    Keeper as a guest's. Reserved codes that cannot be
    redeemed are ignored on every path, including channel replies and
    ambient observations. Neither the text nor a code is logged. *)
val gate
  :  path:'paths path
  -> direct_mention:bool
  -> base_path:string
  -> tell:(notice -> unit)
  -> keeper_name:string
  -> channel_id:string
  -> event_id:string
  -> user_id:string
  -> sender_team_id:string option
  -> place:Slack_sender_access.place
  -> text:string option
  -> 'paths verdict * string option
(** The registration belongs to the snapshot that admitted this writer.
    Only the test operator may be admitted without one. A guest registration
    identifies both the current owner and the specific guest admission. *)

(** The presser of a tool approval button, judged like the writer of a
    message on the Keeper the button names. A guest settles no tool
    approval. Pure. *)
val presser_of_decision : Slack_sender_access.decision -> Slack_tool_approval.presser

type presser_judgment =
  { presser : Slack_tool_approval.presser
  ; operator_keeper : bool  (** The button names an Operator Keeper. *)
  }

(** The presser [user_id] of [user_team_id] and the Keeper the button names,
    read in one snapshot under the access the process published
    ({!Slack_sender_access.decide_presser}). A zone that cannot be trusted
    is a retryable refusal, logged, so that Slack sends the click again. *)
val judge_presser
  :  keeper_name:string
  -> user_team_id:string option
  -> user_id:string
  -> (presser_judgment, Slack_gateway_state.ingress_refusal) result

(** The ephemeral for a presser a tool approval refuses, from the reason it
    refuses. *)
val approval_refusal_notice : Slack_tool_approval.refusal -> string

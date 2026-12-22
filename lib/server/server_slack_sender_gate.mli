(** Who a Keeper answers through a Slack app, applied to one Slack event
    (user decision 2026-12-14). {!Slack_sender_access} decides; this module
    turns the decision into what the gateway does with the event, and words
    what the writer is told.

    Where accounts are in force, only a Slack account linked to a masc
    person who may send the Keeper a turn reaches it, by a turn or by the
    ambient lane, and only such a person opening the app's Messages tab is
    offered prompts that name the Keeper's work. A guest of the Keeper (RFC
    a-slack-guest-speaks-in-the-keepers-chat-queue §3.1) reaches it on the
    turn path only, as a turn of the Keeper's chat queue. The ambient lane
    and the Messages tab take no guest. A writer
    turned away on the turn path is told why in an ephemeral only they see;
    on the other paths nothing is told, as nothing there is ever answered.
    Either way nothing of the event is kept and the envelope is ACKed. A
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
      (** The opener of the app's Messages tab, offered prompts that name
          the Keeper's work. Nothing is told. *)

type _ verdict =
  | Admitted : _ verdict
  | Guest_admitted : Authz_types.Slack_guest_grant_id.t -> takes_guests verdict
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

(** What the gateway does for [decision]. Pure but for [asked], which is
    called only for a notice on the turn path to a writer a guest code
    would let in. *)
val verdict
  :  path:'paths path
  -> asked:(unit -> asked)
  -> Slack_sender_access.decision
  -> 'paths verdict

(** Judges the writer of one event against the Keeper the event's channel
    is bound to, under the access the process published, logs a refusal
    with ids, codes and the authorization reason only, and hands a notice to
    [tell]. [place] is where the event was written, for a guest grant of a
    channel ({!Slack_sender_access.decide}). The people a refused writer is
    told to ask are looked up in the writer's own workspace
    [sender_team_id], where the writer can reach them.

    [text] is the text of the message on the turn path, and [None] on the
    others. On the turn path, a direct message from a writer whose account
    no live link names, a guest's included, is first read as a link code
    (RFC a-keeper-app-links-its-owners-slack-account, D6): when its trimmed
    text is a live code of {!Server_slack_link_codes.store}, the code is
    spent, the account is linked to the code's person, the writer is told
    whether it was, and the verdict is [Turned_away] with
    {!Slack_gateway_state.Link_code_sent}, so no turn runs.

    Then a direct message from a writer the Keeper answers neither by a link
    nor by a guest grant, and whom a new grant would let in ([Not_linked],
    or [Guest_refused] with [Not_a_guest]), is read as a guest code (user
    decision 2026-12-18): when its trimmed text is a live code of
    {!Server_slack_guest_codes.store} for [keeper_name], the code is spent,
    the Keeper's guest path is opened in the workspace of [base_path]
    ({!Server_slack_guest_patch.open_path}), the writer's account is granted
    as a guest of the Keeper with the code's taker as the author
    ({!Authz_slack_guest.grant}), the writer is told whether it was, and the
    verdict is [Turned_away] with {!Slack_gateway_state.Guest_code_sent}.
    When a grant was written, [name_guest grant_id] is called after [tell], for the
    caller to keep the new guest's name (RFC
    a-slack-guest-speaks-in-the-keepers-chat-queue §3.5).
    Their next message reaches the Keeper as a guest's. Any other text is
    judged as before. Neither the text nor a code is logged. *)
val gate
  :  path:'paths path
  -> base_path:string
  -> tell:(string -> unit)
  -> name_guest:(Authz_types.Slack_guest_grant_id.t -> unit)
  -> keeper_name:string
  -> channel_id:string
  -> event_id:string
  -> user_id:string
  -> sender_team_id:string option
  -> place:Slack_sender_access.place
  -> text:string option
  -> 'paths verdict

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

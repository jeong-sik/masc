(** Who a Keeper answers through a Slack app, applied to one Slack event
    (user decision 2026-12-14). {!Slack_sender_access} decides; this module
    turns the decision into what the gateway does with the event, and words
    what the writer is told.

    Where accounts are in force, only a Slack account linked to a masc
    person who may send the Keeper a turn reaches it, by a turn or by the
    ambient lane, and only such a person opening the app's Messages tab is
    offered prompts that name the Keeper's work. A guest of the Keeper (RFC
    a-keeper-answers-its-slack-guests §3.1) reaches it on the turn path
    only, and not as a turn: the gateway writes the message to the guest
    inbox. The ambient lane and the Messages tab take no guest. A writer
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
      (** A guest of the Keeper, by this grant. The message goes to the
          guest inbox, not to a turn. *)
  | Turned_away :
      { notice : string option
            (** The ephemeral for the writer: on the turn path, for a writer
                not linked or not allowed, and no guest. A guest refusal
                says only that: why no grant lets them in is in the log.
                For a link code sent by direct message ({!gate}), whether
                the account was linked. *)
      ; receipt : (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
      }
      -> _ verdict

(** The page where the writer links their Slack account, opened on their
    own workspace ({!Slack_link_routes.page_path}), or [None] without a
    base URL. A workspace id that is not Slack's is left out of the query. *)
val link_page_url : base_url:string option -> sender_team_id:string option -> string option

(** What the gateway does for [decision]. Pure. [link_page] goes into the
    notice for a writer who is not linked. *)
val verdict
  :  path:'paths path
  -> link_page:string option
  -> Slack_sender_access.decision
  -> 'paths verdict

(** Judges the writer of one event against the Keeper the event's channel
    is bound to, under the access the process published, logs a refusal
    with ids, codes and the authorization reason only, and hands a notice to
    [tell]. [place] is where the event was written, for a guest grant of a
    channel ({!Slack_sender_access.decide}). The link page uses
    [transport.http_base_url].

    [text] is the text of the message on the turn path, and [None] on the
    others. On the turn path, a direct message from a writer whose account
    no live link names, a guest's included, is first read as a link code
    (RFC a-keeper-app-links-its-owners-slack-account, D6): when its trimmed
    text is a live code of {!Server_slack_link_codes.store}, the code is
    spent, the account is linked to the code's person, the writer is told
    whether it was, and the verdict is [Turned_away] with
    {!Slack_gateway_state.Link_code_sent}, so no turn runs.

    Then a direct message from a writer the Keeper answers neither by a link
    nor by a guest grant ([Not_linked], or [Guest_refused] unless the
    Person Keeper's owner is disabled or held, when no code of theirs can
    be written) is read as a guest code (user decision 2026-12-18): when
    its trimmed text is a live code of
    {!Server_slack_guest_codes.store} for [keeper_name], the code is spent,
    the writer's account is granted as a guest of the Keeper with the code's
    taker as the author ({!Authz_slack_guest.grant}), the writer is told
    whether it was, and the verdict is [Turned_away] with
    {!Slack_gateway_state.Guest_code_sent}. Their next message reaches the
    Keeper as a guest's. Any other text is judged as before. Neither the
    text nor a code is logged. *)
val gate
  :  path:'paths path
  -> tell:(string -> unit)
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

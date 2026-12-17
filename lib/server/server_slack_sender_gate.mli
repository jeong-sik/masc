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
                says only that: why no grant lets them in is in the log. *)
      ; receipt : (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
      }
      -> _ verdict

(** The page where the writer links their Slack account, opened on their
    own workspace ({!Slack_link_routes.page_path}), or [None] without a
    base URL. A workspace id that is not Slack's is left out of the query.
    [code] is a one-time code of the writer's account, when one was issued:
    the page links that account once the person confirms it. *)
val link_page_url
  :  base_url:string option
  -> sender_team_id:string option
  -> code:string option
  -> string option

(** Gives a one-time code for the Slack account that wrote the event
    ({!Slack_account.Link_codes.issue}). *)
type issue_link_code =
  team_id:Authz_types.Slack_team_id.t -> slack_user_id:Authz_types.Slack_user_id.t -> string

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
    [MASC_HTTP_BASE_URL].

    On the turn path, a writer whose account no live link names gets a link
    page that carries a code from [issue_link_code] (RFC
    a-keeper-app-links-its-owners-slack-account, D2), when the event names
    both the writer's workspace and a user id that are Slack's. The ambient
    and home paths tell nothing and issue none. [None] issues no code. *)
val gate
  :  path:'paths path
  -> tell:(string -> unit)
  -> issue_link_code:issue_link_code option
  -> keeper_name:string
  -> channel_id:string
  -> event_id:string
  -> user_id:string
  -> sender_team_id:string option
  -> place:Slack_sender_access.place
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

(** Who a Keeper answers through a Slack app, applied to one Slack event
    (user decision 2026-12-14). {!Slack_sender_access} decides; this module
    turns the decision into what the gateway does with the event, and words
    what the writer is told.

    Where accounts are in force, only a Slack account linked to a masc
    person who may send the Keeper a turn reaches it, by a turn or by the
    ambient lane, and only such a person opening the app's Messages tab is
    offered prompts that name the Keeper's work. A writer turned away on the
    turn path is told why in an ephemeral only they see; on the other paths
    nothing is told, as nothing there is ever answered. Either way nothing
    of the event is kept and the envelope is ACKed. A zone that cannot be trusted
    refuses the envelope, so that Slack sends it again. *)

(** Where the event goes once its writer is admitted. *)
type path =
  | Turn  (** A message or a mention that sends the Keeper a turn. *)
  | Ambient
      (** A message the Keeper sits in on: recorded, kept as a stimulus,
          and woken on. *)
  | Home
      (** The opener of the app's Messages tab, offered prompts that name
          the Keeper's work. Nothing is told. *)

type verdict =
  | Admitted
  | Turned_away of
      { notice : string option
            (** The ephemeral for the writer: on the turn path, for a writer
                not linked or not allowed. *)
      ; receipt : (Slack_gateway_state.ingress_receipt, Slack_gateway_state.ingress_refusal) result
      }

(** The page where the writer links their Slack account, opened on their
    own workspace ({!Slack_link_routes.page_path}), or [None] without a
    base URL. A workspace id that is not Slack's is left out of the query. *)
val link_page_url : base_url:string option -> sender_team_id:string option -> string option

(** What the gateway does for [decision]. Pure. [link_page] goes into the
    notice for a writer who is not linked. *)
val verdict
  :  path:path
  -> link_page:string option
  -> Slack_sender_access.decision
  -> verdict

(** Judges the writer of one event against the Keeper the event's channel
    is bound to, under the access the process published, logs a refusal
    with ids, codes and the authorization reason only, and hands a notice to
    [tell]. The link page uses [MASC_HTTP_BASE_URL]. *)
val gate
  :  path:path
  -> tell:(string -> unit)
  -> keeper_name:string
  -> channel_id:string
  -> event_id:string
  -> user_id:string
  -> sender_team_id:string option
  -> verdict

(** The presser of a tool approval button, judged like the writer of a
    message on the Keeper the button names. Pure. *)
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

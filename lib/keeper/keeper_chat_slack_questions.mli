(** The tool approvals that one turn waits for: which are open, and the card in
    the thread that asks each. *)

type poster =
  wait:Slack_rest_client.rate_limit_wait ->
  content:string ->
  blocks:Yojson.Safe.t list ->
  (string, Keeper_chat_slack_post.error) result
(** Post a card, and return the [ts] of its message. *)

type editor =
  ts:string ->
  content:string ->
  blocks:Yojson.Safe.t list ->
  (unit, Keeper_chat_slack_post.error) result

type t

val create :
  keeper_name:string ->
  now:(unit -> float) ->
  waits:(tool_call_id:string -> approval_id:string -> bool) ->
  post:(pending:(unit -> bool) -> poster option) ->
  ?base_path:string ->
  ?edit:editor ->
  ?context:Keeper_chat_slack_approval.approval_context ->
  unit ->
  t
(** [waits] reads the live question. [post] gives nothing when no card may be
    posted: the Dashboard or TUI asks instead. With a [context] each card is
    registered with {!Slack_tool_approval} before it is posted. [base_path]
    identifies the store's exact question when retiring a timed-out card. *)

val waits : t -> tool_call_id:string -> approval_id:string -> bool
val is_open : t -> string -> bool
val any_open : t -> bool

val plan_phase : t -> Keeper_chat_slack_stream.plan_phase option
(** What the plan title says of the open questions. [None] when none waits. *)

val reply_waits : t -> bool
(** The run ended its reply to wait for an approval. *)

val set_reply_waits : t -> bool -> unit

val ask :
  t ->
  tool_call_id:string ->
  approval_id:string ->
  tool_call_name:string ->
  args:string ->
  question:string ->
  because:string ->
  unit

val settle : t -> approval_id:string -> Keeper_chat_events.approval_settlement -> unit
(** Close the question and take the buttons off its card, unless the Slack
    gateway already claimed that one edit. *)

val withdraw : t -> outcome_label:string -> unit -> unit
(** [withdraw t ~outcome_label] closes every question at once and returns what
    is left: the edits of their cards, which can suspend. *)

val withdraw_all : t -> outcome_label:string -> unit
(** {!withdraw} with its edits. No reply waits any more. *)

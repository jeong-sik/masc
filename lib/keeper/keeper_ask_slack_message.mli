(** A recorded question as the Slack message that shows it, and what became of
    that message (RFC a-keeper-asks-in-slack-and-a-button-answers D2).

    The message is made from the record, so Slack shows what the dashboard
    shows. Interactive controls are built only for an eligible recorded ask. *)

val text : Keeper_ask.ask -> string
(** Markdown. Where to answer comes first, so a question too long for one
    Slack message loses its end and not that line. *)

val interactive :
  redaction:Keeper_secret_redaction.t -> Keeper_ask.ask ->
  (string * Yojson.Safe.t list) option
(** The fallback text and native controls for an eligible single question.
    Labels are never truncated, renumbered, or changed by redaction. *)

type edit =
  channel_id:string -> ts:string -> text:string -> blocks:Yojson.Safe.t list ->
  (unit, Slack_rest_client.error) result

val retire_controls :
  ?edit:edit -> ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  token:string -> authorize:(unit -> bool) -> channel_id:string -> ts:string ->
  body:string -> notice:string -> on_failure:(unit -> unit) -> unit -> bool
(** Replace the controls on the exact posted message. On failure, call
    [on_failure] once and, when appropriate, try a text-only update with
    the same destination and a fresh authorization. Never repost or answer.
    [false] means that removal of the controls could not be confirmed. *)

val post_args : Keeper_ask.ask -> Yojson.Safe.t option
(** The [keeper_surface_post] arguments that put {!text} in the conversation
    the question returns to. [None] when that is not a Slack conversation. *)

val outcome_json : Keeper_tool_execution.t -> Yojson.Safe.t
(** What the asking Keeper is told about the post: [posted],
    [waiting_for_approval], [not_posted], or [unconfirmed] when the send may or
    may not have reached Slack. The question is on record in every case. *)

val same_conversation :
  app_team_id:string -> channel_id:string -> thread_ts:string option ->
  Keeper_continuation_channel.t -> bool
(** A question and its answer both belong to the recorded DM or channel
    in the app's workspace. The writer can belong to a different workspace. *)

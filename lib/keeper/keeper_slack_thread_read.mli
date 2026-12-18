(** The pure part of [keeper_surface_read] on Slack with [mode = "thread"]
    and [mode = "messages"].

    RFC a-keeper-reads-a-slack-thread-from-slack. The tool runtime selects the
    channel, takes the Keeper's Slack bot token and calls
    [Slack_rest_client.conversations_replies] for a thread or
    [Slack_rest_client.channel_messages] for a channel. This module holds
    what needs no I/O: the timestamp a request must carry and the JSON a page
    becomes. *)

type thread_ts
(** A Slack message timestamp naming a thread root: two digit runs joined by one
    dot, such as [1700000000.000100]. *)

val thread_ts_of_string : string -> (thread_ts, string) result
(** Strict: no trimming and no default. The error names the rejected value and
    shows an example, so a Keeper that guessed a [ts] can correct it. *)

val thread_ts_to_string : thread_ts -> string

val error_code_of_rest_error : Slack_rest_client.error -> Tool_args.error_code
(** The tool error code of a failed Slack read. Only the kind
    of failure decides it: a transport failure or an HTTP error is an external
    service problem, HTTP 429 is [Rate_limited], any refusal Slack reports in a
    200 response is [Precondition_failed], and a response masc cannot read is
    [Internal_error]. Slack's error string is never inspected; it is shown to
    the Keeper as it came. *)

val with_writer_teams :
  team_of:(user_id:string -> string option) ->
  Slack_rest_client.conversations_replies_ok ->
  Slack_rest_client.conversations_replies_ok
(** Each person's message that names no workspace takes the one [team_of]
    gives for its writer. The pages of [conversations.replies] document no
    workspace on a message, so the tool runtime passes a [users.info]
    lookup. [team_of] is asked at most once for each writer in the page,
    and only for a message with a non-blank [user_id], no [bot_id] and no
    workspace of its own. A message that names one keeps it, and a lookup
    that gives [None] leaves the message without one. *)

val result_fields :
  channel_id:string ->
  thread_ts:thread_ts ->
  writer:(Slack_rest_client.history_message -> string) ->
  channel:(channel_id:string -> string option) ->
  Slack_rest_client.conversations_replies_ok ->
  (string * Yojson.Safe.t) list
(** The fields of a successful read: the messages in Slack's order with their
    author, the author's workspace ([team_id], when known), the author's
    standing to the turn's principal ([writer], what [writer] gives:
    [principal] or a standing such as [stranger]), [subtype],
    [thread_ts] and text, their count, whether more remain,
    and the cursor for the next page ([`Null] when there is none). A message
    with files lists each one's [id], [name], [mimetype] and [size], and a
    message with reactions each one's [name], [count] and [users]. A channel
    mention Slack left without a label reads by the name [channel] gives. *)

val channel_result_fields :
  channel_id:string ->
  writer:(Slack_rest_client.history_message -> string) ->
  channel:(channel_id:string -> string option) ->
  Slack_rest_client.channel_messages_ok ->
  (string * Yojson.Safe.t) list
(** The fields of a channel's page, as {!result_fields} gives a thread's
    without [thread_ts]: [mode] is [messages], and the messages come newest
    first, as Slack returns them. Each message carries [writer] and reads its
    channel mentions by [channel] as in a thread, so a message reads the same
    in either mode. *)

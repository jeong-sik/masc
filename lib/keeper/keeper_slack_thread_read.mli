(** The pure part of [keeper_surface_read] on Slack with [mode = "thread"]
    and [mode = "messages"].

    RFC a-keeper-reads-a-slack-thread-from-slack. The tool runtime selects the
    channel, takes the Keeper's Slack bot token and calls
    [Slack_rest_client.conversations_replies] for a thread or
    [Slack_rest_client.channel_messages] for a channel. This module holds
    what needs no I/O: the JSON a page becomes. The thread root's [ts] is a
    {!Slack_ts.t}: its error names the rejected value and shows an example,
    so a Keeper that guessed a [ts] can correct it.

    Every page operation omits messages containing a Slack link code or
    guest invitation before resolving accounts, collecting writers or
    mentions, or rendering data. Pagination follows the Slack response. *)

val error_code_of_rest_error : Slack_rest_client.error -> Tool_args.error_code
(** The tool error code of a failed Slack read. Only the kind
    of failure decides it: a transport failure or an HTTP error is an external
    service problem, HTTP 429 is [Rate_limited], withdrawn access or a refusal
    in a 200 response is [Precondition_failed], and a response masc cannot read is
    [Internal_error]. Slack's error string is never inspected; it is shown to
    the Keeper as it came. *)

val secondary_writer_fields : bool option -> (string * Yojson.Safe.t) list
(** A Slack preview belongs to an unknown writer. Preserve the primary
    sender on both live messages and local transcript rows. *)

val file_json : Slack_file_object.t -> Yojson.Safe.t
(** Share the history view of an upload without any Slack download URL. *)

type file_absence = Message_not_in_thread | File_not_on_message

val file_on_message :
  thread_ts:Slack_ts.t -> message_ts:Slack_ts.t -> file_id:string ->
  Slack_rest_client.conversations_replies_ok ->
  (Slack_rest_client.history_message * Slack_file_object.t, file_absence) result
(** Select a single message, including a root with no replies. A root returned
    next to a reply never supplies that reply's author or files. *)

val with_writer_teams :
  kind_of:(user_id:string -> Slack_user_kind.t) ->
  Slack_rest_client.conversations_replies_ok ->
  Slack_rest_client.conversations_replies_ok
(** Each person's message that names no workspace takes the one [kind_of]
    gives for its writer. The pages of [conversations.replies] document no
    workspace on a message, so the tool runtime passes a [users.info]
    lookup. [kind_of] is asked at most once for each writer in the page,
    and only for a message with a non-blank [user_id], no [bot_id] and no
    workspace of its own. A message that names one keeps it, and a writer
    that is a bot or unknown leaves the message without one. *)

val file_writer :
  kind_of:(user_id:string -> Slack_user_kind.t) ->
  Slack_file_object.t -> Outside_text_writer.identity
(** The uploader on the Slack file, using [users.info] only when the
    uploader's own workspace is absent. Never substitute the sharer. *)

val message_writer :
  kind_of:(user_id:string -> Slack_user_kind.t) ->
  Slack_rest_client.history_message ->
  Outside_text_writer.identity
(** The writer of one message's text
    ({!Outside_text_writer.slack_writer}). A message with neither a [bot_id]
    nor a workspace is the user [kind_of] says: a bot's is [Bot_app] of its
    user id. *)

val page_writers :
  kind_of:(user_id:string -> Slack_user_kind.t) ->
  Slack_rest_client.conversations_replies_ok ->
  Outside_text_writer.identity list
(** The writers of what a page shows ({!result_fields}), one or more per
    message. Link previews and other secondary attachments add an
    unknown writer. A message's own text and files are its writer's
    ({!Outside_text_writer.slack_writer}). A reaction's name is the person
    who reacted, though it sits under the message: each listed user is a
    Slack account or a bot, and a reaction whose [count] exceeds its listed
    users adds [Unknown_writer] for those Slack left out. A reacting person
    takes the workspace that person's own message on the page names, and
    otherwise [kind_of] says who the user is, asked at most once a user. Call it
    on the page {!with_writer_teams} filled. *)

val observed_user_ids : Slack_rest_client.conversations_replies_ok -> string list
(** Valid Slack user ids ([U...]/[W...]) seen on a page as human message
    authors, reaction users, or mentions in a message's text or blocks,
    deduplicated in first-seen order. *)

val result_fields :
  channel_id:string ->
  thread_ts:Slack_ts.t ->
  writer:(Slack_rest_client.history_message -> string) ->
  ?user_name:(team_id:string option -> user_id:string -> string option) ->
  ?usergroup:(usergroup_id:string -> string option) ->
  channel:(channel_id:string -> string option) ->
  Slack_rest_client.conversations_replies_ok ->
  (string * Yojson.Safe.t) list
(** The fields of a successful read: the messages in Slack's order with their
    author, optional [user_name] when [user_name] resolves a human author, the
    author's workspace ([team_id], when known), the author's
    standing to the turn's principal ([writer], what [writer] gives:
    [principal] or a standing such as [stranger]), [subtype],
    [thread_ts] and text, their count, whether more remain,
    and the cursor for the next page ([`Null] when there is none). Messages
    carrying inline user or subteam mentions include [mentioned_user_ids] and
    [subteam_ids]. A message
    with files lists each one's [id], [name], [mimetype] and [size], and a
    message with reactions each one's [name], [count] and [users]. A channel
    mention Slack left without a label reads by the name [channel] gives, an
    unlabelled user mention asks [user_name] with no workspace of its own
    (the writer's workspace is only for the author), and an unlabelled group
    mention reads by the handle [usergroup] gives. *)

val channel_result_fields :
  channel_id:string ->
  writer:(Slack_rest_client.history_message -> string) ->
  ?user_name:(team_id:string option -> user_id:string -> string option) ->
  ?usergroup:(usergroup_id:string -> string option) ->
  channel:(channel_id:string -> string option) ->
  Slack_rest_client.channel_messages_ok ->
  (string * Yojson.Safe.t) list
(** The fields of a channel's page, as {!result_fields} gives a thread's
    without [thread_ts]: [mode] is [messages], and the messages come newest
    first, as Slack returns them. Each message carries [writer], optional
    [user_name], [mentioned_user_ids], and [subteam_ids], and reads its
    channel mentions by [channel] as in a thread, so a message reads the same
    in either mode. *)

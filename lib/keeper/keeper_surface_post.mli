(** Keeper_surface_post — act on one connected surface.

    Decision layer behind the [keeper_surface_post] tool: resolve which
    lane a post goes to, purely from the requested surface label, the
    optional channel id, the typed continuation channel, the keeper's
    current Discord bindings, and whether its own Slack app is open.
    Posting to a surface the keeper cannot reach is an error, not a
    no-op. All transport I/O stays in the runtime
    handler. *)

type rich_block = Yojson.Safe.t
(** Slack Block Kit block rendered as a JSON value. *)

type post_target =
  | To_native of Keeper_native_origin_reply.t
  | To_dashboard
      (** Persist an assistant line + broadcast [keeper_chat_appended];
          the dashboard is always present. *)
  | To_discord of { channel_id : string }
  | To_slack of
      { channel_id : string
      ; thread_ts : string option
      ; blocks : rich_block list option
      }
      (** Post to a Slack channel or DM through the Keeper's own app.
          [thread_ts] carries the explicit
          thread requested by the tool call, else the continuation thread
          coordinate when the post lands on the continuation's own channel,
          so a threaded question is answered in its thread instead of the
          channel root. [blocks] may carry Slack Block Kit rich blocks to
          render alongside the plain-text fallback. *)

val discord_label : string
val slack_label : string

val valid_slack_user_id : string -> bool
(** Whether [value] is a Slack user id ([U...]/[W...] of ASCII uppercase
    letters and digits, length >= 2). *)

val valid_slack_subteam_id : string -> bool
(** Whether [value] is a Slack user-group/subteam id ([S...] of ASCII uppercase
    letters and digits, length >= 2). *)

val valid_slack_channel_id : string -> bool
(** Whether a trimmed string has Slack's conversation-id shape ([C…], [D…],
    [G…] of ASCII uppercase letters and digits). Used when a Keeper posts
    through its own Slack app, which requires ids rather than channel names
    (RFC a-keeper-has-its-own-slack-app §3.6). *)

val max_user_mentions : int

val max_rich_blocks : int
(** Slack chat.postMessage rejects more than this many Block Kit
    blocks per message. *)

val user_mentions_of_args :
  surface:string -> Yojson.Safe.t -> (string list, string) result
(** Decode and validate the optional [mention_user_ids] tool argument.
    Slack accepts stable [U...]/[W...] participant ids and [S...] user-group
    ids; Discord accepts only decimal user snowflakes. Display names are never
    guessed. Duplicate ids are collapsed and more than {!max_user_mentions} ids
    are rejected. Non-empty mentions on dashboard or another surface are
    invalid. *)

type 'error mention_refusal =
  | Outside_roster of string
  | Member_lookup_failed of 'error

val validate_user_mentions_against_roster :
  ?additional_user_ids:string list ->
  ?slack_channel_members:(string list -> (string list, 'error) result) ->
  target:post_target ->
  messages:Keeper_chat_store.chat_message list ->
  string list ->
  (unit, 'error mention_refusal) result
(** Fail closed unless every requested mention id appears in the resolved
    target's participant roster (for Slack: channel-wide across threads plus
    [additional_user_ids], or a valid [S...] Slack user-group id; for Discord:
    the exact channel roster). For a Slack target, the ids the roster lacks
    are passed to [slack_channel_members], which answers those that are
    members of the channel. A failed lookup preserves its typed reason.
    It is not called when the roster holds every id. Stale,
    hallucinated, or cross-channel user ids are rejected before any
    effect. *)

val record_observed_slack_channel_users :
  keeper_name:string ->
  channel_id:string ->
  string list ->
  unit
(** Record valid Slack user ids observed via [keeper_surface_read] for
    [(keeper_name, channel_id)] in a bounded process-local cache (FIFO-evicted
    past 256 [(keeper_name, channel_id)] pairs) so subsequent mentions in the
    same turn or channel can notify them. [Keeper_chat_store] and
    the external attention store remain durable across restarts. *)

val observed_slack_channel_users :
  keeper_name:string ->
  channel_id:string ->
  string list
(** Return valid Slack user ids currently cached from live reads for
    [(keeper_name, channel_id)]. *)

val slack_mentionable :
  ?additional_user_ids:string list ->
  channel_id:string ->
  thread_ts:string option ->
  asker:string ->
  Keeper_chat_store.chat_message list ->
  string list
(** The Slack user ids a turn's answer may mention in this channel:
    the channel-wide roster {!validate_user_mentions_against_roster} checks,
    [additional_user_ids] (ambient attention and live-read users), and [asker],
    whose message opened the turn. The loaded rows are a recent tail, which
    may not reach back to every message. *)

val thread_ts_of_args :
  surface:string -> Yojson.Safe.t -> (string option, string) result
(** Decode the optional [thread_ts] tool argument: the Slack timestamp of an
    existing thread's root message. Slack-only; blank or non-string values are
    rejected. The value is passed to Slack verbatim — a foreign or expired
    timestamp fails at the connector, not silently as a root post. *)

val reply_to_message_id_of_args :
  surface:string -> Yojson.Safe.t -> (string option, string) result
(** Decode the optional [reply_to_message_id] tool argument: the Discord
    message the post answers. Discord-only; Discord refuses an id that is not a
    message of the target channel. *)

type discord_files =
  | Text_only
  | Files of Agent_core_sha256.t * Agent_core_sha256.t list
      (** Attachments uploaded with the text, in order. *)
  | Voice_message of Agent_core_sha256.t
      (** One audio attachment sent as a Discord voice message after the
          text, which Discord does not allow on the voice message itself. *)

val discord_file_keys : string list
(** The field names {!discord_files_of_fields} reads: [attachment_ids] and
    [as_voice_message]. *)

val discord_files_of_fields :
  (string * Yojson.Safe.t) list -> (discord_files, string) result
(** Read [attachment_ids] and [as_voice_message] from an object's fields:
    neither is [Text_only]; ids alone, or with [as_voice_message = false],
    are [Files]; one id with [as_voice_message = true] is [Voice_message].
    [Error] for a repeated key, a non-boolean flag, the flag without ids,
    a voice message naming more than one id, an empty list, more than
    {!Discord_rest_client.max_files_per_message} ids, a non-string, a
    malformed ({!Attachment_store.parse_id}) or repeated id. Whether an id is in the attachment
    store, and is audio, is checked by the caller that reads the store. *)

val discord_files_of_args :
  surface:string -> Yojson.Safe.t -> (discord_files, string) result
(** The tool arguments' {!discord_files}. Discord-only: either key on another
    surface is an [Error]. *)

val discord_files_to_fields : discord_files -> (string * Yojson.Safe.t) list
(** The approved-input fields that {!discord_files_of_fields} reads back;
    none for [Text_only]. *)

type slack_files =
  | Slack_text_only
  | Slack_files of Agent_core_sha256.t * Agent_core_sha256.t list
      (** Attachments uploaded to Slack, in order. *)

val slack_files_of_fields :
  (string * Yojson.Safe.t) list -> (slack_files, string) result
(** Read [attachment_ids] from a Slack post's fields: absent is
    [Slack_text_only]; a non-empty list of up to
    {!Slack_rest_client.max_files_per_upload} canonical, unique attachment ids
    is [Slack_files]. Rejects [as_voice_message] (Discord-only), repeated
    keys, empty arrays, malformed ids, or duplicates. *)

val slack_files_of_args :
  surface:string -> Yojson.Safe.t -> (slack_files, string) result
(** The tool arguments' {!slack_files}. Slack-only: refuses [as_voice_message]
    on Slack and refuses [attachment_ids] on surfaces outside Slack. *)

val slack_mention_targets :
  ?content:string -> mention_user_ids:string list -> rich_block list -> (string list, string) result
(** Combine the people and groups explicitly called by the post with
    those called in the supplied prose and blocks. A recorded question has
    no mentionable prose. One sorted roster goes to approval and replay. *)

val validate_slack_blocks : question:bool -> rich_block list -> (unit, string) result
(** Validate the full message tree before it waits for an approval, and again
    when the approved post is read back. Refuses more than {!max_rich_blocks}
    blocks, nested ones counted, and more Markdown, charts or table text than
    one message holds: beside files Slack would refuse them only after every
    file had been uploaded. Only a recorded question may use native question
    controls. No custom post may impersonate a tool approval or a feedback
    control. *)

val slack_files_to_fields : slack_files -> (string * Yojson.Safe.t) list
(** The approved-input fields that {!slack_files_of_fields} reads back; none
    for [Slack_text_only]. *)

val blocks_of_args :
  surface:string -> Yojson.Safe.t -> (rich_block list option, string) result
(** The Slack Block Kit blocks a post's arguments ask for: [blocks] as it is
    given, or the shipped [template] filled with [values]
    ({!Slack_template.fill}). Slack-only, one of the two, and the array must be
    non-empty. The blocks themselves are checked as part of the message they go
    out in, once their secrets are masked
    ({!Keeper_surface_slack_post.slack_post_blocks}), so an approval holds the
    filled blocks and never the template's name. Content stays the notification
    fallback text. *)

type delivery_target =
  | Delivered_to_native of Keeper_native_origin_reply.t
  | Delivered_to_dashboard
  | Delivered_to_discord of { channel_id : string }
  | Delivered_to_slack of { channel_id : string; thread_ts : string option }
(** Where a completed surface post actually landed — the destination
    coordinates of a [post_target] without its payload ([blocks]). Carried on
    the turn's answer ({!Keeper_request_outcome.answer}) and the
    [External_effect_completed] chat event, so the dashboard names the real
    destination instead of assuming an external connector (issue #28374). *)

val delivery_target_of_post_target : post_target -> delivery_target

val delivery_target_to_yojson : delivery_target -> Yojson.Safe.t
(** [{"kind":"dashboard"}], [{"kind":"discord","channel_id":_}] or
    [{"kind":"slack","channel_id":_,"thread_ts"?:_}]. [thread_ts] is omitted,
    never [null], when absent. *)

val delivery_target_of_yojson : Yojson.Safe.t -> (delivery_target, string) result
(** Closed decode of {!delivery_target_to_yojson}. Unknown kinds, missing or
    blank coordinates are errors, never defaults. *)

val resolve_bound_channel_reference :
  names:(string * string) list -> bound:string list -> string -> string option
(** Resolve a channel reference — a bound channel id, or the channel's name
    with an optional ["#"] prefix — to a bound channel id, against the
    (id, name) pairs the caller supplies (the connector_names projection a
    gateway fills on a channel's first inbound event). Resolution never
    leaves the bound set, and a name matching more than one bound channel
    resolves to none of them. Returns [None] for anything unresolved; the
    caller then passes the reference through unchanged so
    {!resolve_target} answers with its binding error as before. *)

val resolve_target :
  surface:string ->
  channel_id:string option ->
  ?continuation_channel:Keeper_continuation_channel.t ->
  ?requested_thread_ts:string ->
  ?native_reply:Keeper_native_origin_reply.t ->
  ?discord_thread_parent:(string -> string option) ->
  ?discord_server_covers:(string -> bool) ->
  ?bound_discord_channels:string list ->
  slack_reach:Channel_gate_slack_state.reach ->
  unit ->
  (post_target, string) result
(** Deterministic lane resolution:
    - blank surface or blank content are rejected by the caller; this
      function only routes.
    - ["dashboard"] → [To_dashboard].
    - ["discord"] → the bound channel when exactly one exists; the
      given [channel_id], or the exact matching typed continuation channel,
      when it is among the bindings. A typed Discord thread continuation
      keeps its thread channel as the target while authorizing it through
      the bound parent channel. A [channel_id] that [discord_thread_parent]
      knows as a thread of a bound channel is also accepted. An error names
      the bound channels when ambiguous, unbound, or foreign.
      [discord_server_covers] is given when the Keeper has a server row; it
      says whether a channel is in that server. Such a channel is accepted like
      a bound one, but a server names no default target: without [channel_id]
      and a continuation the post is refused.
    - ["slack"] → through the Keeper's own app ([slack_reach]), the given
      [channel_id], else the typed Slack continuation's channel or DM. The
      id must have Slack's conversation-id shape; a name is refused. A
      Keeper that does not reach Slack is refused with the reason. An
      explicit [requested_thread_ts] wins. Otherwise a typed Slack
      continuation supplies its [thread_ts], which travels with the target
      only when the post lands on the continuation's own channel. A
      continuation for another connector never supplies an id.
    - Telegram/iMessage require [native_reply] resolved from the original
      continuation and freshly authorized binding. Explicit channel IDs may
      only repeat that origin. Other labels are rejected. *)

val set_blocks : post_target -> rich_block list option -> post_target
(** [set_blocks target blocks] attaches [blocks] to a [To_slack] target and
    returns any other target unchanged. *)

val ok_json : surface:string -> ?message_id:string -> unit -> string

(** Decode a completed Slack or Discord send recorded by this producer.
    Never expose the connector's identifier or the body. *)
type posted = { service : string; has_receipt : bool }
val recorded_post : Yojson.Safe.t -> posted option

val error_json : string -> string

module For_testing : sig
  val clear_observed_slack_channel_users : unit -> unit
end

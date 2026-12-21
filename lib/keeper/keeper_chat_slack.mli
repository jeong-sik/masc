(** Keeper_chat_slack — Slack delivery adapter for keeper chat events.

    The channel keeps the turn's answer and nothing else
    (docs/rfc/RFC-a-connector-reply-is-the-turns-answer.md). The reply is one
    streamed Slack message ({!Slack_chat_stream}, RFC
    a-slack-app-is-one-keepers-agent §3.4). While the run is live it streams
    completed words of the open provider response as [Markdown_text] chunks
    (coalesced on Slack's rate-limit cadence) and shows tool calls as task
    cards ({!Keeper_chat_slack_cards}) grouped under live [Plan_update] titles
    in [Task_display_plan] mode. If a response whose text was already streamed
    turns into a tool call, switches responses, fails an attempt, or diverges
    from [Reply_details], that stream is stopped and deleted so zero pre-tool
    narration survives. When the run finishes, matching streamed text appends
    only the remaining suffix plus rich blocks and feedback buttons in
    [chat.stopStream], or the stream is deleted when the turn left nothing
    here. The production adapter marks the reply's agent session [processing]
    while the run is live, [suspended] during tool approval waits, [closed]
    when the turn explicitly closed the session, and [active] otherwise; the
    stop button Slack shows meanwhile reaches the turn through the gateway.

    @since 2.145.0 *)

(** The agent-session states a turn can set. *)
type session_status = Slack_chat_stream.session_status =
  | Session_processing
  | Session_active
  | Session_suspended
  | Session_closed

type error = Slack_rest_client.error =
  | Network of Masc_http_client.failure
  | Http_status of { code : int; body : string }
  | Slack_api of
      { error : string
      ; messages : string list
      ; outcome : Slack_rest_client.refusal_outcome
      }
      (** Slack's [ok=false]: its [error] code, its
          [response_metadata.messages] (the sentences that say which part of
          the request it refused and why), and whether part of the call may
          have been applied. *)
  | Other of string

val pp_error : Format.formatter -> error -> unit
(** One line. For [Slack_api], the code only: log lines and delivery records
    read this. *)

val keeper_reason : error -> string
(** What the Keeper reads when a send fails: {!pp_error}, and for [Slack_api]
    each of Slack's sentences on its own line under it, then a line saying
    part of the call may have been applied when that is Slack's answer. *)

val effect_disposition : error -> Tool_result.failure_effect_disposition
(** [effect_disposition error] states what the Slack transport proves about
    the requested send, by {!Slack_rest_client.send_effect}. A request that
    never left (a connect that failed or was held back), an HTTP 429, and a
    [Slack_api] refusal that applied nothing are
    {!Tool_result.Proven_pre_effect}: the send stays correctable inside the
    provider turn. [May_have_applied] ([fatal_error], [internal_error]), a
    timeout or an exchange that failed after the connect, any other non-2xx
    status and an unreadable answer are
    {!Tool_result.Effect_outcome_unknown}. *)

val post_message_with_blocks_ts :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float -> ?thread_ts:string -> token:string -> channel:string ->
  content:string -> blocks:Yojson.Safe.t list -> unit -> (string, error) result
(** Posts a host-generated interactive message and returns its message id. *)

val send_message_with_blocks :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?thread_ts:string ->
  ?allow_subteam:bool ->
  ?mention_user_ids:string list ->
  ?mentionable:string list ->
  token:string -> channel:string -> content:string -> blocks:Yojson.Safe.t list -> unit -> (unit, error) result
(** [send_message_with_blocks ~token ~channel ~content ~blocks] posts to
    [chat.postMessage] with the given Block Kit [blocks]. Stable Slack ids in
    [mention_user_ids] are emitted both in the accessible fallback and the
    visible blocks assembled by the caller. A [<@ID>] written in [content]
    stays a mention in the fallback when [ID] is in [mentionable] (nobody by
    default). Strict [<!subteam^S...>] tokens stay intact in [content] only
    when [allow_subteam] is [true] ([false] by default). Logs errors via
    [Log.Keeper.warn] and returns the outcome. *)

val markdown_of_text :
  ?allow_subteam:bool -> mentionable:string list -> string -> string
(** [text] redacted for Slack's [markdown_text]. A [<@ID>] stays a mention
    when [ID] is a valid Slack user id in [mentionable]; strict
    [<!subteam^S...>] user-group tokens stay intact only when [allow_subteam]
    is [true] ([false] by default). Every other [<@...>] and [<!...>] is
    escaped and shows as text. *)

val message_blocks_of_text :
  mention_user_ids:string list -> string -> Yojson.Safe.t list
(** Prepend one visible mrkdwn mention section ([<@U...>] / [<!subteam^S...>])
    to {!content_blocks_of_text} (keeping those validated ids and strict
    subteam mentions intact). Ids must already have passed the surface-post
    validator. *)

val file_comment_text : mention_user_ids:string list -> string -> string
(** The comment of a message that shares files without blocks: the
    [mention_user_ids] mentions on the first line ([<@U...>] /
    [<!subteam^S...>]), then [content] redacted with every unallowed [<@...>]
    and [<!...>] escaped so only validated mentions and strict subteam tokens
    reach Slack. *)

val mark_session_closed :
  keeper_name:string -> channel_id:string -> thread_ts:string -> unit
(** Record that [keeper_name] explicitly closed Slack agent session
    [(channel_id, thread_ts)] during an active turn so the turn's terminal
    [chat.stopStream] / [agents.sessions.setStatus] preserves [Session_closed]
    instead of moving the session back to [Session_active]. *)

val stream_recipient :
  direct_messages_team_id:string option ->
  team_id:string option ->
  user_id:string ->
  Slack_chat_stream.recipient option
(** Who the reply stream answers, from the Slack continuation. A message
    from a DM ([direct_messages_team_id]), which the Keeper's own app
    received, names nobody. A
    channel message names its sender and workspace; with either missing
    there is no stream. *)

val initial_session_title_of_turn :
  direct_messages_team_id:string option ->
  thread_ts:string option ->
  external_message_id:string option ->
  prompt:string ->
  string option
(** Derive an initial agent session title only for a newly opened root DM
    thread ([direct_messages_team_id = Some _] and
    [thread_ts = external_message_id]). Thread replies, channel messages, and
    blank prompts return [None] so existing session titles are never
    overwritten. *)

(** A file a reply carries, as the channel will show it. *)
type outgoing_file =
  { filename : string
  ; title : string option
  ; content_type : string
  ; size_bytes : int
  ; stand_in : Keeper_chat_review.block option
      (** The description of the fallback shown if the upload fails. *)
  }

(** All a run leaves for the channel, before any of it is sent. *)
type outgoing_reply =
  { text : string
      (** The visible answer with private file references removed. Empty
          for a run that ended without one. *)
  ; blocks : Keeper_chat_review.block list
      (** Descriptions and public destinations without transport credentials. *)
  ; files : outgoing_file list
  }

val adapter_loop :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  token:string ->
  channel:string ->
  ?thread_ts:string ->
  ?recipient:Slack_chat_stream.recipient ->
  ?initial_session_title:string ->
  ?interactive_tool_approval:bool ->
  keeper_name:string ->
  mentionable:string list ->
  ?extra_mentionable:(unit -> string list) ->
  events:Keeper_chat_events.t ->
  ?base_path:string ->
  ?base_url:string ->
  release_reply:(outgoing_reply -> (unit, string) result) option ->
  ?on_visible_reply:(answer:Ids.Turn_ref.t option -> (unit, error) result -> unit) ->
  ?on_send_result:((unit, error) result -> unit) ->
  unit ->
  unit
(** [adapter_loop ~token ~channel ~events ?base_url ?on_send_result ()]
    blocks on the event stream until [Run_finished] or [Error].

    With [thread_ts] and [recipient] the reply is one Slack stream. The first
    tool call starts it with a task card; each card turns [complete] or
    [error] when its call ends, titled by the tool and the one argument it
    acted on -- a path, a command, a search pattern -- which a channel with
    readers beyond the keeper's operator should be bound with in mind. The
    answer closes the stream as a markdown chunk; past Slack's 12,000
    characters the rest goes in further messages in the thread. A turn
    without tool calls starts its stream with the answer. Past 50 cards, or
    once Slack ends the stream 10 minutes after its start, a new stream
    carries the open cards on. When Slack refuses the stream and applies
    nothing, the answer goes out as a plain message instead, and a refused
    stop is followed by one that ends the stream with only its cards. A call
    Slack may have partly applied is not sent again. A turn that leaves no
    answer deletes every stream message it made. Without [thread_ts] or
    [recipient] there is no stream, and the answer is a plain message.

    [mentionable] (and any ids added mid-turn via [extra_mentionable]) holds
    the Slack user ids the answer may mention. A [<@ID>] the model writes goes
    to Slack as written when [ID] is one of them, and strict
    [<!subteam^S...>] user-group mentions stay intact; every other [<@...>] and
    [<!...>], such as [<!channel>] or [<!here>], is escaped and shows as text.

    The answer carries feedback buttons under it ({!Slack_feedback}) naming
    [keeper_name] and the turn Reply_details names. A status, a notice or a
    turn without an answer carries none.

    When a mid-turn [Tool_approval_requested] arrives, the adapter moves the
    session to [suspended]. Only when [interactive_tool_approval = true] (an
    Operator Keeper) does it post an interactive Block Kit Approve/Deny prompt
    ({!Slack_tool_approval}) in the thread; otherwise clickable buttons are
    suppressed and approval falls back to the Dashboard or TUI. When
    [Tool_approval_settled] arrives — or when the run ends, errors, restarts,
    closes, or is interrupted — the adapter removes buttons via [chat.update]
    unless the Slack gateway already claimed the single settlement update, and
    resumes [processing] once all waits settle. On [Timed_out], prompt
    coordinates are retained for {!Keeper_late_approval.ttl_sec} so a racing
    late click can still be verified and remembered once.

    Rich events ([Link_block], [Image_block], [Audio_block]) are rendered as
    Slack Block Kit sections under the answer. They go out on their own when
    the turn has no answer, unless an external effect settled the turn. A
    status outcome is a block in place of the text. [Tool_context_block]
    stays out of the conversation entirely: its summaries are the tool's own
    account of itself, not the call's identity.

    [base_url] is used to build public voice-audio URLs; when omitted the
    configured {!Env_config_core.masc_http_base_url} is used.

    With [Some release] as [release_reply], nothing the run makes reaches the
    channel before [release] lets it (RFC
    connector-requests-and-human-approval §3.5): no stream, no
    task card and no approval prompt, whatever [recipient] and
    [interactive_tool_approval] say. When the run finishes, [release] is
    asked once about all it leaves, and is not asked when it leaves nothing.
    [Ok ()] sends it. [Error detail] sends none of it, drops the files and
    settles [on_send_result] with [Other detail]. An exception from [release]
    has the same result with a generic failure description. Cancellation
    propagates. Neither refusal nor failure calls [on_visible_reply].
    The status of a turn that waits is not sent at all. What such a
    turn already made is asked about, since the run that goes on after the
    wait does not have it. A terminal error's notice is the host's own text
    and goes out as it does with [None]. The adapter's fiber runs [release],
    so cancelling the adapter cancels it. With [None] the reply goes out as
    the run makes it.

    [on_visible_reply] observes the transport result of an answer, status,
    rich message or terminal error notice. Intermediate diagnostics, discarded
    drafts and silent turns have no such result. [answer] is the turn whose
    answer text the channel received in full
    ({!Keeper_chat_reply_draft.answer_turn}); a failed or partial send, a
    status, a rich message alone and an error notice carry [None].
    [on_send_result] is invoked exactly once for the terminal
    [Run_finished]/[Event_error] delivery. Interim protocol diagnostics are
    logged server-side and reflected in task-card state rather than posted as
    plain messages in the channel, and they never settle the callback. A turn
    that finishes with no answer and no blocks to send
    deletes its stream and settles with that delete's result, or [Ok ()] when
    it started none. When the bus closes before [Run_finished] or [Error],
    the stream is deleted and the turn settles with an error naming the
    missing terminal. An interrupted turn stops its stream with its open
    cards as errors. The callback defaults to a no-op.

    The loop exits after one turn. *)

module For_testing : sig
  val escape_mrkdwn_text : string -> string

  val truncate_to_limit : string -> int -> string

  val limit_blocks_for_slack : Yojson.Safe.t list -> Yojson.Safe.t list

  val public_voice_audio_url : ?base_url:string -> string -> string
  (** [public_voice_audio_url ?base_url token] returns the public URL for
      an audio clip. *)

  val link_block_json :
    url:string -> title:string -> description:string option -> Yojson.Safe.t

  val image_block_json : url:string -> caption:string option -> Yojson.Safe.t

  val audio_block_json :
    base_url:string option -> token:string -> message_text:string -> Yojson.Safe.t

  val content_blocks_of_text :
    ?allow_subteam:bool -> ?mentionable:string list -> string -> Yojson.Safe.t list
  (** The blocks an answer's text becomes; nobody is mentionable by default
      and strict [<!subteam^S...>] tokens stay intact unless
      [~allow_subteam:false]. *)

  val message_blocks_of_text :
    mention_user_ids:string list -> string -> Yojson.Safe.t list

  val final_message_blocks :
    content:string -> event_blocks:Yojson.Safe.t list -> Yojson.Safe.t list
  (** Merge text-derived blocks with explicitly emitted rich event blocks in
      final delivery order. *)

  val build_session_status_body :
    channel:string ->
    thread_ts:string ->
    ?title:string ->
    status:session_status ->
    unit ->
    string
  (** Pure agents.sessions.setStatus JSON builder used to prove session status
      and optional initial session title encoding. *)

  val task_display_mode_of_chunks :
    Slack_chat_stream.chunk list -> Slack_chat_stream.task_display_mode option
  (** Production [chat.startStream] task_display_mode selection helper. *)

  val make_initial_title_status_sender :
    ?initial_session_title:string ->
    send:(?title:string -> status:session_status -> unit -> (unit, error) result) ->
    unit ->
    (status:session_status -> (unit, error) result)
  (** Production once-only initial session title consumption wrapper used by
      {!adapter_loop}. *)

  val build_message_body :
    channel:string ->
    content:string ->
    blocks:Yojson.Safe.t list ->
    ?thread_ts:string ->
    unit ->
    string
  (** Pure chat.postMessage JSON builder used to prove deferred replies retain
      the originating Slack thread. *)

  val is_session_closed :
    keeper_name:string -> channel_id:string -> thread_ts:string -> bool

  val clear_session_closed :
    keeper_name:string -> channel_id:string -> thread_ts:string -> unit

  type stream_transport =
    { start_stream :
        chunks:Slack_chat_stream.chunk list -> (string, Slack_chat_stream.error) result
    ; append_stream :
        ts:string ->
        chunks:Slack_chat_stream.chunk list ->
        (unit, Slack_chat_stream.error) result
    ; stop_stream :
        wait:Slack_chat_stream.rate_limit_wait ->
        ts:string ->
        chunks:Slack_chat_stream.chunk list ->
        blocks:Yojson.Safe.t list ->
        session_status:session_status ->
        (unit, Slack_chat_stream.error) result
    ; delete_stream : ts:string -> (unit, error) result
    }

  val adapter_loop :
    keeper_name:string ->
    ?mentionable:string list ->
    ?extra_mentionable:(unit -> string list) ->
    events:Keeper_chat_events.t ->
    ?stream_transport:stream_transport ->
    send_plain:(content:string -> (unit, error) result) ->
    send_blocks:(content:string -> blocks:Yojson.Safe.t list -> (unit, error) result) ->
    ?post_approval:
      (content:string -> blocks:Yojson.Safe.t list -> (string, error) result) ->
    ?update_approval:
      (ts:string -> content:string -> blocks:Yojson.Safe.t list -> (unit, error) result) ->
    ?approval_channel_id:string ->
    ?set_activity_status:(status:session_status -> (unit, error) result) ->
    ?session_closed:(unit -> bool) ->
    ?now:(unit -> float) ->
    ?base_path:string ->
    ?upload_file:
      (filename:string ->
       title:string option ->
       content_type:string ->
       bytes:string ->
       (string, error) result) ->
    ?base_url:string ->
    ?release_reply:(outgoing_reply -> (unit, string) result) ->
    ?on_visible_reply:(answer:Ids.Turn_ref.t option -> (unit, error) result -> unit) ->
    ?on_send_result:((unit, error) result -> unit) ->
    unit ->
    unit
  (** Test seam for the outbound transport. Without [stream_transport] the
      answer goes out through [send_blocks] as a plain message. Activity
      failures never settle terminal delivery. *)
end

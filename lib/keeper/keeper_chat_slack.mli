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
  | Delivery_withdrawn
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
  ?on_post:(Slack_rest_client.post_state -> unit) ->
  ?authorize:(unit -> bool) ->
  ?wait:Slack_rest_client.rate_limit_wait ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float -> ?thread_ts:string -> token:string -> channel:string ->
  content:string -> blocks:Yojson.Safe.t list -> unit -> (string, error) result
(** Posts a host-generated interactive message and returns its message id.
    [wait] defaults to [Wait_once]. A private approval uses [Return_at_once]
    so a rate limit cannot replay the request after authorization changes. *)

val send_message_with_blocks :
  ?on_post:(Slack_rest_client.post_state -> unit) ->
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?thread_ts:string ->
  ?allow_subteam:bool ->
  ?mention_user_ids:string list ->
  ?mentionable:string list ->
  token:string -> channel:string -> content:string -> blocks:Yojson.Safe.t list -> unit ->
  (string option, error) result
(** [send_message_with_blocks ~token ~channel ~content ~blocks] posts to
    [chat.postMessage] with the given Block Kit [blocks]. Stable Slack ids in
    [mention_user_ids] are emitted both in the accessible fallback and the
    visible blocks assembled by the caller. The escaped fallback can use up
    to 40,000 characters, including the mentions. A [<@ID>] written in [content]
    stays a mention in the fallback when [ID] is in [mentionable] (nobody by
    default). Strict [<!subteam^S...>] tokens stay intact in [content] only
    when [allow_subteam] is [true] ([false] by default). If the message
    includes a chart, its accessible description can contain literal ids.
    In that case the fallback escapes all inline mentions. Explicit recipients
    and mentions in authored Markdown blocks are unaffected. Logs errors via
    [Log.Keeper.warn]. [Some ts] identifies the posted message. [None]
    means Slack accepted the message without returning its timestamp. *)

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

val limit_blocks_for_slack : Yojson.Safe.t list -> Yojson.Safe.t list
(** Fit generated chat.postMessage blocks to the message limit, with a
    final notice for omissions. Apply before approval. Explicit and file
    posts must instead validate the entire list. *)

val shown_text :
  render:(string -> string) -> text:string -> Slack_block_text.t -> string
(** What a message someone wrote shows in Slack ({!Slack_block_text.shown}),
    as one text. A part with an account link, owner or invitation code stays
    out of conversation. *)

val posted_document : Yojson.Safe.t list -> string
(** The visible document for the chat receipt. Markdown images already
    render in chat, so omit the corresponding Slack image blocks. *)

val file_comment_text : mention_user_ids:string list -> string -> string
(** The comment of a message that shares files without blocks: the
    [mention_user_ids] mentions on the first line ([<@U...>] /
    [<!subteam^S...>]), then [content] redacted with every unallowed [<@...>]
    and [<!...>] escaped so only validated mentions and strict subteam tokens
    reach Slack. *)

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
      (** The description of an upload substitute, when one is selected. *)
  }

(** All a run leaves for the channel, before any of it is sent. *)
type outgoing_reply =
  { stage : Keeper_chat_run_signal.reply_stage
      (** For the host's refusal notice. Never included in the draft. *)
  ; text : string
      (** The visible answer with private file references removed. Empty
          for a run that ended without one. *)
  ; blocks : Keeper_chat_review.block list
      (** Descriptions and public destinations without transport credentials. *)
  ; files : outgoing_file list
      (** Only files selected for upload, with masked labels. *)
  ; unavailable_files : int
      (** Distinct read and masking failures. No private metadata or diagnostics. *)
  }

val enqueue_approval_update :
  ingress:Connector_ingress_lane.t ->
  keeper_name:string ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  token:string ->
  opaque_id:string ->
  authorize:(unit -> bool) ->
  edit:(authorize:(unit -> bool) -> (unit, 'error) result) ->
  (unit, Connector_ingress_lane.submit_error) result
(** Queue only the visual edit of an already settled card on its Keeper's
    lane. [Ok ()] acknowledges the handoff. The verification budget starts
    at handoff. A ready app needs no wait, even after a long queue delay.
    [authorize] must check the original registration,
    actor and destination, including on every HTTP attempt by [edit]. *)

val adapter_loop :
  authorize:(unit -> bool) ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  token:string ->
  channel:string ->
  ?thread_ts:string ->
  ?recipient:Slack_chat_stream.recipient ->
  ?initial_session_title:string ->
  ?approval_registration:string ->
  ?interactive_tool_approval:(unit -> bool) ->
  ?approval_ingress:Connector_ingress_lane.t ->
  keeper_name:string ->
  mentionable:string list ->
  ?extra_mentionable:(unit -> string list) ->
  events:Keeper_chat_events.t ->
  ?base_path:string ->
  ?base_url:string ->
  release_reply:(outgoing_reply -> (unit, string) result) option ->
  ?on_upload:(Connector_upload.t -> unit) ->
  ?on_visible_reply:(answer:Ids.Turn_ref.t option -> (unit, Connector_laws.failed_reply) result -> unit) ->
  ?on_send_result:((unit, error) result -> unit) ->
  unit ->
  unit
(** [authorize] rechecks the live recipient and Keeper app before sending
    content, including rate-limit retries and each file upload step. Required
    writes wait while the app is being verified again. Empty stream stops and
    deletes require the original verified app, workspace and [token].
    After withdrawal the adapter attempts to remove the incomplete draft
    and reports possible visibility if deletion fails. An acknowledged
    complete answer survives withdrawal of the final feedback controls.
    [adapter_loop ~token ~channel ~events ?base_url ?on_send_result ()]
    blocks on the event stream until [Run_finished] or [Error].

    Session status and streams require a verified thread registration at
    adapter startup. If verification is pending, a later hello can authorize
    ordinary replies and file uploads in the original thread, but cannot
    enable session writes for this turn.

    With a registered thread and [recipient] the reply streams text and task cards.
    Each card shows the tool name and turns [complete] or [error] when the
    call ends. Arguments and results stay private. The adapter replaces a
    stream carrying retired narration. It closes the current stream with
    the remaining answer text and posts any overflow past Slack's 12,000
    characters in further messages in the thread. Past 50 cards, or
    once Slack ends the stream 10 minutes after its start, a new stream
    carries the open cards on. When Slack refuses the stream and applies
    nothing, the missing answer goes out as a plain message. A stop refused
    for its content can be retried with only the cards. A rate-limited stop
    pauses further stops independently of appends and deletions. If the
    turn is interrupted during that wait, cleanup skips the stop and
    settles the session status separately. A call Slack may have partly
    applied is not sent again. A turn that leaves no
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

    A live [Tool_approval_requested] moves the session to [suspended].
    A new prompt needs the original [approval_registration], the gateway's
    [approval_ingress] and the exact wait in [base_path]. A closed or
    remembered question cannot open buttons. Editing a settled card does
    not require a live wait. [interactive_tool_approval] rechecks the owner,
    app and DM before preparing the private Block Kit prompt. Verification
    may wait up to the Slack request deadline before the first attempt.
    Recheck the live question and permission again at the send boundary.
    Otherwise approval stays on the Dashboard or TUI. When
    [Tool_approval_settled] arrives — or when the run ends, errors, restarts,
    closes, or is interrupted — the adapter removes buttons via [chat.update]
    unless the Slack gateway already claimed the single settlement update, and
    resumes [processing] once all waits settle. On [Timed_out], prompt
    coordinates are retained for {!Keeper_late_approval.ttl_sec} so a racing
    late click can still be verified and remembered once.

    The selected attempt can carry external links and images as blocks
    and Keeper-generated attachments and voice as file uploads. A media-only
    reply sends them on their own. A restart or terminal external post
    sends none. A checkpoint can share the selected attempt's files.
    An approval wait explains that pending or unavailable attachments
    were not sent and that approving the action will not send them.
    [Tool_context_block] stays out of the conversation.

    [base_url] identifies the local server for attachment URLs. The default
    is {!Env_config_core.masc_http_base_url_result}. Failed uploads and missing
    files never post a local URL. After a text that arrived, one message
    reports the number of missing files ({!Keeper_chat_left_out}). A missing
    file fails a media-only reply and any reply where this notice fails.

    With [Some release] as [release_reply], the channel receives only the
    settled public answer and its selected attachments, once [release]
    approves their joint snapshot. The channel sees no drafts, session
    metadata, task cards, approval or rating buttons, status, missing-file
    notices or failure diagnostics. A checkpoint may release its own
    media without its status. An empty turn asks nothing of [release].
    Refusal settles [on_send_result] with [Other detail] and produces no
    visible receipt. An exception from [release] has the same result with
    a generic failure description. Cancellation interrupts the review with
    the adapter and propagates to its caller.
    [authorize] remains mandatory for every send and retry after release.
    Reviewed prose never adds remote image blocks or mentions. A page drawn
    entirely from the approved text can fall back to its accessible text
    only on an explicit block refusal. An uncertain post is never repeated.

    [on_upload] receives one result per file group before [on_visible_reply],
    after any rate-limit wait. The callback only collects observations and
    must not suspend.
    [on_visible_reply] distinguishes a proven non-delivery from a partial or
    uncertain receipt. It observes the result of an answer, status,
    rich message or terminal error notice. Cancellation during authorization
    or a 429 wait preserves earlier evidence. Only an issued request with no
    result adds uncertainty. Intermediate diagnostics, discarded
    drafts and silent turns have no such result. [answer] is the turn whose
    answer the channel received in full, including tables and charts
    extracted from its text ({!Keeper_chat_reply_draft.answer_turn}).
    A failed or partial send, a status, a rich message alone and an error
    notice carry [None].
    A supplementary file failure leaves the received text and its [answer]
    intact. After Slack acknowledges the entire text or notice, interrupting
    a stop that adds only feedback, supplementary blocks or session cleanup
    preserves that success. An acknowledged prefix alone still yields
    [Error Possibly_visible] on interruption unless deleted. A preview from
    a different terminal response cannot confirm any part of the answer.
    If that preview may still display the exact first piece, the adapter
    sends only the missing blocks and later pieces and reports
    [Error Possibly_visible] with [answer = None].
    If Slack refuses the text after a file was shared or may have
    been shared, the conversation receipt is [Error Possibly_visible] with
    [answer = None]. Replaying the turn could duplicate the file. A media-only
    answer requires every batch. An interruption during sharing publishes one
    failure with the evidence accumulated so far.
    [on_send_result] is invoked exactly once for the terminal
    [Run_finished]/[Event_error] delivery. Once Slack has confirmed a
    complete answer including its blocks and files, failure to delete a
    draft or close a stream is logged separately and leaves delivery
    successful. Other turns still report unresolved cleanup here.
    [on_visible_reply] records the result of the visible answer itself. Interim protocol diagnostics are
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
  val approval_poster :
    keeper_name:string ->
    clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
    token:string ->
    pending:(unit -> bool) ->
    permitted:(unit -> bool) ->
    (unit -> bool) option

  val escape_mrkdwn_text : string -> string

  val truncate_to_limit : string -> int -> string

  val limit_blocks_for_slack : Yojson.Safe.t list -> Yojson.Safe.t list

  val link_block_json :
    url:string -> title:string -> description:string option -> Yojson.Safe.t

  val image_block_json : url:string -> caption:string option -> Yojson.Safe.t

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
    ?allow_subteam:bool ->
    ?mentionable:string list ->
    channel:string ->
    content:string ->
    blocks:Yojson.Safe.t list ->
    ?thread_ts:string ->
    unit ->
    string
  (** Pure chat.postMessage JSON builder used to prove deferred replies retain
      the originating Slack thread. *)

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
    ?begin_post:((Slack_rest_client.post_state -> unit) -> unit) ->
    send_plain:(content:string -> (unit, error) result) ->
    send_blocks:(content:string -> blocks:Yojson.Safe.t list -> (unit, error) result) ->
    ?post_approval:
      (wait:Slack_rest_client.rate_limit_wait ->
       content:string -> blocks:Yojson.Safe.t list -> (string, error) result) ->
    ?update_approval:
      (ts:string -> content:string -> blocks:Yojson.Safe.t list -> (unit, error) result) ->
    ?approval_registry:Keeper_tool_approval_registry.t ->
    ?approval_channel_id:string ->
    ?approval_registration:string ->
    ?set_activity_status:(status:session_status -> (unit, error) result) ->
    ?session_turn:Slack_session_turn.t ->
    ?now:(unit -> float) ->
    ?base_path:string ->
    ?upload_files:
      (on_sharing:(Slack_rest_client.post_state -> unit) ->
       Slack_rest_client.upload_file_spec list ->
       (string list, Slack_rest_client.upload_failure) result) ->
    ?file_snapshot:(unit -> Keeper_secret_redaction.t) ->
    ?base_url:string ->
    ?release_reply:(outgoing_reply -> (unit, string) result) ->
    ?on_upload:(Connector_upload.t -> unit) ->
    ?on_visible_reply:(answer:Ids.Turn_ref.t option -> (unit, Connector_laws.failed_reply) result -> unit) ->
    ?on_send_result:((unit, error) result -> unit) ->
    unit ->
    unit
  (** Test seam for the outbound transport. Without [stream_transport] the
      answer goes out through [send_blocks] as a plain message. Activity
      failures never settle terminal delivery. [begin_post] plays the
      authorization and rate-limit stages of a mock message, stream start
      or stop. It defaults to a single authorized attempt. [file_snapshot]
      supplies the masking policy for this loop only. *)
end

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
  release_reply:(Keeper_chat_slack_release.reply -> (unit, string) result) option ->
  ?on_upload:(Connector_upload.t -> unit) ->
  ?on_visible_reply:(answer:Ids.Turn_ref.t option -> (unit, Connector_laws.failed_reply) result -> unit) ->
  ?on_send_result:((unit, Keeper_chat_slack_post.error) result -> unit) ->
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
    coordinates remain in this process until the recorded question deadline
    so a racing click can still be verified and remembered once. Only the
    journaled question and answer can be recovered after restart.

    The selected attempt can carry external links and images as blocks
    and Keeper-generated attachments and voice as file uploads. A media-only
    reply sends them on their own. A restart or terminal external post
    sends none. A checkpoint can share the selected attempt's files.
    An approval wait explains that pending or unavailable attachments
    were not sent and that approving the action will not send them.
    [Tool_context_block] stays out of the conversation.

    [base_url] identifies the local server for attachment URLs. The default
    is {!Env_config_runtime.Transport.local_base_url}. Failed uploads and missing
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
    extracted from its text ({!Keeper_chat_reply_draft.delivery}).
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

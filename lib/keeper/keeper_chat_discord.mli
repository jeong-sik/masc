(** Keeper_chat_discord — Discord delivery adapter for keeper chat events.

    The channel keeps the turn's answer and nothing else
    (docs/rfc/RFC-a-connector-reply-is-the-turns-answer.md). While the run is
    live, one draft message shows the open provider response as it streams,
    with the tool trail under it ({!Keeper_chat_reply_draft},
    {!Keeper_chat_tool_trail}). When that response turns into a tool call its
    text leaves the draft. At [Run_finished] the draft becomes the answer
    Reply_details names, or is deleted when the turn left no answer here.
    Live edits use [transport.connector_preview_interval_sec] and respect
    Discord's Retry-After. Rich messages and terminal writes share the
    provider pause with previews and skip the local interval. A terminal
    write waits the full Retry-After and retries once on a fresh 429,
    checking the binding again. Retiring a preview and deleting a draft
    use the shorter best-effort policy. Draft
    content holds back the current trailing non-whitespace segment
    until a delimiter arrives, so partial secret-like tokens are not published
    before the redactor can see the complete token.

    Chart fences wait for settlement. Charts share the file budget with
    explicit attachments. Labels and values remain text. A long table can
    travel as a text file. If the projection cannot be made, keep its source.

    While the run is active, the production adapter refreshes Discord's
    native typing indicator. Tool lifecycle events never create standalone
    tool messages. A channel's trail carries the names of tools.
    Arguments and results stay off the channel.

    @since 2.145.0 *)

type error = Discord_rest_client.error

val pp_error : Format.formatter -> error -> unit

type nonce_use =
  | First_use
  | Used_before_restart
      (** A process that was cut may have posted with this nonce: what a POST
          returns may hold its text, so a PATCH writes this run's over it. *)

val adapter_loop :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  token:string ->
  channel_id:string ->
  parent_channel_id:string option ->
  guild_id:string option ->
  base_path:string ->
  keeper_name:string ->
  ?reply_to_message_id:string ->
  nonce:Discord_rest_client.nonce ->
  nonce_use:nonce_use ->
  begin_answer:(Ids.Turn_ref.t option -> (unit, string) result) ->
  events:Keeper_chat_events.t ->
  ?base_url:string ->
  ?release_reply:(draft:string -> (unit, string) result) ->
  ?on_upload:(Connector_upload.t -> unit) ->
  ?on_visible_reply:(answer:Ids.Turn_ref.t option -> (unit, Connector_laws.failed_reply) result -> unit) ->
  ?on_send_result:((unit, error) result -> unit) ->
  unit ->
  unit
(** [adapter_loop ~token ~channel_id ~events ?base_url ?release_reply ?on_send_result ()]
    consumes one run and delivers its reply.

    [nonce] is the key of the one message that holds the reply's draft and
    then its head. A caller that runs the same reply again after a restart
    gives the same nonce, and Discord returns the message made with it for a
    few minutes ("in the past few minutes", Create Message).

    [begin_answer] is called once, with the settled turn, right before the
    first write of what [Run_finished] leaves here; not for a notice of a
    failure, and not when nothing is left. An [Error] sends nothing and
    settles the delivery with it.

    With [release_reply], no preview, typing activity, tool trail or public
    status is sent. At the end of the run, the selected answer and the
    descriptions of its media are submitted together, once. Filenames,
    upload bodies and transport URLs stay with the adapter. Only [Ok ()]
    releases that delivery. A refused review, review exception or failed run
    discards the draft and sends one short public notice to the same target.
    [on_visible_reply] observes that notice with [answer = None]. The original
    delivery settles once as an error even if its notice arrived. Cancellation
    propagates to the caller.

    Without [release_reply], the adapter streams the reply as follows:
    - [Text_delta]: extends or replaces the preview. The first preview text
      a reader can see creates the draft with a POST; later changes PATCH it.
    - [Tool_call_start], [Native_tool_start]: the open response's text leaves
      the draft. When Discord may hold that text, including after an
      ambiguous edit, only a provider pause can delay removal. Tool
      admission may rename a row. Argument events stay off the channel.
    - [Agent_core_runtime_attempt_started]: the interrupted attempt's text
      leaves the draft by the same rule.
    - [Reply_details]: settles what the run delivers, through
      {!Keeper_chat_blocks.connector_projection}.
    - [Run_finished]: an answer or a status is written over the draft (or
      posted when there is none) with the trail appended. Only the text is
      split at Discord's limit; the trail block stays whole in one message.
      The first failed part stops the answer, including later overflow
      messages and embeds derived from that text. With no answer the draft
      is deleted.
    - [Event_error]: the draft becomes the error notice, or one is posted.
      Pending media is withheld. [on_upload] receives unshared file counts.
      [on_send_result] reports the primary write failure, or the withheld
      counts if the notice succeeded. [on_visible_reply] refers to the notice
      alone. Discarded retries do not contribute to the next turn's counts.
    - The bus closing before [Run_finished] or [Event_error]: the draft is
      deleted, and the settlement is an error naming the missing terminal.
    - [Link_block], [Image_block], [Audio_block], [Attachment_emitted] and
      generated media are collected per attempt. Only the selected attempt
      can emit them at [Run_finished]. Model-generated files and voice
      clips use a multipart upload. The channel learns how many
      files were refused or remain unconfirmed, including on an unthreaded
      channel.

    [base_url] identifies the local server for attachment URLs. The default
    is {!Env_config_core.masc_http_base_url_result}. An image merely quoted in
    answer text cannot authorize a local upload. Restarts and a terminal
    external post suppress pending rich messages.

    Each write rechecks the workspace, current token and channel binding
    against the recorded [guild_id] and [parent_channel_id]. Deleting the
    draft rechecks only the workspace and token. When the binding changes
    while the reply is written, the adapter stops sending content and
    tries to remove its draft. An unconfirmed deletion preserves possible
    visibility of a matching draft.
    [reply_to_message_id] binds text, retries, overflow, rich blocks and
    error notices to the original message in the routed channel or thread.

    A definite refusal of a draft POST stops further previews for the run.
    A rate limit instead defers the request without spending its retry.
    Settlement recovers only POSTs that could have reached the channel.
    The draft POST, its one retry, and the final POST that follows an
    unanswered one carry the reply's one {!Discord_rest_client.nonce} with
    [enforce_nonce]. Discord checks a nonce only "in the past few minutes"
    and documents no exact length. Inside that window a failed request that
    landed is returned to the next request instead of being posted again,
    and the adapter PATCHes the returned message with the text it meant to
    send. A request past the window, such as a retry or final POST after a
    long tool call, creates a second message. A turn with no answer whose
    draft POST failed without an id leaves a landed draft as it is: asking
    again past the window would create a message only to delete it.

    [on_upload] receives one result per file group before [on_visible_reply],
    after any rate-limit wait. If the selected answer's text fails or a
    cancellation interrupts the text or draft cleanup, unsent groups are
    reported as [Unshared] without starting a multipart request. The callback
    only collects observations and must not suspend.
    [on_visible_reply] records the visible result of an answer, status,
    rich message or terminal error notice. [Nothing_visible] means every
    required part was refused before it could be sent. An uncertain or partial
    write yields [Possibly_visible], including a surviving preview of the
    selected response after a refused final write. The trail and retired
    responses supply no evidence of that answer. Intermediate diagnostics, discarded drafts
    and silent turns have no such result. [answer] is the turn whose
    answer text the channel received in full
    ({!Keeper_chat_reply_draft.answer_turn}), including any table body
    moved to a file. An optional embed failure leaves that receipt intact.
    A failed or partial send, a
    status, a rich message alone and an error notice carry [None].
    [on_send_result] is invoked once at terminal delivery. The primary reply
    must deliver its final text or error, including any overflow, or delete
    its draft. At [Run_finished], rich messages and uploads are sent
    before settlement, with or without [reply_to_message_id]. A table whose
    file Discord refuses follows as text. One message reports the number of
    missing files ({!Keeper_chat_left_out}). A file that only supplements a
    text fails the delivery when that message cannot be posted. The callback
    includes any other failure and defaults to a no-op.

    The loop exits after one turn; the caller must restart it for
    subsequent turns. *)

module For_testing : sig
  val streaming_patch_content : string -> string
  (** Redacted, Discord-sized content suitable for streaming POST/PATCH.
      The current trailing non-whitespace segment is withheld. *)

  val live_content : preview:string -> trail:string option -> string
  (** Redacted draft body: the stable part of [preview] with the fenced
      [trail] under it, cut to Discord's limit by shortening the text only. *)

  val final_parts : text:string -> trail:string option -> string list * string option
  (** Redacted answer chunks and an optional supplementary message.
      The fenced [trail] joins the last chunk when it fits and stays
      separate otherwise. *)

  val rich_embeds_of_text : string -> Discord_rest_client.embed list
  (** Project text-derived server chat blocks into Discord embeds. Text,
      list/callout/table, trace, and thinking blocks are omitted because
      the text message already carries the reply. Image/link/audio cards use
      existing channel-native projection paths; code and Mermaid are rendered
      into embeds for richer Discord delivery. *)

  val adapter_loop :
    ?authorize:Discord_rest_client.authorization ->
    ?reply_to_message_id:string ->
    events:Keeper_chat_events.t ->
    post_message:
      (reply_to_message_id:string option ->
       nonce:Discord_rest_client.nonce -> content:string -> (string, error) result) ->
    edit_message:(message_id:string -> content:string -> (unit, error) result) ->
    delete_message:(message_id:string -> (unit, error) result) ->
    send_message:(reply_to_message_id:string option -> content:string -> (unit, error) result) ->
    send_embed:(reply_to_message_id:string option -> Discord_rest_client.embed -> (unit, error) result) ->
    ?destination:Keeper_chat_discord_media.destination ->
    ?prepare_files:(reply_to_message_id:string option ->
       files:(Discord_rest_client.upload * Discord_rest_client.upload list) ->
       ((unit -> (string, error) result), string) result) ->
    ?show_activity:(unit -> (unit, error) result) ->
    ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
    ?base_url:string ->
    ?release_reply:(draft:string -> (unit, string) result) ->
    ?begin_answer:(Ids.Turn_ref.t option -> (unit, string) result) ->
    ?now:(unit -> float) ->
    ?sleep:(float -> unit) ->
    nonce:Discord_rest_client.nonce ->
    nonce_use:nonce_use ->
    ?on_upload:(Connector_upload.t -> unit) ->
    ?on_visible_reply:(answer:Ids.Turn_ref.t option -> (unit, Connector_laws.failed_reply) result -> unit) ->
    ?on_send_result:((unit, error) result -> unit) ->
    unit ->
    unit
  (** Test seam for outgoing messages and activity. Production uses
      {!Discord_rest_client}; tests can inject exact POST/PATCH outcomes while
      exercising the real event-loop state machine. [authorize] guards every
      write but [delete_message]. [show_activity] represents
      one native typing refresh; its failure is observational and never settles
      [on_send_result]. [now] and [sleep] make edit pacing deterministic;
      [sleep] defaults to the clock's. Without either, a required write
      during a provider pause returns the refusal. [begin_answer] admits every send
      by default. *)
end

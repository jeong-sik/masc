(** Keeper_chat_slack — Slack delivery adapter for keeper chat events.

    The channel keeps the turn's answer and nothing else
    (docs/rfc/RFC-a-connector-reply-is-the-turns-answer.md). While the run is
    live, one draft shows the open provider response with the tool trail
    under it ({!Keeper_chat_reply_draft}); when that response turns into a
    tool call its text leaves the draft. When the run finishes the draft
    becomes the answer Reply_details names, with rich Block Kit blocks, or is
    deleted when the turn left nothing here. The production adapter marks
    the reply's agent session [processing] while the run is live and
    [active] when it ends ([agents.sessions.setStatus]); the stop button
    Slack shows meanwhile reaches the turn through the gateway.

    @since 2.145.0 *)

(** The two agent-session states a turn sets. *)
type session_status = Session_processing | Session_active

type error =
  | Network of string
  | Http_status of { code : int; body : string }
  | Slack_api of { error : string }
  | Other of string

val pp_error : Format.formatter -> error -> unit

val effect_disposition : error -> Tool_result.failure_effect_disposition
(** [effect_disposition error] states what the Slack transport proves about
    the requested send. Slack answers every Web API call with HTTP 200 and
    [{ ok, error? }] ({!Slack_rest_client}), so [Slack_api] is a
    logical refusal of a request Slack fully received and declined to act on
    — the message was not posted. Callers turn this into
    {!Tool_result.Proven_pre_effect} so the refusal stays correctable inside
    the provider turn instead of reaching the terminal effect boundary. *)

val send_message_with_blocks :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  ?thread_ts:string ->
  ?mention_user_ids:string list ->
  token:string -> channel:string -> content:string -> blocks:Yojson.Safe.t list -> unit -> (unit, error) result
(** [send_message_with_blocks ~token ~channel ~content ~blocks] posts to
    [chat.postMessage] with the given Block Kit [blocks]. Stable Slack ids in
    [mention_user_ids] are emitted both in the accessible fallback and the
    visible blocks assembled by the caller. Logs errors via [Log.Keeper.warn]
    and returns the outcome. *)

val message_blocks_of_text :
  mention_user_ids:string list -> string -> Yojson.Safe.t list
(** Prepend one visible mrkdwn mention section to
    {!content_blocks_of_text}. Ids must already have passed the surface-post
    validator. *)

val adapter_loop :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  token:string ->
  channel:string ->
  ?thread_ts:string ->
  events:Keeper_chat_events.t ->
  ?base_url:string ->
  ?on_send_result:((unit, error) result -> unit) ->
  unit ->
  unit
(** [adapter_loop ~token ~channel ~events ?base_url ?on_send_result ()]
    blocks on the event stream until [Run_finished] or [Error]. Stable
    preview text creates one Slack message and updates that same message no
    more frequently than Slack's documented streaming interval. When Slack
    holds narration at a tool call start or a runtime attempt restart, the
    edit taking it out waits the interval out instead of being skipped.
    Terminal delivery commits the answer, or the status of a checkpointed or
    pending turn, with rich blocks to the same message.

    Rich events ([Link_block], [Image_block], [Audio_block]) are rendered as
    Slack Block Kit sections and included alongside the final message. They
    go out on their own when the turn has no answer, unless an external
    effect settled the turn. A status outcome is a block in place of the
    text, under the tool trail. [Tool_call_start], [Tool_call_args], [Tool_call_args_snapshot],
    and [Tool_call_end] create no message of their own:
    {!Keeper_chat_tool_trail} collects them
    into one fenced block appended to the terminal reply, so the delivered
    message names the work the turn did. That block carries each call's name and
    the one argument it acted on -- a path, a command, a search pattern -- which
    a channel with readers beyond the keeper's operator should be bound with in
    mind. [Tool_context_block] stays out of the conversation entirely: its
    summaries are the tool's own account of itself, not the call's identity.

    [base_url] is used to build public voice-audio URLs; when omitted the
    configured {!Env_config_core.masc_http_base_url} is used.

    [on_send_result] is invoked exactly once for the terminal
    [Run_finished]/[Event_error] delivery. Interim protocol diagnostics do not
    settle the callback, so an earlier diagnostic cannot hide a later final
    send failure. A turn that finishes with no answer and no blocks to send
    deletes its draft and settles with that delete's result, or [Ok ()] when
    it posted none. When the bus closes before [Run_finished] or [Error], the
    draft is deleted and the turn settles with an error naming the missing
    terminal. The callback defaults to a no-op.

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

  val content_blocks_of_text : string -> Yojson.Safe.t list
  (** Same as {!content_blocks_of_text}; exposed for unit testing. *)

  val message_blocks_of_text :
    mention_user_ids:string list -> string -> Yojson.Safe.t list

  val final_message_blocks :
    content:string -> event_blocks:Yojson.Safe.t list -> Yojson.Safe.t list
  (** Merge text-derived blocks with explicitly emitted rich event blocks in
      final delivery order. *)

  val live_content : preview:string -> trail:string option -> string
  (** Redacted, escaped draft text: the stable part of [preview] with the
      fenced [trail] under it, cut to Slack's limit by shortening the text
      only. *)

  val build_message_body :
    channel:string ->
    content:string ->
    blocks:Yojson.Safe.t list ->
    ?thread_ts:string ->
    unit ->
    string
  (** Pure chat.postMessage JSON builder used to prove deferred replies retain
      the originating Slack thread. *)

  type streaming_transport =
    { post_stream : content:string -> (string, error) result
    ; edit_stream : message_id:string -> content:string -> (unit, error) result
    ; edit_blocks :
        message_id:string ->
        content:string ->
        blocks:Yojson.Safe.t list ->
        (unit, error) result
    ; delete_stream : message_id:string -> (unit, error) result
    }

  val adapter_loop :
    events:Keeper_chat_events.t ->
    ?streaming_transport:streaming_transport ->
    ?now:(unit -> float) ->
    ?sleep:(float -> unit) ->
    send_plain:(content:string -> (unit, error) result) ->
    send_blocks:(content:string -> blocks:Yojson.Safe.t list -> (unit, error) result) ->
    ?set_activity_status:(status:session_status -> (unit, error) result) ->
    ?base_url:string ->
    ?on_send_result:((unit, error) result -> unit) ->
    unit ->
    unit
  (** Test seam for the outbound transport. [streaming_transport] bundles
      [post_stream], [edit_stream], [edit_blocks], and [delete_stream] as a
      closed record to exercise incremental delivery without partial transport
      states. [now] and [sleep] make update pacing deterministic.
      Activity failures never settle terminal delivery. *)
end

(** Slack_chat_stream — one streamed Slack message: [chat.startStream],
    [chat.appendStream] and [chat.stopStream].

    https://docs.slack.dev/reference/methods/chat.startStream and the
    appendStream and stopStream pages beside it. Each call needs the bot
    scope [chat:write]. A stream stays open at most 10 minutes from its
    start, however often it is appended to, and its markdown text is at most
    12,000 characters in all (RFC a-slack-app-is-one-keepers-agent §3.4).

    Every call here sends [chunks], never [markdown_text]: a stream takes one
    of the two for its whole life, and task cards only come as chunks. *)

(** The agent-session state a call leaves the thread in
    ([agents.sessions.setStatus], [chat.stopStream]'s [session_status]). *)
type session_status = Connector_laws.session_status =
  | Session_processing
  | Session_active
  | Session_suspended
  | Session_closed

val session_status_wire : session_status -> string

(** How [chat.startStream] displays [task_update] chunks: grouped inside a
    collapsible plan block ([Task_display_plan]). Omit [task_display_mode] for
    Slack's default interleaved timeline display. *)
type task_display_mode =
  | Task_display_plan

(** A task card's state. Slack's [pending] is left out: the default
    [timeline] display does not show a pending card. *)
type task_status = Task_in_progress | Task_complete | Task_error

type task = { id : string; title : string; status : task_status }
(** One task card. A later update with the same [id] changes that card. Slack
    keeps at most 50 distinct ids on one message and drops the rest with
    only a warning. *)

type chunk =
  | Markdown_text of string
  | Task_update of task
  | Plan_update of { title : string }
      (** Updates the title of the collapsible plan block when
          [task_display_mode] is [Task_display_plan]. *)

(** Who a stream answers. A stream into a channel names that person
    ([recipient_user_id], [recipient_team_id]); Slack refuses one without
    them. A stream into a DM names nobody. *)
type recipient =
  | Direct_message
  | Channel_member of { user_id : string; team_id : string }

type error =
  | Not_in_streaming_state
      (** [message_not_in_streaming_state]: the stream has ended. It was
          stopped, or Slack finalized it 10 minutes after it started. *)
  | Stopped_by_user
      (** [stopped_by_user]: the person pressed stop, and Slack takes no
          more appends. *)
  | Streaming_mode_mismatch
      (** [streaming_mode_mismatch]: the stream got [markdown_text] after
          starting with [chunks]. This module sends only [chunks], so this is
          a defect here. *)
  | Rate_limited of { retry_after_sec : float option }
      (** HTTP 429 or [ratelimited]. Nothing was applied. *)
  | Server_error of { error : string }
      (** [fatal_error] or [internal_error]: Slack says part of the call may
          have been applied. *)
  | Rejected of { error : string; messages : string list }
      (** Any other [ok=false] code, with Slack's
          [response_metadata.messages]. Nothing was applied. *)
  | Transport of Slack_rest_client.error
      (** No Slack verdict: the request failed, the status was not 2xx, or
          the body was not Slack's JSON. *)

val parse_response : Masc_http_client.response -> (Gate_rest_json.t, error) result
(** A malformed response retains delivery uncertainty. Only an explicit
    refusal can signal a stopped stream or permit another attempt. *)

val pp_error : Format.formatter -> error -> unit

val keeper_reason : error -> string
(** What the Keeper reads: {!pp_error}, and for [Rejected] each of Slack's
    sentences on its own line under it. *)

(** {!Slack_rest_client.rate_limit_wait}: [Wait_once] waits out a
    [Retry-After] and sends the call once more when enough of the call's time
    is left; [Return_at_once] is for a caller that must finish soon. *)
type rate_limit_wait = Slack_rest_client.rate_limit_wait =
  | Wait_once
  | Return_at_once

val start :
  ?on_post:(Slack_rest_client.post_state -> unit) ->
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  wait:rate_limit_wait ->
  token:string ->
  channel_id:string ->
  thread_ts:string ->
  recipient:recipient ->
  ?task_display_mode:task_display_mode ->
  chunks:chunk list ->
  unit ->
  (string, error) result
(** [chat.startStream] as a reply in [thread_ts]. Slack refuses a stream
    without [thread_ts] ([invalid_thread_ts]) in a DM and in a channel.
    Returns the stream message's [ts]. *)

val append :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  wait:rate_limit_wait ->
  token:string ->
  channel_id:string ->
  ts:string ->
  chunks:chunk list ->
  unit ->
  (unit, error) result
(** [chat.appendStream] onto the stream message [ts]. *)

val stop :
  ?on_post:(Slack_rest_client.post_state -> unit) ->
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  wait:rate_limit_wait ->
  token:string ->
  channel_id:string ->
  ts:string ->
  chunks:chunk list ->
  blocks:Yojson.Safe.t list ->
  session_status:session_status ->
  unit ->
  (unit, error) result
(** [chat.stopStream]: [chunks] are the stream's last content, [blocks] (at
    most 50) render under it, and the thread's agent session becomes
    [session_status]. *)

val set_session_status :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  wait:rate_limit_wait ->
  token:string ->
  channel_id:string ->
  thread_ts:string ->
  ?title:string ->
  status:session_status ->
  unit ->
  (unit, error) result
(** [agents.sessions.setStatus] (scope [chat:write]): move a thread's agent
    session to [status], optionally setting [title] when creating a session. *)

val rename_session :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  wait:rate_limit_wait ->
  token:string ->
  channel_id:string ->
  thread_ts:string ->
  title:string ->
  unit ->
  (unit, error) result
(** [agents.sessions.rename] (scope [chat:write]): set the recall title for
    an agent session thread. *)

(** One starter prompt shown in Slack's [agent_view] Messages tab
    ([assistant.threads.setSuggestedPrompts]). *)
type suggested_prompt =
  { title : string
  ; message : string
  }

val max_suggested_prompts : int
(** Maximum number of prompts Slack accepts in one
    [assistant.threads.setSuggestedPrompts] call (4). *)

val set_suggested_prompts :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  wait:rate_limit_wait ->
  token:string ->
  channel_id:string ->
  ?title:string ->
  prompts:suggested_prompt list ->
  unit ->
  (unit, error) result
(** [assistant.threads.setSuggestedPrompts]: set up to {!max_suggested_prompts}
    dynamic starter prompts for [channel_id], omitting [thread_ts] per Slack's
    [agent_view] contract. Rejects an empty prompt list without making an HTTP
    request. *)

val normalize_session_title : string -> (string, string) result
(** Canonical single-line session title. Rejects an oversized rename. *)

val session_title_of_prompt : string -> string option
(** A single-line opening title up to {!Slack_limits.session_title_chars}.
    An omitted suffix is marked with an ellipsis. *)

val build_set_session_status_body :
  channel_id:string ->
  thread_ts:string ->
  ?title:string ->
  status:session_status ->
  unit ->
  Yojson.Safe.t
(** Pure [agents.sessions.setStatus] JSON payload builder. *)

module For_testing : sig
  val build_start_body :
    channel_id:string ->
    thread_ts:string ->
    recipient:recipient ->
    ?task_display_mode:task_display_mode ->
    chunks:chunk list ->
    unit ->
    Yojson.Safe.t
  (** Pure [chat.startStream] JSON payload builder, exposed for unit tests. *)

  val build_rename_session_body :
    channel_id:string -> thread_ts:string -> title:string -> Yojson.Safe.t
  (** Pure [agents.sessions.rename] JSON payload builder, exposed for unit
      tests. *)

  val build_set_suggested_prompts_body :
    channel_id:string ->
    ?title:string ->
    prompts:suggested_prompt list ->
    unit ->
    Yojson.Safe.t
  (** Pure [assistant.threads.setSuggestedPrompts] JSON payload builder, exposed
      for unit tests. Omits [thread_ts] and keeps at most
      {!max_suggested_prompts} non-empty prompts. *)
end

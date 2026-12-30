(** Slack_rest_client — outbound Slack Web API.

    Thin wrapper over {!Masc_http_client.request}, mirroring
    {!Discord_rest_client}. The bot token ([xoxb-...]) for outbound REST is
    distinct from the app token ([xapp-...]) the inbound Socket Mode client
    ({!Slack_socket_client}) uses for [apps.connections.open].

    Slack's Web API always answers HTTP 200 with [{ ok: bool, error?: string }]
    even on logical failure, so failures surface as {!Slack_api}, not HTTP
    status. *)

(** What an [ok=false] answer says about the call. *)
type refusal_outcome =
  | Applied_nothing
      (** Slack applied none of the call, for a cause outside the request
          itself: a token, a scope, a channel, a limit or Slack's own state.
          The same call may be taken later. Unknown codes are here. *)
  | Refused_request
      (** Slack applied none of the call and refuses its own arguments or
          encoding, such as [no_text] or [invalid_blocks]: the same call is
          refused again. *)
  | May_have_applied
      (** [fatal_error] or [internal_error]: Slack says part of the call may
          have been applied, so sending it again may repeat it. *)

type error =
  | Delivery_withdrawn
      (** The Keeper or the requester no longer has authority for this
          delivery. This attempt sent nothing. *)
  | Network of Masc_http_client.failure
      (** No answer from Slack; the case says whether the request left. *)
  | Http_status of { code : int; body : string }
  | Slack_api of
      { error : string  (** Slack's [error] code. *)
      ; messages : string list
            (** [response_metadata.messages]: Slack's sentences about which
                part it refused and why. *)
      ; outcome : refusal_outcome
      }  (** Slack's [ok=false] answer. *)
  | Other of string

val pp_error : Format.formatter -> error -> unit
(** One line, the code only for [Slack_api]: log lines read this. *)

val refusal_outcome_of_code : string -> refusal_outcome
(** What the code says about sending the same call again. {!Slack_app} says
    what a code means for an app's connection. *)

(** What a failed write call did in Slack. *)
type send_effect =
  | Not_sent
      (** Nothing reached Slack, or Slack applied nothing for a cause outside
          the request: the same call may be sent again, and cannot apply
          twice. *)
  | Maybe_sent  (** It may have reached Slack and been applied. *)
  | Refused of { code : string }
      (** Slack applied nothing and refuses the same call again; [code] is
          Slack's. *)

val send_effect : error -> send_effect
(** [Network] by {!Masc_http_client.reach_of_failure}; HTTP 429 is
    [Not_sent], since a Web API method answers 429 before it runs and an
    upload URL's 429 shares no file (only [files.completeUploadExternal]
    shares one), and any other status [Maybe_sent]; [Slack_api] by its {!refusal_outcome};
    [Other] is [Maybe_sent], since this client gives it both for an answer
    it could not read and for a call it stopped before sending. *)

val refusal_of_code : ?messages:string list -> string -> error
(** The [Slack_api] error for one of Slack's codes, with its
    {!refusal_outcome_of_code}. *)

val refusal_of_answer : Gate_rest_json.t -> error
(** The error for Slack's [ok=false] answer: [Slack_api] with the answer's
    code and {!response_messages}, or [Other] when the answer carries no
    code, because then it is not Slack's verdict. *)

val parse_web_response :
  status:int -> body:string -> (Gate_rest_json.t, error) result
(** Only a boolean [ok] is a verdict. A refusal requires [ok=false] and a
    nonempty error code. An unreadable reply can never authorize a resend. *)

val message_ts : Gate_rest_json.t -> string option
(** The opaque identifier returned for a posted or newly started message. *)

val response_messages : Gate_rest_json.t -> string list
(** [response_metadata.messages] of a Slack answer: Slack's own sentences
    about what it refused, such as
    ["[ERROR] Block type is not supported in this container [json-pointer:/blocks/0]"].
    Empty when the answer carries none, or not as a list of strings. *)

val http_too_many_requests : int
(** 429, the status Slack answers when a method is called over its rate
    limit. *)

val auth_headers : token:string -> (string * string) list
(** [Authorization] with the bot token, and this client's [User-Agent]. *)

val retry_after_sec : (string * string) list -> float option
(** The [Retry-After] header Slack sends with a rate limit, in seconds.
    [None] when it is absent or not a whole number of seconds. *)

val default_http_timeout_sec : float
(** Default deadline (seconds) for the outbound calls below. Effective only
    when the caller also threads [~clock] ({!Masc_http_client.request} needs
    both); clock-less callers stay unbounded. *)

(** What a call does when Slack answers HTTP 429. Slack applies nothing of a
    call it refused that way (https://docs.slack.dev/apis/web-api/rate-limits),
    so a second try cannot apply it twice. *)
type rate_limit_wait =
  | Wait_once
      (** Wait out the [Retry-After] and send the same call once more, with
          what the first try and the wait left of the call's time, when that
          is as long as the first try took. *)
  | Return_at_once  (** Hand the 429 answer back. *)

(** How {!resend_after_rate_limit} reads the time and waits. *)
type pause =
  { now : unit -> float
  ; sleep : float -> unit
  }

type post_state = In_flight | Rejected_429
(** Cancellation may leave an authorized POST unconfirmed. A 429 proves
    this attempt applied nothing, including while a retry is pending. *)

val resend_after_rate_limit :
  ?on_post:(post_state -> unit) ->
  ?authorize:(unit -> bool) ->
  wait:rate_limit_wait ->
  pause:pause option ->
  timeout_sec:float ->
  (timeout_sec:float -> (Masc_http_client.response, error) result) ->
  (Masc_http_client.response, error) result
(** [authorize] is checked immediately before each attempt including a
    retry after a pause. A refused attempt never calls [post].
    [on_post] records [In_flight] after authorization just before each
    [post], and [Rejected_429] on every 429 before any pause. It must
    not yield. The returned result settles the call.
    The rule of {!send}, given how to [post]. The second try's time is
    [timeout_sec] less the first try and the wait, and there is no second
    try when nothing is left. Without [pause] it never waits. *)

val send :
  ?on_post:(post_state -> unit) ->
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  wait:rate_limit_wait ->
  timeout_sec:float ->
  string * (string * string) list * string ->
  (Masc_http_client.response, error) result
(** The one way masc sends a Slack POST: [POST url] with [headers] and
    [body]. A Web API call's [url] comes from {!Slack_web_method.url}. Web API
    calls default to [Wait_once]. The supplied [authorize] runs at every
    attempt. Use [Return_at_once] for uploads to the separate host Slack
    names and callers that handle the pause themselves. It waits only with a [clock]. A
    failure to reach Slack is [Network]; any HTTP answer, a last 429
    included, is [Ok], for the caller's parse to read. *)

val refused_blocks : error -> bool
(** True only for a rejection of the blocks themselves. An authorization,
    transport or ambiguous error never permits a text fallback. *)

val require_message_ts : string option -> (string, error) result
(** A successful post without its timestamp cannot confirm a guest reply or
    identify a question for a later interaction. *)

val markdown_body : channel_id:string -> text:string -> ?thread_ts:string -> unit -> string
(** The native Markdown body with mentions and unfurls disabled. *)

val send_message :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  text:string ->
  ?thread_ts:string ->
  unit ->
  (string, error) result
(** [chat.postMessage] using Slack's native [markdown_text] request field.
    Returns the created message [ts] on success.
    [thread_ts] posts the message as a threaded reply. Bot token is resolved
    by the caller (so a rotation does not require a server restart). With
    [~clock] the request is bounded by [timeout_sec] (default
    {!default_http_timeout_sec}) so a stalled Slack API cannot pin the reply
    fiber. *)

val no_unfurl_fields : (string * Yojson.Safe.t) list
(** [unfurl_links] and [unfurl_media], both [false]. Every [chat.postMessage]
    body masc builds carries them: a Keeper writes the text, and Slack would
    otherwise fetch each link in it as soon as it is posted, carrying out any
    data a prompt-injected Keeper put in a URL. *)

val build_post_message_request :
  token:string ->
  channel_id:string ->
  text:string ->
  ?thread_ts:string ->
  unit ->
  string * (string * string) list * string
(** Pure request builder for [chat.postMessage], exposed for unit tests. The
    authored Markdown is sent as [markdown_text], unchanged but for its
    mentions ({!Slack_wire_text.without_mentions}); [text] and
    [blocks] are intentionally absent because Slack rejects combining them.
    Links are not unfurled ({!no_unfurl_fields}). *)

val parse_post_response :
  status:int ->
  body:string ->
  (string, error) result
(** Classifies a [chat.postMessage] response. Non-2xx HTTP status is
    [Http_status]; 2xx Slack [ok=false] is [Slack_api]. *)

val edit_message :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  ts:string ->
  text:string ->
  ?blocks:Yojson.Safe.t list ->
  unit ->
  (unit, error) result
(** [chat.update] replacing an existing Slack message's fallback [text] and
    optional Block Kit [blocks] (pass [~blocks:[]] to clear blocks or
    [~blocks:settled_blocks] to replace interactive buttons). *)

val post_message_body :
  ?on_post:(post_state -> unit) ->
  ?authorize:(unit -> bool) ->
  ?wait:rate_limit_wait ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  string ->
  (string option, error) result
(** [chat.postMessage] with a JSON body its caller built, such as the
    Keeper's blocks with a text fallback. [Some ts] names the posted message;
    [None] is a post Slack took without naming it. A missing [ok] is
    [Other]. [wait] defaults to [Wait_once]. [on_post] follows [send]. *)

val delete_message :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  ts:string ->
  unit ->
  (unit, error) result
(** [chat.delete] of the message [ts] in [channel_id]. *)

val build_edit_message_request :
  token:string ->
  channel_id:string ->
  ts:string ->
  text:string ->
  ?blocks:Yojson.Safe.t list ->
  unit ->
  string * (string * string) list * string
(** Pure request builder for [chat.update], exposed for unit tests. *)

val parse_edit_message_response :
  status:int ->
  body:string ->
  (unit, error) result
(** Classifies a [chat.update] response. Non-2xx HTTP status is [Http_status];
    2xx Slack [ok=false] is [Slack_api]. *)

val post_ephemeral :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  user_id:string ->
  text:string ->
  ?thread_ts:string ->
  unit ->
  (unit, error) result
(** [chat.postEphemeral] sending a message visible only to [user_id] inside
    [channel_id] (and optionally [thread_ts]). Used for clear per-user feedback
    on unauthorized or already-settled interactive actions without modifying
    shared room messages. *)

val build_post_ephemeral_request :
  token:string ->
  channel_id:string ->
  user_id:string ->
  text:string ->
  ?thread_ts:string ->
  unit ->
  string * (string * string) list * string
(** Pure request builder for [chat.postEphemeral], exposed for unit tests. *)

val parse_post_ephemeral_response :
  status:int ->
  body:string ->
  (unit, error) result
(** Classifies a [chat.postEphemeral] response. Non-2xx HTTP status is
    [Http_status]; 2xx Slack [ok=false] is [Slack_api]. *)

(** Bot identity resolved from [auth.test]. *)
type auth_test_ok = {
  user_id : string;       (** The bot's own Slack user id ([U...]). *)
  team_id : string option;
  team_name : string option;
  bot_id : string option;
      (** The bot's [B...] id: {!bots_info} reads its app id from it. *)
  granted_scopes : string list option;
      (** The scopes Slack named in the answer's [x-oauth-scopes] header, in
          its order. [None] when the answer had no such header: unknown, not
          none. *)
}

val auth_test :
  ?wait:rate_limit_wait ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  unit ->
  (auth_test_ok, error) result
(** [auth.test]. Resolves the bot's own [user_id] (for inbound mention
    detection) and [team_id] (for the Slack surface) from the bot token
    ([xoxb-...]). Called at gateway start, and again while it fails in a way
    that may pass ({!Slack_app.retryable}); bounded by [timeout_sec]
    (default {!default_http_timeout_sec}) when [~clock] is supplied so a
    stalled auth.test cannot pin the gateway boot fiber. *)

val build_auth_test_request :
  token:string -> string * (string * string) list * string
(** Pure request builder for [auth.test], exposed for unit tests. *)

val parse_auth_test_response :
  status:int ->
  headers:(string * string) list ->
  body:string ->
  (auth_test_ok, error) result
(** Classifies an [auth.test] response. Non-2xx HTTP status is [Http_status];
    2xx Slack [ok=false] is [Slack_api]; [ok=true] without [user_id] is
    [Other]. *)

(** One user's profile names from [users.info] (issue #28376). Blank fields
    are [None], never empty labels. *)
type user_info_ok = {
  user_id : string;
  name : string option;         (** Legacy handle. *)
  real_name : string option;    (** [profile.real_name]. *)
  display_name : string option; (** [profile.display_name]. *)
  team_id : string option;      (** The user's own workspace. *)
  is_bot : bool option;         (** [None] when Slack left it out. *)
  profile_bot_id : string option; (** [profile.bot_id] binds a bot user to its bot. *)
}

type conversation_info_ok = {
  channel_id : string;
  channel_name : string option;
  is_im : bool option;  (** A direct message. [None] when Slack left it out. *)
  is_mpim : bool option;  (** A group DM. Private channel IDs can have the same prefix. *)
}
(** [channel_name] is absent for a direct message and for a blank name, so a
    renderer never prints an empty label where a channel goes. *)

val parse_conversations_info_response :
  status:int -> body:string -> (conversation_info_ok, error) result
(** Pure response reader for [conversations.info], exposed for unit tests. *)

val conversations_info :
  ?clock:_ Eio.Time.clock ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  unit ->
  (conversation_info_ok, error) result
(** [conversations.info] for one channel. Needs [channels:read] (public) or
    [groups:read] (private) on the token; without them Slack answers
    [missing_scope], which is a typed {!Slack_api} error and not a crash. *)

type conversation_audience =
  { conversation_name : string option  (** Absent for a direct message. *)
  ; im : bool option  (** [is_im]: a direct message with one account. *)
  ; mpim : bool option  (** [is_mpim]: a direct message with several accounts. *)
  ; private_ : bool option  (** [is_private]. A group message is private too. *)
  ; ext_shared : bool option
      (** [is_ext_shared]: people of another organisation are in it. *)
  ; pending_ext_shared : bool option
      (** [is_pending_ext_shared]: another organisation was invited. *)
  ; im_user_id : string option  (** The other account of a direct message. *)
  ; num_members : int option
  }
(** What [conversations.info] says of who can read a conversation. [None]:
    Slack left the field out, which is not the same as "no". [is_org_shared],
    of a channel that several workspaces of one organisation share, is not
    read. *)

val parse_conversation_audience_response :
  status:int -> body:string -> (conversation_audience, error) result
(** Pure response reader, exposed for unit tests. *)

val conversation_audience :
  ?clock:_ Eio.Time.clock ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  unit ->
  (conversation_audience, error) result
(** {!conversations_info} with the member count. A group message needs
    [mpim:read] and a direct message [im:read]. *)

type custom_emoji =
  { emoji_name : string  (** Without colons, as [reactions.add] takes it. *)
  ; alias_of : string option
      (** The other emoji's name when this one is an alias. *)
  }

val emoji_list :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  unit ->
  (custom_emoji list, error) result
(** [emoji.list]: the emoji the token's workspace added, in Slack's order.
    Slack's standard ones are not among them. Needs [emoji:read].

    https://docs.slack.dev/reference/methods/emoji.list *)

val build_emoji_list_request : token:string -> string * (string * string) list * string

val parse_emoji_list_response :
  status:int -> body:string -> (custom_emoji list, error) result
(** Classifies an [emoji.list] response as {!parse_files_info_response} does. *)

val files_info :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  file_id:string ->
  unit ->
  (Slack_file_object.t, error) result
(** [files.info] for one file. An event in a Slack Connect channel names a
    file by ID only ([file_access]: [check_file_info]); this answers the rest.
    Needs [files:read]. *)

val build_files_info_request :
  token:string -> file_id:string -> string * (string * string) list * string

val parse_files_info_response :
  file_id:string -> status:int -> body:string -> (Slack_file_object.t, error) result
(** Classifies a [files.info] response as {!parse_users_info_response} does:
    non-2xx HTTP status is [Http_status], Slack's [ok=false] is [Slack_api].
    An answer for a different [file_id] is [Other]. *)

val users_info :
  ?authorize:(unit -> bool) ->
  ?wait:rate_limit_wait ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  user_id:string ->
  unit ->
  (user_info_ok, error) result
(** [users.info] for one Slack user id. [wait] defaults to [Wait_once]. Bounded by [timeout_sec] (default
    {!default_http_timeout_sec}) when [~clock] is supplied. A missing
    [users:read] scope surfaces as [Slack_api]. *)

(** What [bots.info] said about one bot. *)
type bots_info_ok = {
  app_id : string;  (** The Slack app the bot belongs to. *)
}

val bots_info :
  ?wait:rate_limit_wait ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  bot_id:string ->
  unit ->
  (bots_info_ok, error) result
(** [bots.info] for one bot id: the [app_id] of the Slack app the bot
    belongs to (RFC a-keeper-has-its-own-slack-app §3.3 step 2). Needs
    [users:read]. The bot's name is read from {!users_info}: Slack's reference
    does not say that [bot.name] is the name people see. *)

val parse_bots_info_response :
  status:int -> body:string -> (bots_info_ok, error) result
(** Non-2xx HTTP status is [Http_status]; 2xx Slack [ok=false] is
    [Slack_api]; [ok=true] without a non-empty [bot.app_id] is [Other]. *)

val build_users_info_request :
  token:string -> user_id:string -> string * (string * string) list * string
(** Pure request builder for [users.info], exposed for unit tests. *)

val parse_users_info_response :
  status:int -> body:string -> (user_info_ok, error) result
(** Classifies a [users.info] response. Non-2xx HTTP status is
    [Http_status]; 2xx Slack [ok=false] is [Slack_api]. *)

(** One user group of a workspace, as [usergroups.list] gives it. *)
type usergroup =
  { usergroup_id : string
  ; handle : string option  (** What a person types after [@]. *)
  ; group_name : string option  (** The group's display name. *)
  }

val usergroups_list :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  unit ->
  (usergroup list, error) result
(** [usergroups.list]: the workspace's user groups that are not disabled.
    Needs [usergroups:read]; without it Slack answers [missing_scope].

    https://docs.slack.dev/reference/methods/usergroups.list *)

val build_usergroups_list_request :
  token:string -> string * (string * string) list * string

val parse_usergroups_list_response :
  status:int -> body:string -> (usergroup list, error) result
(** Non-2xx HTTP status is [Http_status]; Slack's [ok=false] is [Slack_api].
    A group without an id is left out. *)

(** One message from [conversations.history] or [conversations.replies]. *)
type history_message = {
  ts : string;
  user_id : string option;   (** Absent when the author is an app/bot. *)
  team_id : string option;
  (** The writer's workspace when the message names one
      ({!Slack_writer_team.of_message}); [None] otherwise. *)
  bot_id : string option;    (** Present for app/bot authors. *)
  subtype : string option;   (** Present for message_changed, joins, … *)
  thread_ts : string option; (** Present when this is a thread reply. *)
  text : string;             (** Original wire text for codes and mentions. *)
  blocks : Slack_block_text.t;
  (** What Slack shows in place of [text] ({!Slack_block_text.shown}). *)
}

type 'message messages_page = {
  messages : 'message list;
  (** The order Slack returns, which the type does not enforce.
      [conversations.history] is newest first. Slack's [conversations.replies]
      example shows the thread root first and the replies oldest first. *)
  has_more : bool;
  next_cursor : string option;      (** [response_metadata.next_cursor]. *)
}

val build_conversations_history_request :
  token:string ->
  channel_id:string ->
  ?limit:int ->
  ?cursor:string ->
  unit ->
  string * (string * string) list * string
(** Pure request builder for [conversations.history], exposed for unit
    tests. *)

(** {1 conversations.replies}

    https://docs.slack.dev/reference/methods/conversations.replies — one thread
    in the shape of [conversations.history]. A bot token needs the history scope
    of the conversation kind ([channels:history], [groups:history],
    [im:history] or [mpim:history]). *)

type message_reaction = {
  reaction : string;  (** The emoji's name, without colons. *)
  count : int;  (** Everyone who added it. *)
  users : string list;
      (** Slack user IDs. Slack may leave some out, so [count] can be larger. *)
}

type thread_message = {
  message : history_message;
  files : Slack_file_object.t list;
      (** Empty when the message has none. Slack gives full objects here, in
          Slack Connect channels too. *)
  reactions : message_reaction list;
}

type conversations_replies_ok = thread_message messages_page
(** For replies, [has_more] reports whether [next_cursor] can be followed.
    A nonempty cursor takes precedence over the time-based flag. A response
    claiming more messages without a usable cursor is [Other]. *)

val build_conversations_replies_request :
  token:string ->
  channel_id:string ->
  thread_ts:string ->
  ?limit:int ->
  ?cursor:string ->
  unit ->
  string * (string * string) list * string
(** Pure request builder for [conversations.replies], exposed for unit
    tests. *)

val parse_conversations_replies_response :
  status:int -> body:string -> (conversations_replies_ok, error) result
(** Classifies a [conversations.replies] response. Non-2xx HTTP status is
    [Http_status]. A 2xx [ok=false] is [Slack_api] carrying Slack's own error
    code, such as [thread_not_found] or [not_in_channel]. A page without a
    boolean [ok], a message without [ts] or a continuation that is not a
    usable cursor is [Other]: Slack keys messages by [ts], so a missing one is
    a broken page, not a skippable entry. *)

val conversations_replies :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  thread_ts:string ->
  ?limit:int ->
  ?cursor:string ->
  unit ->
  (conversations_replies_ok, error) result
(** One page of [conversations.replies]. Pagination belongs to the caller,
    using [next_cursor]. *)

(** {1 A channel read for a Keeper}

    [conversations.history], read when a Keeper asks for a channel's
    recent messages: newest first, each message with its files and
    reactions as {!conversations_replies} gives them. Slack leaves a
    thread's replies out of the channel's history, except one also sent to
    the channel; a message whose [thread_ts] is its own [ts] opens a thread.
    The page continues only by [next_cursor], read strictly as a thread's
    is. *)

type channel_messages_ok = thread_message messages_page

val parse_channel_messages_response :
  status:int -> body:string -> (channel_messages_ok, error) result

val channel_messages :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  ?limit:int ->
  ?cursor:string ->
  unit ->
  (channel_messages_ok, error) result
(** One page of a channel's messages. Pagination belongs to the caller,
    using [next_cursor]. Needs the history scope of the conversation kind,
    as {!conversations_replies} does. *)

val build_thread_message_request :
  token:string ->
  channel_id:string ->
  ts:string ->
  string * (string * string) list * string
(** Pure request builder for {!thread_message_at}. *)

val thread_message_at :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  ts:string ->
  unit ->
  (conversations_replies_ok, error) result
(** The message [ts], whether it starts a thread, sits in one, or has none.
    Slack may give the thread's root beside it. *)

(** {1 reactions.add}

    https://docs.slack.dev/reference/methods/reactions.add — the bot token
    needs [reactions:write]. *)

type reaction_name
(** The [name] argument: an emoji name such as [thumbsup], with an optional
    skin-tone suffix such as [thumbsup::skin-tone-2]. *)

val reaction_name_of_string : string -> (reaction_name, string) result
(** Takes the documented name, or the [:name:] form a Slack message shows, and
    keeps the name between the colons. Refuses an empty name, one that still
    starts or ends with a colon, and one with whitespace. Whether a name exists is Slack's call: it answers
    [invalid_name]. *)

val reaction_name_to_string : reaction_name -> string

type reaction_outcome =
  | Reaction_added
  | Reaction_already_present
      (** Slack answered [already_reacted]: the bot's reaction is already
          on the message. *)

type add_reaction_error =
  | Rate_limited of { retry_after_sec : float option }
      (** HTTP 429 or [ratelimited]; [retry_after_sec] is the [Retry-After]
          header Slack sends with it. Nothing was applied. *)
  | Server_error of { error : string }
      (** [fatal_error] or [internal_error]: Slack says the call may have been
          partly applied. *)
  | Rejected of { error : string; messages : string list }
      (** Any other [ok=false] code, with Slack's sentences. Nothing was
          applied. *)
  | Transport of error
      (** No Slack verdict: the request failed, the status was not 2xx, or
          the body was not Slack's JSON. *)

val pp_add_reaction_error : Format.formatter -> add_reaction_error -> unit
(** One line, the code only: log lines read this. *)

val add_reaction_error_reason : add_reaction_error -> string
(** What the Keeper reads: {!pp_add_reaction_error}, and for [Rejected] each
    of Slack's sentences on its own line under it. *)

val add_reaction :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  timestamp:string ->
  name:reaction_name ->
  unit ->
  (reaction_outcome, add_reaction_error) result
(** [reactions.add] on the message [timestamp] (its [ts]) in [channel_id].
    A rate limit is waited out once as {!send} does with [Wait_once]. *)

val build_add_reaction_request :
  token:string ->
  channel_id:string ->
  timestamp:string ->
  name:reaction_name ->
  string * (string * string) list * string
(** Pure request builder for [reactions.add], exposed for unit tests. *)

val parse_add_reaction_response :
  Masc_http_client.response -> (reaction_outcome, add_reaction_error) result
(** Classifies a [reactions.add] response, reading [Retry-After] from its
    headers. *)

type removal_outcome =
  | Reaction_removed
  | Reaction_already_absent
      (** Slack answered [no_reaction]: the message did not carry it. *)

val remove_reaction :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  timestamp:string ->
  name:reaction_name ->
  unit ->
  (removal_outcome, add_reaction_error) result
(** [reactions.remove] of this app's reaction [name] on the message
    [timestamp] in [channel_id]. It refuses the way {!add_reaction} does and
    waits out a rate limit the same way. *)

val build_remove_reaction_request :
  token:string ->
  channel_id:string ->
  timestamp:string ->
  name:reaction_name ->
  string * (string * string) list * string
(** Pure request builder for [reactions.remove], exposed for unit tests. *)

val parse_remove_reaction_response :
  Masc_http_client.response -> (removal_outcome, add_reaction_error) result
(** Classifies a [reactions.remove] response, reading [Retry-After] from its
    headers. *)

(** {1 Channels the bot is in ([users.conversations])} *)

type conversation_type =
  | Public_channel  (** Needs [channels:read]. *)
  | Private_channel  (** Needs [groups:read]. *)

type users_conversations_ok = {
  channels : conversation_info_ok list;
      (** Conversations with IDs. The DM flags and the optional display
          name are independent, as in [conversations.info]. *)
  next_cursor : string option;  (** [None] on the last page. *)
}

val build_users_conversations_request :
  token:string ->
  types:conversation_type ->
  cursor:string option ->
  string * (string * string) list * string
(** Pure request builder for [users.conversations], exposed for unit tests. *)

val parse_users_conversations_response :
  status:int -> body:string -> (users_conversations_ok, error) result
(** Pure response reader for [users.conversations], exposed for unit tests. *)

val users_conversations :
  ?clock:_ Eio.Time.clock ->
  ?timeout_sec:float ->
  token:string ->
  types:conversation_type ->
  cursor:string option ->
  unit ->
  (users_conversations_ok, error) result
(** One page of the non-archived channels of one type that the bot is in.
    A token without that type's read scope gets [missing_scope] as a typed
    {!Slack_api} error. A rate limit is waited out once as {!send} does
    with [Wait_once]; a 429 that stays is an {!Http_status}. *)

(** {1 Members of one conversation ([conversations.members])} *)

type conversations_members_ok = {
  members : string list;  (** User ids of the members on the page. *)
  next_cursor : string option;  (** [None] on the last page. *)
}

val build_conversations_members_request :
  token:string ->
  channel_id:string ->
  cursor:string option ->
  string * (string * string) list * string
(** Pure request builder for [conversations.members], exposed for unit
    tests. Asks for 200 members a page. *)

val parse_conversations_members_response :
  status:int -> body:string -> (conversations_members_ok, error) result
(** Pure response reader for [conversations.members], exposed for unit
    tests. [ok=true] without a list of string [members] is [Other]. *)

val conversations_members :
  authorize:(unit -> bool) ->
  ?clock:_ Eio.Time.clock ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  cursor:string option ->
  unit ->
  (conversations_members_ok, error) result
(** One page of a conversation's member user ids. Check [authorize] before
    each attempt, including after a wait, and before returning the page.
    A token without the
    conversation kind's read scope gets [missing_scope] as a typed
    {!Slack_api} error. A rate limit is waited out once as {!send} does
    with [Wait_once]. *)

(** {1 Private file download ([files:read])}

    Strict SSRF guard: only HTTPS URLs on [slack.com] or [*.slack.com]
    (such as [files.slack.com]) are admitted, on default port 443, with no
    userinfo, fragment, whitespace, or backslash. Redirect hops are followed
    explicitly (Piaf does not follow redirects automatically) and every
    [Location] target is validated through the same guard before sending
    [Authorization: Bearer]. *)

type downloaded_file = {
  bytes : string;
  content_type : string option;
}

val validate_slack_file_url : string -> (string, string) result
(** Strict SSRF guard for Slack file download and external upload URLs.
    Accepts only HTTPS URLs targeting [slack.com] or a valid subdomain of
    [slack.com] on port 443 with a non-empty path and no userinfo, fragment,
    whitespace, control characters, or backslashes. *)

val resolve_redirect_url :
  base_url:string -> location:string -> (string, string) result
(** Resolve a redirect [Location] header against [base_url] and validate the
    resulting target with {!validate_slack_file_url}. Refuses any non-Slack or
    non-HTTPS target so bearer credentials never leave Slack's domain. *)

val download_private_file :
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  url:string ->
  max_bytes:int ->
  unit ->
  (downloaded_file, error) result
(** Download a Slack private file ([url_private_download] / [url_private])
    authenticated with [token], enforcing {!validate_slack_file_url} on the
    initial URL and every redirect hop and bounding received bytes to
    [max_bytes]. *)

(** {1 External 3-step file upload ([files:write])}

    Slack's official 3-step upload flow:
    1. [POST https://slack.com/api/files.getUploadURLExternal]
    2. Binary [POST] raw bytes to the returned HTTPS Slack [upload_url]
    3. [POST https://slack.com/api/files.completeUploadExternal] *)

val max_files_per_upload : int
(** MASC's per-request bound. A reply may contain several such batches. *)

type upload_url_ok = {
  upload_url : string;
  file_id : string;
}

type upload_file_spec = {
  filename : string;
  title : string option;
  content_type : string;
  bytes : string;
}

type completed_file_ref = {
  file_id : string;
  title : string option;
}

(** What the message that shares the files carries. Slack drops [blocks]
    when [initial_comment] is also given, so a message is one or the other.
    [Comment] goes as [initial_comment]; a blank one sends none.
    [Blocks (first, rest)] is at least one block. They go as one JSON string
    in [blocks], beside [files] as an array, as the JSON request example of
    files.completeUploadExternal shows. The message has no text of its own:
    what it says, mentions included, has to be a block. *)
type upload_message =
  | Comment of string
  | Blocks of Yojson.Safe.t * Yojson.Safe.t list

val build_get_upload_url_request :
  token:string ->
  filename:string ->
  length:int ->
  string * (string * string) list * string
(** Pure form-encoded request builder for [files.getUploadURLExternal]. *)

val parse_get_upload_url_response :
  status:int -> body:string -> (upload_url_ok, error) result
(** Classifies a [files.getUploadURLExternal] response and validates
    [upload_url] through {!validate_slack_file_url}. *)

val build_upload_binary_request :
  upload_url:string ->
  ?content_type:string ->
  bytes:string ->
  unit ->
  (string * (string * string) list * string, error) result
(** Pure binary POST builder for step 2. Validates [upload_url] through
    {!validate_slack_file_url} and omits [Authorization] because Slack's
    presigned upload URL carries its own capability token. *)

val build_complete_upload_request :
  token:string ->
  files:completed_file_ref list ->
  channel_id:string ->
  ?thread_ts:string ->
  ?message:upload_message ->
  unit ->
  string * (string * string) list * string
(** Pure JSON request builder for [files.completeUploadExternal]. *)

val parse_complete_upload_response :
  files:completed_file_ref list ->
  status:int -> body:string -> (string list, error) result
(** Require precisely one confirmation for every submitted file. Return
    the IDs in request order, even if Slack replies in another order. *)

type upload_failure = Staging_failed of error | Sharing_failed of error
(** Slack discards staged bytes without a completion call. Only a failure
    during completion can leave uncertainty about delivery to the channel. *)

val upload_groups :
  upload_file_spec list -> (upload_file_spec, error) Connector_laws.upload_group list
(** The same preflight as {!upload_files}. Retain order, account for every
    candidate, and isolate invalid files from adjacent batches. *)

val upload_files :
  ?on_sharing:(post_state -> unit) ->
  ?authorize:(unit -> bool) ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  ?thread_ts:string ->
  ?message:upload_message ->
  files:upload_file_spec list ->
  unit ->
  (string list, upload_failure) result
(** Execute Slack's 3-step upload flow for one or more files and share them
    into [channel_id] (and optional [thread_ts]) in one
    [files.completeUploadExternal] call, with [message] as the text or the
    blocks of the message that shares them. [on_sharing] observes only
    the completion POST, including its retry, with the [on_post] contract
    of {!resend_after_rate_limit}. *)

module For_testing : sig
  val run_upload :
    channel_id:string -> files:upload_file_spec list ->
    reserve:(upload_file_spec -> (upload_url_ok, error) result) ->
    transfer:(upload_url:string -> upload_file_spec -> (unit, error) result) ->
    complete:(completed_file_ref list -> (string list, error) result) ->
    (string list, upload_failure) result
end

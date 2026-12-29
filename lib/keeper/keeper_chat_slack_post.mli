(** The calls that post, edit and delete a message or set a session's status, and what a refusal tells the Keeper. *)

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
    The caller has masked [content], as it has the blocks: a person decides on
    it, and the mask of an ordinary message hides what runs behind a header.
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
    visible blocks assembled by the caller, on a first line for those that
    [content] does not call itself. The escaped fallback can use up
    to 40,000 characters, including the mentions. A [<@ID>] written in [content]
    stays a mention in the fallback when [ID] is in [mentionable] (nobody by
    default). Strict [<!subteam^S...>] tokens stay intact in [content] only
    when [allow_subteam] is [true] ([false] by default) and, on an approved
    post, the group belongs to [mention_user_ids]. If the message
    includes a chart, its accessible description can contain literal ids.
    In that case the fallback escapes all inline mentions. Explicit recipients
    and mentions in authored Markdown blocks are unaffected. Logs errors via
    [Log.Keeper.warn]. [Some ts] identifies the posted message. [None]
    means Slack accepted the message without returning its timestamp. *)

val build_session_status_body : channel:string -> thread_ts:string -> ?title:string -> status:Slack_chat_stream.session_status -> unit -> string

val error_of_stream : Slack_chat_stream.error -> Slack_rest_client.error

val set_session_status : ?authorize:(unit -> bool) -> ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> ?timeout_sec:float -> ?title:string -> token:string -> channel:string -> thread_ts:string -> status:Slack_chat_stream.session_status -> unit -> (unit, Slack_rest_client.error) result

val merge_mentionable : String.t list -> String.t list -> String.t list

val build_message_body : ?thread_ts:string -> ?allow_subteam:bool -> ?mention_user_ids:String.t list -> ?mentionable:String.t list -> channel:String.t -> content:string -> blocks:Yojson.Safe.t list -> unit -> string

val send_message : on_post:(Slack_rest_client.post_state -> unit) -> ?authorize:(unit -> bool) -> ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> ?timeout_sec:float -> ?thread_ts:string -> token:string -> channel:String.t -> content:string -> unit -> (unit, Slack_rest_client.error) result

val edit_message_with_blocks : ?authorize:(unit -> bool) -> ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> ?timeout_sec:float -> token:string -> channel:string -> ts:string -> content:string -> blocks:Yojson.Safe.t list -> unit -> (unit, Slack_rest_client.error) result

val delete_message : ?authorize:(unit -> bool) -> ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> ?timeout_sec:float -> token:string -> channel:string -> message_id:string -> unit -> (unit, Slack_rest_client.error) result

val make_initial_title_status_sender : ?initial_session_title:'a -> send:(?title:'a -> status:session_status -> unit -> 'b) -> unit -> status:session_status -> 'b

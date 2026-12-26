(** Discord_rest_client — outbound Discord REST API client.

    Primary functions: post a message to a channel and trigger the
    channel typing indicator. Threads, DMs, and
    guild text channels are all addressed by the same snowflake
    [channel_id], so no per-surface dispatch is needed.

    Delegates the wire-level work to {!Masc_http_client.post_sync}
    (the repo-wide piaf-backed pool). Must be called inside an Eio
    context (the pool's transport relies on Eio fibers).

    See: lib/masc_http_client/masc_http_client.mli *)

val message_content_limit : int
(** Discord text-message content limit, in Unicode scalar units.
    Messages longer than this must be split into multiple payloads. *)

val max_files_per_message : int
(** Most files one Discord message carries. Discord refuses more with JSON
    error 30015, "Maximum number of attachments in a message reached (10)". *)

val max_message_request_bytes : int
(** Discord's 25 MiB Create Message limit covers the entire encoded body,
    including JSON, multipart framing and all files.
    @see <https://docs.discord.com/developers/resources/message#create-message> Create Message *)

val chunks : string -> limit:int -> string Seq.t
(** Split by Unicode scalars without copying suffixes. Iterate once.
    Empty text produces no chunks. A nonpositive limit leaves nonempty
    input whole, as in {!split_at_codepoint}. *)

val split_at_codepoint : string -> limit:int -> string * string
(** [split_at_codepoint s ~limit] returns [(head, tail)] where [head] is
    a valid-UTF-8 prefix of [s] of at most [limit] Unicode scalar values
    and [tail] is the remainder ([""] when [s] fits). Splitting on
    codepoint boundaries (not bytes) keeps each piece valid UTF-8 so
    Discord does not reject it with a 400. *)

val truncate_to_limit : string -> string
(** Truncate to {!message_content_limit} Unicode scalar values on a
    codepoint boundary (valid UTF-8). Used for PATCH edits. *)

(** Typed error from Discord REST. Response bodies never cross this
    boundary; failures retain only request correlation, status/code,
    reason, and body byte count. *)
type denial = Withdrawn | Unverifiable
type authorization = unit -> (unit, denial) result

type error =
  | Request_refused of string
    (** The request was invalid or too large before any transport attempt. *)
  | Delivery_withdrawn
    (** A confirmed change to the route or grant prevented this write. *)
  | Delivery_unverified
    (** The required evidence could not be read. No request was attempted.
        Private diagnostic details stay with the component that read it. *)
  | Network of string
    (** Transport-level failure (DNS, TLS, timeout, body cap). *)
  | Http_status of { request_id : string; code : int; body_bytes : int }
    (** Non-2xx HTTP status whose body did not parse as a Discord
        error envelope. *)
  | Discord_api of { request_id : string; http_status : int; code : int }
    (** Non-2xx HTTP status carrying a Discord error envelope. [http_status]
        preserves authentication/authorization classification even when the
        Discord payload's own [code] is zero or unrelated. *)
  | Rate_limited of { request_id : string; retry_after_sec : float }
    (** A 429 carrying Discord's [retry_after]; the request was not applied. *)
  | Other of { request_id : string; reason : string; body_bytes : int }
    (** A response whose body or shape was not usable. *)

val api_base : string
val user_agent : string

type snowflake
(** A positive unsigned 64-bit Discord ID in canonical decimal form. *)

val snowflake_of_string : string -> (snowflake, string) result
val snowflake_to_string : snowflake -> string

val is_canonical_snowflake : string -> bool
(** Uses the same validation as {!snowflake_of_string}. *)

type reaction_emoji
(** What Create Reaction names: one Unicode emoji, or a server emoji as
    [name:id]. *)

val reaction_emoji_of_string : string -> (reaction_emoji, string) result
(** Also accepts the [<:name:id>] and [<a:name:id>] forms a message carries a
    server emoji in. Whether Discord knows a Unicode emoji is Discord's answer
    (JSON error 10014). *)

val reaction_emoji_to_string : reaction_emoji -> string
(** The Unicode emoji, or [name:id]. {!reaction_emoji_of_string} returns the
    same value for it. *)

type nonce
(** Validated Create Message nonce: 1 to 25 visible ASCII characters
    (Discord: "up to 25 characters"). *)

val nonce_of_string : string -> (nonce, string) result
val nonce_to_string : nonce -> string

val fresh_nonce : unit -> nonce
(** A random nonce (24 hex characters) from the process cryptographic
    random source. *)

val nonce_of_key : string -> nonce
(** The same nonce for the same key, in any process: 24 hex characters of the
    key's hash. *)

val pp_error : Format.formatter -> error -> unit

val rejected_before_effect : error -> bool
(** [true] for a locally refused or withdrawn write, a 429 or any other 4xx except 408. A transport failure, a 408 or a 5xx leaves the
    outcome unknown. *)

val permission : bool -> (unit, denial) result
(** A definite change of recipient or token is a withdrawal. Failed
    evidence reads return [Error Unverifiable] instead. Neither sends. *)

val post_status : (string, error) result -> string Connector_laws.upload_status
(** Only a confirmed message can supply the group's reference. *)

val if_authorized :
  authorize:authorization -> (unit -> ('a, error) result) -> ('a, error) result
(** Recheck the live destination immediately before a transport request. *)

type rate_limit_wait =
  | Deliver_reply  (** Honor the full provider delay for a terminal write. *)
  | Best_effort    (** Decline a pause longer than one request timeout. *)

val wait_after_limit :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?sleep:(float -> unit) ->
  rate_limit_wait -> float -> bool
(** Wait for a fresh or outstanding Retry-After. Returns [false] if the
    policy declines the wait, the duration is invalid, or neither [sleep]
    nor [clock] is available. [sleep] overrides the clock for tests. *)

val with_rate_limit_wait :
  ?authorize:authorization ->
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?sleep:(float -> unit) ->
  ?wait:rate_limit_wait ->
  (unit -> ('a, error) result) ->
  ('a, error) result
(** When Discord answers {!Rate_limited}, retry once after {!wait_after_limit}
    succeeds. The default is [Best_effort]. [authorize] is evaluated before
    each attempt, including after a wait. *)

val send_message :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  content:string ->
  ?reply_to_message_id:string ->
  ?allowed_user_mentions:string list ->
  ?nonce:nonce ->
  unit ->
  (string, error) result
(** [send_message ~token ~channel_id ~content ?reply_to_message_id ()]
    posts to [POST /api/v10/channels/{channel_id}/messages].
    When [reply_to_message_id] is provided, the message is sent as
    a reply (Discord threads the conversation). [allowed_user_mentions]
    contains the only user snowflakes Discord may notify; when omitted or
    empty, user, role, and everyone mentions are all suppressed. Returns the
    created message id on [Ok].

    With [nonce] the request also carries [enforce_nonce = true]. When this
    bot created a message with the same nonce "in the past few minutes",
    Discord answers with that message and creates no new one. Repeating a
    request whose outcome is unknown with the same nonce therefore returns
    the message the first request created, if it did, holding the first
    request's content. Discord states neither the window's exact length nor
    the HTTP status of that answer; this client reads it like any 2xx.

    Works for guild text channels, DM channels, and threads.

    @raise nothing — failures are surfaced as typed {!error}. *)

val post_question :
  authorize:authorization ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  token:string -> channel_id:string -> ?reply_to_message_id:string ->
  Discord_question.t -> (string, error) result

val settle_question :
  authorize:authorization ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> token:string ->
  channel_id:string -> message_id:string -> body:string -> notice:string ->
  (unit, error) result

val edit_message :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  message_id:string ->
  content:string ->
  unit ->
  (unit, error) result
(** [edit_message ~token ~channel_id ~message_id ~content ()] patches
    [PATCH /api/v10/channels/{channel_id}/messages/{message_id}].
    Used for streaming message display — the message content is updated
    in-place on Discord. Content exceeding {!message_content_limit} is
    silently truncated to the first 2000 Unicode scalar values on a
    codepoint boundary (see {!truncate_to_limit}).

    @raise nothing — failures are surfaced as typed {!error}. *)

val delete_message :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  message_id:string ->
  unit ->
  (unit, error) result
(** [delete_message ~token ~channel_id ~message_id ()] sends
    [DELETE /api/v10/channels/{channel_id}/messages/{message_id}]. Discord
    answers 204 on success. Deleting a message the bot did not author in a
    guild channel needs MANAGE_MESSAGES; the bot's own message needs no extra
    permission. A keeper reply removes its own streaming draft with this.

    @raise nothing — failures are surfaced as typed {!error}. *)

type thread_name

val thread_name_of_string : string -> (thread_name, string) result
(** A thread name: 1 to 100 characters of non-blank UTF-8 text without
    control characters, so it reads as one line. *)

val thread_name_to_string : thread_name -> string

val build_start_thread_request :
  token:string ->
  channel_id:snowflake ->
  message_id:snowflake ->
  name:thread_name ->
  unit ->
  string * (string * string) list * string
(** URL, headers and body of
    [POST /channels/{channel_id}/messages/{message_id}/threads]. *)

val parse_thread_response :
  ?request_id:string -> status:int -> body:string -> unit -> (snowflake, error) result
(** The id of the thread channel a start-thread response describes. *)

val start_thread_from_message :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:snowflake ->
  message_id:snowflake ->
  name:thread_name ->
  unit ->
  (snowflake, error) result
(** Starts a thread from the message and returns its channel id. Discord gives
    a thread the id of the message it started from, and a message starts at
    most one thread. *)

val build_create_reaction_request :
  token:string ->
  channel_id:snowflake ->
  message_id:snowflake ->
  emoji:reaction_emoji ->
  unit ->
  string * (string * string) list * string
(** URL, headers and body of
    [PUT /channels/{channel_id}/messages/{message_id}/reactions/{emoji}/@me],
    with the emoji percent-encoded into one path segment. *)

val create_reaction :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:snowflake ->
  message_id:snowflake ->
  emoji:reaction_emoji ->
  unit ->
  (unit, error) result
(** Add the bot's reaction to a message. Discord answers 204. It needs
    [READ_MESSAGE_HISTORY], and [ADD_REACTIONS] when nobody has used the emoji
    on that message yet. *)

val trigger_typing :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  unit ->
  (unit, error) result
(** [trigger_typing ~token ~channel_id ()] posts to
    [POST /api/v10/channels/{channel_id}/typing]. Discord expires the
    typing indicator after 10 seconds, so callers handling long-running
    work should refresh it periodically until the final message is sent.

    @raise nothing — failures are surfaced as typed {!error}. *)

(** {1 Read-only Discord resources} *)

val get_current_user :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string -> unit -> (Yojson.Safe.t, error) result
(** Read the authenticated bot's own user object, without opening a gateway. *)

val get_channel :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:snowflake ->
  unit ->
  (Yojson.Safe.t, error) result
(** Fetch the Discord channel object for [channel_id]. *)

val get_guild :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  guild_id:snowflake ->
  unit ->
  (Yojson.Safe.t, error) result
(** Fetch the Discord guild object for [guild_id]. *)

val get_guild_channels :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  guild_id:snowflake ->
  unit ->
  (Yojson.Safe.t, error) result
(** List all guild channels visible to the bot. Threads are not included. *)

val get_guild_emojis :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  guild_id:snowflake ->
  unit ->
  (Yojson.Safe.t, error) result
(** List the guild's custom emojis. *)

val get_guild_roles :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  guild_id:snowflake ->
  unit ->
  (Yojson.Safe.t, error) result
(** List the guild's roles. *)

val get_message :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:snowflake ->
  message_id:snowflake ->
  unit -> (Yojson.Safe.t, error) result
(** Read the exact message and refresh its signed attachment URLs. *)

val get_channel_messages :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:snowflake ->
  ?limit:int ->
  ?before:snowflake ->
  ?after:snowflake ->
  unit ->
  (Yojson.Safe.t, error) result
(** Fetch channel messages, newest first. [before] and [after] are mutually
    exclusive at the Discord API boundary. *)

val get_guild_members :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  guild_id:snowflake ->
  ?query:string ->
  ?limit:int ->
  ?after:snowflake ->
  unit ->
  (Yojson.Safe.t, error) result
(** List or search members of [guild_id]. A non-empty [query] uses Discord's
    guild-member search endpoint; without it, the paged member-list endpoint
    is used. *)

val get_guild_member :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  guild_id:snowflake ->
  user_id:snowflake ->
  unit ->
  (Yojson.Safe.t, error) result
(** Fetch one guild member, retaining the user's guild nickname and roles. *)

(** {1 Embed support} *)

type embed =
  { title : string
  ; description : string option
  ; url : string option
  ; color : int
  ; image : string option
  ; fields : (string * string * bool) list
  }
(** Simplified Discord embed. [color] is decimal RGB (0xRRGGBB).
    [fields] are (name, value, inline) tuples. [url] is the embed link;
    [image] is the URL of an image to display. *)

val embed_to_json : embed -> Yojson.Safe.t
(** Convert an embed to its JSON representation. Exposed for testing. *)

val embed_title_limit : int
val embed_description_limit : int
val fit_embed_text : limit:int -> string -> string
(** Count scalar values and reserve one for an ellipsis on truncation. *)

val validate_embeds : embed list -> (unit, string) result
(** Individual field limits, number of embeds and shared character limit
    from https://docs.discord.com/developers/resources/message#embed-limits. *)

val color_blue : int
val color_green : int
(** Predefined embed colors: blue=running, green=success, red=error. *)

val link_embed :
  url:string ->
  title:string ->
  description:string option ->
  image:string option ->
  embed
(** Build a link-preview embed with optional description and thumbnail. *)

val image_embed : url:string -> caption:string option -> embed
(** Build an image embed with optional caption as the description. *)

val send_embed_message :
  ?clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  content:string ->
  ?reply_to_message_id:string ->
  ?embeds:embed list ->
  unit ->
  (string, error) result
(** [send_embed_message] posts a message with optional embeds.
    Returns the created message id on [Ok]. *)

(** [edit_embed_message] patches a message with updated content/embeds. *)

(** {1 File upload} *)

type upload
(** One file for a Create Message request: name, media type, optional alt
    text and bytes, each already checked for the multipart wire. *)

val upload_description_limit : int
(** Maximum length of a file description in characters. *)

val upload :
  filename:string ->
  media_type:string ->
  ?description:string ->
  string ->
  (upload, string) result
(** [upload ~filename ~media_type ?description bytes] checks one file.
    [Error] when [filename] is empty, not UTF-8, or holds a quote, backslash,
    slash, CR, LF or NUL (it travels in a quoted Content-Disposition
    parameter); when [media_type] is not an RFC 6838 [type/subtype]; or when
    [description] (the alt text) is not UTF-8 or exceeds Discord's 1024
    characters. [bytes] travel unchanged; an empty file is allowed. *)

val upload_filename : upload -> string
val upload_media_type : upload -> string
val upload_byte_size : upload -> int

type upload_metadata

val upload_metadata :
  filename:string -> media_type:string -> ?description:string ->
  int -> (upload_metadata, string) result
(** The same wire fields as {!upload}, with a nonnegative byte count in
    place of file contents. *)

val metadata_of_upload : upload -> upload_metadata
(** The exact metadata and byte count of a rendered upload. *)

val preflight_document :
  channel_id:string -> ?reply_to_message_id:string ->
  uploads:(string * upload_metadata) list ->
  Discord_document.t -> (unit, string) result
(** Check the destination, media placement and exact encoded size, including
    the nonce and multipart framing, without reading file contents or
    consuming random bytes. *)

type document
(** One validated Discord Create Message request. No token is
    captured. Repeated attempts reuse its destination, encoded body, nonce
    and multipart boundary. *)

val prepare_document :
  channel_id:string -> ?reply_to_message_id:string ->
  uploads:(string * upload) list ->
  Discord_document.t -> (document, string) result
(** Check the destination, allowed mentions, ordered uploads and exact
    encoded size against {!max_message_request_bytes} before assembling
    the multipart body. No HTTP request is made. *)

val post_document :
  ?on_post:(string Connector_laws.upload_status -> unit) ->
  authorize:authorization -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  token:string -> document -> (string, error) result
(** One JSON or multipart POST. [on_post] tracks the current request
    after authorization and after each response, including a 429 before
    the retry wait. It must not yield. The same request may be retried after an
    explicit rate-limit response, subject to fresh authorization.
    Each attempt uses {!document_timeout_sec}. *)

val preflight_files :
  ?content:string -> ?reply_to_message_id:string ->
  ?allowed_user_mentions:string list -> files:upload_metadata * upload_metadata list ->
  unit -> (unit, string) result
(** Validate the final file-bearing part from metadata, including UTF-8
    content, framing and the encoded nonce size. No random bytes are
    consumed and no body is assembled. *)

val prepare_files :
  channel_id:string -> ?content:string -> ?reply_to_message_id:string ->
  ?allowed_user_mentions:string list -> ?nonce:nonce ->
  files:upload * upload list -> unit -> (document, string) result
(** Assemble one upload before sending its preceding text. *)

val post_prepared_files :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> ?timeout_sec:float ->
  token:string -> document -> (string, error) result
(** One attempt. The caller controls authorization and pacing, including
    reuse of the prepared body on a 429. *)

val send_files :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  ?content:string ->
  ?reply_to_message_id:string ->
  ?allowed_user_mentions:string list ->
  ?nonce:nonce ->
  files:upload * upload list ->
  unit ->
  (string, error) result
(** [send_files ~clock ~token ~channel_id ~files ()] posts one message carrying
    [files] as attachments: [POST /api/v10/channels/{channel_id}/messages]
    as [multipart/form-data], a [payload_json] part and one [files[n]] part
    per file in order (Discord "Uploading Files"). [content] is sent as given;
    callers keep it within {!message_content_limit}. [allowed_user_mentions]
    has the same meaning as for {!send_message}: the only user snowflakes
    Discord may notify, all mentions suppressed when empty. A reply does not
    ping the original author.

    Discord enforces the per-file size limit, which depends on the server's
    boost tier, and answers an oversized file with a typed {!error}; this
    client does not guess the limit. [timeout_sec] overrides
    [discord_files.upload_timeout_sec] for this one request.

    Returns the created message id on [Ok]. *)

type voice_clip
(** One Discord voice message: an Ogg stream, its length and its waveform. *)

val voice_waveform_max_points : int
(** Most waveform points a voice message carries, one byte each. *)

val voice_clip :
  duration_secs:float -> waveform:string -> string -> (voice_clip, string) result
(** [voice_clip ~duration_secs ~waveform ogg]. [Error] unless
    [duration_secs] is finite and positive, [waveform] has 1 to
    {!voice_waveform_max_points} bytes, and [ogg] begins with the Ogg capture
    pattern ["OggS"]. Discord's clients send mono 48 kHz Opus at 32 kbps;
    the bytes are not decoded here. *)

val voice_clip_upload : voice_clip -> upload
(** The file a voice message sends: its Ogg stream under Discord's voice
    message file name and media type. *)

val preflight_voice_message :
  ?reply_to_message_id:string -> voice_clip -> (unit, string) result
(** Size a transcoded voice message including its waveform, without
    copying the audio into a second buffer. *)

val prepare_voice_message :
  channel_id:string -> ?reply_to_message_id:string -> voice_clip -> (document, string) result
(** Assemble the stand-alone voice message before sending its caption. *)

val send_voice_message :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  ?timeout_sec:float ->
  token:string ->
  channel_id:string ->
  ?reply_to_message_id:string ->
  clip:voice_clip ->
  unit ->
  (string, error) result
(** Posts [clip] as a voice message: the [IS_VOICE_MESSAGE] flag and one
    [audio/ogg] file whose attachment entry carries [duration_secs] and the
    base64 [waveform]. A voice message has no content and cannot be edited
    afterwards; text that goes with it is a separate message. Returns the
    created message id on [Ok]. *)

(** {1 Internal — exposed for unit testing}

    These functions decompose [send_message] so request shape and
    response classification can be tested without a real HTTP round
    trip. They are not part of the connector's stable API; callers
    should reach for {!send_message}. *)

val build_request :
  token:string ->
  channel_id:snowflake ->
  content:string ->
  ?reply_to_message_id:snowflake ->
  ?allowed_user_mentions:snowflake list ->
  ?nonce:nonce ->
  unit ->
  string * (string * string) list * string
(** [(url, headers, body) = build_request ~token ~channel_id ~content
    ?reply_to_message_id ()]. Headers include Authorization (Bot scheme),
    Content-Type and the required User-Agent. The body includes a fail-closed
    [allowed_mentions] object. With [reply_to_message_id] it also requires
    the original message to exist and suppresses the automatic author
    mention. When [nonce] is
    provided, the body includes [nonce] and [enforce_nonce = true]. *)

val build_typing_request :
  token:string ->
  channel_id:snowflake ->
  unit ->
  string * (string * string) list * string
(** [(url, headers, body) = build_typing_request ~token ~channel_id ()].
    The body is empty; headers include Authorization and User-Agent. *)

val build_channel_request :
  token:string ->
  channel_id:snowflake ->
  unit ->
  string * (string * string) list * string

val build_guild_request :
  token:string ->
  guild_id:snowflake ->
  unit ->
  string * (string * string) list * string

val build_guild_channels_request :
  token:string ->
  guild_id:snowflake ->
  unit ->
  string * (string * string) list * string

val build_guild_emojis_request :
  token:string ->
  guild_id:snowflake ->
  unit ->
  string * (string * string) list * string

val build_guild_roles_request :
  token:string ->
  guild_id:snowflake ->
  unit ->
  string * (string * string) list * string

val build_channel_messages_request :
  token:string ->
  channel_id:snowflake ->
  ?limit:int ->
  ?before:snowflake ->
  ?after:snowflake ->
  unit ->
  string * (string * string) list * string

val build_guild_members_request :
  token:string ->
  guild_id:snowflake ->
  ?query:string ->
  ?limit:int ->
  ?after:snowflake ->
  unit ->
  string * (string * string) list * string

val build_guild_member_request :
  token:string ->
  guild_id:snowflake ->
  user_id:snowflake ->
  unit ->
  string * (string * string) list * string

val build_edit_request :
  token:string ->
  channel_id:snowflake ->
  message_id:snowflake ->
  content:string ->
  unit ->
  string * (string * string) list * string
(** [(url, headers, body) = build_edit_request ~token ~channel_id
    ~message_id ~content ()].  Content exceeding {!message_content_limit}
    is silently truncated. *)

val build_delete_request :
  token:string ->
  channel_id:snowflake ->
  message_id:snowflake ->
  unit ->
  string * (string * string) list
(** [(url, headers) = build_delete_request ~token ~channel_id ~message_id ()].
    The request has no body; headers include Authorization and User-Agent. *)

val build_embed_request :
  token:string ->
  channel_id:snowflake ->
  content:string ->
  ?reply_to_message_id:snowflake ->
  ?embeds:embed list ->
  unit ->
  string * (string * string) list * string
(** Embed variant of {!build_request}. Body contains [embeds] array
    when embeds are provided. Exposed for unit testing. *)

type boundary
(** A multipart boundary: 1 to 70 letters, digits and ["-"] (RFC 2046). *)

val boundary_of_string : string -> (boundary, string) result

type upload_build_error =
  | Boundary_in_payload
    (** The boundary's delimiter ["--" ^ boundary] occurs inside the JSON
        payload or a file, where it would end the part early. *)

val document_timeout_sec : ?timeout_sec:float -> document -> (float, error) result
(** Positive finite per-attempt deadline. Multipart documents use the
    runtime file upload timeout, JSON uses the HTTP request timeout. *)

val build_document_request :
  token:string -> document -> string * (string * string) list * string
(** Render a prepared request with the current token. *)

val build_upload_request :
  token:string ->
  channel_id:snowflake ->
  boundary:boundary ->
  ?content:string ->
  ?reply_to_message_id:snowflake ->
  ?allowed_user_mentions:snowflake list ->
  ?nonce:nonce ->
  files:upload * upload list ->
  unit ->
  (string * (string * string) list * string, upload_build_error) result
(** Multipart variant of {!build_request}: [(url, headers, body)] where
    [Content-Type] names [boundary]. The [payload_json] part lists
    [attachments] with [id] [n] matching [files[n]], the filename and the
    alt text when given; it carries the same fail-closed [allowed_mentions],
    reply reference and nonce fields as {!build_request}.
    {!send_files} draws a fresh boundary on [Error]. *)

val build_voice_message_request :
  token:string ->
  channel_id:snowflake ->
  boundary:boundary ->
  ?reply_to_message_id:snowflake ->
  clip:voice_clip ->
  unit ->
  (string * (string * string) list * string, upload_build_error) result
(** The request {!send_voice_message} sends: [payload_json] with [flags]
    [1 lsl 13] and one attachment [{id = 0; filename; duration_secs;
    waveform}], then [files[0]] as [audio/ogg]. *)

val with_retry_after :
  request_id:string ->
  status:int ->
  headers:(string * string) list ->
  ('a, error) result ->
  ('a, error) result
(** Interpret a 429's HTTP Retry-After even when its body is empty. If the
    JSON retry_after also exists, wait through both deadlines. *)

val parse_response :
  ?request_id:string ->
  status:int ->
  body:string ->
  unit ->
  (string, error) result
(** Classifies a Discord HTTP response:
    - 2xx with [id] satisfying {!is_canonical_snowflake} → [Ok id]
    - 2xx with body shape mismatch                 → [Error (Other _)]
    - non-2xx with Discord error envelope          → [Error (Discord_api _)]
    - non-2xx without that envelope                → [Error (Http_status _)] *)

val parse_empty_response :
  ?request_id:string ->
  status:int ->
  body:string ->
  unit ->
  (unit, error) result
(** Classifies a Discord HTTP response for empty-success endpoints:
    - 2xx → [Ok ()]
    - non-2xx with Discord error envelope → [Error (Discord_api _)]
    - non-2xx without that envelope → [Error (Http_status _)] *)

val parse_json_response :
  ?request_id:string ->
  status:int ->
  body:string ->
  unit ->
  (Yojson.Safe.t, error) result
(** Classifies a JSON Discord response without imposing an endpoint-specific
    top-level shape. *)

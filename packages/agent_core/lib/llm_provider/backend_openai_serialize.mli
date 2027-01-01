(** OpenAI-compatible request serialization.

    @since 0.92.0 extracted from Backend_openai

    @stability Internal
    @since 0.93.1 *)

(** [system_prompt_with_thinking_token ~thinking_requested ~config ~caps] returns
    [config.system_prompt]
    with the chat-template thinking token prepended when the resolved [caps]
    declare a [Chat_template_token] and thinking is requested, else the prompt
    unchanged. SSOT for both the Ollama-native and OpenAI-compat request builders
    so the same catalog row cannot be handled asymmetrically (agent-core boundary: the
    OpenAI-compat wire used to drop the token silently, producing blank-content
    200s / empty-turn storms). *)
val system_prompt_with_thinking_token
  :  thinking_requested:bool
  -> config:Provider_config.t
  -> caps:Capabilities.capabilities
  -> string option

(** [chat_template_thinking_active ~thinking_requested ~caps] is [true] when a
    [Chat_template_token] is declared and thinking is requested — i.e. the token
    was injected into the system turn. Ollama uses it to omit the native [think]
    field for these rows. *)
val chat_template_thinking_active
  :  thinking_requested:bool
  -> caps:Capabilities.capabilities
  -> bool

(** Resolve the explicit request flag, using [default] only when
    [config.enable_thinking] is absent.  The caller owns the backend-specific
    default; this shared serializer never reads provider environment variables. *)
val thinking_requested : default:bool -> Provider_config.t -> bool

val tool_calls_to_openai_json : Types.content_block list -> Yojson.Safe.t list

(** OpenAI [input_audio.format] wire token derived from a MIME type. *)
type openai_audio_format =
  | Audio_wav
  | Audio_mp3
  | Audio_ogg
  | Audio_flac
  | Audio_webm
  | Audio_aac
  | Audio_m4a
  | Audio_opus
  | Audio_pcm16

val openai_audio_format_to_string : openai_audio_format -> string

(** Normalize an audio MIME type (such as ["audio/wav"], ["audio/mpeg"], or
    ["audio/ogg; codecs=opus"]) into a closed {!openai_audio_format}.
    Returns [Error raw] for unrecognized or empty MIME types. *)
val openai_audio_format_of_media_type : string -> (openai_audio_format, string) result

(** Resolve the OpenAI [input_audio.format] wire string for [backend], raising
    [Invalid_argument] on unrecognized MIME types. Shared by Chat Completions
    and Responses serializers. *)
val openai_audio_format_wire : backend:string -> string -> string

val openai_content_parts_of_blocks : Types.content_block list -> Chat_message.part list

(** The JSON of one message on its own, without its reasoning. *)
val openai_messages_of_message : Types.message -> Yojson.Safe.t list

(** [tools_present] is the effective outgoing tools-array presence. Omission
    describes a request without tools; sizing callers must pass the same fact
    as serialization. *)
val project_history
  :  ?tools_present:bool
  -> Provider_config.t
  -> 'source Types.message_with list
  -> ('source Reasoning_history_projection.projection, Reasoning_history_projection.error) result
(** The history the OpenAI-compatible codecs will actually serialize.
    [Openai_chat] and [Glm_chat] share it, which is why it is here rather than
    in either backend. Pure — the diagnostic [observe] belongs to the
    dispatcher. *)

(** A history as a Chat Completions request sends it. *)
type history =
  { standing : Chat_message.t list
    (** What later requests send again, so a prompt cache may end here. *)
  ; turn_local : Chat_message.t list
    (** The fresh context after it ({!Prompt_cache_boundary.split}). Empty when
        there is none, or when other fresh context comes before it. *)
  ; sources : int list option
    (** Input occurrence for each rendered history row, before prepending
        any configured System prompt. Absent for a synthesized history. *)
  }

val dialect_messages_of_history
  :  ?content_inline_reasoning:Capabilities.content_inline_reasoning
  -> ?control_lowering:Message_origin_lowering.policy
  -> ?assistant_tool_content_format:Capability_vocab.assistant_tool_content_format
  -> replay_capability:Reasoning_dialect.replay_capability
  -> stream:bool
  -> Reasoning_dialect.t
  -> Types.message list
  -> (history, Reasoning_history_projection.error) result

(** Serialize a whole Ollama native history through an immutable,
    occurrence-scoped ToolUse-to-ToolResult projection. Ollama tool results
    carry [tool_name], not the OpenAI-compatible [tool_call_id]. Missing or
    ambiguous correlation is returned explicitly so the HTTP serialization
    boundary can reject it. Tool-result images stay in that correlated tool
    message's native [images] field; they never introduce a user-query boundary.
    Image source and capability admission match ordinary native image input. *)
val ollama_messages_of_history
  :  ?control_lowering:Message_origin_lowering.policy
  -> modality_priority:Modality.priority
  -> supports_image_input:bool
  -> supports_document_input:bool
  -> Types.message list
  -> (Chat_message.t list, string) result

val tool_choice_to_openai_json : Types.tool_choice -> Yojson.Safe.t

(** [parallel_tool_calls_fields ~disable_parallel ~tools_present] returns the
    OpenAI-compatible [parallel_tool_calls] body field: [("parallel_tool_calls",
    `Bool false)] in a singleton list when parallel calls are disabled and tools
    are present, else the empty list. The Chat Completions and Responses request
    builders both emit the field through this. *)
val parallel_tool_calls_fields
  :  disable_parallel:bool
  -> tools_present:bool
  -> (string * Yojson.Safe.t) list

(** Validated current tool definition shared by provider-specific wire
    serializers. Exactly one of [input_schema] or object-valued [parameters]
    supplies [parameters]. *)
type tool_definition =
  { name : string
  ; description : string
  ; parameters : Yojson.Safe.t
  ; strict : bool option
  }

val tool_definition_of_json : Yojson.Safe.t -> tool_definition
val tool_definition_fields : tool_definition -> (string * Yojson.Safe.t) list

(** Lower a validated current tool object to the OpenAI-compatible function
    shape. *)
val build_openai_tool_json : Yojson.Safe.t -> Yojson.Safe.t

(** [conformant_tool_json tool] is {!build_openai_tool_json} with the
    function's parameter schema projected to the conformant subset (enum
    values folded into the description; oneOf/anyOf/allOf dropped recursively)
    for providers requiring that subset. No variant is selected or merged;
    type information held only inside a combinator is lost, while sibling
    fields remain. The dispatcher's [[params]] validation stays authoritative. *)
val conformant_tool_json : Yojson.Safe.t -> Yojson.Safe.t

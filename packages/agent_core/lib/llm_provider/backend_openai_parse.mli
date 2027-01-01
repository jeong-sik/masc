(** OpenAI-compatible response parsing.

    @since 0.92.0 extracted from Backend_openai

    @stability Internal
    @since 0.93.1 *)

(** The visible text of a [content] value: a plain string, or the "text" of
    each block joined. Chunk-list models (mistral-large-4, #49352) stream the
    answer inside such blocks; the streaming parser shares this read. Empty
    string when the shape carries none. *)
val text_content_of_openai_content : Yojson.Safe.t -> string

(** Concatenate the thinking text a list-shaped content carries under
    thinking[].text. Empty string when the shape carries none. *)
val chunk_list_thinking_of_openai_content : Yojson.Safe.t -> string

(** Decode a single OpenAI/OpenRouter image output item (e.g.
    [{"type":"image_url","image_url":{"url":"data:image/png;base64,..."}}] or
    [{"image_url":"https://..."}]) into [(media_type, source)]. Data URIs decode
    to {!Types.Base64}; HTTP(S) URLs decode to {!Types.Url}. Shared by sync and
    streaming parsers. *)
val image_source_of_openai_image_item
  :  Yojson.Safe.t
  -> (string * Types.media_source) option

(** Extract image blocks from an OpenRouter/OpenAI-compatible [images] array or
    [content] part list. *)
val image_sources_of_openai_json : Yojson.Safe.t -> (string * Types.media_source) list

(** Partial stream counters. A malformed or conflicting token update
    withdraws that direction. Cache timing is resolved after the last usage
    frame and cannot replace an explicit count on another frame. *)
val delta_usage_of_openai_stream_json : Yojson.Safe.t -> Types.delta_usage option

val delta_usage_of_openai_json : Yojson.Safe.t -> Types.delta_usage option

val usage_of_openai_json : Yojson.Safe.t -> Types.api_usage option

(** Identity of an all-empty completion (agent-core boundary): a 200 that carried no
    thinking, text, or tool_calls. Enough for a consumer to attribute the empty
    turn to a runtime binding. *)
type empty_completion =
  { id : string
  ; model : string
  ; stop_reason : Types.stop_reason
  ; usage : Types.api_usage option
  ; telemetry : Types.inference_telemetry option
  }

(** Parse failure.

    [Provider_error] is an error the provider reported: a top-level [error]
    object or string, or the [error] of a choice that finished with [error]
    (a choice that finished with [error] and carries no error object is one
    too). [error_type] is the object's [type], or OpenRouter's
    [metadata.error_type]; it is diagnostic only. [provider_status] is set only
    when the object's numeric [code] is 429 or 5xx, the statuses that describe
    the provider and mean the same whether or not the response had started;
    any other code, a string code, or no code leaves it [None]
    ({!Types.provider_status} carries the body the refusal is classified
    from).

    [Unreadable_response] is a body this parser cannot read: no
    [finish_reason], malformed tool calls or reasoning, or a top-level [error]
    that is neither an object nor a string. It is not the provider reporting
    anything.

    [Empty_completion] retains empty turns for the existing retry/overflow
    classifier, including unknown finish reasons and unmatched tool claims.
    Only [Refusal], [MaxTokens], [ContentFilter] and [RepetitionTruncation]
    remain typed responses without content. *)
type parse_error =
  | Provider_error of
      { message : string
      ; error_type : string option
      ; provider_status : Types.provider_status option
      ; report : Types.provider_report
      }
  | Unreadable_response of string
  | Empty_completion of empty_completion

(** Human-readable rendering of a {!parse_error} for logs / test failures. *)
val parse_error_to_string : parse_error -> string

(** Parse an OpenAI-compatible JSON response (from an already-parsed
    [Yojson.Safe.t]).  [Ok api_response] on success; [Error (Provider_error _)]
    when the provider reported an error; [Error (Unreadable_response _)] when
    the body cannot be read; [Error (Empty_completion _)] when a normal completion
    has no thinking/text/tool_calls. Typed terminal failures remain responses
    without content. Blank text WITH tool_calls stays [Ok]
    (content is non-empty). Use when the caller already holds the parsed JSON to
    avoid re-parsing.

    [content_inline_reasoning] is the catalog-declared contract for reasoning
    embedded in the content channel; [Think_tags] splits [<think>] markup out of
    [message.content] into a [Thinking] block, while the default
    [No_content_inline_reasoning] keeps [content] byte-identical in [Text].
    Scalar Think_tags_with_chat_replay content also carries a validated exact replay witness
    through telemetry; displayed content remains split. *)
val parse_openai_response_result_json
  :  ?content_inline_reasoning:Capabilities.content_inline_reasoning
  -> Yojson.Safe.t
  -> (Types.api_response, parse_error) result

(** Parse an OpenAI-compatible JSON response. See
    {!parse_openai_response_result_json} for the [parse_error] contract. *)
val parse_openai_response_result
  :  ?content_inline_reasoning:Capabilities.content_inline_reasoning
  -> string
  -> (Types.api_response, parse_error) result

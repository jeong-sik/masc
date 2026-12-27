(** Gemini_wire — reader for one Gemini [streamGenerateContent?alt=sse] data
    payload.

    Each payload is a JSON object shaped like
    [{candidates: [{content: {parts: [...]}}]}], and a chunk can carry text,
    thought or functionCall parts. The single-frame decoder is stateless.
    {!stream_parser} retains usage only within its own request.
    {!Streaming.gemini_chunk_to_events} turns the chunks into stream events. *)

open Types

type gemini_terminal_reason =
  | Gemini_candidate_finish_reason of string
  | Gemini_prompt_block_reason of string

type gemini_chunk =
  { gem_model : string option
  ; gem_parts : Gemini_part.t list
  ; gem_finish_reason : gemini_terminal_reason option
  ; gem_usage : api_usage option
  ; gem_reasoning_tokens : int option
    (** [thoughtsTokenCount] so far, when this chunk reports usage. It is
        already in [gem_usage.output_tokens], because Gemini counts thoughts
        outside [candidatesTokenCount] and bills them at the output rate. *)
  ; gem_tool_use_prompt_tokens : int option
    (** [toolUsePromptTokenCount] so far, when this chunk reports usage. It is
        already in [gem_usage.input_tokens], because Gemini counts it outside
        [promptTokenCount] and bills it at the input rate. *)
  ; gem_total_token_mismatch : (int * int) option
    (** [(expected, reported)] when Gemini's own [totalTokenCount] is not the
        sum of [gem_usage]'s input and output tokens. A caller may record it.
        This parser never logs, fails or changes the usage because of it. *)
  }

type gemini_unsupported_response = Gemini_multiple_candidates of { count : int }

type gemini_sse_parse_result =
  | Gemini_chunk of gemini_chunk
  | Gemini_provider_error of
      { message : string
      ; error_type : string option
      ; provider_status : Types.provider_status option
      ; report : Types.provider_report
      ; raw : string
      }
  | Gemini_unsupported_part of
      { part : Gemini_part.unsupported
      ; raw : string
      }
  | Gemini_unsupported_response of
      { response : gemini_unsupported_response
      ; raw : string
      }
  | Gemini_parse_failed of
      { reason : string
      ; raw : string
      }

(** Parse one Gemini SSE data payload without collapsing malformed JSON or
    malformed candidate/part shapes into an absent chunk. A top-level [error]
    object is read first, as {!Openai_error_envelope.of_error_value} reads it
    (Gemini's [code]/[message] envelope is that same shape), and returned as
    [Gemini_provider_error] so a declared 429/5xx reaches retry classification
    instead of surfacing as a malformed payload. Official Part kinds
    that AGENT_CORE does not project are returned as [Gemini_unsupported_part], not
    relabelled as malformed bytes. Official response shapes that AGENT_CORE does not
    project are returned as [Gemini_unsupported_response]. Callers must surface
    either capability fact with the raw payload. *)
val parse_gemini_sse_chunk : string -> gemini_sse_parse_result

(** Create a decoder for one request. Cumulative usage members may arrive
    in separate chunks. The decoder retains each count until replaced,
    including replacement by zero. [on_usage_json] receives the original
    decoded payload when a chunk supplies metadata. *)
val stream_parser : on_usage_json:(Yojson.Safe.t -> unit) -> string -> gemini_sse_parse_result

val gemini_unsupported_response_wire_name : gemini_unsupported_response -> string

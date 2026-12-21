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
  ; gem_parts : Yojson.Safe.t list
  ; gem_finish_reason : gemini_terminal_reason option
  ; gem_usage : api_usage option
  ; gem_reasoning_tokens : int option
    (** Optional [usageMetadata.thoughtsTokenCount] for this usage snapshot.
        When present and non-negative, it is also folded into
        [gem_usage.output_tokens] so billed output tokens match Gemini's
        output-rate pricing ([candidatesTokenCount + thoughtsTokenCount]). *)
  ; gem_tool_use_prompt_tokens : int option
    (** Optional [usageMetadata.toolUsePromptTokenCount] for this usage snapshot.
        When present and non-negative, it is also folded into
        [gem_usage.input_tokens] so billed input tokens match Gemini's
        input-rate pricing ([promptTokenCount + toolUsePromptTokenCount]). *)
  ; gem_total_token_mismatch : (int * int) option
    (** [(expected, reported)] when the response's
        [usageMetadata.totalTokenCount] disagrees with
        [promptTokenCount + candidatesTokenCount + thoughtsTokenCount + toolUsePromptTokenCount].
        [None] means the total agreed or was absent.

        The fold above assumes Gemini counts thoughts outside
        [candidatesTokenCount]. That is a convention, not a documented
        guarantee, so this carries the observed verdict as a value: a caller
        may record it, and this parser never logs, fails or re-sums because of
        it. *)
  }

type gemini_unsupported_part =
  | Gemini_executable_code
  | Gemini_code_execution_result
  | Gemini_tool_call
  | Gemini_tool_response
  | Gemini_function_response
  | Gemini_file_data
  | Gemini_audio_transcription
  | Gemini_streaming_function_call_arguments
  | Gemini_streaming_function_call_continuation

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
      { part : gemini_unsupported_part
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

val gemini_unsupported_part_wire_name : gemini_unsupported_part -> string
val gemini_unsupported_response_wire_name : gemini_unsupported_response -> string

(** Check one element of a candidate's [parts] array: an object with only
    known fields and exactly one supported payload ([text], [functionCall]
    or [inlineData]) of the right JSON type. [position] is the element's
    index in the error path. {!parse_gemini_sse_chunk} applies it to every
    part that is not an unsupported kind, and a {!gemini_chunk} built outside
    the parser is checked with it again before it becomes events. *)
val validate_gemini_part : position:int -> Yojson.Safe.t -> (unit, string) result

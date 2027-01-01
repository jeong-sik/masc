(** OpenAI-compatible API response parsing, message serialization,
    and request building.

    Pure functions operating on {!Llm_provider.Types}.
    {!build_request} uses {!Provider_config.t} (no agent_core coupling).

    @since 0.92.0 decomposed into Backend_openai_serialize,
    Backend_openai_parse *)

(* ── Re-exports from serialization ─────────────────────── *)

let tool_calls_to_openai_json = Backend_openai_serialize.tool_calls_to_openai_json

let openai_messages_of_message = Backend_openai_serialize.openai_messages_of_message
let tool_choice_to_openai_json = Backend_openai_serialize.tool_choice_to_openai_json

(* ── Re-exports from parsing ──────────────────────────── *)

let usage_of_openai_json = Backend_openai_parse.usage_of_openai_json
let parse_openai_response_result = Backend_openai_parse.parse_openai_response_result

(* ── Re-exports from request building ─────────────────── *)

let warn_capability_drop = Backend_openai_request.warn_capability_drop
let response_format_to_openai_json = Backend_openai_request.response_format_to_openai_json

type request_artifact =
  | Openai_request_artifact of Backend_openai_request.request_artifact

let request_json (Openai_request_artifact artifact) =
  Backend_openai_request.request_json artifact
;;

let request_message_rows (Openai_request_artifact artifact) =
  Backend_openai_request.request_message_rows artifact
;;

let request_payload (Openai_request_artifact artifact) =
  Backend_openai_request.request_payload artifact
;;

let request_output_token_receipt (Openai_request_artifact artifact) =
  Backend_openai_request.request_output_token_receipt artifact
;;

let build_request_assoc ?stream ~config ~messages ?tools () =
  Backend_openai_request.build_request_assoc ?stream ~config ~messages ?tools ()
;;

let build_request_artifact ?stream ~config ~messages ?tools () =
  Openai_request_artifact
    (Backend_openai_request.build_request_artifact ?stream ~config ~messages ?tools ())
;;

let build_request ?stream ~config ~messages ?tools () =
  build_request_artifact ?stream ~config ~messages ?tools () |> request_payload
;;

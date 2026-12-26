(** Gemini URL construction.

    Extracted from {!Complete} to keep the main completion module
    focused on request/response lifecycle.  Sampling values are caller-owned;
    this module does not inject provider-wide defaults.

    @since 0.205.9 *)

type gemini_target =
  { base_url : string
  ; model_resource : string
  }

let gemini_model_resource model_id =
  let prefix = "models/" in
  if String.starts_with ~prefix model_id then model_id else prefix ^ model_id
;;

let gemini_target ~(config : Provider_config.t) =
  let base_url = Agent_core_strings.trim_trailing_slashes config.base_url in
  { base_url; model_resource = gemini_model_resource config.model_id }
;;

let gemini_model_url target method_name =
  Printf.sprintf "%s/%s:%s" target.base_url target.model_resource method_name
;;

let gemini_count_tokens_url target = gemini_model_url target "countTokens"

(** Construct the URL for a Gemini API call.
    Sync: [base_url/models/model_id:generateContent]
    Stream: [base_url/models/model_id:streamGenerateContent?alt=sse]

    The API key is never included in the URL.  Callers must add it to the
    [x-goog-api-key] header via {!Provider_config.auth_headers_for_config}. *)
let gemini_url ~(config : Provider_config.t) ~stream =
  let method_name = if stream then "streamGenerateContent" else "generateContent" in
  let base = gemini_model_url (gemini_target ~config) method_name in
  if stream then base ^ "?alt=sse" else base
;;

let request_url ~(config : Provider_config.t) ~stream =
  match config.kind with
  | Provider_config.Gemini -> gemini_url ~config ~stream
  | Anthropic | Kimi | OpenAI_compat | Ollama | Glm ->
    config.base_url ^ config.request_path
;;

let gemini_predict_url ~(config : Provider_config.t) =
  gemini_model_url (gemini_target ~config) "predict"
;;

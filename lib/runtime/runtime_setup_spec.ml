type choice =
  | Ollama
  | Llama_cpp
  | Vllm
  | Openai_compatible
  | Messages
  | Gemini
  | Vertex_gemini
  | Claude_code
  | Codex
  | Mistral_vibe
  | Kimi_acp
  | Antigravity_acp
let choice_name = function Ollama -> "ollama" | Llama_cpp -> "llama_cpp" | Vllm -> "vllm"
  | Openai_compatible -> "openai_compatible" | Messages -> "messages" | Gemini -> "gemini"
  | Vertex_gemini -> "vertex_gemini" | Claude_code -> "claude_code"
  | Codex -> "codex" | Mistral_vibe -> "mistral_vibe"
  | Kimi_acp -> "kimi_acp" | Antigravity_acp -> "antigravity_acp"
let protocol = function Ollama -> "ollama-http" | Messages -> "messages-http"
  | Gemini -> "gemini-http" | Vertex_gemini -> "vertex-gemini"
  | Claude_code -> "claude-code" | Codex -> "codex-app-server"
  | Mistral_vibe | Kimi_acp | Antigravity_acp -> "acp"
  | Llama_cpp | Vllm | Openai_compatible -> "openai-compatible-http"
let http = function
  | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini -> true
  | Claude_code | Codex | Mistral_vibe | Kimi_acp | Antigravity_acp -> false
(* Product choices currently supported by the installer. The runtime
   accepts additional ACP drivers edited directly in runtime.toml. *)
let acp_choices : (choice * Runtime_acp_client.driver) list =
  [ Mistral_vibe, Mistral_vibe; Kimi_acp, Kimi_code; Antigravity_acp, Antigravity ]

let official_client : choice -> Runtime_official_cli_install.client option = function
  | Claude_code -> Some Claude
  | Codex -> Some Codex
  | (Mistral_vibe | Kimi_acp | Antigravity_acp) as choice ->
    Option.map Runtime_acp_client.install_client_of_driver (List.assoc_opt choice acp_choices)
  | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini -> None
let choice_of_provider (provider : Runtime_schema.provider) =
  let candidate =
    match provider.api_format with
    | Runtime_schema.Chat_completions_api -> Some Openai_compatible
    | Runtime_schema.Messages_api -> Some Messages
    | Runtime_schema.Ollama_api -> Some Ollama
    | Runtime_schema.Gemini_api -> Some Gemini
    | Runtime_schema.Vertex_gemini_api -> Some Vertex_gemini
    | Runtime_schema.Codex_app_server_runtime -> Some Codex
    | Runtime_schema.Claude_code_runtime -> Some Claude_code
    | Runtime_schema.Acp_runtime ->
      Option.bind provider.acp (fun acp ->
        List.find_map
          (fun (choice, driver) ->
             if Runtime_acp_client.equal_driver driver acp.Runtime_schema.driver
             then Some choice else None)
          acp_choices)
  in
  match candidate with
  | None -> None
  | Some choice ->
    (match provider.transport, http choice with
     | Runtime_schema.Http _, true | Runtime_schema.Cli _, false -> Some choice
     | Runtime_schema.Http _, false | Runtime_schema.Cli _, true -> None)

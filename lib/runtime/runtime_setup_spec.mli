(** What a declared provider is, among the connections the setup inventory names. *)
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
val choice_name : choice -> string
val protocol : choice -> string
(** Runtime protocol rendered for this selection. *)
val official_client : choice -> Runtime_official_cli_install.client option
(** The client whose installation and default command implement this choice.
    HTTP selections have no client. *)
val choice_of_provider : Runtime_schema.provider -> choice option
(** Single-source setup choice for a declared provider, checking both
    [api_format]/[acp.driver] and transport alignment (HTTP vs CLI). Returns
    [None] for providers that have no setup choice (e.g. [messages-cli]). *)

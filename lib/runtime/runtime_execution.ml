type codex_app_server =
  { cli_path : string
  ; account_home : Runtime_official_account.codex Runtime_account_access.sealed
  ; model : string option
  ; timeout_s : float
  }

type claude_code =
  { cli_path : string
  ; account_home : Runtime_official_account.claude_code Runtime_account_access.sealed
  ; model : string option
  ; timeout_s : float
  }

type acp_client =
  { driver : Runtime_acp_client.driver
  ; cli_path : string
  ; args : string list
  ; strip_env : string list
  ; skills_dirs : string list
  ; model : Runtime_acp_client.model_selection
  ; effort : Llm_provider.Reasoning_effort.t option
  ; mode : string option
  ; contributor_mode : Runtime_acp_client.contributor_mode
  ; oauth_source : string option
  }

type t =
  | Agent_core of Runtime_account_access.api_sealed
  | Codex_app_server of codex_app_server
  | Claude_code of claude_code
  | Acp of acp_client

let same_account_selection left right =
  match left, right with
  | Claude_code left, Claude_code right ->
    Runtime_account_access.same left.account_home right.account_home
  | Codex_app_server left, Codex_app_server right ->
    Runtime_account_access.same left.account_home right.account_home
  | Acp left, Acp right ->
    Runtime_acp_client.equal_driver left.driver right.driver
    && Option.equal String.equal left.oauth_source right.oauth_source
  | Agent_core _, Agent_core _ -> true
  | ( Agent_core _
    | Codex_app_server _
    | Claude_code _
    | Acp _ )
    , _ -> false
;;

let provider_account_id = function
  | Claude_code { account_home; _ } -> Runtime_account_access.person_provider_account_id account_home
  | Codex_app_server { account_home; _ } -> Runtime_account_access.person_provider_account_id account_home
  | Agent_core sealed -> Runtime_account_access.api_provider_account_id sealed
  | Acp _ -> None
;;

let is_person_execution t = Option.is_some (provider_account_id t)

type checkpoint_owner =
  | Masc_agent_core
  | Official_client

type usage_report =
  | Each_agent_core_response
  | Client_usage_stream

type own_tools =
  | Closed_by_kind
  | Closed_by_measurement
  | Not_closed

let own_tools ~measured = function
  | Agent_core _ | Claude_code _ | Acp _ -> Closed_by_kind
  | Codex_app_server _ ->
    (match (measured : Runtime_codex_asks_first.admitted option) with
     | Some _ -> Closed_by_measurement
     | None -> Not_closed)
;;

(* The least closed state a tool of the owner's own can be in, its session
   tools aside. A closed owner has each of them off or asked. *)
let least_closed = function
  | Closed_by_kind | Closed_by_measurement -> Patch_walk_laws.Surface_asked
  | Not_closed -> Patch_walk_laws.Surface_unasked
;;

let own_tools_closed own =
  Patch_walk_laws.admits_walk [ () ] (fun () -> least_closed own)
;;

let model_id = function
  | Agent_core config ->
    Some (Runtime_account_access.api_declaration config).Llm_provider.Provider_config.model_id
  | Codex_app_server config -> config.model
  | Claude_code config -> config.model
  | Acp config ->
    (match config.model with
     | Runtime_acp_client.Keep_cli_default -> None
     | Runtime_acp_client.Explicit_model m -> Some m)
;;

let label = function
  | Agent_core _ -> "agent_core"
  | Codex_app_server _ -> "codex_app_server"
  | Claude_code _ -> "claude_code"
  | Acp config -> "acp_" ^ Runtime_acp_client.driver_to_string config.driver
;;

let checkpoint_owner = function
  | Agent_core _ -> Masc_agent_core
  | Codex_app_server _ | Claude_code _ | Acp _ ->
    Official_client
;;

let claude_code_inline_result_bytes = 32_768

let retains_outside_in_history = function
  | Agent_core sealed ->
    (match (Runtime_account_access.api_declaration sealed).kind with
     | Anthropic -> true
     | OpenAI_compat | Kimi | Ollama | Gemini | Glm -> false)
  | Codex_app_server _ | Claude_code _ | Acp _ -> false
;;

let supports_request_only_context = function
  | Agent_core sealed as execution ->
    let provider = Runtime_account_access.api_declaration sealed in
    Option.is_none provider.previous_response_id
    && not (retains_outside_in_history execution)
  | Codex_app_server _ | Claude_code _ | Acp _ -> false
;;

let tool_result_inline_ceiling_bytes = function
  | Claude_code _ -> claude_code_inline_result_bytes
  | Codex_app_server _ | Acp _ ->
      Common.max_tool_result_wire_bytes
  | Agent_core _ -> Common.max_agent_core_inline_result_bytes
;;

let usage_report = function
  | Agent_core _ -> Each_agent_core_response
  | Codex_app_server _ | Claude_code _ | Acp _ ->
    Client_usage_stream
;;

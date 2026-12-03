type t =
  | Searxng
  | Brave
  | Brave_llm_context
  | Tavily
  | Exa
  | Bing_api
  | Ollama
  | Zai
[@@deriving enumerate]

let label = function
  | Searxng -> "searxng"
  | Brave -> "brave"
  | Brave_llm_context -> "brave_llm_context"
  | Tavily -> "tavily"
  | Exa -> "exa"
  | Bing_api -> "bing_api"
  | Ollama -> "ollama"
  | Zai -> "zai"
;;

let of_label raw =
  match String.lowercase_ascii (String.trim raw) with
  | "searxng" | "searx" -> Some Searxng
  | "brave" -> Some Brave
  | "brave_llm_context" | "brave-llm-context" -> Some Brave_llm_context
  | "tavily" -> Some Tavily
  | "exa" -> Some Exa
  | "bing" | "bing_api" -> Some Bing_api
  | "ollama" -> Some Ollama
  | "zai" | "z.ai" -> Some Zai
  | "auto" | "" -> None
  | _ -> None
;;

let credential_env_names = function
  | Searxng -> [ Env_config_runtime.Tools.searxng_url_env ]
  | Brave | Brave_llm_context -> [ "BRAVE_SEARCH_API_KEY" ]
  | Tavily -> [ "TAVILY_API_KEY" ]
  | Exa -> [ "EXA_API_KEY" ]
  | Bing_api -> [ "BING_SEARCH_API_KEY"; "AZURE_BING_SEARCH_API_KEY" ]
  | Ollama -> [ "OLLAMA_API_KEY" ]
  | Zai -> [ "ZAI_API_KEY" ]
;;

let env_value name =
  Env_config_core.raw_value_opt name |> Fun.flip Option.bind String_util.trim_nonempty
;;

let credential provider =
  List.find_map env_value (credential_env_names provider)
;;

let has_credentials provider = Option.is_some (credential provider)

let address_key = function
  | Searxng -> Env_config_runtime.Tools.searxng_url_toml_key
  | Brave | Brave_llm_context -> "web_search.brave_url"
  | Tavily -> "web_search.tavily_url"
  | Exa -> "web_search.exa_url"
  | Bing_api -> "web_search.bing_url"
  | Ollama -> "web_search.ollama_url"
  | Zai -> "web_search.zai_url"
;;

let address_env_name = function
  | Searxng -> Env_config_runtime.Tools.searxng_url_env
  | Brave | Brave_llm_context -> "MASC_WEB_SEARCH_BRAVE_URL"
  | Tavily -> "MASC_WEB_SEARCH_TAVILY_URL"
  | Exa -> "MASC_WEB_SEARCH_EXA_URL"
  | Bing_api -> "MASC_WEB_SEARCH_BING_URL"
  | Ollama -> "MASC_WEB_SEARCH_OLLAMA_URL"
  | Zai -> "MASC_WEB_SEARCH_ZAI_URL"
;;

let configured_address provider =
  match provider with
  | Searxng -> Result.map Option.some (Env_config_runtime.Tools.searxng_base_url ())
  | Brave | Brave_llm_context | Tavily | Exa | Bing_api | Ollama | Zai ->
    (match Env_config_core.raw_value_opt (address_env_name provider) with
     | None -> Ok None
     | Some raw ->
       Env_config_runtime.Tools.hosted_web_search_url_configured raw
       |> Result.map_error (fun detail ->
         Printf.sprintf "%s in runtime.toml %s" (address_key provider) detail))
;;

let address provider =
  match configured_address provider with
  | Ok (Some url) -> Ok url
  | Ok None ->
    Error
      (Printf.sprintf
         "%s is not set in runtime.toml: add the base address of the provider's \
          API to its [web_search] table"
         (address_key provider))
  | Error detail -> Error detail
;;

let needs_credential_to_call = function
  | Searxng -> false
  | Brave | Brave_llm_context | Tavily | Exa | Bing_api | Ollama | Zai -> true
;;

let in_default_order = function
  | Brave_llm_context | Zai -> false
  | Searxng | Brave | Tavily | Exa | Bing_api | Ollama -> true
;;

let default_order = List.filter in_default_order all

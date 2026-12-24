type t =
  | Searxng
  | Brave
  | Brave_llm_context
  | Tavily
  | Exa
  | Ollama
  | Zai
[@@deriving enumerate]

let label = function
  | Searxng -> "searxng"
  | Brave -> "brave"
  | Brave_llm_context -> "brave_llm_context"
  | Tavily -> "tavily"
  | Exa -> "exa"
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
  | "ollama" -> Some Ollama
  | "zai" | "z.ai" -> Some Zai
  | _ -> None
;;

let parse_order raw =
  let names =
    String.split_on_char ',' raw
    |> List.map String.trim
    |> List.filter (fun name -> not (String.equal name ""))
  in
  match List.filter (fun name -> Option.is_none (of_label name)) names with
  | [] ->
    Ok
      (List.fold_left
         (fun kept provider -> if List.mem provider kept then kept else kept @ [ provider ])
         []
         (List.filter_map of_label names))
  | _ :: _ as unknown ->
    Error
      (Printf.sprintf
         "names no web search provider: %s. Use any of: %s"
         (String.concat ", " (List.map (Printf.sprintf "%S") unknown))
         (String.concat ", " (List.map label all)))
;;

type admission =
  | Api_key of string list
  | Address_set

let admission = function
  | Searxng -> Address_set
  | Brave | Brave_llm_context -> Api_key [ "BRAVE_SEARCH_API_KEY" ]
  | Tavily -> Api_key [ "TAVILY_API_KEY" ]
  | Exa -> Api_key [ "EXA_API_KEY" ]
  | Ollama -> Api_key [ "OLLAMA_API_KEY" ]
  | Zai -> Api_key [ "ZAI_API_KEY" ]
;;

let env_value name =
  Env_config_core.raw_value_opt name |> Fun.flip Option.bind String_util.trim_nonempty
;;

let credential provider =
  match admission provider with
  | Api_key names -> List.find_map env_value names
  | Address_set -> None
;;

let address_key = function
  | Searxng -> "web_search.searxng_url"
  | Brave | Brave_llm_context -> "web_search.brave_url"
  | Tavily -> "web_search.tavily_url"
  | Exa -> "web_search.exa_url"
  | Ollama -> "web_search.ollama_url"
  | Zai -> "web_search.zai_url"
;;

let address_env_name = function
  | Searxng -> "MASC_WEB_SEARCH_SEARXNG_URL"
  | Brave | Brave_llm_context -> "MASC_WEB_SEARCH_BRAVE_URL"
  | Tavily -> "MASC_WEB_SEARCH_TAVILY_URL"
  | Exa -> "MASC_WEB_SEARCH_EXA_URL"
  | Ollama -> "MASC_WEB_SEARCH_OLLAMA_URL"
  | Zai -> "MASC_WEB_SEARCH_ZAI_URL"
;;

let admission_names provider =
  match admission provider with
  | Api_key names -> names
  | Address_set -> [ address_key provider ]
;;

(* Blank is unset. Anything else must be an http(s) URL with a host, and
   without userinfo, a query or a fragment: the caller appends the API path. *)
let parse_address raw =
  let url = raw |> String.trim |> Env_config_core.strip_trailing_slashes in
  if String.equal url ""
  then Ok None
  else (
    let uri = Uri.of_string url in
    let redacted = Url_userinfo.redact url in
    let has_userinfo =
      Option.is_some (Uri.userinfo uri) || not (String.equal url redacted)
    in
    match
      Uri.scheme uri |> Option.map String.lowercase_ascii, Uri.host uri, has_userinfo
    with
    | Some ("http" | "https"), Some host, false when not (String.equal host "") ->
      if Option.is_some (Uri.verbatim_query uri) || Option.is_some (Uri.fragment uri)
      then Error "must not contain a query or fragment"
      else Ok (Some url)
    | Some ("http" | "https"), Some host, true when not (String.equal host "") ->
      Error (Printf.sprintf "must not contain userinfo credentials (got: %s)" redacted)
    | (Some _ | None), _, _ ->
      Error (Printf.sprintf "must use http or https scheme (got: %s)" redacted))
;;

let configured_address provider =
  match Env_config_core.raw_value_opt (address_env_name provider) with
  | None -> Ok None
  | Some raw ->
    parse_address raw
    |> Result.map_error (fun detail ->
      Printf.sprintf "%s in runtime.toml %s" (address_key provider) detail)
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

(* A refused address still admits the provider, so each search reports why
   instead of the provider leaving the order unseen. *)
let admitted provider =
  match admission provider with
  | Api_key _ -> Option.is_some (credential provider)
  | Address_set ->
    (match configured_address provider with
     | Ok (Some _) | Error _ -> true
     | Ok None -> false)
;;

let in_default_order = function
  | Brave_llm_context | Zai -> false
  | Searxng | Brave | Tavily | Exa | Ollama -> true
;;

let default_order = List.filter in_default_order all

module Snapshot = Llm_provider.Catalog_snapshot
module Client = Runtime_client_models

(* --- The rows that describe a client's models --- *)

(* The catalog's own id for Anthropic's API. The wire is called [anthropic];
   no provider row is. *)
let claude = "claude"

(* Google's API. Vertex serves the same models, and the catalog has no provider
   for it. *)
let gemini = "gemini"

(* The catalog providers whose rows describe the models an official client
   runs, the nearest first. *)
let client_providers : Runtime_service.t -> (Llm_provider.Provider_kind.t * string) list = function
  | Claude_code -> [ Llm_provider.Provider_kind.Anthropic, claude ]
  | Codex ->
    [ Llm_provider.Provider_kind.OpenAI_compat, "openai-responses"
    ; Llm_provider.Provider_kind.OpenAI_compat, "openai"
    ]
  | Acp Antigravity ->
    [ Llm_provider.Provider_kind.Gemini, gemini
    ; Llm_provider.Provider_kind.Anthropic, claude
    ]
  | Acp Kimi_code ->
    [ Llm_provider.Provider_kind.Kimi, "kimi_coding"; Llm_provider.Provider_kind.Kimi, "kimi" ]
  | Acp Mistral_vibe -> [ Llm_provider.Provider_kind.OpenAI_compat, "mistral" ]
  | Acp Muse_code ->
    [ Llm_provider.Provider_kind.OpenAI_compat, "opencode_go"
    ; Llm_provider.Provider_kind.Anthropic, claude
    ]
  | Acp Grok_build -> [ Llm_provider.Provider_kind.OpenAI_compat, "xai" ]
  | Http _ -> []
;;

(* --- The names a client gives a model --- *)

let strip_prefix_opt ~prefix s =
  if String.starts_with ~prefix s
  then Some (String.sub s (String.length prefix) (String.length s - String.length prefix))
  else None
;;

let strip_suffix_opt ~suffix s =
  if String.ends_with ~suffix s && String.length s > String.length suffix
  then Some (String.sub s 0 (String.length s - String.length suffix))
  else None
;;

let wire_vendor_prefixes : Llm_provider.Provider_kind.t -> string list = function
  | Llm_provider.Provider_kind.Anthropic ->
    [ Llm_provider.Provider_kind.to_string Llm_provider.Provider_kind.Anthropic ^ "/" ]
  | Llm_provider.Provider_kind.Gemini ->
    [ "google/"
    ; Llm_provider.Provider_kind.to_string Llm_provider.Provider_kind.Gemini ^ "/"
    ]
  | Llm_provider.Provider_kind.Kimi ->
    [ Llm_provider.Provider_kind.to_string Llm_provider.Provider_kind.Kimi ^ "/" ]
  | Llm_provider.Provider_kind.Ollama ->
    [ Llm_provider.Provider_kind.to_string Llm_provider.Provider_kind.Ollama ^ "/" ]
  | Llm_provider.Provider_kind.Glm ->
    [ Llm_provider.Provider_kind.to_string Llm_provider.Provider_kind.Glm ^ "/" ]
  | Llm_provider.Provider_kind.OpenAI_compat -> []
;;

let official_model_prefixes : string list =
  let add_unique acc s =
    if String.equal s "" || List.exists (String.equal s) acc then acc else acc @ [ s ]
  in
  List.fold_left
    (fun acc service ->
       let service_name = Runtime_service.name service in
       let hyphen_name =
         String.map (fun c -> if Char.equal c '_' then '-' else c) service_name
       in
       let acc = add_unique acc (service_name ^ "/") in
       let acc = add_unique acc (hyphen_name ^ "/") in
       List.fold_left
         (fun acc (wire, provider_id) ->
            let acc = add_unique acc (provider_id ^ "/") in
            List.fold_left add_unique acc (wire_vendor_prefixes wire))
         acc
         (client_providers service))
    []
    Runtime_service.clients
;;

let official_model_suffixes : string list =
  let effort_suffixes =
    List.map (fun value -> "-" ^ value) Llm_provider.Reasoning_effort.all_wire_values
  in
  [ "-thinking"; "-highspeed"; "-256k" ] @ effort_suffixes
;;

let normalized_official_model_candidates (raw : string) : string list =
  let trimmed = String.trim raw in
  if trimmed = "" then []
  else
    let add_unique acc s =
      let s = String.trim s in
      if s = "" || List.exists (String.equal s) acc then acc else acc @ [ s ]
    in
    let base_forms =
      List.fold_left
        (fun acc prefix ->
           match strip_prefix_opt ~prefix trimmed with
           | Some stripped -> add_unique acc stripped
           | None -> acc)
        [ trimmed ]
        official_model_prefixes
    in
    let strip_all_suffixes form =
      let rec loop acc cur =
        match
          List.find_map (fun suffix -> strip_suffix_opt ~suffix cur) official_model_suffixes
        with
        | Some next -> loop (add_unique acc next) next
        | None -> acc
      in
      loop [ form ] form
    in
    List.fold_left
      (fun acc form -> List.fold_left add_unique acc (strip_all_suffixes form))
      []
      base_forms
;;

let published_row ~providers model =
  let candidates = normalized_official_model_candidates model in
  (* Match only concrete [Model_row] entries from scoped provider catalogs;
     a [Provider_preset] fallback describes the wire family rather than this
     specific model and must neither masquerade as a catalogued model nor
     shadow an exact [for_model_id] row (e.g. a non-vision model routed over
     an ACP driver whose provider preset supports vision). *)
  let from_provider_row =
    List.find_map
      (fun (wire, provider_id) ->
         List.find_map
           (fun model_id ->
              let policy =
                Llm_provider.Capabilities.resolve_request_policy
                  ~wire
                  ~provider:(Llm_provider.Model_catalog.Declared_provider provider_id)
                  ~model_id
              in
              match Llm_provider.Capabilities.request_policy_catalog_answer policy with
              | Llm_provider.Capabilities.Model_row caps -> Some caps
              | Llm_provider.Capabilities.Provider_preset _
              | Llm_provider.Capabilities.No_catalog_answer -> None)
           candidates)
      providers
  in
  match from_provider_row with
  | Some _ as hit -> hit
  | None -> List.find_map Llm_provider.Capabilities.for_model_id candidates
;;

let client_row service ~model =
  match client_providers service with
  | [] -> None
  | _ :: _ as providers -> published_row ~providers model
;;

(* --- The rows that describe an account's models --- *)

let provider_of_account snapshot (account : Runtime_schema.provider) =
  match account.api_format, account.catalog_provider, Snapshot.find snapshot account.id with
  | Vertex_gemini_api, None, None -> gemini
  | Vertex_gemini_api, (Some _ | None), (Some _ | None)
  | ( ( Messages_api
      | Chat_completions_api
      | Ollama_api
      | Gemini_api
      | Codex_app_server_runtime
      | Claude_code_runtime
      | Acp_runtime )
    , _
    , _ ) -> Runtime_schema.catalog_provider_id account
;;

(* The account that goes by the name of the service says it for all of them: the
   others name that row. *)
let provider_of_service snapshot ~accounts name =
  List.find_opt
    (fun (account : Runtime_schema.provider) ->
       Option.is_none account.catalog_provider && String.equal account.id name)
    accounts
  |> Option.fold ~none:name ~some:(provider_of_account snapshot)
;;

(* --- What a service takes --- *)

(* The lookup also answers to a provider's aliases. An account speaks as the
   provider's id, so a service written as an alias has no account to answer
   it. *)
let knows snapshot : Runtime_service.t -> bool = function
  | Claude_code | Codex | Acp _ -> true
  | Http name ->
    Option.fold
      ~none:false
      ~some:(fun (entry : Snapshot.entry) -> String.equal entry.id name)
      (Snapshot.find snapshot name)
;;

let client_models service =
  Option.fold
    ~none:[]
    ~some:(fun (row : Runtime_model_services.t) -> row.models)
    (Runtime_model_services.find service)
;;

(* An official client can take less than the API behind it: Codex does. Only
   the rows that name the client speak for it. *)
let max_context snapshot ~accounts (service : Runtime_service.t) ~model =
  let of_provider provider model = Client.context_in_snapshot ~provider snapshot model in
  match service with
  | Claude_code -> Client.context_in_snapshot ~client:Claude_code snapshot model
  | Codex -> Client.context_in_snapshot ~client:Codex snapshot model
  | Http name -> of_provider (provider_of_service snapshot ~accounts name) model
  | Acp _ ->
    let listed =
      List.find_opt
        (fun (row : Runtime_model_services.client_model) -> String.equal row.id model)
        (client_models service)
    in
    (match Option.bind listed (fun row -> row.max_context) with
     | Some _ as window -> window
     | None ->
       let names = normalized_official_model_candidates model in
       List.find_map
         (fun ((_ : Llm_provider.Provider_kind.t), provider) ->
            List.find_map (of_provider provider) names)
         (client_providers service))
;;

(* An official client samples as it sees fit. *)
let recommended_temperature snapshot (account : Runtime_schema.provider) ~model =
  match Runtime_schema.service_of_provider account with
  | Http _ ->
    Client.recommended_temperature_in_snapshot
      ~provider:(provider_of_account snapshot account)
      snapshot
      model
  | Claude_code | Codex | Acp _ -> None
;;

module Snapshot = Llm_provider.Catalog_snapshot
module Client = Runtime_client_models
module Effort = Llm_provider.Reasoning_effort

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

let normalized_official_model_candidates (raw : string) : string list =
  let trimmed = String.trim raw in
  if trimmed = "" then []
  else
    let add_unique acc s =
      let s = String.trim s in
      if s = "" || List.exists (String.equal s) acc then acc else acc @ [ s ]
    in
    let prefixes =
      [ "kimi-code/"; "google/"; "anthropic/"; "openai/"; "mistral/"; "opencode_go/" ]
    in
    let suffixes =
      [ "-thinking"; "-highspeed"; "-xhigh"; "-high"; "-medium"; "-low"; "-max"; "-256k" ]
    in
    let base_forms =
      List.fold_left
        (fun acc prefix ->
           match strip_prefix_opt ~prefix trimmed with
           | Some stripped -> add_unique acc stripped
           | None -> acc)
        [ trimmed ]
        prefixes
    in
    let strip_all_suffixes form =
      let rec loop acc cur =
        match List.find_map (fun suffix -> strip_suffix_opt ~suffix cur) suffixes with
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

(* --- The rows that describe a client's models --- *)

(* The catalog's own id for Anthropic's API. The wire is called [anthropic];
   no provider row is. *)
let claude = "claude"

(* The catalog providers whose rows describe the models an official client
   runs, the nearest first. *)
let client_providers : Runtime_service.t -> (Llm_provider.Provider_kind.t * string) list = function
  | Claude_code -> [ Llm_provider.Provider_kind.Anthropic, claude ]
  | Codex ->
    [ Llm_provider.Provider_kind.OpenAI_compat, "openai-responses"
    ; Llm_provider.Provider_kind.OpenAI_compat, "openai"
    ]
  | Acp Antigravity ->
    [ Llm_provider.Provider_kind.Gemini, "gemini"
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
let max_context snapshot (service : Runtime_service.t) ~model =
  let of_provider provider model = Client.context_in_snapshot ~provider snapshot model in
  match service with
  | Claude_code -> Client.context_in_snapshot ~client:Claude_code snapshot model
  | Codex -> Client.context_in_snapshot ~client:Codex snapshot model
  | Http name -> of_provider name model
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
let recommended_temperature snapshot (service : Runtime_service.t) ~model =
  match service with
  | Http provider -> Client.recommended_temperature_in_snapshot ~provider snapshot model
  | Claude_code | Codex | Acp _ -> None
;;

let efforts snapshot (service : Runtime_service.t) ~model ~stated =
  let said in_catalog =
    match stated with
    | Some (_ : Effort.t list) -> stated
    | None -> in_catalog
  in
  match service with
  | Claude_code ->
    (* The client has a flag for each level it takes, so those bound any list.
       A model without a list takes them all but [none]: most models it runs
       always think, and the flag does not stop them. *)
    let said = said (Client.efforts_in_snapshot ~client:Claude_code snapshot model) in
    let takes effort =
      Runtime_claude_code.takes_effort effort
      &&
      match said with
      | Some levels -> List.exists (Effort.equal effort) levels
      | None -> not (Effort.equal effort None_)
    in
    Some (List.filter takes Effort.all)
  | Codex -> said (Client.efforts_in_snapshot ~client:Codex snapshot model)
  | Http name -> said (Client.efforts_in_snapshot ~provider:name snapshot model)
  | Acp _ -> stated
;;

module Schema = Runtime_schema
module Services = Runtime_model_services
module Client = Runtime_client_models
module Capabilities = Llm_provider.Capabilities
module Effort = Llm_provider.Reasoning_effort
module Provider = Llm_provider.Provider_config

type t =
  { efforts : Effort.t list option
  ; switch : bool
  }

type beside_levels =
  { support : bool
  ; control : bool
  }

let is_among levels level = List.exists (Effort.equal level) levels

(* --- What an account sends --- *)

(* A service nobody is connected to yet is asked about as the account a
   connection would make. *)
let account_to_make config service =
  Option.bind (Services.find service) (fun (row : Services.t) ->
    let entry : Runtime_new_account.entry =
      match row.way with
      | Key { variable; page = _; billing = _ } -> Key_variable variable
      | Login | Open -> Unstated
    in
    Runtime_new_account.of_service config row ~label:None entry
    |> Result.to_option
    |> Option.map Runtime_new_account.provider)
;;

(* The accounts that are on, or where none is, the ones that are off. *)
let accounts_of (config : Schema.config) service =
  let own =
    List.filter
      (fun account -> Runtime_service.equal (Schema.service_of_provider account) service)
      config.providers
  in
  match List.filter (fun (account : Schema.provider) -> account.enabled) own, own with
  | (_ :: _ as on), _ -> on
  | [], (_ :: _ as off) -> off
  | [], [] -> Option.to_list (account_to_make config service)
;;

(* The model as a step asks for it at one account, with the request that comes
   to. [None] for a step the loader refuses before there is a request. *)
let request_at snapshot orders service ~model account ~effort ~thinking =
  let open Option.Syntax in
  let* binding =
    Runtime_toml_orders.ask_account ~orders ~service account ~model ~effort ~thinking
    |> Result.to_option
  in
  let* spec = binding.spec in
  let spec = Runtime_binding_effort.apply binding spec in
  let+ request =
    Runtime_adapter.http_request ~declarations:snapshot account spec |> Result.to_option
  in
  spec, request
;;

let is_taken = function
  | None -> false
  | Some (spec, request) ->
    Option.is_none (Runtime_config_validation.thinking_refusal spec request)
;;

let capabilities_of (request : Runtime_adapter.http_request) =
  let capabilities, (_ : Provider.capability_source) =
    Provider.resolve_request_capabilities request.config
  in
  capabilities
;;

let states_control (capabilities : Capabilities.capabilities) =
  capabilities.thinking_control_format <> Capabilities.No_thinking_control
;;

(* Claude's API and Gemini's have a field of their own for a level, which goes
   out once the levels are listed. They turn thinking on and off by what the
   catalog says of the model, so a table that says a model nobody describes
   thinks has every request of it refused.

   A wire like OpenAI's has [reasoning_effort], and sends it when a thinking
   control is stated for the model.

   Kimi's API has no field for a level. Ollama's own takes a few of them in the
   place of its switch and fails on the others. *)
let needed_beside_levels (request : Runtime_adapter.http_request) =
  match request.config.kind with
  | Anthropic | Gemini -> Some { support = false; control = false }
  | OpenAI_compat | Glm ->
    Some { support = true; control = not (states_control (capabilities_of request)) }
  | Kimi | Ollama -> None
;;

(* --- What an account takes --- *)

let taken_by request_of =
  match request_of ~effort:None ~thinking:None with
  | None -> { efforts = None; switch = false }
  | Some ((spec : Schema.model_spec), (request : Runtime_adapter.http_request)) ->
    let capabilities = capabilities_of request in
    let listed = Option.value capabilities.accepted_reasoning_efforts ~default:[] in
    let takes level =
      is_among listed level && is_taken (request_of ~effort:(Some level) ~thinking:None)
    in
    (match List.filter takes Effort.all with
     | _ :: _ as levels -> { efforts = Some levels; switch = false }
     | [] ->
       let turns on = is_taken (request_of ~effort:None ~thinking:(Some on)) in
       (* A model that does not think takes both words, and neither is sent. *)
       let thinks = capabilities.supports_reasoning || states_control capabilities in
       let switch = thinks && turns true && turns false in
       let has_no_levels =
         switch
         || request.has_catalog_model_row
         || Option.equal Bool.equal spec.thinking_support (Some false)
         || Option.is_none (needed_beside_levels request)
       in
       { efforts = (if has_no_levels then Some [] else None); switch })
;;

(* A step that names no account may come to either. *)
let taken_by_both left right =
  { efforts =
      (match left.efforts, right.efforts with
       | Some left, Some right -> Some (List.filter (is_among right) left)
       | Some [], None | None, Some [] -> Some []
       | Some (_ :: _), None | None, (Some (_ :: _) | None) -> None)
  ; switch = left.switch && right.switch
  }
;;

(* --- What a service takes --- *)

let stated_levels (config : Schema.config) service ~model =
  let open Option.Syntax in
  let* table =
    List.find_opt
      (fun (table : Schema.service) -> Runtime_service.equal table.name service)
      config.orders.services
  in
  let* described = Schema.described_model table model in
  let* capabilities = described.spec.capabilities in
  capabilities.accepted_reasoning_efforts
;;

let at_service ?accounts snapshot (config : Schema.config) (service : Runtime_service.t) =
  let levels_of client ~model =
    match stated_levels config service ~model with
    | Some (_ : Effort.t list) as stated -> stated
    | None -> Client.efforts_in_snapshot ~client snapshot model
  in
  match service with
  | Claude_code ->
    fun ~model ->
      (* The client has a flag for each level it takes, so those bound any list.
         A model without a list takes them all but [none]: most models it runs
         always think, and the flag does not stop them. *)
      let is_said =
        match levels_of Client.Claude_code ~model with
        | Some levels -> is_among levels
        | None -> fun level -> not (Effort.equal level None_)
      in
      let takes level = Runtime_claude_code.takes_effort level && is_said level in
      { efforts = Some (List.filter takes Effort.all); switch = false }
  | Codex -> fun ~model -> { efforts = levels_of Client.Codex ~model; switch = false }
  | Acp _ -> fun ~model -> { efforts = stated_levels config service ~model; switch = false }
  | Http _ ->
    let accounts =
      match accounts with
      | Some accounts -> accounts
      | None -> accounts_of config service
    in
    fun ~model ->
      let taken account = taken_by (request_at snapshot config.orders service ~model account) in
      (match accounts with
       | [] -> { efforts = None; switch = false }
       | first :: rest ->
         List.fold_left
           (fun so_far account -> taken_by_both so_far (taken account))
           (taken first)
           rest)
;;

let beside_levels snapshot (config : Schema.config) (service : Runtime_service.t) ~model =
  match service with
  | Claude_code | Codex | Acp _ -> None
  | Http _ ->
    let untold = { config.orders with services = [] } in
    let needed account =
      Option.bind
        (request_at snapshot untold service ~model account ~effort:None ~thinking:None)
        (fun ((_ : Schema.model_spec), request) -> needed_beside_levels request)
    in
    (match List.map needed (accounts_of config service) with
     | [] -> None
     | first :: rest ->
       List.fold_left
         (fun left right ->
            match left, right with
            | Some left, Some right ->
              Some
                { support = left.support && right.support
                ; control = left.control || right.control
                }
            | Some _, None | None, (Some _ | None) -> None)
         first
         rest)
;;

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

type support =
  | Needed
  | Allowed
  | Refused

type beside_levels =
  { support : support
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
    match Runtime_new_account.of_service config row ~label:None entry with
    | Ok account -> Some (Runtime_new_account.provider account)
    | Error _ ->
      Log.Misc.warn "Cannot build a model-offer account for service %S"
        (Runtime_service.name service);
      None)
;;

(* On or off, and where there is none, the one to make. *)
let accounts_of (config : Schema.config) service =
  let is_own account = Runtime_service.equal (Schema.service_of_provider account) service in
  match List.filter is_own config.providers with
  | _ :: _ as own -> own
  | [] -> Option.to_list (account_to_make config service)
;;

(* The accounts that are on, or where none is, all of them. *)
let accounts_to_ask config service =
  let own = accounts_of config service in
  match List.filter (fun (account : Schema.provider) -> account.enabled) own with
  | _ :: _ as on -> on
  | [] -> own
;;

(* The model as a step asks for it at one account, with the request that comes
   to. [None] for a step the loader refuses before there is a request. *)
let request_at snapshot orders service ~model account ~effort ~thinking =
  let unavailable stage =
    if Option.is_none effort && Option.is_none thinking then
      Log.Misc.warn "Cannot determine thinking for model %S at account %S: %s"
        model account.Schema.id stage;
    None
  in
  match Runtime_toml_orders.ask_account ~orders ~service account ~model ~effort ~thinking with
  | Error _ -> unavailable "step refused"
  | Ok { spec = None; _ } -> unavailable "model specification missing"
  | Ok ({ spec = Some spec; _ } as binding) ->
    let spec = Runtime_binding_effort.apply binding spec in
    (match Runtime_adapter.http_request ~declarations:snapshot account spec with
     | Error _ -> unavailable "HTTP request construction failed"
     | Ok request -> Some (spec, request))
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

(* A wire like OpenAI's has one field for a level, [reasoning_effort], and these
   are the thinking controls that write it. *)
let sends_levels (capabilities : Capabilities.capabilities) =
  match capabilities.thinking_control_format with
  | Reasoning_effort | Reasoning_effort_default_on | Thinking_object -> true
  | No_thinking_control
  | Thinking_object_adaptive
  | Thinking_object_only
  | Chat_template_kwargs
  | Chat_template_token (_ : string)
  | Ollama_think
  | Reasoning_enabled -> false
;;

(* Claude's API and Gemini's have a field of their own for a level, which goes
   out once the levels are listed. How Claude's is told to think is the
   catalog's to say of each model. Where it does not, a step that asks for a
   level is refused as long as the table says that the model thinks.

   Kimi's API has no field for a level. Ollama's own takes a few of them in the
   place of its switch and fails on the others. *)
let needed_beside_levels (request : Runtime_adapter.http_request) =
  match request.config.kind with
  | Anthropic ->
    let support =
      match Provider.anthropic_thinking_control request.config with
      | Some (_ : Capabilities.anthropic_thinking_control) -> Allowed
      | None -> Refused
    in
    Some { support; control = false }
  | Gemini -> Some { support = Allowed; control = false }
  | OpenAI_compat | Glm ->
    Some { support = Needed; control = not (sends_levels (capabilities_of request)) }
  | Kimi | Ollama -> None
;;

(* Nobody says which levels the model takes, and a request of it has a field for
   one. A row of the catalog does say so of a model that does not think, and of
   one whose thinking control sends no level. *)
let is_unsaid (spec : Schema.model_spec) (request : Runtime_adapter.http_request) =
  match spec.thinking_support, needed_beside_levels request with
  | Some false, (Some _ | None) | (Some true | None), None -> false
  | (Some true | None), Some { control; support = _ } ->
    let capabilities = capabilities_of request in
    (not request.has_catalog_model_row)
    || (capabilities.supports_reasoning
        && Option.is_none capabilities.accepted_reasoning_efforts
        && not control)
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
       { efforts = (if (not switch) && is_unsaid spec request then None else Some []); switch })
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

let taken_by_either left right =
  { efforts =
      (match left.efforts, right.efforts with
       | Some left, Some right ->
         Some (List.filter (fun level -> is_among left level || is_among right level) Effort.all)
       | Some (_ : Effort.t list), None | None, (Some _ | None) -> None)
  ; switch = left.switch || right.switch
  }
;;

let taken_by_accounts together snapshot (config : Schema.config) service accounts ~model =
  let taken account = taken_by (request_at snapshot config.orders service ~model account) in
  match accounts with
  | [] -> { efforts = None; switch = false }
  | first :: rest ->
    List.fold_left
      (fun so_far account -> together so_far (taken account))
      (taken first)
      rest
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
      | None -> accounts_to_ask config service
    in
    taken_by_accounts taken_by_both snapshot config service accounts
;;

let levels_of_step snapshot config (step : Schema.order_step) ~answered_by =
  let { efforts; switch = _ } =
    match step.service, answered_by with
    | Http _, [] ->
      taken_by_accounts
        taken_by_either
        snapshot
        config
        step.service
        (accounts_of config step.service)
        ~model:step.model
    | Http _, _ :: _ | (Claude_code | Codex | Acp _), ([] | _ :: _) ->
      at_service ~accounts:answered_by snapshot config step.service ~model:step.model
  in
  efforts
;;

(* The table of a model speaks to every account of its service. *)
let needed_by_both left right =
  { support =
      (match left.support, right.support with
       | Refused, (Refused | Needed | Allowed) | (Needed | Allowed), Refused -> Refused
       | Needed, (Needed | Allowed) | Allowed, Needed -> Needed
       | Allowed, Allowed -> Allowed)
  ; control = left.control || right.control
  }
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
    (match List.map needed (accounts_to_ask config service) with
     | [] -> None
     | first :: rest ->
       List.fold_left
         (fun so_far needed ->
            let open Option.Syntax in
            let* so_far = so_far in
            let+ needed = needed in
            needed_by_both so_far needed)
         first
         rest)
;;

(* Neither the catalog nor a file has a row under this name. *)
let unknown_model = "a model nobody lists"

let efforts_of_unknown_model snapshot config (service : Runtime_service.t) =
  let { efforts; switch = _ } = at_service snapshot config service ~model:unknown_model in
  match service, efforts with
  | Http _, Some [] ->
    let can_be_stated =
      Option.is_some (beside_levels snapshot config service ~model:unknown_model)
    in
    if can_be_stated then None else efforts
  | Http _, (Some (_ :: _) | None) | (Claude_code | Codex | Acp _), (Some _ | None) -> efforts
;;

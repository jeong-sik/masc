module Schema = Runtime_schema
module Services = Runtime_model_services
module Client = Runtime_client_models
module Capabilities = Llm_provider.Capabilities
module Effort = Llm_provider.Reasoning_effort
module Provider = Llm_provider.Provider_config
open Result.Syntax

type levels =
  | Takes of Effort.t list
  | Unsaid
  | Unasked of string

type t =
  { efforts : levels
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

let levels_of_list = function
  | Some levels -> Takes levels
  | None -> Unsaid
;;

let offered = function
  | Takes levels -> Some levels
  | Unsaid -> None
  | Unasked (_ : string) -> Some []
;;

(* --- What an account sends --- *)

(* A service nobody is connected to yet is asked about as the account a
   connection would make. *)
let account_to_make config (row : Services.t) =
  let entry : Runtime_new_account.entry =
    match row.way with
    | Key { variable; page = _; billing = _ } -> Key_variable variable
    | Login | Open -> Unstated
  in
  let+ made = Runtime_new_account.of_service config row ~label:None entry in
  Runtime_new_account.provider made
;;

(* On or off, and where there is none, the one to make. *)
let accounts_of (config : Schema.config) service =
  let is_own account = Runtime_service.equal (Schema.service_of_provider account) service in
  match List.filter is_own config.providers with
  | _ :: _ as own -> Ok own
  | [] ->
    (match Services.find service with
     | None -> Ok []
     | Some row ->
       let+ account = account_to_make config row in
       [ account ])
;;

(* The accounts that are on, or where none is, all of them. *)
let accounts_to_ask config service =
  let+ own = accounts_of config service in
  match List.filter (fun (account : Schema.provider) -> account.enabled) own with
  | _ :: _ as on -> on
  | [] -> own
;;

(* The model as a step asks for it at one account, with the request that comes
   to. An error for a step the loader refuses before there is a request. *)
let request_at snapshot orders service ~model (account : Schema.provider) ~effort ~thinking =
  let* binding =
    Runtime_toml_orders.ask_account ~orders ~service account ~model ~effort ~thinking
    |> Result.map_error Runtime_toml_base.text_of_errors
  in
  let+ request = Runtime_adapter.http_request ~declarations:snapshot account binding.spec in
  binding.spec, request
;;

(* At an account that has a request for the model. An error once the step states
   thinking is the word of the table that the model does none. *)
let is_taken = function
  | Error (_ : string) -> false
  | Ok (spec, request) ->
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

(* [levels] are the ones that nothing rules out. They are what the model takes
   once somebody [said] which. *)
type answer =
  { levels : Effort.t list
  ; said : bool
  ; turns : bool
  }

let taken_by request_of =
  let+ (spec : Schema.model_spec), (request : Runtime_adapter.http_request) =
    request_of ~effort:None ~thinking:None
  in
  let capabilities = capabilities_of request in
  let listed = Option.value capabilities.accepted_reasoning_efforts ~default:[] in
  let takes level =
    is_among listed level && is_taken (request_of ~effort:(Some level) ~thinking:None)
  in
  match List.filter takes Effort.all with
  | _ :: _ as levels -> { levels; said = true; turns = false }
  | [] ->
    let can_turn on = is_taken (request_of ~effort:None ~thinking:(Some on)) in
    (* A model that does not think takes both words, and neither is sent. *)
    let thinks = capabilities.supports_reasoning || states_control capabilities in
    let turns = thinks && can_turn true && can_turn false in
    if (not turns) && is_unsaid spec request
    then { levels = Effort.all; said = false; turns }
    else { levels = []; said = true; turns }
;;

(* A step that names no account may come to either. *)
let taken_by_both left right =
  { levels = List.filter (is_among right.levels) left.levels
  ; said = left.said && right.said
  ; turns = left.turns && right.turns
  }
;;

let taken_by_either left right =
  let takes level = is_among left.levels level || is_among right.levels level in
  { levels = List.filter takes Effort.all
  ; said = left.said && right.said
  ; turns = left.turns || right.turns
  }
;;

(* No step gets through an account that has no request for the model, so the
   others decide. Where none has, the first says why. *)
let answers_of ask accounts =
  let* accounts = accounts in
  let answer account =
    match ask account with
    | Ok answer -> Either.Left answer
    | Error (reason : string) -> Either.Right reason
  in
  match List.partition_map answer accounts with
  | [], reason :: _ -> Error reason
  | answers, _ -> Ok answers
;;

let taken_by_accounts together snapshot (config : Schema.config) service accounts ~model =
  let ask account = taken_by (request_at snapshot config.orders service ~model account) in
  match answers_of ask accounts with
  | Error reason -> { efforts = Unasked reason; switch = false }
  | Ok [] -> { efforts = Unsaid; switch = false }
  | Ok (first :: rest) ->
    let { levels; said; turns } = List.fold_left together first rest in
    let is_known = said || List.is_empty levels in
    { efforts = (if is_known then Takes levels else Unsaid); switch = turns }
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
      let takes level = Runtime_claude_command.takes_effort level && is_said level in
      { efforts = Takes (List.filter takes Effort.all); switch = false }
  | Codex ->
    fun ~model -> { efforts = levels_of_list (levels_of Client.Codex ~model); switch = false }
  | Acp _ ->
    fun ~model -> { efforts = levels_of_list (stated_levels config service ~model); switch = false }
  | Http _ ->
    let accounts =
      match accounts with
      | Some accounts -> Ok accounts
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

let no_field =
  "its levels can be stated only where every account of this service calls an API that has a \
   field for each of them"
;;

let beside_levels snapshot (config : Schema.config) (service : Runtime_service.t) ~model =
  match service with
  | Claude_code | Codex | Acp _ -> Error no_field
  | Http _ ->
    let untold = { config.orders with services = [] } in
    let ask account =
      let+ (_ : Schema.model_spec), request =
        request_at snapshot untold service ~model account ~effort:None ~thinking:None
      in
      needed_beside_levels request
    in
    let* needed = answers_of ask (accounts_to_ask config service) in
    (match needed with
     | [] -> Error no_field
     | first :: rest ->
       List.fold_left
         (fun so_far needed ->
            let open Option.Syntax in
            let* so_far = so_far in
            let+ needed = needed in
            needed_by_both so_far needed)
         first
         rest
       |> Option.to_result ~none:no_field)
;;

(* An account can have a narrower catalog even after the current service
   table overrides it. Check each request without that table. The absence of
   an answer from an account is not evidence that the list is open. *)
let unverified_efforts snapshot (config : Schema.config) service ~model =
  match service, stated_levels config service ~model with
  | Http _, Some (_ :: _ as declared) ->
    let untold = { config.orders with services = [] } in
    let open_at account =
      match request_at snapshot untold service ~model account ~effort:None ~thinking:None with
      | Error _ -> false
      | Ok (spec, request) ->
        is_unsaid spec request
        && Option.is_none (capabilities_of request).accepted_reasoning_efforts
    in
    (match accounts_to_ask config service with
     | Ok (_ :: _ as accounts) when List.for_all open_at accounts -> Some declared
     | Ok _ | Error _ -> None)
  | Http _, (Some [] | None)
  | (Claude_code | Codex | Acp _), (Some _ | None) -> None
;;

(* Neither the catalog nor a file has a row under this name. *)
let unknown_model = "a model nobody lists"

let efforts_of_unknown_model snapshot config (service : Runtime_service.t) =
  let { efforts; switch = _ } = at_service snapshot config service ~model:unknown_model in
  match service, efforts with
  | Http _, Takes [] ->
    (match beside_levels snapshot config service ~model:unknown_model with
     | Ok (_ : beside_levels) -> Unsaid
     | Error (_ : string) -> efforts)
  | Http _, (Takes (_ :: _) | Unsaid | Unasked _)
  | (Claude_code | Codex | Acp _), (Takes _ | Unsaid | Unasked _) -> efforts
;;

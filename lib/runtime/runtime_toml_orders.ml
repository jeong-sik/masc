open Runtime_toml_base
module Schema = Runtime_schema
module Services = Runtime_toml_services
module Number = Runtime_number_key
module Names = Set.Make (String)
module Runtimes = Map.Make (String)

let ( let* ) = Result.bind
let orders_key = "orders"
let max_context_key = Number.(name Max_context)
let orders_path = Ns.(path Runtime) orders_key

let steps_key = "steps"
let order_path id = dotted [ orders_path; Toml_line_editor.render_key id ]

(* Steps are counted from 1, as the screen numbers them. *)
let step_path ~order index = dotted [ order_path order; steps_key; Int.to_string (index + 1) ]

let max_context_of ~path tbl =
  Runtime_toml_providers.positive_int_opt_field ~path ~key:max_context_key tbl
;;

(* --- Steps --- *)

let service_key = "service"
let model_key = "model"
let effort_key = "effort"
let thinking_key = "thinking"
let step_keys = [ service_key; model_key; effort_key; thinking_key; Services.accounts_key ]

(* The other values a step sends, by the record that carries each. *)
let model_value_keys =
  Number.
    [ "preserve-thinking"
    ; name Temperature
    ; name Top_p
    ; name Top_k
    ; name Min_p
    ; name Context_rollover_threshold
    ; name Tail_window_messages
    ; name Compaction_keep_ratio
    ; name Agent_compaction_threshold
    ; name Explicit_context_cache_ttl_s
    ]
;;

let binding_value_keys =
  Number.
    [ "disable-parallel-tool-use"
    ; "cache-retention"
    ; "provider-only"
    ; "provider-ignore"
    ; name Max_tokens
    ; "keep-alive"
    ; name Num_ctx
    ; name Repeat_penalty
    ; name Repeat_last_n
    ; "return-progress"
    ]
;;

let request_keys = model_value_keys @ binding_value_keys

(* What MASC itself does with a conversation that an official client holds. The
   client writes its own requests, and a turn that brings it a temperature is
   refused. *)
let client_value_keys =
  Number.
    [ name Context_rollover_threshold
    ; name Tail_window_messages
    ; name Compaction_keep_ratio
    ; name Agent_compaction_threshold
    ]
;;

let request_value_refusals ~path (service : Runtime_service.t) fields =
  match service with
  | Http _ -> []
  | Claude_code | Codex | Acp _ ->
    List.concat_map
      (fun (key, _) ->
         if List.mem key request_keys && not (List.mem key client_value_keys)
         then
           error
             (dotted [ path; key ])
             (Printf.sprintf
                "%s writes its own requests and takes no %s; leave it out of the step"
                (Runtime_service.name service)
                key)
         else [])
      fields
;;

let request_value ~path : Otoml.t -> (Schema.request_value, parse_error list) result = function
  | TomlString text -> Ok (Text text)
  | TomlInteger number -> Ok (Whole number)
  | TomlFloat number -> Ok (Fraction number)
  | TomlBoolean flag -> Ok (Flag flag)
  | TomlArray _ as array ->
    (match Otoml.get_array Otoml.get_string array with
     | texts -> Ok (Texts texts)
     | exception Otoml.Type_error detail ->
       Error (error path ("expected an array of strings; got " ^ detail)))
  | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _ | TomlLocalTime _
  | TomlTable _ | TomlInlineTable _ | TomlTableArray _ -> Error (error path "expected a value")
;;

let as_taken ~key (value : Schema.request_value) : Schema.request_value =
  let literal =
    List.find_map (fun table -> Number.in_table table key) [ Number.Model; Binding ]
    |> Option.map Number.literal
  in
  match value, literal with
  | Whole number, Some (Fractional_literal | Either_literal) -> Fraction (Float.of_int number)
  | Whole _, (Some Whole_literal | None)
  | (Text _ | Fraction _ | Flag _ | Texts _), (Some _ | None) -> value
;;

type stated =
  { path : string
  ; step : Schema.order_step
  ; model_values : Schema.model_spec
  ; binding_values : Schema.binding
  }

(* An effort says how hard to think, and [none] says not to. A switch that
   says the opposite would win over it without a word. *)
let reasoning_contradiction ~effort ~thinking =
  match (effort : Llm_provider.Reasoning_effort.t option), thinking with
  | Some None_, Some true
  | Some (Minimal | Low | Medium | High | XHigh | Max | Ultra), Some false -> true
  | Some None_, (Some false | None)
  | Some (Minimal | Low | Medium | High | XHigh | Max | Ultra), (Some true | None)
  | None, (Some _ | None) -> false
;;

let parse_step ~providers ~path value =
  let* fields = table_fields ~path ~what:"a step" value in
  let* () = only_keys ~path (step_keys @ request_keys) fields in
  let text key message = required_non_empty_string value ~path ~key ~message in
  let* service = text service_key "a step names the service that answers it" in
  let* model = text model_key "a step names the model that answers it" in
  let service = Runtime_service.of_name service in
  let* effort =
    let* raw = typed_find "a string" path value effort_key Otoml.get_string in
    match raw with
    | None -> Ok None
    | Some raw ->
      Result.map Option.some (Runtime_toml_bindings.parse_effort_string ~path ~key:effort_key raw)
  in
  let* thinking = typed_find "a boolean" path value thinking_key Otoml.get_boolean in
  let* () =
    match service, thinking with
    | (Claude_code | Codex | Acp _), Some _ ->
      Error
        (error
           (dotted [ path; thinking_key ])
           (Printf.sprintf
              "%s takes no thinking switch; state its effort instead"
              (Runtime_service.name service)))
    | (Claude_code | Codex | Acp _), None | Http _, (Some _ | None) -> Ok ()
  in
  let* () = no_errors (request_value_refusals ~path service fields) in
  let* () =
    if reasoning_contradiction ~effort ~thinking
    then
      Error
        (error
           (dotted [ path; thinking_key ])
           "one of effort and thinking turns reasoning on and the other turns it off; keep one")
    else Ok ()
  in
  let* accounts = Services.account_names ~path ~providers ~service value in
  let* () =
    match accounts with
    | Some [] ->
      Error
        (error
           (dotted [ path; Services.accounts_key ])
           "name the accounts of this step, one at least, or leave the key out to use the accounts \
            of the service")
    | Some (_ :: _) | None -> Ok ()
  in
  let valued keys = List.filter (fun (key, _) -> List.mem key keys) fields in
  let* request =
    partition_results
      (List.map
         (fun (key, value) ->
            Result.map
              (fun value -> key, as_taken ~key value)
              (request_value ~path:(dotted [ path; key ]) value))
         (valued request_keys))
  in
  let* model_values =
    Result.bind
      (Runtime_toml_models.parse_model_row ~path model (Otoml.TomlTable (valued model_value_keys)))
      (single_row ~path)
  in
  let* binding_values =
    Result.bind
      (Runtime_toml_bindings.parse_binding_row
         ~path
         ~table_key:None
         (Runtime_service.name service)
         model
         (Otoml.TomlTable (valued binding_value_keys)))
      (single_row ~path)
  in
  Ok
    { path
    ; step =
        { service
        ; model
        ; effort
        ; thinking
        ; accounts
        ; request = List.sort (fun (left, _) (right, _) -> String.compare left right) request
        }
    ; model_values
    ; binding_values
    }
;;

let value_of_request : Schema.request_value -> Toml_line_editor.value = function
  | Text text -> String text
  | Whole number -> Int number
  | Fraction number -> Float number
  | Flag flag -> Bool flag
  | Texts texts -> String_list texts
;;

let row_of_step (step : Schema.order_step) : (string * Toml_line_editor.value) list =
  let stated key write = Option.fold ~none:[] ~some:(fun value -> [ key, write value ]) in
  [ service_key, Toml_line_editor.String (Runtime_service.name step.service)
  ; model_key, Toml_line_editor.String step.model
  ]
  @ stated
      effort_key
      (fun effort -> Toml_line_editor.String (Llm_provider.Reasoning_effort.to_string effort))
      step.effort
  @ stated thinking_key (fun switch -> Toml_line_editor.Bool switch) step.thinking
  @ stated Services.accounts_key (fun accounts -> Toml_line_editor.String_list accounts) step.accounts
  @ List.map (fun (key, value) -> key, value_of_request value) step.request
;;

(* --- Orders --- *)

type stated_order =
  { id : string
  ; path : string
  ; steps : stated list
  ; max_context : int option
  }

let parse_order ~providers (id, value) =
  let path = order_path id in
  let* () =
    if String.equal (String.trim id) "" then Error (error path "an order needs a name") else Ok ()
  in
  let* fields = table_fields ~path ~what:"an order" value in
  let* () = only_keys ~path [ steps_key; max_context_key ] fields in
  let* max_context = max_context_of ~path value in
  let steps_path = dotted [ path; steps_key ] in
  let* steps = typed_find "an array of tables" path value steps_key (Otoml.get_array Fun.id) in
  match steps with
  | None | Some [] -> Error (error steps_path "an order lists its steps, one at least")
  | Some (_ :: _ as steps) ->
    let* steps =
      partition_results
        (List.mapi (fun index step -> parse_step ~providers ~path:(step_path ~order:id index) step) steps)
    in
    Ok { id; path; steps; max_context }
;;

let parse_orders ~providers toml =
  match Otoml.find_opt toml Fun.id [ Ns.(key Runtime); orders_key ] with
  | None -> Ok []
  | Some value ->
    let* fields = table_fields ~path:orders_path ~what:"[runtime.orders]" value in
    partition_results (List.map (parse_order ~providers) fields)
;;

(* --- Runtimes --- *)

let value_text : Schema.request_value -> string = function
  | Text text -> text
  | Whole number -> Int.to_string number
  | Fraction number -> Printf.sprintf "%.15g" number
  | Flag flag -> Bool.to_string flag
  | Texts texts -> String.concat "-" texts
;;

(* What the step asks for, spelled into the second half of its runtimes' ids:
   two steps that ask alike share their runtimes. [window] is the one the order
   states for itself. *)
let model_id_of_step ~window (step : Schema.order_step) =
  let stated key text = Option.fold ~none:[] ~some:(fun value -> [ key; text value ]) in
  Runtime_binding_key.model_id_of_name
    (String.concat
       "-"
       ((step.model :: Option.to_list (Option.map Llm_provider.Reasoning_effort.to_string step.effort))
        @ stated thinking_key Bool.to_string step.thinking
        @ stated max_context_key Int.to_string window
        @ List.concat_map (fun (key, value) -> [ key; value_text value ]) step.request))
;;

(* The narrower of two windows, where either may be unstated. *)
let narrower left right =
  match left, right with
  | Some left, Some right -> Some (Int.min left right)
  | (Some _ as window), None | None, window -> window
;;

(* The service's table says whether the model can reason; a step cannot ask it
   of one that does not. *)
let reasoning_refusals ~path ~(facts : Schema.model_spec) (step : Schema.order_step) =
  let refuse key =
    error
      (dotted [ path; key ])
      (Printf.sprintf
         "asks the model to reason, and %s says it does not"
         (dotted [ Services.model_path step.service step.model; Services.thinking_support_key ]))
  in
  match facts.thinking_support, step.effort, step.thinking with
  | Some false, Some (Minimal | Low | Medium | High | XHigh | Max | Ultra), _ -> refuse effort_key
  | Some false, (Some None_ | None), Some true -> refuse thinking_key
  | Some false, (Some None_ | None), (Some false | None) | (Some true | None), _, _ -> []
;;

let binding_of_account ~cap ~described ~model_id stated (provider : Schema.provider) =
  let { path; step; model_values; binding_values } = stated in
  (* An undescribed model is the catalog's to describe. An official client
     hands its tools to the model itself, and an HTTP answer reads the catalog
     row. *)
  let facts =
    match (described : Schema.service_model option) with
    | None -> { model_values with tools_support = true }
    | Some model ->
      (match step.service with
       | Http _ -> model.spec
       | Claude_code | Codex | Acp _ -> { model.spec with tools_support = true })
  in
  let* () =
    no_errors
      (reasoning_refusals ~path ~facts step
       @ Runtime_toml_models.sampling_capability_errors
           ~path
           ~described_at:(Services.model_path step.service step.model)
           ~capabilities:facts.capabilities
           ~top_k:model_values.top_k
           ~min_p:model_values.min_p
       @ Runtime_toml_bindings.ollama_only_refusals ~path provider binding_values)
  in
  let effort, switch = Schema.reasoning_of_step step in
  let spec =
    { model_values with
      id = model_id
    ; table_id = model_id
    ; api_name = step.model
    ; tools_support = facts.tools_support
    ; streaming = facts.streaming
    ; capabilities = facts.capabilities
    ; max_context = facts.max_context
    ; thinking_support = facts.thinking_support
    ; thinking_control =
        (match switch, effort with
         | Some on, (Some _ | None) -> Switched on
         | None, Some _ -> As_supported
         (* A step that says nothing about reasoning leaves it to the service,
            and says so: a wire that reasons on its own refuses silence. *)
         | None, None -> Uncontrolled)
    }
  in
  Ok
    { binding_values with
      provider_id = provider.id
    ; model_id
    ; max_context = narrower cap (narrower provider.max_context facts.max_context)
    ; price_input = Option.bind described (fun model -> model.price_input)
    ; price_output = Option.bind described (fun model -> model.price_output)
    ; effort
    ; spec = Some spec
    }
;;

(* The runtimes made so far, newest first, and by id the step that made each. *)
type made =
  { rev_bindings : Schema.binding list
  ; by_id : (Schema.binding * string) Runtimes.t
  }

(* Two steps that spell one id ask for one runtime. Two that ask for
   different things under one id would leave the walk calling whichever came
   first. *)
let add_binding ~declared_ids ~path made (binding : Schema.binding) =
  let id = Schema.binding_key binding in
  if Names.mem id declared_ids
  then Error (error path (Printf.sprintf "runtime %S is also a table of this file" id))
  else (
    match Runtimes.find_opt id made.by_id with
    | None ->
      Ok
        { rev_bindings = binding :: made.rev_bindings
        ; by_id = Runtimes.add id (binding, path) made.by_id
        }
    | Some (earlier, _) when Schema.equal_binding earlier binding -> Ok made
    | Some (_, made_by) ->
      Error
        (error path (Printf.sprintf "comes to runtime %S, which %s asks for with other values" id made_by)))
;;

(* The accounts of a step, in the order they are called. *)
let answering ~services { path; step; _ } =
  match Schema.accounts_of_step ~services step with
  | Nobody -> Ok []
  | Only account -> Ok [ account ]
  | In_order accounts -> Ok accounts
  | Undecided several ->
    Error
      (error
         path
         (Printf.sprintf
            "accounts %s all answer for %S; [%s] has to say which of them answer, in order: %s = \
             [...]"
            (String.concat ", " several)
            (Runtime_service.name step.service)
            (Services.service_path step.service)
            Services.accounts_key))
;;

(* A step that names its accounts is called as it is written. The accounts of
   a service are entered where the service says. *)
let start_of (step : Schema.order_step) (service : Schema.service option) =
  match step.accounts, service with
  | None, Some service -> service.start
  | Some _, (Some _ | None) | None, None -> Runtime_lane.Fixed
;;

let expand_step ~providers ~services ~declared_ids ~window ~cap (made, walked) stated =
  let { path; step; _ } = stated in
  let service =
    List.find_opt
      (fun (service : Schema.service) -> Runtime_service.equal service.name step.service)
      services
  in
  let* accounts = answering ~services stated in
  let described =
    Option.bind service (fun service -> Schema.described_model service step.model)
  in
  let model_id = model_id_of_step ~window step in
  (* The accounts are asked the same thing, so the first refusal speaks for
     the step. *)
  let* made =
    providers
    |> List.filter (fun (provider : Schema.provider) -> List.mem provider.id accounts)
    |> List.fold_left
         (fun made provider ->
            let* made = made in
            let* binding = binding_of_account ~cap ~described ~model_id stated provider in
            add_binding ~declared_ids ~path made binding)
         (Ok made)
  in
  (* A walk calls a runtime once, so an account an earlier step already
     called with the same model is left out here. *)
  let calls =
    List.map
      (fun account ->
         { Schema.account
         ; runtime_id = Runtime_binding_key.make ~provider_id:account ~model_id
         })
      accounts
    |> List.filter (fun (call : Schema.step_call) -> not (Names.mem call.runtime_id walked))
  in
  let walked =
    List.fold_left (fun walked (call : Schema.step_call) -> Names.add call.runtime_id walked) walked calls
  in
  Ok ((made, walked), { Schema.step; start = start_of step service; calls })
;;

(* Each step in turn, with what the steps before it came to. *)
let rec in_turn step state done_ = function
  | [] -> Ok (state, List.rev done_)
  | next :: rest ->
    let* state, made = step state next in
    in_turn step state (made :: done_) rest
;;

let expand_order ~expand_step ~context_cap made { id; path; steps; max_context } =
  let cap =
    match max_context with
    | Some _ as own -> own
    | None -> context_cap
  in
  let* (made, _), steps =
    in_turn (expand_step ~window:max_context ~cap) (made, Names.empty) [] steps
  in
  if List.for_all (fun (answered : Schema.answered_step) -> List.is_empty answered.calls) steps
  then
    Error
      (error
         path
         (Printf.sprintf
            "no account that is on answers any step; connect or turn on one of %s"
            (List.map
               (fun (answered : Schema.answered_step) -> Runtime_service.name answered.step.service)
               steps
             |> List.sort_uniq String.compare
             |> String.concat ", ")))
  else Ok (made, { Schema.id; steps; max_context })
;;

type expansion =
  { orders : Schema.orders
  ; bindings : Schema.binding list
  }

let expand ~providers ~declared_bindings toml =
  let runtime_has key = Option.is_some (Otoml.find_opt toml Fun.id [ Ns.(key Runtime); key ]) in
  let* () =
    if runtime_has orders_key || runtime_has Services.services_key
    then no_errors (Services.client_name_refusals ~providers)
    else Ok ()
  in
  let* services = Services.parse ~providers toml in
  let* context_cap =
    match Otoml.find_opt toml Fun.id [ Ns.(key Runtime) ] with
    | None -> Ok None
    | Some table -> max_context_of ~path:(Ns.key Ns.Runtime) table
  in
  let* stated = parse_orders ~providers toml in
  let* () =
    match context_cap, stated with
    | Some _, [] ->
      Error
        (error
           (Ns.(path Runtime) max_context_key)
           "caps the window of [runtime.orders], and the file has none")
    | Some _, _ :: _ | None, _ -> Ok ()
  in
  let declared_ids = Names.of_list (List.map Schema.binding_key declared_bindings) in
  let* made, declared =
    in_turn
      (expand_order ~expand_step:(expand_step ~providers ~services ~declared_ids) ~context_cap)
      { rev_bindings = []; by_id = Runtimes.empty }
      []
      stated
  in
  Ok
    { orders = { declared; services; context_cap }
    ; bindings = List.rev made.rev_bindings
    }
;;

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

type stated =
  { path : string
  ; step : Schema.order_step
    (** As the file states it: [start] and [runtime_ids] come from the
        accounts, later. *)
  ; model_values : Schema.model_spec
  ; binding_values : Schema.binding
  }

let parse_step ~providers ~path value =
  let* fields = table_fields ~path ~what:"a step" value in
  let* () = only_keys ~path (step_keys @ model_value_keys @ binding_value_keys) fields in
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
  let* accounts = Services.account_names ~path ~providers ~service value in
  let valued keys = List.filter (fun (key, _) -> List.mem key keys) fields in
  let* request =
    partition_results
      (List.map
         (fun (key, value) ->
            Result.map
              (fun value -> key, value)
              (request_value ~path:(dotted [ path; key ]) value))
         (valued (model_value_keys @ binding_value_keys)))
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
        ; start = Runtime_lane.Fixed
        ; runtime_ids = []
        }
    ; model_values
    ; binding_values
    }
;;

(* --- Orders --- *)

let steps_key = "steps"

type stated_order =
  { id : string
  ; path : string
  ; steps : stated list
  ; max_context : int option
  }

let parse_order ~providers (id, value) =
  let path = dotted [ orders_path; Toml_line_editor.render_key id ] in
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
    (* Steps are counted from 1, as the screen numbers them. *)
    let* steps =
      partition_results
        (List.mapi
           (fun index step ->
              parse_step ~providers ~path:(dotted [ steps_path; Int.to_string (index + 1) ]) step)
           steps)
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

let id_text text =
  String.map
    (function
      | ('A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '.' | '_' | '-') as kept -> kept
      | _ -> '-')
    text
;;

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
  id_text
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
      (Runtime_toml_models.sampling_capability_errors
         ~path
         ~capabilities:facts.capabilities
         ~top_k:model_values.top_k
         ~min_p:model_values.min_p)
  in
  let spec =
    { model_values with
      id = model_id
    ; table_id = model_id
    ; api_name = step.model
    ; tools_support = facts.tools_support
    ; streaming = facts.streaming
    ; capabilities = facts.capabilities
    ; max_context = facts.max_context
    ; thinking_support =
        (match step.thinking with
         | Some _ as switch -> switch
         | None -> facts.thinking_support)
      (* A step that says nothing about reasoning leaves it to the service,
         and says so: a wire that reasons on its own refuses silence. *)
    ; reasoning_uncontrolled = Option.is_none step.effort && Option.is_none step.thinking
    }
  in
  Ok
    { binding_values with
      provider_id = provider.id
    ; model_id
    ; max_context = narrower cap (narrower provider.max_context facts.max_context)
    ; max_concurrent = provider.max_concurrent
    ; price_input = Option.bind described (fun model -> model.price_input)
    ; price_output = Option.bind described (fun model -> model.price_output)
    ; effort = step.effort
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

(* The accounts of a step, and where a walk enters them. *)
let answering ~service { path; step; _ } =
  match step.accounts, (service : Services.t option) with
  | Some accounts, _ -> Ok (accounts, Runtime_lane.Fixed)
  | None, None -> Ok ([], Runtime_lane.Fixed)
  | None, Some { service; unstated = [] } -> Ok (service.accounts, service.start)
  | None, Some { service = { name; _ }; unstated = _ :: _ as unstated } ->
    let name = Runtime_service.name name in
    Error
      (error
         path
         (Printf.sprintf
            "accounts %s all answer for %S; [%s] has to say which of them answer, in order: %s = \
             [...]"
            (String.concat ", " unstated)
            name
            (dotted
               [ Ns.(path Runtime) Services.services_key; Toml_line_editor.render_key name ])
            Services.accounts_key))
;;

let expand_step ~providers ~services ~declared_ids ~window ~cap (made, walked) stated =
  let { path; step; _ } = stated in
  let service =
    List.find_opt
      (fun (known : Services.t) -> Runtime_service.equal known.service.name step.service)
      services
  in
  let* accounts, start = answering ~service stated in
  let described =
    Option.bind service (fun (known : Services.t) ->
      List.find_opt
        (fun (model : Schema.service_model) -> String.equal model.spec.api_name step.model)
        known.service.models)
  in
  let model_id = model_id_of_step ~window step in
  let* bindings =
    providers
    |> List.filter (fun (provider : Schema.provider) -> List.mem provider.id accounts)
    |> List.map (binding_of_account ~cap ~described ~model_id stated)
    |> partition_results
  in
  let* made =
    List.fold_left
      (fun made binding -> Result.bind made (fun made -> add_binding ~declared_ids ~path made binding))
      (Ok made)
      bindings
  in
  (* A walk calls a runtime once, so an account an earlier step already
     called with the same model is left out here. *)
  let runtime_ids =
    List.map (fun provider_id -> Runtime_binding_key.make ~provider_id ~model_id) accounts
    |> List.filter (fun id -> not (Names.mem id walked))
  in
  Ok ((made, Names.add_seq (List.to_seq runtime_ids) walked), { step with start; runtime_ids })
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
  if List.for_all (fun (step : Schema.order_step) -> List.is_empty step.runtime_ids) steps
  then
    Error
      (error
         path
         (Printf.sprintf
            "no account answers any step; connect one of %s"
            (List.map (fun (step : Schema.order_step) -> Runtime_service.name step.service) steps
             |> List.sort_uniq String.compare
             |> String.concat ", ")))
  else Ok (made, { Schema.id; steps; max_context })
;;

type expansion =
  { orders : Schema.orders
  ; bindings : Schema.binding list
  }

let expand ~providers ~declared_bindings toml =
  let* services = Services.parse ~providers toml in
  let* context_cap =
    match Otoml.find_opt toml Fun.id [ Ns.(key Runtime) ] with
    | None -> Ok None
    | Some table -> max_context_of ~path:(Ns.key Ns.Runtime) table
  in
  let* stated = parse_orders ~providers toml in
  let declared_ids = Names.of_list (List.map Schema.binding_key declared_bindings) in
  let* made, declared =
    in_turn
      (expand_order ~expand_step:(expand_step ~providers ~services ~declared_ids) ~context_cap)
      { rev_bindings = []; by_id = Runtimes.empty }
      []
      stated
  in
  Ok
    { orders =
        { declared
        ; services = List.map (fun (known : Services.t) -> known.service) services
        ; context_cap
        }
    ; bindings = List.rev made.rev_bindings
    }
;;

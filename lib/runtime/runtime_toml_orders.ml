open Runtime_toml_base
module Schema = Runtime_schema
module Services = Runtime_toml_services
module Number = Runtime_number_key
module Names = Set.Make (String)
module Runtimes = Map.Make (String)

open Result.Syntax
let orders_key = "orders"
let max_context_key = Number.(name Max_context)
let orders_path = Ns.(path Runtime) orders_key

let steps_key = "steps"
let takes_spare_key = "spare"

let place_path : Schema.step_place -> string = function
  | Order id -> dotted [ orders_path; Toml_line_editor.render_key id ]
  | Job owner -> Schema.exact_lane_table_name owner
  | Seat seat -> dotted (Schema.media_table_path @ [ Schema.media_seat_key seat ])
;;

(* Steps are counted from 1, as the screen numbers them. *)
let step_path (place : Schema.step_place) index =
  match place with
  | Order _ | Job _ -> dotted [ place_path place; steps_key; Int.to_string (index + 1) ]
  | Seat _ -> place_path place
;;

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
    ; Runtime_toml_models.speed_key
    ; name Explicit_context_cache_ttl_s
    ]
;;

let binding_value_keys =
  Number.
    [ "disable-parallel-tool-use"
    ; "cache-retention"
    ; Runtime_toml_bindings.provider_only_key
    ; Runtime_toml_bindings.provider_ignore_key
    ; name Max_tokens
    ; "keep-alive"
    ; name Num_ctx
    ; name Repeat_penalty
    ; name Repeat_last_n
    ; "return-progress"
    ]
;;

let request_keys = model_value_keys @ binding_value_keys

(* Only Codex is asked to answer faster. *)
let http_value_keys =
  List.filter (fun key -> not (String.equal key Runtime_toml_models.speed_key)) request_keys
;;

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

let codex_value_keys = Runtime_toml_models.speed_key :: client_value_keys

(* The request of an internal job is written for its one question. Of the values
   of a step it carries which hosts behind a router may see the prompt. *)
let job_value_keys = Runtime_toml_bindings.[ provider_only_key; provider_ignore_key ]

(* A completion review goes out like a turn of a Keeper. *)
let values_sent (place : Schema.step_place) (service : Runtime_service.t) =
  match place, service with
  | (Order _ | Seat _ | Job (Builtin Verifier)), Http _ -> http_value_keys
  | (Order _ | Seat _), Codex -> codex_value_keys
  | (Order _ | Seat _), (Claude_code | Acp _) -> client_value_keys
  | ( Job
        ( Builtin
            ( Librarian | Hitl_auto_judge | Board_attention | Candle_appraiser | Librarian_memory
            | Workspace_memory_curator | Workspace_memory_reader )
        | Addon _ )
    , Http _ ) -> job_value_keys
  | Job (Builtin _ | Addon _), (Claude_code | Codex | Acp _) -> []
;;

let request_value_refusals ~path (place : Schema.step_place) service fields =
  let sent = values_sent place service in
  let why key =
    match place, (service : Runtime_service.t) with
    | (Order _ | Seat _), (Claude_code | Codex | Acp _) ->
      Printf.sprintf
        "%s writes its own requests and takes no %s; leave it out of the step"
        (Runtime_service.name service)
        key
    | (Order _ | Seat _), Http _ ->
      Printf.sprintf "%s takes no %s; leave it out of the step" (Runtime_service.name service) key
    | Job _, (Claude_code | Codex | Acp _ | Http _) ->
      Printf.sprintf
        "the request of an internal job is written for its one question and carries no %s; leave it \
         out of the step"
        key
  in
  List.concat_map
    (fun (key, _) ->
       if List.mem key request_keys && not (List.mem key sent)
       then error (dotted [ path; key ]) (why key)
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
    Number.in_table Step key |> Option.map Number.literal
  in
  match value, literal with
  | Whole number, Some (Fractional_literal | Either_literal) -> Fraction (Float.of_int number)
  | Whole _, (Some Whole_literal | None)
  | (Text _ | Fraction _ | Flag _ | Texts _), (Some _ | None) -> value
;;

type stated =
  { path : string
  ; step : Schema.order_step
  ; values : Schema.binding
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

(* What a step may not say of thinking, whatever its model is. *)
let thinking_refusals ~path (service : Runtime_service.t) ~effort ~thinking =
  let refuse = error (dotted [ path; thinking_key ]) in
  match service, thinking with
  | (Claude_code | Codex | Acp _), Some (_ : bool) ->
    refuse
      (Printf.sprintf
         "%s takes no thinking switch; state its effort instead"
         (Runtime_service.name service))
  | (Claude_code | Codex | Acp _), None | Http _, (Some _ | None) ->
    if reasoning_contradiction ~effort ~thinking
    then refuse "one of effort and thinking turns reasoning on and the other turns it off; keep one"
    else []
;;

(* The values of a step, in the records that carry each to a request. *)
let carried_values ~path (service : Runtime_service.t) model fields =
  let valued keys = Otoml.TomlTable (List.filter (fun (key, _) -> List.mem key keys) fields) in
  let* spec = Runtime_toml_models.parse_model_row ~path model (valued model_value_keys) in
  Runtime_toml_bindings.parse_binding_row
    ~path
    ~spec
    (Runtime_service.name service)
    (valued binding_value_keys)
;;

let not_a_step =
  Printf.sprintf
    {|a step must be a table: { %s = "…", %s = "…" }|}
    service_key
    model_key
;;

let parse_step ~providers ~path place value =
  let* fields = fields_or ~otherwise:not_a_step ~path value in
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
  let* () = no_errors (thinking_refusals ~path service ~effort ~thinking) in
  let* () = no_errors (request_value_refusals ~path place service fields) in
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
  let* request =
    partition_results
      (List.map
         (fun (key, value) ->
            Result.map
              (fun value -> key, as_taken ~key value)
              (request_value ~path:(dotted [ path; key ]) value))
         (List.filter (fun (key, _) -> List.mem key request_keys) fields))
  in
  let* values = carried_values ~path service model fields in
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
    ; values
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

let parse_steps ~providers place table =
  let path = place_path place in
  let* steps = typed_find "an array of tables" path table steps_key (Otoml.get_array Fun.id) in
  match steps with
  | None | Some [] -> Error (error (dotted [ path; steps_key ]) "list the steps, one at least")
  | Some (_ :: _ as steps) ->
    partition_results
      (List.mapi
         (fun index step -> parse_step ~providers ~path:(step_path place index) place step)
         steps)
;;

(* --- Orders --- *)

type stated_order =
  { id : string
  ; steps : stated list
  ; max_context : int option
  ; takes_spare : bool
  }

let parse_order ~providers (id, value) =
  let place = Schema.Order id in
  let path = place_path place in
  let* () =
    if String.equal (String.trim id) "" then Error (error path "an order needs a name") else Ok ()
  in
  let* fields = table_fields ~path ~what:"an order" value in
  let* () = only_keys ~path [ steps_key; max_context_key; takes_spare_key ] fields in
  let* max_context = max_context_of ~path value in
  let* takes_spare =
    typed_find_or "a boolean" path value takes_spare_key Otoml.get_boolean ~default:true
  in
  let* steps = parse_steps ~providers place value in
  Ok { id; steps; max_context; takes_spare }
;;

let parse_orders ~providers toml =
  match Otoml.find_opt toml Fun.id [ Ns.(key Runtime); orders_key ] with
  | None -> Ok []
  | Some value ->
    let* fields = table_fields ~path:orders_path ~what:"[runtime.orders]" value in
    partition_results (List.map (parse_order ~providers) fields)
;;

(* --- Internal jobs and media seats --- *)

let parse_job ~providers toml (job : Schema.exact_output_lane_decl) =
  match Otoml.find_opt toml Fun.id (Schema.exact_lane_table_path job.owner) with
  | Some table when Option.is_some (Otoml.find_opt table Fun.id [ steps_key ]) ->
    Result.map (fun steps -> job, steps) (parse_steps ~providers (Job job.owner) table)
  | Some _ | None -> Ok (job, [])
;;

let parse_seat ~providers toml seat =
  Otoml.find_opt toml Fun.id (Schema.media_table_path @ [ Schema.media_seat_key seat ])
  |> Option.map (fun step ->
    Result.map
      (fun step -> seat, step)
      (parse_step ~providers ~path:(place_path (Seat seat)) (Seat seat) step))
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
  let { path; step; values } = stated in
  (* An undescribed model is the catalog's to describe. An official client
     hands its tools to the model itself, and an HTTP answer reads the catalog
     row. *)
  let facts =
    match (described : Schema.service_model option) with
    | None -> { values.spec with tools_support = true }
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
           ~top_k:values.spec.top_k
           ~min_p:values.spec.min_p
       @ Runtime_toml_bindings.ollama_only_refusals ~path provider values)
  in
  let effort, switch = Schema.reasoning_of_step step in
  let spec =
    { values.spec with
      id = model_id
    ; api_name = step.model
    ; reasoning_effort = effort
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
    { values with
      provider_id = provider.id
    ; model_id
    ; max_context = narrower cap (narrower provider.max_context facts.max_context)
    ; max_concurrent = provider.max_concurrent
    ; price_input = Option.bind described (fun model -> model.price_input)
    ; price_output = Option.bind described (fun model -> model.price_output)
    ; spec
    }
;;

let ask_account ~(orders : Schema.orders) ~service (account : Schema.provider) ~model ~effort ~thinking =
  let path = account.id in
  let* () = no_errors (thinking_refusals ~path service ~effort ~thinking) in
  let* values = carried_values ~path service model [] in
  let step : Schema.order_step =
    { service; model; effort; thinking; accounts = None; request = [] }
  in
  let described =
    List.find_opt
      (fun (table : Schema.service) -> Runtime_service.equal table.name service)
      orders.services
    |> Fun.flip Option.bind (fun table -> Schema.described_model table model)
  in
  binding_of_account
    ~cap:orders.context_cap
    ~described
    ~model_id:(model_id_of_step ~window:None step)
    { path; step; values }
    account
;;

(* The runtimes made so far, newest first, and by id the step that made each. *)
type made =
  { rev_bindings : Schema.binding list
  ; by_id : (Schema.binding * string) Runtimes.t
  }

(* Two steps that spell one id ask for one runtime. Two that ask for
   different things under one id would leave the walk calling whichever came
   first. *)
let add_binding ~path made (binding : Schema.binding) =
  let id = Schema.binding_key binding in
  match Runtimes.find_opt id made.by_id with
  | None ->
    Ok
      { rev_bindings = binding :: made.rev_bindings
      ; by_id = Runtimes.add id (binding, path) made.by_id
      }
  | Some (earlier, _) when Schema.equal_binding earlier binding -> Ok made
  | Some (_, made_by) ->
    Error
      (error path (Printf.sprintf "comes to runtime %S, which %s asks for with other values" id made_by))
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

let expand_step ~providers ~services ~window ~cap (made, walked) stated =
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
            add_binding ~path made binding)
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

(* The steps of one place. [window] is the one an order states for itself. *)
let expand_steps ~expand_step ~context_cap ~window made steps =
  let cap =
    match window with
    | Some _ as own -> own
    | None -> context_cap
  in
  let* (made, _), steps = in_turn (expand_step ~window ~cap) (made, Names.empty) [] steps in
  Ok (made, steps)
;;

(* The first call to an account that is on. A list may name one that is off. *)
let first_call ~providers steps =
  let is_on (call : Schema.step_call) =
    List.exists
      (fun (provider : Schema.provider) -> provider.enabled && String.equal provider.id call.account)
      providers
  in
  List.find_map (fun (answered : Schema.answered_step) -> List.find_opt is_on answered.calls) steps
;;

let nobody_answers services =
  Printf.sprintf
    "no account that is on answers any step; connect or turn on one of %s"
    (List.map Runtime_service.name services
     |> List.sort_uniq String.compare
     |> String.concat ", ")
;;

let call_or_refuse ~providers place steps =
  let service_of (answered : Schema.answered_step) = answered.step.service in
  first_call ~providers steps
  |> Option.to_result
       ~none:(error (place_path place) (nobody_answers (List.map service_of steps)))
;;

let expand_order ~providers ~expand_steps made { id; steps; max_context; takes_spare } =
  let* made, steps = expand_steps ~window:max_context made steps in
  let* (_ : Schema.step_call) = call_or_refuse ~providers (Order id) steps in
  Ok (made, { Schema.id; steps; max_context; takes_spare })
;;

let takes_jobs ~providers (call : Schema.step_call) =
  List.exists
    (fun (provider : Schema.provider) ->
       String.equal provider.id call.account && Schema.takes_jobs provider)
    providers
;;

let runtime_ids = List.map (fun (call : Schema.step_call) -> call.runtime_id)
let calls_of = List.concat_map (fun (answered : Schema.answered_step) -> answered.calls)

(* The accounts of a step that names none are those of its service that take
   jobs. When none does all stay, and the load says what each lacks. *)
let job_calls ~providers (answered : Schema.answered_step) =
  match answered.step.accounts, List.filter (takes_jobs ~providers) answered.calls with
  | None, (_ :: _ as able) -> able
  | None, [] | Some _, _ -> answered.calls
;;

(* Nobody chose the accounts of the default order for this job, so the ones that
   take none are left out of it and not refused. *)
let follow ~providers (job : Schema.exact_output_lane_decl) (order : Schema.order) =
  { job with
    steps = Follows_default order
  ; slot_ids = runtime_ids (List.filter (takes_jobs ~providers) (calls_of order.steps))
  }
;;

let expand_job
      ~providers
      ~expand_steps
      ~default_order
      made
      ((job : Schema.exact_output_lane_decl), steps)
  =
  match steps, default_order with
  | _ :: _, _ ->
    let* made, steps = expand_steps ~window:None made steps in
    let slot_ids = runtime_ids (List.concat_map (job_calls ~providers) steps) in
    Ok (made, { job with steps = Own steps; slot_ids })
  | [], Some order -> Ok (made, follow ~providers job order)
  (* A file whose default is no order of it. The load refuses it for that. *)
  | [], None -> Ok (made, job)
;;

(* The jobs of MASC the file says nothing of. One that has to state an output
   limit does not run until its table does. *)
let unlisted_jobs jobs =
  let is_listed lane =
    List.exists
      (fun ((job : Schema.exact_output_lane_decl), _) ->
         Schema.equal_exact_lane_owner job.owner (Builtin lane))
      jobs
  in
  Standalone_lane.all
  |> List.filter (fun lane -> not (is_listed lane || Standalone_lane.states_output_limit lane))
  |> List.map (fun lane -> Schema.unstated_job lane, [])
;;

let expand_seat ~providers ~expand_steps made (seat, step) =
  let* made, steps = expand_steps ~window:None made [ step ] in
  let* call = call_or_refuse ~providers (Seat seat) steps in
  Ok (made, (seat, steps, call))
;;

let with_seat (media : Schema.media_overrides) (seat, steps, (call : Schema.step_call)) =
  let media = { media with steps = media.steps @ List.map (fun step -> seat, step) steps } in
  match (seat : Schema.media_seat) with
  | Reads_images -> { media with vision_reader = Some call.runtime_id }
  | Makes_images -> { media with image_generator = Some call.runtime_id }
;;

type expansion =
  { orders : Schema.orders
  ; jobs : Schema.exact_output_lane_decl list
  ; media : Schema.media_overrides
  ; bindings : Schema.binding list
  }

let expand ~providers ~default ~jobs toml =
  let orders = parse_orders ~providers toml in
  let jobs = partition_results (List.map (parse_job ~providers toml) jobs) in
  let seats =
    partition_results (List.filter_map (parse_seat ~providers toml) Schema.all_of_media_seat)
  in
  let has_steps =
    match orders, jobs, seats with
    | Ok [], Ok jobs, Ok [] -> List.exists (fun (_, steps) -> not (List.is_empty steps)) jobs
    | (Ok _ | Error _), (Ok _ | Error _), (Ok _ | Error _) -> true
  in
  let* () =
    if has_steps
       || Option.is_some (Otoml.find_opt toml Fun.id [ Ns.(key Runtime); Services.services_key ])
    then no_errors (Services.client_name_refusals ~providers)
    else Ok ()
  in
  let* services = Services.parse ~providers toml in
  let* context_cap =
    match Otoml.find_opt toml Fun.id [ Ns.(key Runtime) ] with
    | None -> Ok None
    | Some table -> max_context_of ~path:(Ns.key Ns.Runtime) table
  in
  let* orders = orders in
  let* jobs = jobs in
  let* seats = seats in
  let expand_steps = expand_steps ~expand_step:(expand_step ~providers ~services) ~context_cap in
  let* made, declared =
    in_turn
      (expand_order ~providers ~expand_steps)
      { rev_bindings = []; by_id = Runtimes.empty }
      []
      orders
  in
  let default_order =
    Option.bind default (fun name ->
      List.find_opt (fun (order : Schema.order) -> String.equal order.id name) declared)
  in
  let jobs =
    match default_order with
    | Some (_ : Schema.order) -> jobs @ unlisted_jobs jobs
    | None -> jobs
  in
  let* made, jobs =
    in_turn (expand_job ~providers ~expand_steps ~default_order) made [] jobs
  in
  let* made, seats = in_turn (expand_seat ~providers ~expand_steps) made [] seats in
  Ok
    { orders = { declared; services; context_cap }
    ; jobs
    ; media = List.fold_left with_seat Schema.empty_media_overrides seats
    ; bindings = List.rev made.rev_bindings
    }
;;

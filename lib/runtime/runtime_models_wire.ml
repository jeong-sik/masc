module Schema = Runtime_schema
module Text = Runtime_config_text
module Effort = Llm_provider.Reasoning_effort
module Fields = Json_decode_fields
open Runtime_models_edit
open Result.Syntax

(* --- Reading --- *)

let fields ~context allowed json =
  Fields.object_fields ~context ~required:[] ~optional:allowed json
;;

let nonempty = Fields.required_nonempty_string_field

(* A key left out keeps what is there; a null takes it away. *)
let stated fields json key read =
  match List.assoc_opt key fields with
  | None -> Ok None
  | Some `Null -> Ok (Some None)
  | Some _ -> Result.map (fun value -> Some (Some value)) (read json key)
;;

(* A key whose value cannot be taken away. *)
let given fields json key read =
  if List.mem_assoc key fields then Result.map Option.some (read json key) else Ok None
;;

(* A key of a change that replaces the whole value: leaving it out would take
   the value away and not say so. *)
let stated_or_null fields json key read =
  let* value = stated fields json key read in
  Option.to_result ~none:(Printf.sprintf "%s: state it, or null to take it out of the file" key) value
;;

let effort raw =
  Option.to_result ~none:(Printf.sprintf "%S is no reasoning effort" raw) (Effort.of_string raw)
;;

let effort_field json key =
  let* raw = nonempty json key in
  Result.map_error (Printf.sprintf "%s: %s" key) (effort raw)
;;

let efforts_field json key =
  let* names = Fields.require_string_list json key in
  Fields.decode_list key effort names
;;

let service_field json = Result.map Runtime_service.of_name (nonempty json "service")

let request_value (key, (json : Yojson.Safe.t)) : (string * Schema.request_value, string) result =
  let refused () =
    Error (Printf.sprintf "request.%s takes a string, a number, a boolean or an array of strings" key)
  in
  match json with
  | `String text -> Ok (key, Schema.Text text)
  | `Int number -> Ok (key, Runtime_toml_orders.as_taken ~key (Whole number))
  | `Float number -> Ok (key, Fraction number)
  | `Bool flag -> Ok (key, Flag flag)
  | `List items ->
    let texts =
      List.filter_map
        (function
          | `String text -> Some text
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ -> None)
        items
    in
    if List.compare_lengths texts items = 0 then Ok (key, Texts texts) else refused ()
  | `Null | `Intlit _ | `Assoc _ -> refused ()
;;

(* In the order the loader keeps them, so a step read from here equals the
   same step read from the file. *)
let request_field json key =
  let* request = Fields.required_object_field json key in
  let* values = fields ~context:key Runtime_toml_orders.request_keys request in
  let+ values = Fields.decode_list key request_value values in
  List.sort (fun (left, _) (right, _) -> String.compare left right) values
;;

let step_keys = [ "service"; "model"; "effort"; "thinking"; "accounts"; "request" ]

let step json : (Schema.order_step, string) result =
  let* fields = fields ~context:"a step" step_keys json in
  let* service = service_field json in
  let* model = nonempty json "model" in
  let* effort = stated fields json "effort" effort_field in
  let* thinking = Fields.optional_bool_field json "thinking" in
  let* accounts = stated fields json "accounts" Fields.require_string_list in
  let+ request = stated fields json "request" request_field in
  { Schema.service
  ; model
  ; effort = Option.join effort
  ; thinking
  ; accounts = Option.join accounts
  ; request = Option.value (Option.join request) ~default:[]
  }
;;

let step_field json key = Result.bind (Fields.required_object_field json key) step

let steps_field json key =
  let* items = Fields.required_list_field json key in
  Fields.decode_list key step items
;;

let replacement_field json : (replacement, string) result =
  let* json = Fields.required_object_field json "with" in
  let* fields = fields ~context:"with" [ "service"; "model"; "effort"; "thinking"; "request" ] json in
  let* service = service_field json in
  let* model = nonempty json "model" in
  let* effort = stated fields json "effort" effort_field in
  let* thinking = stated fields json "thinking" Fields.required_bool_field in
  let+ request = stated fields json "request" request_field in
  { service; model; effort; thinking; request = Option.map (Option.value ~default:[]) request }
;;

let keepers_field json =
  let* names = Fields.require_string_list json "keepers" in
  Fields.decode_list "keepers" Keeper_id.Keeper_name.of_string names
;;

let start_field json =
  let* raw = nonempty json "start" in
  List.find_opt
    (fun start -> String.equal raw (Runtime_toml_services.start_name start))
    [ Runtime_lane.Fixed; Spread_by_keeper ]
  |> Option.to_result ~none:(Printf.sprintf "start: %S is neither first nor by_keeper" raw)
;;

let job_field json =
  let* raw = nonempty json "job" in
  Option.to_result
    ~none:(Printf.sprintf "job: %S is no internal job" raw)
    (Schema.exact_lane_owner_of_key raw)
;;

let seat_name : Schema.media_seat -> string = function
  | Reads_images -> "reads_images"
  | Makes_images -> "makes_images"
;;

let seat_field json =
  let* raw = nonempty json "seat" in
  List.find_opt (fun seat -> String.equal raw (seat_name seat)) Schema.all_of_media_seat
  |> Option.to_result ~none:(Printf.sprintf "seat: %S is neither reads_images nor makes_images" raw)
;;

(* A step of the file, said the way a refusal says it ([place_fields]). *)
let placed_step json =
  let* said = fields ~context:"a step" [ "order"; "job"; "seat"; "step" ] json in
  let numbered place =
    let+ index = Fields.required_int_field json "step" in
    place, index
  in
  match List.sort String.compare (List.map fst said) with
  | [ "order"; "step" ] ->
    let* order = nonempty json "order" in
    numbered (Schema.Order order)
  | [ "job"; "step" ] ->
    let* job = job_field json in
    numbered (Schema.Job job)
  | [ "seat" ] ->
    let+ seat = seat_field json in
    Schema.Seat seat, 0
  | _ -> Error "name an order or a job with the number of its step, or a seat"
;;

let change json =
  let* kind = nonempty json "change" in
  let only keys = fields ~context:kind ("change" :: keys) json in
  match kind with
  | "set_order" ->
    let* fields = only [ "order"; "steps"; "max_context" ] in
    let* id = nonempty json "order" in
    let* steps = steps_field json "steps" in
    let+ max_context = stated_or_null fields json "max_context" Fields.required_int_field in
    Set_order { id; steps; max_context }
  | "rename_order" ->
    let* _ = only [ "order"; "to" ] in
    let* order = nonempty json "order" in
    let+ name = nonempty json "to" in
    Rename_order { order; name }
  | "remove_order" ->
    let* _ = only [ "order" ] in
    let+ order = nonempty json "order" in
    Remove_order order
  | "set_default" ->
    let* _ = only [ "order" ] in
    let+ order = nonempty json "order" in
    Set_default order
  | "set_spare" ->
    let* _ = only [ "order" ] in
    let+ order = Fields.required_nullable_nonblank_string_field json "order" in
    Set_spare order
  | "set_takes_spare" ->
    let* _ = only [ "order"; "takes_spare" ] in
    let* order = nonempty json "order" in
    let+ takes_spare = Fields.required_bool_field json "takes_spare" in
    Set_takes_spare { order; takes_spare }
  | "assign" ->
    let* _ = only [ "keepers"; "order" ] in
    let* order = Fields.required_nullable_nonblank_string_field json "order" in
    (match order with
     | Some order ->
       let+ keepers = keepers_field json in
       Assign { keepers; order }
     | None ->
       let+ names = Fields.require_string_list json "keepers" in
       Unassign names)
  | "replace_model" ->
    let* fields = only [ "service"; "model"; "effort"; "with" ] in
    let* service = service_field json in
    let* model = nonempty json "model" in
    (* A null here would not say whether it means every effort or a step that
       states none. *)
    let* effort = given fields json "effort" effort_field in
    let+ by = replacement_field json in
    Replace_model { service; model; effort; by }
  | "set_service" ->
    let* fields = only [ "service"; "accounts"; "start" ] in
    let* service = service_field json in
    let* accounts = stated_or_null fields json "accounts" Fields.require_string_list in
    let+ start = start_field json in
    Set_service { service; accounts; start }
  | "describe_model" ->
    let* fields =
      only [ "service"; "model"; "max_context"; "tools_support"; "efforts"; "images_support" ]
    in
    let* service = service_field json in
    let* model = nonempty json "model" in
    let* max_context = stated_or_null fields json "max_context" Fields.required_int_field in
    (* A client's model says nothing of tools, and the loader asks for it of
       any other. *)
    let* tools_support = Fields.optional_bool_field json "tools_support" in
    let* efforts = stated fields json "efforts" efforts_field in
    let+ images_support = stated fields json "images_support" Fields.required_bool_field in
    Describe_model { service; model; max_context; tools_support; efforts; images_support }
  | "forget_model" ->
    let* _ = only [ "service"; "model" ] in
    let* service = service_field json in
    let+ model = nonempty json "model" in
    Forget_model { service; model }
  | "set_account" ->
    let* fields = only [ "account"; "enabled"; "label"; "max_concurrent" ] in
    let* account = nonempty json "account" in
    let* enabled = given fields json "enabled" Fields.required_bool_field in
    let* label = given fields json "label" Fields.required_string_field in
    let+ max_concurrent = stated fields json "max_concurrent" Fields.required_int_field in
    Set_account { account; enabled; label; max_concurrent }
  | "set_job" ->
    let* fields = only [ "job"; "steps"; "enabled"; "max_output_tokens" ] in
    let* job = job_field json in
    let* steps = stated fields json "steps" steps_field in
    let* enabled = given fields json "enabled" Fields.required_bool_field in
    let+ max_output_tokens = stated fields json "max_output_tokens" Fields.required_int_field in
    Set_job { job; steps; enabled; max_output_tokens }
  | "forget_job" ->
    let* _ = only [ "job" ] in
    let+ job = job_field json in
    Forget_job job
  | "set_media" ->
    let* fields = only [ "seat"; "step" ] in
    let* seat = seat_field json in
    let+ step = stated_or_null fields json "step" step_field in
    Set_media { seat; step }
  | "disconnect_account" ->
    let* _ = only [ "account"; "with_steps" ] in
    let* account = nonempty json "account" in
    let* agreed = Fields.required_list_field json "with_steps" in
    let+ with_steps = Fields.decode_list "with_steps" placed_step agreed in
    Disconnect_account { account; with_steps }
  | "set_context_cap" ->
    let* _ = only [ "tokens" ] in
    let+ tokens = Fields.required_nullable_int_field json "tokens" in
    Set_context_cap tokens
  | other -> Error (Printf.sprintf "%S is no change of the model settings" other)
;;

let job_of_yojson json : (job, string) result =
  let* fields = fields ~context:"a job" [ "job"; "steps"; "enabled"; "max_output_tokens" ] json in
  let* owner = job_field json in
  let* steps = stated_or_null fields json "steps" steps_field in
  let* enabled = Fields.required_bool_field json "enabled" in
  let+ max_output_tokens =
    stated_or_null fields json "max_output_tokens" Fields.required_int_field
  in
  { owner; enabled; max_output_tokens; steps }
;;

let changes_of_yojson json =
  let* items =
    match (json : Yojson.Safe.t) with
    | `List items -> Ok items
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
      Error "changes must be an array"
  in
  Fields.decode_list "changes" change items
;;

(* --- Writing --- *)

type json_fields = (string * Yojson.Safe.t) list

let text value : Yojson.Safe.t = `String value
let texts values : Yojson.Safe.t = `List (List.map text values)
let whole number : Yojson.Safe.t = `Int number
let flag value : Yojson.Safe.t = `Bool value
let effort_json effort = text (Effort.to_string effort)
let efforts_json efforts : Yojson.Safe.t = `List (List.map effort_json efforts)
let service_json service = text (Runtime_service.name service)

(* A key only when there is something to say. *)
let said key write = Option.fold ~none:[] ~some:(fun value -> [ key, write value ])

let request_value_to_yojson : Schema.request_value -> Yojson.Safe.t = function
  | Text value -> text value
  | Whole number -> whole number
  | Fraction number -> `Float number
  | Flag value -> flag value
  | Texts values -> texts values
;;

let request_json request : Yojson.Safe.t =
  `Assoc (List.map (fun (key, value) -> key, request_value_to_yojson value) request)
;;

let step_json (step : Schema.order_step) : Yojson.Safe.t =
  `Assoc
    ([ "service", service_json step.service; "model", text step.model ]
     @ said "effort" effort_json step.effort
     @ said "thinking" flag step.thinking
     @ said "accounts" texts step.accounts
     @
     match step.request with
     | [] -> []
     | _ :: _ as request -> [ "request", request_json request ])
;;

let steps_json steps : Yojson.Safe.t = `List (List.map step_json steps)

(* A seat holds one step, so it has no number to tell. *)
let place_fields (place : Schema.step_place) ~step : json_fields =
  match place with
  | Order order -> ("order", text order) :: said "step" whole step
  | Job job -> ("job", text (Schema.exact_lane_key job)) :: said "step" whole step
  | Seat seat -> [ "seat", text (seat_name seat) ]
;;

let change_fields : change -> string * json_fields = function
  | Set_order { id; steps; max_context } ->
    ( "set_order"
    , [ "order", text id
      ; "steps", steps_json steps
      ; "max_context", Json_encode.option whole max_context
      ] )
  | Rename_order { order; name } -> "rename_order", [ "order", text order; "to", text name ]
  | Remove_order order -> "remove_order", [ "order", text order ]
  | Set_default order -> "set_default", [ "order", text order ]
  | Set_spare order -> "set_spare", [ "order", Json_encode.option text order ]
  | Set_takes_spare { order; takes_spare } ->
    "set_takes_spare", [ "order", text order; "takes_spare", `Bool takes_spare ]
  | Assign { keepers; order } ->
    ( "assign"
    , [ "keepers", texts (List.map Keeper_id.Keeper_name.to_string keepers)
      ; "order", text order
      ] )
  | Unassign names -> "assign", [ "keepers", texts names; "order", `Null ]
  | Replace_model { service; model; effort; by } ->
    ( "replace_model"
    , [ "service", service_json service; "model", text model ]
      @ said "effort" effort_json effort
      @ [ ( "with"
          , `Assoc
              ([ "service", service_json by.service; "model", text by.model ]
               @ said "effort" (Json_encode.option effort_json) by.effort
               @ said "thinking" (Json_encode.option flag) by.thinking
               @ said "request" request_json by.request) )
        ] )
  | Set_service { service; accounts; start } ->
    ( "set_service"
    , [ "service", service_json service
      ; "accounts", Json_encode.option texts accounts
      ; "start", text (Runtime_toml_services.start_name start)
      ] )
  | Describe_model { service; model; max_context; tools_support; efforts; images_support } ->
    ( "describe_model"
    , [ "service", service_json service
      ; "model", text model
      ; "max_context", Json_encode.option whole max_context
      ]
      @ said "tools_support" flag tools_support
      @ said "efforts" (Json_encode.option efforts_json) efforts
      @ said "images_support" (Json_encode.option flag) images_support )
  | Forget_model { service; model } ->
    "forget_model", [ "service", service_json service; "model", text model ]
  | Set_account { account; enabled; label; max_concurrent } ->
    ( "set_account"
    , [ "account", text account ]
      @ said "enabled" flag enabled
      @ said "label" text label
      @ said "max_concurrent" (Json_encode.option whole) max_concurrent )
  | Set_job { job; steps; enabled; max_output_tokens } ->
    ( "set_job"
    , [ "job", text (Schema.exact_lane_key job) ]
      @ said "steps" (Json_encode.option steps_json) steps
      @ said "enabled" flag enabled
      @ said "max_output_tokens" (Json_encode.option whole) max_output_tokens )
  | Forget_job job -> "forget_job", [ "job", text (Schema.exact_lane_key job) ]
  | Set_media { seat; step } ->
    "set_media", [ "seat", text (seat_name seat); "step", Json_encode.option step_json step ]
  | Disconnect_account { account; with_steps } ->
    let placed (place, index) : Yojson.Safe.t =
      `Assoc (place_fields place ~step:(Some index))
    in
    ( "disconnect_account"
    , [ "account", text account; "with_steps", `List (List.map placed with_steps) ] )
  | Set_context_cap tokens -> "set_context_cap", [ "tokens", Json_encode.option whole tokens ]
;;

let step_to_yojson = step_json

let job_to_yojson job : Yojson.Safe.t =
  let (_ : string), fields = change_fields (stating job) in
  `Assoc fields
;;

let change_to_yojson change : Yojson.Safe.t =
  let kind, fields = change_fields change in
  `Assoc (("change", text kind) :: fields)
;;

(* --- Refusals --- *)

let reference_fields references : json_fields =
  let keepers =
    List.filter_map
      (function
        | Text.Keeper_assignment keeper -> Some keeper
        | Default_runtime | Spare_lane | Decision_order _ -> None)
      references
  in
  let decisions =
    List.filter_map
      (function
        | Text.Decision_order _ as reference -> Some (Text.route_reference_to_string reference)
        | Keeper_assignment _ | Default_runtime | Spare_lane -> None)
      references
  in
  [ "keepers", texts keepers
  ; "decisions", texts decisions
  ; "default", flag (List.mem Text.Default_runtime references)
  ; "spare", flag (List.mem Text.Spare_lane references)
  ]
;;

let places_fields places : json_fields =
  let named read = texts (List.filter_map read places) in
  [ ( "orders"
    , named (function
        | Schema.Order order -> Some order
        | Job _ | Seat _ -> None) )
  ; ( "jobs"
    , named (function
        | Schema.Job job -> Some (Schema.exact_lane_key job)
        | Order _ | Seat _ -> None) )
  ; ( "seats"
    , named (function
        | Schema.Seat seat -> Some (seat_name seat)
        | Order _ | Job _ -> None) )
  ]
;;

let fault_fields : Runtime_config_error.step_fault -> string * json_fields = function
  | Unknown_service -> "unknown_service", []
  | Unknown_window -> "unknown_window", []
  | Effort_not_taken takes -> "effort_not_taken", [ "takes", efforts_json takes ]
  | Window_below_client_floor { window; floor } ->
    "window_too_small", [ "window", whole window; "floor", whole floor ]
  | Request_refused detail -> "request_refused", [ "detail", text detail ]
  | Account_unbuildable { account; reason } ->
    "request_refused", [ "detail", text (Runtime_config_error.cannot_be_called ~account reason) ]
  | Unfit (Answer_form_unstated keys) -> "answer_form_unstated", [ "keys", texts keys ]
  | Unfit Service_does_no_jobs -> "service_does_no_jobs", []
  | Unfit (Cannot_judge detail) -> "cannot_judge", [ "detail", text detail ]
  | Unfit Reads_no_images -> "reads_no_images", []
  | Unfit Makes_no_images -> "makes_no_images", []
;;

let step_fields place index (step : Schema.order_step) fault =
  let code, fields = fault_fields fault in
  ( code
  , place_fields place ~step:(Some index)
    @ [ "service", service_json step.service; "model", text step.model ]
    @ fields )
;;

let refusal_fields : refusal -> string * json_fields = function
  | Already_connected account -> "already_connected", [ "account", text account ]
  | Order_absent { order; named_by = _ } -> "order_absent", [ "order", text order ]
  | Order_exists order -> "order_exists", [ "order", text order ]
  | Order_in_use { order; references } ->
    "order_in_use", ("order", text order) :: reference_fields references
  | Model_in_use { service; model; places } ->
    ( "model_in_use"
    , [ "service", service_json service; "model", text model ] @ places_fields places )
  | Accounts_undecided { service; accounts } ->
    "accounts_undecided", [ "service", service_json service; "accounts", texts accounts ]
  | Nobody_answers { place; step } -> "nobody_answers", place_fields place ~step
  | Count_missing { owner; provider_id; slot_id = _ } ->
    "count_missing", ("account", text provider_id) :: place_fields (Schema.Job owner) ~step:None
  | Deadline_missing { owner; provider_id; slot_id = _ } ->
    "deadline_missing", ("account", text provider_id) :: place_fields (Schema.Job owner) ~step:None
  | Limit_missing lane -> "limit_missing", place_fields (Schema.Job (Builtin lane)) ~step:None
  | Differs_only_in_case { named; name; known } ->
    let kind =
      match named with
      | Order -> [ "kind", text "order" ]
      | Account -> [ "kind", text "account" ]
      | Model service -> [ "kind", text "model"; "service", service_json service ]
    in
    "differs_only_in_case", kind @ [ "name", text name; "known", text known ]
  | Step_at_fault (Service_table_unknown service) ->
    "unknown_service", [ "service", service_json service ]
  | Step_at_fault (Job_unanswered { owner; waiting = _ }) ->
    "nobody_answers", place_fields (Schema.Job owner) ~step:None
  | Step_at_fault (Step_refused { place; index; step; fault }) ->
    step_fields place index step fault
  | Step_at_fault (Account_of_step_refused { place; index; step; account; reason }) ->
    step_fields place index step (Account_unbuildable { account; reason })
  | Invalid { path; message } -> "invalid", [ "path", text path; "message", text message ]
;;

let refusal_to_yojson refusal : Yojson.Safe.t =
  let code, fields = refusal_fields refusal in
  `Assoc (("code", text code) :: fields)
;;

let step_refusal_to_yojson refusal : Yojson.Safe.t =
  let code, fields = refusal_fields refusal in
  let is_place (key, _) = List.mem key [ "order"; "job"; "seat"; "step"; "path" ] in
  `Assoc (("code", text code) :: List.filter (fun field -> not (is_place field)) fields)
;;

let at_its_key ({ path; message } : Runtime_toml.parse_error) = path ^ ": " ^ message

let refusal_text : refusal -> string = function
  | Already_connected account -> Printf.sprintf "account %S gets in the same way" account
  | Order_absent { order; named_by = [] } -> Printf.sprintf "no order is called %S" order
  | Order_absent { order; named_by = _ :: _ as routes } ->
    Printf.sprintf
      "no order is called %S, as named by %s"
      order
      (String.concat ", " (List.map Text.route_reference_to_string routes))
  | Order_exists order -> Printf.sprintf "an order called %S is there already" order
  | Order_in_use { order; references } ->
    Printf.sprintf
      "order %S is in use by %s"
      order
      (String.concat ", " (List.map Text.route_reference_to_string references))
  | Model_in_use { service; model; places } ->
    Printf.sprintf
      "%s of %s is called by %s"
      model
      (Runtime_service.name service)
      (String.concat ", " (List.map Runtime_toml_orders.place_path places))
  | Accounts_undecided { service; accounts } ->
    Printf.sprintf
      "accounts %s all answer for %S; say which of them answer, in order"
      (String.concat ", " accounts)
      (Runtime_service.name service)
  | Nobody_answers { place; step = None } ->
    Printf.sprintf "no step of %s can be called" (Runtime_toml_orders.place_path place)
  | Nobody_answers { place; step = Some index } ->
    Printf.sprintf
      "no account that is on answers %s"
      (Runtime_toml_orders.step_path place index)
  | Count_missing lack -> at_its_key (Runtime_config_error.error_of_undeclared_seats lack)
  | Deadline_missing gap -> at_its_key (Runtime_config_error.error_of_absent_deadline gap)
  | Limit_missing lane ->
    Printf.sprintf "the job %s runs only with max_output_tokens" (Standalone_lane.to_id lane)
  | Differs_only_in_case name -> Runtime_name_case.to_string name
  | Step_at_fault refusal -> at_its_key (Runtime_config_error.error_of_order_refusal refusal)
  | Invalid { path = ""; message } -> message
  | Invalid { path; message } -> path ^ ": " ^ message
;;

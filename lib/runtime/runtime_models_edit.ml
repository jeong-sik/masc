module Schema = Runtime_schema
module Text = Runtime_config_text
module Editor = Toml_line_editor
module Orders = Runtime_toml_orders
module Services = Runtime_toml_services
module Effort = Llm_provider.Reasoning_effort
module Ns = Runtime_toml_namespace
open Result.Syntax

type order =
  { id : string
  ; steps : Runtime_schema.order_step list
  ; max_context : int option
  }
type replacement =
  { service : Runtime_service.t
  ; model : string
  ; effort : Llm_provider.Reasoning_effort.t option option
  ; thinking : bool option option
  ; request : (string * Runtime_schema.request_value) list option
  }

type change =
  | Set_order of order
  | Rename_order of
      { order : string
      ; name : string
      }
  | Remove_order of string
  | Set_default of string option
  | Set_spare of string option
  | Assign of
      { keepers : string list
      ; order : string option
      }
  | Replace_model of
      { service : Runtime_service.t
      ; model : string
      ; effort : Llm_provider.Reasoning_effort.t option
      ; by : replacement
      }
  | Set_service of
      { service : Runtime_service.t
      ; accounts : string list option
      ; start : Runtime_lane.order
      }
  | Describe_model of
      { service : Runtime_service.t
      ; model : string
      ; max_context : int option
      ; tools_support : bool option
      }
  | Forget_model of
      { service : Runtime_service.t
      ; model : string
      }
  | Set_account of
      { account : string
      ; enabled : bool option
      ; label : string option
      ; max_concurrent : int option option
      }
  | Set_job of
      { job : Runtime_schema.exact_lane_owner
      ; steps : Runtime_schema.order_step list option option
      ; enabled : bool option
      ; max_output_tokens : int option option
      }
  | Set_media of
      { seat : Runtime_schema.media_seat
      ; step : Runtime_schema.order_step option
      }
  | Set_context_cap of int option

type refusal =
  | Order_absent of string
  | Order_exists of string
  | Order_in_use of
      { order : string
      ; references : Runtime_config_text.route_reference list
      }
  | Model_in_use of
      { service : Runtime_service.t
      ; model : string
      ; places : Runtime_schema.step_place list
      }
  | Accounts_undecided of
      { service : Runtime_service.t
      ; accounts : string list
      }
  | Nobody_answers of
      { place : Runtime_schema.step_place
      ; step : int option
      }
  | Step_at_fault of Runtime_config_error.order_refusal
  | Invalid of
      { path : string
      ; message : string
      }

type plan =
  { text : string
  ; undo : change list option
  }

(* A job the file has a table for. *)
type job =
  { owner : Schema.exact_lane_owner
  ; enabled : bool
  ; max_output_tokens : int option
  ; steps : Schema.order_step list
  ; names_runtimes : bool
    (* It lists runtime ids, or says how all of them think. No change writes
       either. *)
  }

(* What the changes made so far come to. [config] holds the accounts, the
   services and the routes as they stand; the steps are kept apart, as the file
   states them. *)
type state =
  { text : string
  ; config : Schema.config
  ; orders : order list
  ; jobs : job list
  ; seats : (Schema.media_seat * Schema.order_step option) list
    (* [None] for a seat that names a runtime id, which no change writes. *)
  }

let invalid path message = [ Invalid { path; message } ]
let refused path edit = Result.map_error (fun refusal -> invalid path (Editor.refusal_message refusal)) edit

let edit_values ~path values text =
  Editor.edit_nested_values text values
  |> Result.map_error (fun error -> invalid path (Editor.nested_edit_error_message error))
;;

let toml_of state = Text.lane_edit_toml state.text |> Result.map_error (invalid "")

(* --- Orders --- *)

let find_order state id = List.find_opt (fun (order : order) -> String.equal order.id id) state.orders

let existing_order state id =
  Option.to_result ~none:[ Order_absent id ] (find_order state id)
;;

let write_order text { id; steps; max_context } =
  let path = Orders.place_path (Order id) in
  refused
    path
    (let* text =
       Editor.edit_table_rows
         text
         ~path
         ~key:Orders.steps_key
         ~rows:(List.map Orders.row_of_step steps)
     in
     Editor.edit_table_value
       text
       ~path
       ~key:Orders.max_context_key
       ~value:(Option.map (fun window -> Editor.Int window) max_context))
;;

let set_order (order : order) state =
  let+ text = write_order state.text order in
  match find_order state order.id with
  | None -> { state with text; orders = state.orders @ [ order ] }, Some [ Remove_order order.id ]
  | Some before ->
    let orders =
      List.map
        (fun (known : order) -> if String.equal known.id order.id then order else known)
        state.orders
    in
    { state with text; orders }, Some [ Set_order before ]
;;

(* --- Routes --- *)

let runtime_table = [ Ns.(key Runtime) ]

(* A Fusion seat is the Fusion writer's to change. *)
let place_of_route : Text.route_reference -> (string list * string) option = function
  | Keeper_assignment keeper -> Some (Text.assignments_path, keeper)
  | Default_runtime -> Some (runtime_table, "default")
  | Spare_lane -> Some (runtime_table, "spare")
  | Fusion_seat _ -> None
;;

let route_config order (config : Schema.config) : Text.route_reference -> Schema.config = function
  | Default_runtime -> { config with default_runtime_id = order }
  | Spare_lane -> { config with spare_lane_id = order }
  | Keeper_assignment keeper ->
    let others = List.remove_assoc keeper config.keeper_assignments in
    { config with
      keeper_assignments =
        (match order with
         | None -> others
         | Some id -> (keeper, id) :: others)
    }
  | Fusion_seat _ -> config
;;

let set_routes routes order state =
  let* () =
    match order with
    | Some id when Option.is_none (find_order state id) && not (Text.lane_is_declared state.config id)
      -> Error [ Order_absent id ]
    | Some _ | None -> Ok ()
  in
  let value = Option.map (fun id -> Editor.String id) order in
  let+ text =
    edit_values
      ~path:(Ns.key Ns.Runtime)
      (List.filter_map
         (fun route -> Option.map (fun (path, key) -> path, key, value) (place_of_route route))
         routes)
      state.text
  in
  { state with text; config = List.fold_left (route_config order) state.config routes }
;;

let assign keepers order state =
  let order_of keeper = List.assoc_opt keeper state.config.keeper_assignments in
  let back =
    List.sort_uniq (Option.compare String.compare) (List.map order_of keepers)
    |> List.map (fun order ->
      Assign
        { keepers =
            List.filter (fun keeper -> Option.equal String.equal (order_of keeper) order) keepers
        ; order
        })
  in
  let+ state = set_routes (List.map (fun keeper -> Text.Keeper_assignment keeper) keepers) order state in
  state, Some back
;;

(* Every place that names the order, with the document they were read from. *)
let references state order =
  let* toml = toml_of state in
  let+ seats =
    Text.lane_fusion_seats toml ~lane_id:order
    |> Result.map_error (invalid (Ns.key Ns.Fusion))
  in
  toml, Text.lane_references state.config seats ~lane_id:order
;;

let rename_order ~order ~name state =
  let path = Orders.place_path (Order order) in
  let* renamed = existing_order state order in
  if String.equal order name
  then Ok (state, Some [])
  else if Option.is_some (find_order state name) || Text.lane_is_declared state.config name
  then Error [ Order_exists name ]
  else
    let* toml, references = references state order in
    let* text =
      match Editor.rename_table state.text ~path ~to_path:(Orders.place_path (Order name)) with
      | Table_renamed text -> Ok text
      | Table_rename_conflict -> Error [ Order_exists name ]
      | Table_rename_refused refusal -> Error (invalid path (Editor.refusal_message refusal))
      | Table_rename_absent ->
        Error (invalid path "the order has no table header of its own, so it is renamed in the file")
    in
    let* text =
      Text.rename_fusion_seats text toml references ~lane_id:order ~new_lane_id:name
      |> Result.map_error (invalid (Ns.key Ns.Fusion))
    in
    let orders =
      List.map
        (fun (known : order) ->
           if String.equal known.id order then { renamed with id = name } else known)
        state.orders
    in
    let+ state = set_routes references (Some name) { state with text; orders } in
    state, Some [ Rename_order { order = name; name = order } ]
;;

let remove_order order state =
  let path = Orders.place_path (Order order) in
  let* removed = existing_order state order in
  let* _, references = references state order in
  match references with
  | _ :: _ -> Error [ Order_in_use { order; references } ]
  | [] ->
    (match Editor.remove_table state.text ~path with
     | Table_removed text ->
       let orders =
         List.filter (fun (known : order) -> not (String.equal known.id order)) state.orders
       in
       Ok ({ state with text; orders }, Some [ Set_order removed ])
     | Table_removal_refused refusal -> Error (invalid path (Editor.refusal_message refusal))
     | Table_absent ->
       Error (invalid path "the order has no table header of its own, so it is removed in the file"))
;;

(* --- Internal jobs and media seats --- *)

let write_job text ~path ~steps ~enabled ~max_output_tokens =
  let set key value text = Editor.edit_table_value text ~path ~key ~value in
  let if_stated change write text =
    match change with
    | None -> Ok text
    | Some value -> write value text
  in
  let write_steps steps text =
    match steps with
    | None -> set Orders.steps_key None text
    | Some steps ->
      (* Steps take the place of the runtime ids, and of the job's word on how
         those think. *)
      let* text = set Schema.exact_lane_slots_key None text in
      let* text = set "thinking" None text in
      Editor.edit_table_rows
        text
        ~path
        ~key:Orders.steps_key
        ~rows:(List.map Orders.row_of_step steps)
  in
  let* text = if_stated steps write_steps text in
  (* A job is on unless the file says otherwise. *)
  let* text =
    if_stated enabled (fun on -> set "enabled" (if on then None else Some (Editor.Bool false))) text
  in
  if_stated
    max_output_tokens
    (fun limit -> set "max_output_tokens" (Option.map (fun limit -> Editor.Int limit) limit))
    text
;;

let set_job ~job ~steps ~enabled ~max_output_tokens state =
  let path = Orders.place_path (Job job) in
  let is_job (known : job) = Schema.equal_exact_lane_owner known.owner job in
  let before = List.find_opt is_job state.jobs in
  let known =
    Option.value
      before
      ~default:
        { owner = job; enabled = true; max_output_tokens = None; steps = []; names_runtimes = false }
  in
  let gives_steps = Option.is_some (Option.join steps) in
  let after =
    { known with
      enabled = Option.value enabled ~default:known.enabled
    ; max_output_tokens = Option.value max_output_tokens ~default:known.max_output_tokens
    ; steps = Option.fold steps ~none:known.steps ~some:(Option.value ~default:[])
    ; names_runtimes = known.names_runtimes && not gives_steps
    }
  in
  let* text = refused path (write_job state.text ~path ~steps ~enabled ~max_output_tokens) in
  let others = List.filter (fun known -> not (is_job known)) state.jobs in
  let+ state =
    match steps, after with
    | Some None, { enabled = true; max_output_tokens = None; names_runtimes = false; _ } ->
      (* Nothing is left to say of the job. *)
      (match Editor.remove_table text ~path with
       | Table_removed text -> Ok { state with text; jobs = others }
       | Table_absent -> Ok { state with text; jobs = others }
       | Table_removal_refused refusal -> Error (invalid path (Editor.refusal_message refusal)))
    | (None | Some (Some _) | Some None), _ -> Ok { state with text; jobs = others @ [ after ] }
  in
  let back =
    match before with
    | None ->
      Some
        [ Set_job { job; steps = Some None; enabled = Some true; max_output_tokens = Some None } ]
    | Some { names_runtimes = true; _ } when gives_steps -> None
    | Some before ->
      let written = if List.is_empty before.steps then None else Some before.steps in
      Some
        [ Set_job
            { job
            ; steps = Option.map (fun _ -> written) steps
            ; enabled = Option.map (fun _ -> before.enabled) enabled
            ; max_output_tokens = Option.map (fun _ -> before.max_output_tokens) max_output_tokens
            }
        ]
  in
  state, back
;;

let set_media ~seat ~step state =
  let is_seat (known, _) = Schema.equal_media_seat known seat in
  let+ text =
    refused
      (Orders.place_path (Seat seat))
      (Editor.edit_table_row
         state.text
         ~path:(Editor.render_path Schema.media_table_path)
         ~key:(Schema.media_seat_key seat)
         ~row:(Option.map Orders.row_of_step step))
  in
  let others = List.filter (fun known -> not (is_seat known)) state.seats in
  let written = Option.map (fun step -> seat, Some step) step in
  ( { state with text; seats = others @ Option.to_list written }
  , match List.find_opt is_seat state.seats with
    | Some (_, None) -> None
    | Some (_, (Some _ as before)) -> Some [ Set_media { seat; step = before } ]
    | None -> Some [ Set_media { seat; step = None } ] )
;;

(* --- Models --- *)

(* Every list of steps, by the place that states it. *)
let steps_by_place ~jobs state =
  List.map (fun (order : order) -> Schema.Order order.id, order.steps) state.orders
  @ List.map (fun (job : job) -> Schema.Job job.owner, job.steps) jobs
  @ List.filter_map
      (fun (seat, step) -> Option.map (fun step -> Schema.Seat seat, [ step ]) step)
      state.seats
;;

let calls ~service ~model (step : Schema.order_step) =
  Runtime_service.equal step.service service && String.equal step.model model
;;

let replaced by (step : Schema.order_step) : Schema.order_step =
  { service = by.service
  ; model = by.model
  ; effort = Option.value by.effort ~default:step.effort
  ; thinking = Option.value by.thinking ~default:step.thinking
  ; request = Option.value by.request ~default:step.request
  ; accounts = (if Runtime_service.equal by.service step.service then step.accounts else None)
  }
;;

(* Two steps that come to the same one would leave the later with nobody new
   to call. *)
let each_once steps =
  List.fold_left
    (fun kept step ->
       if List.exists (Schema.equal_order_step step) kept then kept else step :: kept)
    []
    steps
  |> List.rev
;;

(* The change that writes each list of steps anew where one gives way. *)
let replacements ~service ~model ~effort ~by state =
  let gives_way (step : Schema.order_step) =
    calls ~service ~model step
    && (Option.is_none effort || Option.equal Effort.equal effort step.effort)
  in
  let anew steps change =
    if List.exists gives_way steps
    then
      Some
        (change
           (each_once
              (List.map (fun step -> if gives_way step then replaced by step else step) steps)))
    else None
  in
  List.filter_map
    (fun (order : order) -> anew order.steps (fun steps -> Set_order { order with steps }))
    state.orders
  @ List.filter_map
      (fun (job : job) ->
         anew job.steps (fun steps ->
           Set_job
             { job = job.owner; steps = Some (Some steps); enabled = None; max_output_tokens = None }))
      state.jobs
  @ List.filter_map
      (fun (seat, step) ->
         match step with
         | Some step when gives_way step -> Some (Set_media { seat; step = Some (replaced by step) })
         | Some _ | None -> None)
      state.seats
;;

(* What the file says of a model of a service, key by key. The loader has read
   the file, so each key holds its own type. *)
let described_facts state ~service ~model =
  let+ toml = toml_of state in
  Otoml.find_opt toml Otoml.get_table (Services.model_segments service model)
;;

let max_context_key = Orders.max_context_key
let tools_support_key = Services.tools_support_key

let description ~service ~model facts =
  let fact key read = Option.map read (List.assoc_opt key facts) in
  Describe_model
    { service
    ; model
    ; max_context = fact max_context_key Otoml.get_integer
    ; tools_support = fact tools_support_key Otoml.get_boolean
    }
;;

let describe_model ~service ~model ~max_context ~tools_support state =
  let* before = described_facts state ~service ~model in
  let table = Services.model_segments service model in
  let+ text =
    edit_values
      ~path:(Services.model_path service model)
      [ table, max_context_key, Option.map (fun window -> Editor.Int window) max_context
      ; table, tools_support_key, Option.map (fun takes -> Editor.Bool takes) tools_support
      ]
      state.text
  in
  ( { state with text }
  , Some
      [ (match before with
         | None -> Forget_model { service; model }
         | Some facts -> description ~service ~model facts)
      ] )
;;

let forget_model ~service ~model state =
  let path = Services.model_path service model in
  let* facts = described_facts state ~service ~model in
  let calling =
    List.filter (fun (_, steps) -> List.exists (calls ~service ~model) steps)
      (steps_by_place ~jobs:state.jobs state)
  in
  match facts, calling with
  | None, _ -> Error (invalid path "the file does not describe this model")
  | Some _, _ :: _ -> Error [ Model_in_use { service; model; places = List.map fst calling } ]
  | Some facts, [] ->
    (match Editor.remove_table state.text ~path with
     | Table_removed text ->
       let written (key, _) = List.mem key [ max_context_key; tools_support_key ] in
       Ok
         ( { state with text }
         , if List.for_all written facts then Some [ description ~service ~model facts ] else None )
     | Table_removal_refused refusal -> Error (invalid path (Editor.refusal_message refusal))
     | Table_absent ->
       Error (invalid path "the model has no table header of its own, so it is removed in the file"))
;;

(* --- Accounts --- *)

let find_service state name =
  List.find_opt
    (fun (service : Schema.service) -> Runtime_service.equal service.name name)
    state.config.orders.services
;;

let with_services (config : Schema.config) services =
  { config with orders = { config.orders with services } }
;;

let set_service ~service ~accounts ~start state =
  let table = Services.table_segments service in
  let+ text =
    edit_values
      ~path:(Services.service_path service)
      [ table, Services.accounts_key, Option.map (fun accounts -> Editor.String_list accounts) accounts
      ; ( table
        , Services.start_key
        , match (start : Runtime_lane.order) with
          | Fixed -> None
          | Spread_by_keeper -> Some (Editor.String (Services.start_name start)) )
      ]
      state.text
  in
  let before = find_service state service in
  let settled : Schema.service =
    { name = service
    ; accounts =
        (match accounts with
         | Some accounts -> In_order accounts
         | None -> Services.unstated_accounts ~providers:state.config.providers service)
    ; start
    ; models = Option.fold before ~none:[] ~some:(fun (service : Schema.service) -> service.models)
    }
  in
  let others =
    List.filter
      (fun (known : Schema.service) -> not (Runtime_service.equal known.name service))
      state.config.orders.services
  in
  ( { state with text; config = with_services state.config (settled :: others) }
  , Some
      [ (match before with
         | Some { accounts = In_order accounts; start; _ } ->
           Set_service { service; accounts = Some accounts; start }
         | Some { accounts = Only _ | Nobody | Undecided _; start; _ } ->
           Set_service { service; accounts = None; start }
         | None -> Set_service { service; accounts = None; start = Fixed })
      ] )
;;

let set_account ~account ~enabled ~label ~max_concurrent state =
  let path = Editor.render_path [ Ns.(key Providers); account ] in
  let* before =
    List.find_opt (fun (known : Schema.provider) -> String.equal known.id account) state.config.providers
    |> Option.to_result ~none:(invalid path "no account has this name")
  in
  let table = [ Ns.(key Providers); account ] in
  let stated change key write = Option.map (fun value -> table, key, write value) change in
  let+ text =
    edit_values
      ~path
      (List.filter_map
         Fun.id
         [ (* An account is on unless the file says otherwise. *)
           stated enabled "enabled" (fun on -> if on then None else Some (Editor.Bool false))
         ; stated label "display-name" (fun label -> Some (Editor.String label))
         ; stated
             max_concurrent
             Runtime_number_key.(name Max_concurrent)
             (Option.map (fun count -> Editor.Int count))
         ])
      state.text
  in
  let after : Schema.provider =
    { before with
      enabled = Option.value enabled ~default:before.enabled
    ; display_name = Option.value label ~default:before.display_name
    ; max_concurrent = Option.value max_concurrent ~default:before.max_concurrent
    }
  in
  let providers =
    List.map
      (fun (known : Schema.provider) -> if String.equal known.id account then after else known)
      state.config.providers
  in
  let settle (service : Schema.service) =
    match service.accounts with
    | In_order _ -> service
    | Only _ | Nobody | Undecided _ ->
      { service with accounts = Services.unstated_accounts ~providers service.name }
  in
  let config =
    with_services { state.config with providers } (List.map settle state.config.orders.services)
  in
  ( { state with text; config }
  , Some
      [ Set_account
          { account
          ; enabled = Option.map (fun _ -> before.enabled) enabled
          ; label = Option.map (fun _ -> before.display_name) label
          ; max_concurrent = Option.map (fun _ -> before.max_concurrent) max_concurrent
          }
      ] )
;;

let set_context_cap cap state =
  let+ text =
    edit_values
      ~path:(Ns.key Ns.Runtime)
      [ runtime_table, max_context_key, Option.map (fun window -> Editor.Int window) cap ]
      state.text
  in
  let before = state.config.orders.context_cap in
  let orders = { state.config.orders with context_cap = cap } in
  { state with text; config = { state.config with orders } }, Some [ Set_context_cap before ]
;;

(* --- The whole request --- *)

let rec make state = function
  | Set_order order -> set_order order state
  | Rename_order { order; name } -> rename_order ~order ~name state
  | Remove_order order -> remove_order order state
  | Set_default order ->
    let back = Set_default state.config.default_runtime_id in
    let+ state = set_routes [ Text.Default_runtime ] order state in
    state, Some [ back ]
  | Set_spare order ->
    let back = Set_spare state.config.spare_lane_id in
    let+ state = set_routes [ Text.Spare_lane ] order state in
    state, Some [ back ]
  | Assign { keepers; order } -> assign keepers order state
  | Replace_model { service; model; effort; by } ->
    (match replacements ~service ~model ~effort ~by state with
     | [] ->
       Error
         (invalid
            (Ns.key Ns.Runtime)
            (Printf.sprintf "no step calls %s of %s" model (Runtime_service.name service)))
     | changes -> make_all state changes)
  | Set_service { service; accounts; start } -> set_service ~service ~accounts ~start state
  | Describe_model { service; model; max_context; tools_support } ->
    describe_model ~service ~model ~max_context ~tools_support state
  | Forget_model { service; model } -> forget_model ~service ~model state
  | Set_account { account; enabled; label; max_concurrent } ->
    set_account ~account ~enabled ~label ~max_concurrent state
  | Set_job { job; steps; enabled; max_output_tokens } ->
    set_job ~job ~steps ~enabled ~max_output_tokens state
  | Set_media { seat; step } -> set_media ~seat ~step state
  | Set_context_cap cap -> set_context_cap cap state

(* The last change is taken back first. *)
and make_all state changes =
  List.fold_left
    (fun made change ->
       let* state, undo = made in
       let+ state, back = make state change in
       ( state
       , match back, undo with
         | Some back, Some later -> Some (back @ later)
         | None, (Some _ | None) | Some _, None -> None ))
    (Ok (state, Some []))
    changes
;;

(* The accounts that are on and answer the step. *)
let answering state (step : Schema.order_step) =
  let is_on account =
    List.exists
      (fun (known : Schema.provider) -> known.enabled && String.equal known.id account)
      state.config.providers
  in
  match Schema.accounts_of_step ~services:state.config.orders.services step with
  | In_order accounts -> Ok (List.filter is_on accounts)
  | Only account -> Ok [ account ]
  | Nobody -> Ok []
  | Undecided accounts -> Error (step.service, accounts)
;;

(* A step the file already had may wait for an account; one this request writes
   has to have somebody to call. *)
let unanswered ~known state (place, steps) =
  let answers = List.map (answering state) steps in
  let silent = function
    | Ok [] -> true
    | Ok (_ :: _) | Error _ -> false
  in
  if List.for_all silent answers
  then [ Nobody_answers { place; step = None } ]
  else
    List.combine steps answers
    |> List.mapi (fun index (step, answer) ->
      if silent answer && not (List.exists (Schema.equal_order_step step) known)
      then Some (Nobody_answers { place; step = Some index })
      else None)
    |> List.filter_map Fun.id
;;

(* A job that is off calls nobody, and one that names runtimes has no step to
   judge. *)
let walked state =
  steps_by_place
    ~jobs:(List.filter (fun job -> job.enabled && not job.names_runtimes) state.jobs)
    state
;;

let undecided state =
  List.concat_map snd (steps_by_place ~jobs:state.jobs state)
  |> List.fold_left
       (fun found step ->
          match answering state step with
          | Ok _ -> found
          | Error (service, _) when List.exists (fun (known, _) -> Runtime_service.equal known service) found
            -> found
          | Error named -> named :: found)
       []
  |> List.rev_map (fun (service, accounts) -> Accounts_undecided { service; accounts })
;;

let stated_steps = List.map (fun (answered : Schema.answered_step) -> answered.step)

let stated_order (order : Schema.order) : order =
  { id = order.id; steps = stated_steps order.steps; max_context = order.max_context }
;;

let stated_job (job : Schema.exact_output_lane_decl) : job =
  { owner = job.owner
  ; enabled = job.enabled
  ; max_output_tokens = job.max_output_tokens
  ; steps = stated_steps job.steps
  ; names_runtimes =
      Option.is_some job.thinking || (List.is_empty job.steps && not (List.is_empty job.slot_ids))
  }
;;

let stated_seat media seat =
  match Schema.media_step media seat, Schema.media_runtime media seat with
  | Some answered, (Some _ | None) -> Some (seat, Some answered.step)
  | None, Some _ -> Some (seat, None)
  | None, None -> None
;;

let plan ~content (config : Schema.config) changes =
  let before =
    { text = content
    ; config
    ; orders = List.map stated_order config.orders.declared
    ; jobs = List.map stated_job config.exact_output_lane_decls
    ; seats = List.filter_map (stated_seat config.media) Schema.all_of_media_seat
    }
  in
  let* state, undo = make_all before changes in
  let known = List.concat_map snd (steps_by_place ~jobs:before.jobs before) in
  match undecided state @ List.concat_map (unanswered ~known state) (walked state) with
  | [] -> Ok { text = state.text; undo }
  | refusals -> Error refusals
;;

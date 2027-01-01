module Schema = Runtime_schema
module Text = Runtime_config_text
module Editor = Toml_line_editor
module Orders = Runtime_toml_orders
module Services = Runtime_toml_services
module Facts = Runtime_toml_models
module Thinking = Runtime_model_thinking
module New_account = Runtime_new_account
module Admission = Runtime_order_admission
module Effort = Llm_provider.Reasoning_effort
module Keeper_name = Keeper_id.Keeper_name
module Ns = Runtime_toml_namespace
open Result.Syntax

(* A job the file says something of ({!says_nothing}). *)
type job =
  { owner : Schema.exact_lane_owner
  ; enabled : bool
  ; max_output_tokens : int option
  ; steps : Schema.order_step list option
  }
[@@deriving eq]

type order =
  { id : string
  ; steps : Runtime_schema.order_step list
  ; max_context : int option
  }
[@@deriving eq]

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
  | Set_default of string
  | Set_spare of string option
  | Set_takes_spare of
      { order : string
      ; takes_spare : bool
      }
  | Assign of
      { keepers : Keeper_id.Keeper_name.t list
      ; order : string
      }
  | Unassign of string list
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
      ; efforts : Llm_provider.Reasoning_effort.t list option option
      ; images_support : bool option option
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
  | Forget_job of Schema.exact_lane_owner
  | Set_media of
      { seat : Runtime_schema.media_seat
      ; step : Runtime_schema.order_step option
      }
  | Disconnect_account of
      { account : string
      ; with_steps : (Runtime_schema.step_place * int) list
      }
  | Set_context_cap of int option

type call =
  { order : string
  ; model : string
  ; effort : Llm_provider.Reasoning_effort.t option
  }

type connection =
  { account : Runtime_new_account.t
  ; call : call option
  }

type refusal =
  | Already_connected of string
  | Order_absent of
      { order : string
      ; named_by : Runtime_config_text.route_reference list
      }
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
  | Count_missing of Runtime_config_error.exact_lane_cli_slot_seats_undeclared
  | Deadline_missing of Runtime_config_error.exact_slot_body_deadline_gap
  | Limit_missing of Standalone_lane.t
  | Differs_only_in_case of Runtime_name_case.t
  | Step_at_fault of Runtime_config_error.order_refusal
  | Invalid of
      { path : string
      ; message : string
      }

type plan =
  { text : string
  ; config : Schema.config
  ; undo : change list option
  ; comments_lost : bool
  ; order_names : (string * string) list
  }

(* A media seat the file fills. *)
type seat = Schema.media_seat * Schema.order_step [@@deriving eq]

(* A job of MASC with nothing in its table is what it is without one, unless its
   table has to state a limit. A job of an add-on is there by its table, whatever
   that holds. *)
let says_nothing (job : job) =
  match job.owner with
  | Addon (_ : Schema.addon_lane) -> false
  | Builtin lane ->
    (not (Standalone_lane.states_output_limit lane))
    && Bool.equal job.enabled (Schema.on_by_default job.owner)
    && Option.is_none job.steps
    && Option.is_none job.max_output_tokens
;;

let that_say_something = List.filter (fun job -> not (says_nothing job))

(* What the changes made so far come to. [config] holds the accounts, the
   services and the routes as they stand; the steps are kept apart, as the file
   states them. [without_spare] are the orders whose turns do not go on in the
   spare one. [known] are the
   steps the file already had, with the place each stood in: they may wait for
   an account, and one the request writes may not. [names] are the orders the
   file already had and that are still there, each with its name then and now. *)
type state =
  { text : string
  ; config : Schema.config
  ; orders : order list
  ; without_spare : string list
  ; jobs : job list
  ; seats : seat list
  ; known : (Schema.step_place * Schema.order_step) list
  ; names : (string * string) list
  }

let invalid path message = [ Invalid { path; message } ]
let refused path edit = Result.map_error (fun refusal -> invalid path (Editor.refusal_message refusal)) edit

let edit_values ~path values text =
  Editor.edit_nested_values text values
  |> Result.map_error (fun error -> invalid path (Editor.nested_edit_error_message error))
;;

let toml_of text =
  Otoml.Parser.from_string_result text
  |> Result.map_error (fun detail -> invalid "" ("runtime config parse failed: " ^ detail))
;;

(* What a change states and the file does not say already. *)
let changed equal now stated =
  Option.bind stated (fun value -> if equal value now then None else Some value)
;;

(* A table that dotted keys or its parent hold has no section to edit. *)
let no_section path what =
  invalid
    path
    (Printf.sprintf "this has no table header of its own, so it is %s in the file" what)
;;

(* The text without the section, or [None] when it has none. *)
let without_section text ~path =
  match Editor.remove_table text ~path with
  | Table_removed text -> Ok (Some text)
  | Table_absent -> Ok None
  | Table_removal_refused refusal -> Error (invalid path (Editor.refusal_message refusal))
;;

let remove_section text ~path =
  let* removed = without_section text ~path in
  Option.to_result ~none:(no_section path "removed") removed
;;

(* The text without the table when it says nothing. One with a comment in it
   stays. *)
let without_silent_table text segments =
  let* toml = toml_of text in
  match Otoml.find_opt toml Otoml.get_table segments with
  | None | Some (_ :: _) -> Ok text
  | Some [] ->
    let+ removed = without_section text ~path:(Editor.render_path segments) in
    (match removed with
     | Some rest when Int.equal (Editor.comment_count rest) (Editor.comment_count text) -> rest
     | Some _ | None -> text)
;;

(* --- Names --- *)

let find_order state id = List.find_opt (fun (order : order) -> String.equal order.id id) state.orders

let existing_order state id =
  Option.to_result ~none:[ Order_absent { order = id; named_by = [] } ] (find_order state id)
;;

let is_order state name = Option.is_some (find_order state name)

(* A tool that assigns a Keeper trims the order name it receives. It would
   not find a name with a space at either end. *)
let name_is_free state name =
  if not (String.equal name (String.trim name))
  then
    Error
      (invalid
         (Orders.place_path (Order name))
         "the name of an order has no space before or after it")
  else if is_order state name
  then Error [ Order_exists name ]
  else Ok ()
;;

(* --- Routes --- *)

let runtime_table = [ Ns.(key Runtime) ]

let route_edit value (route : Text.route_reference) =
  match route with
  | Decision_order None -> [ Ns.key Ns.System_one ], "order", value
  | Decision_order (Some job) ->
    [ Ns.key Ns.System_one; "routes" ], Schema.system_one_job_key job, value
  | Keeper_assignment keeper -> Text.assignments_path, keeper, value
  | Default_runtime -> runtime_table, "default", value
  | Spare_lane -> runtime_table, "spare", value
;;

let route_config name (config : Schema.config) : Text.route_reference -> Schema.config = function
  | Decision_order job ->
    (* Only renaming an order writes these references. *)
    (match name with
     | None -> config
     | Some id ->
       let policy = config.system_one in
       let route = Schema.Model_order id in
       let system_one =
         match job with
         | None -> { policy with default_route = Some route }
         | Some changed ->
           let routes = List.map (fun (key, previous) ->
             key, (if Schema.equal_system_one_job changed key then route else previous)) policy.routes in
           { policy with routes }
       in
       { config with system_one })
  | Default_runtime -> { config with default_runtime_id = name }
  | Spare_lane -> { config with spare_lane_id = name }
  | Keeper_assignment keeper ->
    let others = List.remove_assoc keeper config.keeper_assignments in
    { config with
      keeper_assignments =
        (match name with
         | None -> others
         | Some id -> (keeper, id) :: others)
    }
;;

let set_routes routes name state =
  let* () =
    match name with
    | Some id when not (is_order state id) ->
      Error [ Order_absent { order = id; named_by = routes } ]
    | Some _ | None -> Ok ()
  in
  let value = Option.map (fun id -> Editor.String id) name in
  let+ text =
    edit_values ~path:(Ns.key Ns.Runtime) (List.map (route_edit value) routes) state.text
  in
  { state with text; config = List.fold_left (route_config name) state.config routes }
;;

let assign names order state =
  let order_of name = List.assoc_opt name state.config.keeper_assignments in
  let walks order name = Option.equal String.equal (order_of name) order in
  let moving = List.filter (fun name -> not (walks order name)) names in
  (* A row taken out for a name no Keeper can have is not written again. *)
  let goes_back before =
    let names = List.filter (walks before) moving in
    match before with
    | None -> Some (Unassign names)
    | Some order ->
      (match List.filter_map (fun name -> Result.to_option (Keeper_name.of_string name)) names with
       | [] -> None
       | _ :: _ as keepers -> Some (Assign { keepers; order }))
  in
  let back =
    List.sort_uniq (Option.compare String.compare) (List.map order_of moving)
    |> List.filter_map goes_back
  in
  let+ state =
    set_routes (List.map (fun name -> Text.Keeper_assignment name) moving) order state
  in
  state, Some back
;;

(* --- Orders --- *)

(* What stands as it was is not written again: an array written anew loses the
   comments between its rows. *)
let write_order ~before text ({ id; steps; max_context } : order) =
  let path = Orders.place_path (Order id) in
  let steps_stand, cap_stands =
    match before with
    | None -> false, false
    | Some (before : order) ->
      ( List.equal Schema.equal_order_step before.steps steps
      , Option.equal Int.equal before.max_context max_context )
  in
  if steps_stand && cap_stands
  then Ok text
  else if Option.is_some before && not (Editor.has_table text ~path)
  then Error (no_section path "changed")
  else
    refused
      path
      (let* text =
         if steps_stand
         then Ok text
         else
           Editor.edit_table_rows
             text
             ~path
             ~key:Orders.steps_key
             ~rows:(List.map Orders.row_of_step steps)
       in
       if cap_stands
       then Ok text
       else
         Editor.edit_table_value
           text
           ~path
           ~key:Orders.max_context_key
           ~value:(Option.map (fun window -> Editor.Int window) max_context))
;;

let set_order (order : order) state =
  let before = find_order state order.id in
  let* () = if Option.is_some before then Ok () else name_is_free state order.id in
  let+ text = write_order ~before state.text order in
  match before with
  | None -> { state with text; orders = state.orders @ [ order ] }, Some [ Remove_order order.id ]
  | Some before ->
    let orders =
      List.map
        (fun (known : order) -> if String.equal known.id order.id then order else known)
        state.orders
    in
    { state with text; orders }, Some [ Set_order before ]
;;

let rename_order ~order ~name state =
  let path = Orders.place_path (Order order) in
  let* renamed = existing_order state order in
  if String.equal order name
  then Ok (state, Some [])
  else
    let* () = name_is_free state name in
    let references = Text.order_references state.config ~order in
    let* text =
      match Editor.rename_table state.text ~path ~to_path:(Orders.place_path (Order name)) with
      | Table_renamed text -> Ok text
      | Table_rename_conflict -> Error [ Order_exists name ]
      | Table_rename_refused refusal -> Error (invalid path (Editor.refusal_message refusal))
      | Table_rename_absent -> Error (no_section path "renamed")
    in
    let orders =
      List.map
        (fun (known : order) ->
           if String.equal known.id order then { renamed with id = name } else known)
        state.orders
    in
    let names =
      List.map (fun (was, now) -> was, if String.equal now order then name else now) state.names
    in
    let known =
      List.map
        (fun (place, step) ->
           ( (if Schema.equal_step_place place (Order order) then Schema.Order name else place)
           , step ))
        state.known
    in
    let without_spare =
      List.map (fun id -> if String.equal id order then name else id) state.without_spare
    in
    let+ state =
      set_routes references (Some name) { state with text; orders; without_spare; names; known }
    in
    state, Some [ Rename_order { order = name; name = order } ]
;;

let remove_order order state =
  let* removed = existing_order state order in
  match Text.order_references state.config ~order with
  | _ :: _ as references -> Error [ Order_in_use { order; references } ]
  | [] ->
    let+ text = remove_section state.text ~path:(Orders.place_path (Order order)) in
    let orders =
      List.filter (fun (known : order) -> not (String.equal known.id order)) state.orders
    in
    let names = List.filter (fun (_, now) -> not (String.equal now order)) state.names in
    let kept, without_spare = List.partition (String.equal order) state.without_spare in
    ( { state with text; orders; without_spare; names }
    , Some
        (Set_order removed
         :: List.map (fun order -> Set_takes_spare { order; takes_spare = false }) kept) )
;;

(* An order goes on in the spare one unless it says that it does not. *)
let set_takes_spare ~order ~takes_spare state =
  let* (_ : order) = existing_order state order in
  let before = not (List.exists (String.equal order) state.without_spare) in
  if Bool.equal before takes_spare
  then Ok (state, Some [])
  else
    let path = Orders.place_path (Order order) in
    let* () =
      if Editor.has_table state.text ~path then Ok () else Error (no_section path "changed")
    in
    let+ text =
      refused
        path
        (Editor.edit_table_value
           state.text
           ~path
           ~key:Orders.takes_spare_key
           ~value:(if takes_spare then None else Some (Editor.Bool false)))
    in
    let others = List.filter (fun id -> not (String.equal id order)) state.without_spare in
    let without_spare = if takes_spare then others else order :: others in
    { state with text; without_spare }, Some [ Set_takes_spare { order; takes_spare = before } ]
;;

(* --- Internal jobs and media seats --- *)

let write_job text ~job ~path ~steps ~enabled ~max_output_tokens =
  let set key value text = Editor.edit_table_value text ~path ~key ~value in
  let if_changed change write text =
    match change with
    | None -> Ok text
    | Some value -> write value text
  in
  let write_steps steps text =
    match steps with
    | None -> set Orders.steps_key None text
    | Some steps ->
      Editor.edit_table_rows
        text
        ~path
        ~key:Orders.steps_key
        ~rows:(List.map Orders.row_of_step steps)
  in
  let* text = if_changed steps write_steps text in
  (* The file says only what differs from the job without a word on it. *)
  let* text =
    if_changed
      enabled
      (fun on ->
         set
           "enabled"
           (if Bool.equal on (Schema.on_by_default job) then None else Some (Editor.Bool on)))
      text
  in
  if_changed
    max_output_tokens
    (fun limit -> set "max_output_tokens" (Option.map (fun limit -> Editor.Int limit) limit))
    text
;;

let is_job owner (known : job) = Schema.equal_exact_lane_owner known.owner owner
let other_jobs state owner = List.filter (fun known -> not (is_job owner known)) state.jobs

let set_job ~(job : Schema.exact_lane_owner) ~steps ~enabled ~max_output_tokens state =
  let path = Orders.place_path (Job job) in
  let before = List.find_opt (is_job job) state.jobs in
  (* Its table is what gives an add-on the job, so saying that it is like any
     other puts an empty one there. *)
  let is_given =
    match job, before with
    | Addon (_ : Schema.addon_lane), None ->
      Option.is_some steps || Option.is_some enabled || Option.is_some max_output_tokens
    | Addon (_ : Schema.addon_lane), Some _ | Builtin (_ : Standalone_lane.t), (Some _ | None) ->
      false
  in
  let known =
    Option.value
      before
      ~default:
        { owner = job
        ; enabled = Schema.on_by_default job
        ; max_output_tokens = None
        ; steps = None
        }
  in
  let steps = changed (Option.equal (List.equal Schema.equal_order_step)) known.steps steps in
  let enabled = changed Bool.equal known.enabled enabled in
  let max_output_tokens =
    changed (Option.equal Int.equal) known.max_output_tokens max_output_tokens
  in
  let after =
    { known with
      enabled = Option.value enabled ~default:known.enabled
    ; max_output_tokens = Option.value max_output_tokens ~default:known.max_output_tokens
    ; steps = Option.value steps ~default:known.steps
    }
  in
  if
    (not is_given)
    && Option.is_none steps
    && Option.is_none enabled
    && Option.is_none max_output_tokens
  then Ok (state, Some [])
  else (
    let* text =
      if Option.is_some before && not (Editor.has_table state.text ~path)
      then Error (no_section path "changed")
      else
        refused
          path
          (let* text = write_job state.text ~job ~path ~steps ~enabled ~max_output_tokens in
           if is_given then Editor.add_table text ~path else Ok text)
    in
    (* An empty table reads like none here, and a server that does not know the
       job refuses the whole file for its name. *)
    let+ text =
      if says_nothing after
      then without_silent_table text (Schema.exact_lane_table_path job)
      else Ok text
    in
    ( { state with text; jobs = other_jobs state job @ that_say_something [ after ] }
    , match before with
      | None -> Some [ Forget_job job ]
      | Some before ->
        Some
          [ Set_job
              { job
              ; steps = Option.map (fun _ -> before.steps) steps
              ; enabled = Option.map (fun _ -> before.enabled) enabled
              ; max_output_tokens = Option.map (fun _ -> before.max_output_tokens) max_output_tokens
              }
          ] ))
;;

let stating ({ owner; enabled; max_output_tokens; steps } : job) =
  Set_job
    { job = owner
    ; steps = Some steps
    ; enabled = Some enabled
    ; max_output_tokens = Some max_output_tokens
    }
;;

let forget_job job state =
  match List.find_opt (is_job job) state.jobs with
  | None -> Ok (state, Some [])
  | Some known ->
    let+ text = remove_section state.text ~path:(Orders.place_path (Job job)) in
    ( { state with text; jobs = other_jobs state job }
    , Some [ stating known ] )
;;

let set_media ~seat ~step state =
  let is_seat (known, _) = Schema.equal_media_seat known seat in
  let before = Option.map snd (List.find_opt is_seat state.seats) in
  let table = Editor.render_path Schema.media_table_path in
  if Option.equal Schema.equal_order_step before step
  then Ok (state, Some [])
  else if (not (List.is_empty state.seats)) && not (Editor.has_table state.text ~path:table)
  then Error (no_section table "changed")
  else
    let+ text =
      refused
        (Orders.place_path (Seat seat))
        (Editor.edit_table_row
           state.text
           ~path:table
           ~key:(Schema.media_seat_key seat)
           ~row:(Option.map Orders.row_of_step step))
    in
    let others = List.filter (fun known -> not (is_seat known)) state.seats in
    let filled = Option.map (fun step -> seat, step) step in
    ( { state with text; seats = others @ Option.to_list filled }
    , Some [ Set_media { seat; step = before } ] )
;;

(* --- Models --- *)

(* Every list of steps, by the place that states it. *)
let steps_by_place state =
  List.map (fun (order : order) -> Schema.Order order.id, order.steps) state.orders
  @ List.filter_map
      (fun (job : job) -> Option.map (fun steps -> Schema.Job job.owner, steps) job.steps)
      state.jobs
  @ List.map (fun (seat, step) -> Schema.Seat seat, [ step ]) state.seats
;;

let calls ~service ~model (step : Schema.order_step) =
  Runtime_service.equal step.service service && String.equal step.model model
;;

(* The accounts and the request values of a step are of its service. *)
let replaced by (step : Schema.order_step) : Schema.order_step =
  let same_service = Runtime_service.equal by.service step.service in
  { service = by.service
  ; model = by.model
  ; effort = Option.value by.effort ~default:step.effort
  ; thinking = Option.value by.thinking ~default:step.thinking
  ; request = Option.value by.request ~default:(if same_service then step.request else [])
  ; accounts = (if same_service then step.accounts else None)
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

(* The changes that write each list of steps [anew] gives another for. A job
   left without a step follows the default order, and MASC fills a seat left
   without one. *)
let rewritten anew state =
  List.filter_map
    (fun (order : order) ->
       Option.map (fun steps -> Set_order { order with steps }) (anew order.steps))
    state.orders
  @ List.filter_map
      (fun (job : job) ->
         Option.bind job.steps anew
         |> Option.map (fun steps ->
           Set_job
             { job = job.owner
             ; steps = Some (if List.is_empty steps then None else Some steps)
             ; enabled = None
             ; max_output_tokens = None
             }))
      state.jobs
  @ List.filter_map
      (fun (seat, step) ->
         anew [ step ]
         |> Option.map (fun steps -> Set_media { seat; step = List.nth_opt steps 0 }))
      state.seats
;;

let replacements ~service ~model ~effort ~by state =
  let gives_way (step : Schema.order_step) =
    calls ~service ~model step
    && (Option.is_none effort || Option.equal Effort.equal effort step.effort)
  in
  let replace step = if gives_way step then replaced by step else step in
  rewritten
    (fun steps ->
       if List.exists gives_way steps then Some (each_once (List.map replace steps)) else None)
    state
;;

(* What the file says of a model of a service, key by key. The loader has read
   the file, so each key holds its own type. *)
let described_facts state ~service ~model =
  let+ toml = toml_of state.text in
  Otoml.find_opt toml Otoml.get_table (Services.model_segments service model)
;;

let max_context_key = Orders.max_context_key
let tools_support_key = Services.tools_support_key
let capabilities_key = Runtime_number_key.capabilities_table
let capabilities_segments service model = Services.model_segments service model @ [ capabilities_key ]

(* What a change can write in the table of a model. [tells_claude] is a person's
   to write: the table says how Claude's API is told to think, and then a level
   goes out beside [thinks]. *)
type description =
  { window : int option
  ; tools : bool option
  ; thinks : bool option
  ; control : Schema.thinking_control_format option
  ; levels : Effort.t list option
  ; images : bool option
  ; tells_claude : bool
  }
[@@deriving eq]

let undescribed =
  { window = None
  ; tools = None
  ; thinks = None
  ; control = None
  ; levels = None
  ; images = None
  ; tells_claude = false
  }
;;

let description_of ~path facts =
  let fact key read = Option.map read (List.assoc_opt key facts) in
  let+ capabilities =
    match List.assoc_opt capabilities_key facts with
    | None -> Ok Schema.model_capabilities_default
    | Some table ->
      Facts.parse_model_capabilities ~path table
      |> Result.map_error
           (List.map (fun ({ path; message } : Runtime_toml_base.parse_error) ->
              Invalid { path; message }))
  in
  { window = fact max_context_key Otoml.get_integer
  ; tools = fact tools_support_key Otoml.get_boolean
  ; thinks = fact Services.thinking_support_key Otoml.get_boolean
  ; control = capabilities.declared_thinking_control_format
  ; levels = capabilities.accepted_reasoning_efforts
  ; images = capabilities.supports_image_input
  ; tells_claude = Option.is_some capabilities.anthropic_thinking_control
  }
;;

(* What the table says once a change has had its word. Levels are written with
   what carries them to the model, and go with it. Where the table says that the
   model thinks and no level goes out beside that, they are refused: the line is
   a person's, and no change could write it back. *)
let redescribed ~path ~beside ~max_context ~tools_support ~efforts ~images_support now =
  let is_control format = Option.equal Schema.equal_thinking_control_format now.control (Some format) in
  let now =
    { now with
      window = max_context
    ; tools = tools_support
    ; images = Option.value images_support ~default:now.images
    }
  in
  match (efforts : Effort.t list option option), beside with
  | None, (Ok _ | Error _) -> Ok now
  | Some None, (Ok _ | Error _) ->
    Ok
      { now with
        thinks = None
      ; control = (if is_control Reasoning_effort then None else now.control)
      ; levels = None
      }
  | Some (Some []), (Ok _ | Error _) ->
    Ok { now with thinks = Some false; control = None; levels = None }
  | Some (Some (_ :: _)), Error reason -> Error (invalid path reason)
  | Some (Some (_ :: _ as levels)), Ok { Thinking.support; control } ->
    let is_unsaid = Option.is_none now.control || is_control No_thinking_control in
    let+ thinks =
      match support, now.thinks with
      | Needed, (Some _ | None) | Allowed, Some true -> Ok (Some true)
      | (Allowed | Refused), (Some false | None) -> Ok None
      | Refused, Some true when now.tells_claude -> Ok (Some true)
      | Refused, Some true ->
        Error
          (invalid
             (path ^ "." ^ Services.thinking_support_key)
             (Printf.sprintf
                "no level goes out to the API of this service while this is true; take the line \
                 out, or state %s in [%s.%s] as well"
                Facts.anthropic_thinking_control_key
                path
                capabilities_key))
    in
    { now with
      thinks
    ; control = (if control && is_unsaid then Some Reasoning_effort else now.control)
    ; levels = Some levels
    }
;;

(* The editor goes past a key that says so already. A control that stays is left
   out: it has more than one spelling, and one of them comes with a word of the
   chat template under a key of its own. *)
let description_edits ~service ~model ~before after =
  let table = Services.model_segments service model in
  let capabilities = capabilities_segments service model in
  let flag = Option.map (fun flag -> Editor.Bool flag) in
  let control =
    if Option.equal Schema.equal_thinking_control_format before.control after.control
    then []
    else
      [ ( capabilities
        , Facts.thinking_control_format_key
        , Option.map
            (fun control -> Editor.String (Facts.thinking_control_format_name control))
            after.control )
      ; capabilities, Facts.thinking_control_token_key, None
      ]
  in
  [ table, max_context_key, Option.map (fun window -> Editor.Int window) after.window
  ; table, tools_support_key, flag after.tools
  ; table, Services.thinking_support_key, flag after.thinks
  ]
  @ control
  @ [ ( capabilities
      , Facts.accepted_reasoning_efforts_key
      , Option.map
          (fun levels -> Editor.String_list (List.map Effort.to_string levels))
          after.levels )
    ; capabilities, Facts.supports_image_input_key, flag after.images
    ]
;;

let beside_levels state ~service ~model =
  Thinking.beside_levels (Llm_provider.Catalog_snapshot.current ()) state.config service ~model
;;

(* The change that brings the table from what it says [now] to what it said
   [before]. No change writes some of what a person can. *)
let change_back state ~service ~model ~now before =
  let path = Services.model_path service model in
  let beside = beside_levels state ~service ~model in
  let max_context = before.window in
  let tools_support = before.tools in
  let images_support =
    if Option.equal Bool.equal now.images before.images then None else Some before.images
  in
  let says_so efforts =
    match redescribed ~path ~beside ~max_context ~tools_support ~efforts ~images_support now with
    | Ok after -> equal_description after before
    | Error (_ : refusal list) -> false
  in
  List.find_opt says_so [ None; Some None; Some (Some []); Some before.levels ]
  |> Option.map (fun efforts ->
    Describe_model { service; model; max_context; tools_support; efforts; images_support })
;;

let describe_model ~service ~model ~max_context ~tools_support ~efforts ~images_support state =
  let path = Services.model_path service model in
  let* () =
    match (service : Runtime_service.t), efforts, images_support with
    | (Claude_code | Codex | Acp _), Some _, (Some _ | None)
    | (Claude_code | Codex | Acp _), None, Some _ ->
      Error (invalid path "efforts and images_support are for a service called over its API")
    | (Claude_code | Codex | Acp _), None, None | Http _, (Some _ | None), (Some _ | None) -> Ok ()
  in
  let* facts = described_facts state ~service ~model in
  let* before = description_of ~path (Option.value facts ~default:[]) in
  let* after =
    redescribed
      ~path
      ~beside:(beside_levels state ~service ~model)
      ~max_context
      ~tools_support
      ~efforts
      ~images_support
      before
  in
  let* text = edit_values ~path (description_edits ~service ~model ~before after) state.text in
  let+ text = without_silent_table text (capabilities_segments service model) in
  ( { state with text }
  , match facts with
    | Some _ -> Option.map (fun change -> [ change ]) (change_back state ~service ~model ~now:after before)
    | None when Editor.has_table text ~path -> Some [ Forget_model { service; model } ]
    (* It went into a table its parent writes inline, and no change takes it
       out of there. *)
    | None -> None )
;;

let forget_model ~service ~model state =
  let path = Services.model_path service model in
  let* facts = described_facts state ~service ~model in
  let calling =
    List.filter
      (fun (_, steps) -> List.exists (calls ~service ~model) steps)
      (steps_by_place state)
  in
  match facts, calling with
  | None, _ -> Error (invalid path "the file does not describe this model")
  | Some _, _ :: _ -> Error [ Model_in_use { service; model; places = List.map fst calling } ]
  | Some facts, [] ->
    let* before = description_of ~path facts in
    let* text = remove_section state.text ~path in
    (* The table of what it can do may stand further down, and would keep the
       model in the file. *)
    let* rest =
      without_section text ~path:(Editor.render_path (capabilities_segments service model))
    in
    let state = { state with text = Option.value rest ~default:text } in
    let* left = described_facts state ~service ~model in
    let only keys = List.for_all (fun (key, (_ : Otoml.t)) -> List.mem key keys) in
    let can_be_written =
      only
        [ max_context_key; tools_support_key; Services.thinking_support_key; capabilities_key ]
        facts
      && Option.fold
           (List.assoc_opt capabilities_key facts)
           ~none:true
           ~some:(fun table ->
             only
               Facts.
                 [ thinking_control_format_key
                 ; accepted_reasoning_efforts_key
                 ; supports_image_input_key
                 ]
               (Otoml.get_table table))
    in
    (match left with
     | Some _ -> Error (no_section path "removed")
     | None ->
       Ok
         ( state
         , if can_be_written
           then
             Option.map
               (fun change -> [ change ])
               (change_back state ~service ~model ~now:undescribed before)
           else None ))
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
  let* text =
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
  (* Left with nothing in it, the table still names the service, and the loader
     refuses a name no account has any more. *)
  let+ text = without_silent_table text table in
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

let account_segments account = [ Ns.(key Providers); account ]

let find_account state account =
  List.find_opt (fun (known : Schema.provider) -> String.equal known.id account) state.config.providers
  |> Option.to_result
       ~none:(invalid (Editor.render_path (account_segments account)) "no account has this name")
;;

(* A service whose file names no account answers with those that are on. *)
let with_accounts (config : Schema.config) providers =
  let settle (service : Schema.service) =
    match service.accounts with
    | In_order _ -> service
    | Only _ | Nobody | Undecided _ ->
      { service with accounts = Services.unstated_accounts ~providers service.name }
  in
  with_services { config with providers } (List.map settle config.orders.services)
;;

let set_account ~account ~enabled ~label ~max_concurrent state =
  let table = account_segments account in
  let path = Editor.render_path table in
  let* before = find_account state account in
  let enabled = changed Bool.equal before.enabled enabled in
  let label = changed String.equal before.display_name label in
  let max_concurrent = changed (Option.equal Int.equal) before.max_concurrent max_concurrent in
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
  ( { state with text; config = with_accounts state.config providers }
  , Some
      [ Set_account
          { account
          ; enabled = Option.map (fun _ -> before.enabled) enabled
          ; label = Option.map (fun _ -> before.display_name) label
          ; max_concurrent = Option.map (fun _ -> before.max_concurrent) max_concurrent
          }
      ] )
;;

let both undo later =
  match undo, later with
  | Some undo, Some later -> Some (undo @ later)
  | None, (Some _ | None) | Some _, None -> None
;;

(* Its table goes to the end of the file, and it answers last. A service whose
   one account the file did not name gets both named: of two the loader asks
   which comes first. *)
let connect_account { account; call } state =
  let provider = New_account.provider account in
  let service = Schema.service_of_provider provider in
  let* () =
    match New_account.connected_already state.config account with
    | Some known -> Error [ Already_connected known.id ]
    | None -> Ok ()
  in
  let before = find_service state service in
  let services =
    match before with
    | Some _ -> state.config.orders.services
    | None ->
      { Schema.name = service; accounts = Nobody; start = Runtime_lane.Fixed; models = [] }
      :: state.config.orders.services
  in
  let text =
    if String.equal state.text "" || String.ends_with ~suffix:"\n" state.text
    then state.text
    else state.text ^ "\n"
  in
  let state =
    { state with
      text = text ^ "\n" ^ New_account.table account
    ; config =
        with_accounts
          (with_services state.config services)
          (state.config.providers @ [ provider ])
    }
  in
  let* state, back =
    match before with
    | None | Some { accounts = Nobody; _ } -> Ok (state, Some [])
    | Some { accounts = Only first; start; _ } ->
      set_service ~service ~accounts:(Some [ first; provider.id ]) ~start state
    | Some { accounts = In_order known | Undecided known; start; _ } ->
      set_service ~service ~accounts:(Some (known @ [ provider.id ])) ~start state
  in
  let+ state, called_back =
    match call with
    | None -> Ok (state, Some [])
    | Some { order; model; effort } ->
      let* order = existing_order state order in
      let step : Schema.order_step =
        { service; model; effort; thinking = None; accounts = None; request = [] }
      in
      set_order { order with steps = order.steps @ [ step ] } state
  in
  ( state
  , both
      called_back
      (both back (Some [ Disconnect_account { account = provider.id; with_steps = [] } ])) )
;;

(* The path of every key at or under this one. A table with nothing in it is a
   key too. *)
let rec key_paths path (value : Otoml.t) =
  match value with
  | TomlTable (_ :: _ as fields) | TomlInlineTable (_ :: _ as fields) ->
    List.concat_map (fun (key, value) -> key_paths (path @ [ key ]) value) fields
  | TomlTable []
  | TomlInlineTable []
  | TomlString _
  | TomlInteger _
  | TomlFloat _
  | TomlBoolean _
  | TomlOffsetDateTime _
  | TomlLocalDateTime _
  | TomlLocalDate _
  | TomlLocalTime _
  | TomlArray _
  | TomlTableArray _ -> [ path ]
;;

(* The table and all under it, however the file writes them: with headers of
   their own, as dotted keys of a table above, or inline. A save writes dotted
   keys too, where a table has no header and one under it has. *)
let without_tables text segments =
  let is_under = List_util.is_prefix ~equal:String.equal segments in
  let rec without_sections text =
    match List.find_opt is_under (Editor.table_paths text) with
    | None -> Ok text
    | Some path ->
      let* text = remove_section text ~path:(Editor.render_path path) in
      without_sections text
  in
  let removal path =
    match List.rev path with
    | [] -> None
    | key :: table -> Some (List.rev table, key, None)
  in
  (* An inline table stays behind empty, and goes the next time round. *)
  let rec without_keys text =
    let* toml = toml_of text in
    match Otoml.find_opt toml Fun.id segments with
    | None -> Ok text
    | Some value ->
      let* left =
        edit_values
          ~path:(Editor.render_path segments)
          (List.filter_map removal (key_paths segments value))
          text
      in
      if String.equal left text
      then Error (no_section (Editor.render_path segments) "removed")
      else without_keys left
  in
  let* text = without_sections text in
  without_keys text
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

let is_silent state step =
  match answering state step with
  | Ok [] -> true
  | Ok (_ :: _) | Error _ -> false
;;

(* What the file says of a service that no account answers for any more. The
   loader refuses a table under a name neither an account nor the catalog
   has. *)
let without_service service state =
  if Admission.knows_service state.config service
  then
    Result.map fst (set_service ~service ~accounts:None ~start:Runtime_lane.Fixed state)
  else (
    let+ text = without_tables state.text (Services.table_segments service) in
    let others =
      List.filter
        (fun (known : Schema.service) -> not (Runtime_service.equal known.name service))
        state.config.orders.services
    in
    { state with text; config = with_services state.config others })
;;

(* The state without the account, and the changes that take it out of the steps.
   A step that nobody else answers goes only when it was agreed to. No order may
   be left without a step. *)
let without_account ~account ~with_steps before =
  let* gone = find_account before account in
  let service = Schema.service_of_provider gone in
  let without = List.filter (fun name -> not (String.equal name account)) in
  let step_without (step : Schema.order_step) =
    { step with accounts = Option.map without step.accounts }
  in
  let* text = without_tables before.text (account_segments account) in
  let providers =
    List.filter
      (fun (known : Schema.provider) -> not (String.equal known.id account))
      before.config.providers
  in
  let state =
    { before with
      text
    ; config = with_accounts before.config providers
    ; known = List.map (fun (place, step) -> place, step_without step) before.known
    }
  in
  let is_of_service known = Runtime_service.equal (Schema.service_of_provider known) service in
  let* state =
    if not (List.exists is_of_service providers)
    then without_service service state
    else (
      match find_service state service with
      | Some { accounts = In_order known; start; _ } when List.mem account known ->
        Result.map fst (set_service ~service ~accounts:(Some (without known)) ~start state)
      | Some { accounts = In_order _ | Only _ | Nobody | Undecided _; _ } | None -> Ok state)
  in
  let is_unknown_now = not (Admission.knows_service state.config service) in
  (* A step that waited for an account before goes on waiting, while its service
     is still one the loader takes. *)
  let is_lost (step : Schema.order_step) =
    let after = step_without step in
    match after.accounts with
    | Some [] -> true
    | Some (_ :: _) | None ->
      (is_unknown_now && Runtime_service.equal step.service service)
      || ((not (is_silent before step)) && is_silent state after)
  in
  let lost_of (place, steps) =
    List.mapi (fun index step -> (place, index), step) steps
    |> List.filter_map (fun (at, step) -> if is_lost step then Some at else None)
  in
  let lost = List.concat_map lost_of (steps_by_place before) in
  let is_in steps (place, index) =
    List.exists
      (fun (known, at) -> Schema.equal_step_place known place && Int.equal at index)
      steps
  in
  let is_agreed =
    List.for_all (is_in with_steps) lost && List.for_all (is_in lost) with_steps
  in
  let refusals ((place : Schema.step_place), steps) =
    let lost = lost_of (place, steps) in
    let nobody step = Nobody_answers { place; step } in
    let is_emptied =
      match place with
      | Order _ -> List.compare_lengths lost steps = 0
      | Job _ | Seat _ -> false
    in
    (if is_agreed then [] else List.map (fun (_, index) -> nobody (Some index)) lost)
    @ if is_emptied then [ nobody None ] else []
  in
  (* With no step to lose, what was agreed to is all there is to name. *)
  let stays (place, index) =
    Invalid
      { path = Runtime_toml_orders.step_path place index
      ; message = Printf.sprintf "no step here goes with account %S" account
      }
  in
  let left steps =
    let left =
      List.filter (fun step -> not (is_lost step)) steps |> List.map step_without |> each_once
    in
    if List.equal Schema.equal_order_step left steps then None else Some left
  in
  match List.concat_map refusals (steps_by_place before) with
  | _ :: _ as refusals -> Error refusals
  | [] when not is_agreed -> Error (List.map stays with_steps)
  | [] -> Ok (state, rewritten left before)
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
    (* A save needs a default, so the first one of a file is not taken back. *)
    let back = Option.map (fun before -> [ Set_default before ]) state.config.default_runtime_id in
    let+ state = set_routes [ Text.Default_runtime ] (Some order) state in
    state, back
  | Set_spare order ->
    let back = Set_spare state.config.spare_lane_id in
    let+ state = set_routes [ Text.Spare_lane ] order state in
    state, Some [ back ]
  | Set_takes_spare { order; takes_spare } -> set_takes_spare ~order ~takes_spare state
  | Assign { keepers; order } ->
    assign (List.map Keeper_name.to_string keepers) (Some order) state
  | Unassign names -> assign names None state
  | Replace_model { service; model; effort; by } ->
    (match replacements ~service ~model ~effort ~by state with
     | [] ->
       Error
         (invalid
            (Ns.key Ns.Runtime)
            (Printf.sprintf "no step calls %s of %s" model (Runtime_service.name service)))
     | _ :: _ as changes -> make_all state changes)
  | Set_service { service; accounts; start } -> set_service ~service ~accounts ~start state
  | Describe_model { service; model; max_context; tools_support; efforts; images_support } ->
    describe_model ~service ~model ~max_context ~tools_support ~efforts ~images_support state
  | Forget_model { service; model } -> forget_model ~service ~model state
  | Set_account { account; enabled; label; max_concurrent } ->
    set_account ~account ~enabled ~label ~max_concurrent state
  | Set_job { job; steps; enabled; max_output_tokens } ->
    set_job ~job ~steps ~enabled ~max_output_tokens state
  | Forget_job job -> forget_job job state
  | Set_media { seat; step } -> set_media ~seat ~step state
  | Disconnect_account { account; with_steps } ->
    let* state, changes = without_account ~account ~with_steps state in
    let+ state, (_ : change list option) = make_all state changes in
    state, None
  | Set_context_cap cap -> set_context_cap cap state

(* The last change is taken back first. One that left the text as it was has
   nothing to take back. *)
and make_all state changes =
  List.fold_left
    (fun made change ->
       let* state, undo = made in
       let+ next, back = make state change in
       let back = if String.equal next.text state.text then Some [] else back in
       next, both back undo)
    (Ok (state, Some []))
    changes
;;

(* A step that names no account, or one its service does not have. *)
let misnames_accounts state (step : Schema.order_step) =
  let is_of_service name =
    List.exists
      (fun (known : Schema.provider) ->
         String.equal known.id name
         && Runtime_service.equal (Schema.service_of_provider known) step.service)
      state.config.providers
  in
  match step.accounts with
  | None -> false
  | Some [] -> true
  | Some (_ :: _ as names) -> not (List.for_all is_of_service names)
;;

(* The steps this request writes: the ones the file did not have, wherever it
   had them. *)
let written_steps state =
  List.concat_map
    (fun (place, steps) -> List.mapi (fun index step -> place, index, step) steps)
    (steps_by_place state)
  |> Admission.unmatched
       ~here:(fun (place, _, _) (known, _) -> Schema.equal_step_place place known)
       ~alike:(fun (_, _, step) (_, known) -> Schema.equal_order_step step known)
       state.known
;;

(* A job that is off calls nobody. *)
let walked state =
  steps_by_place { state with jobs = List.filter (fun (job : job) -> job.enabled) state.jobs }
;;

(* A step the file already had may wait for an account; one this request writes
   has to have somebody to call. A place nobody answered before, as a job in the
   file can be, may go on so. *)
let unanswered ~before state =
  let written = written_steps state in
  let waited place =
    List.exists
      (fun (known, steps) ->
         Schema.equal_step_place known place && List.for_all (is_silent before) steps)
      (walked before)
  in
  let of_place (place, steps) =
    let written_here =
      List.filter_map
        (fun (known, index, step) ->
           if Schema.equal_step_place known place then Some (index, step) else None)
        written
    in
    let is_strange (_, (step : Schema.order_step)) =
      not (Admission.knows_service state.config step.service)
    in
    match List.filter is_strange written_here with
    | _ :: _ as strange ->
      List.map
        (fun (index, step) ->
           Step_at_fault (Step_refused { place; index; step; fault = Unknown_service }))
        strange
    | [] ->
      (* The loader names the key to repair in a place without a step, and in a
         step that misnames an account. *)
      if List.is_empty steps || List.exists (misnames_accounts state) steps
      then []
      else if List.for_all (is_silent state) steps && not (waited place)
      then [ Nobody_answers { place; step = None } ]
      else
        List.filter (fun (_, step) -> is_silent state step) written_here
        |> List.map (fun (index, _) -> Nobody_answers { place; step = Some index })
  in
  List.concat_map of_place (walked state)
;;

let without_a_limit state =
  List.filter_map
    (fun (job : job) ->
       match job.owner with
       | Builtin lane
         when job.enabled
              && Standalone_lane.states_output_limit lane
              && Option.is_none job.max_output_tokens -> Some (Limit_missing lane)
       | Builtin (_ : Standalone_lane.t) | Addon (_ : Schema.addon_lane) -> None)
    state.jobs
;;

let undecided state =
  List.concat_map snd (steps_by_place state)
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
  let steps =
    match job.steps with
    | Own (_ :: _ as steps) -> Some (stated_steps steps)
    | Own [] | Follows_default _ -> None
  in
  { owner = job.owner
  ; enabled = job.enabled
  ; max_output_tokens = job.max_output_tokens
  ; steps
  }
;;

let stated_jobs (config : Schema.config) =
  that_say_something (List.map stated_job config.exact_output_lane_decls)
;;

let stated_seat media seat : seat option =
  Option.map (fun (answered : Schema.answered_step) -> seat, answered.step)
    (Schema.step_of_seat media seat)
;;

let state_of ~text (config : Schema.config) =
  let state =
    { text
    ; config
    ; orders = List.map stated_order config.orders.declared
    ; without_spare =
        List.filter_map
          (fun (order : Schema.order) -> if order.takes_spare then None else Some order.id)
          config.orders.declared
    ; jobs = stated_jobs config
    ; seats = List.filter_map (stated_seat config.media) Schema.all_of_media_seat
    ; known = []
    ; names = List.map (fun (order : Schema.order) -> order.id, order.id) config.orders.declared
    }
  in
  let known =
    List.concat_map
      (fun (place, steps) -> List.map (fun step -> place, step) steps)
      (steps_by_place state)
  in
  { state with known }
;;

(* The text as the loader reads it. A person may write the steps of a place apart
   from its table, and an edit reaches one of the two. *)
let read_back state =
  let* config =
    Runtime_toml.parse_string state.text
    |> Result.map_error
         (List.map (fun ({ path; message } : Runtime_toml.parse_error) ->
            Invalid { path; message }))
  in
  let read = state_of ~text:state.text config in
  let apart alike place_of read planned =
    let _, read, planned = Admission.pair ~alike read planned in
    List.map (fun stated -> Orders.place_path (place_of stated)) (read @ planned)
  in
  match
    apart equal_order (fun (order : order) -> Schema.Order order.id) read.orders state.orders
    @ apart String.equal (fun id -> Schema.Order id) read.without_spare state.without_spare
    @ apart equal_job (fun (job : job) -> Schema.Job job.owner) read.jobs state.jobs
    @ apart equal_seat (fun (seat, _) -> Schema.Seat seat) read.seats state.seats
  with
  | [] -> Ok config
  | _ :: _ as paths ->
    Error
      (List.sort_uniq String.compare paths
       |> List.map (fun path ->
         Invalid
           { path
           ; message =
               "the change did not reach every place the file writes this in; bring them together \
                in the file"
           }))
;;

(* What no single change can judge, since a later one may mend it. *)
let planned ~before (state, undo) =
  match undecided state @ unanswered ~before state @ without_a_limit state with
  | [] ->
    let+ config = read_back state in
    { text = state.text
    ; config
    ; undo
    ; comments_lost = Editor.comment_count state.text < Editor.comment_count before.text
    ; order_names = state.names
    }
  | _ :: _ as refusals -> Error refusals
;;

(* A trial writes no name into the file, so only a save is judged on those. *)
let to_save ~before made =
  let* (plan : plan) = planned ~before made in
  match Runtime_name_case.added ~on_disk:(fun () -> Some before.config) plan.config with
  | [] -> Ok plan
  | _ :: _ as names -> Error (List.map (fun name -> Differs_only_in_case name) names)
;;

let plan ~content config changes =
  let before = state_of ~text:content config in
  Result.bind (make_all before changes) (to_save ~before)
;;

let trial ~content config (step : Schema.order_step) =
  let before = state_of ~text:content config in
  let rec unused name =
    if is_order before name then unused (name ^ "_") else name
  in
  let id = unused "trial" in
  let* made = make_all before [ Set_order { id; steps = [ step ]; max_context = None } ] in
  let* { config; text = _; undo = _; comments_lost = _; order_names = _ } =
    planned ~before made
  in
  let of_call (order : Schema.order) answered (call : Schema.step_call) =
    match
      ( Schema.provider_of_id config call.account
      , List.find_opt
          (fun binding -> String.equal (Schema.binding_key binding) call.runtime_id)
          config.bindings )
    with
    | Some ({ enabled = true; _ } as provider), Some binding ->
      let services =
        List.filter
          (fun (service : Schema.service) -> Runtime_service.equal service.name step.service)
          config.orders.services
      in
      let steps = [ { answered with Schema.calls = [ call ] } ] in
      Some
        ( call.account
        , { (Schema.alone config provider binding) with
            orders = { config.orders with declared = [ { order with steps } ]; services }
          } )
    | (Some _ | None), (Some _ | None) -> None
  in
  let of_order (order : Schema.order) =
    if String.equal order.id id
    then
      List.find_map
        (fun (answered : Schema.answered_step) ->
           List.find_map (of_call order answered) answered.calls)
        order.steps
    else None
  in
  List.find_map of_order config.orders.declared
  |> Option.to_result ~none:[ Nobody_answers { place = Order id; step = Some 0 } ]
;;

let connect ~content config connections changes =
  let before = state_of ~text:content config in
  let* state, undo, connected =
    List.fold_left
      (fun so_far connection ->
         let* state, undo, connected = so_far in
         let* connection = connection state.config in
         let+ state, back = connect_account connection state in
         state, both back undo, New_account.provider connection.account :: connected)
      (Ok (before, Some [], []))
      connections
  in
  let* state, back = make_all state changes in
  let+ plan = to_save ~before (state, both back undo) in
  plan, List.rev connected
;;

open Wire_models

type 'a kept = Keep | Clear | Put of 'a

type replacement = {
  service : string;
  model : string;
  effort : effort kept;
  thinking : bool kept;
  drops_request : bool;
}

type lone_step =
  | In_an_order of { order : string; step : int }
  | In_a_job of { job : string; step : int }
  | In_a_seat of media_seat

type setting =
  | Rename_order of { order : string; name : string }
  | Set_default of { order : string }
  | Set_spare of { order : string option }
  | Set_takes_spare of { order : string; takes_spare : bool }
  | Set_context_cap of { tokens : int option }
  | Describe_model of {
      service : string;
      model : string;
      max_context : int;
      tools_support : bool option;
      efforts : effort list option;
      images_support : bool option;
    }
  | Forget_model of { service : string; model : string }
  | Enable_account of { account : string; enabled : bool }
  | Label_account of { account : string; label : string }
  | Limit_account of { account : string; max_concurrent : int option }
  | Disconnect_account of { account : string; with_steps : lone_step list }
  | Enable_job of { job : string; enabled : bool }
  | Limit_job of { job : string; max_output_tokens : int option }

type change =
  | Setting of setting
  | Set_order of {
      order : string;
      steps : spec list;
      max_context : int option;
    }
  | Remove_order of { order : string }
  | Assign of { keepers : string list; order : string option }
  | Replace_model of { service : string; model : string; with_ : replacement }
  | Set_service of {
      service : string;
      accounts : string list;
      start : service_start;
    }
  | Set_job_steps of { job : string; steps : spec list option }
  | Set_media of { seat : media_seat; step : spec option }

type owner = In_order of string | In_job of string | In_seat of media_seat
type undo = Yojson.Safe.t list

type way_in =
  | Own_login
  | Kept_login of string
  | Finished_login of string
  | Variable of string
  | Pasted_key of string
  | Nothing_asked

type target =
  | Of_service of { service : string; way_in : way_in }
  | At_address of { address : string; key : string option; label : string }

type first_call = { order : string; model : string; effort : effort option }
type connection = { target : target; call : first_call option }

type changes =
  | Edit of change list
  | Undo of undo
  | Connect of { account : connection; along : change list }

type submission = {
  expected_revision : string;
  changes : changes;
  connection_id : string option;
}

let prepare ~expected_revision changes =
  let connection_id =
    match changes with Edit _ | Undo _ -> None | Connect _ -> Some (Random_id.uuid_v7 ())
  in
  { expected_revision; changes; connection_id }

let path = function
  | Edit _ | Undo _ -> "/api/v1/runtime/models"
  | Connect _ -> "/api/v1/runtime/models/accounts"

let text value : Yojson.Safe.t = `String value
let texts values : Yojson.Safe.t = `List (List.map text values)
let effort_json effort = text (effort_token effort)

let or_null json = function None -> `Null | Some value -> json value

(* The key is present only when the person set the value. *)
let given key json = Option.map (fun value -> (key, json value))
let always key value = Some (key, value)
let fields entries : Yojson.Safe.t = `Assoc (List.filter_map Fun.id entries)

let spec_json (s : spec) =
  fields
    [
      always "service" (text s.service);
      always "model" (text s.model);
      given "effort" effort_json s.effort;
      given "thinking" (fun on -> `Bool on) s.thinking;
      given "accounts" texts s.accounts;
      (match s.request with
       | [] -> None
       | _ :: _ as request -> always "request" (`Assoc request));
    ]

(* A replacement says [null] for what it takes away and leaves out what every
   step keeps. *)
let kept key json = function
  | Keep -> None
  | Clear -> always key `Null
  | Put value -> always key (json value)

let replacement_json (r : replacement) =
  fields
    [
      always "service" (text r.service);
      always "model" (text r.model);
      kept "effort" effort_json r.effort;
      kept "thinking" (fun on -> `Bool on) r.thinking;
      (if r.drops_request then always "request" `Null else None);
    ]

let start_token = function First -> "first" | By_keeper -> "by_keeper"

let seat_token = function
  | Reads_images -> "reads_images"
  | Makes_images -> "makes_images"

let seat_of_token token =
  List.find_opt
    (fun seat -> String.equal (seat_token seat) token)
    [ Reads_images; Makes_images ]

let named name entries = fields (always "change" (text name) :: entries)
let int value : Yojson.Safe.t = `Int value
let bool value : Yojson.Safe.t = `Bool value
let steps_json specs : Yojson.Safe.t = `List (List.map spec_json specs)

let lone_step_json = function
  | In_an_order { order; step } ->
      fields [ always "order" (text order); always "step" (int step) ]
  | In_a_job { job; step } -> fields [ always "job" (text job); always "step" (int step) ]
  | In_a_seat seat -> fields [ always "seat" (text (seat_token seat)) ]

let setting_json = function
  | Rename_order { order; name } ->
      named "rename_order" [ always "order" (text order); always "to" (text name) ]
  | Set_default { order } -> named "set_default" [ always "order" (text order) ]
  | Set_spare { order } -> named "set_spare" [ always "order" (or_null text order) ]
  | Set_takes_spare { order; takes_spare } ->
      named "set_takes_spare"
        [ always "order" (text order); always "takes_spare" (bool takes_spare) ]
  | Set_context_cap { tokens } ->
      named "set_context_cap" [ always "tokens" (or_null int tokens) ]
  | Describe_model
      { service; model; max_context; tools_support; efforts; images_support } ->
      named "describe_model"
        [
          always "service" (text service);
          always "model" (text model);
          always "max_context" (int max_context);
          given "tools_support" bool tools_support;
          given "efforts" (fun efforts -> `List (List.map effort_json efforts)) efforts;
          given "images_support" bool images_support;
        ]
  | Forget_model { service; model } ->
      named "forget_model"
        [ always "service" (text service); always "model" (text model) ]
  | Enable_account { account; enabled } ->
      named "set_account"
        [ always "account" (text account); always "enabled" (bool enabled) ]
  | Label_account { account; label } ->
      named "set_account"
        [ always "account" (text account); always "label" (text label) ]
  | Limit_account { account; max_concurrent } ->
      named "set_account"
        [
          always "account" (text account);
          always "max_concurrent" (or_null int max_concurrent);
        ]
  | Disconnect_account { account; with_steps } ->
      named "disconnect_account"
        [
          always "account" (text account);
          always "with_steps" (`List (List.map lone_step_json with_steps));
        ]
  | Enable_job { job; enabled } ->
      named "set_job" [ always "job" (text job); always "enabled" (bool enabled) ]
  | Limit_job { job; max_output_tokens } ->
      named "set_job"
        [
          always "job" (text job);
          always "max_output_tokens" (or_null int max_output_tokens);
        ]

let change_json = function
  | Setting setting -> setting_json setting
  | Set_order { order; steps; max_context } ->
      named "set_order"
        [
          always "order" (text order);
          always "steps" (steps_json steps);
          always "max_context" (or_null int max_context);
        ]
  | Remove_order { order } -> named "remove_order" [ always "order" (text order) ]
  | Assign { keepers; order } ->
      named "assign"
        [ always "keepers" (texts keepers); always "order" (or_null text order) ]
  | Replace_model { service; model; with_ } ->
      named "replace_model"
        [
          always "service" (text service);
          always "model" (text model);
          always "with" (replacement_json with_);
        ]
  | Set_service { service; accounts; start } ->
      named "set_service"
        [
          always "service" (text service);
          always "accounts" (texts accounts);
          always "start" (text (start_token start));
        ]
  | Set_job_steps { job; steps } ->
      named "set_job"
        [ always "job" (text job); always "steps" (or_null steps_json steps) ]
  | Set_media { seat; step } ->
      named "set_media"
        [
          always "seat" (text (seat_token seat));
          always "step" (or_null spec_json step);
        ]

let undo_of_answer changes = changes
let takes_nothing_back undo = undo = []

let way_in_json way_in =
  fields
    [
      (match way_in with
       | Own_login -> always "own_login" (bool true)
       | Kept_login id -> always "kept_login" (text id)
       | Finished_login id -> always "login" (text id)
       | Variable name -> always "variable" (text name)
       | Pasted_key key -> always "key" (text key)
       | Nothing_asked -> None);
    ]

let target_fields = function
  | Of_service { service; way_in } ->
      [ always "service" (text service); always "with" (way_in_json way_in) ]
  | At_address { address; key; label } ->
      [
        always "with"
          (fields [ always "address" (text address); always "key" (or_null text key) ]);
        always "label" (text label);
      ]

let first_call_json ({ order; model; effort } : first_call) =
  fields
    [
      always "order" (text order);
      always "model" (text model);
      given "effort" effort_json effort;
    ]

let connection_fields { target; call } =
  target_fields target @ [ given "call" first_call_json call ]

let body { expected_revision; changes; connection_id } =
  let changed changes = always "changes" (`List (List.map change_json changes)) in
  let what =
    match changes with
    | Edit changes -> [ changed changes ]
    | Undo undo -> [ always "changes" (`List undo) ]
    | Connect { account; along = [] } -> connection_fields account
    | Connect { account; along = _ :: _ as along } ->
        [ always "accounts" (`List [ fields (connection_fields account) ]); changed along ]
  in
  fields
    (always "expected_revision" (text expected_revision)
    :: given "connection_id" text connection_id :: what)

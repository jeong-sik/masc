(** Keeper_turn_up -- keeper start/reconfigure handler.

    Orchestrates the "masc_keeper_up" tool by delegating to:
    - {!Keeper_turn_up_args}: argument parsing and validation
    - {!Keeper_turn_up_create}: new keeper creation
    - {!Keeper_turn_up_update}: existing keeper reconfiguration *)

open Keeper_meta_store
open Keeper_types_profile

type tool_result = Keeper_types_profile.tool_result

let with_manifest_read_warnings warnings result =
  match warnings with
  | [] -> result
  | warnings ->
    let fields =
      match Tool_result.metadata result with
      | Some (`Assoc fields) -> fields
      | Some metadata -> [ "producer_metadata", metadata ]
      | None -> []
    in
    Tool_result.with_metadata
      (`Assoc
         (( "keeper_manifest_read_warnings"
          , `List
              (List.map
                 Keeper_turn_up_config_persistence.warning_to_yojson
                 warnings) )
          :: fields))
      result

let create_only_requested = function
  | `Assoc fields ->
    (match List.filter_map (function "create_only", v -> Some v | _ -> None) fields with
     | [] -> Ok false
     | [ `Bool value ] -> Ok value
     | [ _ ] -> Error "create_only must be a boolean"
     | _ :: _ :: _ -> Error "create_only must occur only once")
  | _ -> Error "keeper_up arguments must be a JSON object"

(* A normal boot can rebuild an old snapshot from the declaration. Neither
   way to create a new Keeper may take the name of that snapshot. *)
let read_for_up ~intent config name =
  match intent with
  | Keeper_turn_up_admission.Upsert -> read_meta config name
  | Create_only | Start_declaration _ ->
    (match read_meta_presence config name with
     | Ok Meta_absent -> Ok None
     | Ok (Meta_present meta) -> Ok (Some meta)
     | Ok (Meta_not_current _) -> Error "Keeper metadata already exists and cannot be decoded"
     | Error _ as error -> error)

let apply ?docker_preflight ?judged_keeper ~intent ctx configuration_args : tool_result =
  match Runtime_startup_state.get () with
  | Setup_required reason ->
    tool_result_error ~class_:Tool_result.Runtime_failure
      (Runtime_startup_state.message reason)
  | Not_initialized | Available ->
  match Keeper_turn_up_args.parse ?docker_preflight ?judged_keeper ctx configuration_args with
  | Error result -> result
  | Ok p ->
    (match
       Keeper_turn_up_config_persistence.with_current_config_revision
         ~config:ctx.config
         ~keeper_name:p.name
         (fun revision -> revision, read_for_up ~intent ctx.config p.name)
     with
     | Error e ->
       tool_result_error ~class_:Tool_result.Runtime_failure (Printf.sprintf "%s" e)
     | Ok { value = _, Error e; warnings } ->
       tool_result_error ~class_:Tool_result.Runtime_failure (Printf.sprintf "%s" e)
       |> with_manifest_read_warnings warnings
     | Ok { value = observed, Ok meta; warnings } ->
       (match Keeper_turn_up_admission.decide ~intent
                ~snapshot:p.declarative_manifest_snapshot ~observed meta with
        | Already_exists ->
          tool_result_error ~class_:Tool_result.Workflow_rejection
            "Keeper already exists; creation did not reconfigure it. Choose a new name."
        | Conflict conflict ->
          tool_result_error_data ~class_:Tool_result.Workflow_rejection
            ~effect_disposition:Tool_result.Proven_pre_effect
            (Keeper_turn_up_update.config_revision_conflict_data conflict)
        | Create expected_config_revision ->
          Keeper_turn_up_create.create_keeper ~expected_config_revision ctx p
        | Update (expected_config_revision, old) ->
          Keeper_turn_up_update.update_keeper ~expected_config_revision ctx p old)
       |> with_manifest_read_warnings warnings)

(* Only the server that saved a declaration can request this form of start.
   There is no tool argument for it and no caller-supplied configuration. *)
let start_declaration ctx ~name ~sha256 =
  apply ~intent:(Start_declaration sha256) ctx (`Assoc [ "name", `String name ])

let handle ?docker_preflight ?judged_keeper ctx args =
  match create_only_requested args with
  | Error detail -> tool_result_error ~class_:Tool_result.Workflow_rejection detail
  | Ok create_only ->
    let intent =
      if create_only then Keeper_turn_up_admission.Create_only else Keeper_turn_up_admission.Upsert
    in
    let configuration_args = match args with
      | `Assoc fields -> `Assoc (List.remove_assoc "create_only" fields)
      | value -> value
    in
    apply ?docker_preflight ?judged_keeper ~intent ctx configuration_args

let handle_keeper_up ?judged_keeper ctx args = handle ?judged_keeper ctx args

module For_testing = struct
  let handle_with_preflight ~docker_preflight ctx args = handle ~docker_preflight ctx args
end

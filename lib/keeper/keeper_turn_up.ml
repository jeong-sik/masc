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

(* Any snapshot reserves the name, including one boot cannot decode.
   Preview must neither create the directory nor read another Keeper's
   contents. Check the descriptor with no payload and reject unsafe paths. *)
let snapshot_occupies_name config name =
  let open Result.Syntax in
  let* parsed = Keeper_id.Keeper_name.of_string name in
  let keeper_name = Keeper_id.Keeper_name.to_string parsed in
  let path = Filename.concat (Workspace.keepers_runtime_dir config)
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name Keeper_runtime_root_entry.Metadata) in
  match Fs_compat.load_owned_regular_file_prefix
          ~ownership_root:config.Workspace.base_path ~max_bytes:0 path with
  | Ok snapshot -> Ok (Option.is_some snapshot)
  | Error error ->
    Log.Keeper.warn "cannot check Keeper %s snapshot: %s" name
      (Fs_compat.owned_regular_file_read_error_to_string error);
    Error "Could not check for an existing Keeper snapshot."

let admission ~intent ~snapshot ~observed config name =
  let module Admission = Keeper_turn_up_admission in
  let decide = Admission.decide ~intent ~snapshot ~observed in
  match intent with
  | Admission.Upsert -> Result.map decide (read_meta config name)
  | Create_only | Start_declaration _ ->
    snapshot_occupies_name config name
    |> Result.map (fun taken -> if taken then Admission.Already_exists else decide None)

let name_conflict_code = "keeper_already_exists"

let name_conflict () =
  Tool_result.make_err ~tool_name:"" ~start_time:(Tool_timing.start ())
    ~class_:Tool_result.Workflow_rejection ~effect_disposition:Tool_result.Proven_pre_effect
    ~data:(`Assoc [ "code", `String name_conflict_code ])
    "Keeper already exists. Choose a new name."

let apply ?docker_preflight ?judged_keeper ~intent ctx configuration_args : tool_result =
  match Runtime_startup_state.get () with
  | Setup_required reason ->
    tool_result_error ~class_:Tool_result.Runtime_failure
      (Runtime_startup_state.message reason)
  | Not_initialized | Available ->
  let create_only = match intent with
    | Keeper_turn_up_admission.Create_only -> true
    | Upsert | Start_declaration _ -> false
  in
  match Keeper_turn_up_args.parse ?docker_preflight ~create_only ?judged_keeper ctx configuration_args with
  | Error result -> result
  | Ok p ->
    (match
       Keeper_turn_up_config_persistence.with_current_config_revision
         ~config:ctx.config
         ~keeper_name:p.name
         (fun observed ->
            admission ~intent ~snapshot:p.declarative_manifest_snapshot ~observed ctx.config p.name)
     with
     | Error e ->
       tool_result_error ~class_:Tool_result.Runtime_failure (Printf.sprintf "%s" e)
     | Ok { value = Error e; warnings } ->
       tool_result_error ~class_:Tool_result.Runtime_failure (Printf.sprintf "%s" e)
       |> with_manifest_read_warnings warnings
     | Ok { value = Ok decision; warnings } ->
       (match decision with
        | Already_exists -> name_conflict ()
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

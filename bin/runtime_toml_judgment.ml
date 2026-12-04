open Result.Syntax

type acceptance =
  | Accepted of { path : string }
  | Seeded_at_boot of { path : string }
  | Empty_workspace of { path : string }

type refusal =
  | Base_path_unresolvable of { base_path : string; reason : string }
  | Config_root_invalid of { base_path : string; warnings : string list }
  | Absent_unseeded of { path : string; reason : string }
  | Refused of { path : string; detail : string }

let keeper_setting_errors (report : Keeper_runtime_config.validation_report) =
  List.filter_map
    (fun (issue : Keeper_runtime_config.validation_issue) ->
       match issue.severity with
       | Keeper_runtime_config.Error ->
         Some (Printf.sprintf "%s: %s" issue.key issue.detail)
       | Keeper_runtime_config.Warning -> None)
    report.issues
;;

let catalog_degradation_to_string (degradation : Runtime.startup_degradation) =
  let keepers =
    List.map
      (fun (assignment : Runtime.unavailable_runtime_assignment) ->
         Printf.sprintf
           "Keeper %s assigned to %s"
           assignment.Runtime.keeper_name
           assignment.runtime_id)
      degradation.Runtime.unavailable_assignments
  in
  Printf.sprintf
    "boot would disable %d runtime(s) the model catalog does not carry: %s; \
     Keepers left without their runtime: %s"
    (List.length degradation.disabled_runtime_ids)
    (String.concat
       ", "
       (List.map
          Runtime.missing_catalog_model_to_string
          degradation.report.Runtime.missing_models))
    (match keepers with
     | [] -> "none"
     | _ :: _ -> String.concat ", " keepers)
;;

let exact_slot_degradation_to_string (degradation : Runtime_config_error.exact_slot_degradation) =
  Printf.sprintf
    "boot would leave these exact-output slots out: %s%s"
    (String.concat
       "; "
       (List.map Runtime_config_error.exact_slot_body_deadline_gap_to_string degradation.Runtime_config_error.gaps))
    (match degradation.emptied_lane_ids with
     | [] -> ""
     | lane_ids -> "; lanes left with no slot: " ^ String.concat ", " lane_ids)
;;

(* #39040 narrowed [\[skills\] resource-read-max-bytes] while the live file
   kept the old value, and the restarted server refused the whole Skill table:
   every Keeper ran without Skills for about five hours (#39311).

   The model catalog is installed first, as boot does, because an
   [AGENT_CORE_MODEL_CATALOG] replacement changes which runtimes load. Then, in
   order, the first refusal wins:
   - the Keeper setting schema, which the save checks and which boot refuses to
     start on ([Server_runtime_bootstrap.apply_runtime_toml]);
   - [Runtime.validate_config_text], the rest of the save check. Its checks
     that compare the text with the file a save replaces find nothing here,
     because that file is this text;
   - the [\[fusion\]] table as every Fusion run loads it;
   - boot's runtime initialisation, refused when it would disable a runtime
     the catalog does not carry, leave a Keeper without its runtime, or leave
     an exact-output slot out for a missing body deadline, the states /health
     reports as degraded;
   - boot's exact-output registry step, without publishing. *)
let judge_file ~base_path ~config_root path =
  try
    (* Boot builds the exact-output registry after it
       publishes its account access, and the registry takes the credentials
       of the runtime table only through that access (plan D4). This judges
       what boot would do, so it publishes the access of a host tool on the
       same BasePath first. Nothing is sent. *)
    let* () =
      Runtime_account_access.publish_host_tool ~base_path
        ~config_dir:(Env_config_core.masc_config_dir_opt ())
      |> Result.map_error (fun (first, rest) -> String.concat "; " (first :: rest))
    in
    let* observation =
      Runtime_model_catalog_boot.load_standalone_config_observation
        ~runtime_config_path:path
    in
    let source_text = observation.Runtime.source_text in
    let* _, skill_notices =
      Skill_source_config.parse_text_with_notices source_text
      |> Result.map_error
           (Skill_source_config.rejection_message ~config_path:path)
    in
    let* () =
      match skill_notices with
      | [] -> Ok ()
      | _ :: _ ->
        Error
          ("Skill settings ignored by this binary and refused by the next: "
           ^ Skill_source_config.notice_message ~config_path:path skill_notices)
    in
    let* report =
      Keeper_runtime_config.validate_source_text source_text
      |> Result.map_error (fun detail -> "runtime config parse failed: " ^ detail)
    in
    let* () =
      if Keeper_runtime_config.validation_report_is_valid report
      then Ok ()
      else
        Error
          ("Keeper setting refused: " ^ String.concat "; " (keeper_setting_errors report))
    in
    let* () = Runtime.validate_config_text ~runtime_config_path:path source_text in
    let* (_ : Fusion_policy.t) = Masc.Fusion_config_loader.load ~base_path in
    let* () =
      match Runtime.init_default_degraded_observation observation with
      | Error error -> Error (Runtime.strict_init_error_to_string error)
      | Ok (Runtime.Initialized_degraded degradation) ->
        Error (catalog_degradation_to_string degradation)
      | Ok Runtime.Initialized -> Ok ()
    in
    let* () =
      let degradation = Runtime.exact_slot_degradation () in
      match degradation.Runtime_config_error.gaps with
      | [] -> Ok ()
      | _ :: _ -> Error (exact_slot_degradation_to_string degradation)
    in
    Server_runtime_bootstrap.check_exact_output_registry ~config_root ();
    Ok ()
  with
  | Env_config_core.Config_error detail -> Error detail
;;

(* The path is the one boot locks for this BasePath, read by
   [Runtime.config_path]'s rules. A relative BasePath is made absolute first:
   the resolver anchors a relative one at itself. *)
let judge ~base_path ~allow_empty_workspace =
  match Unix.realpath base_path with
  | exception Unix.Unix_error (error, _, _) ->
    Error (Base_path_unresolvable { base_path; reason = Unix.error_message error })
  | base_path ->
    (* Readers still using ambient workspace resolution must see the canonical
       CLI root, just as they do after main_eio publishes its workspace. *)
    Unix.putenv Env_config_core.base_path_env_key base_path;
    Config_dir_resolver.reset ();
    Masc.Workspace.cache_resolved_base_path base_path;
    let resolution = Config_dir_resolver.resolve_for_base_path ~base_path in
    let config_root = resolution.config_root.path in
    let path = Filename.concat config_root Config_dir_resolver.runtime_toml_filename in
    (* Boot's own config-root decision says whether it writes the file. *)
    let absent () =
      match Server_runtime_config_root_bootstrap.missing_runtime_toml_at_boot ~base_path with
      | Server_runtime_config_root_bootstrap.Written_at_boot -> Ok (Seeded_at_boot { path })
      | Server_runtime_config_root_bootstrap.Left_missing (_ : string)
        when allow_empty_workspace -> Ok (Empty_workspace { path })
      | Server_runtime_config_root_bootstrap.Left_missing reason ->
        Error (Absent_unseeded { path; reason })
    in
    (match resolution.config_root.source with
     | Config_dir_resolver.Invalid_env
       when allow_empty_workspace && not (Sys.file_exists config_root) ->
       (* Boot creates the MASC_CONFIG_DIR it is given and writes nothing in it. *)
       Ok (Empty_workspace { path })
     | Config_dir_resolver.Invalid_env ->
       Error (Config_root_invalid { base_path; warnings = resolution.warnings })
     | Config_dir_resolver.Missing -> absent ()
     | Config_dir_resolver.Env | Config_dir_resolver.Local_masc ->
       if Sys.file_exists path
       then (
         match judge_file ~base_path ~config_root path with
         | Ok () -> Ok (Accepted { path })
         | Error detail -> Error (Refused { path; detail }))
       else absent ())
;;

let refusal_to_string = function
  | Base_path_unresolvable { base_path; reason } ->
    Printf.sprintf "workspace BasePath cannot be resolved base_path=%s: %s" base_path reason
  | Config_root_invalid { base_path; warnings } ->
    Printf.sprintf
      "runtime config root is invalid base_path=%s: %s"
      base_path
      (String.concat "; " warnings)
  | Absent_unseeded { path; reason } ->
    Printf.sprintf
      "runtime.toml is absent path=%s and boot does not write one (%s), so the \
       server would start with no model"
      path
      reason
  | Refused { path; detail } -> Printf.sprintf "runtime.toml refused path=%s: %s" path detail
;;

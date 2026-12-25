module Service = Keeper_check_run_service
module Record = Keeper_check_run_record
module Evidence = Workspace_verification_store
module Group = Keeper_group_config
module Slug = Patchbay_first_class
module Result_of_call = Keeper_tool_execution

let ( let* ) = Result.bind

let refuse detail =
  Error
    (Result_of_call.failure ~class_:Tool_result.Policy_rejection
       ~effect_disposition:Tool_result.Proven_pre_effect detail)
;;

let fault ?(effect_disposition = Tool_result.Proven_pre_effect) detail =
  Error (Result_of_call.failure ~class_:Tool_result.Runtime_failure ~effect_disposition detail)
;;

let unavailable detail =
  Error
    (Result_of_call.failure ~class_:Tool_result.Dependency_unavailable
       ~effect_disposition:Tool_result.Proven_pre_effect detail)
;;

let refused = function
  | Ok value -> Ok value
  | Error detail -> refuse detail
;;

(* The bound the submission evidence read gives one file on a remote box
   ([Keeper_tool_task_runtime.evidence_artifact_reader]). *)
let endpoint_read_timeout_sec = 30.

type start_arguments =
  { check : string
  ; task : string
  ; references : string list
  }

let start_fields = [ "check"; "task"; "artifacts" ]

let distinct names = List.length names = List.length (List.sort_uniq String.compare names)

let start_arguments = function
  | `Assoc fields ->
    let names = List.map fst fields in
    if not (distinct names)
    then Error "an argument is given twice"
    else (
      match List.find_opt (fun name -> not (List.mem name start_fields)) names with
      | Some name -> Error (Printf.sprintf "unexpected argument %S" name)
      | None ->
        let text name =
          match List.assoc_opt name fields with
          | Some (`String value) when not (String.equal (String.trim value) "") -> Ok value
          | Some _ | None -> Error (Printf.sprintf "%s must be a non-blank string" name)
        in
        let* check = text "check" in
        let* task = text "task" in
        let* references =
          match List.assoc_opt "artifacts" fields with
          | Some (`List (_ :: _ as items)) ->
            List.fold_right
              (fun item rest ->
                 let* rest = rest in
                 match item with
                 | `String reference -> Ok (reference :: rest)
                 | _ -> Error "each artifact must be a string")
              items (Ok [])
          | Some _ | None -> Error "artifacts must list at least one artifact:<path>"
        in
        Ok { check; task; references })
  | _ -> Error "the arguments must be an object"
;;

let run_id_argument = function
  | `Assoc [ ("run_id", `String run_id) ] when not (String.equal (String.trim run_id) "") ->
    Ok run_id
  | _ -> Error "run_id is the only argument, a non-blank string"
;;

(* The paths an [artifact:] list names, in the order given. *)
let relative_paths references =
  let path reference =
    match Evidence.classify_evidence_reference reference with
    | Evidence.Artifact_reference relative when Evidence.valid_producer_relative_path relative ->
      Ok relative
    | Evidence.Artifact_reference _
    | Evidence.Note_reference _
    | Evidence.Collaboration_reference _
    | Evidence.Check_reference _
    | Evidence.Unresolvable_reference ->
      Error
        (Printf.sprintf "%S is not artifact:<path relative to your files' root>" reference)
  in
  let* paths =
    List.fold_right
      (fun reference rest ->
         let* rest = rest in
         let* path = path reference in
         Ok (path :: rest))
      references (Ok [])
  in
  let rec repeated = function
    | a :: (b :: _ as rest) -> if String.equal a b then Some a else repeated rest
    | [ _ ] | [] -> None
  in
  match repeated (List.sort String.compare paths) with
  | Some path -> Error (Printf.sprintf "artifact:%s is named twice" path)
  | None -> Ok paths
;;

let caller_group ~base_path ~keeper =
  match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path ~base_path keeper with
  | Error error ->
    Error
      (Printf.sprintf "check_group_unread: your declaration does not read: %s"
         (Keeper_types_profile.keeper_toml_load_error_to_string error))
  | Ok defaults ->
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
    (match Group.load_membership ~config_root ~raw_group:defaults.group with
     | Group.Member group -> Ok group
     | Group.No_group ->
       Error "check_not_a_member: you are in no group, and only a group's members start its checks"
     | Group.Missing_group id ->
       Error (Printf.sprintf "check_group_missing: your group %s has no file" (Slug.slug_to_string id))
     | Group.Invalid_group_reference raw ->
       Error (Printf.sprintf "check_group_invalid: your keeper.group %S is not a group id" raw)
     | Group.Unreadable_group (id, error) ->
       Error
         (Printf.sprintf "check_group_unread: your group %s does not read: %s"
            (Slug.slug_to_string id) (Group.read_error_to_string error)))
;;

let named_check (group : Group.t) name =
  let named (definition : Keeper_group_check.t) =
    String.equal (Slug.slug_to_string definition.name) name
  in
  match List.find_opt named group.checks with
  | Some definition -> Ok definition
  | None ->
    let known =
      match group.checks with
      | [] -> "it defines none"
      | _ :: _ ->
        "its checks are "
        ^ String.concat ", "
            (List.map
               (fun (definition : Keeper_group_check.t) -> Slug.slug_to_string definition.name)
               group.checks)
    in
    Error
      (Printf.sprintf "Unknown_check: group %s has no check %S; %s"
         (Slug.slug_to_string group.id) name known)
;;

(* The Task must be there: the event of the run's end points at it, and reads
   its Goals by it. A Task in the archive is there too. *)
let existing_task ~config task_id =
  match Workspace.read_task_inspection_r config ~task_id with
  | Ok (Workspace.Inspected_task _) -> Ok task_id
  | Ok (Workspace.Task_unobserved | Workspace.Task_deletion_recorded _) ->
    refuse (Printf.sprintf "Unknown_task: there is no Task %S" task_id)
  | Error detail -> unavailable ("check_task_unread: " ^ detail)
;;

(* Why a file was not read. [Not_readable] is about the file itself: it is
   absent, not a regular file, or outside what the Keeper owns, and asking
   again gives the same answer. [Unreachable] is about the way to it: the
   Keeper's box did not answer or the disk failed, and a later call may get
   through. *)
type file_failure =
  | Not_readable of string
  | Unreachable of string

let host_failure (error : Fs_compat.owned_regular_file_read_error) =
  let detail = Fs_compat.owned_regular_file_read_error_to_string error in
  match error.failure with
  | Owned_file_operation_failed _ -> Unreachable detail
  | Ownership_boundary_rejected _
  | Path_is_not_regular_file _
  | Filesystem_identity_changed _
  | Owned_path_owner_mismatch _
  | Owned_path_writable_by_others _ -> Not_readable detail
;;

let endpoint_failure (error : Keeper_sandbox_read_backend.read_error) =
  let detail = Keeper_sandbox_read_backend.read_error_to_string error in
  match error with
  | Read_failed _ -> Unreachable detail
  | Missing_file _ | Not_a_file _ | Read_refused _ -> Not_readable detail
;;

(* Each file's bytes, read where the calling Keeper's files are: the same
   place submission evidence reads an [artifact:] path from. The bytes are
   read whole, not as text, so a font or an archive is packed as it is. The
   files together stay under the archive's ceiling; a read stops one byte
   past what is left of it. *)
let read_files ~config ~keeper paths =
  let* source =
    Verification_producer.resolve ~config ~producer:keeper
    |> Result.map_error (fun reason ->
      Unreachable (Printf.sprintf "check_files_unreachable: your files cannot be found: %s" reason))
  in
  let read ~max_bytes path =
    match source with
    | Verification_producer.Host (host, _) ->
      let root = Evidence.bound_host_root host in
      (match
         Fs_compat.load_owned_regular_file_prefix ~ownership_root:root ~max_bytes
           (Filename.concat root path)
       with
       | Ok (Some { content; _ }) -> Ok content
       | Ok None -> Error (Not_readable "no such file")
       | Error error -> Error (host_failure error))
    | Verification_producer.Endpoint meta ->
      Keeper_sandbox_read_backend.read_raw_prefix ~config ~meta ~host_path:path ~max_bytes
        ~timeout_sec:endpoint_read_timeout_sec ()
      |> Result.map_error endpoint_failure
  in
  let unread path reason = Printf.sprintf "check_file_unread: artifact:%s: %s" path reason in
  let rec gather left files = function
    | [] -> Ok (List.rev files)
    | path :: rest ->
      (match read ~max_bytes:(left + 1) path with
       | Error (Not_readable reason) -> Error (Not_readable (unread path reason))
       | Error (Unreachable reason) -> Error (Unreachable (unread path reason))
       | Ok content when String.length content > left ->
         Error
           (Not_readable
              (Keeper_check_deliverable.error_to_string
                 (Keeper_check_deliverable.Too_large { cap = Keeper_check_deliverable.max_bytes })))
       | Ok content -> gather (left - String.length content) ((path, content) :: files) rest)
  in
  gather Keeper_check_deliverable.max_bytes [] paths
;;

let view (run : Record.run) =
  let (registration : Record.registration) = run.registration in
  let common =
    [ "run_id", `String run.run_id
    ; "check", `String (Slug.slug_to_string registration.check)
    ; "group", `String (Slug.slug_to_string registration.group)
    ; "task", `String registration.task
    ; "artifacts", `List (List.map (fun path -> `String path) registration.artifacts)
    ; ( "deliverable_sha256"
      , `String (Agent_core_sha256.to_hex registration.deliverable_sha256) )
    ; "started_at", `Float run.started_at
    ; "timeout_sec", `Int registration.timeout_sec
    ]
  in
  match run.status with
  | Record.Running -> `Assoc (common @ [ "state", `String "running" ])
  | Record.Ended completion ->
    `Assoc
      (common
       @ [ "state", `String "ended"
         ; "ended_at", `Float completion.ended_at
         ; "outcome", Record.outcome_to_yojson completion.outcome
         ; "cleanup", Record.cleanup_to_yojson completion.cleanup
         ])
;;

let callers_run service ~keeper ~run_id =
  match Record.find (Service.record service) ~run_id with
  | Some run when String.equal run.registration.keeper keeper -> Ok run
  | Some _ -> refuse (Printf.sprintf "check_run_not_yours: %s was started by another Keeper" run_id)
  | None -> refuse (Printf.sprintf "check_run_unknown: no check run %s" run_id)
;;

let start service ~sw ~config ~keeper ~continuation_channel args =
  let base_path = config.Workspace.base_path in
  let* arguments = refused (start_arguments args) in
  let* paths = refused (relative_paths arguments.references) in
  let* group = refused (caller_group ~base_path ~keeper) in
  let* definition = refused (named_check group arguments.check) in
  (* A definition the group file leaves unfinished cannot run, so no file is
     read for it. *)
  let* (_ : Service.runnable) =
    refused (Service.runnable definition |> Result.map_error Service.unset_to_string)
  in
  let* task = existing_task ~config arguments.task in
  let* files =
    match read_files ~config ~keeper paths with
    | Ok files -> Ok files
    | Error (Not_readable detail) -> refuse detail
    | Error (Unreachable detail) -> unavailable detail
  in
  let* deliverable =
    refused
      (Keeper_check_deliverable.pack files
       |> Result.map_error Keeper_check_deliverable.error_to_string)
  in
  let channel =
    match continuation_channel with
    | Some channel -> channel
    | None -> Keeper_continuation_channel.unrouted "check start did not capture an originating channel"
  in
  let request : Service.request =
    { keeper
    ; group = group.id
    ; definition
    ; task
    ; artifacts = paths
    ; deliverable
    ; channel
    }
  in
  match Service.start service ~sw request with
  | Ok run_id ->
    callers_run service ~keeper ~run_id:(Keeper_check_box_run.run_id_to_string run_id)
    |> Result.map view
  | Error ((Definition_unset _ | Harness_missing _ | Box_refused _ | Check_running _) as refusal) ->
    refuse (Service.start_refusal_to_string refusal)
  | Error (Harness_unreadable _ as refusal) -> fault (Service.start_refusal_to_string refusal)
  (* The start row may be in the file although its write failed, so whether
     a run now exists is not known; the next restart reads such a row as an
     interrupted run. *)
  | Error (Record_unwritten _ as refusal) ->
    fault ~effect_disposition:Tool_result.Effect_outcome_unknown
      (Service.start_refusal_to_string refusal)
;;

let cancel service ~keeper args =
  let* run_id = refused (run_id_argument args) in
  match Service.cancel service ~run_id (Service.Keeper_cancel keeper) with
  | Service.Stop_requested -> Ok (`Assoc [ "run_id", `String run_id; "cancel", `String "stop_requested" ])
  | Service.Already_ended -> Ok (`Assoc [ "run_id", `String run_id; "cancel", `String "already_ended" ])
  | Service.Not_callers_run ->
    refuse (Printf.sprintf "check_run_not_yours: %s was started by another Keeper" run_id)
  | Service.Unknown_run -> refuse (Printf.sprintf "check_run_unknown: no check run %s" run_id)
;;

let run service ~sw ~config ~keeper ~continuation_channel ~name ~args =
  let result =
    match Tool_schemas_check_run.find_definition name with
    | None -> refuse (Printf.sprintf "unknown check tool %S" name)
    | Some { action = Start; _ } -> start service ~sw ~config ~keeper ~continuation_channel args
    | Some { action = Status; _ } ->
      let* run_id = refused (run_id_argument args) in
      let* run = callers_run service ~keeper ~run_id in
      Ok (view run)
    | Some { action = Cancel; _ } -> cancel service ~keeper args
  in
  match result with
  | Ok data -> Result_of_call.success_data data
  | Error failure -> failure
;;

let handle ~config ~(meta : Keeper_meta_contract.keeper_meta) ~continuation_channel ~name ~args =
  (* [Service.start] forks on a switch of the calling domain, which only the
     owner domain's root switch is. *)
  match Service.global (), Eio_context.get_owner_root_switch_opt () with
  | Some service, Some sw ->
    run service ~sw ~config ~keeper:meta.name ~continuation_channel ~name ~args
  | None, _ | Some _, None ->
    Result_of_call.failure ~class_:Tool_result.Dependency_unavailable
      ~effect_disposition:Tool_result.Proven_pre_effect
      Keeper_check_run_service.not_installed
;;

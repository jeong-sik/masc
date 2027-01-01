(** Filesystem runtime handlers for descriptor-backed Read/Edit/Write tools.

    The included modules hold what callers use from here: the reads, and the
    Gate inputs that an approval keeps. A write is parsed here and then done on
    this host by [Keeper_host_write_content] or [Keeper_host_write_edit], or on
    another machine by [Keeper_tool_filesystem_remote_write].
    [Keeper_tool_filesystem_runtime_test_seams] holds the keys that
    [For_testing] binds. *)
open Result.Syntax
open Keeper_tool_shared_runtime
open Keeper_tool_read_window
open Keeper_tool_filesystem_guidance
open Keeper_tool_filesystem_runtime_write_types
open Keeper_tool_filesystem_runtime_test_seams
include Keeper_tool_filesystem_runtime_shared
include Keeper_tool_filesystem_runtime_read
include Keeper_tool_filesystem_runtime_owned_read
include Keeper_tool_filesystem_runtime_write_gate

module For_testing = struct
  let with_before_result_manifest hook f =
    Eio.Fiber.with_binding before_result_manifest_key hook f
  ;;

  let with_before_write_authorization hook f =
    Eio.Fiber.with_binding before_write_authorization_key hook f
  ;;

  let with_before_edit_snapshot hook f =
    Eio.Fiber.with_binding before_edit_snapshot_key hook f
  ;;

  type created_directory_fault_stage =
    | Before_create_directory
    | Before_inspect_created_directory
    | Before_apply_directory_permissions

  type created_directory_fault = created_directory_dispatch_fault

  let created_directory_fault ~stage ~exception_ =
    let fault_stage =
      match stage with
      | Before_create_directory -> Create_directory
      | Before_inspect_created_directory -> Inspect_created_directory
      | Before_apply_directory_permissions -> Apply_directory_permissions
    in
    { fault_stage; fault_exception = exception_ }
  ;;

  let with_created_directory_fault fault f =
    Eio.Fiber.with_binding created_directory_dispatch_fault_key fault f
  ;;

  let slice_read_window ~start_line ~max_lines ~first_line ~max_bytes ~scan_complete
      content =
    (* [read_line_window] is private to [of_args], so the test window goes
       through the same parse as a tool call's arguments. *)
    let window =
      match
        Keeper_tool_read_window.of_args
          (`Assoc
             (("offset", `Int start_line)
              :: (match max_lines with
                  | Some limit -> [ "limit", `Int limit ]
                  | None -> [])))
      with
      | Ok window -> window
      | Error _ -> invalid_arg "For_testing.slice_read_window: coordinates start at 1"
    in
    match
      slice_read_window
        ~window
        ~first_line
        ~max_bytes
        ~scan_complete
        content
    with
    | Error `Offset_beyond_scan -> Error `Offset_beyond_scan
    | Ok (slice : read_window_slice) -> Ok (slice.window_content, slice.next_offset)
  ;;
end

let prepared_file_scopes = function
  | Prepared_edit edit -> Keeper_prepared_file.scopes edit
  | Prepared_write write -> Keeper_prepared_file.Write.scopes write
;;

let prepare_file ~sw ~config ~(meta : Keeper_meta_contract.keeper_meta) ~args =
  let at endpoint prepare =
    let raw_path = Safe_ops.json_string ~default:"" "path" args in
    match resolve_keeper_confined_write_path ~config ~meta ~endpoint ~raw_path with
    | Error refusal -> Error (File_path_refused refusal)
    | Ok confined ->
      prepare ~confined |> Result.map_error (fun detail -> File_unavailable detail)
  in
  let edit ~confined =
    Keeper_prepared_file.prepare ~sw ~config ~meta ~args ~confined
    |> Result.map (Option.map (fun edit -> Prepared_edit edit))
  in
  let write operation ~confined =
    Keeper_prepared_file.Write.prepare ~sw ~operation ~config ~meta ~args ~confined
    |> Result.map (Option.map (fun write -> Prepared_write write))
  in
  match
    ( Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile
    , Keeper_tool_write_mode.of_args args )
  with
  | Endpoint_owned, _ | Shared_mount, Error _ -> Ok None
  | Shared_mount, Ok Patch -> at Keeper_alerting_path.Follow_referent edit
  | Shared_mount, Ok Overwrite -> at Keeper_alerting_path.Lexical_entry (write Overwrite)
  | Shared_mount, Ok Append -> at Keeper_alerting_path.Follow_referent (write Append)
;;

let refused message =
  Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection (error_json message)
;;

(* A prepared file is good for the call it was prepared for. *)
let prepared_for_another_call () =
  Keeper_tool_execution.failure
    ~class_:Tool_result.Runtime_failure
    (error_json "a prepared file cannot be used by another tree or write mode")
;;

let write_on_this_host (caller : Keeper_host_write_place.caller) ~prepared_file ~args =
  let* () =
    Keeper_tool_call_endpoint.host_tree_write ~meta:caller.meta ~args
    |> Result.map_error (fun { Keeper_tool_call_endpoint.class_; detail } ->
      Keeper_tool_execution.failure
        ~class_
        ~effect_disposition:Tool_result.Proven_pre_effect
        (error_json detail))
  in
  let* source =
    Keeper_write_content.of_args args |> Result.map_error Keeper_write_content.failure
  in
  let* bytes =
    Keeper_write_content.bytes ~config:caller.config source
    |> Result.map_error Keeper_write_content.failure
  in
  let raw_path = Safe_ops.json_string ~default:"" "path" args in
  let* () =
    if String.trim raw_path = ""
    then Error (refused (fs_guidance_text Path_required))
    else Ok ()
  in
  (* Absent, non-string and unknown modes are all rejected; see
     [Keeper_tool_write_mode.of_args] for why there is no default. *)
  let* mode =
    Keeper_tool_write_mode.of_args args
    |> Result.map_error (fun mode -> refused (Keeper_tool_write_mode.rejection_message mode))
  in
  let prepared_write () =
    match prepared_file with
    | None -> Ok None
    | Some (Prepared_write write) -> Ok (Some write)
    | Some (Prepared_edit _) -> Error (prepared_for_another_call ())
  in
  let prepared_edit () =
    match prepared_file with
    | None -> Ok None
    | Some (Prepared_edit edit) -> Ok (Some edit)
    | Some (Prepared_write _) -> Error (prepared_for_another_call ())
  in
  match mode, bytes with
  | Overwrite, Some bytes ->
    let* prepared = prepared_write () in
    Ok (Keeper_host_write_content.overwrite caller ~raw_path ~prepared ~args { source; bytes })
  | Append, Some bytes ->
    let* prepared = prepared_write () in
    Ok (Keeper_host_write_content.append caller ~raw_path ~prepared ~args { source; bytes })
  | (Overwrite | Append), None ->
    Error (Keeper_write_content.failure Keeper_write_content.content_required)
  | Patch, (Some _ | None) ->
    let* prepared = prepared_edit () in
    (match Keeper_tool_patch.operation_of_args args with
     | None -> Error (refused (fs_guidance_text Patch_requires_old_string))
     | Some operation ->
       Ok (Keeper_host_write_edit.patch caller ~raw_path ~prepared ~args operation))
;;

let handle_file_write_with_outcome
      ~turn_sandbox_factory
      ~config
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~publication_recovery
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ?replay_gate_input
      ?prepared_file
      ~args
      ()
  =
  match
    Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile, prepared_file
  with
  | Endpoint_owned, Some (Prepared_edit _ | Prepared_write _) -> prepared_for_another_call ()
  | Endpoint_owned, None ->
    Keeper_sandbox_remote.with_workspace_dispatch @@ fun () ->
    Keeper_tool_filesystem_remote_write.handle
      ~declared_root_writes:
        (declared_root_writes
           ~config
           ~meta
           ?continuation_channel
           ?gate_context
           ?gate_grant
           ?replay_gate_input
           ())
      ~turn_sandbox_factory
      ~config
      ~meta
      ~args
  | Shared_mount, prepared_file ->
    (match
       write_on_this_host
         { config
         ; meta
         ; turn_sandbox_factory
         ; publication_recovery
         ; continuation_channel
         ; gate_context
         ; gate_grant
         }
         ~prepared_file
         ~args
     with
     | Ok execution | Error execution -> execution)
;;

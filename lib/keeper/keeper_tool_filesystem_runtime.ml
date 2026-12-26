(** Filesystem runtime handlers for descriptor-backed Read/Edit/Write tools.

    The included modules hold what callers use from here: the reads, and the
    Gate inputs that an approval keeps. A write is parsed here and then done on
    this host by [Keeper_host_write_content] or [Keeper_host_write_edit], or on
    another machine by [Keeper_tool_filesystem_remote_write].
    [Keeper_tool_filesystem_runtime_test_seams] holds the keys that
    [For_testing] binds. *)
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

let prepared_edit_scopes = Keeper_prepared_file.scopes

let prepared_write_scopes = Keeper_prepared_file.Write.scopes

let prepare_write ~sw ~config ~(meta : Keeper_meta_contract.keeper_meta) ~args =
  let selected = match Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile,
                       Keeper_tool_write_mode.of_args args with
    | Shared_mount, Ok Overwrite -> Some (Overwrite, Keeper_alerting_path.Lexical_entry)
    | Shared_mount, Ok Append -> Some (Append, Keeper_alerting_path.Follow_referent)
    | Endpoint_owned, _ | Shared_mount, (Ok Patch | Error _) -> None in
  match selected with
  | None -> Ok None
  | Some (operation, endpoint) ->
      let path = Safe_ops.json_string ~default:"" "path" args in
      (match resolve_keeper_confined_write_path ~config ~meta ~endpoint ~raw_path:path with
       | Error (refusal : Keeper_alerting_path.path_refusal) -> Error refusal.message
       | Ok confined -> Keeper_prepared_file.Write.prepare ~sw ~operation ~config ~meta ~args ~confined)

let edit_preparation_error_to_execution = function
  | Edit_path_refused refusal ->
    Keeper_tool_execution.failure ~class_:refusal.failure_class (error_json refusal.message)
  | Edit_resource_unavailable message ->
    Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure (error_json message)
;;

let prepare_edit ~sw ~config ~(meta : Keeper_meta_contract.keeper_meta) ~args =
  match Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile,
        Keeper_tool_write_mode.of_args args with
  | Shared_mount, Ok Patch ->
    let path = Safe_ops.json_string ~default:"" "path" args in
    (match resolve_keeper_confined_write_path ~config ~meta
        ~endpoint:Keeper_alerting_path.Follow_referent ~raw_path:path with
     | Error (refusal : Keeper_alerting_path.path_refusal) ->
       Error (Edit_path_refused refusal)
     | Ok confined ->
       Keeper_prepared_file.prepare ~sw ~config ~meta ~args ~confined
       |> Result.map_error (fun message -> Edit_resource_unavailable message))
  | Endpoint_owned, _ | Shared_mount, (Ok (Overwrite | Append) | Error _) -> Ok None
;;

let refused message =
  Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection (error_json message)
;;

(* A blank path is told before a bad mode, and a bad mode before a patch that
   names nothing. *)
let write_on_this_host caller ~prepared_edit ~prepared_write ~args ~source bytes =
  let raw_path = Safe_ops.json_string ~default:"" "path" args in
  if String.trim raw_path = ""
  then refused (fs_guidance_text Path_required)
  else (
    let content bytes = { Keeper_host_write_content.source; bytes } in
    match Keeper_tool_write_mode.of_args args, bytes with
    (* Absent, non-string and unknown modes are all rejected; see
       [Keeper_tool_write_mode.of_args] for why there is no default. *)
    | Error mode, (Some _ | None) -> refused (Keeper_tool_write_mode.rejection_message mode)
    | Ok Overwrite, Some bytes ->
      Keeper_host_write_content.overwrite
        caller
        ~raw_path
        ~prepared:prepared_write
        ~args
        (content bytes)
    | Ok Append, Some bytes ->
      Keeper_host_write_content.append
        caller
        ~raw_path
        ~prepared:prepared_write
        ~args
        (content bytes)
    | Ok (Overwrite | Append), None ->
      Keeper_write_content.failure Keeper_write_content.content_required
    | Ok Patch, (Some _ | None) ->
      (match Keeper_tool_patch.operation_of_args args with
       | None -> refused (fs_guidance_text Patch_requires_old_string)
       | Some operation ->
         Keeper_host_write_edit.patch
           caller
           ~raw_path
           ~prepared:prepared_edit
           ~args
           operation))
;;

let handle_file_write_with_outcome ~turn_sandbox_factory ~config ~(meta : Keeper_meta_contract.keeper_meta)
    ~publication_recovery ?continuation_channel ?gate_context ?gate_grant ?replay_gate_input
    ?prepared_edit ?prepared_write ~args () =
  let tree = Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile in
  let prepared_supported = match tree, Keeper_tool_write_mode.of_args args with
    | Shared_mount, Ok Patch -> true
    | Endpoint_owned, _ | Shared_mount, (Ok (Overwrite | Append) | Error _) -> false in
  let prepared_write_supported = match tree, Keeper_tool_write_mode.of_args args with
    | Shared_mount, Ok (Overwrite | Append) -> true
    | Endpoint_owned, _ | Shared_mount, (Ok Patch | Error _) -> false in
  if Option.is_some prepared_write
     && (Option.is_some prepared_edit || not prepared_write_supported) then
    Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure
      (error_json "prepared Write cannot execute with another resource, tree or write mode")
  else if Option.is_some prepared_edit && not prepared_supported then
    Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure
      (error_json "prepared Edit cannot execute with another tree or write mode")
  else
  match Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile with
  | Keeper_types_profile_sandbox.Endpoint_owned ->
    Keeper_tool_filesystem_remote_write.handle
      ~declared_root_writes:
        (declared_root_writes ~config ~meta ?continuation_channel ?gate_context
           ?gate_grant ?replay_gate_input ())
      ~turn_sandbox_factory ~config ~meta ~args
  | Keeper_types_profile_sandbox.Shared_mount ->
  match Keeper_tool_call_endpoint.host_tree_write ~meta ~args with
  | Error { Keeper_tool_call_endpoint.class_; detail } ->
    Keeper_tool_execution.failure ~class_ ~effect_disposition:Tool_result.Proven_pre_effect
      (error_json detail)
  | Ok () ->
  match Keeper_write_content.of_args args with
  | Error error -> Keeper_write_content.failure error
  | Ok source ->
    (match Keeper_write_content.bytes ~config source with
     | Error error -> Keeper_write_content.failure error
     | Ok bytes ->
       write_on_this_host
         { Keeper_host_write_place.config
         ; meta
         ; turn_sandbox_factory
         ; publication_recovery
         ; continuation_channel
         ; gate_context
         ; gate_grant
         }
         ~prepared_edit
         ~prepared_write
         ~args
         ~source
         bytes)

open Result.Syntax
open Keeper_tool_filesystem_runtime_shared
open Keeper_tool_filesystem_runtime_write_types
open Keeper_tool_filesystem_runtime_write_target
module Place = Keeper_host_write_place

let store_edit_snapshots (place : Place.t) ~before ~after =
  let base_path = place.caller.config.base_path in
  let store = Tool_blob_store.create ~base_path in
  let redaction =
    Keeper_secret_redaction.snapshot_with_additional_secret_files_waiting
      ~redact_identity_scalars:true
      ~additional_secret_files:[]
      ~base_path
      ~keeper_name:(Place.keeper_name place)
  in
  let persist bytes =
    Option.iter
      (fun hook -> hook ())
      (Eio.Fiber.get Keeper_tool_filesystem_runtime_test_seams.before_edit_snapshot_key);
    (* The whole file is scanned. The worker scans with its own copy of the
       compiled values, which may not be shared between domains. *)
    let redacted =
      Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
        Keeper_secret_redaction.redact_text
          (Keeper_secret_redaction.copy_for_current_domain redaction)
          bytes)
    in
    Tool_blob_store.put_durable store ~bytes:redacted ~mime:"application/octet-stream"
    |> fun reference -> Tool_output.with_preview reference ""
    |> Tool_output.normalized_artifact_ref_to_json
  in
  try
    let before = persist before in
    let after = persist after in
    `Assoc [ "status", `String "stored"; "before", before; "after", after ]
  with
  | Sys_error detail ->
    `Assoc [ "status", `String "unavailable"; "detail", `String detail ]
  | Unix.Unix_error _ as exn ->
    `Assoc [ "status", `String "unavailable"; "detail", `String (Printexc.to_string exn) ]
;;

let not_written place ~class_ message =
  Not_written { payload = Place.error_payload place message; class_ }
;;

let missing_target place =
  not_written
    place
    ~class_:Tool_result.Workflow_rejection
    (fs_guidance_text Patch_target_missing)
;;

(* The entry that the edit replaces and the file it reads are two places when
   the entry is a link. *)
let with_parents (place : Place.t) ~prepared ~args consume =
  match prepared with
  | Some prepared ->
    Keeper_prepared_file.with_parents
      ~config:place.caller.config
      ~meta:place.caller.meta
      ~args
      ~confined:place.confined
      prepared
      consume
  | None ->
    let missing () = Ok (missing_target place) in
    let endpoint = Keeper_alerting_path.confined_endpoint_components place.confined in
    with_confined_write_parent place.confined
    @@ fun ~root_dir ~parent_dir ~parent_components ~missing_parents ~leaf ->
    (match missing_parents, Keeper_pinned_directory.split_leaf endpoint with
     | _ :: _, _ -> missing ()
     | [], None -> Error "filesystem patch source has no readable leaf"
     | [], Some (source_components, source_leaf) ->
       with_open_directory_components ~on_missing:missing root_dir source_components
       @@ fun source_parent_dir ->
       consume ~parent_dir ~parent_components ~leaf ~source_parent_dir ~source_leaf)
;;

let open_source ~sw source =
  try Some (Eio.Path.open_in ~sw source) with
  | Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> None
;;

(* An edit is made from the whole file it read, and the decision can take a
   while. An edit that may be written is not written over somebody else's, in
   the Keeper's own folder either, where a command can change the file.

   The file is read by name, not through the open file: whoever replaced the
   file left the open one as it was. Of a link this is the file it led to at
   first: one that was turned to another file meanwhile is not noticed. *)
let while_unchanged place source ~before write =
  match Eio.Path.load source with
  | now when String.equal now before -> write ()
  | (_ : string) ->
    not_written
      place
      ~class_:Tool_result.Workflow_rejection
      (fs_guidance_text Patch_source_changed)
  | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> missing_target place
  | exception (Eio.Io _ as unread) ->
    not_written place ~class_:Tool_result.Runtime_failure (Printexc.to_string unread)
;;

let unchanged (place : Place.t) operation (application : Keeper_tool_patch.patch_application) =
  Write_unchanged
    { payload =
        `Assoc
          ([ "ok", `Bool true
           ; "changed", `Bool false
           ; "path", `String place.shown
           ; "mode", `String "patch"
           ; "occurrences", `Int application.occurrence_count
           ; "bytes_written", `Int 0
           ]
           @ Keeper_tool_patch.result_fields operation
           @ Place.via_fields place)
    ; file_target = Keeper_file_target.changed place.confined None
    }
;;

let edited
      (place : Place.t)
      operation
      ~before
      (application : Keeper_tool_patch.patch_application)
  =
  let bytes_written = String.length application.updated in
  Log.Keeper.info
    "WRITE_AUDIT: keeper=%s fs_edit path=%s mode=patch op=%s replace_all=%b occurrences=%d \
     bytes=%d"
    (Place.keeper_name place)
    place.target
    (Keeper_tool_patch.operation_label operation)
    (match operation with
     | Keeper_tool_patch.Replace { replace_all; _ } -> replace_all
     | Keeper_tool_patch.Insert_before_line _ -> false)
    application.occurrence_count
    bytes_written;
  let evidence = Some (Keeper_tool_patch.file_change_evidence application) in
  Write_succeeded
    { payload =
        `Assoc
          ([ "ok", `Bool true
           ; "path", `String place.shown
           ; "mode", `String "patch"
           ; "changed", `Bool true
           ; "edit_snapshots", store_edit_snapshots place ~before ~after:application.updated
           ]
           @ Keeper_tool_patch.result_fields operation
           @ [ "occurrences", `Int application.occurrence_count
             ; "bytes_written", `Int bytes_written
             ]
           @ Place.via_fields place)
    ; file_change_evidence = evidence
    ; file_target = Keeper_file_target.changed place.confined evidence
    }
;;

let publish
      (place : Place.t)
      operation
      ~source
      ~before
      ~parent_dir
      ~replacement
      (application : Keeper_tool_patch.patch_application)
  =
  let input =
    Keeper_tool_filesystem_runtime_write_gate.file_write_gate_input
      ~effect_json:
        (Keeper_alerting_path.path_effect_to_yojson
           (Keeper_alerting_path.publication_gate_effect replacement))
      ~requested_target:place.target
      ~content:application.updated
      ~patch:operation
      ()
  in
  Keeper_host_write_gate.when_allowed place ~input
  @@ fun () ->
  while_unchanged place source ~before
  @@ fun () ->
  Keeper_host_write_commit.publish
    place
    (Recovery_guarded
       (fun recovery ->
         Fs_compat.replace_capability_file
           ~recovery
           ~parent:parent_dir
           ~target:(Keeper_alerting_path.capability_publication_target replacement)
           application.updated
         |> Result.map_error (fun error ->
           Content_write_capability { error; created_parents = [] })))
    ~written:(fun () ->
      (* The file has committed. Cancellation must not turn its snapshot I/O
         into a failed tool result for an applied edit. *)
      Eio.Cancel.protect (fun () -> edited place operation ~before application))
;;

let patch caller ~raw_path ~prepared ~args operation =
  Place.at caller ~endpoint:Keeper_alerting_path.Follow_referent ~raw_path
  @@ fun place ->
  with_parents place ~prepared ~args
  @@ fun ~parent_dir ~parent_components ~leaf ~source_parent_dir ~source_leaf ->
  let source = Eio.Path.(source_parent_dir / source_leaf) in
  Eio.Switch.run
  @@ fun sw ->
  match open_source ~sw source with
  | None -> Ok (missing_target place)
  | Some file ->
    let source_resource = Eio.File.stat file in
    if source_resource.kind <> `Regular_file
    then
      Error
        (Fmt.str
           "filesystem patch target must resolve to a regular file; found %a"
           Eio.File.Stat.pp_kind
           source_resource.kind)
    else
      let before = load_open_file file in
      let* result_file_permissions = replacement_file_permissions ~parent_dir ~leaf in
      let* parent = Place.parent_scope ~parent_dir ~parent_components ~missing_parents:[] in
      (match
         Domain_pool_ref.submit_cpu_or_inline ~name:"keeper_host_write_edit.compute_patch" (fun () ->
           Keeper_tool_patch.apply operation before)
       with
       | Error message ->
         Ok
           (Write_failed
              { payload = Place.error_payload place message
              ; class_ = Tool_result.Workflow_rejection
              })
       | Ok application when String.equal before application.updated ->
         Ok (unchanged place operation application)
       | Ok application ->
         let* replacement =
           Keeper_alerting_path.patch_then_atomic_replace_effect
             ~parent
             ~source_resource
             ~result_file_permissions
             place.confined
           |> Place.projected
         in
         Ok (publish place operation ~source ~before ~parent_dir ~replacement application))
;;

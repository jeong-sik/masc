open Keeper_turn_sandbox_runtime_run_argv
module Record = Keeper_microvm_volume_record

let list_apple_volumes_with ~run ~timeout_sec =
  let status, stdout, stderr =
    run ~timeout_sec (Keeper_sandbox_microvm.apple_volume_list_argv ())
  in
  match status with
  | Unix.WEXITED 0 ->
    (match Yojson.Safe.from_string stdout with
     | exception Yojson.Json_error detail ->
       Error ("microvm_volume_removal_listing_failed: invalid volume listing JSON: " ^ detail)
     | json ->
       Keeper_sandbox_microvm.volume_names_of_json json
       |> Result.map_error (fun detail -> "microvm_volume_removal_listing_failed: " ^ detail))
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ ->
    Error
      (Printf.sprintf
         "microvm_volume_removal_listing_failed: %s: %s"
         (Keeper_sandbox_exec_failure.status_label status)
         (Keeper_sandbox_runtime.docker_failure_output_for_log
            (output_for_status ~stdout ~stderr)))
;;

type removal =
  | Finished
  | Kept_while_referenced

let remove_apple_keeper_volumes_for_workspace_with
      ~run
      ~timeout_sec
      ~base_path
      ~keeper_name
      ?sandbox_image
      ()
  =
  let open Result.Syntax in
  let* scoped_work =
    Keeper_sandbox_microvm.scoped_work_volume_name ~base_path ~keeper_name
    |> Result.map_error (fun detail -> "microvm_volume_removal_unnamed: " ^ detail)
  in
  let* scoped_build =
    Keeper_sandbox_microvm.scoped_build_volume_name ~base_path ~keeper_name
    |> Result.map_error (fun detail -> "microvm_volume_removal_unnamed: " ^ detail)
  in
  let* legacy_work =
    Keeper_sandbox_microvm.work_volume_name ~keeper_name
    |> Result.map_error (fun detail -> "microvm_volume_removal_unnamed: " ^ detail)
  in
  (* An unreadable record does not keep the volumes: it is reported at the
     end, after what can be removed is. *)
  let loaded = Record.load ~base_path ~keeper_name in
  let record =
    match loaded with
    | Ok record -> Record.of_this_folder ~base_path record
    | Error _ -> None
  in
  let* listed = list_apple_volumes_with ~run ~timeout_sec in
  let present_scoped =
    List.filter (fun name -> List.mem name listed) [ scoped_work; scoped_build ]
  in
  (* Boot takes the workspace-scoped work volume first, so beside one the
     legacy volume is another workspace's. A scoped build volume says nothing
     here: a Keeper on the legacy work volume has one too. *)
  let uses_legacy_work =
    List.mem legacy_work listed
    && (not (Record.left_by_removed_keeper record ~volume:legacy_work))
    &&
    match record with
    | Some { used = Some { volume; _ }; _ } -> String.equal volume legacy_work
    | Some { used = None; _ } | None -> not (List.mem scoped_work listed)
  in
  (* Tried before any volume is touched, so that the next boot sees a removal
     that stopped halfway. When the mark cannot be written the removal
     still goes on: a volume that is gone cannot be handed to a new Keeper. *)
  let write change =
    match loaded with
    | Error _ as unreadable -> Result.map ignore unreadable
    | Ok _ -> Record.update ~base_path ~keeper_name change
  in
  let marked = write (fun record -> Some (Record.removing ~base_path record)) in
  let scoped_result =
    match present_scoped with
    | [] -> Ok Finished
    | volume_names ->
      let workspace_hash = Keeper_sandbox_microvm.base_path_volume_hash ~base_path in
      (match
         Keeper_sandbox_microvm.apple_keeper_workspace_owner_containers
           ~run
           ~timeout_sec
           ~workspace_hash
           ~keeper_name
       with
       | Error detail -> Error detail
       | Ok (_ :: _ as owners) ->
         Log.Keeper.warn ~keeper_name
           "keeper removed; its workspace-scoped Apple volumes are kept: containers still reference the keeper: %s"
           (String.concat ", " owners);
         Ok Kept_while_referenced
       | Ok [] ->
         Keeper_sandbox_microvm.remove_apple_volumes_by_names
           ~run
           ~timeout_sec
           ~volume_names
         |> Result.map (fun () -> Finished))
  in
  let legacy_result =
    if not uses_legacy_work
    then Ok ()
    else
      match sandbox_image with
      | None ->
        Error
          (Printf.sprintf
             "microvm_volume_removal_image_unresolved: keeper %s's volumes \
              cannot be released without an image to run the claims helper; \
              automatic deletion was skipped"
             keeper_name)
      | Some image ->
        let claimant =
          Keeper_sandbox_runtime_setup.normalize_base_path_for_hash base_path
        in
        (match
           Keeper_sandbox_microvm.release_apple_work_volume_claim
             ~run
             ~timeout_sec
             ~keeper_name
             ~volume_name:legacy_work
             ~image
             ~claimant
         with
         | Keeper_sandbox_microvm.Kept_for_claimants claimants ->
           Log.Keeper.warn ~keeper_name
             "keeper removed; its Apple volumes are kept: %d other workspace(s) \
              still claim them: %s"
             (List.length claimants)
             (String.concat ", " claimants);
           Ok ()
         | Keeper_sandbox_microvm.Kept_for_containers owners ->
           Log.Keeper.warn ~keeper_name
             "keeper removed; its claim was released but its Apple volumes are \
              kept: containers still reference the keeper: %s"
             (String.concat ", " owners);
           Ok ()
         | Keeper_sandbox_microvm.Skipped_unverified detail -> Error detail)
  in
  let recorded =
    match marked, scoped_result, legacy_result with
    | Error _, _, _ -> marked
    | Ok (), Ok Finished, Ok () ->
      write
        (Record.removed ~base_path ~scoped_work ~legacy_work
           ~legacy_present:(List.mem legacy_work listed))
    | Ok (), (Ok Kept_while_referenced | Error _), _ | Ok (), Ok Finished, Error _ -> Ok ()
  in
  let volumes =
    match scoped_result, legacy_result with
    | Ok (Finished | Kept_while_referenced), result -> result
    | Error detail, Ok () -> Error detail
    | Error detail, Error legacy_detail ->
      Log.Keeper.warn ~keeper_name
        "keeper removed; legacy volume claim release also failed: %s" legacy_detail;
      Error detail
  in
  match volumes, recorded with
  | Ok (), result -> result
  | (Error _ as err), Ok () -> err
  | (Error _ as err), Error detail ->
    Log.Keeper.warn ~keeper_name "keeper removed; its volume record also failed: %s" detail;
    err
;;

(* The record cannot say whose files [volume] holds: a version that does not
   read it may have started a later Keeper there. So [volume] is neither used
   nor deleted. Both answers are the operator's, by hand. *)
let owner_unknown ~base_path ~keeper_name ~volume =
  Error
    (Printf.sprintf
       "microvm_volume_owner_unknown: volume %s may hold the files of a removed Keeper of this \
        name. To start empty, delete that volume. To keep its files, delete %s"
       volume
       (Record.path ~base_path ~keeper_name))
;;

let finish_apple_volume_removal_with
      ~run ~timeout_sec ~base_path ~keeper_name ~created_at ~sandbox_image =
  let open Result.Syntax in
  let unnamed detail = "microvm_volume_removal_unnamed: " ^ detail in
  let* scoped_work =
    Keeper_sandbox_microvm.scoped_work_volume_name ~base_path ~keeper_name
    |> Result.map_error unnamed
  in
  let* legacy_work =
    Keeper_sandbox_microvm.work_volume_name ~keeper_name |> Result.map_error unnamed
  in
  let unless_scoped_work_present continue =
    let* listed = list_apple_volumes_with ~run ~timeout_sec in
    if List.mem scoped_work listed
    then owner_unknown ~base_path ~keeper_name ~volume:scoped_work
    else continue ()
  in
  let* record = Record.load ~base_path ~keeper_name in
  match Record.previous_keeper ~base_path ~created_at record with
  | Record.Nothing_left -> Ok ()
  | Record.Removal_unfinished ->
    unless_scoped_work_present (fun () ->
      (* Only the claim on the older volume and the build volume are left. The
         new Keeper starts on neither's files, so it does not wait for them. *)
      (match
         remove_apple_keeper_volumes_for_workspace_with
           ~run ~timeout_sec ~base_path ~keeper_name ~sandbox_image ()
       with
       | Ok () -> ()
       | Error detail ->
         Log.Keeper.warn ~keeper_name
           "the removal of an earlier Keeper of this name was not finished: %s" detail);
      Ok ())
  | Record.Record_not_marked volume when String.equal volume legacy_work ->
    Log.Keeper.warn ~keeper_name
      "volume %s was used by an earlier Keeper of this name; this one starts on its own volume"
      legacy_work;
    Record.update ~base_path ~keeper_name
      (Record.removed ~base_path ~scoped_work ~legacy_work ~legacy_present:true)
  | Record.Record_not_marked volume when String.equal volume scoped_work ->
    unless_scoped_work_present (fun () -> Ok ())
  | Record.Record_not_marked _ -> Ok ()
;;

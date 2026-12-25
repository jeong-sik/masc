module Record = Keeper_microvm_volume_record

let list_apple_volumes_with ~run ~timeout_sec =
  Keeper_sandbox_microvm_volume_probe.list_apple_volumes ~run ~timeout_sec
  |> Result.map_error (fun detail -> "microvm_volume_removal_listing_failed: " ^ detail)
;;

type removal =
  | Finished
  | Kept_while_referenced

(* Boot takes the workspace-scoped work volume first, so beside one the legacy
   volume is another workspace's. A scoped build volume says nothing here: a
   Keeper on the legacy work volume has one too. *)
let uses_legacy_work record ~listed ~scoped_work ~legacy_work =
  List.mem legacy_work listed
  && (not (Record.left_by_removed_keeper record ~volume:legacy_work))
  &&
  match record with
  | Some { Record.used = Some { volume; _ }; leaving; _ } ->
    String.equal volume legacy_work
    ||
    (match leaving with
     | Some { Record.old_volume; _ } -> String.equal old_volume legacy_work
     | None -> false)
  | Some { Record.used = None; _ } | None -> not (List.mem scoped_work listed)
;;

let release_legacy_claim ~run ~timeout_sec ~base_path ~keeper_name ~legacy_work ~sandbox_image =
  match sandbox_image with
  | None ->
    Error
      (Printf.sprintf
         "microvm_volume_removal_image_unresolved: keeper %s's volumes \
          cannot be released without an image to run the claims helper; \
          automatic deletion was skipped"
         keeper_name)
  | Some image ->
    let claimant = Keeper_sandbox_runtime_setup.normalize_base_path_for_hash base_path in
    (match
       Keeper_sandbox_microvm.release_apple_work_volume_claim
         ~run
         ~timeout_sec
         ~keeper_name
         ~volume_name:legacy_work
         ~image
         ~claimant
         ~at:(Masc_domain.now_iso ())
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
     | Keeper_sandbox_microvm.Kept_unclaimed ->
       Log.Keeper.info ~keeper_name
         "keeper removed; no other workspace is recorded on its volume %s, which is kept"
         legacy_work;
       Ok ()
     | Keeper_sandbox_microvm.Skipped_unverified detail -> Error detail)
;;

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
  (* The default name may be the original the operator set aside. Even when
     called without shutdown finalization, mark the removal before listing and
     decide from the marked record that is still there after the listing. *)
  let* () = Record.note_keeper_removed ~base_path ~keeper_name in
  let* loaded = Record.load ~base_path ~keeper_name in
  let* record =
    match Record.of_this_folder ~base_path loaded with
    | Some { Record.removal = Record.Unfinished; _ } as marked -> Ok marked
    | None | Some { Record.removal = Record.Settled; _ } ->
      Error
        (Printf.sprintf "microvm_volume_removal_not_marked: %s"
           (Record.path ~base_path ~keeper_name))
  in
  let still_marked () = Record.require_current ~base_path ~keeper_name ~expected:record in
  let* listed = list_apple_volumes_with ~run ~timeout_sec in
  let* () = still_marked () in
  let* () = Record.require_listed_work_volumes ~base_path ~keeper_name ~listed record in
  (* A volume on the list of leftovers may hold another Keeper's files, so it
     is not deleted with this one. No Keeper started on a copy that did not
     finish, but one named by the path the folder had before may since be a
     finished copy of a workspace made there: it stays on the list. *)
  let own_work =
    Record.recorded_numbered ~base_path ~keeper_name record
    |> Option.value ~default:scoped_work
  in
  let work_volumes =
    (if Record.left_behind record ~volume:own_work then [] else [ own_work ])
    @ List.filter
        (Keeper_sandbox_microvm_work_volume.is_copy_work_volume_name ~base_path ~keeper_name)
        (Record.partial_copies record)
  in
  let present_scoped =
    List.filter (fun name -> List.mem name listed) (work_volumes @ [ scoped_build ])
  in
  let scoped_result =
    match present_scoped with
    | [] -> Ok Finished
    | volume_names ->
      let workspace_hash = Keeper_sandbox_microvm.base_path_volume_hash ~base_path in
      (match
         Keeper_sandbox_microvm.apple_keeper_workspace_owner_containers
           ~helpers:[ Keeper_sandbox_microvm_volume_copy.helper_name ~base_path ~keeper_name ]
           ~run
           ~timeout_sec
           ~workspace_hash
           ~keeper_name
           ()
       with
       | Error detail -> Error detail
       | Ok (_ :: _ as owners) ->
         Log.Keeper.warn ~keeper_name
           "keeper removed; its workspace-scoped Apple volumes are kept: containers still reference the keeper: %s"
           (String.concat ", " owners);
         Ok Kept_while_referenced
       | Ok [] ->
         let* () = still_marked () in
         Keeper_sandbox_microvm.remove_apple_volumes_by_names
           ~run
           ~timeout_sec
           ~volume_names
         |> Result.map (fun () -> Finished))
  in
  let legacy_result =
    if not (uses_legacy_work record ~listed ~scoped_work ~legacy_work)
    then Ok ()
    else
      let* () = still_marked () in
      release_legacy_claim ~run ~timeout_sec ~base_path ~keeper_name ~legacy_work ~sandbox_image
  in
  match scoped_result, legacy_result with
  | Ok Finished, Ok () ->
    Record.update ~base_path ~keeper_name ~expected:record
      (Record.removed ~base_path ~deleted:work_volumes ~kept:[] ~legacy_work
         ~legacy_present:(List.mem legacy_work listed))
  | Ok Kept_while_referenced, Ok () -> Ok ()
  | Ok (Finished | Kept_while_referenced), Error detail
  | Error detail, Ok () -> Error detail
  | Error detail, Error legacy_detail ->
    Log.Keeper.warn ~keeper_name
      "keeper removed; legacy volume claim release also failed: %s" legacy_detail;
    Error detail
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
  let* record = Record.load ~base_path ~keeper_name in
  (* What is still on disk goes on the list of leftovers, so the new Keeper
     starts on another volume. The build volume needs nothing here: boot makes
     it anew. *)
  let set_aside listed =
    let numbered = Record.recorded_numbered ~base_path ~keeper_name record in
    let kept, deleted =
      List.partition
        (fun volume -> List.mem volume listed)
        (scoped_work :: Option.to_list numbered)
    in
    List.iter
      (fun volume ->
         Log.Keeper.warn ~keeper_name
           "volume %s may hold the files of a removed Keeper of this name; it is kept, and this \
            Keeper starts on another volume"
           volume)
      kept;
    Record.update ~base_path ~keeper_name ~expected:record
      (Record.removed ~base_path ~deleted ~kept ~legacy_work
         ~legacy_present:(List.mem legacy_work listed))
  in
  match Record.previous_keeper ~base_path ~created_at record with
  (* Whose files the volume of an unmarked record holds is the operator's to say:
     {!Keeper_microvm_volume_choice} asks. *)
  | Record.Nothing_left | Record.Record_not_marked _ -> Ok ()
  | Record.Removal_given_up ->
    Record.update ~base_path ~keeper_name ~expected:record Record.removal_given_up
  | Record.Removal_unfinished ->
    let* listed = list_apple_volumes_with ~run ~timeout_sec in
    let* () = Record.require_current ~base_path ~keeper_name ~expected:record in
    let* () = Record.require_listed_work_volumes ~base_path ~keeper_name ~listed record in
    if uses_legacy_work record ~listed ~scoped_work ~legacy_work
    then (
      match
        release_legacy_claim ~run ~timeout_sec ~base_path ~keeper_name ~legacy_work
          ~sandbox_image:(Some sandbox_image)
      with
      | Ok () -> ()
      | Error detail ->
        (* The new Keeper does not start on that volume, so it does not wait. *)
        Log.Keeper.warn ~keeper_name
          "the removal of an earlier Keeper of this name was not finished: %s" detail);
    set_aside listed
;;

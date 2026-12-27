module Microvm = Keeper_sandbox_microvm
module Names = Keeper_sandbox_microvm_work_volume
module Probe = Keeper_sandbox_microvm_volume_probe
module Helper = Keeper_sandbox_microvm_volume_copy
module Record = Keeper_microvm_volume_record

type run = timeout_sec:float -> string list -> Unix.process_status * string * string

let available_bytes path =
  match Keeper_disk_pressure.probe_directory path with
  | Keeper_disk_pressure.Snapshot snapshot ->
    Ok snapshot.Keeper_disk_pressure.available_bytes
  | Keeper_disk_pressure.Probe_error detail -> Error detail
;;

let failure what (status, stdout, stderr) =
  Printf.sprintf "%s: %s: %s" what (Process_exit_text.label status)
    (Keeper_sandbox_microvm_base.output_for_log ~stdout ~stderr)
;;

let output what = function
  | Unix.WEXITED 0, stdout, _ -> Ok stdout
  | ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, _) as result ->
    Error (failure what result)
;;

type original =
  { capacity : int  (** The size the volume was made with. *)
  ; on_disk : int  (** What its image takes now; the image is sparse. *)
  ; folder : string
  }

let capacity_of_inspect = function
  | `List [ `Assoc fields ] ->
    (match String_assoc.unique "configuration" fields with
     | Some (`Assoc configuration) ->
       (match String_assoc.unique "sizeInBytes" configuration with
        | Some (`Int bytes) when bytes > 0 -> Ok bytes
        | Some _ | None -> Error "volume inspect gave no size")
     | Some _ | None -> Error "volume inspect gave no configuration")
  | _ -> Error "volume inspect did not return one volume"
;;

let read_original ~run ~timeout_sec ~source =
  let open Result.Syntax in
  let* stdout =
    output "container volume inspect"
      (run ~timeout_sec (Names.apple_volume_inspect_argv ~volume_name:source))
  in
  let* json =
    match Yojson.Safe.from_string stdout with
    | json -> Ok json
    | exception Yojson.Json_error detail -> Error ("container volume inspect: " ^ detail)
  in
  let* image =
    Keeper_volume_filesystem.image_of_inspect json
    |> Result.map_error Keeper_volume_filesystem.inspect_failure_to_string
  in
  let* capacity = capacity_of_inspect json in
  let path = image.Keeper_volume_filesystem.source in
  let* stdout = output "du" (run ~timeout_sec [ "du"; "-k"; path ]) in
  match Option.bind (List.nth_opt (String.split_on_char '\t' stdout) 0) int_of_string_opt with
  | Some kibibytes when kibibytes >= 0 ->
    Ok { capacity; on_disk = kibibytes * 1024; folder = Filename.dirname path }
  | Some _ | None -> Error (Printf.sprintf "du did not say how much %s takes" path)
;;

let free_copy_name ~base_path ~keeper_name ~listed =
  let open Result.Syntax in
  let rec from number =
    let* copy = Names.copy_work_volume_name ~base_path ~keeper_name ~number in
    if List.exists (String.equal copy) listed then from (number + 1) else Ok copy
  in
  from 1
;;

let check condition detail = if condition then Ok () else Error (detail ())

let stop_helper ~run ~timeout_sec ~base_path ~keeper_name =
  let (_ : Unix.process_status * string * string) =
    run ~timeout_sec
      (Microvm.delete_force_argv_for Keeper_microvm_backend.Apple_container
         ~container_name:(Helper.helper_name ~base_path ~keeper_name))
  in
  ()
;;

let after_helper ~run ~timeout_sec ~base_path ~keeper_name ~expected =
  let open Result.Syntax in
  let* () = Record.require_current ~base_path ~keeper_name ~expected in
  stop_helper ~run ~timeout_sec ~base_path ~keeper_name;
  let* listed = Probe.list_apple_volumes ~run ~timeout_sec in
  let* () = Record.require_current ~base_path ~keeper_name ~expected in
  let+ () = Record.require_listed_work_volumes ~base_path ~keeper_name ~listed expected in
  listed
;;

let delete_listed_copy ~run ~timeout_sec ~base_path ~keeper_name ~expected ~listed ~copy =
  let open Result.Syntax in
  let* () =
    if List.mem copy listed
    then (
      let* () = Record.require_current ~base_path ~keeper_name ~expected in
      Microvm.remove_apple_volumes_by_names ~run ~timeout_sec ~volume_names:[ copy ])
    else Ok ()
  in
  Record.update ~base_path ~keeper_name ~expected (Record.deleted ~volume:copy)
;;

type disposal =
  | Operator_requested
  | Original_required of string

let dispose_partial ~run ~timeout_sec ~base_path ~keeper_name ~copy disposal =
  let open Result.Syntax in
  let* expected = Record.load ~base_path ~keeper_name in
  match Record.of_this_folder ~base_path expected with
  | Some ({ Record.copying_to = None; used; _ } as record)
    when Names.is_copy_work_volume_name ~base_path ~keeper_name copy
         && List.mem copy (Record.partial_copies (Some record))
         && not (Option.fold ~none:false ~some:(fun current -> String.equal current.Record.volume copy) used) ->
    let* listed = after_helper ~run ~timeout_sec ~base_path ~keeper_name ~expected in
    let* () =
      match disposal with
      | Operator_requested -> Ok ()
      | Original_required source ->
        let* () = Record.check_destination ~source ~copy in
        check (List.mem source listed) (fun () ->
          Printf.sprintf "cannot confirm the original %s of %s" source copy)
    in
    delete_listed_copy ~run ~timeout_sec ~base_path ~keeper_name ~expected ~listed ~copy
  | None | Some _ -> Ok ()
;;

let delete_unfinished ~run ~timeout_sec ~base_path ~keeper_name ~copy =
  dispose_partial ~run ~timeout_sec ~base_path ~keeper_name ~copy Operator_requested
;;

(* A helper of a server that stopped may still write to the copy. It goes with
   the copy, and only reads the volume the Keeper goes on with. *)
let go_on_without_copy ~run ~timeout_sec ~base_path ~keeper_name ~created_at ~record =
  let open Result.Syntax in
  match Record.stopped_while_working ~base_path ~created_at record with
  | None -> Ok ()
  | Some { Record.copy; working_on } ->
    let* () = Record.check_destination ~source:working_on ~copy in
    let* () =
      check
        (Names.is_copy_work_volume_name ~base_path ~keeper_name copy)
        (fun () -> Printf.sprintf "invalid interrupted copy %s of %s" copy working_on)
    in
    (* Asking and stopping a helper can both yield. Do not retire the pending
       destination until this listing confirms the original. A missing original
       takes the normal unfinished-copy question on the next decision. *)
    let* listed = after_helper ~run ~timeout_sec ~base_path ~keeper_name ~expected:record in
    if not (List.mem working_on listed)
    then Ok ()
    else (
      let expected = Record.copy_given_up record in
      let+ () = Record.update ~base_path ~keeper_name ~expected:record (fun _ -> expected) in
      match delete_listed_copy ~run ~timeout_sec ~base_path ~keeper_name ~expected ~listed ~copy with
      | Ok () -> ()
      | Error detail ->
        Log.Keeper.warn ~keeper_name "unfinished copy %s, which no Keeper uses, was not deleted: %s"
          copy detail)
;;

(* The Keeper was removed while its copy was made, and the removal did not see
   the copy: no record names it, and a new Keeper of this name would not start
   beside it. On the list of leftovers it stops nothing, if deleting it fails. *)
let forget_unrecorded ~run ~timeout_sec ~base_path ~keeper_name ~source ~copy =
  let open Result.Syntax in
  let forgotten =
    let* record = Record.load ~base_path ~keeper_name in
    if Record.names record ~volume:copy
    then Ok ()
    else
      let* () =
        Record.update ~base_path ~keeper_name ~expected:record (fun record ->
          Some (Record.partial_copy_left ~base_path ~copy record))
      in
      dispose_partial ~run ~timeout_sec ~base_path ~keeper_name ~copy (Original_required source)
  in
  match forgotten with
  | Ok () -> ()
  | Error detail ->
    Log.Keeper.warn ~keeper_name "unfinished copy %s, which no Keeper uses, was not deleted: %s"
      copy detail
;;

let copy ~run ~run_helper ~available_bytes ~timeout_sec ~base_path ~keeper_name ~created_at ~now
      ~source ~image ~expected ~while_working =
  let open Result.Syntax in
  let volumes_with_source () =
    let* listed = Probe.list_apple_volumes ~run ~timeout_sec in
    let+ () =
      check (List.mem source listed) (fun () -> Printf.sprintf "volume %s is not there" source)
    in
    listed
  in
  let done_ =
    let record = expected in
    let local_record = Record.of_this_folder ~base_path record in
    (* One that this folder's record does not name by its present path belongs
       to the path the folder had before, where another workspace may be. *)
    let unfinished, given_up =
      match local_record with
      | Some { Record.copying_to = Some copy; _ } ->
        if Names.is_copy_work_volume_name ~base_path ~keeper_name copy
        then Some copy, false
        else None, true
      | Some { Record.copying_to = None; _ } | None -> None, false
    in
    let* () =
      match unfinished with
      | Some copy -> Record.check_destination ~source ~copy
      | None -> Ok ()
    in
    let is_unfinished volume = Option.equal String.equal unfinished (Some volume) in
    let* legacy_work = Names.work_volume_name ~keeper_name in
    let* listed = volumes_with_source () in
    let* () = Record.require_current ~base_path ~keeper_name ~expected in
    let* () = Record.require_listed_work_volumes ~base_path ~keeper_name ~listed local_record in
    let* copy =
      free_copy_name ~base_path ~keeper_name
        ~listed:(List.filter (fun volume -> not (is_unfinished volume)) listed)
    in
    let* recorded = Record.copying ~base_path ~created_at ~source ~copy ~given_up ~at:(now ()) record in
    let recorded = if while_working then Record.copying_while_working recorded else recorded in
    (* A helper of an earlier try outlives the server that started it, and
       writes only to the unfinished copy. That it is gone is read from the
       listing below. *)
    stop_helper ~run ~timeout_sec ~base_path ~keeper_name;
    let* users =
      Keeper_sandbox_microvm_volume_claims.apple_work_volume_users ~run ~timeout_sec ~base_path
        ~keeper_name ~volume_name:source
    in
    let* () =
      check (List.is_empty users) (fun () ->
        Printf.sprintf "volume %s may be in use by: %s" source (String.concat ", " users))
    in
    let* () =
      if List.exists is_unfinished listed
      then (
        (* The helper stop and the guest inventory can both yield. The
           volume may have become the one in use while they ran. *)
        let* listed = volumes_with_source () in
        let* () = Record.require_current ~base_path ~keeper_name ~expected in
        if List.exists is_unfinished listed
        then
          Microvm.remove_apple_volumes_by_names ~run ~timeout_sec
            ~volume_names:(Option.to_list unfinished)
        else Ok ())
      else Ok ()
    in
    let* original = read_original ~run ~timeout_sec ~source in
    let* available = available_bytes original.folder in
    let* () =
      check (available >= original.on_disk) (fun () ->
        Printf.sprintf "copying volume %s takes %d bytes, and the disk has %d left" source
          original.on_disk available)
    in
    (* The Keeper may have been removed since the record was read. *)
    let* () =
      Record.update ~base_path ~keeper_name ~expected (fun _ -> Some recorded)
    in
    let pending () = Record.current_copy ~base_path ~keeper_name ~expected:recorded in
    let* (_ : Record.t) = pending () in
    let made =
      (* Whether the volume was made is read from the listing: a command that ran
         out of time may still have made it. *)
      let created =
        run ~timeout_sec
          (Names.apple_volume_create_argv ~volume_name:copy ~size:(string_of_int original.capacity))
      in
      (* The create can yield. Confirm both mount names in this same inventory. *)
      let* listed = volumes_with_source () in
      let* () =
        check (List.mem copy listed) (fun () -> failure "container volume create" created)
      in
      let* (_ : Record.t) = pending () in
      let ran =
        run_helper (Helper.apple_volume_copy_argv ~base_path ~keeper_name ~source ~copy ~image)
      in
      let* stdout = output "the copy helper" ran in
      let* () =
        check (Helper.copy_finished ~copy ~stdout) (fun () ->
          failure "the copy helper did not say that it finished" ran)
      in
      let* latest = pending () in
      let+ () =
        Record.update ~base_path ~keeper_name ~expected:(Some latest) (fun record ->
          Some (Record.copied ~base_path ~created_at ~copy ~legacy_work ~at:(now ()) record))
      in
      copy
    in
    if Result.is_error made
    then forget_unrecorded ~run ~timeout_sec ~base_path ~keeper_name ~source ~copy;
    made
  in
  Result.map_error (fun detail -> "microvm_volume_copy_failed: " ^ detail) done_
;;

let on_disk ~run ~timeout_sec ~volume =
  read_original ~run ~timeout_sec ~source:volume |> Result.map (fun original -> original.on_disk)
;;

let room ~run ~available_bytes ~timeout_sec ~source ~going =
  let open Result.Syntax in
  let* original = read_original ~run ~timeout_sec ~source in
  let+ available = available_bytes original.folder in
  let freed =
    match Option.map (fun volume -> read_original ~run ~timeout_sec ~source:volume) going with
    | Some (Ok gone) -> gone.on_disk
    (* The copy may have stopped before its volume was made. *)
    | Some (Error _) | None -> 0
  in
  original.on_disk, available + freed
;;

let tell_the_original ~run ~timeout_sec ~base_path ~keeper_name ~image =
  let open Result.Syntax in
  let* record = Record.load ~base_path ~keeper_name in
  match Record.of_this_folder ~base_path record with
  | Some { Record.leaving = Some { Record.old_volume; because = { Record.answer; at } }; _ } ->
    let* () =
      Keeper_sandbox_microvm_volume_claims.leave_apple_volume ~run ~timeout_sec ~keeper_name
        ~volume_name:old_volume ~image ~claimant:(Record.workspace_of ~base_path)
        ~reason:(Record.answer_to_string answer) ~at
    in
    Record.update ~base_path ~keeper_name (Record.left ~volume:old_volume)
  | Some { Record.leaving = None; _ } | None -> Ok ()
;;

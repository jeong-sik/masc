module Record = Keeper_microvm_volume_record
module Choice = Keeper_microvm_volume_choice
module Old = Keeper_microvm_old_volumes
module Microvm = Keeper_sandbox_microvm
module Claims = Keeper_sandbox_microvm_volume_claims
module Probe = Keeper_sandbox_microvm_volume_probe

type run = timeout_sec:float -> string list -> Unix.process_status * string * string

type listed =
  { keeper_name : string
  ; old : Old.t
  }

type listing =
  { volumes : listed list
  ; unreadable_records : (string * string) list
  ; still_marked_gone : (string * string) list
  }

(* The name in a volume of an older name, and which of the two it is. *)
let of_older_name volume =
  match Keeper_volume_gc.masc_keeper_volume_of_name volume with
  | Keeper_volume_gc.Masc_keeper_volume
      { ownership = Keeper_volume_gc.Legacy_shared; keeper_name; role; _ } ->
    Some (keeper_name, role)
  | Keeper_volume_gc.Masc_keeper_volume { ownership = Keeper_volume_gc.Workspace_scoped _; _ }
  | Keeper_volume_gc.Foreign_volume _ -> None
;;

(* A path the operator said was gone may have a folder again. That is written, or
   the volume would be free once more when the folder's disk is detached. Returned
   with the record: why it could not be written. *)
let load_seen ~base_path ~keeper_name =
  match Record.load ~base_path ~keeper_name with
  | Error _ as unread -> unread, None
  | Ok record ->
    let seen = Record.origin_seen ~base_path record in
    let not_written =
      if seen = record
      then None
      else (
        match Record.update ~base_path ~keeper_name (Record.origin_seen ~base_path) with
        | Ok () -> None
        | Error detail ->
          Log.Keeper.warn ~keeper_name "a workspace that is there again was not recorded: %s"
            detail;
          Some detail)
    in
    Ok seen, not_written
;;

let standing_of_other ~base_path ~keeper_name ~volume path =
  match Record.at_path ~base_path path with
  | Record.No_folder | Record.This_folder -> Old.Folder_missing
  | Record.Not_known detail -> Old.Unverified detail
  | Record.Another_folder ->
    (match Record.load ~base_path:path ~keeper_name with
     | Ok (Some { Record.used = Some used; _ }) when String.equal used.Record.volume volume ->
       Old.Uses_it
     | Ok (Some _ | None) -> Old.Not_answered
     | Error detail -> Old.Unverified detail)
;;

let of_keeper ~run ~timeout_sec ~base_path ~image ~keeper_here ~listed ~record keeper_name =
  let open Result.Syntax in
  let* older_work = Microvm.work_volume_name ~keeper_name in
  let not_withdrawn = ref None in
  let claims volume_name =
    let* observed =
      Claims.read_apple_volume_workspaces ~run ~timeout_sec ~keeper_name ~volume_name ~image
    in
    let* departed, withdraw = Claims.departures ~base_path observed in
    let failures =
      List.filter_map
        (fun entry ->
           match
             Claims.withdraw_gone_workspace ~run ~timeout_sec ~keeper_name ~volume_name ~image entry
           with
           | Ok () -> None
           | Error detail -> Some (Printf.sprintf "%s: %s" entry.workspace detail))
        withdraw
    in
    match failures with
    | [] -> Ok { Choice.paths = observed.claimed; departed }
    | _ :: _ ->
      let detail = String.concat "; " failures in
      not_withdrawn := Some detail;
      Error detail
  in
  let+ old =
    Old.list ~base_path ~keeper_name ~record ~listed ~claims
      ~keeper_here:(fun () -> keeper_here keeper_name)
      ~users:(fun volume_name ->
        Claims.apple_work_volume_users ~run ~timeout_sec ~base_path ~keeper_name ~volume_name)
      ~standing_of_other:(standing_of_other ~base_path ~keeper_name ~volume:older_work)
  in
  old, !not_withdrawn
;;

let read ~run ~timeout_sec ~base_path ~image ~keeper_here =
  let open Result.Syntax in
  let* listed = Probe.list_apple_volumes ~run ~timeout_sec in
  let* recorded = Record.recorded_keepers ~base_path in
  let older = List.filter_map (fun volume -> Option.map fst (of_older_name volume)) listed in
  let+ rows =
    List.fold_right
      (fun keeper_name rest ->
         let* rest = rest in
         let record, not_written = load_seen ~base_path ~keeper_name in
         let+ old, not_withdrawn =
           of_keeper ~run ~timeout_sec ~base_path ~image ~keeper_here ~listed ~record keeper_name
         in
         (keeper_name, record, List.filter_map Fun.id [ not_written; not_withdrawn ], old) :: rest)
      (List.sort_uniq String.compare (recorded @ older))
      (Ok [])
  in
  { volumes =
      List.concat_map
        (fun (keeper_name, _, _, old) -> List.map (fun old -> { keeper_name; old }) old)
        rows
  ; unreadable_records =
      List.filter_map
        (fun (keeper_name, record, _, _) ->
           match record with
           | Ok _ -> None
           | Error detail -> Some (keeper_name, detail))
        rows
  ; still_marked_gone =
      List.concat_map
        (fun (keeper_name, _, failures, _) ->
           List.map (fun detail -> keeper_name, detail) failures)
        rows
  }
;;

type left_volumes =
  { sizes : (string * (int, string) result) list
  ; records_not_read : (string * string) list
  }

let left_volumes ~run ~timeout_sec ~base_path ~on_disk =
  let open Result.Syntax in
  let* listed = Probe.list_apple_volumes ~run ~timeout_sec in
  let* recorded = Record.recorded_keepers ~base_path in
  let records_not_read, records =
    List.partition_map
      (fun keeper_name ->
         match Record.load ~base_path ~keeper_name with
         | Error detail -> Either.Left (keeper_name, detail)
         | Ok record -> Either.Right (keeper_name, record))
      recorded
  in
  let+ volumes =
    List.fold_right
      (fun (keeper_name, record) rest ->
         let* rest = rest in
         let+ left = Old.left_here ~base_path ~keeper_name ~record ~listed in
         left @ rest)
      records
      (Ok [])
  in
  { sizes = List.map (fun volume -> volume, on_disk volume) volumes; records_not_read }
;;

type outcome =
  | Deleted
  | Not_listed
  | Held of Old.obstacle list
  | Failed of string

(* Who left [volume]: its name says so, or a record does. *)
let keeper_of ~base_path volume =
  let open Result.Syntax in
  match of_older_name volume with
  | Some (keeper_name, _) -> Ok (Some keeper_name)
  | None ->
    let+ recorded = Record.recorded_keepers ~base_path in
    List.find_opt
      (fun keeper_name ->
         match Record.load ~base_path ~keeper_name with
         | Ok record -> Record.left_behind record ~volume
         | Error _ -> false)
      recorded
;;

(* Keep the record that [of_keeper] judged. Its probes run external commands
   after that read. A missing record is itself part of the decision. *)
let find ~run ~timeout_sec ~base_path ~image ~keeper_here volume =
  let open Result.Syntax in
  let* keeper_name = keeper_of ~base_path volume in
  match keeper_name with
  | None -> Ok None
  | Some keeper_name ->
    let* listed = Probe.list_apple_volumes ~run ~timeout_sec in
    (* Do not probe unrelated leftovers after judging a shared volume. Its
       paired build volume is the only other name needed for the decision. *)
    let listed =
      match of_older_name volume with
      | Some _ -> List.filter (fun name -> Option.is_some (of_older_name name)) listed
      | None -> List.filter (String.equal volume) listed
    in
    (* While the folder is there the volume is held, whether or not that was written. *)
    let record, (_ : string option) = load_seen ~base_path ~keeper_name in
    let+ old, _ =
      of_keeper ~run ~timeout_sec ~base_path ~image ~keeper_here ~listed ~record keeper_name
    in
    let named, others = List.partition (fun row -> String.equal row.Old.volume volume) old in
    (match named with
     | [] -> None
     | old :: _ -> Some ({ keeper_name; old }, others, record))
;;

let build_volume_beside old others =
  match old.Old.kind with
  | Old.Older_build | Old.Superseded | Old.Partial_copy -> []
  | Old.Older_work ->
    List.filter_map
      (fun row ->
         match row.Old.kind with
         | Old.Older_build -> Some (Old.Build_volume_beside row.Old.volume)
         | Old.Older_work | Old.Superseded | Old.Partial_copy -> None)
      others
;;

(* A container probe can yield after a leftover's origin was found absent. *)
let recheck_origin ~base_path ~keeper_name ~expected (old : Old.t) =
  match old.kind with
  | Old.Older_build | Old.Older_work -> []
  | Old.Superseded | Old.Partial_copy ->
    (match old.workspaces with
     | [ path, Old.Left ] ->
       (match Record.at_path ~base_path path with
        | Record.No_folder -> []
        | Record.Not_known detail -> [ Old.Unreadable detail ]
        | Record.Another_folder | Record.This_folder ->
          let obstacles = [ Old.Another_workspace_at path ] in
          (match
             Record.update ~base_path ~keeper_name ~expected
               (Record.origin_returned ~volume:old.volume)
           with
           | Ok () -> obstacles
           | Error detail -> obstacles @ [ Old.Unreadable detail ]))
     | _ -> [])
;;

let delete_one ~run ~timeout_sec ~base_path ~image ~keeper_here volume =
  match find ~run ~timeout_sec ~base_path ~image ~keeper_here volume with
  | Error detail -> Failed detail
  | Ok None -> Not_listed
  | Ok (Some ({ keeper_name; old }, others, record)) ->
    (match old.Old.obstacles @ build_volume_beside old others with
     | _ :: _ as obstacles -> Held obstacles
     | [] ->
       let open Result.Syntax in
       let deleted =
         let* expected = record in
         let* () = Record.require_current ~base_path ~keeper_name ~expected in
         match recheck_origin ~base_path ~keeper_name ~expected old with
         | _ :: _ as obstacles -> Ok (Held obstacles)
         | [] ->
           let* () =
             Microvm.remove_apple_volumes_by_names ~run ~timeout_sec ~volume_names:[ volume ]
           in
           let+ () =
             Record.update ~base_path ~keeper_name ~expected (Record.deleted ~volume)
             |> Result.map_error
                  (Printf.sprintf "volume %s was deleted but its record could not be updated: %s" volume)
           in
           Deleted
       in
       (match deleted with
        | Ok outcome -> outcome
        | Error detail -> Failed detail))
;;

(* The caller of the tool may be gone before the last volume is. *)
let log_outcome volume = function
  | Deleted -> Log.Keeper.info "the operator deleted old volume %s" volume
  | Held _ -> Log.Keeper.info "old volume %s was not deleted: something holds it" volume
  | Not_listed -> Log.Keeper.info "old volume %s was not deleted: it is not listed" volume
  | Failed detail -> Log.Keeper.warn "deleting old volume %s failed: %s" volume detail
;;

let is_older_build volume =
  match of_older_name volume with
  | Some (_, Keeper_volume_gc.Build_role) -> true
  | Some (_, Keeper_volume_gc.Work_role) | None -> false
;;

let delete ~run ~timeout_sec ~base_path ~image ~keeper_here ~volumes =
  let builds, others = List.partition is_older_build (List.sort_uniq String.compare volumes) in
  List.map
    (fun volume ->
       let outcome = delete_one ~run ~timeout_sec ~base_path ~image ~keeper_here volume in
       log_outcome volume outcome;
       volume, outcome)
    (builds @ others)
;;

let workspace_is_gone
      ~run ~timeout_sec ~base_path ~image ~keeper_here ~volume ~workspace ~at
  =
  let open Result.Syntax in
  let* found = find ~run ~timeout_sec ~base_path ~image ~keeper_here volume in
  match found with
  | None -> Error (Printf.sprintf "volume %s is not an old volume of a Keeper here" volume)
  | Some ({ keeper_name; old = { Old.kind; workspaces; _ } }, _, record) ->
    let say_it =
      match kind with
      | Old.Older_work ->
        Ok
          (fun () ->
            let* expected = record in
            let* () = Record.require_current ~base_path ~keeper_name ~expected in
            Claims.leave_apple_volume ~run ~timeout_sec ~keeper_name ~volume_name:volume ~image
              ~claimant:workspace ~reason:"workspace_gone" ~at)
      | Old.Superseded | Old.Partial_copy ->
        Ok (fun () ->
          let* expected = record in
          Record.update ~base_path ~keeper_name ~expected (Record.origin_gone ~volume))
      | Old.Older_build ->
        Error (Printf.sprintf "volume %s follows its work volume; say it of that one" volume)
    in
    let* say_it = say_it in
    (match List.assoc_opt workspace workspaces with
     | Some Old.Folder_missing -> say_it ()
     | Some Old.Left -> Ok ()
     | Some (Old.Unverified detail) -> Error detail
     | Some (Old.Uses_it | Old.Not_answered) ->
       Error (Printf.sprintf "a folder is at %s, or the path could not be looked at" workspace)
     | None -> Error (Printf.sprintf "%s was not read on volume %s" workspace volume))
;;

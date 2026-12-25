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

let recorded_keepers ~base_path =
  let directory = Filename.dirname (Record.path ~base_path ~keeper_name:"any") in
  match Sys.readdir directory with
  | exception Sys_error detail ->
    if Sys.file_exists directory then Error ("volume records: " ^ detail) else Ok []
  | names ->
    Ok
      (List.filter_map
         (fun name ->
            Option.bind (Filename.chop_suffix_opt ~suffix:".json" name) (fun keeper_name ->
              if Keeper_sandbox_microvm_work_volume.valid_volume_segment keeper_name then Some keeper_name else None))
         (Array.to_list names))
;;

let standing_of_other ~base_path ~keeper_name ~volume path =
  match Record.at_path ~base_path path with
  | Record.No_folder | Record.This_folder -> Old.Folder_missing
  | Record.Not_known _ -> Old.Not_answered
  | Record.Another_folder ->
    (match Record.load ~base_path:path ~keeper_name with
     | Ok (Some { Record.used = Some used; _ }) when String.equal used.Record.volume volume ->
       Old.Uses_it
     | Ok (Some _ | None) | Error _ -> Old.Not_answered)
;;

let of_keeper ~run ~timeout_sec ~base_path ~image ~listed ~record keeper_name =
  let open Result.Syntax in
  let* older_work = Microvm.work_volume_name ~keeper_name in
  Old.list ~base_path ~keeper_name ~record ~listed
    ~users:(fun volume_name ->
      Claims.apple_work_volume_users ~run ~timeout_sec ~base_path ~keeper_name ~volume_name)
    ~claims:(fun volume_name ->
      let+ { Claims.claimed; left } =
        Claims.read_apple_volume_workspaces ~run ~timeout_sec ~keeper_name ~volume_name ~image
      in
      { Choice.paths = claimed; departed = left })
    ~standing_of_other:(standing_of_other ~base_path ~keeper_name ~volume:older_work)
;;

let read ~run ~timeout_sec ~base_path ~image =
  let open Result.Syntax in
  let* listed = Probe.list_apple_volumes ~run ~timeout_sec in
  let* recorded = recorded_keepers ~base_path in
  let older = List.filter_map (fun volume -> Option.map fst (of_older_name volume)) listed in
  let+ rows =
    List.fold_right
      (fun keeper_name rest ->
         let* rest = rest in
         let record = Record.load ~base_path ~keeper_name in
         let+ old = of_keeper ~run ~timeout_sec ~base_path ~image ~listed ~record keeper_name in
         (keeper_name, record, old) :: rest)
      (List.sort_uniq String.compare (recorded @ older))
      (Ok [])
  in
  { volumes =
      List.concat_map
        (fun (keeper_name, _, old) -> List.map (fun old -> { keeper_name; old }) old)
        rows
  ; unreadable_records =
      List.filter_map
        (fun (keeper_name, record, _) ->
           match record with
           | Ok _ -> None
           | Error detail -> Some (keeper_name, detail))
        rows
  }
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
    let+ recorded = recorded_keepers ~base_path in
    List.find_opt
      (fun keeper_name ->
         match Record.load ~base_path ~keeper_name with
         | Ok record -> Record.left_behind record ~volume
         | Error _ -> false)
      recorded
;;

let find ~run ~timeout_sec ~base_path ~image volume =
  let open Result.Syntax in
  let* keeper_name = keeper_of ~base_path volume in
  match keeper_name with
  | None -> Ok None
  | Some keeper_name ->
    let* listed = Probe.list_apple_volumes ~run ~timeout_sec in
    let record = Record.load ~base_path ~keeper_name in
    let+ old = of_keeper ~run ~timeout_sec ~base_path ~image ~listed ~record keeper_name in
    List.find_opt (fun row -> String.equal row.Old.volume volume) old
    |> Option.map (fun old -> { keeper_name; old })
;;

let delete_one ~run ~timeout_sec ~base_path ~image volume =
  match find ~run ~timeout_sec ~base_path ~image volume with
  | Error detail -> Failed detail
  | Ok None -> Not_listed
  | Ok (Some { old = { Old.obstacles = _ :: _ as obstacles; _ }; _ }) -> Held obstacles
  | Ok (Some { keeper_name; old = { Old.obstacles = []; _ } }) ->
    let open Result.Syntax in
    let deleted =
      let* () = Microvm.remove_apple_volumes_by_names ~run ~timeout_sec ~volume_names:[ volume ] in
      Record.update ~base_path ~keeper_name (Record.deleted ~volume)
      |> Result.map_error (Printf.sprintf "volume %s is deleted, and still recorded: %s" volume)
    in
    (match deleted with
     | Ok () -> Deleted
     | Error detail -> Failed detail)
;;

let is_older_build volume =
  match of_older_name volume with
  | Some (_, Keeper_volume_gc.Build_role) -> true
  | Some (_, Keeper_volume_gc.Work_role) | None -> false
;;

let delete ~run ~timeout_sec ~base_path ~image ~volumes =
  let builds, others = List.partition is_older_build (List.sort_uniq String.compare volumes) in
  List.map
    (fun volume -> volume, delete_one ~run ~timeout_sec ~base_path ~image volume)
    (builds @ others)
;;

let workspace_is_gone ~run ~timeout_sec ~base_path ~image ~volume ~workspace ~at =
  let open Result.Syntax in
  let* found = find ~run ~timeout_sec ~base_path ~image volume in
  match found with
  | Some
      { keeper_name; old = { Old.kind = Old.Older_work; workspaces; _ } } ->
    (match List.assoc_opt workspace workspaces with
     | Some Old.Folder_missing ->
       Claims.leave_apple_volume ~run ~timeout_sec ~keeper_name ~volume_name:volume ~image
         ~claimant:workspace ~reason:"workspace_gone" ~at
     | Some Old.Left -> Ok ()
     | Some (Old.Uses_it | Old.Not_answered) ->
       Error (Printf.sprintf "a folder is at %s, or the path could not be looked at" workspace)
     | None -> Error (Printf.sprintf "%s was not read on volume %s" workspace volume))
  | Some { old = { Old.kind = Old.Older_build | Old.Superseded | Old.Partial_copy; _ }; _ } ->
    Error (Printf.sprintf "volume %s does not name workspaces" volume)
  | None -> Error (Printf.sprintf "volume %s is not an old volume of a Keeper here" volume)
;;

module Record = Keeper_microvm_volume_record
module Choice = Keeper_microvm_volume_choice
module Microvm = Keeper_sandbox_microvm

type kind =
  | Older_work
  | Older_build
  | Superseded
  | Partial_copy

type standing =
  | Uses_it
  | Not_answered
  | Folder_missing
  | Unverified of string
  | Left

type obstacle =
  | In_use_here
  | Keeper_may_start_on_it
  | Build_volume_beside of string
  | Containers of string list
  | Held_by of (string * standing) list
  | Nobody_named
  | Leaving_not_written
  | Another_workspace_at of string
  | Origin_unknown
  | Unreadable of string

type t =
  { volume : string
  ; kind : kind
  ; workspaces : (string * standing) list
  ; obstacles : obstacle list
  }

let mem volume = List.exists (String.equal volume)

let used_here record ~volume =
  match record with
  | None -> false
  | Some { Record.used; copying_to; _ } ->
    Option.fold ~none:false ~some:(fun used -> String.equal used.Record.volume volume) used
    || Option.fold ~none:false ~some:(String.equal volume) copying_to
;;

let leaving_here record ~volume =
  match record with
  | Some { Record.leaving = Some { Record.old_volume; _ }; _ } -> String.equal old_volume volume
  | Some { Record.leaving = None; _ } | None -> false
;;

let containers users ~volume =
  match users volume with
  | Ok [] -> []
  | Ok names -> [ Containers names ]
  | Error detail -> [ Unreadable detail ]
;;

let marker_obstacles = function
  | [] -> [ Nobody_named ]
  | workspaces ->
    let held, unreadable =
      List.fold_right
        (fun ((_, standing) as row) ((held, errors) as acc) ->
           match standing with
           | Unverified detail -> held, Unreadable detail :: errors
           | Uses_it | Not_answered | Folder_missing -> row :: held, errors
           | Left -> acc)
        workspaces ([], [])
    in
    (match held with
     | [] -> unreadable
     | holding -> Held_by holding :: unreadable)
;;

(* A workspace may be named in either list, or in both. *)
let workspaces ~base_path ~standing_here ~standing_of_other { Choice.paths; departed } =
  List.sort_uniq String.compare (paths @ departed)
  |> List.map (fun path ->
    let left = mem path departed in
    let standing =
      match Record.at_path ~base_path path with
      (* The old path may still point to this folder after a move. Its
         claim keeps its own name and cannot be declared missing. *)
      | Record.This_folder -> standing_here ~departed:left
      | Record.No_folder -> if left then Left else Folder_missing
      | Record.Not_known detail -> Unverified detail
      | Record.Another_folder ->
        (* One that said it left may have chosen the volume again since. *)
        (match standing_of_other path with
         | (Uses_it | Unverified _) as current -> current
         | (Not_answered | Folder_missing | Left) as current -> if left then Left else current)
    in
    path, standing)
;;

let older_work ~base_path ~volume ~record ~keeper_here ~users ~claims ~standing_of_other =
  (* A Keeper without a record starts on the volume of the older name when no
     other workspace is on it, and does not ask. *)
  let keeper_here =
    match record with
    | Ok None -> keeper_here ()
    | Ok (Some _) | Error _ -> Ok false
  in
  let of_record =
    match record with
    | Error detail -> [ Unreadable detail ]
    | Ok None ->
      (match keeper_here with
       | Ok true -> [ Keeper_may_start_on_it ]
       | Ok false -> []
       | Error detail -> [ Unreadable detail ])
    | Ok (Some _ as record) ->
      (if used_here record ~volume then [ In_use_here ] else [])
      @ if leaving_here record ~volume then [ Leaving_not_written ] else []
  in
  let standing_here ~departed =
    match record, keeper_here with
    | Error _, _ | _, (Ok true | Error _) -> Not_answered
    | Ok record, Ok false ->
      if used_here record ~volume
      then Uses_it
      else if
        departed
        || leaving_here record ~volume
        || Record.left_by_removed_keeper record ~volume
      then Left
      else Not_answered
  in
  match containers users ~volume with
  | _ :: _ as held -> { volume; kind = Older_work; workspaces = []; obstacles = of_record @ held }
  | [] ->
    (match claims volume with
     | Error detail ->
       { volume
       ; kind = Older_work
       ; workspaces = []
       ; obstacles = of_record @ [ Unreadable detail ]
       }
     | Ok read ->
       let workspaces =
         workspaces ~base_path ~standing_here ~standing_of_other read
       in
       let of_marker = marker_obstacles workspaces in
       { volume; kind = Older_work; workspaces; obstacles = of_record @ of_marker })
;;

(* Its name carries the path it was made at. A workspace there may use a volume
   of that name, also a copy that was made anew after this one was left. *)
let leftover ~base_path ~volume ~kind ~record ~users =
  let origin_gone =
    match record with
    | None -> false
    | Some { Record.leftovers; _ } ->
      List.exists
        (fun { Record.left_volume; origin_gone; _ } ->
           origin_gone && String.equal left_volume volume)
        leftovers
  in
  let workspaces, origin =
    match Record.path_of_volume ~base_path record ~volume with
    | None -> [], [ Origin_unknown ]
    | Some path ->
      (match Record.at_path ~base_path path with
       | Record.This_folder -> [], []
       | Record.No_folder when origin_gone -> [ path, Left ], []
       | Record.No_folder ->
         let missing = [ path, Folder_missing ] in
         missing, [ Held_by missing ]
       | Record.Another_folder -> [ path, Not_answered ], [ Another_workspace_at path ]
       | Record.Not_known detail -> [ path, Unverified detail ], [ Unreadable detail ])
  in
  { volume; kind; workspaces; obstacles = origin @ containers users ~volume }
;;

(* Every volume [list] judges, with its kind: the ones of the older name, and
   what the record names. *)
let on_machine ~keeper_name ~record ~listed =
  let open Result.Syntax in
  let* older_work_name = Microvm.work_volume_name ~keeper_name in
  let+ older_build_name = Microvm.build_volume_name ~keeper_name in
  let older =
    if not (mem older_work_name listed)
    then []
    else
      (older_work_name, Older_work)
      :: (if mem older_build_name listed then [ older_build_name, Older_build ] else [])
  in
  let leftovers =
    match record with
    | None -> []
    | Some { Record.leftovers; _ } ->
      List.filter_map
        (fun { Record.left_volume = volume; kind; _ } ->
           (* A copy from a removed Keeper's files names the source as both
              retained and in use until the checked copy takes its place. *)
           if String.equal volume older_work_name || used_here record ~volume
              || not (mem volume listed)
           then None
           else
             match kind with
             | Record.Partial_copy -> Some (volume, Partial_copy)
             | Record.Superseded | Record.Removed_keeper_legacy -> Some (volume, Superseded))
        leftovers
  in
  older @ leftovers
;;

let list
      ~base_path ~keeper_name ~record ~listed ~keeper_here ~users ~claims ~standing_of_other
  =
  let open Result.Syntax in
  (* What a record names that came with a copy of another folder is that one's. *)
  let record = Result.map (Record.of_this_folder ~base_path) record in
  let* older_work_name = Microvm.work_volume_name ~keeper_name in
  let+ volumes =
    on_machine ~keeper_name ~record:(Result.value ~default:None record) ~listed
  in
  let work =
    lazy
      (older_work ~base_path ~volume:older_work_name ~record ~keeper_here ~users ~claims
         ~standing_of_other)
  in
  List.map
    (fun (volume, kind) ->
       match kind with
       | Older_work -> Lazy.force work
       | Older_build -> { (Lazy.force work) with volume; kind }
       | Superseded | Partial_copy ->
         leftover ~base_path ~volume ~kind ~record:(Result.value ~default:None record) ~users)
    volumes
;;

let left_here ~base_path ~keeper_name ~record ~listed =
  let open Result.Syntax in
  let record = Record.of_this_folder ~base_path record in
  let* older_work_name = Microvm.work_volume_name ~keeper_name in
  let+ volumes = on_machine ~keeper_name ~record ~listed in
  let left_older_name =
    (not (used_here record ~volume:older_work_name))
    && (Record.left_by_removed_keeper record ~volume:older_work_name
        ||
        match record with
        | Some { Record.used = Some _; _ } -> true
        | Some { Record.used = None; _ } | None -> false)
  in
  List.filter_map
    (fun (volume, kind) ->
       match kind with
       | Superseded | Partial_copy ->
         let another_folder =
           match Record.path_of_volume ~base_path record ~volume with
           | None -> false
           | Some path ->
             (match Record.at_path ~base_path path with
              | Record.Another_folder -> true
              | Record.No_folder | Record.This_folder | Record.Not_known _ -> false)
         in
         if another_folder then None else Some volume
       | Older_work | Older_build -> if left_older_name then Some volume else None)
    volumes
;;

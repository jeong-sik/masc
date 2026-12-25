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
  | Left

type obstacle =
  | In_use_here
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

let holds = function
  | Uses_it | Not_answered | Folder_missing -> true
  | Left -> false
;;

(* A workspace may be named in either list, or in both. *)
let workspaces ~here ~standing_here ~standing_of_other { Choice.paths; departed } =
  List.sort_uniq String.compare (paths @ departed)
  |> List.map (fun path ->
    let standing =
      if String.equal path here
      then standing_here ~departed:(mem path departed)
      else if mem path departed
      then Left
      else standing_of_other path
    in
    path, standing)
;;

let older_work ~base_path ~volume ~record ~users ~claims ~standing_of_other =
  let of_record =
    match record with
    | Error detail -> [ Unreadable detail ]
    | Ok record ->
      (if used_here record ~volume then [ In_use_here ] else [])
      @ if leaving_here record ~volume then [ Leaving_not_written ] else []
  in
  let standing_here ~departed =
    match record with
    | Error _ -> Not_answered
    | Ok record ->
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
         workspaces ~here:(Record.workspace_of ~base_path) ~standing_here ~standing_of_other read
       in
       let of_marker =
         match workspaces, List.filter (fun (_, standing) -> holds standing) workspaces with
         | [], _ -> [ Nobody_named ]
         | _ :: _, [] -> []
         | _ :: _, holding -> [ Held_by holding ]
       in
       { volume; kind = Older_work; workspaces; obstacles = of_record @ of_marker })
;;

let superseded ~base_path ~volume ~record ~users =
  let origin =
    match Record.path_of_volume ~base_path record ~volume with
    | None -> [ Origin_unknown ]
    | Some path ->
      (match Record.at_path ~base_path path with
       | Record.No_folder | Record.This_folder -> []
       | Record.Another_folder -> [ Another_workspace_at path ]
       | Record.Not_known detail -> [ Unreadable detail ])
  in
  { volume; kind = Superseded; workspaces = []; obstacles = origin @ containers users ~volume }
;;

let list ~base_path ~keeper_name ~record ~listed ~users ~claims ~standing_of_other =
  let open Result.Syntax in
  let* older_work_name = Microvm.work_volume_name ~keeper_name in
  let+ older_build_name = Microvm.build_volume_name ~keeper_name in
  (* What a record names that came with a copy of another folder is that one's. *)
  let record = Result.map (Record.of_this_folder ~base_path) record in
  let older =
    if not (mem older_work_name listed)
    then []
    else (
      let work =
        older_work ~base_path ~volume:older_work_name ~record ~users ~claims ~standing_of_other
      in
      let build =
        if mem older_build_name listed
        then [ { work with volume = older_build_name; kind = Older_build } ]
        else []
      in
      work :: build)
  in
  let leftovers =
    match record with
    | Error _ | Ok None -> []
    | Ok (Some { Record.leftovers; _ } as record) ->
      List.filter_map
        (fun { Record.left_volume = volume; kind } ->
           if String.equal volume older_work_name || not (mem volume listed)
           then None
           else
             match kind with
             | Record.Partial_copy ->
               Some
                 { volume
                 ; kind = Partial_copy
                 ; workspaces = []
                 ; obstacles = containers users ~volume
                 }
             | Record.Superseded | Record.Removed_keeper_legacy ->
               Some (superseded ~base_path ~volume ~record ~users))
        leftovers
  in
  older @ leftovers
;;

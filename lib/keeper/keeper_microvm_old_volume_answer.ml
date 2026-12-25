module Old = Keeper_microvm_old_volumes
module Removal = Keeper_microvm_old_volume_removal

type request =
  | Report
  | Delete of string list
  | Workspace_gone of
      { volume : string
      ; workspace : string
      }

let delete_field = "delete"
let volume_field = "volume"
let gone_workspace_field = "gone_workspace"

let text field args =
  match Json_util.assoc_member_opt field args with
  | None -> Ok None
  | Some (`String value) when not (String.equal (String.trim value) "") -> Ok (Some value)
  | Some _ -> Error (field ^ " must be a non-blank string")
;;

let request_of_args args =
  let open Result.Syntax in
  let* volume = text volume_field args in
  let* workspace = text gone_workspace_field args in
  match Json_util.assoc_member_opt delete_field args, volume, workspace with
  | None, None, None -> Ok Report
  | None, Some volume, Some workspace -> Ok (Workspace_gone { volume; workspace })
  | None, Some _, None | None, None, Some _ ->
    Error "gone_workspace and volume are given together"
  | Some _, Some _, _ | Some _, _, Some _ ->
    Error "delete is not given together with gone_workspace or volume"
  | Some _, None, None ->
    (match Json_util.json_string_list_member_strict delete_field args with
     | None | Some [] -> Error "delete must be a list of volume names"
     | Some volumes -> Ok (Delete (Json_util.dedupe_keep_order volumes)))
;;

let kind_to_string = function
  | Old.Older_work -> "older_work"
  | Old.Older_build -> "older_build"
  | Old.Superseded -> "superseded"
  | Old.Partial_copy -> "partial_copy"
;;

let standing_to_string = function
  | Old.Uses_it -> "uses_it"
  | Old.Not_answered -> "not_answered"
  | Old.Folder_missing -> "folder_missing"
  | Old.Unverified _ -> "unreadable"
  | Old.Left -> "left"
;;

let workspace_to_json (path, standing) =
  `Assoc [ "path", `String path; "standing", `String (standing_to_string standing) ]
;;

let held_by (path, standing) =
  match (standing : Old.standing) with
  | Old.Uses_it -> path ^ " uses it"
  | Old.Not_answered -> path ^ " has not said that it left"
  | Old.Folder_missing ->
    path
    ^ " has no folder now, which a disk that is not attached looks like too; if it is gone \
       for good, name it in gone_workspace"
  | Old.Unverified detail -> detail
  | Old.Left -> path ^ " left"
;;

let obstacle_to_json obstacle =
  let kind, detail =
    match (obstacle : Old.obstacle) with
    | Old.In_use_here -> "in_use_here", "the Keeper of this workspace uses it"
    | Old.Keeper_may_start_on_it ->
      ( "keeper_may_start_on_it"
      , "this workspace has a Keeper of that name with no volume recorded, and its Apple \
         sandbox may start on this one; to free it, start that sandbox and then choose to \
         start empty with masc_sandbox_volume_choose_again. A Keeper on another backend never \
         records one" )
    | Old.Build_volume_beside build ->
      ( "build_volume_beside"
      , "its build volume " ^ build ^ " is still there; name both to delete them" )
    | Old.Containers names ->
      "containers", "these containers may use it: " ^ String.concat ", " names
    | Old.Held_by workspaces -> "held_by", String.concat "; " (List.map held_by workspaces)
    | Old.Nobody_named ->
      "nobody_named", "no workspace is written on it, so who uses it is not known"
    | Old.Leaving_not_written ->
      ( "leaving_not_written"
      , "this workspace left it, which is written on it the next time the Keeper starts" )
    | Old.Another_workspace_at path ->
      "another_workspace", "another folder is now at " ^ path ^ " and may use this volume"
    | Old.Origin_unknown -> "origin_unknown", "the path it was made for is not recorded"
    | Old.Unreadable detail -> "unreadable", detail
  in
  `Assoc [ "kind", `String kind; "detail", `String detail ]
;;

let obstacles_to_json obstacles = `List (List.map obstacle_to_json obstacles)

let volume_to_json ~on_disk { Removal.keeper_name; old } =
  let { Old.volume; kind; workspaces; obstacles } = old in
  let size =
    match on_disk volume with
    | Ok bytes -> [ "size_bytes", `Int bytes ]
    | Error detail -> [ "size_bytes", `Null; "size_error", `String detail ]
  in
  `Assoc
    ([ "volume", `String volume
     ; "keeper", `String keeper_name
     ; "kind", `String (kind_to_string kind)
     ]
     @ size
     @ [ "can_delete", `Bool (List.is_empty obstacles)
       ; "obstacles", obstacles_to_json obstacles
       ; "workspaces", `List (List.map workspace_to_json workspaces)
       ])
;;

let before_deleting =
  [ "A workspace that is not written on a volume may still use it."
  ; "One that went back to an older version of masc may use a volume it left."
  ; "After a volume is deleted, going back to an older version of masc does not bring its \
     files back."
  ]
;;

let keepers_to_json rows =
  `List
    (List.map
       (fun (keeper_name, detail) ->
          `Assoc [ "keeper", `String keeper_name; "error", `String detail ])
       rows)
;;

let listing_to_json ~on_disk { Removal.volumes; unreadable_records; still_marked_gone } =
  `Assoc
    [ "volumes", `List (List.map (volume_to_json ~on_disk) volumes)
    ; "unreadable_records", keepers_to_json unreadable_records
    ; "still_marked_gone", keepers_to_json still_marked_gone
    ; "before_deleting", `List (List.map (fun line -> `String line) before_deleting)
    ]
;;

let left_volumes_to_json read =
  match (read : (Removal.left_volumes, string) result) with
  | Error detail -> `Assoc [ "error", `String detail ]
  | Ok { Removal.sizes; records_not_read } ->
    let known = List.filter_map (fun (_, size) -> Result.to_option size) sizes in
    `Assoc
      [ "count", `Int (List.length sizes)
      ; "size_bytes", `Int (List.fold_left ( + ) 0 known)
      ; "size_unknown", `Int (List.length sizes - List.length known)
      ; "records_not_read", `Int (List.length records_not_read)
      ]
;;

let deletion_to_json outcomes =
  let one (volume, outcome) =
    let name, more =
      match (outcome : Removal.outcome) with
      | Removal.Deleted -> "deleted", []
      | Removal.Not_listed -> "not_listed", []
      | Removal.Held obstacles -> "held", [ "obstacles", obstacles_to_json obstacles ]
      | Removal.Failed detail -> "failed", [ "error", `String detail ]
    in
    `Assoc ([ "volume", `String volume; "outcome", `String name ] @ more)
  in
  `Assoc [ "volumes", `List (List.map one outcomes) ]
;;

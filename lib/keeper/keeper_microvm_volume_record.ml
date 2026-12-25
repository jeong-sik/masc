type use_state =
  | In_use
  | Removing

type used =
  { volume : string
  ; state : use_state
  ; keeper_created_at : string option
  }

type leftover_kind =
  | Superseded
  | Removed_keeper_legacy

type leftover =
  { left_volume : string
  ; kind : leftover_kind
  }

type t =
  { workspace : string
  ; used : used option
  ; leftovers : leftover list
  }

let workspace_of ~base_path =
  Keeper_sandbox_runtime_setup.normalize_base_path_for_hash base_path
;;

let path ~base_path ~keeper_name =
  Filename.concat
    (Config_dir_resolver.microvm_volume_record_dir ~base_path
       ~backend:(Keeper_microvm_backend.to_string Keeper_microvm_backend.Apple_container))
    (keeper_name ^ ".json")
;;

(* ── File form ─────────────────────────────────────────────────── *)

let use_state_to_string = function
  | In_use -> "in_use"
  | Removing -> "removing"
;;

let use_state_of_string = function
  | "in_use" -> Ok In_use
  | "removing" -> Ok Removing
  | other -> Error (Printf.sprintf "state %S is not known" other)
;;

let leftover_kind_to_string = function
  | Superseded -> "superseded"
  | Removed_keeper_legacy -> "removed_keeper_legacy"
;;

let leftover_kind_of_string = function
  | "superseded" -> Ok Superseded
  | "removed_keeper_legacy" -> Ok Removed_keeper_legacy
  | other -> Error (Printf.sprintf "leftover kind %S is not known" other)
;;

let to_json record =
  let used =
    match record.used with
    | None -> `Null
    | Some { volume; state; keeper_created_at } ->
      `Assoc
        [ "volume", `String volume
        ; "state", `String (use_state_to_string state)
        ; ( "keeper_created_at"
          , match keeper_created_at with
            | None -> `Null
            | Some created_at -> `String created_at )
        ]
  in
  let leftover { left_volume; kind } =
    `Assoc
      [ "volume", `String left_volume; "kind", `String (leftover_kind_to_string kind) ]
  in
  `Assoc
    [ "workspace", `String record.workspace
    ; "used", used
    ; "leftovers", `List (List.map leftover record.leftovers)
    ]
;;

let string_field key fields =
  match String_assoc.unique key fields with
  | Some (`String value) -> Ok value
  | Some _ | None -> Error (Printf.sprintf "%s is not one string" key)
;;

let used_of_json =
  let open Result.Syntax in
  function
  | `Null -> Ok None
  | `Assoc fields ->
    let* volume = string_field "volume" fields in
    let* state = Result.bind (string_field "state" fields) use_state_of_string in
    let* keeper_created_at =
      match String_assoc.unique "keeper_created_at" fields with
      | Some `Null -> Ok None
      | Some (`String created_at) -> Ok (Some created_at)
      | Some _ | None -> Error "keeper_created_at is not one string or null"
    in
    Ok (Some { volume; state; keeper_created_at })
  | _ -> Error "used is not an object or null"
;;

let leftover_of_json =
  let open Result.Syntax in
  function
  | `Assoc fields ->
    let* left_volume = string_field "volume" fields in
    let* kind = Result.bind (string_field "kind" fields) leftover_kind_of_string in
    Ok { left_volume; kind }
  | _ -> Error "a leftover is not an object"
;;

let of_json =
  let open Result.Syntax in
  function
  | `Assoc fields ->
    let* workspace = string_field "workspace" fields in
    let* used =
      match String_assoc.unique "used" fields with
      | Some json -> used_of_json json
      | None -> Error "used is missing or repeated"
    in
    let* leftovers =
      match String_assoc.unique "leftovers" fields with
      | Some (`List rows) ->
        List.fold_right
          (fun row rest ->
             let* rest = rest in
             let* leftover = leftover_of_json row in
             Ok (leftover :: rest))
          rows
          (Ok [])
      | Some _ | None -> Error "leftovers is not one list"
    in
    Ok { workspace; used; leftovers }
  | _ -> Error "the record is not an object"
;;

let load ~base_path ~keeper_name =
  let path = path ~base_path ~keeper_name in
  let unreadable detail =
    Error (Printf.sprintf "microvm_volume_record_unreadable: %s: %s" path detail)
  in
  match Fs_compat.load_file_opt path with
  | exception Sys_error detail -> unreadable detail
  | None -> Ok None
  | Some text ->
    (match Yojson.Safe.from_string text with
     | exception Yojson.Json_error detail -> unreadable detail
     | json ->
       (match of_json json with
        | Ok record -> Ok (Some record)
        | Error detail -> unreadable detail))
;;

let store ~base_path ~keeper_name record =
  let path = path ~base_path ~keeper_name in
  (match record with
   | None | Some { used = None; leftovers = []; _ } ->
     Keeper_fs.remove_file_durable path
     |> Result.map_error Keeper_fs.durable_remove_error_to_string
   | Some record ->
     Keeper_fs.save_json_durable_atomic path (to_json record)
     |> Result.map_error Keeper_fs.durable_write_error_to_string)
  |> Result.map_error (fun detail ->
    Printf.sprintf "microvm_volume_record_not_written: %s: %s" path detail)
;;

(* ── What a record says about this workspace ───────────────────── *)

(* A moved folder left nothing at the recorded path, or left a link to
   itself there. Another folder standing there means this one is a copy. *)
let copied_from_another_folder ~base_path record =
  let here = workspace_of ~base_path in
  if String.equal record.workspace here
  then false
  else
    match Unix.stat record.workspace, Unix.stat here with
    | exception Unix.Unix_error _ -> false
    | there, here ->
      there.Unix.st_kind = Unix.S_DIR
      && not (there.Unix.st_dev = here.Unix.st_dev && there.Unix.st_ino = here.Unix.st_ino)
;;

let of_this_folder ~base_path = function
  | Some record when not (copied_from_another_folder ~base_path record) -> Some record
  | Some _ | None -> None
;;

let left_by_removed_keeper record ~volume =
  match record with
  | None -> false
  | Some { leftovers; _ } ->
    List.exists
      (fun { left_volume; kind } ->
         match kind with
         | Removed_keeper_legacy -> String.equal left_volume volume
         | Superseded -> false)
      leftovers
;;

let withheld record ~volume =
  left_by_removed_keeper record ~volume
  ||
  match record with
  | Some { used = Some { volume = used; state = Removing; _ }; _ } -> String.equal used volume
  | Some { used = Some { state = In_use; _ } | None; _ } | None -> false
;;

let removal_pending ~base_path = function
  | Some { workspace; used = Some { volume; state; _ }; _ } ->
    (match state with
     | Removing when String.equal workspace (workspace_of ~base_path) -> Some volume
     | Removing | In_use -> None)
  | Some { used = None; _ } | None -> None
;;

(* ── Changes ───────────────────────────────────────────────────── *)

let without volume = List.filter (fun row -> not (String.equal row.left_volume volume))

let with_leftover leftovers ~volume ~kind =
  without volume leftovers @ [ { left_volume = volume; kind } ]
;;

let in_use ~base_path ~created_at ~volume ~legacy_work record =
  let leftovers =
    match of_this_folder ~base_path record with
    | None -> []
    | Some { used = None; leftovers; _ } -> leftovers
    | Some { used = Some previous; leftovers; _ } ->
      let kind =
        match previous.state with
        | Removing when String.equal previous.volume legacy_work -> Removed_keeper_legacy
        | Removing | In_use -> Superseded
      in
      with_leftover leftovers ~volume:previous.volume ~kind
  in
  { workspace = workspace_of ~base_path
  ; used = Some { volume; state = In_use; keeper_created_at = Some created_at }
  ; leftovers = without volume leftovers
  }
;;

let removing ~base_path ~found record =
  match of_this_folder ~base_path record, found with
  | Some ({ used = Some used; _ } as record), _ ->
    Some { record with used = Some { used with state = Removing } }
  | Some ({ used = None; _ } as record), Some volume ->
    Some
      { record with
        workspace = workspace_of ~base_path
      ; used = Some { volume; state = Removing; keeper_created_at = None }
      }
  | None, Some volume ->
    Some
      { workspace = workspace_of ~base_path
      ; used = Some { volume; state = Removing; keeper_created_at = None }
      ; leftovers = []
      }
  | (Some { used = None; _ } as record), None -> record
  | None, None -> None
;;

let removed ~base_path ~scoped_work ~legacy_work record =
  Option.map
    (fun record ->
       let leftovers =
         match record.used with
         | None -> record.leftovers
         | Some { volume; _ } when String.equal volume scoped_work -> record.leftovers
         | Some { volume; _ } ->
           with_leftover record.leftovers ~volume ~kind:Superseded
       in
       { workspace = workspace_of ~base_path
       ; used = None
       ; leftovers =
           (* The older name is the one a new Keeper would find again. *)
           List.map
             (fun row ->
                if String.equal row.left_volume legacy_work
                then { row with kind = Removed_keeper_legacy }
                else row)
             leftovers
       })
    (of_this_folder ~base_path record)
;;

let update ~base_path ~keeper_name change =
  let open Result.Syntax in
  let* before = load ~base_path ~keeper_name in
  let after = change before in
  if after = before then Ok () else store ~base_path ~keeper_name after
;;

let note_in_use ~base_path ~keeper_name ~created_at ~volume =
  let open Result.Syntax in
  let* legacy_work = Keeper_sandbox_microvm_work_volume.work_volume_name ~keeper_name in
  update ~base_path ~keeper_name (fun record ->
    Some (in_use ~base_path ~created_at ~volume ~legacy_work record))
;;

let note_keeper_removed ~base_path ~keeper_name =
  update ~base_path ~keeper_name (removing ~base_path ~found:None)
;;

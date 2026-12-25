type state =
  | Making
  | In_use

type used =
  { volume : string
  ; keeper_created_at : string
  ; state : state
  }

type answer =
  | Copy
  | Start_empty
  | Keep

type chosen =
  { answer : answer
  ; at : string
  }

type removal =
  | Settled
  | Unfinished

type leftover_kind =
  | Superseded
  | Partial_copy
  | Removed_keeper_legacy

type leftover =
  { left_volume : string
  ; kind : leftover_kind
  }

type t =
  { workspace : string
  ; used : used option
  ; copying_to : string option
  ; chosen : chosen option
  ; shared_with : string list
  ; removal : removal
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

let removal_to_string = function
  | Settled -> "settled"
  | Unfinished -> "unfinished"
;;

let removal_of_string = function
  | "settled" -> Ok Settled
  | "unfinished" -> Ok Unfinished
  | other -> Error (Printf.sprintf "removal %S is not known" other)
;;

let state_to_string = function
  | Making -> "making"
  | In_use -> "in_use"
;;

let state_of_string = function
  | "making" -> Ok Making
  | "in_use" -> Ok In_use
  | other -> Error (Printf.sprintf "state %S is not known" other)
;;

let answer_to_string = function
  | Copy -> "copy"
  | Start_empty -> "start_empty"
  | Keep -> "keep"
;;

let answer_of_string = function
  | "copy" -> Ok Copy
  | "start_empty" -> Ok Start_empty
  | "keep" -> Ok Keep
  | other -> Error (Printf.sprintf "answer %S is not known" other)
;;

(* A version that knows only the first and last kinds reads a partial copy as
   [superseded], which it also neither uses nor deletes. *)
let leftover_kind_to_fields = function
  | Superseded -> [ "kind", `String "superseded" ]
  | Partial_copy -> [ "kind", `String "superseded"; "partial_copy", `Bool true ]
  | Removed_keeper_legacy -> [ "kind", `String "removed_keeper_legacy" ]
;;

let leftover_kind_of_fields fields =
  match String_assoc.find "kind" fields, String_assoc.find "partial_copy" fields with
  | One (`String "superseded"), Missing -> Ok Superseded
  | One (`String "superseded"), One (`Bool true) -> Ok Partial_copy
  | One (`String "removed_keeper_legacy"), Missing -> Ok Removed_keeper_legacy
  | One (`String other), Missing ->
    Error (Printf.sprintf "leftover kind %S is not known" other)
  | (Missing | One _ | Duplicate), (Missing | One _ | Duplicate) ->
    Error "a leftover's kind is not known"
;;

let to_json record =
  let used =
    match record.used with
    | None -> `Null
    | Some { volume; keeper_created_at; state } ->
      `Assoc
        [ "volume", `String volume
        ; "keeper_created_at", `String keeper_created_at
        ; "state", `String (state_to_string state)
        ]
  in
  let leftover { left_volume; kind } =
    `Assoc (("volume", `String left_volume) :: leftover_kind_to_fields kind)
  in
  let copying_to =
    match record.copying_to with
    | None -> `Null
    | Some volume -> `String volume
  in
  let chosen =
    match record.chosen with
    | None -> `Null
    | Some { answer; at } ->
      `Assoc [ "answer", `String (answer_to_string answer); "at", `String at ]
  in
  `Assoc
    [ "workspace", `String record.workspace
    ; "used", used
    ; "copying_to", copying_to
    ; "chosen", chosen
    ; "shared_with", `List (List.map (fun path -> `String path) record.shared_with)
    ; "removal", `String (removal_to_string record.removal)
    ; "leftovers", `List (List.map leftover record.leftovers)
    ]
;;

let string_field key fields =
  match String_assoc.unique key fields with
  | Some (`String value) -> Ok value
  | Some _ | None -> Error (Printf.sprintf "%s is not one string" key)
;;

(* The first version of the record has none of the fields read with this. It
   wrote no volume but one in use, asked nothing and copied nothing. *)
let later_field key ~absent ~of_json fields =
  match String_assoc.find key fields with
  | Missing -> Ok absent
  | One json -> of_json json
  | Duplicate -> Error (Printf.sprintf "%s is repeated" key)
;;

let state_of_json = function
  | `String state -> state_of_string state
  | _ -> Error "state is not a string"
;;

let used_of_json =
  let open Result.Syntax in
  function
  | `Null -> Ok None
  | `Assoc fields ->
    let* volume = string_field "volume" fields in
    let* keeper_created_at = string_field "keeper_created_at" fields in
    let* state = later_field "state" ~absent:In_use ~of_json:state_of_json fields in
    Ok (Some { volume; keeper_created_at; state })
  | _ -> Error "used is not an object or null"
;;

let copying_to_of_json = function
  | `Null -> Ok None
  | `String volume -> Ok (Some volume)
  | _ -> Error "copying_to is not a string or null"
;;

let chosen_of_json =
  let open Result.Syntax in
  function
  | `Null -> Ok None
  | `Assoc fields ->
    let* answer = Result.bind (string_field "answer" fields) answer_of_string in
    let* at = string_field "at" fields in
    Ok (Some { answer; at })
  | _ -> Error "chosen is not an object or null"
;;

let shared_with_of_json = function
  | `List paths ->
    List.fold_right
      (fun path rest ->
         match path, rest with
         | `String path, Ok rest -> Ok (path :: rest)
         | _, (Error _ as error) -> error
         | _, Ok _ -> Error "a path in shared_with is not a string")
      paths
      (Ok [])
  | _ -> Error "shared_with is not a list"
;;

let leftover_of_json =
  let open Result.Syntax in
  function
  | `Assoc fields ->
    let* left_volume = string_field "volume" fields in
    let* kind = leftover_kind_of_fields fields in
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
    let* copying_to =
      later_field "copying_to" ~absent:None ~of_json:copying_to_of_json fields
    in
    let* chosen = later_field "chosen" ~absent:None ~of_json:chosen_of_json fields in
    let* shared_with =
      later_field "shared_with" ~absent:[] ~of_json:shared_with_of_json fields
    in
    let* removal = Result.bind (string_field "removal" fields) removal_of_string in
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
    Ok { workspace; used; copying_to; chosen; shared_with; removal; leftovers }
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
  let to_keep =
    match record with
    | None -> None
    | Some { used; removal; leftovers; _ } ->
      (match removal, used, leftovers with
       | Settled, None, [] -> None
       | Settled, Some _, _ | Settled, None, _ :: _ | Unfinished, _, _ -> record)
  in
  (match to_keep with
   | None ->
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
         | Superseded | Partial_copy -> false)
      leftovers
;;

let left_behind record ~volume =
  match record with
  | None -> false
  | Some { leftovers; _ } ->
    List.exists (fun row -> String.equal row.left_volume volume) leftovers
;;

let withheld record ~volume =
  left_behind record ~volume
  ||
  match record with
  | None -> false
  | Some { removal; _ } ->
    (match removal with
     | Unfinished -> true
     | Settled -> false)
;;

let recorded_numbered ~base_path ~keeper_name = function
  | Some { used = Some { volume; _ }; _ }
    when Keeper_sandbox_microvm_work_volume.is_numbered_work_volume_name
           ~base_path ~keeper_name volume -> Some volume
  | Some _ | None -> None
;;

type previous_keeper =
  | Nothing_left
  | Removal_given_up
  | Removal_unfinished
  | Record_not_marked of string

let previous_keeper ~base_path ~created_at record =
  match of_this_folder ~base_path record with
  | None -> Nothing_left
  | Some { workspace; used; removal; _ } ->
    (match removal, used with
     | Unfinished, _ when not (String.equal workspace (workspace_of ~base_path)) -> Nothing_left
     | Unfinished, Some { keeper_created_at; _ } when String.equal keeper_created_at created_at ->
       Removal_given_up
     | Unfinished, (Some _ | None) -> Removal_unfinished
     | Settled, Some { volume; keeper_created_at; _ }
       when not (String.equal keeper_created_at created_at) -> Record_not_marked volume
     | Settled, (Some _ | None) -> Nothing_left)
;;

(* ── Changes ───────────────────────────────────────────────────── *)

let without volume = List.filter (fun row -> not (String.equal row.left_volume volume))

let with_leftover leftovers ~volume ~kind =
  without volume leftovers @ [ { left_volume = volume; kind } ]
;;

let with_legacy leftovers ~legacy_work =
  with_leftover leftovers ~volume:legacy_work ~kind:Removed_keeper_legacy
;;

let with_partial_copy leftovers record =
  match record.copying_to with
  | None -> leftovers
  | Some volume -> with_leftover leftovers ~volume ~kind:Partial_copy
;;

let in_use ~base_path ~created_at ~volume ~legacy_work record =
  let record = of_this_folder ~base_path record in
  (* What was answered about a volume holds while the Keeper stays on it. *)
  let chosen, shared_with =
    match record with
    | None | Some { used = None; _ } | Some { removal = Unfinished; _ } -> None, []
    | Some { used = Some previous; removal = Settled; chosen; shared_with; _ } ->
      if
        String.equal previous.volume volume
        && String.equal previous.keeper_created_at created_at
      then chosen, shared_with
      else None, []
  in
  let leftovers =
    match record with
    | None -> []
    | Some ({ used; removal; leftovers; _ } as record) ->
      let leftovers = with_partial_copy leftovers record in
      let leftovers =
        match used with
        | None -> leftovers
        | Some previous ->
          with_leftover leftovers ~volume:previous.volume ~kind:Superseded
      in
      (match removal with
       | Settled -> leftovers
       | Unfinished -> with_legacy leftovers ~legacy_work)
  in
  { workspace = workspace_of ~base_path
  ; used = Some { volume; keeper_created_at = created_at; state = In_use }
  ; copying_to = None
  ; chosen
  ; shared_with
  ; removal = Settled
  ; leftovers = without volume leftovers
  }
;;

let removing ~base_path record =
  match of_this_folder ~base_path record with
  | Some record -> { record with removal = Unfinished }
  | None ->
    { workspace = workspace_of ~base_path
    ; used = None
    ; copying_to = None
    ; chosen = None
    ; shared_with = []
    ; removal = Unfinished
    ; leftovers = []
    }
;;

let removal_given_up record = Option.map (fun record -> { record with removal = Settled }) record

let removed ~base_path ~deleted ~kept ~legacy_work ~legacy_present record =
  let gone volume = List.exists (String.equal volume) deleted in
  Option.map
    (fun record ->
       let used =
         match record.used with
         | Some { volume; _ } -> [ volume ]
         | None -> []
       in
       let leftovers =
         List.fold_left
           (fun leftovers volume -> with_leftover leftovers ~volume ~kind:Superseded)
           (List.filter
              (fun row -> not (gone row.left_volume))
              (with_partial_copy record.leftovers record))
           (List.filter (fun volume -> not (gone volume)) (used @ kept))
       in
       (* The older name is the one a new Keeper would find again. *)
       let legacy_known =
         legacy_present
         || List.exists (fun row -> String.equal row.left_volume legacy_work) leftovers
       in
       { workspace = workspace_of ~base_path
       ; used = None
       ; copying_to = None
       ; chosen = None
       ; shared_with = []
       ; removal = Settled
       ; leftovers = (if legacy_known then with_legacy leftovers ~legacy_work else leftovers)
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
  update ~base_path ~keeper_name (fun record -> Some (removing ~base_path record))
;;

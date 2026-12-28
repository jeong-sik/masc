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

type leaving =
  { old_volume : string
  ; because : chosen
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
  ; origin_gone : bool
  }

type t =
  { workspace : string
  ; earlier_paths : string list
  ; used : used option
  ; copying_to : string option
  ; copy_while_working : bool
  ; chosen : chosen option
  ; shared_with : string list
  ; leaving : leaving option
  ; removal : removal
  ; leftovers : leftover list
  }

let workspace_of ~base_path =
  Keeper_sandbox_runtime_setup.normalize_base_path_for_hash base_path
;;

let directory ~base_path =
  Config_dir_resolver.microvm_volume_record_dir ~base_path
    ~backend:(Keeper_microvm_backend.to_string Keeper_microvm_backend.Apple_container)
;;

let primary_suffix = ".json"
let kept_suffix = ".kept"
let path ~base_path ~keeper_name = Filename.concat (directory ~base_path) (keeper_name ^ primary_suffix)
let kept_path ~base_path ~keeper_name = path ~base_path ~keeper_name ^ kept_suffix

let recorded_keepers ~base_path =
  let directory = directory ~base_path in
  let keeper_name file =
    let primary = Option.value (Filename.chop_suffix_opt ~suffix:kept_suffix file) ~default:file in
    Filename.chop_suffix_opt ~suffix:primary_suffix primary
  in
  match Fs_compat.read_dir directory with
  | files ->
    Ok
      (List.filter_map keeper_name files
       |> List.filter Keeper_sandbox_microvm_work_volume.valid_volume_segment
       |> List.sort_uniq String.compare)
  | exception Sys_error detail ->
    (* Sys.file_exists also returns false for inaccessible directories. *)
    (match Unix.lstat directory with
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
     | exception Unix.Unix_error _ -> Error ("volume records: " ^ detail)
     | _ -> Error ("volume records: " ^ detail))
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
  let leftover { left_volume; kind; origin_gone } =
    `Assoc
      ((("volume", `String left_volume) :: leftover_kind_to_fields kind)
       @ if origin_gone then [ "origin_gone", `Bool true ] else [])
  in
  let copying_to =
    match record.copying_to with
    | None -> `Null
    | Some volume -> `String volume
  in
  let chosen_fields { answer; at } =
    [ "answer", `String (answer_to_string answer); "at", `String at ]
  in
  let chosen =
    match record.chosen with
    | None -> `Null
    | Some chosen -> `Assoc (chosen_fields chosen)
  in
  let leaving =
    match record.leaving with
    | None -> `Null
    | Some { old_volume; because } ->
      `Assoc (("volume", `String old_volume) :: chosen_fields because)
  in
  `Assoc
    [ "workspace", `String record.workspace
    ; "earlier_paths", `List (List.map (fun path -> `String path) record.earlier_paths)
    ; "used", used
    ; "copying_to", copying_to
    ; "copy_while_working", `Bool record.copy_while_working
    ; "chosen", chosen
    ; "shared_with", `List (List.map (fun path -> `String path) record.shared_with)
    ; "leaving", leaving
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

let bool_of_json key = function
  | `Bool value -> Ok value
  | _ -> Error (key ^ " is not a boolean")
;;

let chosen_of_fields fields =
  let open Result.Syntax in
  let* answer = Result.bind (string_field "answer" fields) answer_of_string in
  let* at = string_field "at" fields in
  Ok { answer; at }
;;

let chosen_of_json = function
  | `Null -> Ok None
  | `Assoc fields -> Result.map Option.some (chosen_of_fields fields)
  | _ -> Error "chosen is not an object or null"
;;

let leaving_of_json =
  let open Result.Syntax in
  function
  | `Null -> Ok None
  | `Assoc fields ->
    let* old_volume = string_field "volume" fields in
    let* because = chosen_of_fields fields in
    Ok (Some { old_volume; because })
  | _ -> Error "leaving is not an object or null"
;;

let paths_of_json key = function
  | `List paths ->
    List.fold_right
      (fun path rest ->
         match path, rest with
         | `String path, Ok rest -> Ok (path :: rest)
         | _, (Error _ as error) -> error
         | _, Ok _ -> Error (Printf.sprintf "a path in %s is not a string" key))
      paths
      (Ok [])
  | _ -> Error (Printf.sprintf "%s is not a list" key)
;;

let leftover_of_json =
  let open Result.Syntax in
  function
  | `Assoc fields ->
    let* left_volume = string_field "volume" fields in
    let* kind = leftover_kind_of_fields fields in
    let* origin_gone =
      later_field "origin_gone" ~absent:false ~of_json:(bool_of_json "origin_gone") fields
    in
    Ok { left_volume; kind; origin_gone }
  | _ -> Error "a leftover is not an object"
;;

let check_destination ~source ~copy =
  if String.equal source copy
  then Error "the source and destination of the copy are the same volume"
  else Ok ()
;;

let check_pending_copy ~(used : used option) ~copying_to =
  match used, copying_to with
  | Some { volume; _ }, Some copy -> check_destination ~source:volume ~copy
  | None, Some _ -> Error "the pending copy has no source"
  | (None | Some _), None -> Ok ()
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
    let* () = check_pending_copy ~used ~copying_to in
    let* copy_while_working =
      later_field "copy_while_working" ~absent:false
        ~of_json:(bool_of_json "copy_while_working") fields
    in
    let* leaving = later_field "leaving" ~absent:None ~of_json:leaving_of_json fields in
    let* chosen = later_field "chosen" ~absent:None ~of_json:chosen_of_json fields in
    let* shared_with =
      later_field "shared_with" ~absent:[] ~of_json:(paths_of_json "shared_with") fields
    in
    let* earlier_paths =
      later_field "earlier_paths" ~absent:[] ~of_json:(paths_of_json "earlier_paths") fields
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
    Ok
      { workspace
      ; earlier_paths
      ; used
      ; copying_to
      ; copy_while_working
      ; chosen
      ; shared_with
      ; leaving
      ; removal
      ; leftovers
      }
  | _ -> Error "the record is not an object"
;;

(* ── Which folder a record is of ───────────────────────────────── *)

type at_path =
  | No_folder
  | This_folder
  | Another_folder
  | Not_known of string

let at_path ~base_path path =
  let here = workspace_of ~base_path in
  let not_known path error =
    Not_known (Printf.sprintf "%s: %s" path (Unix.error_message error))
  in
  if String.equal path here
  then This_folder
  else
    match Unix.stat path with
    | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> No_folder
    | exception Unix.Unix_error (error, _, _) -> not_known path error
    | there when there.Unix.st_kind <> Unix.S_DIR -> No_folder
    | there ->
      (match Unix.stat here with
       | exception Unix.Unix_error (error, _, _) -> not_known here error
       | here ->
         if there.Unix.st_dev = here.Unix.st_dev && there.Unix.st_ino = here.Unix.st_ino
         then This_folder
         else Another_folder)
;;

(* A moved folder left nothing at the recorded path, or left a link to
   itself there. Another folder standing there means this one is a copy. *)
let of_this_folder ~base_path = function
  | None -> None
  | Some record ->
    (match at_path ~base_path record.workspace with
     | Another_folder -> None
     | No_folder | This_folder | Not_known _ -> Some record)
;;

(* [record] is of this folder, which may have been elsewhere when it was written. *)
let earlier_paths_of ~base_path = function
  | None -> []
  | Some { workspace; earlier_paths; _ } ->
    let here = workspace_of ~base_path in
    List.filter
      (fun path -> not (String.equal path here))
      (List.sort_uniq String.compare (workspace :: earlier_paths))
;;

let path_of_volume ~base_path record ~volume =
  let module Names = Keeper_sandbox_microvm_work_volume in
  Option.bind (Names.volume_workspace_hash volume) (fun hash ->
    List.find_opt
      (fun path -> String.equal hash (Names.base_path_volume_hash ~base_path:path))
      (workspace_of ~base_path :: earlier_paths_of ~base_path (of_this_folder ~base_path record)))
;;

(* ── What another version wrote ────────────────────────────────── *)

let without volume = List.filter (fun row -> not (String.equal row.left_volume volume))

let with_leftover leftovers ~volume ~kind =
  without volume leftovers @ [ { left_volume = volume; kind; origin_gone = false } ]
;;

let names record ~volume =
  match record with
  | None -> false
  | Some { used; copying_to; leftovers; _ } ->
    Option.fold ~none:false ~some:(fun used -> String.equal used.volume volume) used
    || Option.fold ~none:false ~some:(String.equal volume) copying_to
    || List.exists (fun row -> String.equal row.left_volume volume) leftovers
;;

let require_listed_work_volumes ~base_path ~keeper_name ~listed record =
  let unaccounted volume =
    Keeper_sandbox_microvm_work_volume.is_recorded_only_work_volume_name
      ~base_path ~keeper_name volume
    && not (names record ~volume)
  in
  match List.find_opt unaccounted listed with
  | None -> Ok ()
  | Some volume ->
    Error
      (Printf.sprintf
         "volume %s has no entry in %s. Check the Keeper's volume record before using or removing its work volumes"
         volume (path ~base_path ~keeper_name))
;;

(* The first version drops later fields when it writes. It never touches
   the preservation file. *)
let written_by_first_version = function
  | `Assoc fields ->
    (match String_assoc.find "copying_to" fields with
     | Missing -> true
     | One _ | Duplicate -> false)
  | _ -> false
;;

(* [kept] is what this version wrote last, [written] what the first version made
   of it since. While the Keeper is the same one, it goes back to the volume it
   had here. After another one was made, [written] holds, and what [kept] knows
   of goes on the list of leftovers. A volume of the older name does not: who
   uses it is kept on the volume. *)
let after_first_version ~legacy_work ~kept written =
  let used_row = function
    | Some { volume; _ } when not (String.equal volume legacy_work) ->
      [ { left_volume = volume; kind = Superseded; origin_gone = false } ]
    | Some _ | None -> []
  in
  let adding record rows =
    List.fold_left
      (fun record row ->
         if names (Some record) ~volume:row.left_volume
         then record
         else { record with leftovers = record.leftovers @ [ row ] })
      record rows
  in
  let same_keeper =
    match kept.used, written.used with
    | Some kept, Some written ->
      String.equal kept.keeper_created_at written.keeper_created_at
    | Some _, None | None, (Some _ | None) -> false
  in
  if same_keeper
  then
    adding { kept with removal = written.removal } (written.leftovers @ used_row written.used)
  else (
    let copying =
      Option.to_list
        (Option.map
           (fun volume -> { left_volume = volume; kind = Partial_copy; origin_gone = false })
           kept.copying_to)
    in
    (* It writes a partial copy back as one that was used. *)
    let is_partial volume =
      List.exists
        (fun row ->
           String.equal row.left_volume volume
           &&
           match row.kind with
           | Partial_copy -> true
           | Superseded | Removed_keeper_legacy -> false)
        kept.leftovers
    in
    let leftovers =
      List.map
        (fun row -> if is_partial row.left_volume then { row with kind = Partial_copy } else row)
        written.leftovers
    in
    let earlier_paths =
      List.filter
        (fun path -> not (String.equal path written.workspace))
        (List.sort_uniq String.compare
           ((kept.workspace :: kept.earlier_paths) @ written.earlier_paths))
    in
    adding { written with leftovers; earlier_paths }
      (kept.leftovers @ used_row kept.used @ copying))
;;

let read_file path =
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
        | Ok record -> Ok (Some (record, written_by_first_version json))
        | Error detail -> unreadable detail))
;;

let load_with_primary_volume ~base_path ~keeper_name =
  let open Result.Syntax in
  let primary = path ~base_path ~keeper_name in
  let* written = read_file primary in
  match written with
  | None ->
    (* [store] publishes the primary last and removes it last. A lone
       preservation file can be a pending write or a lost primary. It cannot
       authorize using the default volume, or a new removal mark over it. *)
    let absent file =
      match Unix.lstat file with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
      | exception Unix.Unix_error (error, _, _) ->
        Error (Printf.sprintf "microvm_volume_record_unreadable: %s: %s" file
                 (Unix.error_message error))
      | _ ->
        Error
          (Printf.sprintf
             "microvm_volume_record_unreadable: %s was absent at open but %s exists. Check both records before continuing"
             primary file)
    in
    let* () = absent (kept_path ~base_path ~keeper_name) in
    let+ () = absent primary in
    None, None
  | Some (written, first_version) ->
    let primary_volume = Option.map (fun used -> used.volume) written.used in
    if not first_version
    then Ok (Some written, primary_volume)
    else (
      let* kept = read_file (kept_path ~base_path ~keeper_name) in
      (* A folder that was copied brought the other one's [kept] along. *)
      match of_this_folder ~base_path (Option.map fst kept) with
      | None -> Ok (Some written, primary_volume)
      | Some kept ->
        let+ legacy_work = Keeper_sandbox_microvm_work_volume.work_volume_name ~keeper_name in
        Some (after_first_version ~legacy_work ~kept written), primary_volume)
;;

let load ~base_path ~keeper_name =
  Result.map fst (load_with_primary_volume ~base_path ~keeper_name)
;;

let store ~base_path ~keeper_name record =
  let open Result.Syntax in
  let path = path ~base_path ~keeper_name in
  let kept_path = kept_path ~base_path ~keeper_name in
  let to_keep =
    match record with
    | None -> Ok None
    | Some { used; copying_to; removal; leftovers; _ } ->
      (* Validate before either file can be replaced or unlinked. *)
      let+ () = check_pending_copy ~used ~copying_to in
      (match removal, used, leftovers with
       | Settled, None, [] -> None
       | Settled, Some _, _ | Settled, None, _ :: _ | Unfinished, _, _ -> record)
  in
  let remove path =
    Keeper_fs.remove_file_durable path
    |> Result.map_error Keeper_fs.durable_remove_error_to_string
  in
  let save path record =
    Keeper_fs.save_json_durable_atomic path (to_json record)
    |> Result.map_error Keeper_fs.durable_write_error_to_string
  in
  (* The record itself goes last: until it is written, the one before holds. *)
  (let* record = to_keep in
   match record with
   | None ->
     let* () = remove kept_path in
     remove path
   | Some record ->
     let* () = save kept_path record in
     save path record)
  |> Result.map_error (fun detail ->
    Printf.sprintf "microvm_volume_record_not_written: %s: %s" path detail)
;;

(* ── What a record says about this workspace ───────────────────── *)

let left_by_removed_keeper record ~volume =
  match record with
  | None -> false
  | Some { leftovers; _ } ->
    List.exists
      (fun { left_volume; kind; _ } ->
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

let last_in_use ~base_path record =
  match of_this_folder ~base_path record with
  | Some { used = Some { state = In_use; volume; _ }; _ } -> Some volume
  | Some { used = Some { state = Making; _ } | None; _ } | None -> None
;;

let recorded_numbered ~base_path ~keeper_name = function
  | Some { used = Some { volume; _ }; _ }
    when Keeper_sandbox_microvm_work_volume.is_recorded_only_work_volume_name
           ~base_path ~keeper_name volume -> Some volume
  | Some _ | None -> None
;;

let partial_copies = function
  | None -> []
  | Some { copying_to; leftovers; _ } ->
    let left =
      List.filter_map
        (fun { left_volume; kind; _ } ->
           match kind with
           | Partial_copy -> Some left_volume
           | Superseded | Removed_keeper_legacy -> None)
        leftovers
    in
    List.sort_uniq String.compare (Option.to_list copying_to @ left)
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
  let leaving =
    match record with
    | Some { leaving = Some { old_volume; _ } as leaving; _ }
      when not (String.equal old_volume volume) -> leaving
    | Some { leaving = Some _ | None; _ } | None -> None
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
  ; earlier_paths = earlier_paths_of ~base_path record
  ; used = Some { volume; keeper_created_at = created_at; state = In_use }
  ; copying_to = None
  ; copy_while_working = false
  ; chosen
  ; shared_with
  ; leaving
  ; removal = Settled
  ; leftovers = without volume leftovers
  }
;;

let copying ~base_path ~created_at ~source ~copy ~given_up ~at record =
  let open Result.Syntax in
  let* () = check_destination ~source ~copy in
  let chosen = Some { answer = Copy; at } in
  let used = { volume = source; keeper_created_at = created_at; state = In_use } in
  match of_this_folder ~base_path record with
  | None ->
    Ok
      { workspace = workspace_of ~base_path
      ; earlier_paths = []
      ; used = Some used
      ; copying_to = Some copy
      ; copy_while_working = false
      ; chosen
      ; shared_with = []
      ; leaving = None
      ; removal = Settled
      ; leftovers = []
      }
  (* A removal that stopped before this Keeper was gone is not one of another
     Keeper. *)
  | Some { removal = Unfinished; used; _ }
    when not
           (Option.fold ~none:false
              ~some:(fun used -> String.equal used.keeper_created_at created_at)
              used) -> Error "the removal of a Keeper of this name is not finished"
  | Some { used = Some { volume; _ }; _ } when not (String.equal volume source) ->
    Error (Printf.sprintf "its record names volume %s, not %s" volume source)
  | Some ({ used = recorded; removal = Settled | Unfinished; _ } as record) ->
    let leftovers =
      if given_up then with_partial_copy record.leftovers record else record.leftovers
    in
    Ok
      { record with
        used = Some (Option.value recorded ~default:used)
      ; removal = Settled
      ; copying_to = Some copy
      ; copy_while_working = false
      ; chosen
      ; leftovers = without copy leftovers
      }
;;

let copying_while_working record = { record with copy_while_working = true }

type stopped_copy =
  { copy : string
  ; working_on : string
  }

let stopped_while_working ~base_path ~created_at record =
  match of_this_folder ~base_path record with
  | Some
      { workspace
      ; used = Some { volume; keeper_created_at; state = In_use }
      ; copying_to = Some copy
      ; copy_while_working = true
      ; removal = Settled
      ; _
      }
    when String.equal workspace (workspace_of ~base_path)
         && String.equal keeper_created_at created_at -> Some { copy; working_on = volume }
  | Some
      { used = Some { state = In_use | Making; _ } | None
      ; removal = Settled | Unfinished
      ; _
      }
  | None -> None
;;

let copy_given_up =
  Option.map (fun record ->
    { record with
      copying_to = None
    ; copy_while_working = false
    ; leftovers = with_partial_copy record.leftovers record
    })
;;

let making ~base_path ~created_at ~volume ~legacy_work record =
  { (in_use ~base_path ~created_at ~volume ~legacy_work record) with
    used = Some { volume; keeper_created_at = created_at; state = Making }
  }
;;

(* From [source] to another volume because the operator answered so. *)
let chose ~source ~because ~legacy_work next =
  let next = { next with chosen = Some because } in
  (* Who uses a volume of the older name is kept on the volume. *)
  if String.equal source legacy_work
  then
    { next with
      leaving = Some { old_volume = legacy_work; because }
    ; leftovers = without legacy_work next.leftovers
    }
  else
    { next with leftovers = with_leftover next.leftovers ~volume:source ~kind:Superseded }
;;

let copied ~base_path ~created_at ~copy ~legacy_work ~at record =
  let next = in_use ~base_path ~created_at ~volume:copy ~legacy_work record in
  let because = { answer = Copy; at } in
  match record with
  | Some { used = Some { volume = source; _ }; _ } -> chose ~source ~because ~legacy_work next
  | Some { used = None; _ } | None -> { next with chosen = Some because }
;;

let starting_empty ~base_path ~created_at ~source ~volume ~legacy_work ~at record =
  let next = making ~base_path ~created_at ~volume ~legacy_work record in
  let because = { answer = Start_empty; at } in
  match source with
  | Some source -> chose ~source ~because ~legacy_work next
  | None -> { next with chosen = Some because }
;;

let staying ~base_path ~created_at ~volume ~shared_with ~legacy_work ~at record =
  let next = in_use ~base_path ~created_at ~volume ~legacy_work record in
  { next with
    chosen = Some { answer = Keep; at }
  ; shared_with = List.sort_uniq String.compare (shared_with @ next.shared_with)
  }
;;

let switching ~base_path ~created_at ~source ~volume ~legacy_work ~at record =
  in_use ~base_path ~created_at ~volume ~legacy_work record
  |> chose ~source ~because:{ answer = Keep; at } ~legacy_work
;;

let deleted ~volume =
  Option.map (fun record -> { record with leftovers = without volume record.leftovers })
;;

let mark_origin ~volume ~origin_gone =
  Option.map (fun record ->
    { record with
      leftovers =
        List.map
          (fun row ->
             if String.equal row.left_volume volume then { row with origin_gone } else row)
          record.leftovers
    })
;;

let origin_gone ~volume = mark_origin ~volume ~origin_gone:true
let origin_returned ~volume = mark_origin ~volume ~origin_gone:false

let origin_seen ~base_path record =
  match of_this_folder ~base_path record with
  | None -> record
  | Some ({ leftovers; _ } as here) ->
    let folder_there volume =
      match path_of_volume ~base_path record ~volume with
      | None -> false
      | Some path ->
        (match at_path ~base_path path with
         | Another_folder -> true
         | No_folder | This_folder | Not_known _ -> false)
    in
    Some
      { here with
        leftovers =
          List.map
            (fun row ->
               if row.origin_gone && folder_there row.left_volume
               then { row with origin_gone = false }
               else row)
            leftovers
      }
;;

let left ~volume =
  Option.map (fun record ->
    match record.leaving with
    | Some { old_volume; _ } when String.equal old_volume volume -> { record with leaving = None }
    | Some _ | None -> record)
;;

let removing ~base_path record =
  match of_this_folder ~base_path record with
  | Some record -> { record with removal = Unfinished }
  | None ->
    { workspace = workspace_of ~base_path
    ; earlier_paths = []
    ; used = None
    ; copying_to = None
    ; copy_while_working = false
    ; chosen = None
    ; shared_with = []
    ; leaving = None
    ; removal = Unfinished
    ; leftovers = []
    }
;;

let partial_copy_left ~base_path ~copy record =
  let record =
    match of_this_folder ~base_path record with
    | Some record -> record
    | None -> { (removing ~base_path None) with removal = Settled }
  in
  { record with leftovers = with_leftover record.leftovers ~volume:copy ~kind:Partial_copy }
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
       ; earlier_paths = earlier_paths_of ~base_path (Some record)
       ; used = None
       ; copying_to = None
       ; copy_while_working = false
       ; chosen = None
       ; shared_with = []
       ; leaving = None
       ; removal = Settled
       ; leftovers = (if legacy_known then with_legacy leftovers ~legacy_work else leftovers)
       })
    (of_this_folder ~base_path record)
;;

let read_for_change ~base_path ~keeper_name ~expected =
  let open Result.Syntax in
  let* before = load ~base_path ~keeper_name in
  match expected with
  | Some seen when seen <> before -> Error "the volume record changed after the choice"
  | Some _ | None -> Ok before
;;

let require_current ~base_path ~keeper_name ~expected =
  Result.map ignore (read_for_change ~base_path ~keeper_name ~expected:(Some expected))
;;

(* A long copy does not own the other leftovers. Keep their latest state,
   including a deletion or the operator's answer about a missing workspace.
   The owner, the answer authorizing this copy and both endpoints must match. *)
let current_copy ~base_path ~keeper_name ~expected =
  let open Result.Syntax in
  let* current = load ~base_path ~keeper_name in
  let changed = Error "the volume record changed during the copy" in
  match expected.used, expected.copying_to, current with
  | Some { volume = source; _ }, Some copy, Some current ->
    let relevant record =
      let involved row =
        String.equal row.left_volume source || String.equal row.left_volume copy
      in
      { record with leftovers = List.filter involved record.leftovers }
    in
    if relevant current = relevant expected then Ok current else changed
  | _ -> changed
;;

let update ~base_path ~keeper_name ?expected change =
  let open Result.Syntax in
  let* before = read_for_change ~base_path ~keeper_name ~expected in
  let after = change before in
  if after = before then Ok () else store ~base_path ~keeper_name after
;;

let note_in_use ~base_path ~keeper_name ~created_at ~volume =
  let open Result.Syntax in
  let* legacy_work = Keeper_sandbox_microvm_work_volume.work_volume_name ~keeper_name in
  update ~base_path ~keeper_name (fun record ->
    (* Booting the original is not evidence that the interrupted copy's
       question was saved. Only its acknowledgement retires that marker. *)
    match stopped_while_working ~base_path ~created_at record with
    | Some { working_on; _ } when String.equal working_on volume -> record
    | Some _ | None -> Some (in_use ~base_path ~created_at ~volume ~legacy_work record))
;;

let note_making ~base_path ~keeper_name ~created_at ~volume =
  let open Result.Syntax in
  let* legacy_work = Keeper_sandbox_microvm_work_volume.work_volume_name ~keeper_name in
  update ~base_path ~keeper_name (fun record ->
    Some (making ~base_path ~created_at ~volume ~legacy_work record))
;;

let note_keeper_removed ~base_path ~keeper_name =
  update ~base_path ~keeper_name (fun record -> Some (removing ~base_path record))
;;

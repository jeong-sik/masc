open Result.Syntax
module Name = Keeper_id.Keeper_name
module Uid = Keeper_id.Uid

type access = Read | Read_write
let access_name = function Read -> "read" | Read_write -> "read_write"

type grant = { keeper : Name.t; uid : Uid.t; access : access }
type folder =
  { name : string
  ; path : string
  ; device : int
  ; inode : int
  ; grants : grant list
  }
type error =
  | Invalid_name
  | Invalid_grants
  | Invalid_config
  | Registry_unavailable
  | Change_unconfirmed
  | Registration_changed
  | Keeper_changed
  | Folder_unavailable
  | Denied

let error_message = function
  | Invalid_name -> "Use a lowercase storage name with letters, digits, dots, underscores or hyphens."
  | Invalid_grants -> "Specify each Keeper and identity once."
  | Invalid_config -> "Invalid storage declaration. Check the folder and Keeper grants on the host."
  | Registry_unavailable -> "Cannot access the private storage registry. Check the workspace owner and permissions."
  | Change_unconfirmed -> "Storage may have changed. Check 'masc storage list' in this workspace before retrying."
  | Registration_changed -> "The registration changed. Refresh the folder before editing it."
  | Keeper_changed -> "Check the current Keeper identity. Revoke a previous Keeper's grant before assigning a replacement."
  | Folder_unavailable -> "Use a service-owned directory outside MASC state and configuration, without group or other write access. Register it again if it was replaced or remounted."
  | Denied -> "This Keeper does not have the requested storage access."
;;

let validate_name name =
  if Safe_identifier.is_portable_name name
     && String.equal name (String.lowercase_ascii name)
     && String.equal name (String.trim name)
  then Ok ()
  else Error Invalid_name
;;

let validate_grants grants =
  let distinct compare = List.length (List.sort_uniq compare grants) = List.length grants in
  if distinct (fun a b -> Name.compare a.keeper b.keeper)
     && distinct (fun a b -> Uid.compare a.uid b.uid)
  then Ok ()
  else Error Invalid_grants
;;

let render {path; device; inode; grants; name = _} =
  let grant {keeper; uid; access} =
    Otoml.TomlTable
      [ "keeper", TomlString (Name.to_string keeper)
      ; "uid", TomlString (Uid.to_string uid)
      ; "access", TomlString (access_name access)
      ]
  in
  Otoml.Printer.to_string
    (Otoml.TomlTable
       [ "path", TomlString path
       ; "device", TomlInteger device
       ; "inode", TomlInteger inode
       ; "grant", (match grants with
                   | [] -> TomlArray []
                   | _ :: _ -> TomlTableArray (List.map grant grants))
       ])
;;

let revision name contents =
  Agent_core_sha256.(to_hex (digest_string (name ^ "\000" ^ contents)))
;;

let keeper_revision keeper uid = revision (Name.to_string keeper) (Uid.to_string uid)

let parse ~name content =
  let checked value = Result.map_error (fun _ -> Invalid_config) value in
  let fields table expected =
    let* keys = checked (Otoml.list_table_keys_result table) in
    if List.sort String.compare keys = expected then Ok () else Error Invalid_config
  in
  let text t key = checked (Otoml.find_result t Otoml.get_string [key]) in
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest ->
        let* () = fields row ["access"; "keeper"; "uid"] in
        let* raw = text row "keeper" in
        let* keeper = checked (Name.of_string raw) in
        let* raw = text row "uid" in
        let* uid = checked (Uid.of_string raw) in
        let* mode = text row "access" in
        let* access = match mode with
          | "read" -> Ok Read
          | "read_write" -> Ok Read_write
          | _ -> Error Invalid_config
        in
        collect ({keeper; uid; access} :: acc) rest
  in
  let* t = checked (Otoml_strings.parse content) in
  let* () = fields t ["device"; "grant"; "inode"; "path"] in
  let* path = text t "path" in
  if Filename.is_relative path || String.contains path '\000' then Error Invalid_config else
  let* device = checked (Otoml.find_result t Otoml.get_integer ["device"]) in
  let* inode = checked (Otoml.find_result t Otoml.get_integer ["inode"]) in
  let* rows = checked (Otoml.find_result t (Otoml.get_array Otoml.get_value) ["grant"]) in
  let* grants = collect [] rows in
  let* () = validate_grants grants in
  Ok {name; path; device; inode; grants}
;;

let file registry name = Filename.concat registry (name ^ ".toml")
let owned_dir (stat : Unix.stats) =
  stat.st_kind = Unix.S_DIR && stat.st_uid = Unix.geteuid () && stat.st_perm land 0o022 = 0
;;

(* Match identities too, for volumes with case or Unicode aliases. *)
let rec contains (ancestor : Unix.stats) path =
  let here = Unix.stat path in
  let parent = Filename.dirname path in
  (here.st_dev = ancestor.st_dev && here.st_ino = ancestor.st_ino)
  || (not (String.equal path parent) && contains ancestor parent)
;;

let config_directory ~base_path =
  let path = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  match Unix.realpath path with
  | resolved -> Some (resolved, Unix.stat resolved)
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None
;;

let overlaps_config config path stat =
  match config with
  | Some (dir, identity) -> contains identity path || contains stat dir
  | None -> false
;;

(* This is the server's own directory, separate from both the Docker config
   mount and the Keeper exchange folders. Reads never provision it. *)
let with_registry ~base_path ~create ~absent run =
  Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
  try
    let root = Common.masc_dir_from_base_path ~base_path:(Unix.realpath base_path) in
    if not (owned_dir (Unix.lstat root)) then Error Registry_unavailable else
    let registry = Filename.concat root "storage" in
    if create then (
      match Unix.mkdir registry 0o700 with
      | () -> Keeper_fs_durable_directory.fsync_directory root
      | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    let config = config_directory ~base_path in
    match Unix.lstat registry with
    | stat when owned_dir stat && stat.st_perm land 0o077 = 0
                && not (overlaps_config config registry stat) -> run ~root ~registry ~config
    | _ -> Error Registry_unavailable
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> absent
  with Unix.Unix_error _ | Sys_error _ -> Error Registry_unavailable
;;

let load ?(missing = Denied) ~root ~registry name =
  let* () = validate_name name in
  match Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ())
          ~single_link:true ~ownership_root:root (file registry name) with
  | Ok (Some record) ->
      let* folder = parse ~name record.content in
      Ok (folder, record.content)
  | Ok None -> Error missing
  | Error _ -> Error Registry_unavailable
;;

let check_directory ~root ~config ~device ~inode path =
  try
    let stat = Unix.lstat path in
    if owned_dir stat && String.equal (Unix.realpath path) path
       && stat.st_dev = device && stat.st_ino = inode
       && not (contains (Unix.stat root) path || contains stat root || overlaps_config config path stat)
    then Ok stat
    else Error Folder_unavailable
  with Unix.Unix_error _ -> Error Folder_unavailable
;;

(* A trailing separator makes lstat follow a final symlink. Remove it and
   trailing "." components before observing the directory the user selected.
   Leave ancestors such as macOS /var to realpath. *)
let rec selected_path path =
  let leaf = Filename.basename path and parent = Filename.dirname path in
  if String.equal leaf Filename.current_dir_name && not (String.equal parent path)
  then selected_path parent
  else Filename.concat parent leaf
;;

(* Lock a stable sidecar. Atomic replacement changes the declaration's
   inode, so locking that inode would let a second writer through. *)
let with_writer registry f =
  let lock_path = Filename.concat registry ".registrations.lock" in
  let* () = match Unix.lstat lock_path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
    | stat when stat.st_kind = Unix.S_REG && stat.st_uid = Unix.geteuid () && stat.st_nlink = 1 -> Ok ()
    | _ -> Error Registry_unavailable
  in
  match File_lock_eio.with_durable_lock_observed ~lock_path f with
  | Lock_not_acquired _ -> Error Registry_unavailable
  | Body_completed { value; release_error = None } -> value
  | Body_completed { value = Error reason; release_error = Some _ } -> Error reason
  | Body_completed { value = Ok (); release_error = Some _ } -> Error Change_unconfirmed
;;

let save ~root ~registry (folder : folder) =
  let name = folder.name in
  let* () = validate_grants folder.grants in
  (* The revision hashes the exact bytes read under the registry lock.
     Stamp each publication, including a re-registration of the same path
     or a return to the old grants. The stamp is not a permission field. *)
  let data = "# write " ^ Random_id.uuid_v7 () ^ "\n" ^ render folder in
  let* parsed = parse ~name data in
  if parsed <> folder then Error Invalid_config else
  match Fs_compat.save_file_atomic_strict_staged (file registry name) data with
  | Error { stage = Before_rename; _ } -> Error Registry_unavailable
  | Error { stage = After_rename; _ } -> Error Change_unconfirmed
  | Ok () ->
      (match load ~root ~registry name with
       | Ok (_, saved) when String.equal saved data -> Ok ()
       | Ok _ | Error _ -> Error Change_unconfirmed)
;;

let set ~base_path ~name ~path ~grants =
  let* () = validate_name name in
  with_registry ~base_path ~create:true ~absent:(Error Registry_unavailable) @@ fun ~root ~registry ~config ->
  with_writer registry @@ fun () ->
  let* path, device, inode =
    try
      let observed = Unix.lstat (selected_path path) in
      if not (owned_dir observed) then Error Folder_unavailable
      else Ok (Unix.realpath path, observed.st_dev, observed.st_ino)
    with Unix.Unix_error _ -> Error Folder_unavailable
  in
  let* _ = check_directory ~root ~config ~device ~inode path in
  save ~root ~registry { name; path; device; inode; grants }
;;

let remove ~base_path ~name =
  let* () = validate_name name in
  with_registry ~base_path ~create:false ~absent:(Ok ()) @@ fun ~root:_ ~registry ~config:_ ->
  with_writer registry @@ fun () ->
  (try Unix.unlink (file registry name) with Unix.Unix_error (Unix.ENOENT, _, _) -> ());
  try Keeper_fs_durable_directory.fsync_directory registry; Ok ()
  with Unix.Unix_error _ -> Error Change_unconfirmed
;;

let map_folders ~base_path project =
  with_registry ~base_path ~create:false ~absent:(Ok []) @@ fun ~root ~registry ~config ->
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | leaf :: rest ->
        (match Filename.chop_suffix_opt ~suffix:".toml" leaf with
         | None -> collect acc rest
         | Some name ->
             let* folder, data = load ~root ~registry name in
             collect (project ~root ~config ~data folder :: acc) rest)
  in
  let* names = Fs_compat.read_owned_directory ~owner_uid:(Unix.geteuid ()) ~ownership_root:root registry
               |> Result.map_error (fun _ -> Registry_unavailable) in
  collect [] (List.sort String.compare names)
;;

let list ~base_path = map_folders ~base_path (fun ~root:_ ~config:_ ~data:_ folder -> folder)

let access_for ~keeper ~uid folder =
  List.find_map (fun (grant : grant) ->
    if String.equal keeper (Name.to_string grant.keeper) && Option.equal Uid.equal uid (Some grant.uid)
    then Some grant.access else None) folder.grants
;;

let visible ~base_path ~keeper ~uid =
  let* folders = list ~base_path in
  Ok (List.filter_map (fun folder ->
    Option.map (fun access -> folder.name, access) (access_for ~keeper ~uid folder)) folders)
;;

type binding = { directory : string; registry : string; stat : Unix.stats; access : access }

let resolve ~base_path ~keeper ~uid ~name =
  let* () = validate_name name in
  with_registry ~base_path ~create:false ~absent:(Error Denied) @@ fun ~root ~registry ~config ->
  let* folder, _ = load ~root ~registry name in
  let* access = access_for ~keeper ~uid folder |> Option.to_result ~none:Denied in
  let* stat = check_directory ~root ~config ~device:folder.device ~inode:folder.inode folder.path in
  Ok {directory = folder.path; registry; stat; access}
;;

let read_uid ~base_path ~eligible keeper =
  let keeper_name = Name.to_string keeper in
  let ownership_root = Common.masc_dir_from_base_path ~base_path in
  let metadata =
    Filename.concat (Common.keepers_runtime_dir_of_base ~base_path)
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name Keeper_runtime_root_entry.Metadata)
  in
  match Keeper_meta_store.read_meta_file_path_read_only ~ownership_root metadata with
  | Ok (Some meta) when String.equal meta.name keeper_name && eligible meta -> meta.keeper_id
  | Ok (Some _ | None) | Error _ -> None
;;

let current_uid ~base_path = read_uid ~base_path ~eligible:(Fun.const true)

(* Dashboard writes run in the server, which has the Keeper admissions and
   tool gate. The standalone CLI has no running server's account state. *)
let assignable_uid ~base_path =
  let eligible (meta : Keeper_meta_contract.keeper_meta) =
    match Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path meta.name with
    | Error _ -> false
    | Ok profile ->
        let denied = Keeper_tool_deny.matches ~lane_addon:false
            ~name:Keeper_runtime_schemas_toml.peer_artifact.name in
        not (List.exists denied profile.tool_deny)
        && (match Keeper_meta_contract.effective_meta_of_profile_defaults profile meta with
            | Ok effective -> Keeper_meta_contract.effective_masc_tools_enabled effective
            | Error _ -> false)
  in
  read_uid ~base_path ~eligible
;;

let candidates ~base_path ~reads_keeper =
  Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
  let* names = Keeper_meta_store.persisted_keeper_names_in_base_path_read_only_result ~base_path
    |> Result.map_error (fun _ -> Registry_unavailable) in
  Ok (List.filter_map (fun raw ->
    match Name.of_string raw with
    | Ok keeper when reads_keeper raw ->
        Option.map (fun uid -> keeper, keeper_revision keeper uid) (assignable_uid ~base_path keeper)
    | Ok _ | Error _ -> None) names)
;;

type change =
  | Grant of { access : access; keeper_revision : string }
  | Revoke

let change_grant ~base_path ~name ~expected_revision ~reads_keeper ~keeper change =
  let* () = validate_name name in
  with_registry ~base_path ~create:false ~absent:(Error Registration_changed)
  @@ fun ~root ~registry ~config ->
  with_writer registry @@ fun () ->
  let* folder, data = load ~missing:Registration_changed ~root ~registry name in
  if not (String.equal (revision name data) expected_revision)
  then Error Registration_changed
  else
    let target g = Name.equal g.keeper keeper in
    let previous = List.find_opt target folder.grants in
    let* grants = match change with
      | Revoke ->
          if Option.is_none previous then Error Registration_changed
          else Ok (List.filter (fun g -> not (target g)) folder.grants)
      | Grant {access; keeper_revision = expected} ->
          let* () = if reads_keeper (Name.to_string keeper) then Ok () else Error Denied in
          let* uid = assignable_uid ~base_path keeper |> Option.to_result ~none:Keeper_changed in
          if not (String.equal (keeper_revision keeper uid) expected)
             || Option.exists (fun g -> not (Uid.equal g.uid uid)) previous
          then Error Keeper_changed
          else
            let* _ = check_directory ~root ~config ~device:folder.device ~inode:folder.inode folder.path in
            let next = {keeper; uid; access} in
            Ok (match previous with
              | None -> folder.grants @ [next]
              | Some _ -> List.map (fun g -> if target g then next else g) folder.grants)
    in
    save ~root ~registry {folder with grants}
;;

type identity = Current | Replaced | Unverified

type inspection =
  { name : string
  ; path : string
  ; revision : string
  ; directory_verified : bool
  ; checked_grants : (grant * identity) list
  }

let inspect ~base_path ~reads_keeper =
  (* One metadata read per Keeper, even when several folders name it. *)
  let identities = Hashtbl.create 8 in
  let lookup keeper =
    let name = Name.to_string keeper in
    match Hashtbl.find_opt identities name with
    | Some cached -> cached
    | None ->
        let uid = if reads_keeper name then current_uid ~base_path keeper else None in
        Hashtbl.add identities name uid;
        uid
  in
  let check grant =
    let identity = match lookup grant.keeper with
      | Some uid -> if Uid.equal grant.uid uid then Current else Replaced
      | None -> Unverified
    in
    grant, identity
  in
  map_folders ~base_path @@ fun ~root ~config ~data folder ->
  let directory_verified =
    Result.is_ok (check_directory ~root ~config ~device:folder.device ~inode:folder.inode folder.path)
  in
  { name = folder.name; path = folder.path; revision = revision folder.name data; directory_verified
  ; checked_grants = List.map check folder.grants }
;;

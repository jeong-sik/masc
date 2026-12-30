open Result.Syntax
module Name = Keeper_id.Keeper_name
module Uid = Keeper_id.Uid
module Directory_descriptor = Fs_compat_internal.Directory_descriptor

type access = Read | Read_write
let access_name = function Read -> "read" | Read_write -> "read_write"

type 'keeper granted = { keeper : 'keeper; uid : Uid.t; access : access }
type grant = Name.t granted
type lane = { installation_id : string; worker_revision : Agent_core_sha256.t }
type lane_grant = { lane : lane; permission : access }
type s3_target =
  { config : S3_sigv4.endpoint_config
  ; access_key_hint : string
  }

type volume =
  | Volume_uuid of Uuidm.t
  | Device_number of int

type backend =
  | Local_backend of { volume : volume; inode : int }
  | S3_backend of s3_target

type folder =
  { name : string
  ; path : string
  ; backend : backend
  ; grants : grant list
  ; refused_grants : string granted list
  ; lane_grants : lane_grant list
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
  | Invalid_grants -> "Specify each Keeper identity and Lane installation once."
  | Invalid_config -> "Invalid storage declaration. Check the folder and grants on the host."
  | Registry_unavailable -> "Cannot access the private storage registry. Check the workspace owner and permissions."
  | Change_unconfirmed -> "Storage may have changed. Check 'masc storage list' in this workspace before retrying."
  | Registration_changed -> "The registration changed. Refresh the folder before editing it."
  | Keeper_changed -> "Check the current Keeper identity. Revoke a previous Keeper's grant before assigning a replacement."
  | Folder_unavailable -> "Use a service-owned directory outside MASC state and configuration, without group or other write access. Register it again if it was replaced or remounted."
  | Denied -> "The requested folder access has not been granted."
;;

let validate_name name =
  if Safe_identifier.is_portable_name name
     && String.equal name (String.lowercase_ascii name)
     && String.equal name (String.trim name)
  then Ok ()
  else Error Invalid_name
;;

let validate_grants grants lane_grants =
  let distinct compare = List.length (List.sort_uniq compare grants) = List.length grants in
  let installations = List.map (fun g -> g.lane.installation_id) lane_grants in
  let valid {lane; _} =
    String.trim lane.installation_id <> ""
    && String.is_valid_utf_8 lane.installation_id
    && String.for_all (fun c -> Char.code c >= 32 && c <> '\127') lane.installation_id
  in
  if distinct (fun a b -> Name.compare a.keeper b.keeper)
     && distinct (fun a b -> Uid.compare a.uid b.uid)
     && List.for_all valid lane_grants
     && List.length (List.sort_uniq String.compare installations) = List.length installations
  then Ok ()
  else Error Invalid_grants
;;

let render {path; backend; grants; refused_grants; lane_grants; name = _} =
  let grant name_of {keeper; uid; access} =
    Otoml.TomlTable
      [ "keeper", TomlString (name_of keeper)
      ; "uid", TomlString (Uid.to_string uid)
      ; "access", TomlString (access_name access)
      ]
  in
  let lane_row {lane; permission} =
    Otoml.TomlTable
      [ "installation", TomlString lane.installation_id
      ; "revision", TomlString (Agent_core_sha256.to_hex lane.worker_revision)
      ; "access", TomlString (access_name permission)
      ]
  in
  let lanes = match lane_grants with
    | [] -> []
    | rows -> ["lane", Otoml.TomlTableArray (List.map lane_row rows)]
  in
  let grant_field =
    "grant", (match List.map (grant Name.to_string) grants
                    @ List.map (grant Fun.id) refused_grants with
              | [] -> Otoml.TomlArray []
              | _ :: _ as rows -> Otoml.TomlTableArray rows)
  in
  let fields : (string * Otoml.t) list =
    match backend with
    | Local_backend { volume; inode } ->
        [ "path", Otoml.TomlString path
        ; (match volume with
           | Volume_uuid uuid -> "volume", Otoml.TomlString (Uuidm.to_string uuid)
           | Device_number device -> "device", Otoml.TomlInteger device)
        ; "inode", Otoml.TomlInteger inode
        ; grant_field
        ]
    | S3_backend { config; access_key_hint } ->
        let prefix_field =
          match config.prefix with
          | None -> []
          | Some p -> [ "prefix", Otoml.TomlString p ]
        in
        let path_style =
          match config.addressing with
          | S3_sigv4.Path_style -> true
          | S3_sigv4.Virtual_hosted -> false
        in
        [ "backend", Otoml.TomlString "s3"
        ; "provider", Otoml.TomlString (S3_sigv4.provider_to_string config.provider)
        ; "endpoint", Otoml.TomlString config.endpoint
        ; "region", Otoml.TomlString config.region
        ; "bucket", Otoml.TomlString config.bucket
        ; "path_style", Otoml.TomlBoolean path_style
        ; "access_key_hint", Otoml.TomlString access_key_hint
        ]
        @ prefix_field
        @ [ grant_field ]
  in
  Otoml.Printer.to_string (Otoml.TomlTable (fields @ lanes))
;;

let revision name contents =
  Agent_core_sha256.digest_string (name ^ "\000" ^ contents)
;;

let keeper_revision keeper uid = revision (Name.to_string keeper) (Uid.to_string uid)

let valid_hint raw =
  let len = String.length raw in
  len >= 4 && len <= 8
  && String.starts_with ~prefix:"****" raw
  && String.for_all (fun c -> let code = Char.code c in code >= 33 && code <= 126) raw
;;

let parse ~name content =
  let checked value = Result.map_error (fun _ -> Invalid_config) value in
  let fields table expected =
    let* keys = checked (Otoml.list_table_keys_result table) in
    if List.sort String.compare keys = expected then Ok () else Error Invalid_config
  in
  let text t key = checked (Otoml.find_result t Otoml.get_string [key]) in
  let read_grant row access =
    let* () = fields row ["access"; "keeper"; "uid"] in
    let* stored = text row "keeper" in
    let* raw = text row "uid" in
    let* uid = checked (Uid.of_string raw) in
    (* No Keeper can have a name the rule refuses, so such a row lets nobody
       in. It must not take the folder from the Keepers of the other rows. *)
    Ok (match Name.of_string stored with
      | Ok keeper -> Either.Left {keeper; uid; access}
      | Error (_ : string) -> Either.Right {keeper = stored; uid; access})
  in
  let read_lane row permission =
    let* () = fields row ["access"; "installation"; "revision"] in
    let* installation_id = text row "installation" in
    let* raw = text row "revision" in
    let* worker_revision =
      Agent_core_sha256.of_hex raw
      |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> Invalid_grants)
    in
    Ok {lane = {installation_id; worker_revision}; permission}
  in
  let rec collect read acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest ->
        let* mode = text row "access" in
        let* access = match mode with
          | "read" -> Ok Read
          | "read_write" -> Ok Read_write
          | _ -> Error Invalid_config
        in
        let* grant = read row access in
        collect read (grant :: acc) rest
  in
  let* t = checked (Otoml_strings.parse content) in
  let* keys = checked (Otoml.list_table_keys_result t) in
  let has_lanes = List.mem "lane" keys in
  let rows key = checked (Otoml.find_result t (Otoml.get_array Otoml.get_value) [key]) in
  let read_grants () =
    let* stored = rows "grant" in
    let* read = collect read_grant [] stored in
    Ok (List.partition_map Fun.id read)
  in
  if List.mem "backend" keys then (
    let* backend_tag = text t "backend" in
    if not (String.equal backend_tag "s3") then Error Invalid_config
    else
      let has_prefix = List.mem "prefix" keys in
      let expected =
        List.sort String.compare
          ([ "access_key_hint"; "backend"; "bucket"; "endpoint"
           ; "grant"; "path_style"; "provider"; "region" ]
           @ (if has_prefix then [ "prefix" ] else [])
           @ (if has_lanes then [ "lane" ] else []))
      in
      let* () = fields t expected in
      let* provider_raw = text t "provider" in
      let* provider =
        S3_sigv4.provider_of_string provider_raw
        |> Option.to_result ~none:Invalid_config
      in
      let* endpoint = text t "endpoint" in
      let* region = text t "region" in
      let* bucket = text t "bucket" in
      let* path_style = checked (Otoml.find_result t Otoml.get_boolean ["path_style"]) in
      let* prefix =
        if has_prefix then
          let* p = text t "prefix" in
          if p = "" then Error Invalid_config else Ok (Some p)
        else Ok None
      in
      let* access_key_hint = text t "access_key_hint" in
      if not (valid_hint access_key_hint) then Error Invalid_config
      else
        let addressing =
          if path_style then S3_sigv4.Path_style else S3_sigv4.Virtual_hosted
        in
        let* config =
          S3_sigv4.validate_config ~provider ~endpoint ~region ~bucket ?prefix ~addressing ()
          |> Result.map_error (fun _ -> Invalid_config)
        in
        let* grants, refused_grants = read_grants () in
        let* lane_grants =
          if has_lanes then Result.bind (rows "lane") (collect read_lane []) else Ok []
        in
        let* () = validate_grants grants lane_grants in
        Ok
          { name
          ; path = S3_sigv4.display_uri config
          ; backend = S3_backend { config; access_key_hint }
          ; grants
          ; refused_grants
          ; lane_grants
          })
  else (
    let* volume_key, volume =
      if List.mem "volume" keys then
        let* raw = text t "volume" in
        let* uuid = Uuidm.of_string raw |> Option.to_result ~none:Invalid_config in
        Ok ("volume", Volume_uuid uuid)
      else
        let* device = checked (Otoml.find_result t Otoml.get_integer ["device"]) in
        Ok ("device", Device_number device)
    in
    let* () =
      fields t
        (List.sort String.compare
           ([ volume_key; "grant"; "inode"; "path" ] @ if has_lanes then [ "lane" ] else []))
    in
    let* path = text t "path" in
    if Filename.is_relative path || String.contains path '\000' then Error Invalid_config else
    let* inode = checked (Otoml.find_result t Otoml.get_integer ["inode"]) in
    let* grants, refused_grants = read_grants () in
    let* lane_grants =
      if has_lanes then Result.bind (rows "lane") (collect read_lane []) else Ok []
    in
    let* () = validate_grants grants lane_grants in
    Ok
      { name
      ; path
      ; backend = Local_backend { volume; inode }
      ; grants
      ; refused_grants
      ; lane_grants
      })
;;

let file registry name = Filename.concat registry (name ^ ".toml")
let credentials_dir registry = Filename.concat registry ".credentials"
let credentials_file registry name = Filename.concat (credentials_dir registry) (name ^ ".toml")

(* Never quote offending TOML lines when decoding credentials, since they hold
   secret access keys. *)
let parse_credentials content =
  let checked value = Result.map_error (fun _ -> Invalid_config) value in
  let* t = checked (Otoml_strings.parse content) in
  let* keys = checked (Otoml.list_table_keys_result t) in
  if List.sort String.compare keys <> [ "access_key_id"; "secret_access_key" ]
  then Error Invalid_config
  else
    let* access_key_id = checked (Otoml.find_result t Otoml.get_string [ "access_key_id" ]) in
    let* secret_access_key = checked (Otoml.find_result t Otoml.get_string [ "secret_access_key" ]) in
    S3_sigv4.validate_credentials ~access_key_id ~secret_access_key
    |> Result.map_error (fun _ -> Invalid_config)
;;

let render_credentials (creds : S3_sigv4.credentials) =
  Otoml.Printer.to_string
    (Otoml.TomlTable
       [ "access_key_id", Otoml.TomlString creds.access_key_id
       ; "secret_access_key", Otoml.TomlString creds.secret_access_key
       ])
;;

let load_credentials ~root ~registry ~name ~expected_hint =
  let cred_dir = credentials_dir registry in
  match Unix.lstat cred_dir with
  | exception Unix.Unix_error _ -> Error Folder_unavailable
  | dir_st when not (dir_st.st_kind = Unix.S_DIR
                     && dir_st.st_uid = Unix.geteuid ()
                     && dir_st.st_perm land 0o077 = 0) ->
      Error Folder_unavailable
  | (_ : Unix.stats) ->
      (match Fs_compat.load_owned_regular_file_with_snapshot
               ~owner_uid:(Unix.geteuid ()) ~single_link:true ~ownership_root:root
               (credentials_file registry name) with
       | Ok (Some record) when record.snapshot.permissions land 0o077 = 0 ->
           (match parse_credentials record.content with
            | Ok creds
              when String.equal (S3_sigv4.access_key_hint creds.access_key_id) expected_hint ->
                Ok creds
            | Ok _ | Error _ -> Error Folder_unavailable)
       | Ok (Some _ | None) | Error _ -> Error Folder_unavailable)
;;

let save_credentials ~root ~registry ~name (creds : S3_sigv4.credentials) =
  let cred_dir = credentials_dir registry in
  let ensure_dir =
    try
      (match Unix.mkdir cred_dir 0o700 with
       | () -> Directory_fsync.run registry
       | exception Unix.Unix_error (Unix.EEXIST, _, _) -> ());
      let st = Unix.lstat cred_dir in
      if st.st_kind = Unix.S_DIR && st.st_uid = Unix.geteuid () && st.st_perm land 0o077 = 0
      then Ok ()
      else Error Registry_unavailable
    with Unix.Unix_error _ -> Error Registry_unavailable
  in
  let* () = ensure_dir in
  let content = render_credentials creds in
  let path = credentials_file registry name in
  match
    Fs_compat.write_file_atomic_strict_staged_blocking path ~write:(fun oc ->
      Unix.fchmod (Unix.descr_of_out_channel oc) 0o600;
      output_string oc content;
      flush oc)
  with
  | Error { stage = Before_rename; _ } -> Error Registry_unavailable
  | Error { stage = After_rename; _ } -> Error Change_unconfirmed
  | Ok () ->
      let expected_hint = S3_sigv4.access_key_hint creds.access_key_id in
      (match load_credentials ~root ~registry ~name ~expected_hint with
       | Ok saved when saved = creds -> Ok ()
       | Ok _ | Error _ -> Error Change_unconfirmed)
;;

let remove_credentials_best_effort ~registry name =
  let cred_dir = credentials_dir registry in
  let cred_path = credentials_file registry name in
  try
    let dir_st = Unix.lstat cred_dir in
    if dir_st.st_kind = Unix.S_DIR
       && dir_st.st_uid = Unix.geteuid ()
       && dir_st.st_perm land 0o077 = 0
    then (
      (match Unix.lstat cred_path with
       | file_st when file_st.st_kind = Unix.S_REG && file_st.st_uid = Unix.geteuid () ->
           Unix.unlink cred_path
       | _ -> ()
       | exception Unix.Unix_error _ -> ());
      Directory_fsync.run cred_dir)
  with Unix.Unix_error _ -> ()
;;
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

let registry_dirname = Masc_entry.(name Storage)

(* This is the server's own directory, separate from both the configuration
   folder and the Keeper exchange folders. Reads never provision it. *)
let with_registry ~base_path ~create ~absent run =
  Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
  try
    let root = Common.masc_dir_from_base_path ~base_path:(Unix.realpath base_path) in
    if not (owned_dir (Unix.lstat root)) then Error Registry_unavailable else
    let registry = Filename.concat root registry_dirname in
    if create then (
      match Unix.mkdir registry 0o700 with
      | () -> Directory_fsync.run root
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

(* Only for observations made while both are attached. *)
let same_entry (a : Unix.stats) (b : Unix.stats) = a.st_dev = b.st_dev && a.st_ino = b.st_ino

(* Read the volume from the open directory, so that it describes the entry
   observed as [stat] and not one that took its path since. *)
let volume_of path (stat : Unix.stats) =
  try
    let directory = Directory_descriptor.open_root path in
    Fun.protect ~finally:(fun () -> Unix.close directory) @@ fun () ->
    if not (same_entry (Unix.fstat directory) stat) then Error Folder_unavailable
    else
      Ok (match Directory_descriptor.volume_uuid directory with
        | Some uuid -> Volume_uuid uuid
        | None -> Device_number stat.st_dev)
  with Unix.Unix_error _ -> Error Folder_unavailable
;;

let is_registered_entry ~volume ~inode path (stat : Unix.stats) =
  stat.st_ino = inode
  &&
  match volume with
  | Device_number device -> stat.st_dev = device
  | Volume_uuid registered ->
      (match volume_of path stat with
       | Ok (Volume_uuid current) -> Uuidm.equal registered current
       | Ok (Device_number _) | Error _ -> false)
;;

let check_directory ~root ~config ~is_expected path =
  try
    let stat = Unix.lstat path in
    if owned_dir stat && String.equal (Unix.realpath path) path
       && is_expected stat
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
let with_writer_result ~on_lock_error ~on_release_error registry f =
  let lock_path = Filename.concat registry ".registrations.lock" in
  let* () = match Unix.lstat lock_path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
    | stat when stat.st_kind = Unix.S_REG && stat.st_uid = Unix.geteuid () && stat.st_nlink = 1 -> Ok ()
    | _ -> Error on_lock_error
  in
  match File_lock_eio.with_durable_lock_observed ~lock_path f with
  | Lock_not_acquired _ -> Error on_lock_error
  | Body_completed { value; release_error = None } -> value
  | Body_completed { value = Error reason; release_error = Some _ } -> Error reason
  | Body_completed { value = Ok (); release_error = Some _ } -> Error on_release_error
;;

let with_writer registry f =
  with_writer_result ~on_lock_error:Registry_unavailable ~on_release_error:Change_unconfirmed registry f
;;

let save ~root ~registry (folder : folder) =
  let name = folder.name in
  let* () = validate_grants folder.grants folder.lane_grants in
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
  let* path, observed =
    try
      let observed = Unix.lstat (selected_path path) in
      if not (owned_dir observed) then Error Folder_unavailable
      else Ok (Unix.realpath path, observed)
    with Unix.Unix_error _ -> Error Folder_unavailable
  in
  let* stat = check_directory ~root ~config ~is_expected:(same_entry observed) path in
  let* volume = volume_of path stat in
  let* () =
    save ~root ~registry
      { name
      ; path
      ; backend = Local_backend { volume; inode = stat.st_ino }
      ; grants
      ; refused_grants = []
      ; lane_grants = []
      }
  in
  remove_credentials_best_effort ~registry name;
  Ok ()
;;

let remove ~base_path ~name =
  let* () = validate_name name in
  with_registry ~base_path ~create:false ~absent:(Ok ()) @@ fun ~root:_ ~registry ~config:_ ->
  with_writer registry @@ fun () ->
  (try Unix.unlink (file registry name) with Unix.Unix_error (Unix.ENOENT, _, _) -> ());
  remove_credentials_best_effort ~registry name;
  try Directory_fsync.run registry; Ok ()
  with Unix.Unix_error _ -> Error Change_unconfirmed
;;

let remove_checked ~base_path ~name ~expected_revision =
  let* () = validate_name name in
  with_registry ~base_path ~create:false ~absent:(Error Registration_changed)
  @@ fun ~root ~registry ~config:_ ->
  with_writer registry @@ fun () ->
  let* _folder, data = load ~missing:Registration_changed ~root ~registry name in
  if not (Agent_core_sha256.equal (revision name data) expected_revision)
  then Error Registration_changed
  else
    let* () =
      try Unix.unlink (file registry name); Ok ()
      with
      | Unix.Unix_error (Unix.ENOENT, _, _) -> Error Registration_changed
      | Unix.Unix_error _ -> Error Registry_unavailable
    in
    remove_credentials_best_effort ~registry name;
    try Directory_fsync.run registry; Ok ()
    with Unix.Unix_error _ -> Error Change_unconfirmed
;;

let read_registry_folders ~root ~registry =
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | leaf :: rest ->
        (match Filename.chop_suffix_opt ~suffix:".toml" leaf with
         | None -> collect acc rest
         | Some name ->
             let* folder, data = load ~root ~registry name in
             collect ((folder, data) :: acc) rest)
  in
  let* names = Fs_compat.read_owned_directory ~owner_uid:(Unix.geteuid ()) ~ownership_root:root registry
               |> Result.map_error (fun _ -> Registry_unavailable) in
  collect [] (List.sort String.compare names)
;;

let map_folders ~base_path project =
  with_registry ~base_path ~create:false ~absent:(Ok []) @@ fun ~root ~registry ~config ->
  let* entries = read_registry_folders ~root ~registry in
  Ok (List.map (fun (folder, data) -> project ~root ~config ~data folder) entries)
;;

let list ~base_path = map_folders ~base_path (fun ~root:_ ~config:_ ~data:_ folder -> folder)

type provider =
  | Local
  | Icloud
  | Dropbox
  | Google_drive
  | Onedrive
  | External_drive

type preset =
  { id : string
  ; provider : provider
  ; account_label : string option
  ; default_name : string
  ; target_path : string
  ; directory_exists : bool
  ; registered_name : string option
  ; default_name_taken : bool
  }

type register_error =
  | Already_registered
  | Preset_unavailable
  | Invalid_subfolder
  | Storage of error

type preset_candidate =
  { id : string
  ; provider : provider
  ; account_label : string option
  ; default_name : string
  ; parent_dir : string
  ; leaf_dir : string
  }

let validate_subfolder raw =
  let len = String.length raw in
  if len = 0 || len > 64 || not (String.equal raw (String.trim raw))
     || Char.equal raw.[0] '.'
     || not (String.is_valid_utf_8 raw)
     || String.exists (fun c ->
          Char.code c < 32 || c = '\127' || c = '/' || c = '\\' || c = ':') raw
  then Error Invalid_subfolder
  else Ok ()
;;

let is_writable_dir path =
  try
    let stat = Unix.lstat path in
    stat.st_kind = Unix.S_DIR
    && stat.st_perm land 0o200 <> 0
    && (Unix.access path [Unix.R_OK; Unix.W_OK; Unix.X_OK]; true)
  with Unix.Unix_error _ -> false
;;

let resolved_owned_dir = function
  | Some dir when dir <> "" && String.equal dir (String.trim dir) && not (Filename.is_relative dir) ->
      (try
         let real = Unix.realpath dir in
         let stat = Unix.lstat real in
         if owned_dir stat then Some real else None
       with Unix.Unix_error _ -> None)
  | Some _ | None -> None
;;

let resolved_home ?home_dir () =
  resolved_owned_dir (match home_dir with
    | Some _ as dir -> dir
    | None -> Sys.getenv_opt "HOME")
;;

let resolved_xdg_data_home ?xdg_data_home () =
  resolved_owned_dir (match xdg_data_home with
    | Some _ as dir -> dir
    | None -> Sys.getenv_opt "XDG_DATA_HOME")
;;

let rec is_git_checkout dir =
  let has_git =
    try ignore (Unix.lstat (Filename.concat dir ".git")); true
    with Unix.Unix_error _ -> false
  in
  if has_git then true
  else
    let parent = Filename.dirname dir in
    if String.equal parent dir then false else is_git_checkout parent
;;

let step_owned_dir parent leaf =
  let path = Filename.concat parent leaf in
  try
    let stat = Unix.lstat path in
    if not (owned_dir stat) then None
    else
      let real = Unix.realpath path in
      if not (String.equal (Filename.dirname real) parent) then None
      else
        let real_stat = Unix.lstat real in
        if owned_dir real_stat
           && real_stat.st_dev = stat.st_dev
           && real_stat.st_ino = stat.st_ino
        then Some (real, real_stat)
        else None
  with Unix.Unix_error _ -> None
;;

let rec walk_owned_dirs base = function
  | [] -> Some base
  | leaf :: rest ->
      (match step_owned_dir base leaf with
       | Some (next, _) -> walk_owned_dirs next rest
       | None -> None)
;;

let read_sorted_entries dir =
  try Sys.readdir dir |> Array.to_list |> List.sort String.compare
  with Sys_error _ | Unix.Unix_error _ -> []
;;

let google_drive_root entry_path =
  match step_owned_dir entry_path "My Drive" with
  | Some (dir, _) -> dir
  | None ->
      (match step_owned_dir entry_path "내 드라이브" with
       | Some (dir, _) -> dir
       | None -> entry_path)
;;

let numbered_id base idx =
  if idx = 0 then base else Printf.sprintf "%s-%d" base (idx + 1)
;;

let stable_entry_id prefix entry =
  let hex = Agent_core_sha256.hex entry in
  prefix ^ "-" ^ String.sub hex 0 12
;;

let discover_cloud_candidates ~home_real =
  let cs_dir = walk_owned_dirs home_real ["Library"; "CloudStorage"] in
  let cs_entries = match cs_dir with
    | Some dir -> read_sorted_entries dir
    | None -> []
  in
  let icloud =
    match walk_owned_dirs home_real ["Library"; "Mobile Documents"; "com~apple~CloudDocs"] with
    | Some parent_dir ->
        [ { id = "icloud"; provider = Icloud; account_label = None
          ; default_name = "icloud"; parent_dir; leaf_dir = "MASC" } ]
    | None -> []
  in
  let dropbox =
    let from_cs = match cs_dir with
      | Some cs ->
          Option.map (fun (parent_dir, _) -> "dropbox", parent_dir) (step_owned_dir cs "Dropbox")
      | None -> None
    in
    let found = match from_cs with
      | Some _ as hit -> hit
      | None ->
          Option.map (fun (parent_dir, _) -> "dropbox-home", parent_dir)
            (step_owned_dir home_real "Dropbox")
    in
    match found with
    | Some (id, parent_dir) ->
        [ { id; provider = Dropbox; account_label = None
          ; default_name = "dropbox"; parent_dir; leaf_dir = "MASC" } ]
    | None -> []
  in
  let google_drives =
    let from_cs = match cs_dir with
      | None -> []
      | Some cs ->
          List.filter_map (fun entry ->
            let prefix = "GoogleDrive-" in
            if String.starts_with ~prefix entry then
              match step_owned_dir cs entry with
              | Some (entry_path, _) ->
                  let raw_label =
                    String.sub entry (String.length prefix) (String.length entry - String.length prefix)
                    |> String.trim
                  in
                  let account_label = if raw_label = "" then None else Some raw_label in
                  Some (stable_entry_id "google-drive" entry, account_label, google_drive_root entry_path)
              | None -> None
            else None) cs_entries
    in
    let roots = match from_cs with
      | _ :: _ -> from_cs
      | [] ->
          (match step_owned_dir home_real "Google Drive" with
           | Some (entry_path, _) -> ["google-drive-home", None, google_drive_root entry_path]
           | None -> [])
    in
    List.mapi (fun idx (id, account_label, parent_dir) ->
      { id
      ; provider = Google_drive
      ; account_label
      ; default_name = numbered_id "gdrive" idx
      ; parent_dir
      ; leaf_dir = "MASC"
      }) roots
  in
  let onedrives =
    let from_cs = match cs_dir with
      | None -> []
      | Some cs ->
          List.filter_map (fun entry ->
            if String.equal entry "OneDrive" || String.starts_with ~prefix:"OneDrive-" entry then
              match step_owned_dir cs entry with
              | Some (entry_path, _) ->
                  let account_label =
                    if String.starts_with ~prefix:"OneDrive-" entry then
                      let raw = String.sub entry 9 (String.length entry - 9) |> String.trim in
                      if raw = "" then None else Some raw
                    else None
                  in
                  Some (stable_entry_id "onedrive" entry, account_label, entry_path)
              | None -> None
            else None) cs_entries
    in
    let roots = match from_cs with
      | _ :: _ -> from_cs
      | [] ->
          (match step_owned_dir home_real "OneDrive" with
           | Some (entry_path, _) -> ["onedrive-home", None, entry_path]
           | None -> [])
    in
    List.mapi (fun idx (id, account_label, parent_dir) ->
      { id
      ; provider = Onedrive
      ; account_label
      ; default_name = numbered_id "onedrive" idx
      ; parent_dir
      ; leaf_dir = "MASC"
      }) roots
  in
  icloud @ dropbox @ google_drives @ onedrives
;;

let current_username () =
  let raw =
    try Some (Unix.getpwuid (Unix.geteuid ())).Unix.pw_name
    with Not_found | Unix.Unix_error _ -> Sys.getenv_opt "USER"
  in
  match raw with
  | Some name
    when name <> ""
         && String.equal name (String.trim name)
         && not (String.equal name ".")
         && not (String.equal name "..")
         && not (String.contains name '/')
         && not (String.contains name '\000') -> Some name
  | Some _ | None -> None
;;

let default_external_roots () =
  let linux_roots = match current_username () with
    | Some user -> [Filename.concat "/media" user; Filename.concat "/run/media" user]
    | None -> []
  in
  "/Volumes" :: linux_roots
;;

let discover_external_candidates ?external_roots () =
  let roots = match external_roots with
    | Some custom -> custom
    | None -> default_external_roots ()
  in
  let seen = Hashtbl.create 8 in
  let entries =
    List.concat_map (fun mount_root ->
      try
        let root_st = Unix.lstat mount_root in
        if root_st.st_kind <> Unix.S_DIR then []
        else
          let real_root = Unix.realpath mount_root in
          List.filter_map (fun entry ->
            if String.length entry = 0
               || Char.equal entry.[0] '.'
               || String.starts_with ~prefix:"com.apple." entry
            then None
            else
              match step_owned_dir real_root entry with
              | None -> None
              | Some (entry_path, stat) ->
                  let key = stat.st_dev, stat.st_ino in
                  if Hashtbl.mem seen key || not (is_writable_dir entry_path) then None
                  else (
                    Hashtbl.add seen key ();
                    Some (stable_entry_id "external" (real_root ^ "\000" ^ entry), entry, entry_path)))
            (read_sorted_entries real_root)
      with Unix.Unix_error _ -> []) roots
  in
  List.mapi (fun idx (id, label, parent_dir) ->
    { id
    ; provider = External_drive
    ; account_label = Some label
    ; default_name = numbered_id "external" idx
    ; parent_dir
    ; leaf_dir = "MASC"
    }) entries
;;

let parent_outside_runtime ~root_stat ~config parent_dir =
  try
    not (contains root_stat parent_dir)
    && (match config with
        | Some (_, cfg_stat) -> not (contains cfg_stat parent_dir)
        | None -> true)
  with Unix.Unix_error _ -> false
;;

let discover_local_candidate ~base_real ~root_stat ~config ~home_real ?xdg_data_home () =
  let usable_local ~dir ~leaf =
    parent_outside_runtime ~root_stat ~config dir
    && (if is_writable_dir dir then
          (* A regular file already occupies this folder name. Leave it
             alone and try the next location instead of hiding all presets. *)
          match Unix.lstat (Filename.concat dir leaf) with
          | stat -> stat.st_kind <> Unix.S_REG
          | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
          | exception Unix.Unix_error _ -> false
        else
          match step_owned_dir dir leaf with
          | Some (existing, _) -> is_writable_dir existing
          | None -> false)
  in
  match home_real with
  | Some dir when usable_local ~dir ~leaf:"MASC-Shared" ->
      [ { id = "local"; provider = Local; account_label = None
        ; default_name = "shared"; parent_dir = dir; leaf_dir = "MASC-Shared" } ]
  | Some _ | None ->
      (match resolved_xdg_data_home ?xdg_data_home () with
       | Some dir when usable_local ~dir ~leaf:"masc-shared" ->
           [ { id = "local-xdg"; provider = Local; account_label = Some "XDG"
             ; default_name = "shared"; parent_dir = dir; leaf_dir = "masc-shared" } ]
       | Some _ | None ->
           (try
              let base_stat = Unix.lstat base_real in
              if owned_dir base_stat
                 && usable_local ~dir:base_real ~leaf:"shared"
                 && not (is_git_checkout base_real)
              then
                [ { id = "local-workspace"; provider = Local; account_label = Some "workspace"
                  ; default_name = "shared"; parent_dir = base_real; leaf_dir = "shared" } ]
              else []
            with Unix.Unix_error _ -> []))
;;

let discover_all_candidates ~base_real ~root_stat ~config ?home_dir ?xdg_data_home ?external_roots () =
  let home_real = resolved_home ?home_dir () in
  let cloud = match home_real with
    | Some dir -> discover_cloud_candidates ~home_real:dir
    | None -> []
  in
  let external_drives = discover_external_candidates ?external_roots () in
  let local = discover_local_candidate ~base_real ~root_stat ~config ~home_real ?xdg_data_home () in
  cloud @ external_drives @ local
;;

let inspect_preset_target ~root ~root_stat ~config (candidate : preset_candidate) =
  if not (parent_outside_runtime ~root_stat ~config candidate.parent_dir) then None
  else
    let target_path = Filename.concat candidate.parent_dir candidate.leaf_dir in
    match Unix.lstat target_path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
        Some (target_path, false, None)
    | exception Unix.Unix_error _ -> None
    | stat ->
        if not (owned_dir stat) then None
        else
          (try
             let real_target = Unix.realpath target_path in
             if not (String.equal (Filename.dirname real_target) candidate.parent_dir) then None
             else
               match check_directory ~root ~config ~is_expected:(same_entry stat) real_target with
               | Ok verified -> Some (real_target, true, Some verified)
               | Error _ -> None
           with Unix.Unix_error _ -> None)
;;

let presets ?home_dir ?xdg_data_home ?external_roots ~base_path () =
  Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
  try
    let base_real = Unix.realpath base_path in
    let root = Common.masc_dir_from_base_path ~base_path:base_real in
    let root_stat = Unix.lstat root in
    if not (owned_dir root_stat) then Error Registry_unavailable else
    let config = config_directory ~base_path in
    let registry = Filename.concat root registry_dirname in
    let* folders =
      match Unix.lstat registry with
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
      | stat when owned_dir stat && stat.st_perm land 0o077 = 0
                  && not (overlaps_config config registry stat) ->
          let* entries = read_registry_folders ~root ~registry in
          Ok (List.map fst entries)
      | _ -> Error Registry_unavailable
    in
    let candidates =
      discover_all_candidates ~base_real ~root_stat ~config ?home_dir ?xdg_data_home ?external_roots ()
    in
    let items =
      List.filter_map (fun (c : preset_candidate) ->
        Option.map (fun (target_path, directory_exists, target_stat) ->
          let registered_name =
            List.find_map (fun (f : folder) ->
              let same_path = String.equal f.path target_path in
              let same_inode = match f.backend, target_stat with
                | Local_backend { volume; inode }, Some stat ->
                    is_registered_entry ~volume ~inode target_path stat
                | (Local_backend _ | S3_backend _), _ -> false
              in
              if same_path || same_inode then Some f.name else None) folders
          in
          let default_name_taken =
            List.exists (fun (f : folder) -> String.equal f.name c.default_name) folders
          in
          { id = c.id
          ; provider = c.provider
          ; account_label = c.account_label
          ; default_name = c.default_name
          ; target_path
          ; directory_exists
          ; registered_name
          ; default_name_taken
          }) (inspect_preset_target ~root ~root_stat ~config c)) candidates
    in
    Ok items
  with Unix.Unix_error _ | Sys_error _ -> Error Registry_unavailable
;;

let ensure_owned_child ~root ~config ~parent ~leaf =
  try
    let parent_stat = Unix.lstat parent in
    if not (owned_dir parent_stat && String.equal (Unix.realpath parent) parent)
    then Error (Storage Folder_unavailable)
    else
      let child = Filename.concat parent leaf in
      let created =
        match Unix.mkdir child 0o700 with
        | () -> true
        | exception Unix.Unix_error (Unix.EEXIST, _, _) -> false
      in
      if created then (
        (* External sync roots (Apple FileProvider/FUSE) may return ENOTSUP
           (Unix.EUNKNOWNERR 45 on macOS), EROFS, or EBADF on parent fsync.
           Registry durability is still strictly fsynced inside [save]. *)
        try Directory_fsync.run parent
        with Unix.Unix_error _ -> ());
      let child_stat = Unix.lstat child in
      let parent_after = Unix.lstat (Filename.dirname child) in
      if not (owned_dir child_stat)
         || parent_after.st_dev <> parent_stat.st_dev
         || parent_after.st_ino <> parent_stat.st_ino
      then Error (Storage Folder_unavailable)
      else
        let real_child = Unix.realpath child in
        if not (String.equal (Filename.dirname real_child) parent)
        then Error (Storage Folder_unavailable)
        else
          let* verified =
            check_directory ~root ~config ~is_expected:(same_entry child_stat) real_child
            |> Result.map_error (fun e -> Storage e)
          in
          Ok (real_child, verified)
  with Unix.Unix_error _ -> Error (Storage Folder_unavailable)
;;

let find_preset_candidate ~base_real ~root_stat ~config ?home_dir ?xdg_data_home ?external_roots ~preset_id () =
  List.find_opt (fun (c : preset_candidate) -> String.equal c.id preset_id)
    (discover_all_candidates ~base_real ~root_stat ~config ?home_dir ?xdg_data_home ?external_roots ())
;;

let register_preset ?home_dir ?xdg_data_home ?external_roots ?name ?subfolder ~base_path ~preset_id () =
  let* () = match subfolder with
    | None -> Ok ()
    | Some raw -> validate_subfolder raw
  in
  let* () = match name with
    | None -> Ok ()
    | Some raw -> validate_name raw |> Result.map_error (fun e -> Storage e)
  in
  let precheck =
    Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
    try
      let base_real = Unix.realpath base_path in
      let root = Common.masc_dir_from_base_path ~base_path:base_real in
      let root_stat = Unix.lstat root in
      if not (owned_dir root_stat) then Error (Storage Registry_unavailable)
      else
        let config = config_directory ~base_path in
        match find_preset_candidate ~base_real ~root_stat ~config ?home_dir ?xdg_data_home ?external_roots ~preset_id () with
        | None -> Error Preset_unavailable
        | Some candidate ->
            (match inspect_preset_target ~root ~root_stat ~config candidate with
             | None -> Error (Storage Folder_unavailable)
             | Some _ -> Ok ())
    with Unix.Unix_error _ | Sys_error _ -> Error (Storage Registry_unavailable)
  in
  let* () = precheck in
  match
    with_registry ~base_path ~create:true ~absent:(Error Registry_unavailable)
    @@ fun ~root ~registry ~config ->
    Ok
      (with_writer_result
         ~on_lock_error:(Storage Registry_unavailable)
         ~on_release_error:(Storage Change_unconfirmed)
         registry
       @@ fun () ->
       let* base_real, root_stat =
         try Ok (Unix.realpath base_path, Unix.lstat root)
         with Unix.Unix_error _ -> Error (Storage Registry_unavailable)
       in
       let* candidate =
         find_preset_candidate ~base_real ~root_stat ~config ?home_dir ?xdg_data_home ?external_roots ~preset_id ()
         |> Option.to_result ~none:Preset_unavailable
       in
       (* Discovery order can change while waiting for the registry writer.
          Resolve the default and its collision check from the same account list. *)
       let effective_name = Option.value ~default:candidate.default_name name in
       let* () = validate_name effective_name |> Result.map_error (fun e -> Storage e) in
       let* () =
         match Unix.lstat (file registry effective_name) with
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
         | _ -> Error Already_registered
       in
       if not (parent_outside_runtime ~root_stat ~config candidate.parent_dir)
       then Error (Storage Folder_unavailable)
       else
         let* container_path, container_stat =
           ensure_owned_child ~root ~config ~parent:candidate.parent_dir ~leaf:candidate.leaf_dir
         in
         let* target_path, target_stat = match subfolder with
           | None -> Ok (container_path, container_stat)
           | Some sub -> ensure_owned_child ~root ~config ~parent:container_path ~leaf:sub
         in
         let* volume =
           volume_of target_path target_stat |> Result.map_error (fun e -> Storage e)
         in
         save ~root ~registry
           { name = effective_name
           ; path = target_path
           ; backend = Local_backend { volume; inode = target_stat.st_ino }
           ; grants = []
           ; refused_grants = []
           ; lane_grants = []
           }
         |> Result.map_error (fun e -> Storage e))
  with
  | Ok result -> result
  | Error err -> Error (Storage err)
;;

type s3_connect_error =
  | S3_already_registered
  | S3_invalid_name
  | S3_invalid_config of S3_sigv4.config_error
  | S3_probe of Keeper_s3_client.probe_error
  | S3_storage of error

type s3_probe_error =
  | Probe_not_found
  | Probe_not_s3
  | Probe_credentials_unavailable
  | Probe_failed of Keeper_s3_client.probe_error
  | Probe_storage of error

let set_s3 ~base_path ~name ~provider ~endpoint ~region ~bucket ?prefix ?addressing
    ~access_key_id ~secret_access_key () =
  let* () = validate_name name |> Result.map_error (fun _ -> S3_invalid_name) in
  let* s3_config =
    S3_sigv4.validate_config ~provider ~endpoint ~region ~bucket ?prefix ?addressing ()
    |> Result.map_error (fun e -> S3_invalid_config e)
  in
  let* creds =
    S3_sigv4.validate_credentials ~access_key_id ~secret_access_key
    |> Result.map_error (fun e -> S3_invalid_config e)
  in
  let precheck =
    with_registry ~base_path ~create:false ~absent:(Ok ()) @@ fun ~root:_ ~registry ~config:_ ->
    match Unix.lstat (file registry name) with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
    | _ -> Error Registration_changed
  in
  let* () =
    match precheck with
    | Ok () -> Ok ()
    | Error Registration_changed -> Error S3_already_registered
    | Error ((Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable
             | Change_unconfirmed | Keeper_changed | Folder_unavailable | Denied) as err) ->
        Error (S3_storage err)
  in
  (* Live connectivity and credential probe runs on the Eio fiber outside the
     registry writer lock so outbound network I/O never stalls local storage. *)
  let* () =
    Keeper_s3_client.probe ~config:s3_config ~credentials:creds ()
    |> Result.map_error (fun e -> S3_probe e)
  in
  match
    with_registry ~base_path ~create:true ~absent:(Error Registry_unavailable)
    @@ fun ~root ~registry ~config:_ ->
    Ok
      (with_writer_result
         ~on_lock_error:(S3_storage Registry_unavailable)
         ~on_release_error:(S3_storage Change_unconfirmed)
         registry
       @@ fun () ->
       let* () =
         match Unix.lstat (file registry name) with
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
         | _ -> Error S3_already_registered
       in
       let* () =
         save_credentials ~root ~registry ~name creds
         |> Result.map_error (fun e -> S3_storage e)
       in
       let access_key_hint = S3_sigv4.access_key_hint creds.access_key_id in
       let folder =
         { name
         ; path = S3_sigv4.display_uri s3_config
         ; backend = S3_backend { config = s3_config; access_key_hint }
         ; grants = []
         ; refused_grants = []
         ; lane_grants = []
         }
       in
       match save ~root ~registry folder with
       | Ok () -> Ok ()
       | Error Change_unconfirmed ->
           (* The registration TOML may already have been renamed into place;
              keep the credentials file intact until operator inspects/removes it. *)
           Error (S3_storage Change_unconfirmed)
       | Error ((Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable
                | Registration_changed | Keeper_changed | Folder_unavailable | Denied) as err) ->
           remove_credentials_best_effort ~registry name;
           Error (S3_storage err))
  with
  | Ok result -> result
  | Error err -> Error (S3_storage err)
;;

let test_s3 ~base_path ~name =
  let* () = validate_name name |> Result.map_error (fun e -> Probe_storage e) in
  let loaded =
    with_registry ~base_path ~create:false ~absent:(Error Denied)
    @@ fun ~root ~registry ~config:_ ->
    let* folder, _ = load ~missing:Denied ~root ~registry name in
    match folder.backend with
    | Local_backend _ -> Ok (Error Probe_not_s3)
    | S3_backend { config; access_key_hint } ->
        (match load_credentials ~root ~registry ~name ~expected_hint:access_key_hint with
         | Ok creds -> Ok (Ok (config, creds))
         | Error _ -> Ok (Error Probe_credentials_unavailable))
  in
  let* config, credentials =
    match loaded with
    | Error Denied -> Error Probe_not_found
    | Error ((Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable
             | Change_unconfirmed | Registration_changed | Keeper_changed | Folder_unavailable) as err) ->
        Error (Probe_storage err)
    | Ok inner -> inner
  in
  Keeper_s3_client.probe ~config ~credentials ()
  |> Result.map_error (fun e -> Probe_failed e)
;;

let access_for ~keeper ~uid folder =
  List.find_map (fun (grant : grant) ->
    if String.equal keeper (Name.to_string grant.keeper) && Option.equal Uid.equal uid (Some grant.uid)
    then Some grant.access else None) folder.grants
;;

let lane_access (lane : lane) folder =
  List.find_map (fun grant ->
    if grant.lane = lane then Some grant.permission else None) folder.lane_grants
;;

let visible_with ~base_path permission =
  let* folders = list ~base_path in
  Ok (List.filter_map (fun folder ->
    Option.map (fun access -> folder.name, access) (permission folder)) folders)
;;

let visible ~base_path ~keeper ~uid = visible_with ~base_path (access_for ~keeper ~uid)
let visible_to_lane ~base_path ~lane = visible_with ~base_path (lane_access lane)

type binding_target =
  | Local_target of { directory : string; stat : Unix.stats }
  | S3_target of
      { config : S3_sigv4.endpoint_config
      ; credentials : S3_sigv4.credentials
      }

type binding =
  { registry : string
  ; target : binding_target
  ; access : access
  }

let verify_folder_target ~root ~registry ~config (folder : folder) =
  match folder.backend with
  | Local_backend { volume; inode } ->
      let* _ =
        check_directory ~root ~config folder.path
          ~is_expected:(is_registered_entry ~volume ~inode folder.path)
      in
      Ok ()
  | S3_backend { config = _; access_key_hint } ->
      let* _ =
        load_credentials ~root ~registry ~name:folder.name ~expected_hint:access_key_hint
      in
      Ok ()
;;

let resolve_with ~base_path ~name permission =
  let* () = validate_name name in
  with_registry ~base_path ~create:false ~absent:(Error Denied) @@ fun ~root ~registry ~config ->
  let* folder, _ = load ~root ~registry name in
  let* access = permission folder |> Option.to_result ~none:Denied in
  match folder.backend with
  | Local_backend { volume; inode } ->
      let* stat =
        check_directory ~root ~config folder.path
          ~is_expected:(is_registered_entry ~volume ~inode folder.path)
      in
      Ok { registry; target = Local_target { directory = folder.path; stat }; access }
  | S3_backend { config = s3_config; access_key_hint } ->
      let* credentials =
        load_credentials ~root ~registry ~name:folder.name ~expected_hint:access_key_hint
      in
      Ok { registry; target = S3_target { config = s3_config; credentials }; access }
;;

let resolve ~base_path ~keeper ~uid ~name = resolve_with ~base_path ~name (access_for ~keeper ~uid)
let resolve_lane ~base_path ~lane ~name = resolve_with ~base_path ~name (lane_access lane)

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
        let matches_peer = Keeper_tool_deny.matches ~lane_addon:false
            ~name:Keeper_runtime_schemas_toml.peer_artifact.name in
        let allowed =
          match profile.tool_allow with
          | None -> true
          | Some allow -> List.exists matches_peer allow
        in
        allowed
        && not (List.exists matches_peer profile.tool_deny)
        && (match Keeper_meta_contract.effective_meta_of_profile_defaults profile meta with
            | Ok effective -> Keeper_masc_tools.is_full (Keeper_meta_contract.masc_tools effective)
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
  | Grant of { keeper : Name.t; access : access; keeper_revision : Agent_core_sha256.t }
  | Revoke of string

let edit ~base_path ~name ~expected_revision update =
  let* () = validate_name name in
  with_registry ~base_path ~create:false ~absent:(Error Registration_changed)
  @@ fun ~root ~registry ~config ->
  with_writer registry @@ fun () ->
  let* folder, data = load ~missing:Registration_changed ~root ~registry name in
  if not (Agent_core_sha256.equal (revision name data) expected_revision)
  then Error Registration_changed
  else
    let verify () = verify_folder_target ~root ~registry ~config folder in
    let* next = update ~verify folder in
    save ~root ~registry next
;;

let change_grant ~base_path ~name ~expected_revision ~reads_keeper change =
  edit ~base_path ~name ~expected_revision @@ fun ~verify folder ->
    match change with
    | Revoke stored ->
        let without name_of = List.filter (fun g -> not (String.equal (name_of g.keeper) stored)) in
        let grants = without Name.to_string folder.grants in
        let refused_grants = without Fun.id folder.refused_grants in
        if List.compare_lengths grants folder.grants = 0
           && List.compare_lengths refused_grants folder.refused_grants = 0
        then Error Registration_changed
        else Ok {folder with grants; refused_grants}
    | Grant {keeper; access; keeper_revision = expected} ->
        let target g = Name.equal g.keeper keeper in
        let previous = List.find_opt target folder.grants in
        let* () = if reads_keeper (Name.to_string keeper) then Ok () else Error Denied in
        let* uid = assignable_uid ~base_path keeper |> Option.to_result ~none:Keeper_changed in
        if not (Agent_core_sha256.equal (keeper_revision keeper uid) expected)
           || Option.exists (fun g -> not (Uid.equal g.uid uid)) previous
        then Error Keeper_changed
        else
          let* _ = verify () in
          let next = {keeper; uid; access} in
          Ok {folder with grants = (match previous with
            | None -> folder.grants @ [next]
            | Some _ -> List.map (fun g -> if target g then next else g) folder.grants)}
;;

type lane_change = Allow_lane of lane_grant | Revoke_lane of string

let change_lane ~base_path ~name ~expected_revision change =
  edit ~base_path ~name ~expected_revision @@ fun ~verify folder ->
  let installation_id = match change with
    | Allow_lane grant -> grant.lane.installation_id
    | Revoke_lane id -> id
  in
  let target grant = String.equal grant.lane.installation_id installation_id in
  let saved = folder.lane_grants in
  let* lane_grants = match change, List.find_opt target saved with
    | Revoke_lane _, None -> Error Registration_changed
    | Revoke_lane _, Some _ -> Ok (List.filter (fun g -> not (target g)) saved)
    | Allow_lane grant, Some previous when previous.lane <> grant.lane ->
        Error Registration_changed
    | Allow_lane grant, previous ->
        let* _ = verify () in
        Ok (match previous with
          | None -> saved @ [grant]
          | Some _ -> List.map (fun g -> if target g then grant else g) saved)
  in
  Ok {folder with lane_grants}
;;

type identity = Current | Replaced | Unverified

type inspection_backend =
  | Local_inspection
  | S3_inspection of s3_target

type inspection =
  { name : string
  ; path : string
  ; backend : inspection_backend
  ; revision : Agent_core_sha256.t
  ; directory_verified : bool
  ; checked_grants : (grant * identity) list
  ; refused_grants : string granted list
  ; lane_grants : lane_grant list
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
  with_registry ~base_path ~create:false ~absent:(Ok []) @@ fun ~root ~registry ~config ->
  let* entries = read_registry_folders ~root ~registry in
  Ok
    (List.map (fun (folder, data) ->
       let directory_verified =
         Result.is_ok (verify_folder_target ~root ~registry ~config folder)
       in
       let backend =
         match folder.backend with
         | Local_backend _ -> Local_inspection
         | S3_backend s3 -> S3_inspection s3
       in
       { name = folder.name
       ; path = folder.path
       ; backend
       ; revision = revision folder.name data
       ; directory_verified
       ; checked_grants = List.map check folder.grants
       ; refused_grants = folder.refused_grants
       ; lane_grants = folder.lane_grants
       }) entries)
;;

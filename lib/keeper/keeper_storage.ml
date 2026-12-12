open Result.Syntax
module Name = Keeper_id.Keeper_name
module Uid = Keeper_id.Uid

type access = Read | Read_write
let access_name = function Read -> "read" | Read_write -> "read_write"

type grant = { keeper : Name.t; uid : Uid.t; access : access }
type folder = { name : string; path : string; grants : grant list }
type error =
  | Invalid_name
  | Invalid_grants
  | Invalid_config
  | Registry_unavailable
  | Folder_unavailable
  | Denied

let error_message = function
  | Invalid_name -> "Use a lowercase storage name with letters, digits, dots, underscores or hyphens."
  | Invalid_grants -> "Give at least one Keeper access. Specify each Keeper once."
  | Invalid_config -> "Invalid storage declaration. Check the folder and Keeper grants on the host."
  | Registry_unavailable -> "Cannot access the private storage registry. Check the workspace owner and permissions."
  | Folder_unavailable -> "Use an existing service-owned directory outside MASC state, without group or other write access."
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
  if grants <> []
     && distinct (fun a b -> Name.compare a.keeper b.keeper)
     && distinct (fun a b -> Uid.compare a.uid b.uid)
  then Ok ()
  else Error Invalid_grants
;;

let render {path; grants; name = _} =
  let grant {keeper; uid; access} =
    Otoml.TomlTable
      [ "keeper", TomlString (Name.to_string keeper)
      ; "uid", TomlString (Uid.to_string uid)
      ; "access", TomlString (access_name access)
      ]
  in
  Otoml.Printer.to_string
    (Otoml.TomlTable ["path", TomlString path; "grant", TomlTableArray (List.map grant grants)])
;;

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
  let* () = fields t ["grant"; "path"] in
  let* path = text t "path" in
  if Filename.is_relative path || String.contains path '\000' then Error Invalid_config else
  let* rows = checked (Otoml.find_result t (Otoml.get_array Otoml.get_value) ["grant"]) in
  let* grants = collect [] rows in
  let* () = validate_grants grants in
  Ok {name; path; grants}
;;

let file registry name = Filename.concat registry (name ^ ".toml")
let owned_dir (stat : Unix.stats) =
  stat.st_kind = Unix.S_DIR && stat.st_uid = Unix.geteuid () && stat.st_perm land 0o022 = 0
;;

(* This is the server's own directory, separate from both the Docker config
   mount and the Keeper exchange folders. Reads never provision it. *)
let with_registry ~base_path ~create ~absent run =
  Systhread_host.run ~label:__FUNCTION__ @@ fun () ->
  try
    let root = Common.masc_dir_from_base_path ~base_path:(Unix.realpath base_path) in
    if not (owned_dir (Unix.lstat root)) then Error Registry_unavailable else
    let registry = Filename.concat root "storage" in
    if create then (try Unix.mkdir registry 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    match Unix.lstat registry with
    | stat when owned_dir stat && stat.st_perm land 0o077 = 0 -> run ~root ~registry
    | _ -> Error Registry_unavailable
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> absent
  with Unix.Unix_error _ | Sys_error _ -> Error Registry_unavailable
;;

let load ~root ~registry name =
  let* () = validate_name name in
  match Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ())
          ~single_link:true ~ownership_root:root (file registry name) with
  | Ok (Some record) -> parse ~name record.content
  | Ok None -> Error Denied
  | Error _ -> Error Registry_unavailable
;;

(* Match identities too, for volumes with case or Unicode aliases. *)
let rec contains (ancestor : Unix.stats) path =
  let here = Unix.stat path in
  let parent = Filename.dirname path in
  (here.st_dev = ancestor.st_dev && here.st_ino = ancestor.st_ino)
  || (not (String.equal path parent) && contains ancestor parent)
;;

let check_directory ~root path =
  try
    let stat = Unix.lstat path in
    if owned_dir stat && String.equal (Unix.realpath path) path
       && not (contains (Unix.stat root) path || contains stat root)
    then Ok stat
    else Error Folder_unavailable
  with Unix.Unix_error _ -> Error Folder_unavailable
;;

let set ~base_path ~name ~path ~grants =
  let* () = validate_name name in
  let* () = validate_grants grants in
  with_registry ~base_path ~create:true ~absent:(Error Registry_unavailable) @@ fun ~root ~registry ->
  let* path =
    try Ok (Unix.realpath path) with Unix.Unix_error _ -> Error Folder_unavailable
  in
  let* _ = check_directory ~root path in
  let folder = { name; path; grants } in
  let data = render folder in
  let* parsed = parse ~name data in
  if parsed <> folder then Error Invalid_config else
  let* () = Fs_compat.save_file_atomic_strict (file registry name) data
            |> Result.map_error (fun _ -> Registry_unavailable) in
  let* saved = load ~root ~registry name in
  if saved = folder then Ok () else Error Registry_unavailable
;;

let remove ~base_path ~name =
  let* () = validate_name name in
  with_registry ~base_path ~create:false ~absent:(Ok ()) @@ fun ~root:_ ~registry ->
  try Unix.unlink (file registry name); Ok ()
  with Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
;;

let list ~base_path =
  with_registry ~base_path ~create:false ~absent:(Ok []) @@ fun ~root ~registry ->
  let rec collect acc = function
    | [] -> Ok (List.rev acc)
    | leaf :: rest ->
        (match Filename.chop_suffix_opt ~suffix:".toml" leaf with
         | None -> collect acc rest
         | Some name ->
             let* folder = load ~root ~registry name in
             collect (folder :: acc) rest)
  in
  let* names = Fs_compat.read_owned_directory ~owner_uid:(Unix.geteuid ()) ~ownership_root:root registry
               |> Result.map_error (fun _ -> Registry_unavailable) in
  collect [] (List.sort String.compare names)
;;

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
  with_registry ~base_path ~create:false ~absent:(Error Denied) @@ fun ~root ~registry ->
  let* folder = load ~root ~registry name in
  let* access = access_for ~keeper ~uid folder |> Option.to_result ~none:Denied in
  let* stat = check_directory ~root folder.path in
  Ok {directory = folder.path; registry; stat; access}
;;

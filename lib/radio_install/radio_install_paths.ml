open Result.Syntax

external max_socket_bytes : unit -> int = "masc_radio_max_socket_bytes"

let ( / ) = Filename.concat

(* A final slash or "/." makes lstat follow a directory link. Remove
   those components before looking at the leaf. Leave ".." to the OS
   because the preceding component may itself name a symlink. *)
let absolute path =
  let start = if Filename.is_relative path then Sys.getcwd () else Filename.dir_sep in
  List.fold_left (fun dir -> function "" | "." -> dir | part -> dir / part)
    start (String.split_on_char '/' path)

let protect label work =
  try work () with
  | Unix.Unix_error (error, _, _) -> Error (label ^ ": " ^ Unix.error_message error)
  | Sys_error _ -> Error (label ^ " cannot be read safely")
  | Invalid_argument _ -> Error ("Invalid path for " ^ label)

let existing path =
  match Unix.lstat path with
  | stat -> Some stat
  | exception Unix.Unix_error (ENOENT, _, _) -> None

let expand_user path =
  if not (String.starts_with ~prefix:"~" path) then Ok path
  else
    let split = Option.value (String.index_opt path '/') ~default:(String.length path) in
    let name = String.sub path 1 (split - 1) in
    try
      let home =
        if name <> "" then (Unix.getpwnam name).pw_dir
        else match Sys.getenv_opt "HOME" with
          | Some home -> home
          | None -> (Unix.getpwuid (Unix.getuid ())).pw_dir in
      Ok (home ^ String.sub path split (String.length path - split))
    with Not_found -> Error "Cannot resolve the home directory"

let same_file (a : Unix.stats) (b : Unix.stats) =
  a.st_dev = b.st_dev && a.st_ino = b.st_ino

let same_version a b =
  same_file a b && a.st_kind = b.st_kind && a.st_perm = b.st_perm &&
  a.st_uid = b.st_uid && a.st_size = b.st_size &&
  a.st_mtime = b.st_mtime && a.st_ctime = b.st_ctime

let owned (info : Unix.stats) mask =
  info.st_uid = Unix.geteuid () && info.st_perm land mask = 0

let directory ~mask label path =
  let path = absolute path in
  let before = Unix.lstat path in
  if before.st_kind = S_LNK then Error (label ^ " must not be a symlink")
  else if before.st_kind <> S_DIR || not (owned before mask) then
    Error (label ^ " must be an owner-controlled directory")
  else
    let resolved = Unix.realpath path in
    let after = Unix.lstat resolved in
    if same_file before after && owned after mask then Ok resolved
    else Error (label ^ " changed during validation")

let base path = protect "base-path" (fun () -> Ok (Unix.realpath path))

let workspace ~base_path =
  protect "MASC workspace" (fun () ->
    let root = base_path / ".masc" in
    let info = Unix.lstat root in
    if info.st_kind = S_LNK && info.st_uid <> Unix.geteuid ()
    then Error "The .masc symlink must be owned by this user"
    else directory ~mask:0o022 "MASC workspace" (Unix.realpath root))

(* The installer can preview a workspace that has no config directory yet. *)
let rec resolve_prefix path =
  match existing path with
  | Some _ -> Unix.realpath path
  | None ->
    let parent = Filename.dirname path in
    if String.equal path parent then Unix.realpath path
    else
      let resolved = resolve_prefix parent in
      match Filename.basename path with
      | "." -> resolved
      | ".." -> Filename.dirname resolved
      | leaf -> resolved / leaf

let config_dir ~workspace explicit =
  protect "config directory" (fun () ->
    let* path = match explicit with
      | None -> Ok (workspace / "config")
      | Some value -> expand_user value in
    let path = absolute path in
    let candidate = match existing path with
      | Some _ -> path
      | None -> resolve_prefix path in
    match existing candidate with
    | Some _ -> directory ~mask:0o022 "config directory" candidate
    | None -> Ok candidate)

let data label path =
  protect label (fun () -> directory ~mask:0o022 label path)

let regular path =
  match Unix.stat path with
  | info -> info.st_kind = S_REG
  | exception Unix.Unix_error _ -> false

(* Keep a venv's python link next to pyvenv.cfg, even when the global
   python points to the same inode. For a Cellar installation try the
   matching stable paths in Homebrew's public order. *)
let stable path =
  let parent = Filename.dirname path in
  let rec cellar current =
    let prefix = Filename.dirname current in
    if current = prefix then None
    else if Filename.basename prefix = "Cellar" then
      Some (Filename.dirname prefix, Filename.basename current)
    else cellar prefix in
  if Filename.basename parent <> "bin" || regular (parent / "pyvenv.cfg")
     || regular (Filename.dirname parent / "pyvenv.cfg") then path
  else match cellar parent with
    | None -> path
    | Some (prefix, formula) ->
      let name = Filename.basename path in
      let original = Unix.stat path in
      let matches candidate =
        try Executable_path.regular_file_is_executable candidate && same_file original (Unix.stat candidate)
        with Unix.Unix_error _ -> false in
      let paths = [prefix / "bin" / name; prefix / "opt" / formula / "bin" / name] in
      Option.value (List.find_opt matches paths) ~default:path

let executable ~search label path =
  protect label (fun () ->
    let error = label ^ " binary is not executable" in
    let* path =
      if search && not (String.contains path '/') then
        Option.to_result ~none:error (Executable_path.absolute_on_path path)
      else expand_user path in
    let path = absolute path in
    let resolved = Unix.realpath (Filename.dirname path) / Filename.basename path in
    if Executable_path.regular_file_is_executable resolved then Ok (stable resolved)
    else Error error)

let socket path =
  protect "station-socket" (fun () ->
    if Filename.is_relative path then Error "station-socket must be an absolute socket path"
    else
      let path = absolute path in
      let* parent = directory ~mask:0o077 "station-socket directory" (Filename.dirname path) in
      let resolved = parent / Filename.basename path in
      let limit = max_socket_bytes () in
      if String.length resolved > limit then
        Error (Printf.sprintf "Resolved station-socket path exceeds %d bytes" limit)
      else match existing resolved with
        | None | Some { Unix.st_kind = S_SOCK; _ } -> Ok resolved
        | Some { Unix.st_kind = (S_REG | S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO); _ } ->
          Error "station-socket must not replace an existing file or symlink")

(* All of these paths are read by the worker later. Observe the opened
   descriptor and its parent chain without loading an executable or key.
   A separate stat pins the link count for secrets. *)
let file label path ~mask ~single_link ~size ~access =
  let path = absolute path in
  let ownership_root = Filename.dirname path in
  let* observed =
    Fs_compat.observe_owned_regular_file ~owner_uid:(Unix.geteuid ()) ~ownership_root path
    |> Result.map_error (fun _ -> label ^ " must be a regular non-symlink file in an owner-controlled directory") in
  let* snapshot = Option.to_result ~none:(label ^ " is missing") observed in
  let resolved = Unix.realpath ownership_root / Filename.basename path in
  let info = Unix.lstat resolved in
  if info.st_kind <> S_REG || not (owned info mask)
     || info.st_dev <> snapshot.device || info.st_ino <> snapshot.inode
     || (single_link && info.st_nlink <> 1) || not (size info.st_size)
  then Error (label ^ " has unsafe permissions, links or size")
  else (Unix.access resolved access; Ok resolved)

let generator label path =
  protect label (fun () ->
    file label path ~mask:0o022 ~single_link:false ~size:(Fun.const true) ~access:[Unix.R_OK; Unix.X_OK])

let secret ~most label path =
  protect label (fun () ->
    file label path ~mask:0o077 ~single_link:true ~size:(fun n -> n > 0 && n <= most) ~access:[Unix.R_OK])

let soloist path =
  protect "spotify-soloist" (fun () ->
    let* folder = directory ~mask:0o077 "spotify-soloist" path in
    let binary = folder / "soloist" and data = folder / "data" and cache = folder / "cache" in
    let entries = List.map existing [binary; data; cache] in
    let symlink (stat : Unix.stats) = stat.st_kind = Unix.S_LNK in
    if List.exists (Option.fold ~none:false ~some:symlink) entries
    then Error "spotify-soloist soloist/data/cache entries must not be symlinks"
    else
      let* program = match entries with
        | [Some _; Some _; cached] ->
          let* _ = directory ~mask:0o022 "spotify-soloist data" data in
          let+ () = match cached with
            | None -> Ok ()
            | Some _ -> Result.map ignore (directory ~mask:0o022 "spotify-soloist cache" cache) in
          binary
        | _ ->
          let+ bin = directory ~mask:0o022 "spotify-soloist bin" (folder / "bin") in
          bin / "soloist" in
      let info = Unix.lstat program in
      if info.st_kind = S_REG && owned info 0o022 && Executable_path.regular_file_is_executable program
      then Ok folder
      else Error "spotify-soloist needs an owner-controlled executable soloist")

let spotify ~data_dir explicit =
  protect "spotify.toml" (fun () ->
    let validate path =
      let* file = secret ~most:8192 "spotify.toml" path in
      let* login = Radio_search.Logins.spotify ~file in
      match login with Some _ -> Ok file | None -> Error "spotify.toml disappeared during validation" in
    match explicit, data_dir with
    | Some path, _ -> Result.map Option.some (validate path)
    | None, None -> Ok None
    | None, Some folder ->
      let path = folder / "spotify.toml" in
      match existing path with
      | None -> Ok None
      | Some _ -> Result.map (Fun.const None) (validate path))

let station = function
  | None -> Ok ""
  | Some folder ->
    let* text = Radio_install_publish_pair.installed_text (folder / "station.toml") in
    Option.to_result text ~none:"The data directory has no station.toml"

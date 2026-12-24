type t =
  { docker_args : string list
  ; cleanup : unit -> unit
  }

type source_kind =
  | Env_source
  | File_source

type secret_scope =
  | Shared_secret
  | Keeper_secret

type secret_root_info =
  { root : string
  ; scope : secret_scope
  }

type keeper_secret_purge_target =
  | Workspace_keeper_root of string
  | Shared_base_scope

type loaded_secret_root =
  { info : secret_root_info
  ; configured : bool
  ; env_entries : (string * string) list
  ; file_entries : (string * string) list
  }

let shared_scope_dirname = "base"

let secrets_dirname = "secrets"

let workspace_secret_root ~base_path ~keeper_dir =
  Filename.concat
    (Filename.concat (Common.masc_dir_from_base_path ~base_path) secrets_dirname)
    keeper_dir
;;

let secret_root_info_of_dir ~base_path ~keeper_dir =
  { root = workspace_secret_root ~base_path ~keeper_dir
  ; scope =
      (if String.equal keeper_dir shared_scope_dirname then Shared_secret else Keeper_secret)
  }
;;

let keeper_secret_dir keeper_name = Workspace_utils.safe_filename keeper_name

let keeper_secret_purge_target ~base_path ~keeper_name =
  let keeper_dir = keeper_secret_dir keeper_name in
  if String.equal keeper_dir shared_scope_dirname
  then Shared_base_scope
  else Workspace_keeper_root (workspace_secret_root ~base_path ~keeper_dir)
;;

let secret_root_info ~base_path ~keeper_name =
  secret_root_info_of_dir ~base_path ~keeper_dir:(keeper_secret_dir keeper_name)
;;

let secret_root ~base_path ~keeper_name =
  (secret_root_info ~base_path ~keeper_name).root
;;

let base_secret_root_info ~base_path =
  secret_root_info_of_dir ~base_path ~keeper_dir:shared_scope_dirname
;;

let secret_roots ~base_path ~keeper_name =
  let keeper_dir = keeper_secret_dir keeper_name in
  let keeper_root = secret_root_info_of_dir ~base_path ~keeper_dir in
  if String.equal keeper_dir shared_scope_dirname
  then [ keeper_root ]
  else [ base_secret_root_info ~base_path; keeper_root ]
;;

let secret_root_info_for_scope ~base_path ~keeper_name = function
  | Shared_secret -> base_secret_root_info ~base_path
  | Keeper_secret -> secret_root_info ~base_path ~keeper_name
;;

let secret_scope_to_string = function
  | Shared_secret -> "shared"
  | Keeper_secret -> "keeper"
;;

let secret_scope_of_string value =
  match String.lowercase_ascii (String.trim value) with
  | "shared" | "base" -> Some Shared_secret
  | "keeper" -> Some Keeper_secret
  | _ -> None
;;

let path_exists path =
  try Sys.file_exists path with
  | Sys_error _ -> false
;;

let is_directory path =
  try Sys.is_directory path with
  | Sys_error _ -> false
;;

let list_dir_sorted path =
  try Ok (Sys.readdir path |> Array.to_list |> List.sort String.compare) with
  | Sys_error msg -> Error msg
;;

(* The names of a folder of secrets. A save writes the value beside the entry
   and then gives it its name, and a pool worker can list the folder in
   between: what a save writes under is no name yet. *)
let list_saved_names dir =
  Result.map
    (List.filter (fun name -> not (Fs_compat.is_unpublished_write_name name)))
    (list_dir_sorted dir)
;;

let lstat path =
  try Ok (Unix.lstat path) with
  | Unix.Unix_error (err, fn, arg) ->
    Error
      (Printf.sprintf
         "%s%s%s"
         (Unix.error_message err)
         (if String.equal fn "" then "" else ": " ^ fn)
         (if String.equal arg "" then "" else " " ^ arg))
;;

let source_label = function
  | Env_source -> "env"
  | File_source -> "files"
;;

let reject_symlink ~kind path =
  match lstat path with
  | Error err -> Error err
  | Ok st ->
    (match st.Unix.st_kind with
     | Unix.S_LNK ->
       Error
         (Printf.sprintf
            "keeper secret %s entry must not be a symlink: %s"
            (source_label kind)
            path)
     | Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Ok st)
;;

let valid_env_name name =
  let len = String.length name in
  let valid_first = function
    | 'A' .. 'Z' | 'a' .. 'z' | '_' -> true
    | _ -> false
  in
  let valid_rest = function
    | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> true
    | _ -> false
  in
  len > 0
  && valid_first name.[0]
  &&
  let rec loop i =
    if i = len then true else valid_rest name.[i] && loop (i + 1)
  in
  loop 1
;;

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in ic) @@ fun () ->
  really_input_string ic (in_channel_length ic)
;;

let strip_one_final_newline = Secret_text.strip_one_final_newline
;;

let contains_char value c =
  String.contains value c
;;

let validate_env_value ~path value =
  if contains_char value '\n' || contains_char value '\r'
  then Error (Printf.sprintf "keeper secret env value must be single-line: %s" path)
  else if contains_char value '\000'
  then Error (Printf.sprintf "keeper secret env value must not contain NUL: %s" path)
  else if String.length value > 0 && Char.equal value.[0] '#'
  then
    Error
      (Printf.sprintf
         "keeper secret env value must not start with '#', which docker --env-file \
          treats as a comment: %s"
         path)
  else Ok value
;;

let read_env_entry path =
  try
    let value = read_file path |> strip_one_final_newline in
    validate_env_value ~path value
  with
  | Sys_error msg -> Error msg
;;

(* Whether nothing is at [path] any more. *)
let removed path =
  match Unix.lstat path with
  | (_ : Unix.stats) -> false
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
  | exception Unix.Unix_error _ -> false
;;

(* A pool worker can run this while the server's fiber removes a secret, so a
   file removed after the folder was listed is no entry. *)
let load_env_entries env_root =
  if not (path_exists env_root)
  then Ok []
  else if not (is_directory env_root)
  then Error (Printf.sprintf "keeper secret env path is not a directory: %s" env_root)
  else (
    match reject_symlink ~kind:Env_source env_root with
    | Error _ as err -> err
    | Ok _ ->
    (match list_saved_names env_root with
     | Error err -> Error err
     | Ok names ->
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | name :: rest ->
          if not (valid_env_name name)
          then Error (Printf.sprintf "invalid keeper secret env name: %s" name)
          else
            let path = Filename.concat env_root name in
            let refuse reason = if removed path then loop acc rest else Error reason in
            (match reject_symlink ~kind:Env_source path with
             | Error reason -> refuse reason
             | Ok st ->
               (match st.Unix.st_kind with
                | Unix.S_REG ->
                  (match read_env_entry path with
                   | Error reason -> refuse reason
                   | Ok value -> loop ((name, value) :: acc) rest)
                | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK -> Error
                    (Printf.sprintf
                       "keeper secret env entry must be a regular file: %s"
                       path)))
      in
      loop [] names))
;;

(* A scope's [refs.toml] names values by 1Password reference. The values
   come from what the server read last ([Keeper_secret_ref.lookup]), never
   from a read here: this runs for every command a Keeper prepares. *)
let reread_hint =
  "the masc server reads references when it starts, and only that process holds them"

let load_scope_refs root =
  let path = Filename.concat root Keeper_secret_ref.refs_file_name in
  match Fs_compat.load_owned_regular_file ~ownership_root:root path with
  | Ok None -> Ok []
  | Error err ->
    Error
      (Printf.sprintf
         "keeper secret refs unreadable: %s: %s"
         path
         (Fs_compat.owned_regular_file_read_error_to_string err))
  | Ok (Some content) ->
    (match Keeper_secret_ref.parse_refs_file content with
     | Error reason -> Error (Printf.sprintf "%s: %s" path reason)
     | Ok refs ->
       (match List.find_opt (fun (name, _) -> not (valid_env_name name)) refs with
        | Some (name, _) ->
          Error (Printf.sprintf "invalid keeper secret env name in %s: %s" path name)
        | None -> Ok refs))
;;

let ref_value ~root (name, reference) =
  let shown =
    Printf.sprintf "%s (%s)" name (Keeper_secret_ref.One_password_ref.to_string reference)
  in
  match Keeper_secret_ref.lookup ~root ~name reference with
  | Keeper_secret_ref.Value value ->
    Result.map (fun value -> name, value) (validate_env_value ~path:shown value)
  | Keeper_secret_ref.Not_read ->
    Error (Printf.sprintf "keeper secret ref %s has not been read; %s" shown reread_hint)
  | Keeper_secret_ref.Read_failed reason ->
    Error
      (Printf.sprintf "keeper secret ref %s could not be read: %s; %s" shown reason reread_hint)
;;

(* [only] keeps the names a reader needs. A reader outside the server
   process (a CLI) has no values read, so it asks only for the names it uses
   and is not refused for a reference it never needed. *)
let load_scope_env_entries ?only root =
  let wanted (name, _) =
    match only with
    | None -> true
    | Some names -> List.mem name names
  in
  match load_env_entries (Filename.concat root "env") with
  | Error _ as err -> err
  | Ok files ->
    let files = List.filter wanted files in
    (match Result.map (List.filter wanted) (load_scope_refs root) with
     | Error _ as err -> err
     | Ok [] -> Ok files
     | Ok refs ->
       (match List.find_opt (fun (name, _) -> List.mem_assoc name files) refs with
        | Some (name, _) ->
          Error
            (Printf.sprintf
               "keeper secret %s is both a file in %s and a reference in %s; keep one"
               name
               (Filename.concat root "env")
               Keeper_secret_ref.refs_file_name)
        | None ->
          let rec values acc = function
            | [] -> Ok (List.rev acc)
            | item :: rest ->
              (match ref_value ~root item with
               | Error _ as err -> err
               | Ok entry -> values (entry :: acc) rest)
          in
          Result.map
            (fun read -> List.sort (fun (a, _) (b, _) -> String.compare a b) (files @ read))
            (values [] refs)))
;;

let env_key entry =
  match String.index_opt entry '=' with
  | None -> entry
  | Some idx -> String.sub entry 0 idx
;;

let flattened_env_entries entries =
  List.map (fun (name, value) -> name ^ "=" ^ value) entries
;;

let overlay_env_entries base entries =
  let overrides = flattened_env_entries entries in
  let override_keys = List.map fst entries in
  let inherited =
    base
    |> Array.to_list
    |> List.filter (fun entry -> not (List.mem (env_key entry) override_keys))
  in
  Array.of_list (inherited @ overrides)
;;

let local_base_host_env ?host_env () =
  let base =
    match host_env with
    | Some env -> env
    | None -> Unix.environment ()
  in
  Env_keeper_scrub.filter_environment base
;;

(* A name a save writes under is refused for an entry: [list_saved_names] would
   not list it. *)
let valid_rel_component component =
  not
    (String.equal component ""
     || String.equal component "."
     || String.equal component ".."
     || contains_char component '/'
     || Fs_compat.is_unpublished_write_name component)
;;

let container_path_of_rel rel =
  "/" ^ String.concat "/" rel
;;

let collect_file_entries files_root =
  let rec walk rel host_dir acc =
    match reject_symlink ~kind:File_source host_dir with
    | Error _ as err -> err
    | Ok st ->
      (match st.Unix.st_kind with
       | Unix.S_DIR ->
         (match list_saved_names host_dir with
          | Error err -> Error err
          | Ok names ->
            let rec loop acc = function
              | [] -> Ok acc
              | name :: rest ->
                if not (valid_rel_component name)
                then
                  Error
                    (Printf.sprintf "invalid keeper secret file path component: %s" name)
                else (
                  match walk (rel @ [ name ]) (Filename.concat host_dir name) acc with
                  | Error _ as err -> err
                  | Ok acc -> loop acc rest)
            in
            loop acc names)
       | Unix.S_REG ->
         if rel = []
         then Error (Printf.sprintf "keeper secret files root is not a directory: %s" files_root)
         else Ok ((host_dir, container_path_of_rel rel) :: acc)
       | Unix.S_LNK ->
         Error
           (Printf.sprintf "keeper secret file entry must not be a symlink: %s" host_dir)
       | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Error
           (Printf.sprintf
              "keeper secret file entry must be a regular file or directory: %s"
              host_dir))
  in
  if not (path_exists files_root)
  then Ok []
  else if not (is_directory files_root)
  then Error (Printf.sprintf "keeper secret files path is not a directory: %s" files_root)
  else
    match walk [] files_root [] with
    | Error _ as err -> err
    | Ok entries -> Ok (List.rev entries)
;;

type scope_contents =
  { env : (string * string) list
  ; files : (string * string) list
  ; references : string option
  }

let scope_contents ~base_path ~keeper_name scope =
  let ( let* ) = Result.bind in
  let root = (secret_root_info_for_scope ~base_path ~keeper_name scope).root in
  if not (path_exists root)
  then Ok { env = []; files = []; references = None }
  else
    let* (_ : Unix.stats) = reject_symlink ~kind:File_source root in
    let* env = load_env_entries (Filename.concat root "env") in
    let* entries = collect_file_entries (Filename.concat root "files") in
    let* files =
      List.fold_right
        (fun (host_path, container_path) rest ->
          let* rest = rest in
          match read_file host_path with
          | value -> Ok ((container_path, value) :: rest)
          | exception Sys_error reason -> Error reason
          | exception End_of_file -> Error (host_path ^ " changed while it was read"))
        entries
        (Ok [])
    in
    let path = Filename.concat root Keeper_secret_ref.refs_file_name in
    let* references =
      Fs_compat.load_owned_regular_file ~ownership_root:root path
      |> Result.map_error (fun error ->
        Printf.sprintf
          "keeper secret refs unreadable: %s: %s"
          path
          (Fs_compat.owned_regular_file_read_error_to_string error))
    in
    Ok { env; files; references }
;;

let load_secret_root info =
  let root = info.root in
  if not (path_exists root)
  then Ok { info; configured = false; env_entries = []; file_entries = [] }
  else if not (is_directory root)
  then Error (Printf.sprintf "keeper secret root is not a directory: %s" root)
  else
    match reject_symlink ~kind:File_source root with
    | Error _ as err -> err
    | Ok _ ->
      let files_root = Filename.concat root "files" in
      (match load_scope_env_entries root with
       | Error _ as err -> err
       | Ok env_entries ->
         (match collect_file_entries files_root with
          | Error _ as err -> err
          | Ok file_entries ->
            Ok { info; configured = true; env_entries; file_entries }))
;;

let load_secret_roots ~base_path ~keeper_name =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | info :: rest ->
      (match load_secret_root info with
       | Error _ as err -> err
       | Ok loaded -> loop (loaded :: acc) rest)
  in
  loop [] (secret_roots ~base_path ~keeper_name)
;;

let overlay_by_key key_of base overlay =
  let overlay_keys = List.map key_of overlay in
  base |> List.filter (fun item -> not (List.mem (key_of item) overlay_keys)) |> fun base ->
  base @ overlay
;;

let merge_env_entries roots =
  List.fold_left
    (fun acc loaded -> overlay_by_key fst acc loaded.env_entries)
    []
    roots
;;

let merge_file_entries roots =
  List.fold_left
    (fun acc loaded -> overlay_by_key snd acc loaded.file_entries)
    []
    roots
;;

let any_configured roots = List.exists (fun loaded -> loaded.configured) roots

let json_string_list values =
  `List (List.map (fun value -> `String value) values)
;;

let file_mount_json (host_path, container_path) =
  `Assoc [ "host_path", `String host_path; "container_path", `String container_path ]
;;

let secret_root_json loaded =
  let status =
    if not loaded.configured
    then "absent"
    else if loaded.env_entries = [] && loaded.file_entries = []
    then "empty"
    else "ready"
  in
  `Assoc
    [ "root", `String loaded.info.root
    ; "status", `String status
    ; "configured", `Bool loaded.configured
    ; "env_count", `Int (List.length loaded.env_entries)
    ; "file_count", `Int (List.length loaded.file_entries)
    ]
;;

(* The names a scope holds, read without any value. A value that cannot be
   read must not hide its name: deleting that name is the way out of the
   failure. What is not listed here is what [load_secret_root] refuses, and
   that refusal is the [error] beside this list. *)
let saved_env_json { root; scope } =
  let ( let* ) = Result.bind in
  let files =
    let env_root = Filename.concat root "env" in
    let* (_ : Unix.stats) = reject_symlink ~kind:File_source root in
    let* (_ : Unix.stats) = reject_symlink ~kind:Env_source env_root in
    list_dir_sorted env_root
  in
  let references = if path_exists root then load_scope_refs root else Ok [] in
  let rows source names =
    List.map
      (fun name ->
         `Assoc
           [ "scope", `String (secret_scope_to_string scope)
           ; "name", `String name
           ; "source", `String source
           ])
      names
  in
  rows "file" (List.filter valid_env_name (Result.value files ~default:[]))
  @ rows "reference" (List.map fst (Result.value references ~default:[]))
;;

type dashboard_secret_status =
  | Absent
  | Empty
  | Ready
  | Read_error

let dashboard_secret_status_to_string = function
  | Absent -> "absent"
  | Empty -> "empty"
  | Ready -> "ready"
  | Read_error -> "error"

let status_json
      ~root
      ~saved_env
      ~effective_roots
      ~status
      ~configured
      ~env_names
      ~file_entries
      ~error
      ~next_action
  =
  `Assoc
    [ "status", `String (dashboard_secret_status_to_string status)
    ; "configured", `Bool configured
    ; "root", `String root
    ; "saved_env", `List saved_env
    ; "effective_roots", `List (List.map secret_root_json effective_roots)
    ; "env_count", `Int (List.length env_names)
    ; "file_count", `Int (List.length file_entries)
    ; "env_names", json_string_list env_names
    ; "file_mounts", `List (List.map file_mount_json file_entries)
    ; "values_validated", `Bool true
    ; "error", (match error with Some err -> `String err | None -> `Null)
    ; "next_action", `String next_action
    ]
;;

let dashboard_status_json ~base_path ~keeper_name =
  let { root; scope = _ } = secret_root_info ~base_path ~keeper_name in
  let saved_env = List.concat_map saved_env_json (secret_roots ~base_path ~keeper_name) in
  match load_secret_roots ~base_path ~keeper_name with
  | Error err ->
    status_json
      ~root
      ~saved_env
      ~effective_roots:[]
      ~status:Read_error
      ~configured:true
      ~env_names:[]
      ~file_entries:[]
      ~error:(Some err)
      ~next_action:"fix keeper secret roots"
  | Ok roots ->
    let env_entries = merge_env_entries roots in
    let file_entries = merge_file_entries roots in
    let status =
      if not (any_configured roots)
      then Absent
      else if env_entries = [] && file_entries = []
      then Empty
      else Ready
    in
    let next_action =
      match status with
      | Ready -> "none"
      | Absent ->
        "create "
        ^ root
        ^ "/env and/or "
        ^ root
        ^ "/files, or configure "
        ^ (base_secret_root_info ~base_path).root
      | Empty | Read_error -> "add entries under env/ and/or files/"
    in
    status_json
      ~root
      ~saved_env
      ~effective_roots:roots
      ~status
      ~configured:(any_configured roots)
      ~env_names:(List.map fst env_entries)
      ~file_entries
      ~error:None
      ~next_action
;;

let rec ensure_dir path =
  if path = "" || path = "." || path = "/" || Sys.file_exists path
  then ()
  else (
    let parent = Filename.dirname path in
    if parent <> path then ensure_dir parent;
    try Unix.mkdir path 0o700 with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> ())
;;

let unix_error_message err fn arg =
  Printf.sprintf
    "%s%s%s"
    (Unix.error_message err)
    (if String.equal fn "" then "" else ": " ^ fn)
    (if String.equal arg "" then "" else " " ^ arg)
;;

let ensure_secret_directory ~label path =
  try
    ensure_dir path;
    if not (is_directory path)
    then Error (Printf.sprintf "keeper secret %s path is not a directory: %s" label path)
    else (
      match lstat path with
      | Error _ as err -> err
      | Ok st ->
        (match st.Unix.st_kind with
         | Unix.S_LNK ->
           Error
             (Printf.sprintf
                "keeper secret %s path must not be a symlink: %s"
                label
                path)
         | Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Ok ()))
  with
  | Sys_error msg -> Error msg
  | Unix.Unix_error (err, fn, arg) -> Error (unix_error_message err fn arg)
;;

let validate_env_entry_target path =
  try
    let st = Unix.lstat path in
    match st.Unix.st_kind with
    | Unix.S_REG -> Ok ()
    | Unix.S_LNK ->
      Error
        (Printf.sprintf "keeper secret env entry must not be a symlink: %s" path)
    | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Error
        (Printf.sprintf
           "keeper secret env entry must be a regular file: %s"
           path)
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | Unix.Unix_error (err, fn, arg) -> Error (unix_error_message err fn arg)
;;

let reject_base_keeper_scope_mutation ~keeper_name ~scope =
  if String.equal keeper_name "base" && scope = Keeper_secret
  then Error "keeper-scope secret mutation is not permitted for the reserved 'base' keeper"
  else Ok ()
;;

let env_entry_as_stored ~name ~value =
  let name = String.trim name in
  if not (valid_env_name name)
  then Error (Printf.sprintf "invalid keeper secret env name: %s" name)
  else
    validate_env_value ~path:name (strip_one_final_newline value)
    |> Result.map (fun value -> name, value)
;;

let save_secret_file ~create_only path value =
  if create_only
  then
    Fs_compat.create_file_atomic_staged path value
    |> Result.map_error Fs_compat.atomic_replace_failure_to_string
  else Fs_compat.save_file_atomic path value
;;

let write_env_entry ~create_only ~base_path ~keeper_name ~scope ~name ~value =
  match reject_base_keeper_scope_mutation ~keeper_name ~scope with
  | Error _ as err -> err
  | Ok () ->
      match env_entry_as_stored ~name ~value with
      | Error _ as err -> err
      | Ok (name, value) ->
        let info = secret_root_info_for_scope ~base_path ~keeper_name scope in
        let env_root = Filename.concat info.root "env" in
        (* A file beside a reference of the same name refuses every Keeper
           above the scope, so the write is refused here instead. *)
        let named_by_reference =
          match load_scope_refs info.root with
          | Ok refs -> Ok (List.mem_assoc name refs)
          | Error _ as err -> err
        in
        (match
           Result.bind named_by_reference (fun named ->
             if named
             then
               Error
                 (Printf.sprintf
                    "keeper secret %s is a reference in %s; change it there"
                    name
                    (Filename.concat info.root Keeper_secret_ref.refs_file_name))
             else ensure_secret_directory ~label:"root" info.root)
         with
         | Error _ as err -> err
         | Ok () ->
           (match ensure_secret_directory ~label:"env" env_root with
            | Error _ as err -> err
            | Ok () ->
              let path = Filename.concat env_root name in
              (match validate_env_entry_target path with
               | Error _ as err -> err
               | Ok () ->
                 (match save_secret_file ~create_only path value with
                  | Error _ as err -> err
                  | Ok () ->
                    (try
                       Unix.chmod path 0o600;
                       Ok ()
                     with
                     | Unix.Unix_error (err, fn, arg) ->
                       Error (unix_error_message err fn arg))))))
;;

let set_env_entry = write_env_entry ~create_only:false
let create_env_entry = write_env_entry ~create_only:true

let save_references ?(create_only = false) ~base_path ~keeper_name ~scope text =
  let ( let* ) = Result.bind in
  let* () = reject_base_keeper_scope_mutation ~keeper_name ~scope in
  let root = (secret_root_info_for_scope ~base_path ~keeper_name scope).root in
  let* refs = Keeper_secret_ref.parse_refs_file text in
  let* files = load_env_entries (Filename.concat root "env") in
  let* () =
    match
      List.find_opt
        (fun (name, (_ : Keeper_secret_ref.One_password_ref.t)) ->
          (not (valid_env_name name)) || List.mem_assoc name files)
        refs
    with
    | Some (name, _) ->
      Error (Printf.sprintf "%s is not a secret env name, or has a value in env already" name)
    | None -> Ok ()
  in
  let* () = ensure_secret_directory ~label:"root" root in
  let path = Filename.concat root Keeper_secret_ref.refs_file_name in
  let* () = validate_env_entry_target path in
  let* () = save_secret_file ~create_only path text in
  match Unix.chmod path 0o600 with
  | () -> Ok ()
  | exception Unix.Unix_error (error, fn, arg) -> Error (unix_error_message error fn arg)
;;

let delete_env_entry ~base_path ~keeper_name ~scope ~name =
  match reject_base_keeper_scope_mutation ~keeper_name ~scope with
  | Error _ as err -> err
  | Ok () ->
    let name = String.trim name in
    if not (valid_env_name name)
    then Error (Printf.sprintf "invalid keeper secret env name: %s" name)
    else
      let info = secret_root_info_for_scope ~base_path ~keeper_name scope in
    if not (path_exists info.root)
    then Ok ()
    else
      match ensure_secret_directory ~label:"root" info.root with
      | Error _ as err -> err
      | Ok () ->
        let env_root = Filename.concat info.root "env" in
        if not (path_exists env_root)
        then Ok ()
        else (
          match ensure_secret_directory ~label:"env" env_root with
          | Error _ as err -> err
          | Ok () ->
            let path = Filename.concat env_root name in
            (match validate_env_entry_target path with
             | Error _ as err -> err
             | Ok () ->
               (try
                  if path_exists path then Sys.remove path;
                  Ok ()
                with
                | Sys_error msg -> Error msg
                | Unix.Unix_error (err, fn, arg) ->
                  Error (unix_error_message err fn arg))))
;;

let file_rel_components_of_container_path container_path =
  let path = String.trim container_path in
  if String.equal path ""
  then Error "keeper secret file path is required"
  else if contains_char path '\000'
  then Error "keeper secret file path must not contain NUL"
  else if not (String.starts_with ~prefix:"/" path)
  then Error "keeper secret file path must be absolute"
  else
    let components =
      match String.split_on_char '/' path with
      | "" :: rest -> rest
      | parts -> parts
    in
    if components = []
    then Error "keeper secret file path must not be root"
    else
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | component :: rest ->
          if not (valid_rel_component component)
          then
            Error
              (Printf.sprintf
                 "invalid keeper secret file path component: %s"
                 component)
          else loop (component :: acc) rest
      in
      loop [] components
;;

let path_of_components root components =
  List.fold_left Filename.concat root components
;;

let parent_components components =
  match List.rev components with
  | [] -> []
  | _file :: parents_rev -> List.rev parents_rev
;;

let ensure_secret_directory_chain ~label root components =
  match ensure_secret_directory ~label root with
  | Error _ as err -> err
  | Ok () ->
    let rec loop current = function
      | [] -> Ok ()
      | component :: rest ->
        let next = Filename.concat current component in
        (match ensure_secret_directory ~label next with
         | Error _ as err -> err
         | Ok () -> loop next rest)
    in
    loop root components
;;

let existing_secret_directory ~label path =
  try
    let st = Unix.lstat path in
    match st.Unix.st_kind with
    | Unix.S_DIR -> Ok true
    | Unix.S_LNK ->
      Error
        (Printf.sprintf
           "keeper secret %s path must not be a symlink: %s"
           label
           path)
    | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Error (Printf.sprintf "keeper secret %s path is not a directory: %s" label path)
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | Unix.Unix_error (err, fn, arg) -> Error (unix_error_message err fn arg)
;;

let existing_secret_directory_chain ~label root components =
  match existing_secret_directory ~label root with
  | Error _ as err -> err
  | Ok false -> Ok false
  | Ok true ->
    let rec loop current = function
      | [] -> Ok true
      | component :: rest ->
        let next = Filename.concat current component in
        (match existing_secret_directory ~label next with
         | Error _ as err -> err
         | Ok false -> Ok false
         | Ok true -> loop next rest)
    in
    loop root components
;;

let validate_file_entry_target path =
  try
    let st = Unix.lstat path in
    match st.Unix.st_kind with
    | Unix.S_REG -> Ok ()
    | Unix.S_LNK ->
      Error
        (Printf.sprintf "keeper secret file entry must not be a symlink: %s" path)
    | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Error
        (Printf.sprintf
           "keeper secret file entry must be a regular file: %s"
           path)
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | Unix.Unix_error (err, fn, arg) -> Error (unix_error_message err fn arg)
;;

let file_entry_components ~container_path ~value =
  if contains_char value '\000'
  then Error "keeper secret file value must not contain NUL"
  else file_rel_components_of_container_path container_path
;;

let file_entry_as_stored ~container_path ~value =
  file_entry_components ~container_path ~value |> Result.map container_path_of_rel
;;

type entry =
  | Env_entry of string
  | File_entry of string

(* The file system answers, not the listing: on one that ignores letter case
   another spelling of a name is the same file. *)
let holds_entry ~base_path ~keeper_name ~scope entry =
  let root = (secret_root_info_for_scope ~base_path ~keeper_name scope).root in
  match entry with
  | Env_entry name -> Ok (path_exists (Filename.concat (Filename.concat root "env") name))
  | File_entry container_path ->
    file_rel_components_of_container_path container_path
    |> Result.map (fun components ->
      path_exists (path_of_components (Filename.concat root "files") components))
;;

let write_file_entry ~create_only ~base_path ~keeper_name ~scope ~container_path ~value =
  match reject_base_keeper_scope_mutation ~keeper_name ~scope with
  | Error _ as err -> err
  | Ok () ->
      match file_entry_components ~container_path ~value with
      | Error _ as err -> err
      | Ok components ->
        let info = secret_root_info_for_scope ~base_path ~keeper_name scope in
        let files_root = Filename.concat info.root "files" in
        let parent_components = parent_components components in
        (match ensure_secret_directory ~label:"root" info.root with
         | Error _ as err -> err
         | Ok () ->
           (match ensure_secret_directory ~label:"files" files_root with
            | Error _ as err -> err
            | Ok () ->
              (match
                 ensure_secret_directory_chain
                   ~label:"files"
                   files_root
                   parent_components
               with
               | Error _ as err -> err
               | Ok () ->
                 let path = path_of_components files_root components in
                 (match validate_file_entry_target path with
                  | Error _ as err -> err
                  | Ok () ->
                    (match save_secret_file ~create_only path value with
                     | Error _ as err -> err
                     | Ok () ->
                       (try
                          Unix.chmod path 0o600;
                          Ok ()
                        with
                        | Unix.Unix_error (err, fn, arg) ->
                          Error (unix_error_message err fn arg)))))))
;;

let set_file_entry = write_file_entry ~create_only:false
let create_file_entry = write_file_entry ~create_only:true

let read_file_entry ~base_path ~keeper_name ~scope ~container_path =
  match file_rel_components_of_container_path container_path with
  | Error _ as err -> err
  | Ok components ->
    let info = secret_root_info_for_scope ~base_path ~keeper_name scope in
    let path =
      List.fold_left Filename.concat (Filename.concat info.root "files") components
    in
    (match reject_symlink ~kind:File_source path with
     | Error _ as err -> err
     | Ok st ->
       (match st.Unix.st_kind with
        | Unix.S_REG ->
          (try Ok (Some (In_channel.with_open_bin path In_channel.input_all)) with
           | Sys_error message -> Error message)
        | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO
        | Unix.S_SOCK ->
          Error
            (Printf.sprintf "keeper secret file is not a regular file: %s" path)))
    |> function
    (* Absent is not an error: a Keeper that never attached has no file, and
       reading that as a failure would make "not set up" look like "broken". *)
    | Error _ when not (Sys.file_exists path) -> Ok None
    | (Ok _ | Error _) as other -> other
;;

let delete_file_entry ~base_path ~keeper_name ~scope ~container_path =
  match reject_base_keeper_scope_mutation ~keeper_name ~scope with
  | Error _ as err -> err
  | Ok () ->
    match file_rel_components_of_container_path container_path with
    | Error _ as err -> err
    | Ok components ->
      let info = secret_root_info_for_scope ~base_path ~keeper_name scope in
    let files_root = Filename.concat info.root "files" in
    let parent_components = parent_components components in
    (match existing_secret_directory ~label:"root" info.root with
     | Error _ as err -> err
     | Ok false -> Ok ()
     | Ok true ->
       (match existing_secret_directory ~label:"files" files_root with
        | Error _ as err -> err
        | Ok false -> Ok ()
        | Ok true ->
          (match
             existing_secret_directory_chain
               ~label:"files"
               files_root
               parent_components
           with
           | Error _ as err -> err
           | Ok false -> Ok ()
           | Ok true ->
             let path = path_of_components files_root components in
             (match validate_file_entry_target path with
              | Error _ as err -> err
              | Ok () ->
                (try
                   if path_exists path then Sys.remove path;
                   Ok ()
                 with
                 | Sys_error msg -> Error msg
                 | Unix.Unix_error (err, fn, arg) ->
                   Error (unix_error_message err fn arg))))))
;;

let private_tmp_dir ~base_path =
  let dir = Config_dir_resolver.tmp_dir ~base_path in
  ensure_dir dir;
  if not (Sys.is_directory dir)
  then
    raise
      (Failure
         (Printf.sprintf "keeper private tmp path is not a directory: %s" dir));
  dir
;;

let write_env_file ~base_path ~container_name entries =
  if entries = []
  then Ok None
  else
    let tmp_dir = private_tmp_dir ~base_path in
    let prefix =
      "masc_keeper_secret_env_"
      ^ Workspace_utils.safe_filename container_name
      ^ "_"
    in
    try
      let path, oc =
        Filename.open_temp_file
          ~temp_dir:tmp_dir
          ~mode:[ Open_wronly; Open_binary ]
          ~perms:0o600
          prefix
          ".env"
      in
      try
        Fun.protect
          ~finally:(fun () -> close_out_noerr oc)
          (fun () ->
             List.iter
               (fun (name, value) ->
                  output_string oc name;
                  output_char oc '=';
                  output_string oc value;
                  output_char oc '\n')
               entries);
        Ok (Some path)
      with
      | exn ->
        (try if Sys.file_exists path then Sys.remove path with
         | Sys_error _ | Unix.Unix_error _ -> ());
        raise exn
    with
    | Sys_error msg -> Error msg
    | Unix.Unix_error (err, fn, arg) ->
      Error
        (Printf.sprintf
           "%s%s%s"
           (Unix.error_message err)
           (if String.equal fn "" then "" else ": " ^ fn)
           (if String.equal arg "" then "" else " " ^ arg))
;;

let cleanup_files paths =
  List.iter
    (fun path ->
       try if Sys.file_exists path then Sys.remove path with
       | Sys_error msg ->
         Log.Keeper.warn "Failed to remove projected secret file during cleanup: %s (Sys_error: %s)" path msg
       | Unix.Unix_error (err, fn, arg) ->
         let msg = unix_error_message err fn arg in
         Log.Keeper.warn "Failed to remove projected secret file during cleanup: %s (Unix_error: %s)" path msg)
    paths
;;

let local_env_for_keeper ?host_env ~base_path ~keeper_name () =
  match load_secret_roots ~base_path ~keeper_name with
  | Error _ as err -> err
  | Ok roots ->
    let env_entries = merge_env_entries roots in
    let base = local_base_host_env ?host_env () in
    Ok (Some (overlay_env_entries base env_entries))
;;

(* The env half of [load_secret_root]: the same root checks, without walking
   [files/], which a carrier that sends env alone never reads. *)
let load_env_root ?only info =
  let root = info.root in
  if not (path_exists root)
  then Ok []
  else if not (is_directory root)
  then Error (Printf.sprintf "keeper secret root is not a directory: %s" root)
  else
    match reject_symlink ~kind:File_source root with
    | Error detail -> Error detail
    | Ok _ -> load_scope_env_entries ?only root
;;

let env_entries ?only ~base_path ~keeper_name () =
  let rec overlay acc = function
    | [] -> Ok acc
    | info :: rest ->
      (match load_env_root ?only info with
       | Error detail -> Error detail
       | Ok entries -> overlay (overlay_by_key fst acc entries) rest)
  in
  overlay [] (secret_roots ~base_path ~keeper_name)
;;

let env_entries_for_keeper ~base_path ~keeper_name = env_entries ~base_path ~keeper_name ()

(* Every file of both scopes is stated and read before [names] are kept, and a
   Keeper's commands and its connected tools ask again and again. *)
let env_entries_named ~base_path ~keeper_name ~names =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    env_entries ~only:names ~base_path ~keeper_name ())
;;

(* The Keeper named base has no scope of its own: its directory is the shared
   one, which every Keeper reads. *)
let env_entry_in_scope ~base_path ~keeper_name ~scope name =
  if String.equal (keeper_secret_dir keeper_name) shared_scope_dirname && scope = Keeper_secret
  then Ok None
  else
    load_env_root ~only:[ name ] (secret_root_info_for_scope ~base_path ~keeper_name scope)
    |> Result.map (List.assoc_opt name)
;;

let docker_args_for_keeper ~base_path ~keeper_name ~container_name () =
  match load_secret_roots ~base_path ~keeper_name with
  | Error _ as err -> err
  | Ok roots ->
    let env_entries = merge_env_entries roots in
    let file_entries = merge_file_entries roots in
    (match write_env_file ~base_path ~container_name env_entries with
     | Error _ as err -> err
     | Ok env_file ->
       let env_args =
         match env_file with
         | None -> []
         | Some path -> [ "--env-file"; path ]
       in
       let file_args =
         file_entries
         |> List.concat_map (fun (host, container) ->
           [ "-v"; host ^ ":" ^ container ^ ":ro" ])
       in
       let cleanup_paths =
         match env_file with
         | None -> []
         | Some path -> [ path ]
       in
       let cleanup () = cleanup_files cleanup_paths in
       Ok { docker_args = env_args @ file_args; cleanup })
;;

type ref_scope_error =
  { scope_root : string
  ; reason : string
  }

(* Every scope under [.masc/secrets]: base and each Keeper's. A scope whose
   [refs.toml] does not load is reported and read no further; the Keepers
   above it are refused by [load_scope_env_entries] with the same reason. *)
let read_refs_at_start ~base_path ~on_read =
  let dir = Filename.concat (Common.masc_dir_from_base_path ~base_path) secrets_dirname in
  let roots =
    if not (path_exists dir)
    then Ok []
    else
      Result.map
        (List.filter_map (fun name ->
           let root = Filename.concat dir name in
           match reject_symlink ~kind:File_source root with
           | Ok { Unix.st_kind = Unix.S_DIR; _ } -> Some root
           | Ok
               { Unix.st_kind =
                   Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
               ; _
               }
           | Error _ -> None))
        (list_dir_sorted dir)
  in
  match roots with
  | Error reason ->
    Keeper_secret_ref.empty_summary, [ { scope_root = dir; reason } ]
  | Ok roots ->
    let scopes, errors =
      List.partition_map
        (fun root ->
           match load_scope_refs root with
           | Ok refs -> Either.Left (root, refs)
           | Error reason -> Either.Right { scope_root = root; reason })
        roots
    in
    Keeper_secret_ref.read_scopes ~base_path ~secrets_dir:dir ~on_read scopes, errors
;;

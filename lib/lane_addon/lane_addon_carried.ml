open Result.Syntax

type id =
  | Candle_appraiser | Dos_machine_host | Msx_machine_host | Webhook | Camera | Operator_quiz
  | Signal_triggers

let all =
  [Candle_appraiser; Dos_machine_host; Msx_machine_host; Webhook; Camera; Operator_quiz; Signal_triggers]

let name = function
  | Candle_appraiser -> "candle-appraiser"
  | Dos_machine_host -> "dos-machine-host"
  | Msx_machine_host -> "msx-machine-host"
  | Webhook -> "webhook"
  | Camera -> "camera"
  | Operator_quiz -> "operator-quiz"
  | Signal_triggers -> "signal-triggers"

let of_name value = List.find_opt (fun id -> String.equal (name id) value) all

type file = { path : string; contents : string }

let by_path a b = String.compare a.path b.path

(* ocaml-crunch lists every file it wrote, so [read] answers each listed path. *)
let files_of file_list read =
  List.filter_map (fun path -> Option.map (fun contents -> { path; contents }) (read path)) file_list
  |> List.sort by_path

let package_files = function
  | Candle_appraiser -> files_of Embedded_candle_appraiser.file_list Embedded_candle_appraiser.read
  | Dos_machine_host -> files_of Embedded_dos_machine_host.file_list Embedded_dos_machine_host.read
  | Msx_machine_host -> files_of Embedded_msx_machine_host.file_list Embedded_msx_machine_host.read
  | Webhook -> files_of Embedded_webhook.file_list Embedded_webhook.read
  | Camera -> files_of Embedded_camera.file_list Embedded_camera.read
  | Operator_quiz -> files_of Embedded_operator_quiz.file_list Embedded_operator_quiz.read
  | Signal_triggers -> files_of Embedded_signal_triggers.file_list Embedded_signal_triggers.read

let shared_files = files_of Embedded_exact_worker_shared.file_list Embedded_exact_worker_shared.read

(* Length-prefixed, so no two different file lists encode alike. *)
let digest files =
  let buffer = Buffer.create 65536 in
  List.iter (fun file ->
      Buffer.add_string buffer file.path;
      Buffer.add_char buffer '\000';
      Buffer.add_string buffer (string_of_int (String.length file.contents));
      Buffer.add_char buffer '\000';
      Buffer.add_string buffer file.contents)
    files;
  Agent_core_sha256.(to_hex (digest_string (Buffer.contents buffer)))

let candle_appraiser_package_digest = digest (package_files Candle_appraiser)
let dos_machine_host_package_digest = digest (package_files Dos_machine_host)
let msx_machine_host_package_digest = digest (package_files Msx_machine_host)
let webhook_package_digest = digest (package_files Webhook)
let camera_package_digest = digest (package_files Camera)
let operator_quiz_package_digest = digest (package_files Operator_quiz)
let signal_triggers_package_digest = digest (package_files Signal_triggers)

let package_digest = function
  | Candle_appraiser -> candle_appraiser_package_digest
  | Dos_machine_host -> dos_machine_host_package_digest
  | Msx_machine_host -> msx_machine_host_package_digest
  | Webhook -> webhook_package_digest
  | Camera -> camera_package_digest
  | Operator_quiz -> operator_quiz_package_digest
  | Signal_triggers -> signal_triggers_package_digest

(* How many hex digits of {!package_digest} a folder name keeps. *)
let folder_digest_length = 12

(* The DOS and MSX source folders also hold a container manifest, lane.toml,
   that this server does not carry. *)
let manifest_name = function
  | Candle_appraiser | Webhook | Camera | Operator_quiz | Signal_triggers -> "lane.toml"
  | Dos_machine_host | Msx_machine_host -> "lane.host.toml"

let one_segment value =
  value <> "" && value <> Filename.current_dir_name && value <> Filename.parent_dir_name
  && not (String.contains value '/') && not (String.contains value '\000')

let manifest id =
  let manifest_name = manifest_name id in
  match List.find_opt (fun file -> String.equal file.path manifest_name) (package_files id) with
  | None -> Error (name id ^ " carries no " ^ manifest_name)
  | Some manifest ->
    match Otoml.Parser.from_string_result manifest.contents with
    | Error message -> Error message
    | Ok (Otoml.TomlTable fields as document) -> Ok (document, fields)
    | Ok ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
         | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
         | Otoml.TomlTableArray _ ) -> Error (manifest_name ^ " requires a TOML table")

let revision id =
  let* _, fields = manifest id in
  match List.assoc_opt "revision" fields with
  | Some (Otoml.TomlString revision) when one_segment revision -> Ok revision
  | Some (Otoml.TomlString revision) -> Error (Printf.sprintf "revision %S is not one path segment" revision)
  | None | Some ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
                | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
                | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
                | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ) ->
    Error "revision requires a string"

let runs_on_host id =
  let* document, _ = manifest id in
  let+ kind = Lane_addon_manifest.execution_kind document in
  match kind with
  | Lane_addon_manifest.Host_runtime -> true
  | Lane_addon_manifest.Container_runtime _ -> false

(* Every install puts masc-addon-worker beside masc, from the same build
   (add-on OCaml RFC #60623 §3), so a package it runs never meets an older
   worker. The DOS and MSX workers are installed only on request. Candle
   Appraiser runs in a container. *)
let needs_host_packages = function
  | Dos_machine_host | Msx_machine_host -> true
  | Candle_appraiser | Webhook | Camera | Operator_quiz | Signal_triggers -> false

let folder ~packages id =
  let+ revision = revision id in
  Filename.concat packages
    (String.concat "-" [name id; revision; String.sub (package_digest id) 0 folder_digest_length])

type installation_error =
  | Not_installed of { folder : string }
  | Differs of { folder : string; detail : string }
  | Carried_package_invalid of string

type placed = Absent | Unusable of string | Files of file list

let io_detail = function
  | Unix.Unix_error (error, call, arg) -> call ^ " " ^ arg ^ ": " ^ Unix.error_message error
  | Sys_error message -> message
  | exn -> raise exn

(* Every regular file under [folder], relative to it, in path order. *)
let read_placed_tracked folder =
  let tracked = ref [] in
  let rec walk relative files =
    let path = if relative = "" then folder else Filename.concat folder relative in
    let* stat = try Ok (Unix.lstat path) with Unix.Unix_error _ as exn -> Error (io_detail exn) in
    tracked := (path, File_version_cache.Strict.version_of_stats stat) :: !tracked;
    match stat.Unix.st_kind with
    | Unix.S_REG ->
      let+ contents =
        try Ok (In_channel.with_open_bin path In_channel.input_all)
        with (Sys_error _ | Unix.Unix_error _) as exn -> Error (io_detail exn) in
      { path = relative; contents } :: files
    | Unix.S_DIR ->
      let* entries = try Ok (Sys.readdir path) with Sys_error _ as exn -> Error (io_detail exn) in
      Array.sort String.compare entries;
      Array.fold_left (fun files entry ->
          let* files = files in
          walk (if relative = "" then entry else Filename.concat relative entry) files)
        (Ok files) entries
    | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
      Error ((if relative = "" then folder else relative) ^ " is not a regular file or directory")
  in
  match (Unix.lstat folder).Unix.st_kind with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Absent, []
  | exception (Unix.Unix_error _ as exn) -> Unusable (io_detail exn), []
  | Unix.S_DIR ->
    (match walk "" [] with
     | Ok files -> Files (List.sort by_path files), List.rev !tracked
     | Error detail -> Unusable detail, [])
  | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
    Unusable (folder ^ " is not a directory"), []

let read_placed folder = fst (read_placed_tracked folder)

type cached_installed = {
  tracked : (string * File_version_cache.Strict.version) list;
  manifest_path : string;
}

let installed_cache_max_entries = 16
let installed_cache_mu = Stdlib.Mutex.create ()
let installed_cache : (string * id, cached_installed) Hashtbl.t = Hashtbl.create 4
let installed_cache_gen = Atomic.make 0

let forget_installed_cache ~folder ~id =
  Stdlib.Mutex.protect installed_cache_mu (fun () ->
    Atomic.incr installed_cache_gen;
    Hashtbl.remove installed_cache (folder, id))

let tracked_entries_match tracked =
  List.for_all
    (fun (path, expected) ->
       match File_version_cache.Strict.lstat_any path with
       | Some current -> File_version_cache.Strict.same_version expected current
       | None -> false)
    tracked

let rec first_difference carried placed =
  match carried, placed with
  | [], [] -> None
  | file :: _, [] -> Some ("missing " ^ file.path)
  | [], file :: _ -> Some ("unexpected " ^ file.path)
  | carried_file :: carried_rest, placed_file :: placed_rest ->
    let order = String.compare carried_file.path placed_file.path in
    if order < 0 then Some ("missing " ^ carried_file.path)
    else if order > 0 then Some ("unexpected " ^ placed_file.path)
    else if not (String.equal carried_file.contents placed_file.contents)
    then Some (carried_file.path ^ " has other bytes")
    else first_difference carried_rest placed_rest

let installed_manifest ~packages id =
  match folder ~packages id with
  | Error detail -> Error (Carried_package_invalid detail)
  | Ok folder ->
    let key = folder, id in
    let cached =
      Stdlib.Mutex.protect installed_cache_mu (fun () ->
        Hashtbl.find_opt installed_cache key)
    in
    (match cached with
     | Some entry when tracked_entries_match entry.tracked -> Ok entry.manifest_path
     | Some _ | None ->
       let gen_before = Atomic.get installed_cache_gen in
       match read_placed_tracked folder with
       | Absent, _ ->
         Stdlib.Mutex.protect installed_cache_mu (fun () ->
           Hashtbl.remove installed_cache key);
         Error (Not_installed { folder })
       | Unusable detail, _ ->
         Stdlib.Mutex.protect installed_cache_mu (fun () ->
           Hashtbl.remove installed_cache key);
         Error (Differs { folder; detail })
       | Files placed, tracked ->
         match first_difference (package_files id) placed with
         | None ->
           let manifest_path = Filename.concat folder (manifest_name id) in
           if Int.equal (Atomic.get installed_cache_gen) gen_before
              && tracked <> []
              && tracked_entries_match tracked
           then
             Stdlib.Mutex.protect installed_cache_mu (fun () ->
               if Int.equal (Atomic.get installed_cache_gen) gen_before
               then (
                 if not (Hashtbl.mem installed_cache key)
                    && Hashtbl.length installed_cache >= installed_cache_max_entries
                 then Hashtbl.clear installed_cache;
                 Hashtbl.replace installed_cache key { tracked; manifest_path }));
           Ok manifest_path
         | Some detail ->
           Stdlib.Mutex.protect installed_cache_mu (fun () ->
             Hashtbl.remove installed_cache key);
           Error (Differs { folder; detail }))

(* A package that runs on the host is written only by an install that put its
   worker beside MASC (RFC server-carries-its-machine-addon-packages 3.4). *)
let setup_command id =
  if needs_host_packages id
  then "masc carried-addon-setup --host-packages writes it from an install that puts its worker beside masc"
  else "masc carried-addon-setup writes it"

let installation_error_to_string id = function
  | Not_installed { folder } ->
    Printf.sprintf "the %s package this server carries is not installed: %s does not exist; %s"
      (name id) folder (setup_command id)
  | Differs { folder; detail } ->
    Printf.sprintf "%s is not the %s package this server carries: %s" folder (name id) detail
  | Carried_package_invalid detail ->
    Printf.sprintf "the %s package this server carries has no usable revision: %s" (name id) detail

type folder_outcome = Written | Already_installed

type install_error =
  | Folder_differs of { folder : string; detail : string }
  | Folder_unwritable of { folder : string; reason : string }
  | No_usable_revision of string

(* Readable by the container's user, as the folders operators copied by hand. *)
let folder_permissions = 0o755
let file_permissions = 0o644

let rec ensure_subdir ~root dir =
  if String.equal dir root then ()
  else
    let parent = Filename.dirname dir in
    if String.equal parent dir then ()
    else
      let within_root =
        if String.equal root Filename.dir_sep
        then String.starts_with ~prefix:Filename.dir_sep dir
        else String.starts_with ~prefix:(root ^ Filename.dir_sep) dir
      in
      if not within_root then
        raise (Sys_error (Printf.sprintf "carried package directory %s escapes %s" dir root))
      else (
        ensure_subdir ~root parent;
        (match Unix.mkdir dir folder_permissions with
         | () -> ()
         | exception Unix.Unix_error (Unix.EEXIST, _, _) ->
           let stat = Unix.lstat dir in
           if stat.Unix.st_kind <> Unix.S_DIR then
             raise (Sys_error (dir ^ " is not a directory")));
        Unix.chmod dir folder_permissions)

let write_files root files =
  let root =
    if String.length root > 1 && Filename.check_suffix root Filename.dir_sep
    then String.sub root 0 (String.length root - 1)
    else root
  in
  List.iter (fun file ->
      let path = Filename.concat root file.path in
      ensure_subdir ~root (Filename.dirname path);
      Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel file.contents);
      Unix.chmod path file_permissions)
    files

let leave_behind staged =
  match Fs_compat.remove_tree staged with
  | () -> None
  | exception ((Unix.Unix_error _ | Sys_error _) as exn) ->
    Some (staged ^ " was left behind: " ^ io_detail exn)

let install ~packages id =
  match folder ~packages id with
  | Error detail -> Error (No_usable_revision detail)
  | Ok folder ->
    forget_installed_cache ~folder ~id;
    Fun.protect
      ~finally:(fun () -> forget_installed_cache ~folder ~id)
      (fun () ->
        let manifest = Filename.concat folder (manifest_name id) in
        let placed () = match read_placed folder with
          | Absent -> Error (Folder_unwritable { folder; reason = "it does not exist after it was written" })
          | Unusable detail -> Error (Folder_differs { folder; detail })
          | Files files ->
            (match first_difference (package_files id) files with
             | None -> Ok (manifest, Already_installed)
             | Some detail -> Error (Folder_differs { folder; detail })) in
        match read_placed folder with
        | Unusable _ | Files _ -> placed ()
        | Absent ->
          (* Written beside the folder and renamed into place: rename does not
             replace a folder that holds files, so a folder written meanwhile
             is compared instead. *)
          let staged = Filename.concat packages
              (Printf.sprintf ".%s.%s.staged" (Filename.basename folder) (Random_id.uuid_v7 ())) in
          match
            Fs_compat.mkdir_p packages;
            Unix.mkdir staged folder_permissions;
            Unix.chmod staged folder_permissions;
            write_files staged (package_files id);
            Unix.rename staged folder
          with
          | () -> Ok (manifest, Written)
          | exception Unix.Unix_error ((Unix.EEXIST | Unix.ENOTEMPTY), "rename", _) ->
            (match leave_behind staged with
             | None -> placed ()
             | Some reason -> Error (Folder_unwritable { folder; reason }))
          | exception ((Unix.Unix_error _ | Sys_error _) as exn) ->
            let reason = match leave_behind staged with
              | None -> io_detail exn
              | Some left -> io_detail exn ^ "; " ^ left in
            Error (Folder_unwritable { folder; reason }))

let install_error_to_string id = function
  | Folder_differs { folder; detail } ->
    Printf.sprintf "%s is not the %s package this server carries: %s; it is left as it is"
      folder (name id) detail
  | Folder_unwritable { folder; reason } ->
    Printf.sprintf "the %s package was not written to %s: %s" (name id) folder reason
  | No_usable_revision detail ->
    Printf.sprintf "the %s package this server carries has no usable revision: %s" (name id) detail

let image_label = "masc.lane.carried.digest"

let dockerfile_name = "Dockerfile"

type image = { inputs : file list; image_digest : string }

let image_of id =
  match List.filter (fun file -> String.equal file.path dockerfile_name) (package_files id) with
  | [] -> None
  | dockerfile ->
    let inputs = List.sort by_path (dockerfile @ shared_files) in
    Some { inputs; image_digest = digest inputs }

let candle_appraiser_image = image_of Candle_appraiser
let dos_machine_host_image = image_of Dos_machine_host
let msx_machine_host_image = image_of Msx_machine_host
let webhook_image = image_of Webhook
let camera_image = image_of Camera
let operator_quiz_image = image_of Operator_quiz
let signal_triggers_image = image_of Signal_triggers

let image = function
  | Candle_appraiser -> candle_appraiser_image
  | Dos_machine_host -> dos_machine_host_image
  | Msx_machine_host -> msx_machine_host_image
  | Webhook -> webhook_image
  | Camera -> camera_image
  | Operator_quiz -> operator_quiz_image
  | Signal_triggers -> signal_triggers_image

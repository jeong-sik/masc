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
  | Unverified of { folder : string; detail : string }
  | Carried_package_invalid of string

module Files = Lane_addon_package_files

type installation = {
  manifest_path : string;
  inputs : Files.t list;
}

let io_detail = function
  | Unix.Unix_error (error, call, arg) -> call ^ " " ^ arg ^ ": " ^ Unix.error_message error
  | Sys_error message -> message
  | exn -> raise exn

let inspect folder id =
  match Unix.lstat folder with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error (Not_installed {folder})
  | exception (Unix.Unix_error _ as exn) -> Error (Unverified {folder; detail = io_detail exn})
  | stat when stat.st_kind <> Unix.S_DIR ->
      Error (Differs {folder; detail = folder ^ " is not a directory"})
  | _ ->
      let expected = List.map (fun file -> file.path, file.contents) (package_files id) in
      let* inputs = Files.verify_tree ~path:folder expected
        |> Result.map_error (function
          | Files.Differs detail -> Differs {folder; detail}
          | Files.Unreadable detail -> Unverified {folder; detail}) in
      if Files.current inputs then
        Ok {manifest_path = Filename.concat folder (manifest_name id); inputs}
      else Error (Unverified {folder; detail = "package changed while reading"})

let installed_cache_max_entries = 16
let installed_cache_mu = Stdlib.Mutex.create ()
let installed_cache : (string * id, installation) Hashtbl.t = Hashtbl.create 4

let observe_installed ~packages id =
  let* folder = folder ~packages id |> Result.map_error (fun detail -> Carried_package_invalid detail) in
  let key = folder, id in
  let cached = Stdlib.Mutex.protect installed_cache_mu (fun () ->
    Hashtbl.find_opt installed_cache key) in
  match cached with
  | Some entry when Files.composable entry.inputs -> Ok entry
  | Some _ | None ->
      let+ verified = inspect folder id in
      Stdlib.Mutex.protect installed_cache_mu (fun () ->
        if not (Hashtbl.mem installed_cache key)
           && Hashtbl.length installed_cache >= installed_cache_max_entries
        then Hashtbl.clear installed_cache;
        Hashtbl.replace installed_cache key verified);
      verified

let installed_manifest ~packages id =
  let+ verified = observe_installed ~packages id in
  verified.manifest_path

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
  | Unverified {folder; detail} ->
    Printf.sprintf "cannot confirm the installed %s package in %s: %s" (name id) folder detail
  | Carried_package_invalid detail ->
    Printf.sprintf "the %s package this server carries has no usable revision: %s" (name id) detail

let observe_manifest ~packages id =
  let* installed = observe_installed ~packages id
    |> Result.map_error (fun error ->
        let detail = installation_error_to_string id error in
        match error with
        | Unverified _ -> Lane_addon_manifest.Io_failure detail
        | Not_installed _ | Differs _ | Carried_package_invalid _ ->
            Lane_addon_manifest.Invalid_manifest detail) in
  Lane_addon_manifest.observe_with ~inputs:installed.inputs ~path:installed.manifest_path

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
    let confirm outcome =
      match inspect folder id with
      | Error (Not_installed _) ->
          Error (Folder_unwritable {folder; reason = "it does not exist after it was written"})
      | Error (Differs {detail; _}) -> Error (Folder_differs {folder; detail})
      | Error (Unverified {detail; _}) -> Error (Folder_unwritable {folder; reason = detail})
      | Error (Carried_package_invalid detail) -> Error (No_usable_revision detail)
      | Ok verified -> Ok (verified.manifest_path, outcome) in
    match Unix.lstat folder with
    | _ -> confirm Already_installed
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
        (* Never replace an existing folder, even an empty one created by
           another installer while we prepared the worker. *)
        let staged = Filename.concat packages
          (Printf.sprintf ".%s.%s.staged" (Filename.basename folder) (Random_id.uuid_v7 ())) in
        let* () =
          try Fs_compat.mkdir_p packages; Unix.mkdir staged folder_permissions; Ok ()
          with (Unix.Unix_error _ | Sys_error _) as exn ->
            Error (Folder_unwritable {folder; reason = io_detail exn}) in
        let failed exn =
          let reason = match leave_behind staged with
            | None -> io_detail exn
            | Some left -> io_detail exn ^ "; " ^ left in
          Error (Folder_unwritable {folder; reason}) in
        let* () =
          try
            Unix.chmod staged folder_permissions;
            write_files staged (package_files id);
            Ok ()
          with (Unix.Unix_error _ | Sys_error _) as exn -> failed exn in
        (match Fs_compat.rename_noreplace staged folder with
         | () -> confirm Written
         | exception Unix.Unix_error ((Unix.EEXIST | Unix.ENOTEMPTY), _, _) ->
             (match leave_behind staged with
              | None -> confirm Already_installed
              | Some reason -> Error (Folder_unwritable {folder; reason}))
         | exception ((Unix.Unix_error _ | Sys_error _) as exn) -> failed exn)
    | exception (Unix.Unix_error _ as exn) ->
        Error (Folder_unwritable {folder; reason = io_detail exn})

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

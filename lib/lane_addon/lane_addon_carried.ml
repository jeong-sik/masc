open Result.Syntax

type id =
  | Candle_appraiser | Dos_machine_host | Msx_machine_host | Webhook | Camera | Operator_quiz
  | Signal_triggers | Trpg_table
[@@deriving enumerate]

let all = all_of_id

type file = { path : string; contents : string }

let by_path a b = String.compare a.path b.path

(* ocaml-crunch lists every file it wrote, so [read] answers each listed path. *)
let files_of file_list read =
  List.filter_map (fun path -> Option.map (fun contents -> { path; contents }) (read path)) file_list
  |> List.sort by_path

(* The wire name and the selected embedded files belong together. The
   separately delivered host workers use the host manifest in their source
   tree. All other packages ship with the regular installation. *)
type delivery = Standard | Host_package

let embedded id =
  let bundle name kind entries read = name, kind, files_of entries read in
  match id with
  | Candle_appraiser -> Embedded_candle_appraiser.(bundle "candle-appraiser" Standard file_list read)
  | Dos_machine_host -> Embedded_dos_machine_host.(bundle "dos-machine-host" Host_package file_list read)
  | Msx_machine_host -> Embedded_msx_machine_host.(bundle "msx-machine-host" Host_package file_list read)
  | Webhook -> Embedded_webhook.(bundle "webhook" Standard file_list read)
  | Camera -> Embedded_camera.(bundle "camera" Standard file_list read)
  | Operator_quiz -> Embedded_operator_quiz.(bundle "operator-quiz" Standard file_list read)
  | Signal_triggers -> Embedded_signal_triggers.(bundle "signal-triggers" Standard file_list read)
  | Trpg_table -> Embedded_trpg_table.(bundle "trpg-table" Standard file_list read)

let shared_files = files_of Embedded_exact_worker_shared.file_list Embedded_exact_worker_shared.read

(* Length-prefixed, so no two different file lists encode alike. *)
let digest files =
  let parts = List.concat_map (fun file ->
    [file.path; "\000"; string_of_int (String.length file.contents); "\000"; file.contents]) files in
  Agent_core_sha256.(to_hex (digest_string (String.concat "" parts)))

(* How many hex digits of {!package_digest} a folder name keeps. *)
let folder_digest_length = 12

let one_segment = Fs_compat_internal.Capability_leaf.is_valid

let read_manifest ~name ~manifest_name files =
  match List.find_opt (fun file -> String.equal file.path manifest_name) files with
  | None -> Error (name ^ " carries no " ^ manifest_name)
  | Some manifest ->
    match Otoml.Parser.from_string_result manifest.contents with
    | exception Otoml.Duplicate_key message -> Error message
    | Error message -> Error message
    | Ok (Otoml.TomlTable fields as document) -> Ok (document, fields)
    | Ok ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
         | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
         | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlInlineTable _
         | Otoml.TomlTableArray _ ) -> Error (manifest_name ^ " requires a TOML table")

let read_revision parsed =
  let* _, fields = parsed in
  match List.assoc_opt "revision" fields with
  | Some (Otoml.TomlString revision) when one_segment revision -> Ok revision
  | Some (Otoml.TomlString revision) -> Error (Printf.sprintf "revision %S is not one path segment" revision)
  | None | Some ( Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
                | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
                | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
                | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ ) ->
    Error "revision requires a string"

let read_host_runtime parsed =
  let* document, _ = parsed in
  let+ kind = Lane_addon_manifest.execution_kind document in
  match kind with
  | Lane_addon_manifest.Host_runtime -> true
  | Lane_addon_manifest.Container_runtime _ -> false

let image_label = "masc.lane.carried.digest"

let dockerfile_name = "Dockerfile"

type image = { inputs : file list; image_digest : string }

let image_of files =
  match List.filter (fun file -> String.equal file.path dockerfile_name) files with
  | [] -> None
  | dockerfile ->
    let inputs = List.sort by_path (dockerfile @ shared_files) in
    Some { inputs; image_digest = digest inputs }

type descriptor = {
  name : string;
  delivery : delivery;
  files : file list;
  digest : string;
  manifest : string;
  revision : (string, string) result;
  host : (bool, string) result;
  folder_name : (string, string) result;
  image : image option;
}

(* These files are part of the executable. Keep parse errors local to the
   package that owns them. Installed files are checked separately on use. *)
let describe id =
  let name, delivery, files = embedded id in
  let manifest = match delivery with Standard -> "lane.toml" | Host_package -> "lane.host.toml" in
  let parsed = read_manifest ~name ~manifest_name:manifest files in
  let revision = read_revision parsed in
  let digest = digest files in
  let folder_name =
    let+ revision = revision in
    String.concat "-" [name; revision; String.sub digest 0 folder_digest_length] in
  {name; delivery; files; digest; manifest; revision; folder_name;
   host = read_host_runtime parsed; image = image_of files}

let catalog = List.map (fun id -> id, describe id) all
let descriptor id = List.assoc id catalog
let name id = (descriptor id).name
let of_name value = List.find_opt (fun id -> String.equal (name id) value) all
let package_files id = (descriptor id).files
let package_digest id = (descriptor id).digest
let manifest_name id = (descriptor id).manifest
let image id = (descriptor id).image
let revision id = (descriptor id).revision
let runs_on_host id = (descriptor id).host
let needs_host_packages id = (descriptor id).delivery = Host_package

let package_of_folder entry =
  if not (one_segment entry) then None
  else match String.rindex_opt entry '-' with
  | Some dash when String.length entry - dash - 1 = folder_digest_length ->
      let hex = String.sub entry (dash + 1) folder_digest_length in
      if not (String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) hex)
      then None
      else
        let matches id =
          let prefix = name id ^ "-" in
          let start = String.length prefix in
          dash > start && String.starts_with ~prefix entry
          && one_segment (String.sub entry start (dash - start)) in
        (match List.filter matches all with [id] -> Some id | [] | _ :: _ :: _ -> None)
  | Some _ | None -> None

let folder ~packages id =
  let+ leaf = (descriptor id).folder_name in
  Filename.concat packages leaf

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
  let expected = List.map (fun file -> file.path, file.contents) (package_files id) in
  match Files.verify_tree ~path:folder expected with
  | Error (reason, inputs) ->
      let error = match reason with
        | Files.Missing -> Not_installed {folder}
        | Files.Differs detail -> Differs {folder; detail}
        | Files.Unreadable detail -> Unverified {folder; detail} in
      Error (error, inputs)
  | Ok inputs when Files.current inputs ->
      Ok {manifest_path = Filename.concat folder (manifest_name id); inputs}
  | Ok inputs -> Error (Unverified {folder; detail = "package changed while reading"}, inputs)

let installations =
  List.map (fun id -> id, Files.Cache.create ()) all

let observe_installed ~packages id =
  let cache = List.assoc id installations in
  match Files.Cache.find cache packages () with
  | Some (inputs, manifest_path) -> Ok {inputs; manifest_path}
  | None ->
      let* folder = folder ~packages id
        |> Result.map_error (fun detail -> Carried_package_invalid detail, []) in
      let+ verified = inspect folder id in
      Files.Cache.remember cache packages ~inputs:verified.inputs verified.manifest_path;
      verified

let installed_manifest ~packages id =
  let+ verified = observe_installed ~packages id |> Result.map_error fst in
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
    |> Result.map_error (fun (error, inputs) ->
        let detail = installation_error_to_string id error in
        let error = match error with
          | Unverified _ -> Lane_addon_manifest.Io_failure detail
          | Not_installed _ | Differs _ | Carried_package_invalid _ ->
              Lane_addon_manifest.Invalid_manifest detail in
        {Lane_addon_manifest.error; inputs}) in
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
      match inspect folder id |> Result.map_error fst with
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

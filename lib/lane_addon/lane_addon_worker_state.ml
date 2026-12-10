type owner = { workspace : string; installation : string; package : string }

let create_owner ~workspace_root ~installation_id ~package_id =
  if String.trim installation_id = "" || String.trim package_id = "" then
    Error "persistent state requires installation and package identities"
  else
    try Ok { workspace = Unix.realpath workspace_root;
             installation = installation_id; package = package_id }
    with Unix.Unix_error (error, _, _) -> Error (Unix.error_message error)

let belongs_to owner ~package_id = String.equal owner.package package_id

let identity owner =
  Yojson.Safe.to_string (`List [ `String owner.workspace;
    `String owner.installation; `String owner.package ])

let volume_name ?(runtime = Lane_addon_types.Docker) owner =
  match runtime with
  | Lane_addon_types.Docker ->
      "masc-lane-state-" ^ Agent_core_sha256.(to_hex (digest_string (identity owner)))
  | Apple_container -> Agent_core_sha256.(to_hex (digest_string ("volume:" ^ identity owner)))

(* The engine reserves the container name before start. All writers
   of one logical volume use this slot; worker incarnations still have distinct
   labels so a losing attach cannot remove the winning worker. *)
let container_name ?(runtime = Lane_addon_types.Docker) owner =
  match runtime with
  | Lane_addon_types.Docker -> volume_name owner ^ "-writer"
  | Apple_container -> Lane_addon_engine.apple_container_name ("writer:" ^ identity owner)

(* The writer name a state owner label stands for, recomputed from the label's
   own text. A container whose name this does not explain was not named for
   its labels. *)
let container_name_of_identity ?(runtime = Lane_addon_types.Docker) text =
  match Yojson.Safe.from_string text with
  | `List [`String workspace; `String installation; `String package] ->
      Ok (container_name ~runtime { workspace; installation; package })
  | _ -> Error "state owner label is not an installation identity"
  | exception Yojson.Json_error detail -> Error ("state owner label is not JSON: " ^ detail)

let label = Lane_addon_engine.state_owner_label
open Result.Syntax

let inspect ~runtime ~run owner =
  let name = volume_name ~runtime owner in
  let* raw = run ~operation:"inspect persistent state" ["volume"; "inspect"; name] in
  Lane_addon_engine.verify_volume runtime ~name ~owner:(identity owner) raw

let ensure ?(runtime = Lane_addon_types.Docker) ~run owner =
  let name = volume_name ~runtime owner in
  let* raw = run ~operation:"find persistent state"
      (Lane_addon_engine.volume_list_arguments runtime name) in
  let* exists = Lane_addon_engine.listed_volume runtime ~name raw in
  let* () =
    if not exists then
      let* _ = run ~operation:"create persistent state"
          ["volume"; "create"; "--label"; label ^ "=" ^ identity owner; name] in
      Ok ()
    else Ok ()
  in
  (* Create may race with another owner. Neither its exit status nor a
     deterministic name grants ownership; inspect before granting a mount. *)
  let* () = inspect ~runtime ~run owner in
  Ok (Lane_addon_engine.state_mount runtime name)

(* A [host_process] worker has no volume. Its persistent state is one
   directory inside the workspace's add-on store, named by the owner's
   installation and package so that moving the workspace moves the state with
   it. The owner text sits beside the worker's directory, never inside it: the
   worker is handed only [state]. *)
let native_state_directory = "native-state"
let native_state_owner_file = "owner"
let native_state_worker_directory = "state"

let native_identity owner =
  Yojson.Safe.to_string (`List [ `String owner.installation; `String owner.package ])

let private_directory ~label path =
  (try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  Result.map ignore (Resource_requirement.lstat ~label Resource_requirement.private_directory path)

(* A crash between creating the entry and writing its owner leaves an entry
   with nothing in it. Only such an entry is claimed; anything else without an
   owner was not made by this host. *)
let unclaimed ~entry =
  match Array.to_list (Sys.readdir entry) with
  | [] -> true
  | [name] when String.equal name native_state_worker_directory ->
      Array.length (Sys.readdir (Filename.concat entry name)) = 0
  | _ :: _ -> false

let write_native_owner ~path text =
  let fd = Unix.openfile path [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC] 0o600 in
  Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
    ignore (Unix.write_substring fd text 0 (String.length text) : int);
    Unix.fsync fd)

let ensure_native_directory ~root owner =
  if Filename.is_relative root then Error "native state requires an absolute store root"
  else
    let identity = native_identity owner in
    let base = Filename.concat root native_state_directory in
    let entry = Filename.concat base Agent_core_sha256.(to_hex (digest_string ("native:" ^ identity))) in
    let owner_file = Filename.concat entry native_state_owner_file in
    let state = Filename.concat entry native_state_worker_directory in
    try
      let* () = private_directory ~label:"native state root" base in
      let* () = private_directory ~label:"native state entry" entry in
      let* () = match Unix.lstat owner_file with
        | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
            if unclaimed ~entry then (write_native_owner ~path:owner_file identity; Ok ())
            else Error (Printf.sprintf
              "native state entry %s has contents and no owner; it is not this installation's" entry)
        | stats ->
            let* () = Resource_requirement.check ~label:"native state owner"
              Resource_requirement.private_file ~path:owner_file stats in
            let found = In_channel.with_open_bin owner_file In_channel.input_all in
            if String.equal found identity then Ok ()
            else Error (Printf.sprintf
              "native state entry %s belongs to another installation or package" entry) in
      let* () = private_directory ~label:"native state" state in
      Ok state
    with
    | Unix.Unix_error (error, call, argument) ->
        Error (Printf.sprintf "%s %s: %s" call argument (Unix.error_message error))
    | Sys_error detail -> Error detail

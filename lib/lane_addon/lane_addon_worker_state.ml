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
(* The owner is written under a name of its own and renamed into place, so it
   exists whole or not at all. A crash can leave such a file; it is the host's,
   holds no state, and does not make an entry look used. *)
let staged_owner_prefix = "owner."

let native_identity owner =
  Yojson.Safe.to_string (`List [ `String owner.installation; `String owner.package ])

let native_entry_name owner =
  Agent_core_sha256.(to_hex (digest_string ("native:" ^ native_identity owner)))

(* Private to the host's user. A directory made under a setgid parent can carry
   the setgid bit, which an exact 0700 would refuse in the host's own tree. *)
let native_directory_requirement =
  { Resource_requirement.kind = Unix.S_DIR; owner = Effective_user; mode = Clear 0o077;
    links = Any_count }

let private_directory ~label path =
  (try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
  Result.map ignore (Resource_requirement.lstat ~label native_directory_requirement path)

(* Only an entry with nothing in it is claimed: empty, or holding an empty
   worker directory (an operator removed the owner of a state nobody used). *)
let unclaimed ~entry =
  let staged name = String.starts_with ~prefix:staged_owner_prefix name in
  match List.filter (fun name -> not (staged name)) (Array.to_list (Sys.readdir entry)) with
  | [] -> true
  | [name] when String.equal name native_state_worker_directory ->
      Array.length (Sys.readdir (Filename.concat entry name)) = 0
  | _ :: _ -> false

(* Entries are named by a digest of the identity, so two writers of one entry
   write the same text and the later rename replaces it with itself. *)
let publish_native_owner ~entry ~owner_file text =
  let staged = Filename.temp_file ~temp_dir:entry staged_owner_prefix ".new" in
  match
    let fd = Unix.openfile staged [Unix.O_WRONLY; Unix.O_CLOEXEC] 0 in
    (match
       ignore (Unix.write_substring fd text 0 (String.length text) : int);
       Unix.fsync fd
     with
     | () -> Unix.close fd
     | exception exn -> (try Unix.close fd with Unix.Unix_error _ -> ()); raise exn);
    Unix.rename staged owner_file;
    (* The rename is the publication; make it survive a power loss, so a
       surviving [state] is never left beside an entry that lost its owner. *)
    let directory = Unix.openfile entry [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 in
    (match Unix.fsync directory with
     | () -> Unix.close directory
     | exception exn -> (try Unix.close directory with Unix.Unix_error _ -> ()); raise exn)
  with
  | () -> ()
  | exception exn -> (try Unix.unlink staged with Unix.Unix_error _ -> ()); raise exn

let claim_native_owner ~entry ~owner_file identity =
  let verify stats =
    let* () = Resource_requirement.check ~label:"native state owner"
      Resource_requirement.private_file ~path:owner_file stats in
    if String.equal (In_channel.with_open_bin owner_file In_channel.input_all) identity then Ok ()
    else Error (Printf.sprintf
      "native state entry %s has an owner record that does not name this installation and package" entry) in
  match Unix.lstat owner_file with
  | stats -> verify stats
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      if unclaimed ~entry then (publish_native_owner ~entry ~owner_file identity; Ok ())
      else
        (* Another attach of this installation may have published its owner
           between the two reads. *)
        (match Unix.lstat owner_file with
         | stats -> verify stats
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error (Printf.sprintf
             "native state entry %s has contents and no owner; it is not this installation's" entry))

let ensure_native_directory ~root owner =
  if Filename.is_relative root then Error "native state requires an absolute store root"
  else
    let identity = native_identity owner in
    let base = Filename.concat root native_state_directory in
    let entry = Filename.concat base (native_entry_name owner) in
    let owner_file = Filename.concat entry native_state_owner_file in
    let state = Filename.concat entry native_state_worker_directory in
    try
      let* () = private_directory ~label:"native state root" base in
      let* () = private_directory ~label:"native state entry" entry in
      let* () = claim_native_owner ~entry ~owner_file identity in
      let* () = private_directory ~label:"native state" state in
      Ok state
    with
    | Unix.Unix_error (error, call, argument) ->
        Error (Printf.sprintf "%s %s: %s" call argument (Unix.error_message error))
    | Sys_error detail -> Error detail

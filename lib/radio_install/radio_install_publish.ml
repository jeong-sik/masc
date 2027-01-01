module Directory = Fs_compat_internal.Directory_descriptor
module Json = Addon_records.Json
module Pair = Radio_install_publish_pair
module Table = Radio_station.Table

open Result.Syntax

let ( / ) = Filename.concat

let io work =
  try work () with
  | Unix.Unix_error (error, operation, path) ->
    Table.error "%s %s: %s" operation path (Unix.error_message error)
  | Sys_error detail -> Error detail
  | Fun.Finally_raised (Unix.Unix_error (error, operation, path)) ->
    Table.error "%s %s during cleanup: %s" operation path (Unix.error_message error)

let using fd f = Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> f fd)

let existing path =
  match Unix.lstat path with
  | info -> Some info
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> None

let installed_text = Pair.installed_text

let document place source =
  let* text = Otoml_strings.normalize_editor_source source in
  let* value = Otoml.Parser.from_string_result text in
  Table.table place value

let declared_manifest ~declaration ~installed =
  let* doc = document declaration installed in
  match Option.bind (Table.find doc "manifest_path") Table.text_of with
  | Some path when String.trim path <> "" && not (String.contains path '\000') ->
    Ok (if Filename.is_relative path then Filename.dirname declaration / path else path)
  | None | Some _ -> Error "the live declaration names no manifest_path"

let active_manifest_path declaration =
  let* installed = installed_text declaration in
  match installed with
  | None -> Ok None
  | Some installed -> Result.map Option.some (declared_manifest ~declaration ~installed)

(* An installer that waited on a directory no longer at this name does
   not hold the current configuration's lock. Check again after flock. *)
let check_directory path fd =
  let seen = Unix.fstat fd and now = Unix.lstat path in
  if now.st_kind = Unix.S_DIR && seen.st_dev = now.st_dev && seen.st_ino = now.st_ino
     && now.st_uid = Unix.geteuid () && now.st_perm land 0o022 = 0
  then Ok ()
  else Table.error "%s must be an owner-controlled non-symlink directory" path

let with_directory path work =
  using (Directory.open_root path) (fun fd ->
    let* () = check_directory path fd in
    work fd)

external mkdir_child : Unix.file_descr -> string -> unit = "masc_install_mkdir_child"

let child parent fd name =
  if not (Fs_compat_internal.Capability_leaf.is_valid name) then Error "Expected one directory name"
  else
    let path = parent / name in
    let created = match mkdir_child fd name with
      | () -> true
      | exception Unix.Unix_error (Unix.EEXIST, _, _) -> false in
    using (Directory.open_child fd name) (fun child ->
      let* () = check_directory parent fd in
      let* () = check_directory path child in
      if created then Unix.fsync fd;
      Ok path)

let ensure_safe_subdir ~parent ~name =
  io (fun () -> with_directory parent (fun fd -> child parent fd name))

let rec make_directory path =
  match existing path with
  | Some _ -> Ok ()
  | None ->
    let parent = Filename.dirname path in
    if String.equal parent path then Error ("Missing parent for " ^ path)
    else
      let* () = make_directory parent in
      let+ _ = ensure_safe_subdir ~parent ~name:(Filename.basename path) in ()

let locked config_dir work =
  with_directory config_dir (fun fd ->
    Deployment_lock.lock_directory fd;
    let* () = check_directory config_dir fd in
    work fd)

let recover ~declaration ~patch ~dry_run =
  let* found = Pair.pending ~declaration in
  if not found then Ok ()
  else if dry_run then Pair.require_settled ~declaration
  else
    let config_dir = Filename.dirname (Filename.dirname declaration) in
    io (fun () -> locked config_dir (fun _ -> Pair.recover ~declaration ~patch))

let require_settled = Pair.require_settled

let with_publication_lock ~config_dir ~dry_run work =
  io (fun () ->
    if dry_run then work ()
    else
      let* () = make_directory config_dir in
      locked config_dir (fun fd ->
        let* _ = child config_dir fd "lane-addons" in
        let* _ = child config_dir fd "patches" in
        work ()))

(* While an existing worker still names a public directory, first put
   the new package beside it. The exchange below happens only after the
   declaration points at the immutable package. *)
let archive_name installation = "." ^ installation ^ ".previous"
let releases_name installation = "." ^ installation ^ ".published"

type layout = { releases : string; public : string option }

let declaration_scope declaration = Digestif.SHA256.(to_hex (digest_string declaration))

(* An earlier installer could publish the same digest for declarations
   anywhere on disk. Include ownership in the immutable package itself.
   Changing the owner now changes the digest, even for identical options. *)
let retention_record ~declaration =
  "radio-retention.toml",
  Printf.sprintf "version = 1\ndeclaration_path_sha256 = \"%s\"\n" (declaration_scope declaration)

let layout ~workspace ~installation ~declaration =
  let packages = workspace / "packages" in
  let name = releases_name installation in
  let primary = workspace / "config" / "lane-addons" / (installation ^ ".toml") in
  if String.equal declaration primary then
    { releases = packages / name; public = Some (packages / installation) }
  else
    let scope = declaration_scope declaration in
    { releases = packages / (name ^ "." ^ scope); public = None }

let pending_adoption archive =
  match existing archive with
  | None -> Ok false
  | Some info when info.st_kind = Unix.S_LNK && info.st_uid = Unix.geteuid () && info.st_nlink = 1
                   && String.equal (Unix.readlink archive) (Filename.basename archive) -> Ok true
  | Some _ -> Error "Radio package archive path is already occupied"

let public_link public (info : Unix.stats) =
  let target = Unix.readlink public and name = Filename.basename public in
  if info.st_uid = Unix.geteuid () && info.st_nlink = 1
     && (String.equal target (releases_name name) || String.equal target (archive_name name))
  then Ok target
  else Error "Unexpected radio package directory link"

let managed_release ~declaration ~releases =
  let* manifest = active_manifest_path declaration in
  match manifest with
  | None -> Error "No published radio declaration for interrupted adoption"
  | Some path ->
    let package = Filename.dirname path in
    if String.equal (Filename.dirname package) releases && String.equal (Filename.basename path) "lane.toml"
       && Result.is_ok (Radio_station.Text.sha256 (Filename.basename package)) then Ok ()
    else Error "The current radio declaration does not point into managed releases"

let stage_publication ~workspace ~installation ~releases ~declaration =
  let* name = Radio_station.Text.slug installation in
  let store = layout ~workspace ~installation ~declaration in
  if not (String.equal releases store.releases) then
    Error "Radio releases must belong to this installation"
  else
    let* parent = ensure_safe_subdir ~parent:workspace ~name:"packages" in
    io (fun () -> with_directory parent (fun fd ->
      let* _ = child parent fd (Filename.basename releases) in
      match store.public with
      | None -> Ok ()
      | Some public ->
      match existing public with
      | None ->
        Unix.symlink (releases_name name) public;
        Unix.fsync fd;
        Ok ()
      | Some info when info.st_kind = Unix.S_LNK ->
        let* target = public_link public info in
        let+ _ = child parent fd target in ()
      | Some _ ->
        let* _ = child parent fd name in
        let* pending = pending_adoption (parent / archive_name name) in
        if pending then managed_release ~declaration ~releases else Ok ()))

let retire_branch_staging ~public =
  let parent = Filename.dirname public in
  let* name = Radio_station.Text.slug (Filename.basename public) in
  io (fun () -> with_directory parent (fun fd ->
    let info = Unix.lstat public in
    if info.st_kind = Unix.S_LNK then Result.map ignore (public_link public info)
    else
      with_directory public (fun prior ->
        let archive = parent / archive_name name in
        let* pending = pending_adoption archive in
        if not pending then Unix.symlink (archive_name name) archive;
        let* () = check_directory parent fd in
        let* () = check_directory public prior in
        Fs_compat.exchange_paths public archive;
        Unix.fsync fd;
        Ok ())))

(* The service and its controller use the same socket. Moving one while
   the other is still running would leave the station without a controller. *)
let live_command declaration =
  let* path = active_manifest_path declaration in
  match path with
  | None -> Ok []
  | Some path ->
    let* text = installed_text path in
    let* text = Option.to_result ~none:("the live manifest is missing: " ^ path) text in
    let* doc = document path text in
    let* command = Table.texts Result.ok doc "command" in
    if List.is_empty command then Error ("the live manifest has no command: " ^ path)
    else Ok command

let station_listens path =
  io (fun () ->
    using (Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0) (fun fd ->
      Unix.set_nonblock fd;
      match Unix.connect fd (Unix.ADDR_UNIX path) with
      | () -> Ok true
      | exception Unix.Unix_error ((Unix.ENOENT | Unix.ECONNREFUSED), _, _) -> Ok false
      (* An outstanding connection or a full backlog cannot establish absence. *)
      | exception Unix.Unix_error
          ((Unix.EINPROGRESS | Unix.EALREADY | Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.ETIMEDOUT), _, _) ->
        Ok true))

let shell_word value =
  let safe = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '@' | '%' | '+' | '=' | ':' | ',' | '.' | '/' | '-' -> true
    | _ -> false in
  if String.for_all safe value then value else Filename.quote value

let keep_clock_owner ~declaration ~station_socket ~embedded_clock =
  if embedded_clock then
    match station_socket with
    | None -> Ok ()
    | Some _ -> Error "Choose either --station-socket or --embedded-clock."
  else
    let* installed = match live_command declaration, station_socket with
    | Ok command, _ -> Radio_install_options.installed_socket command
    | Error _, Some _ -> Ok None
    | Error why, None ->
      Table.error "Cannot tell whether the live installation drives a separate station: %s. \
                   Pass --station-socket with its socket to keep one, or --embedded-clock for a clock in MASC." why in
    match installed, station_socket with
    | None, _ -> Ok ()
    | Some live, None ->
      Table.error "The live installation drives the separate station at %s. Pass --station-socket %s to keep it. \
                   To return the clock to MASC, stop and disable that station service first, then pass --embedded-clock."
        live (shell_word live)
    | Some live, Some next ->
      if String.equal live next then Ok ()
      else
        let* listening = station_listens live in
        if not listening then Ok ()
        else Table.error "A station is still listening at %s, not at %s. Pass --station-socket %s to keep it, \
                          or stop that station service before moving its socket." live next (shell_word live)

type receipt = { publish_id : string; changed : bool }

let authorize_declaration before after =
  let* old = document "installed declaration" before in
  let* next = document "proposed declaration" after in
  let* enabled = Table.flag ~default:true old "enabled" in
  let* operator = Table.flag old "operator_authority" in
  let unchanged key = match Table.find old key, Table.find next key with
    | Some was, Some now -> Radio_station.Publication.same was now
    | None, _ | Some _, None -> false in
  let retained (key, _) = match key with
    | "enabled" -> true
    | "manifest_path" | "webhooks" -> Option.is_some (Table.find next key)
    | _ -> unchanged key in
  if enabled && operator && List.for_all unchanged [ "id"; "run_id"; "binding" ]
     && List.for_all retained old.fields then Ok ()
  else Error "Refusing to replace a disabled or operator-customized declaration."

let authorize_patch before after =
  let* doc = document "installed patch" before in
  let* patch = Table.inside doc "patch" in
  let* enabled = Table.flag patch "enabled" in
  if not enabled then Error "Refusing to re-enable a disabled station patch."
  else if Option.is_none after then Error "Refusing to delete the station patch."
  else Ok ()

let publish_observed ~observe ~declaration ~patch ~old_declaration ~old_patch ~next_declaration ~next_patch
    ~dry_run ~publish ~upgrade_from ~review_routes ~prepare =
  let* pair = Pair.capture ~declaration ~patch ~old_declaration ~old_patch in
  let* () = match upgrade_from with
    | Some _ when old_declaration <> upgrade_from ->
      Error "The radio installation changed while preparing the upgrade."
    | Some _ | None -> Ok () in
  let optional = function Some text -> `String text | None -> `Null in
  let plan = `List [ `String declaration; optional old_declaration; optional old_patch;
                     `String next_declaration; optional next_patch; review_routes ] in
  let* encoded = Json.dumps ~ensure_ascii:true ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false plan
    |> Result.map_error Json.describe in
  let publish_id = Digestif.SHA256.(to_hex (digest_string encoded)) in
  let changed = old_declaration <> Some next_declaration || old_patch <> next_patch in
  let receipt = { publish_id; changed } in
  if dry_run then Ok receipt
  else
    let* () = match old_declaration with
      | None -> Ok ()
      | Some old -> authorize_declaration old next_declaration in
    let* () = match old_patch with
      | None -> Ok ()
      | Some old -> authorize_patch old next_patch in
    let existing = Option.is_some old_declaration || Option.is_some old_patch in
    if (Option.is_some publish || (existing && changed)) && publish <> Some publish_id then
      Error "Radio update needs the current --publish ID from --dry-run with these options."
    else
      let* () = prepare () in
      let+ () = Pair.commit ~observe pair ~next_declaration ~next_patch in
      receipt

let publish_pair = publish_observed ~observe:ignore

module For_testing = struct
  let publish_pair = publish_observed
end

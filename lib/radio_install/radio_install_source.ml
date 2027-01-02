module Disk = Addon_records.Disk
module Git = Radio_install_git
module Json = Addon_records.Json
module Names = Set.Make (String)
module Sha = Digestif.SHA256

open Result.Syntax

type t = {
  checkout : Git.t;
  root : string;
  staging : string;
  manifest : string;
  source : string;
  record : string;
  changed_scripts : Names.t;
}

let head t = Git.head t.checkout
let source t = t.source
let manifest t = t.manifest
let files t = Git.files t.checkout
let record_name = "source.json"
let template = Git.radio_path "lane.toml"
let ( / ) = Filename.concat

let protect work =
  match work () with
  | result -> result
  | exception Sys_error why -> Error why
  | exception Unix.Unix_error (error, operation, path) ->
    Error (Printf.sprintf "%s %s: %s" operation path (Unix.error_message error))

let absolute path = if Filename.is_relative path then Sys.getcwd () / path else path

let read_using reader root name =
  let path = root / name in
  match reader ~ownership_root:root path with
  | Ok (Some value) -> Ok value
  | Ok None -> Error ("Missing radio publication input: " ^ path)
  | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)

let read = read_using Fs_compat.load_owned_regular_file

(* Only create entries in the caller's fresh staging directory. An
   existing file, including a protocol or record supplied twice, is an
   error. Never overwrite a path brought in by another package input. *)
let directory path =
  let info = Unix.lstat path in
  if info.st_kind = Unix.S_DIR && info.st_uid = Unix.geteuid () && info.st_perm land 0o077 = 0
  then Ok ()
  else Error ("The radio staging directory must be private: " ^ path)

let create staging name contents =
  let rec parents parent = function
    | [] -> Error "Missing radio package file name"
    | [ leaf ] ->
      let path = parent / leaf in
      let fd = Unix.openfile path [ Unix.O_WRONLY; O_CREAT; O_EXCL; O_CLOEXEC ] 0o600 in
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
        Unix.fchmod fd 0o600;
        Disk.write_all fd contents;
        Ok ())
    | segment :: rest ->
      let path = parent / segment in
      let* () = match Unix.mkdir path 0o700 with
        | () -> Ok ()
        | exception Unix.Unix_error (Unix.EEXIST, _, _) -> directory path in
      parents path rest in
  parents staging (String.split_on_char '/' name)

(* A shallow Git boundary identifies the source but provides no evidence
   of when it first changed. The two missing fields must agree. *)
type change = { commit : string; changed_at : int }

let parse_record bytes =
  let* value = Json.of_string bytes in
  let* () = Result.map_error Json.describe (Json.writable value) in
  let invalid = Error "Invalid radio source record" in
  match value with
  | `Assoc fields ->
    let field name = List.assoc_opt name fields in
    (match field "source", field "commit", field "changed_at" with
     | Some (`String id), Some `Null, Some `Null when Git.object_id id -> Ok (id, None)
     | Some (`String id), Some (`String commit), Some (`Int changed_at)
       when Git.object_id id && Git.object_id commit && String.length id = String.length commit && changed_at >= 0 ->
       Ok (id, Some { commit; changed_at })
     | _ -> invalid)
  | _ -> invalid

let installed_commit ~package =
  protect (fun () ->
    let missing = Error "The installed radio does not say which commit it came from. Publish it once with its options." in
    match Fs_compat.load_owned_regular_file ~ownership_root:package (package / record_name) with
    | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
    | Ok None -> missing
    | Ok (Some bytes) ->
      match parse_record bytes with
      | Ok (_, Some change) -> Ok change.commit
      | Ok (_, None) | Error _ -> missing)

let reported_source text =
  match String.split_on_char '@' text with
  | [ id; "unknown" ] when Git.object_id id -> Some (id, None)
  | [ id; at ] when Git.object_id id && String.length at > 0 && String.length at <= 12 &&
                   String.for_all (function '0' .. '9' -> true | _ -> false) at ->
    Option.map (fun seconds -> id, Some seconds) (int_of_string_opt at)
  | _ -> None

type version = Same | Older | Newer | Different | Unknown

let version source change stamp =
  match Option.bind stamp reported_source with
  | None -> Unknown
  | Some (id, _) when String.equal id source -> Same
  | Some (_, None) -> Different
  | Some (_, Some built_at) ->
    match change with
    | None -> Different
    | Some { changed_at; _ } ->
      if changed_at = built_at then Different
      else if changed_at < built_at then Older else Newer

let version_field version =
  let name = match version with
    | Same -> "same" | Older -> "older" | Newer -> "newer" | Different -> "different" | Unknown -> "unknown" in
  "radio_version", `String name

let local_minute seconds =
  let time = Unix.localtime seconds in
  Printf.sprintf "%04d-%02d-%02d %02d:%02d"
    (time.tm_year + 1900) (time.tm_mon + 1) time.tm_mday time.tm_hour time.tm_min

let read_card package =
  let path = package / record_name in
  let describe (error : Fs_compat.owned_regular_file_read_error) =
    match error.failure with
    | Ownership_boundary_rejected _ | Owned_path_owner_mismatch _ | Owned_path_writable_by_others _ ->
      "check package ownership and write permissions"
    | Path_is_not_regular_file _ -> "expected a regular source file"
    | Filesystem_identity_changed _ -> "the source file changed while reading"
    | Owned_file_operation_failed _ -> "cannot read source file" in
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | _ ->
    Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ())
      ~ownership_root:package path
    |> Result.map_error describe

(* Publication time belongs to the descriptor that supplied the record.
   Only the source and its commit time participate in the comparison. *)
let readings ~package ~stamp : Yojson.Safe.t =
  let unknown = `Assoc [ version_field Unknown ] in
  let observe () =
    let* file = read_card (absolute package) in
    match file with
    | None -> Ok unknown
    | Some file ->
      let+ source, change = Result.map_error (fun _ -> "invalid source record") (parse_record file.content) in
      let published = "radio_published", `String (local_minute file.snapshot.modified_at) in
      let commit = Option.map (fun value -> "radio_commit", `String (Git.short value.commit)) change in
      `Assoc (version_field (version source change stamp) :: published :: Option.to_list commit) in
  let warn why =
    prerr_endline ("Radio publication: " ^ why);
    unknown in
  match observe () with
  | Ok fields -> fields
  | Error reason -> warn reason
  | exception (Unix.Unix_error _ | Sys_error _) -> warn "cannot inspect source file"

let contains ~root ~descendant ~commit =
  protect (fun () -> Git.contains ~root:(absolute root) ~descendant ~commit)

let compare_files checkout changed paths =
  let rec check changed = function
    | [] -> Ok changed
    | (path, root, name) :: rest ->
      let* contents = read root name in
      let changed = if Git.matches checkout ~path contents then changed else Names.add path changed in
      check changed rest in
  check changed paths

let scripts checkout root changed =
  compare_files checkout changed (List.map (fun path -> path, root, path) Git.scripts)

let stage ~root ~staging =
  protect (fun () ->
    let root = absolute root and staging = absolute staging in
    let* () = directory staging in
    if not (List.is_empty (Fs_compat.read_dir staging)) then Error "The radio staging directory must be empty"
    else
      let* checkout = Git.pin ~root in
      let* changed_scripts = scripts checkout root Names.empty in
      let* manifest = read root template in
      let copy path name =
        let* bytes = read root path in
        create staging name bytes in
      let* () = copy Git.protocol "protocol.py" in
      let copy_file name =
        if String.equal name record_name then Error "The radio source record is produced during publication"
        else copy (Git.radio_path name) name in
      let* () = Masc_result_list.iter copy_file (Git.files checkout) in
      let* record = Git.record checkout ~staging in
      let* source, _ = parse_record record in
      let+ () = Git.unchanged checkout in
      { checkout; root; staging; manifest; source; record; changed_scripts })

(* Compare the copies we will actually ship. A clean checkout after the
   copy cannot vouch for the staging directory, and lane.toml has already
   been rendered from the original bytes retained in [t]. *)
let mismatches t =
  let changed = Names.of_list (Git.membership_changes t.checkout) in
  let changed =
    if Git.matches t.checkout ~path:template t.manifest then changed else Names.add template changed in
  let staged name = Git.radio_path name, t.staging, name in
  compare_files t.checkout changed
    ((Git.protocol, t.staging, "protocol.py") :: List.map staged (files t))

(* Visit components in lexical order, including each directory's children
   before its next sibling. Each record contains the relative path, NUL,
   the lowercase SHA-256 of the file and one newline. *)
let inventory package =
  protect (fun () ->
    let package = absolute package in
    let owner_uid = Unix.geteuid () in
    let rec visit ((hash, members) as acc) name =
      let path = if String.equal name "" then package else package / name in
      let info = Unix.lstat path in
      match info.st_kind with
      | Unix.S_DIR ->
        let* entries = Fs_compat.read_owned_directory ~owner_uid ~ownership_root:package path
          |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string in
        if List.is_empty entries then Error ("Unexpected empty directory in package: " ^ path)
        else children acc name entries
      | S_REG when info.st_uid <> owner_uid || info.st_perm land 0o022 <> 0 ->
        Error ("Unsafe permissions on radio package file: " ^ path)
      | S_REG ->
        let* file = read_using Fs_compat.sha256_owned_regular_file package name in
        if Radio_install_paths.same_version info (Unix.lstat path)
        then Ok (Sha.feed_string hash (name ^ "\000" ^ file ^ "\n"), Names.add name members)
        else Error ("Radio package file changed while hashing: " ^ path)
      | S_LNK -> Error ("Unexpected symlink in package: " ^ path)
      | S_BLK | S_CHR | S_FIFO | S_SOCK -> Error ("Unexpected non-regular radio package entry: " ^ path)
    and children acc parent = function
      | [] -> Ok acc
      | child :: rest ->
        let name = if String.equal parent "" then child else parent / child in
        let* acc = visit acc name in
        children acc parent rest in
    let+ hash, members = visit (Sha.empty, Names.empty) "" in
    Sha.to_hex (Sha.get hash), members)

let digest package = Result.map fst (inventory package)

let stamp t ~generated =
  protect (fun () ->
    let* () = Git.unchanged t.checkout in
    let* changed = mismatches t in
    let* generated = if Names.is_empty changed then
        let+ () = create t.staging record_name t.record in record_name :: generated
      else Ok generated in
    let expected = Names.of_list ("protocol.py" :: files t @ generated) in
    let* digest, observed = inventory t.staging in
    if Names.equal expected observed then Ok digest
    else
      let delta = Names.union (Names.diff expected observed) (Names.diff observed expected) in
      Error ("Unexpected radio package membership: " ^ String.concat ", " (Names.elements delta)))

let release t ~upgrade =
  protect (fun () ->
    let* () = Git.admit t.checkout ~upgrade in
    let* changed = mismatches t in
    let* changed = scripts t.checkout t.root (Names.union changed t.changed_scripts) in
    if not (Names.is_empty changed) then
      Error ("Radio publication input differs from origin/main: " ^ String.concat ", " (Names.elements changed))
    else
      let* expected = Git.record t.checkout ~staging:t.staging in
      let* staged = read t.staging record_name in
      if not (String.equal expected staged) then
        Error "Staged radio source record does not match the verified commit."
      else if not (String.equal expected t.record) then
        Error "Radio source record changed during staging. Preview again."
      else
        let+ () = Git.unchanged t.checkout in
        head t)

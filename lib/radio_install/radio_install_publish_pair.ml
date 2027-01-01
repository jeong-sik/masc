module Fs = Fs_compat
module Atomic = Fs_compat_internal.Atomic_replace
module Directory = Fs_compat.Retention_directory

open Result.Syntax

type file = { path : string; parent : (int * int) option; was : Fs.owned_regular_file_range option }
type t = { declaration : file; patch : file }

let absolute path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path

(* An absent file alone would not reveal a directory swapped out while
   preparing the first publication. Bind both names to their parents. *)
let directory path =
  let parent = Filename.dirname (absolute path) in
  match Fs.inspect_owned_directory_chain ~ownership_root:parent parent with
  | exception Unix.Unix_error (cause, _, _) -> Error (parent ^ ": " ^ Unix.error_message cause)
  | Error why -> Error (Fs.owned_directory_chain_rejection_to_string why)
  | Ok Fs.Owned_directory_missing -> Ok None
  | Ok (Fs.Owned_directory info) ->
    if info.st_uid = Unix.geteuid () && info.st_perm land 0o022 = 0
    then Ok (Some (info.st_dev, info.st_ino))
    else Error (parent ^ " must be an owner-controlled directory")

let same_directory file =
  let* current = directory file.path in
  if current = file.parent then Ok () else Error (file.path ^ " changed directories. Preview again.")

let read path =
  let path = absolute path in
  let owner_uid = Unix.geteuid () and ownership_root = Filename.dirname path in
  let max_bytes = Radio_station.Config.most_bytes in
  let checked result = Result.map_error Fs.owned_regular_file_read_error_to_string result in
  let* observed = checked (Fs.observe_owned_regular_file ~owner_uid ~ownership_root path) in
  match observed with
  | None -> Ok None
  | Some info when info.permissions land 0o022 <> 0 -> Error (path ^ " can be written by others")
  | Some info when info.file_size > max_bytes -> Error (path ^ " exceeds the configuration size limit")
  | Some info ->
    let* found = checked (Fs.load_owned_regular_file_range ~ownership_root ~offset:0 ~max_bytes path) in
    match found with
    | Some file when Fs.equal_owned_regular_file_snapshot info file.snapshot ->
      if String.is_valid_utf_8 file.content then Ok (Some file) else Error (path ^ " is not UTF-8 text")
    | None | Some _ -> Error (path ^ " changed while being read. Preview again.")

let text = Option.map (fun (file : Fs.owned_regular_file_range) -> file.content)
let installed_text path = Result.map text (read path)

let capture ~declaration ~patch ~old_declaration ~old_patch =
  let capture_file path expected =
    let* parent = directory path in
    let* was = read path in
    if text was = expected then Ok { path; parent; was }
    else Error "Station configuration changed while planning. Preview again for the current --publish ID." in
  let* declaration = capture_file declaration old_declaration in
  let+ patch = capture_file patch old_patch in
  { declaration; patch }

let unchanged file =
  let* () = same_directory file in
  let* now = read file.path in
  let same (a : Fs.owned_regular_file_range) (b : Fs.owned_regular_file_range) =
    Fs.equal_owned_regular_file_snapshot a.snapshot b.snapshot && String.equal a.content b.content in
  if Option.equal same file.was now then Ok ()
  else Error "Station configuration changed during preparation. Preview again."

let check_pair pair =
  let* () = unchanged pair.declaration in
  unchanged pair.patch

(* The shared writer syncs the temporary file before invoking [publish].
   Check both named inputs at that point, even if staging took a long time. *)
exception Changed of string
type failure = Before of string | After of string

let replace ~path ~create ~check ~remember contents =
  let publish temporary destination =
    let staged = Unix.lstat temporary in
    (match check () with Ok () -> () | Error why -> raise (Changed why));
    remember staged;
    if create then Fs.rename_noreplace temporary destination else Unix.rename temporary destination in
  let write channel =
    Unix.fchmod (Unix.descr_of_out_channel channel) 0o600;
    output_string channel contents in
  match Atomic.write_file_atomic_strict_staged ~publish path ~write with
  | Ok () -> Ok ()
  | Error failure ->
    let detail = match failure.exception_ with
      | Changed why -> why
      | _ -> Atomic.atomic_replace_failure_to_string failure in
    match failure.stage with
    | Atomic.Before_rename -> Error (Before detail)
    | Atomic.After_rename -> Error (After detail)

(* The inode belongs to the staged patch, even when syncing its parent
   failed after the rename. Never undo a replacement made by another writer. *)
let our_patch patch (staged : Unix.stats) contents =
  let* () = same_directory patch in
  let* current = read patch.path in
  match current with
  | Some file when file.snapshot.device = staged.st_dev && file.snapshot.inode = staged.st_ino
                   && String.equal file.content contents -> Ok ()
  | Some _ | None -> Error "The station patch changed after it was written. The later edit was kept."

let withdraw path (staged : Unix.stats) contents =
  let parent = Filename.dirname path and name = Filename.basename path in
  let capture = Printf.sprintf ".%s.%d.rollback" name staged.st_ino in
  let remove dir =
    Directory.remove_if_unchanged dir name ~capture ~owner_uid:(Unix.geteuid ())
      ~device:staged.st_dev ~inode:staged.st_ino ~expected:contents in
  try
    match Directory.with_root (Unix.realpath parent) remove with
    | Some true ->
      let fd = Fs_compat_internal.Directory_descriptor.open_root parent in
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd);
      Ok ()
    | Some false | None -> Error "Could not withdraw the new patch without risking another edit."
  with
  | (Unix.Unix_error _ | Sys_error _) as exn -> Error (Printexc.to_string exn)

let restore patch (staged, contents) =
  let check () = our_patch patch staged contents in
  let* () = check () in
  match text patch.was with
  | None -> withdraw patch.path staged contents
  | Some old ->
    match replace ~path:patch.path ~create:false ~check ~remember:ignore old with
    | Ok () -> Ok ()
    | Error (Before detail) -> Error detail
    | Error (After detail) -> Error ("Restored the former patch but could not sync its directory. " ^ detail)

let commit pair ~next_declaration ~next_patch =
  let* () = check_pair pair in
  let declaration = pair.declaration and patch = pair.patch in
  let written = ref None in
  let undo reason = match !written with
    | None -> Error reason
    | Some own ->
      match restore patch own with
      | Ok () -> Error reason
      | Error detail -> Error (reason ^ " Patch rollback failed. " ^ detail) in
  let write_patch () = match next_patch with
    | None when Option.is_some patch.was -> Error (Before "Refusing to delete the station patch.")
    | None -> Ok ()
    | Some contents when text patch.was = Some contents -> Ok ()
    | Some contents ->
      let remember info = written := Some (info, contents) in
      replace ~path:patch.path ~create:(Option.is_none patch.was) ~check:(fun () -> check_pair pair)
        ~remember contents in
  let check () =
    let* () = unchanged declaration in
    match !written with
    | None -> unchanged patch
    | Some (staged, contents) -> our_patch patch staged contents in
  let switching = text declaration.was <> Some next_declaration in
  let published detail = Error ("Radio published, but its directory could not be synced. " ^ detail) in
  match write_patch () with
  | Error (Before detail) -> Error detail
  | Error (After detail) -> if switching then undo detail else published detail
  | Ok () when not switching ->
    (match check () with Ok () -> Ok () | Error reason -> undo reason)
  | Ok () ->
    match replace ~path:declaration.path ~create:(Option.is_none declaration.was)
            ~check ~remember:ignore next_declaration with
    | Ok () -> Ok ()
    | Error (Before detail) -> undo detail
    | Error (After detail) -> published detail
